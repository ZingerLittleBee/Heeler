import Foundation

import HeelerCore
import HeelerExtensionCore

/// The shared herdr-core frame vectors from `plugin/test-vectors/`, bundled
/// into the test target as a resource. Captured from a fixture core; every case
/// names its capture.
package struct HerdrCoreVectorFile: Decodable, Sendable {
    package let provisional: Bool
    package let coreVersion: String
    package let coreCommit: String
    package let hello: Hello
    package let frames: [FrameCase]
    package let exchanges: [Exchange]
    package let errors: [ErrorCase]
    package let events: [EventCase]
    package let eventFrames: [EventFrames]

    package struct Hello: Decodable, Sendable {
        package let name: String
        package let source: String
        package let reply: String
    }

    package struct FrameCase: Decodable, Sendable {
        package let name: String
        package let source: String
        package let bytes: String
    }

    package struct Exchange: Decodable, Sendable {
        package let name: String
        package let source: String
        package let method: String
        package let params: JSONValue
        package let result: JSONValue
        package let requestFrame: String
        package let replyFrame: String
    }

    package struct ErrorCase: Decodable, Sendable {
        package let name: String
        package let source: String
        package let kind: String
        package let line: String
    }

    package struct EventCase: Decodable, Sendable {
        package let name: String
        package let source: String
        package let line: String
    }

    package struct EventFrames: Decodable, Sendable {
        package let name: String
        package let source: String
        package let bytes: String
        package let lines: Int
    }

    /// Every case's name and source, across the file's sections.
    package var allCases: [(name: String, source: String)] {
        [(hello.name, hello.source)]
            + frames.map { ($0.name, $0.source) }
            + exchanges.map { ($0.name, $0.source) }
            + errors.map { ($0.name, $0.source) }
            + events.map { ($0.name, $0.source) }
            + eventFrames.map { ($0.name, $0.source) }
    }

    package func exchange(_ name: String) throws -> Exchange {
        guard let exchange = exchanges.first(where: { $0.name == name }) else {
            throw CocoaError(.coderValueNotFound, userInfo: [NSDebugDescriptionErrorKey: name])
        }
        return exchange
    }

    package func event(_ name: String) throws -> Data {
        guard let event = events.first(where: { $0.name == name }) else {
            throw CocoaError(.coderValueNotFound, userInfo: [NSDebugDescriptionErrorKey: name])
        }
        return Data(event.line.utf8)
    }

    package func error(_ name: String) throws -> ErrorCase {
        guard let error = errors.first(where: { $0.name == name }) else {
            throw CocoaError(.coderValueNotFound, userInfo: [NSDebugDescriptionErrorKey: name])
        }
        return error
    }

    package static let shared: HerdrCoreVectorFile = {
        do {
            return try JSONDecoder().decode(HerdrCoreVectorFile.self, from: fileData())
        } catch {
            fatalError("shared herdr-core vectors failed to load: \(error)")
        }
    }()

    /// The scrubbed capture from a native Windows core (#586).
    package static let windows: HerdrCoreVectorFile = {
        do {
            return try JSONDecoder().decode(
                HerdrCoreVectorFile.self, from: fileData(named: "herdr-core-frames-windows-v1"))
        } catch {
            fatalError("Windows herdr-core vectors failed to load: \(error)")
        }
    }()

    package static func fileData(named name: String = "herdr-core-frames-v1") throws -> Data {
        guard
            let url = HeelerCoreTestResources.testVectorURL(
                named: name, in: Bundle(for: BundleLocator.self))
        else {
            throw CocoaError(
                .fileNoSuchFile, userInfo: [NSFilePathErrorKey: "\(name).json"])
        }
        return try Data(contentsOf: url)
    }

    /// Exact bytes from a vector's hex string.
    package static func bytes(hex: String) -> Data {
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else {
                fatalError("invalid hex in a herdr-core vector: \(hex[index..<next])")
            }
            data.append(byte)
            index = next
        }
        return data
    }

    private final class BundleLocator {}
}
