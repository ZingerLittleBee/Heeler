import Foundation

import HeelerCore
import HeelerChatCore
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif

/// A path-keyed Host file system with the SFTP semantics Chat relies on:
/// stat follows symlinks and reports nil for a missing path, listings report
/// lstat kinds and filter like the package's `SSHSFTPEntryQuery`, and ranged
/// reads answer `length: nil` for a missing file and empty data at or past
/// its end. Every mutation advances a whole-second modification clock.
package actor VirtualHostFiles {
    package enum Operation: Hashable, Sendable {
        case status, list, read, home, accounts
    }

    /// Thrown by every read past the budget `setReadBudget(_:)` sets.

    package struct ReadBudgetSpent: Error { package init() {} }

    private enum Node {
        case file(Data)
        case directory
        case symlink(String)
    }

    package let homeDirectory: String
    private var nodes: [String: Node] = ["/": .directory]
    private var modificationTimes: [String: UInt32] = [:]
    private var clock: UInt32 = 1_780_000_000
    private var faults: [Operation: [any Error]] = [:]
    /// Faults for one path, taken before any for the operation as a whole.
    private var pathFaults: [Operation: [(path: String, error: any Error)]] = [:]
    private var readLimit: Int?
    private var readBudget: Int?

    package private(set) var reads: [RemoteFileRange] = []
    package private(set) var listings: [RemoteFileListingRequest] = []
    package private(set) var statuses: [String] = []
    /// Each harness's added Accounts' directories, as the Host's Account
    /// file lists them.
    private var accountDirectories: [SupportedAgentKind: [String]] = [:]

    package init(home: String = "/home/dev") {
        homeDirectory = home
        nodes[home] = .directory
        var parent = (home as NSString).deletingLastPathComponent
        while parent != "/" {
            nodes[parent] = .directory
            parent = (parent as NSString).deletingLastPathComponent
        }
    }

    // MARK: Mutation

    package func setAccountDirectories(_ directories: [String], for kind: SupportedAgentKind) {
        accountDirectories[kind] = directories
    }

    package func accounts(for kind: SupportedAgentKind) throws -> [String] {
        try throwFault(.accounts)
        return accountDirectories[kind] ?? []
    }

    package func write(_ data: Data, at path: String) {
        makeParents(of: path)
        nodes[path] = .file(data)
        touch(path)
    }

    package func write(_ text: String, at path: String) {
        write(Data(text.utf8), at: path)
    }

    package func append(_ data: Data, to path: String) {
        guard case .file(let existing) = nodes[path] else {
            write(data, at: path)
            return
        }
        nodes[path] = .file(existing + data)
        touch(path)
    }

    package func append(_ text: String, to path: String) {
        append(Data(text.utf8), to: path)
    }

    /// Replaces a file's bytes without moving its modification time, as a
    /// rewrite within the same second would.
    package func replaceKeepingTime(_ data: Data, at path: String) {
        nodes[path] = .file(data)
    }

    package func makeDirectory(_ path: String) {
        makeParents(of: path)
        nodes[path] = .directory
        touch(path)
    }

    package func symlink(_ path: String, to target: String) {
        makeParents(of: path)
        nodes[path] = .symlink(target)
        touch(path)
    }

    package func remove(_ path: String) {
        nodes[path] = nil
        modificationTimes[path] = nil
    }

    package func contents(of path: String) -> Data? {
        guard case .file(let data) = nodes[path] else { return nil }
        return data
    }

    /// Caps every read at `bytes`, as a server sending short reads would.
    package func setReadLimit(_ bytes: Int?) {
        readLimit = bytes
    }

    /// Lets `count` more reads through, then fails every read, so code
    /// that would read without end fails its test instead of hanging it.
    /// Nil lifts the budget.
    package func setReadBudget(_ count: Int?) {
        readBudget = count
    }

    package func failNext(_ operation: Operation, with error: any Error, count: Int = 1) {
        faults[operation, default: []] += Array(repeating: error, count: count)
    }

    /// The faults still waiting for `operation` on `path`.
    package func faultsLeft(_ operation: Operation, path: String) -> Int {
        pathFaults[operation]?.count { $0.path == path } ?? 0
    }

    /// Fails the next `count` stats or reads of `path` alone.
    package func failNext(_ operation: Operation, path: String, with error: any Error, count: Int = 1) {
        pathFaults[operation, default: []] += Array(repeating: (path, error), count: count)
    }

    // MARK: Operations

    package func home() throws -> String {
        try throwFault(.home)
        return homeDirectory
    }

    package func fileStatus(atPath path: String) throws -> RemoteFileStatus? {
        try throwFault(.status, path: path)
        statuses.append(path)
        guard let (resolved, node) = resolve(path) else { return nil }
        return status(of: node, at: resolved)
    }

    package func listFiles(_ request: RemoteFileListingRequest) throws -> RemoteFileListing? {
        try throwFault(.list, path: request.directory)
        listings.append(request)
        guard let (directory, node) = resolve(request.directory), case .directory = node else {
            return nil
        }
        let prefix = directory == "/" ? "/" : directory + "/"
        let names = nodes.keys
            .filter { $0.hasPrefix(prefix) && $0 != directory }
            .map { String($0.dropFirst(prefix.count)) }
            .filter { !$0.contains("/") }
            .sorted()
        let scanned = Array(names.prefix(request.maximumScanned))
        var matches: [RemoteFileEntry] = []
        for name in scanned {
            let path = prefix + name
            guard let node = nodes[path] else { continue }
            let entry = RemoteFileEntry(name: name, status: status(of: node, at: path))
            guard matchesRequest(entry, request) else { continue }
            matches.append(entry)
        }
        return RemoteFileListing(
            entries: Array(matches.prefix(request.maximumEntries)),
            truncated: matches.count > request.maximumEntries,
            scanIncomplete: names.count > request.maximumScanned)
    }

    package func readRange(_ range: RemoteFileRange) throws -> RemoteFileSlice {
        try throwFault(.read, path: range.path)
        if let readBudget {
            guard readBudget > 0 else { throw ReadBudgetSpent() }
            self.readBudget = readBudget - 1
        }
        reads.append(range)
        guard let (_, node) = resolve(range.path), case .file(let data) = node else {
            return RemoteFileSlice(data: Data(), length: nil)
        }
        let length = UInt64(data.count)
        guard range.offset < length, range.maxBytes > 0 else {
            return RemoteFileSlice(data: Data(), length: length)
        }
        let start = Int(range.offset)
        let count = min(range.maxBytes, readLimit ?? .max, data.count - start)
        let reportedLength = range.skipFileSize && count == range.maxBytes
            ? range.offset + UInt64(count)
            : length
        return RemoteFileSlice(
            data: data.subdata(in: start..<(start + count)),
            length: reportedLength)
    }

    package func clearRecords() {
        reads = []
        listings = []
        statuses = []
    }

    package nonisolated func hostFiles() -> ChatHostFiles {
        ChatHostFiles(
            status: { try await self.fileStatus(atPath: $0) },
            list: { try await self.listFiles($0) },
            read: { try await self.readRange($0) },
            home: { try await self.home() },
            accountDirectories: { try await self.accounts(for: $0) })
    }

    // MARK: Helpers

    private func throwFault(_ operation: Operation, path: String? = nil) throws {
        if let path, var pending = pathFaults[operation], let index = pending.firstIndex(where: { $0.path == path }) {
            let error = pending.remove(at: index).error
            pathFaults[operation] = pending
            throw error
        }
        guard var pending = faults[operation], !pending.isEmpty else { return }
        let error = pending.removeFirst()
        faults[operation] = pending
        throw error
    }

    private func touch(_ path: String) {
        clock += 1
        modificationTimes[path] = clock
    }

    private func makeParents(of path: String) {
        var parent = (path as NSString).deletingLastPathComponent
        var missing: [String] = []
        while parent != "/", nodes[parent] == nil {
            missing.append(parent)
            parent = (parent as NSString).deletingLastPathComponent
        }
        for directory in missing.reversed() {
            nodes[directory] = .directory
            touch(directory)
        }
    }

    /// Follows symlinks (relative targets resolve against the link's
    /// directory) up to a small depth, as a server's STAT would.
    private func resolve(_ path: String, depth: Int = 0) -> (String, Node)? {
        guard depth < 8, let node = nodes[path] else { return nil }
        guard case .symlink(let target) = node else { return (path, node) }
        let absolute = target.hasPrefix("/")
            ? target
            : ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(target)
        return resolve(absolute, depth: depth + 1)
    }

    private func status(of node: Node, at path: String) -> RemoteFileStatus {
        let time = modificationTimes[path]
        switch node {
        case .file(let data):
            return RemoteFileStatus(kind: .regular, size: UInt64(data.count), modificationTime: time)
        case .directory:
            return RemoteFileStatus(kind: .directory, size: 4_096, modificationTime: time)
        case .symlink(let target):
            return RemoteFileStatus(kind: .symlink, size: UInt64(target.utf8.count), modificationTime: time)
        }
    }

    private func matchesRequest(_ entry: RemoteFileEntry, _ request: RemoteFileListingRequest) -> Bool {
        if !request.kinds.isEmpty {
            guard let kind = entry.status.kind, request.kinds.contains(kind) else { return false }
        }
        if let prefix = request.namePrefix, !entry.name.hasPrefix(prefix) { return false }
        if !request.nameSuffixes.isEmpty,
            !request.nameSuffixes.contains(where: { entry.name.hasSuffix($0) })
        {
            return false
        }
        if let contains = request.nameContains, !entry.name.contains(contains) { return false }
        return true
    }
}
