import CryptoKit
import HeelerChatCore
import HeelerCore
import HeelerDomain
import ImageIO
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
        var searchedAt: Date?
        var readAt: Date?

        var file: String? { chosen ?? found }
    }

    struct Candidate: Identifiable, Equatable {
        let file: String
        let rank: Int?
        let size: UInt64

        var id: String { file }
    }

    static let shared = ConsoleRepositoryIcons()

    nonisolated static let imageSuffixes = [".png", ".jpg", ".jpeg", ".webp", ".ico"]
    nonisolated static let maximumBytes = 256 << 10
    private nonisolated static let recordsKey = "console-list.repository-icons"
    private nonisolated static let searchInterval: TimeInterval = 7 * 24 * 60 * 60
    private nonisolated static let readInterval: TimeInterval = 24 * 60 * 60
    private nonisolated static let folders = [
        "", "public", "static", "assets", "app", "src/app", "src/assets", "resources", "images", "docs",
        "web/public", "apps/web/public",
    ]
    private nonisolated static let names = [
        "apple-touch-icon", "app-icon", "appicon", "icon", "logo", "favicon",
    ]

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

    func load(_ source: ConsoleRepositoryIconSource, generation: UInt64?, console: ConsoleStore) async {
        let record = record(for: source)
        if images[source.key] == nil, record.file != nil {
            let url = cacheURL(source)
            if let image = await Self.cachedImage(at: url) { images[source.key] = image }
        }
        guard let generation else { return }
        let now = Date.now
        let readsAgain = record.readAt.map { now.timeIntervalSince($0) > Self.readInterval } ?? true
        let searches = record.file == nil
            && (record.searchedAt.map { now.timeIntervalSince($0) > Self.searchInterval } ?? true)
        guard searches || (record.file != nil && (readsAgain || images[source.key] == nil)) else { return }
        let attempt = "\(source.key)|\(generation)|\(record.file ?? "")"
        guard !attempted.contains(attempt) else { return }
        await acquire()
        defer { release() }
        guard !Task.isCancelled, attempted.insert(attempt).inserted else { return }
        if let file = record.file {
            if let image = await read(file, in: source, console: console) {
                store(image, for: source)
            }
        } else {
            await find(source, console: console)
        }
    }

    func choose(_ file: String?, for source: ConsoleRepositoryIconSource, console: ConsoleStore) async {
        var record = record(for: source)
        record.chosen = file
        records[source.key] = record
        persist()
        if let file = record.file {
            if let image = await read(file, in: source, console: console) { store(image, for: source) }
        } else {
            images[source.key] = nil
            try? FileManager.default.removeItem(at: cacheURL(source))
            await find(source, console: console)
        }
    }

    func read(_ file: String, in source: ConsoleRepositoryIconSource, console: ConsoleStore) async -> UIImage? {
        guard let range = RemoteFileRange(
            relativePath: file, within: source.directory, maxBytes: Self.maximumBytes + 1)
        else { return nil }
        return try? await Self.decode(range, read: console.sessionFileReader(for: source.hostID))
    }

    func candidates(in source: ConsoleRepositoryIconSource, console: ConsoleStore) async throws -> [Candidate] {
        let files = console.chatHostFiles(for: source.hostID)
        var found: [Candidate] = []
        for folder in Self.folders {
            try Task.checkCancellation()
            let listing: RemoteFileListing?
            do {
                listing = try await files.list(
                    RemoteFileListingRequest(
                        directory: folder.isEmpty
                            ? source.directory : RemoteFilePath.join(source.directory, folder),
                        kinds: [.regular], nameSuffixes: Self.imageSuffixes, maximumEntries: 60))
            } catch TransportError.hostFileUnreadable {
                continue
            }
            for entry in listing?.entries ?? [] {
                guard let size = entry.status.size, size > 0, size <= UInt64(Self.maximumBytes) else { continue }
                found.append(
                    Candidate(
                        file: folder.isEmpty ? entry.name : "\(folder)/\(entry.name)",
                        rank: Self.rank(entry.name), size: size))
            }
        }
        return found.enumerated().sorted {
            let ranks = ($0.element.rank ?? Int.max, $1.element.rank ?? Int.max)
            return ranks.0 == ranks.1 ? $0.offset < $1.offset : ranks.0 < ranks.1
        }.map(\.element)
    }

    private static func rank(_ name: String) -> Int? {
        let stem = (name as NSString).deletingPathExtension.lowercased()
        return names.firstIndex { stem == $0 || stem.hasPrefix("\($0)-") || stem.hasPrefix("\($0)_") }
    }

    private func find(_ source: ConsoleRepositoryIconSource, console: ConsoleStore) async {
        guard let candidates = try? await candidates(in: source, console: console) else { return }
        var record = record(for: source)
        record.searchedAt = .now
        for candidate in candidates.filter({ $0.rank != nil }).prefix(4) {
            guard !Task.isCancelled else { return }
            guard let image = await read(candidate.file, in: source, console: console),
                (0.75...1.34).contains(image.size.width / max(image.size.height, 1))
            else { continue }
            record.found = candidate.file
            records[source.key] = record
            store(image, for: source)
            return
        }
        records[source.key] = record
        persist()
    }

    private func store(_ image: UIImage, for source: ConsoleRepositoryIconSource) {
        images[source.key] = image
        records[source.key, default: Record()].readAt = .now
        persist()
        let url = cacheURL(source)
        let directory = cacheDirectory
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? image.pngData()?.write(to: url, options: .atomic)
        }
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

    @concurrent
    private nonisolated static func decode(
        _ range: RemoteFileRange, read: SessionFileReader
    ) async throws -> UIImage? {
        let slice = try await read(range)
        guard let length = slice.length,
            length == UInt64(slice.data.count), length <= UInt64(maximumBytes),
            let source = CGImageSourceCreateWithData(
                slice.data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            CGImageSourceGetStatus(source) == .statusComplete
        else { return nil }
        let sizes = (0..<min(CGImageSourceGetCount(source), 16)).compactMap { index -> (index: Int, width: Int)? in
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...4096).contains(width),
                let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...4096).contains(height)
            else { return nil }
            return (index, width)
        }
        guard let largest = sizes.max(by: { $0.width < $1.width }),
            let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, largest.index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 144,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
        else { return nil }
        return UIImage(cgImage: thumbnail)
    }
}
