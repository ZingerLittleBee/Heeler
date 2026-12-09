import CryptoKit
import Foundation
import HeelerCore

package extension AmpPluginLocation {
    private static let previousSize = 8078
    private static let previousSHA256 = "54232295c840090fc03ee053adddfae2848e24ae95f89547a28d876514def9a8"

    func installation(_ files: ChatHostFiles) async throws -> (problem: AmpChatProblem, previous: Data?) {
        let filename = "heeler-chat.js"
        let listing: RemoteFileListing?
        do {
            listing = try await files.list(.init(directory: directory, namePrefix: filename))
        } catch TransportError.hostFileUnreadable(let status) where status == 2 || status == 10 {
            return (.missing, nil)
        }
        guard let file = listing?.entries.first(where: { $0.name == filename }) else {
            if listing?.truncated == true || listing?.scanIncomplete == true { return (.unidentified, nil) }
            return (.missing, nil)
        }
        let bundled = try Self.bundledContents()
        guard file.status.kind == .regular,
            file.status.size == UInt64(bundled.count) || file.status.size == UInt64(Self.previousSize)
        else { return (.conflict, nil) }
        let bytes = try await files.read(.init(path: pluginPath, offset: 0, maxBytes: max(bundled.count, Self.previousSize)))
        guard bytes.length == UInt64(bytes.data.count) else { return (.conflict, nil) }
        if bytes.data == bundled { return (.reload, nil) }
        if bytes.data.count == Self.previousSize,
            SHA256.hash(data: bytes.data).map({ String(format: "%02x", $0) }).joined() == Self.previousSHA256 {
            return (.update, bytes.data)
        }
        return (.conflict, nil)
    }
}
