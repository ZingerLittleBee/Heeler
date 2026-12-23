import CryptoKit
import Foundation
import OSLog

/// Whole Host files kept on this device once Files or a Chat preview has
/// read them, so opening one again does not download it again (ADR 0059).
///
/// A copy lives at `Caches/HostFiles/v1/<host-id>/<path-digest>/<size>-<mtime>/<name>`:
/// a folder a Host, so removing the Host removes its copies; one a path,
/// which keeps only the newest version of its file; and the file's own name,
/// which is what a share shows. A copy is found by the size and modification
/// time the Host reports, so a file written again downloads again, and a file
/// whose Host reports no modification time is never kept.
///
/// Each Host's `openers.json` names, by path digest, the Agents (their
/// terminal ids) that opened the path's copy; closing or removing the last of
/// them in Heeler removes it. Copies are also bounded by age since last
/// opened and by total size (least recently opened first), cannot be opened
/// while the device is locked, and are excluded from backup. Errors are
/// logged by domain and code only, never with paths, ids or content.
package actor HostFileCache: DeviceCache {
    package struct Key: Hashable, Sendable {
        package let hostID: UUID
        package let path: String
        package let size: UInt64
        package let modificationTime: UInt32

        /// Nil when the Host reported no modification time: a file written
        /// again at the same length would then read as the kept one.
        package init?(hostID: UUID, path: String, size: UInt64, modificationTime: UInt32?) {
            guard let modificationTime else { return nil }
            self.hostID = hostID
            self.path = path
            self.size = size
            self.modificationTime = modificationTime
        }

        fileprivate var pathFolderName: String {
            SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        }

        fileprivate var versionFolderName: String { "\(size)-\(modificationTime)" }
    }

    package struct Policy: Equatable, Sendable {
        /// Decimal bytes, as Settings formats them.
        package var totalBudget: Int64 = 500_000_000
        /// Pruning stops once usage falls to this.
        package var lowWater: Int64 = 450_000_000
        /// A copy not opened for this long goes.
        package var maxAge: TimeInterval = 7 * 86_400

        package init(
            totalBudget: Int64 = 500_000_000,
            lowWater: Int64 = 450_000_000,
            maxAge: TimeInterval = 7 * 86_400
        ) {
            self.totalBudget = totalBudget
            self.lowWater = lowWater
            self.maxAge = maxAge
        }
    }

    package static let defaultRoot = URL.cachesDirectory.appending(path: "HostFiles", directoryHint: .isDirectory)

    private static let log = Logger(subsystem: "dev.bybee.heeler", category: "HostFileCache")
    private static let versionDirectory = "v1"
    private static let downloadsDirectory = "Downloads"
    private static let openersFile = "openers.json"
    #if os(iOS)
    private static let protection = FileProtectionType.completeUnlessOpen
    private static let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUnlessOpen]
    #else
    private static let protection = FileProtectionType.none
    private static let writeOptions: Data.WritingOptions = [.atomic]
    #endif

    private let root: URL
    private let policy: Policy
    private let now: @Sendable () -> Date
    /// Downloads older than this were left by an earlier run.
    private let started: Date
    private var allowedHosts: Set<UUID>?
    private var removedHosts: Set<UUID> = []
    private var knownTotalBytes: Int64?
    private var removedLegacyCopies = false
    private var openers: [UUID: [String: Set<String>]] = [:]
    private var deferredPruneTask: Task<Void, Never>?

    package init(
        root: URL = HostFileCache.defaultRoot,
        policy: Policy = Policy(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.root = root
        self.policy = policy
        self.now = now
        started = Date()
    }

    deinit {
        deferredPruneTask?.cancel()
    }

    private var fileManager: FileManager { .default }
    private var versionRoot: URL { root.appending(path: Self.versionDirectory, directoryHint: .isDirectory) }
    private var downloadsRoot: URL { root.appending(path: Self.downloadsDirectory, directoryHint: .isDirectory) }

    private func hostFolder(_ hostID: UUID) -> URL {
        versionRoot.appending(path: hostID.uuidString.lowercased(), directoryHint: .isDirectory)
    }

    private func versionFolder(_ key: Key) -> URL {
        hostFolder(key.hostID)
            .appending(path: key.pathFolderName, directoryHint: .isDirectory)
            .appending(path: key.versionFolderName, directoryHint: .isDirectory)
    }

    // MARK: Copies

    /// The kept copy of `key`'s file, now counted as just opened by the
    /// Agent whose terminal id is `opener`; nil when none is kept.
    package func file(for key: Key, openedBy opener: String) -> URL? {
        guard isAllowed(key.hostID) else { return nil }
        let version = versionFolder(key)
        guard let file = onlyFile(in: version) else { return nil }
        guard fileSizeMatches(file, expected: key.size) else {
            removeItem(version)
            Self.log.info("Host file cache evicted corrupt copy (reason=sizeMismatch)")
            return nil
        }
        markOpened(file)
        note(opener, of: key)
        return file
    }

    /// Where to download a file called `name`. It is the caller's until
    /// `keep` takes it or `discard` removes it.
    package func newDownload(named name: String) throws -> URL {
        let folder = downloadsRoot.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try ensureDirectory(folder)
        let safeName = Self.safeFileName(name)
        let url = folder.appending(component: safeName, directoryHint: .notDirectory)
        guard url.standardizedFileURL.deletingLastPathComponent() == folder.standardizedFileURL else {
            return folder.appending(component: "file", directoryHint: .notDirectory)
        }
        return url
    }

    /// A finished download becomes `key`'s copy, opened by the Agent whose
    /// terminal id is `opener`, in place of any older version of the same
    /// path. Returns where the copy is, which may be another download's that
    /// finished first; nil when it could not be kept, and the download is
    /// then still the caller's.
    package func keep(_ download: URL, for key: Key, openedBy opener: String) -> URL? {
        guard isAllowed(key.hostID) else { return nil }
        guard fileSizeMatches(download, expected: key.size) else {
            Self.log.info(
                "Host file cache rejected download (expectedBytes=\(key.size, privacy: .public), reason=sizeMismatch)"
            )
            return nil
        }
        let version = versionFolder(key)
        if let kept = onlyFile(in: version) {
            if fileSizeMatches(kept, expected: key.size) {
                discard(download)
                markOpened(kept)
                note(opener, of: key)
                return kept
            }
            removeItem(version)
        }
        let pathFolder = version.deletingLastPathComponent()
        for older in contents(of: pathFolder) {
            removeItem(older)
        }
        let destination = version.appending(
            component: Self.safeFileName(download.lastPathComponent), directoryHint: .notDirectory)
        do {
            try ensureDirectory(version)
            try fileManager.moveItem(at: download, to: destination)
        } catch {
            Self.logFailure("keep", error)
            removeItem(version)
            return nil
        }
        discard(download)
        markOpened(destination)
        note(opener, of: key)
        prune()
        return destination
    }

    /// `data` as `key`'s copy, named `name`; nil when it could not be kept.
    package func keep(_ data: Data, named name: String, for key: Key, openedBy opener: String) -> URL? {
        guard isAllowed(key.hostID), UInt64(data.count) == key.size,
            let download = try? newDownload(named: name)
        else { return nil }
        do {
            try data.write(to: download, options: Self.writeOptions)
        } catch {
            Self.logFailure("write", error)
            discard(download)
            return nil
        }
        guard let kept = keep(download, for: key, openedBy: opener) else {
            discard(download)
            return nil
        }
        return kept
    }

    /// A download `keep` did not take, with its folder.
    package func discard(_ download: URL) {
        let folder = download.standardizedFileURL.deletingLastPathComponent()
        guard folder.deletingLastPathComponent() == downloadsRoot.standardizedFileURL else {
            return
        }
        removeItem(folder)
    }

    // MARK: Retention

    /// The Agents, by terminal id, the user closed or removed in Heeler:
    /// each copy one of them opened goes, unless another Agent opened it too.
    package func forget(openers closed: Set<String>, on hostID: UUID) {
        guard !closed.isEmpty, var paths = loadOpeners(hostID) else { return }
        var changed = false
        for (digest, agents) in paths where !agents.isDisjoint(with: closed) {
            changed = true
            let remaining = agents.subtracting(closed)
            if remaining.isEmpty {
                paths[digest] = nil
                removeItem(hostFolder(hostID).appending(path: digest, directoryHint: .isDirectory))
            } else {
                paths[digest] = remaining
            }
        }
        guard changed else { return }
        saveOpeners(paths, on: hostID)
        removeEmptyFolders()
    }

    package func retainHosts(_ hostIDs: Set<UUID>) {
        removedHosts.subtract(hostIDs)
        allowedHosts = hostIDs
        openers = openers.filter { isAllowed($0.key) }
        knownTotalBytes = nil
        scheduleDeferredPrune(reason: "retainHosts")
    }

    package func moveHost(from source: UUID, to destination: UUID) {
        guard source != destination, isAllowed(destination), let sourceOpeners = loadOpeners(source) else { return }
        var destinationOpeners = loadOpeners(destination) ?? [:]
        let destinationFolder = hostFolder(destination)
        do { try ensureDirectory(destinationFolder) } catch {
            Self.logFailure("move", error)
            return
        }
        for child in contents(of: hostFolder(source)) where isDirectory(child) {
            let digest = child.lastPathComponent
            let target = destinationFolder.appending(path: digest, directoryHint: .isDirectory)
            guard !fileManager.fileExists(atPath: target.path) else { continue }
            do { try fileManager.moveItem(at: child, to: target) } catch {
                Self.logFailure("move", error)
                continue
            }
            if let agents = sourceOpeners[digest] { destinationOpeners[digest, default: []].formUnion(agents) }
        }
        saveOpeners(destinationOpeners, on: destination)
        knownTotalBytes = nil
    }

    /// Deletes one explicitly removed Host's copies and refuses later ones for it.
    package func removeHost(_ hostID: UUID) {
        removedHosts.insert(hostID)
        allowedHosts?.remove(hostID)
        openers[hostID] = nil
        let folder = hostFolder(hostID)
        guard fileManager.fileExists(atPath: folder.path) else { return }
        removeItem(folder)
        Self.log.info("Host file cache sweep removed 1 host folder (reason=hostRemoved)")
    }

    package func removeAll() {
        deferredPruneTask?.cancel()
        deferredPruneTask = nil
        removeItem(versionRoot)
        openers = [:]
        knownTotalBytes = 0
    }

    package func diskUsage() -> Int64 {
        if let knownTotalBytes { return knownTotalBytes }
        prune()
        return knownTotalBytes ?? 0
    }

    /// Removes what an earlier run left: unknown entries, unfinished
    /// downloads and Files' old temporary copies. Then copies of Hosts no
    /// longer listed, copies past the age limit, and the least recently
    /// opened until usage is under the low-water mark.
    package func prune() {
        prune(reason: "prune")
    }

    private func scheduleDeferredPrune(reason: String) {
        deferredPruneTask?.cancel()
        deferredPruneTask = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            await self.runDeferredPrune(reason: reason)
        }
    }

    private func runDeferredPrune(reason: String) {
        deferredPruneTask = nil
        prune(reason: reason)
    }

    private func prune(reason: String) {
        deferredPruneTask?.cancel()
        deferredPruneTask = nil
        removeLegacyCopiesOnce()
        var removedHostFolders = 0
        var removedFiles = 0
        for url in contents(of: root)
        where ![Self.versionDirectory, Self.downloadsDirectory].contains(url.lastPathComponent) {
            removeItem(url)
            removedFiles += 1
        }
        for folder in contents(of: downloadsRoot) {
            let created = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate
            if created.map({ $0 < started }) ?? true {
                removeItem(folder)
                removedFiles += 1
            }
        }
        let expiry = now().addingTimeInterval(-policy.maxAge)
        var copies: [(version: URL, size: Int64, opened: Date)] = []
        for host in contents(of: versionRoot) {
            guard let hostID = UUID(uuidString: host.lastPathComponent), isAllowed(hostID), isDirectory(host)
            else {
                removeItem(host)
                removedHostFolders += 1
                continue
            }
            for pathFolder in contents(of: host) where isDirectory(pathFolder) {
                for version in contents(of: pathFolder) {
                    guard let file = onlyFile(in: version) else {
                        removeItem(version)
                        removedFiles += 1
                        continue
                    }
                    guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                        let opened = values.contentModificationDate
                    else {
                        // Keep copies whose metadata could not be read rather
                        // than treating them as expired.
                        continue
                    }
                    guard opened >= expiry else {
                        removeItem(version)
                        removedFiles += 1
                        continue
                    }
                    copies.append((version, Int64(values.fileSize ?? 0), opened))
                }
            }
        }
        var total = copies.reduce(Int64(0)) { $0 + $1.size }
        if total > policy.totalBudget {
            for copy in copies.sorted(by: { $0.opened < $1.opened }) {
                guard total > policy.lowWater else { break }
                removeItem(copy.version)
                removedFiles += 1
                total -= copy.size
            }
        }
        removeEmptyFolders()
        dropOpenersOfRemovedCopies()
        if removedHostFolders > 0 || removedFiles > 0 {
            let allowedCount = allowedHosts?.count ?? -1
            Self.log.info(
                "Host file cache sweep removed \(removedHostFolders, privacy: .public) host folders and \(removedFiles, privacy: .public) files (retained=\(allowedCount, privacy: .public), reason=\(reason, privacy: .public))"
            )
        }
        knownTotalBytes = total
    }

    // MARK: Openers

    /// A Host's openers: nil when its file is there and cannot be read now,
    /// as while the device is locked, so nothing overwrites it.
    private func loadOpeners(_ hostID: UUID) -> [String: Set<String>]? {
        if let loaded = openers[hostID] { return loaded }
        let data: Data
        do {
            data = try Data(contentsOf: hostFolder(hostID).appending(path: Self.openersFile))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            openers[hostID] = [:]
            return [:]
        } catch {
            Self.logFailure("read openers", error)
            return nil
        }
        // A file that does not decode starts over: its copies still age out.
        let decoded = (try? JSONDecoder().decode([String: [String]].self, from: data)) ?? [:]
        let paths = decoded.mapValues(Set.init)
        openers[hostID] = paths
        return paths
    }

    private func saveOpeners(_ paths: [String: Set<String>], on hostID: UUID) {
        openers[hostID] = paths
        let url = hostFolder(hostID).appending(path: Self.openersFile)
        guard !paths.isEmpty else {
            removeItem(url)
            return
        }
        do {
            let data = try JSONEncoder().encode(paths.mapValues { $0.sorted() })
            try data.write(to: url, options: Self.writeOptions)
        } catch {
            Self.logFailure("write openers", error)
        }
    }

    private func note(_ opener: String, of key: Key) {
        guard var paths = loadOpeners(key.hostID),
            paths[key.pathFolderName, default: []].insert(opener).inserted
        else { return }
        saveOpeners(paths, on: key.hostID)
    }

    /// Openers of copies that went by age, size or a removed Host.
    private func dropOpenersOfRemovedCopies() {
        openers = openers.filter { isAllowed($0.key) }
        for host in contents(of: versionRoot) {
            guard let hostID = UUID(uuidString: host.lastPathComponent), let paths = loadOpeners(hostID) else {
                continue
            }
            let present = paths.filter { isDirectory(host.appending(path: $0.key, directoryHint: .isDirectory)) }
            if present.count != paths.count { saveOpeners(present, on: hostID) }
        }
    }

    // MARK: Helpers

    private static func safeFileName(_ name: String) -> String {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            return "file"
        }
        return name
    }

    private func isAllowed(_ hostID: UUID) -> Bool {
        guard !removedHosts.contains(hostID) else { return false }
        return allowedHosts?.contains(hostID) ?? true
    }

    private func fileSizeMatches(_ url: URL, expected: UInt64) -> Bool {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size >= 0
        else { return false }
        return UInt64(size) == expected
    }

    /// The one file a version folder holds.
    private func onlyFile(in folder: URL) -> URL? {
        contents(of: folder).first { !isDirectory($0) }
    }

    /// A copy's modification date is when it was last opened, which is
    /// what the age limit and the size budget go by.
    private func markOpened(_ file: URL) {
        try? fileManager.setAttributes([.modificationDate: now()], ofItemAtPath: file.path)
    }

    /// Files' copies from before this cache, which a crash could leave in
    /// the temporary folder.
    private func removeLegacyCopiesOnce() {
        guard !removedLegacyCopies else { return }
        removedLegacyCopies = true
        removeItem(fileManager.temporaryDirectory.appending(path: "HostFiles", directoryHint: .isDirectory))
    }

    /// Path folders with no copy, then Hosts with no path folder, whose
    /// openers go with them.
    private func removeEmptyFolders() {
        for host in contents(of: versionRoot) {
            for pathFolder in contents(of: host) where isDirectory(pathFolder) && contents(of: pathFolder).isEmpty {
                removeItem(pathFolder)
            }
            guard !contents(of: host).contains(where: isDirectory) else { continue }
            removeItem(host)
            if let hostID = UUID(uuidString: host.lastPathComponent) { openers[hostID] = nil }
        }
    }

    private func ensureDirectory(_ directory: URL) throws {
        try fileManager.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: Self.protection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableRoot = root
        try? mutableRoot.setResourceValues(values)
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private func contents(of directory: URL) -> [URL] {
        (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]))
            ?? []
    }

    private func removeItem(_ url: URL) {
        do {
            try fileManager.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        } catch {
            Self.logFailure("remove", error)
        }
        knownTotalBytes = nil
    }

    private static func logFailure(_ operation: String, _ error: any Error) {
        let error = error as NSError
        log.error(
            "Host file cache \(operation, privacy: .public) failed: \(error.domain, privacy: .public) \(error.code, privacy: .public)"
        )
    }
}
