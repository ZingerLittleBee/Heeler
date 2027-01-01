import Foundation

/// The operating system family a Host's SSH server runs on. Chat reads Agent
/// transcripts through POSIX paths only, so it needs to know before offering
/// itself; the transport learns the answer while it connects.
package enum HostPlatform: Sendable, Equatable {
    case posix
    case nativeWindows
}

/// What kind of file system object a Host path is.
package enum RemoteFileKind: Sendable, Hashable {
    case regular
    case directory
    case symlink
    case other
}

/// The metadata SFTP reports for one Host path. Any field may be missing
/// when the server omits it. There is no inode, so a follower checks file
/// identity by content, and the modification time is whole seconds.
package struct RemoteFileStatus: Sendable, Equatable {
    package let kind: RemoteFileKind?
    package let size: UInt64?
    package let modificationTime: UInt32?

    package init(kind: RemoteFileKind?, size: UInt64?, modificationTime: UInt32? = nil) {
        self.kind = kind
        self.size = size
        self.modificationTime = modificationTime
    }
}

/// One name in a Host directory, with the attributes the listing reported.
/// A symlink lists as `.symlink`; `fileStatus(atPath:)` follows it.
package struct RemoteFileEntry: Sendable, Equatable {
    package let name: String
    package let status: RemoteFileStatus

    package init(name: String, status: RemoteFileStatus) {
        self.name = name
        self.status = status
    }
}

/// Which entries of one directory a listing keeps. The Host filters while it
/// reads, so a directory of thousands of rollouts costs only the matches.
package enum RemoteFileListingSortOrder: Sendable, Equatable {
    case nameAscending
    case newestModifiedFirst
}

package struct RemoteFileListingRequest: Sendable, Equatable {
    package let directory: String
    package let kinds: Set<RemoteFileKind>
    package let namePrefix: String?
    package let nameSuffixes: [String]
    package let nameContains: String?
    package let maximumEntries: Int
    package let maximumScanned: Int
    package let sortOrder: RemoteFileListingSortOrder

    package init(
        directory: String,
        kinds: Set<RemoteFileKind> = [],
        namePrefix: String? = nil,
        nameSuffixes: [String] = [],
        nameContains: String? = nil,
        maximumEntries: Int = 500,
        maximumScanned: Int = 5_000,
        sortOrder: RemoteFileListingSortOrder = .nameAscending
    ) {
        self.directory = directory
        self.kinds = kinds
        self.namePrefix = namePrefix
        self.nameSuffixes = nameSuffixes
        self.nameContains = nameContains
        self.maximumEntries = maximumEntries
        self.maximumScanned = maximumScanned
        self.sortOrder = sortOrder
    }
}

/// The entries of one directory that matched a listing request.
package struct RemoteFileListing: Sendable, Equatable {
    package let entries: [RemoteFileEntry]
    /// More entries matched than the request's `maximumEntries`.
    package let truncated: Bool
    /// The directory was not read to its end, so a missing match proves
    /// nothing.
    package let scanIncomplete: Bool

    package init(entries: [RemoteFileEntry], truncated: Bool = false, scanIncomplete: Bool = false) {
        self.entries = entries
        self.truncated = truncated
        self.scanIncomplete = scanIncomplete
    }
}

/// Rules for the paths Chat sends to a Host. A transcript path is built from
/// a home directory and identifiers the Agent reported, so it is checked in
/// the app before any channel opens: absolute, no `.` or `..` components,
/// no NUL or control characters.
package enum RemoteFilePath {
    package static func isAcceptable(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.utf8.count <= 4_096 else { return false }
        if path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return false
        }
        return !path.split(separator: "/", omittingEmptySubsequences: true)
            .contains(where: { $0 == "." || $0 == ".." })
    }

    /// A native Windows drive path in the form SFTP opens there, `/C:/Users/me`,
    /// which also passes ``isAcceptable(_:)`` (herdr compatibility). Anything else
    /// stays as it is, so a value that is no path or a UNC path stays refused.
    package static func windowsForSFTP(_ path: String) -> String {
        let characters = Array(path.prefix(3))
        guard characters.count == 3, characters[0].isASCII, characters[0].isLetter, characters[1] == ":",
            characters[2] == "\\" || characters[2] == "/"
        else { return path }
        return "/" + path.replacingOccurrences(of: "\\", with: "/")
    }

    /// Joins path components onto an absolute directory.
    package static func join(_ directory: String, _ components: String...) -> String {
        var path = directory
        for component in components {
            if !path.hasSuffix("/") { path += "/" }
            path += component
        }
        return path
    }
}

package struct HostFileHandoff: Sendable, Equatable {
    package enum Outcome: Sendable, Equatable {
        case absent
        case answered(Data)
        case pending
    }

    package let folderUnderHome: String
    package let marker: String
    package let request: String
    package let result: String
    package let contents: Data
    package let patience: Duration

    package init(
        folderUnderHome: String, marker: String, request: String, result: String, contents: Data, patience: Duration
    ) {
        self.folderUnderHome = folderUnderHome
        self.marker = marker
        self.request = request
        self.result = result
        self.contents = contents
        self.patience = patience
    }
}
