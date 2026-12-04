import Foundation
import Synchronization

@testable import Heeler

/// Files under `Tests/HeelerTests/ChatFixtures/`: captured transcripts and
/// screens (see the README there for provenance and scrubbing).
///
/// The test bundle carries the directory as a folder reference. When the
/// bundle lacks it (a test run outside the app's test target), the loader
/// falls back to the source tree next to this file. A missing file throws,
/// so it fails only the test that asked for it.
enum ChatFixture {
    struct Missing: Error, CustomStringConvertible {
        let path: String
        var description: String { "Chat fixture \(path) is missing" }
    }

    private static let urlCache = Mutex<[String: URL]>([:])
    private static let dataCache = Mutex<[String: Data]>([:])
    private static let textCache = Mutex<[String: String]>([:])
    private static let linesCache = Mutex<[String: [ChatLine]]>([:])
    private static let fileNamesCache = Mutex<[String: [String]]>([:])

    static func url(_ relativePath: String) throws -> URL {
        if let cached = urlCache.withLock({ $0[relativePath] }) {
            return cached
        }
        for root in roots {
            let url = root.appending(path: relativePath)
            if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                urlCache.withLock { $0[relativePath] = url }
                return url
            }
        }
        throw Missing(path: relativePath)
    }

    static func data(_ relativePath: String) throws -> Data {
        if let cached = dataCache.withLock({ $0[relativePath] }) {
            return cached
        }
        let loaded = try Data(contentsOf: url(relativePath))
        dataCache.withLock { $0[relativePath] = loaded }
        return loaded
    }

    static func text(_ relativePath: String) throws -> String {
        if let cached = textCache.withLock({ $0[relativePath] }) {
            return cached
        }
        let loaded = String(decoding: try data(relativePath), as: UTF8.self)
        textCache.withLock { $0[relativePath] = loaded }
        return loaded
    }

    static func fileNames(in relativeDirectory: String) throws -> [String] {
        if let cached = fileNamesCache.withLock({ $0[relativeDirectory] }) {
            return cached
        }
        let names = try FileManager.default.contentsOfDirectory(
            atPath: url(relativeDirectory).path(percentEncoded: false)
        ).sorted()
        fileNamesCache.withLock { $0[relativeDirectory] = names }
        return names
    }

    static func lines(_ relativePath: String) throws -> [ChatLine] {
        if let cached = linesCache.withLock({ $0[relativePath] }) {
            return cached
        }
        let framed = JSONLLineFramer.lines(in: try data(relativePath))
        linesCache.withLock { $0[relativePath] = framed }
        return framed
    }

    /// Splits `data` at the given offsets, as a series of reads would.
    static func chunks(_ data: Data, splitAt offsets: [Int]) -> [Data] {
        var chunks: [Data] = []
        var start = 0
        for offset in offsets.sorted() where offset > start && offset < data.count {
            chunks.append(data.subdata(in: start..<offset))
            start = offset
        }
        chunks.append(data.subdata(in: start..<data.count))
        return chunks
    }

    /// Splits `data` into reads of `size` bytes.
    static func chunks(_ data: Data, size: Int) -> [Data] {
        stride(from: 0, to: data.count, by: max(1, size)).map {
            data.subdata(in: $0..<min(data.count, $0 + max(1, size)))
        }
    }

    private static let roots: [URL] = {
        var roots: [URL] = []
        if let bundled = Bundle(for: Locator.self).url(forResource: "ChatFixtures", withExtension: nil) {
            roots.append(bundled)
        }
        let source = URL(filePath: #filePath).resolvingSymlinksInPath()
        roots.append(
            source.deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "ChatFixtures", directoryHint: .isDirectory))
        return roots
    }()

    private final class Locator {}
}
