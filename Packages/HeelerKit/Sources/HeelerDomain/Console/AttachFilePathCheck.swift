import Foundation
import HeelerChatCore
import HeelerCore

package enum AttachFilePathCheck {
    package static func exists(
        _ path: String, directory: String?, home: String?, files: ChatHostFiles
    ) async throws -> Bool? {
        guard let host = hostPath(path, directory: directory, home: home) else { return nil }
        try Task.checkCancellation()
        return try await files.status(host) != nil
    }

    package static func hostPath(_ path: String, directory: String?, home: String?) -> String? {
        let written = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        let resolved: String
        if written.hasPrefix("/") {
            resolved = written
        } else if let rooted = ChatImagePath.resolve(written, cwd: directory, home: home) {
            resolved = rooted
        } else {
            return nil
        }
        let host = RemoteFilePath.windowsForSFTP(resolved)
        return RemoteFilePath.isAcceptable(host) ? host : nil
    }

    package static func droppingFragments(of paths: [String]) -> [String] {
        paths.filter { path in
            !paths.contains { other in
                other != path && (other.hasPrefix(path + "/") || other.hasSuffix("/" + path))
            }
        }
    }
}
