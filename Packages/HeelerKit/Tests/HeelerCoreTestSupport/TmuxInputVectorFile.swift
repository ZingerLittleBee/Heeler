import Foundation

/// The shared tmux input vectors from `plugin/test-vectors/tmux-input-v1.json`
/// (ADR 0045's input measurements), bundled into the test target as a
/// resource. Byte strings are hex.
package struct TmuxInputVectorFile: Decodable, Sendable {
    package let description: String
    package let keys: [Key]
    package let runs: [Run]
    package let texts: [Text]
    package let literal: [Arrival]
    package let pasteTexts: [Text]
    package let pastes: [Paste]
    package let oneShot: [OneShot]

    package struct Key: Decodable, Sendable {
        /// keytest.py's name for the key.
        package let name: String
        /// xterm's encoding of the key, as a desktop terminal sends it.
        package let desktop: String
        /// The same key in other forms the terminal view may send it in.
        package let alternates: [String]?
        /// Heeler's tmux name for it, or nil when Heeler types it as `text`.
        package let key: String?
        package let extended: Bool?
        package let text: String?
    }

    package struct Run: Decodable, Sendable {
        package let version: String
        package let extendedKeys: String
        package let extendedKeysFormat: String?
        package let program: String
        package let paneKeyMode: String
        package let sources: [String]
        /// What the program read for the desktop's key, by the key's name.
        package let read: [String: String]
        /// What it read for Heeler's `send-keys`, where that differed.
        package let heelerRead: [String: String]
        /// What it read for tmux's own name of a key Heeler names otherwise.
        package let otherNameRead: [String: String]
    }

    package struct Text: Decodable, Sendable {
        package let name: String
        package let text: String
        package let argument: String
    }

    package struct Arrival: Decodable, Sendable {
        package let version: String
        package let extendedKeys: String
        package let name: String
        package let exact: Bool
        package let received: String?
        package let source: String
    }

    package struct Paste: Decodable, Sendable {
        package let version: String
        package let bracketedPaste: Bool
        package let flags: String
        package let name: String
        package let exact: Bool
        package let source: String
    }

    package struct OneShot: Decodable, Sendable {
        package let version: String
        package let argument: String
        package let received: String
        package let source: String
    }

    private final class BundleToken {}

    package static func load() throws -> TmuxInputVectorFile {
        guard
            let url = HeelerCoreTestResources.testVectorURL(
                named: "tmux-input-v1", in: Bundle(for: BundleToken.self))
        else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSDebugDescriptionErrorKey: "tmux-input-v1.json"])
        }
        return try JSONDecoder().decode(TmuxInputVectorFile.self, from: Data(contentsOf: url))
    }

    package static func bytes(_ hex: String) -> Data {
        var bytes = Data()
        var index = hex.startIndex
        while index < hex.endIndex, let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) {
            if let byte = UInt8(hex[index..<next], radix: 16) { bytes.append(byte) }
            index = next
        }
        return bytes
    }
}
