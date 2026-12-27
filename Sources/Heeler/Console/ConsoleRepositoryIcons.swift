import CryptoKit
import HeelerChatCore
import HeelerCore
import HeelerDomain
import Observation
import UIKit

struct ConsoleRepositoryIconSource: Hashable {
    let hostID: Host.ID
    let directory: String

    init(hostID: Host.ID, directory: String) {
        self.hostID = hostID
        self.directory = RemoteFilePath.windowsForSFTP(directory)
    }

    init?(_ entry: ConsoleWorkspaceEntry) {
        guard let directory = entry.directory, !directory.isEmpty else { return nil }
        self.init(hostID: entry.hostID, directory: directory)
    }

    fileprivate var key: String { "\(hostID.uuidString)|\(directory)" }
}

@MainActor
@Observable
final class ConsoleRepositoryIcons {
    struct Record: Codable, Equatable {
        var chosen: String?
        var found: String?
        var root: String?
        var hash: String?
        var version: Int?
        var checkedAt: Date?

        var file: String? { chosen ?? found }
    }

    static let shared = ConsoleRepositoryIcons()

    private static let recordsKey = "console-list.repository-icons"
    private static let version = 2
    private static let checkInterval: TimeInterval = 24 * 60 * 60
    private static let readChunk = 256 << 10
    private nonisolated static let candidateLimit = 6

    private var records: [String: Record]
    private var images: [String: UIImage] = [:]
    @ObservationIgnored private var attempted: Set<String> = []
    @ObservationIgnored private var available = 2
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let cacheDirectory: URL

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        cacheDirectory = URL.cachesDirectory.appending(path: "RepositoryIcons", directoryHint: .isDirectory)
        records = defaults.data(forKey: Self.recordsKey)
            .flatMap { try? JSONDecoder().decode([String: Record].self, from: $0) } ?? [:]
    }

    func image(for source: ConsoleRepositoryIconSource?) -> UIImage? {
        source.flatMap { images[$0.key] }
    }

    func record(for source: ConsoleRepositoryIconSource) -> Record {
        records[source.key] ?? Record()
    }

    func root(of source: ConsoleRepositoryIconSource) -> String {
        records[source.key]?.root ?? source.directory
    }

    func load(_ source: ConsoleRepositoryIconSource, generation: UInt64?, console: ConsoleStore) async {
        let record = record(for: source)
        if images[source.key] == nil, record.file != nil,
            let image = await Self.cachedImage(at: cacheURL(source)), images[source.key] == nil
        {
            images[source.key] = image
        }
        guard let generation else { return }
        let isDue = record.checkedAt.map { Date.now.timeIntervalSince($0) > Self.checkInterval } ?? true
        guard isDue || record.version != Self.version || (record.file != nil && images[source.key] == nil)
        else { return }
        let attempt = "\(source.key)|\(generation)"
        guard !attempted.contains(attempt) else { return }
        await acquire()
        defer { release() }
        guard !Task.isCancelled, attempted.insert(attempt).inserted else { return }
        do {
            try await refresh(source, console: console)
        } catch is CancellationError {
            attempted.remove(attempt)
        } catch {}
    }

    func choose(_ file: String?, for source: ConsoleRepositoryIconSource, console: ConsoleStore) async {
        var record = record(for: source)
        record.chosen = file
        record.hash = nil
        records[source.key] = record
        persist()
        try? await refresh(source, console: console)
    }

    func thumbnail(
        _ file: String, in source: ConsoleRepositoryIconSource, console: ConsoleStore
    ) async -> UIImage? {
        guard let data = try? await read(file, in: root(of: source), on: source.hostID, console: console)
        else { return nil }
        return await ConsoleRepositoryIconArtwork.image(from: data, file: file, acceptsAnyShape: true)
    }

    func candidates(in source: ConsoleRepositoryIconSource, console: ConsoleStore) async throws -> [String] {
        let listing = try await listing(of: source, console: console)
        return await Self.sorted(listing)
    }

    private func listing(
        of source: ConsoleRepositoryIconSource, console: ConsoleStore
    ) async throws -> RepositoryImageListing {
        let listing = try await console.repositoryImages(in: source.directory, on: source.hostID)
        records[source.key, default: Record()].root = listing.root
        persist()
        return listing
    }

    private func refresh(_ source: ConsoleRepositoryIconSource, console: ConsoleStore) async throws {
        let listing = try await listing(of: source, console: console)
        let previous = record(for: source)
        let files: [RepositoryImage]
        if let chosen = previous.chosen {
            files = [listing.images.first { $0.path == chosen } ?? RepositoryImage(path: chosen)]
        } else {
            files = await Self.likely(listing)
        }
        var failure: (any Error)?
        for file in files {
            try Task.checkCancellation()
            let isShown = file.path == previous.file && images[source.key] != nil
            let isUnchanged = file.hash != nil && file.hash == previous.hash && previous.version == Self.version
            if isShown, isUnchanged {
                update(source) { _ in }
                return
            }
            let data: Data?
            do {
                data = try await read(file.path, in: listing.root, on: source.hostID, console: console)
            } catch {
                failure = error
                continue
            }
            guard let data,
                let image = await ConsoleRepositoryIconArtwork.image(
                    from: data, file: file.path, acceptsAnyShape: previous.chosen != nil)
            else { continue }
            try Task.checkCancellation()
            guard record(for: source).chosen == previous.chosen else { return }
            images[source.key] = image
            save(image, for: source)
            update(source) { record in
                if previous.chosen == nil { record.found = file.path }
                record.hash = file.hash
            }
            return
        }
        if let failure { throw failure }
        guard previous.chosen == nil, record(for: source).chosen == nil else { return }
        images[source.key] = nil
        try? FileManager.default.removeItem(at: cacheURL(source))
        update(source) { record in
            record.found = nil
            record.hash = nil
        }
    }

    private func update(_ source: ConsoleRepositoryIconSource, _ change: (inout Record) -> Void) {
        var record = record(for: source)
        change(&record)
        record.version = Self.version
        record.checkedAt = .now
        records[source.key] = record
        persist()
    }

    private func read(
        _ file: String, in root: String, on hostID: Host.ID, console: ConsoleStore
    ) async throws -> Data? {
        let reader = console.sessionFileReader(for: hostID)
        var data = Data()
        repeat {
            try Task.checkCancellation()
            guard let range = RemoteFileRange(
                relativePath: file, within: root, offset: UInt64(data.count), maxBytes: Self.readChunk,
                maximumFileSize: UInt64(RepositoryIconFinder.maximumBytes))
            else { return nil }
            let slice = try await reader(range)
            guard let length = slice.length, !slice.data.isEmpty else { return nil }
            data.append(slice.data)
            if data.count >= length { return data }
        } while data.count <= RepositoryIconFinder.maximumBytes
        return nil
    }

    private func save(_ image: UIImage, for source: ConsoleRepositoryIconSource) {
        let url = cacheURL(source)
        let directory = cacheDirectory
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? image.pngData()?.write(to: url, options: .atomic)
        }
    }

    @concurrent
    private nonisolated static func sorted(_ listing: RepositoryImageListing) async -> [String] {
        RepositoryIconFinder.sorted(listing.images, repository: name(listing.root)).map(\.path)
    }

    @concurrent
    private nonisolated static func likely(_ listing: RepositoryImageListing) async -> [RepositoryImage] {
        Array(RepositoryIconFinder.likely(listing.images, repository: name(listing.root)).prefix(candidateLimit))
    }

    private nonisolated static func name(_ root: String) -> String {
        root.split { "/\\".contains($0) }.last.map(String.init) ?? ""
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(records), forKey: Self.recordsKey)
    }

    private func cacheURL(_ source: ConsoleRepositoryIconSource) -> URL {
        let name = SHA256.hash(data: Data(source.key.utf8)).map { String(format: "%02x", $0) }.joined()
        return cacheDirectory.appending(path: "\(name).png")
    }

    private func acquire() async {
        if available > 0 {
            available -= 1
        } else {
            await withCheckedContinuation { waiting.append($0) }
        }
    }

    private func release() {
        if waiting.isEmpty {
            available += 1
        } else {
            waiting.removeFirst().resume()
        }
    }

    @concurrent
    private nonisolated static func cachedImage(at url: URL) async -> UIImage? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }
}
