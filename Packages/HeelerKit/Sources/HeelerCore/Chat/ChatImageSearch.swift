import Foundation

package struct ChatImageSearch: Equatable, Sendable {
    package struct Match: Hashable, Sendable, Identifiable {
        package let path: String
        package let folder: String
        package let size: UInt64?
        package let modified: Date?

        package var id: String { path }

        package init(path: String, folder: String, size: UInt64? = nil, modified: Date? = nil) {
            self.path = path
            self.folder = folder
            self.size = size
            self.modified = modified
        }
    }

    package struct Folder: Equatable, Sendable, Identifiable {
        package enum Result: Equatable, Sendable {
            case absent
            case noAccess
            case noAnswer
        }

        package let path: String
        package let file: String
        package let result: Result

        package var id: String { file }

        package init(path: String, file: String, result: Result) {
            self.path = path
            self.file = file
            self.result = result
        }
    }

    package var name: String
    package var matches: [Match]
    package var folders: [Folder]
    package var unchecked: [String]
    package var base: String?
    package var home: String?

    package init(
        name: String, matches: [Match] = [], folders: [Folder] = [], unchecked: [String] = [],
        base: String? = nil, home: String? = nil
    ) {
        self.name = name
        self.matches = matches
        self.folders = folders
        self.unchecked = unchecked
        self.base = base
        self.home = home
    }

    package var unanswered: Int {
        folders.filter { $0.result == .noAnswer }.count
    }

    package var pending: Int {
        unchecked.count + unanswered
    }

    package func shown(_ path: String) -> String {
        if let base, !base.isEmpty, base != "/", path.hasPrefix(base + "/") {
            return String(path.dropFirst(base.count + 1))
        }
        return RemoteHostPath.abbreviatingHome(path, home: home)
    }

    package func source(of match: Match) -> String {
        RemoteHostPath.childPath(shown(match.folder), name: name)
    }
}
