import Foundation
import HeelerChatCore
import HeelerCore

package struct AttachFile: Equatable, Identifiable, Sendable {
    package let path: String
    package let isDirectory: Bool
    package let modified: Date?

    package var id: String { path }

    package init(path: String, isDirectory: Bool = false, modified: Date? = nil) {
        self.path = path
        self.isDirectory = isDirectory
        self.modified = modified
    }
}

package enum AttachFilePathCheck {
    package enum Answer: Equatable, Sendable {
        case exists(RemoteFileStatus)
        case missing
        case unresolved
    }

    package static func check(
        _ path: String, directory: String?, home: String?, files: ChatHostFiles
    ) async throws -> Answer {
        guard let host = hostPath(path, directory: directory, home: home) else { return .unresolved }
        try Task.checkCancellation()
        guard let status = try await files.status(host) else { return .missing }
        return .exists(status)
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
