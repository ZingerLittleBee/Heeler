import Foundation

package enum ChatImageCandidates {
    package static let maximumSessionChecks = 16
    package static let maximumKnownFiles = 64
    package static let maximumKnownDirectories = 32

    package struct Plan: Equatable, Sendable {
        package var direct: [String]
        package var session: [String]
        package var later: [String] = []
        package var name: String?
    }

    package struct Known: Equatable, Sendable {
        package var files: [String] = []
        package var directories: [String] = []

        package init(files: [String] = [], directories: [String] = []) {
            self.files = files
            self.directories = directories
        }

        package var isFull: Bool {
            files.count >= ChatImageCandidates.maximumKnownFiles
                && directories.count >= ChatImageCandidates.maximumKnownDirectories
        }

        package mutating func add(file path: String) {
            let path = RemoteFilePath.windowsForSFTP(path)
            guard files.count < ChatImageCandidates.maximumKnownFiles, Self.accepts(path), !files.contains(path)
            else { return }
            files.append(path)
        }

        package mutating func add(directory path: String) {
            let path = RemoteFilePath.windowsForSFTP(path)
            guard directories.count < ChatImageCandidates.maximumKnownDirectories, Self.accepts(path),
                !directories.contains(path)
            else { return }
            directories.append(path)
        }

        package mutating func add(text: String, home: String?) {
            let found = ChatImageCandidates.absolutePaths(in: text, home: home)
            for path in found.files { add(file: path) }
            for path in found.directories { add(directory: path) }
        }

        private static func accepts(_ path: String) -> Bool {
            RemoteFilePath.isAcceptable(path) && !path.contains("…")
        }
    }

    package static func plan(
        written value: String, home: String?, directories: [String], known: Known
    ) -> Plan? {
        let written = value.trimmingCharacters(in: .whitespaces)
        guard !written.isEmpty, !written.contains("…") else { return nil }
        if let rooted = ChatImagePath.resolve(written, cwd: nil, home: home) {
            return Plan(direct: [rooted], session: [])
        }
        guard !written.hasPrefix("/"), !written.hasPrefix("~"), !written.hasPrefix("\\"),
            URLComponents(string: written)?.scheme == nil
        else { return nil }
        var relative = Substring(written)
        while relative.hasPrefix("./") { relative = relative.dropFirst(2) }
        let components = relative.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty, !components.contains(".."), !components.contains("."),
            ChatImagePath.hasMediaExtension(String(relative))
        else { return nil }
        let name = components.joined(separator: "/")

        var direct: [String] = []
        for directory in directories where RemoteHostPath.isAbsolute(directory) {
            let path = RemoteFilePath.windowsForSFTP(RemoteHostPath.childPath(directory, name: name))
            if RemoteFilePath.isAcceptable(path), !direct.contains(path) { direct.append(path) }
        }

        var session: [String] = []
        func add(_ path: String) {
            guard RemoteFilePath.isAcceptable(path), !direct.contains(path), !session.contains(path) else { return }
            session.append(path)
        }
        for file in known.files {
            let parts = file.split(separator: "/", omittingEmptySubsequences: true)
            if parts.count >= components.count, Array(parts.suffix(components.count)) == components {
                add(file)
            }
        }
        for directory in known.directories {
            add(RemoteHostPath.childPath(directory, name: name))
        }
        for file in known.files {
            guard let parent = RemoteHostPath.parentPath(of: file) else { continue }
            add(RemoteHostPath.childPath(parent, name: name))
        }
        return Plan(
            direct: direct, session: Array(session.prefix(maximumSessionChecks)),
            later: Array(session.dropFirst(maximumSessionChecks)), name: name)
    }

    package static func searches(_ value: String) -> Bool {
        let written = value.trimmingCharacters(in: .whitespaces)
        return !written.hasPrefix("/") && !written.hasPrefix("~")
            && ChatImagePath.resolve(written, cwd: nil, home: nil) == nil
    }

    package static func folder(of candidate: String, name: String) -> String {
        let ending = "/" + name
        if candidate.hasSuffix(ending), candidate.count > ending.count {
            return String(candidate.dropLast(ending.count))
        }
        return RemoteHostPath.parentPath(of: candidate) ?? candidate
    }

    package static func absolutePaths(in text: String, home: String?) -> (files: [String], directories: [String]) {
        guard text.contains("/") || text.contains(":\\") else { return ([], []) }
        var files: [String] = []
        var directories: [String] = []
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'`()[]{}<>|;&,="))
        let homePath = RemoteFilePath.windowsForSFTP(home ?? "")
        let isWindows = ChatWindowsPath.belowDrive(String(homePath.dropFirst())) != nil
        let words: [String] = text.prefix(4_096).components(separatedBy: separators)
        let tokens = words.flatMap { word -> [String] in
            if isWindows, let path = drivePath(startingAt: word) { return [path] }
            return word.components(separatedBy: ":")
        }
        for token in tokens where token.contains("/") {
            var word = token
            while let last = word.last, ".,!?".contains(last) { word.removeLast() }
            if word.hasPrefix("~/") {
                guard let home, RemoteHostPath.isAbsolute(home) else { continue }
                word = RemoteHostPath.childPath(home, name: String(word.dropFirst(2)))
            }
            let isDirectory = word.count > 1 && word.hasSuffix("/")
            if isDirectory { word.removeLast() }
            guard word.hasPrefix("/"), !word.hasPrefix("//"), word.dropFirst().contains("/") || isDirectory,
                !word.contains("…"),
                RemoteFilePath.isAcceptable(word)
            else { continue }
            let last = word.split(separator: "/").last.map(String.init) ?? ""
            if isDirectory || !last.dropFirst().contains(".") {
                if !directories.contains(word) { directories.append(word) }
            } else if !files.contains(word) {
                files.append(word)
            }
        }
        return (files, directories)
    }

    private static func drivePath(startingAt word: String) -> String? {
        let parts = word.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count > 1, let below = ChatWindowsPath.belowDrive("\(parts[0]):\(parts[1])") else { return nil }
        return "/\(parts[0]):\(below)"
    }
}
