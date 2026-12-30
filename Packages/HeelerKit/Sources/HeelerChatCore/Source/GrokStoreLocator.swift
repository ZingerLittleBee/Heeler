import Foundation
import HeelerCore

package struct GrokStoreLocator: Sendable {
    package static let fileName = "session.sqlite"
    package static let sessionsFolder = "agent-host/sessions"
    package static let sideQuestionMarker = "grok-side-question"
    package static let forkParentFile = "grok-fork"
    package static let openedMarker = "grok-last-active-at"

    package let files: ChatHostFiles

    package init(files: ChatHostFiles) {
        self.files = files
    }

    package func locate(sessionID: String, configRoot: String? = nil) async throws -> String? {
        guard let id = ConversationReference.lowercaseUUID(sessionID) else { return nil }
        return try await ChatHostFiles.firstAnswer(across: try await files.grokHomes(configRoot: configRoot)) { home in
            let path = Self.path(inHome: home, sessionID: id)
            guard RemoteFilePath.isAcceptable(path), let status = try await files.status(path),
                status.kind == nil || status.kind == .regular, status.size != 0
            else { return nil }
            return path
        }
    }

    package static func isStore(_ path: String) -> Bool { path.hasSuffix("/\(fileName)") }

    package static func namesUnifiedSession(_ sessionID: String) -> Bool {
        UUID(uuidString: sessionID).map { $0.uuid.6 >> 4 == 4 } ?? false
    }

    package static func sessions(inHome home: String) -> String { RemoteFilePath.join(home, sessionsFolder) }

    package static func path(inHome home: String, sessionID: String) -> String {
        RemoteFilePath.join(sessions(inHome: home), sessionID, fileName)
    }

    package static func folder(ofLease path: String) -> String? {
        let leases = "/agent-host/session-leases/"
        guard path.hasSuffix(".lock"), let range = path.range(of: leases, options: .backwards) else { return nil }
        let id = path[range.upperBound...].dropLast(".lock".count)
        guard ConversationReference.lowercaseUUID(String(id)) != nil else { return nil }
        return RemoteFilePath.join(sessions(inHome: String(path[..<range.lowerBound])), String(id))
    }

    package static func folder(ofStore path: String) -> String { ancestor(of: path, levels: 1) }
    package static func sessions(ofStore path: String) -> String { ancestor(of: path, levels: 2) }
    package static func home(ofStore path: String) -> String { ancestor(of: path, levels: 4) }

    private static func ancestor(of path: String, levels: Int) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false).dropLast(levels).joined(separator: "/")
    }
}

package extension ChatHostFiles {
    func grokHomes(configRoot: String?) async throws -> [String] {
        if let configRoot { return [configRoot] }
        return try await configRoots(for: .grok, defaultRoot: RemoteFilePath.join(try await home(), ".grok"))
    }

    func grokStoreFolders(inHome home: String) async throws -> [String: RemoteFileEntry] {
        let listing = try await list(
            RemoteFileListingRequest(
                directory: GrokStoreLocator.sessions(inHome: home), kinds: [.directory],
                maximumEntries: Self.listingEntryCap, maximumScanned: Self.listingScanCap,
                sortOrder: .newestModifiedFirst))
        return Dictionary(
            (listing?.entries ?? []).compactMap { entry in
                ConversationReference.lowercaseUUID(entry.name).map { ($0, entry) }
            }, uniquingKeysWith: { first, _ in first })
    }
}

package struct GrokStoreSummary: Equatable, Sendable {
    package static let fileName = "meta.json"
    package static let byteLimit = 64 * 1024

    package let id: String
    package let directory: String?
    package let title: String?
    package let isArchived: Bool
    package let updatedAt: Date?

    package init?(_ data: Data) {
        struct Meta: Decodable {
            let sessionId: String
            let title: String?
            let isArchived: Bool?
            let updatedAtMs: Double?
            let workspacePaths: [String]?
        }
        guard let meta = try? JSONDecoder().decode(Meta.self, from: data),
            let id = ConversationReference.lowercaseUUID(meta.sessionId)
        else { return nil }
        self.id = id
        directory = meta.workspacePaths?.first { !$0.isEmpty }
        let title = meta.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = title?.isEmpty == false ? title : nil
        isArchived = meta.isArchived ?? false
        updatedAt = meta.updatedAtMs.map { Date(timeIntervalSince1970: $0 / 1_000) }
    }

    package static func read(folder: String, files: ChatHostFiles) async throws -> GrokStoreSummary? {
        let data = try await files.read(
            path: RemoteFilePath.join(folder, fileName), from: 0, to: UInt64(byteLimit), chunk: byteLimit)
        return data.flatMap(GrokStoreSummary.init)
    }

    package static func readListed(folder: String, files: ChatHostFiles) async throws -> GrokStoreSummary? {
        guard RemoteFilePath.isAcceptable(folder) else { return nil }
        async let opened = files.status(RemoteFilePath.join(folder, GrokStoreLocator.openedMarker))
        async let sideQuestion = files.status(RemoteFilePath.join(folder, GrokStoreLocator.sideQuestionMarker))
        async let summary = read(folder: folder, files: files)
        guard try await opened != nil, try await sideQuestion == nil, let summary = try await summary,
            !summary.isArchived, folder.hasSuffix("/" + summary.id)
        else { return nil }
        return summary
    }
}
