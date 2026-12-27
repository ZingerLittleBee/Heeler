import Foundation
import HeelerCore

/// Droid files sessions under ~/.factory/sessions/<project>/<uuid>.jsonl.
/// A resumed session may still be filed under its original project.
package struct DroidTranscriptLocator {
    package let files: ChatHostFiles

    package static func sessionID(inHead head: Data) -> String? {
        struct Header: Decodable {
            let type, id: String
        }
        let line = head.prefix { $0 != 0x0A }
        guard let header = try? JSONDecoder().decode(Header.self, from: line),
              header.type == "session_start" else { return nil }
        return ConversationReference.canonicalUUID(header.id)
    }

    package static func reportedFolder(file: String, sessionID: String) -> String? {
        let parts = file.split(separator: "/")
        guard RemoteFilePath.isAcceptable(file), parts.count >= 4, parts[parts.count - 3] == "sessions",
              parts.last == Substring(sessionID + ".jsonl"), !file.hasSuffix("/") else { return nil }
        return String(file.dropLast(sessionID.utf8.count + ".jsonl".count + 1))
    }

    package static func projectFolder(forDirectory directory: String) -> String? {
        let path = RemoteFilePath.windowsForSFTP(RemoteHostPath.trimmingWindowsSeparators(directory))
        guard RemoteFilePath.isAcceptable(path) else { return nil }
        let named = path == directory ? path : path.replacingOccurrences(of: ":", with: "")
        return named.replacingOccurrences(of: "/", with: "-")
    }

    package func locate(sessionID: String, directories: [String], reportedFolder: String? = nil) async throws -> String {
        guard let id = ConversationReference.canonicalUUID(sessionID) else {
            throw ChatSourceUnavailable(reason: .unidentifiedSession(.droid))
        }
        if let reportedFolder {
            let path = RemoteFilePath.join(reportedFolder, id + ".jsonl")
            guard Self.reportedFolder(file: path, sessionID: id) == reportedFolder else {
                throw ChatSourceUnavailable(reason: .mismatched)
            }
            guard let status = try await files.status(path), status.kind == .regular else {
                throw ChatSourceUnavailable(reason: .notFound(searchedAll: true))
            }
            let line = try await files.firstLine(of: path, initialBytes: 1024, limit: 64 << 10)
            guard case .line(let header)? = line, Self.sessionID(inHead: header) == id else {
                throw ChatSourceUnavailable(reason: .mismatched)
            }
            return path
        }
        let home = try await files.home()
        let roots = try await files.configRoots(for: .droid, defaultRoot: RemoteFilePath.join(home, ".factory"))
        var searchedAll = true
        var mismatched = false
        let found = try await ChatHostFiles.firstAnswer(across: roots) { config -> String? in
            let sessions = RemoteFilePath.join(config, "sessions")
            var tried: Set<String> = []
            func check(_ project: String) async throws -> String? {
                let path = RemoteFilePath.join(sessions, project, id + ".jsonl")
                guard project.utf8.count <= 255, !project.contains("/"),
                      RemoteFilePath.isAcceptable(path), tried.insert(project).inserted,
                      let status = try await files.status(path), status.kind == .regular else { return nil }
                let firstLine = try await files.firstLine(of: path, initialBytes: 1024, limit: 64 << 10)
                guard case .line(let header)? = firstLine else { return nil }
                guard Self.sessionID(inHead: header) == id else {
                    mismatched = true
                    return nil
                }
                return path
            }
            for project in directories.compactMap(Self.projectFolder) {
                if let path = try await check(project) { return path }
            }
            let listing = try await files.list(.init(directory: sessions, kinds: [.directory], maximumEntries: 200))
            if listing?.truncated == true || listing?.scanIncomplete == true { searchedAll = false }
            for project in listing?.entries ?? [] {
                if let path = try await check(project.name) { return path }
            }
            return nil
        }
        guard let found else {
            throw ChatSourceUnavailable(reason: mismatched ? .mismatched : .notFound(searchedAll: searchedAll))
        }
        return found
    }

    package static func terminalSession(
        reported: String, directory: String, files: ChatHostFiles
    ) async throws -> String? {
        let locator = DroidTranscriptLocator(files: files)
        var session = reported
        var seen: Set<String> = []
        while seen.count < 8, seen.insert(session).inserted {
            let path = try await locator.locate(sessionID: session, directories: [directory])
            guard case .line(let header)? = try await files.firstLine(of: path, initialBytes: 1024, limit: 64 << 10),
                  let start = DroidSessionStart(firstLine: header) else { return nil }
            guard start.isChild else { return session }
            guard let caller = start.callingSession else { return nil }
            session = caller
        }
        return nil
    }
}

package struct DroidSessionStart: Equatable, Sendable {
    package static let byteLimit = 16 * 1024
    private static let placeholderTitles: Set<String> = ["New Session", "Generating title…", "Generating title..."]
    private static let prompt = Data(#""role":"user","content":[{"#.utf8)

    package static func mayHoldPrompt(_ head: Data) -> Bool {
        head.count >= byteLimit || head.range(of: prompt) != nil
    }

    package let id: String
    package let title: String?
    package let directory: String?
    package let isChild: Bool
    package let callingSession: String?

    package init?(firstLine: Data) {
        struct Header: Decodable {
            let type: String
            let id: String
            let title: String?
            let cwd: String?
            let lastCwd: String?
            let callingSessionId: String?
        }
        let line = firstLine.prefix { $0 != 0x0A }
        guard let header = try? JSONDecoder().decode(Header.self, from: line), header.type == "session_start",
            let id = ConversationReference.canonicalUUID(header.id)
        else { return nil }
        self.id = id
        let title = header.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = title.flatMap { $0.isEmpty || Self.placeholderTitles.contains($0) ? nil : $0 }
        directory = [header.lastCwd, header.cwd].compactMap { $0 }.first { !$0.isEmpty }
        isChild = header.callingSessionId?.isEmpty == false
        callingSession = header.callingSessionId.flatMap(ConversationReference.canonicalUUID)
    }
}
