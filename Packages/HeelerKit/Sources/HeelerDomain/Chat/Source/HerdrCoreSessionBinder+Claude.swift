import Foundation
import HeelerChatCore
import HeelerCore
import HeelerExtensionCore

enum ClaudeTerminalSession: Equatable, Sendable {
    case shown(sessionID: String, directory: String?)
    case undetermined
}

private struct ClaudeRegistryEntry: Decodable, Sendable {
    let pid: Int?
    let sessionId: String
    let procStart: String?
    let procStartFt: String?
    let cwd: String?
    let kind: String?
    let name: String?
    let jobId: String?
    let parkedJobId: String?
    let unwatched: Bool?

    private enum CodingKeys: String, CodingKey {
        case pid, sessionId, procStart, procStartFt, cwd, kind, name, jobId, parkedJobId, unwatched
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        pid = try values.decodeIfPresent(Int.self, forKey: .pid)
        sessionId = try values.decode(String.self, forKey: .sessionId)
        procStart = try values.decodeIfPresent(String.self, forKey: .procStart)
        procStartFt = try values.decodeIfPresent(String.self, forKey: .procStartFt)
        cwd = try values.decodeIfPresent(String.self, forKey: .cwd)
        kind = try? values.decodeIfPresent(String.self, forKey: .kind)
        name = try? values.decodeIfPresent(String.self, forKey: .name)
        jobId = try? values.decodeIfPresent(String.self, forKey: .jobId)
        parkedJobId = try? values.decodeIfPresent(String.self, forKey: .parkedJobId)
        unwatched = try? values.decodeIfPresent(Bool.self, forKey: .unwatched)
    }

    var isWatchedInBackground: Bool { kind == "bg" && unwatched != true }
}

private struct ClaudeAttachRecord: Decodable, Sendable {
    let pid: Int
    let procStart: String?
    let procStartFt: String?
    let surface: String?

    var titlesTerminal: Bool { surface != "bg_cli" }
}

extension HerdrCoreSessionBinder {
    private static let attachRecordLimit = 20
    private static let registryEntryLimit = 100

    func claudeSession(
        under configRoot: String, pid: String, start: String, title: String
    ) async throws -> ClaudeTerminalSession? {
        var own = try await registryEntry(under: configRoot, pid: pid)
        if let entry = own, startTime(entry.procStart, entry.procStartFt) != start { own = nil }
        if let own, own.parkedJobId == nil { return terminalSession(of: own) }

        let title = TerminalTitleGlyphs.strip(title)
        let cache = ProcessIdentityCache.current
        if let known = cache?.lookupClaudeAttachment(pid: pid, start: start), known.title == title,
            try await attachRecord(at: known.recordPath, of: pid, start: start) != nil,
            let entry = try await registryEntry(under: configRoot, pid: known.sessionPID),
            entry.isWatchedInBackground
        {
            return try await terminalSession(of: entry, parkedFrom: own, under: configRoot)
        }
        guard let (recordPath, record) = try await attachRecord(under: configRoot, pid: pid, start: start)
        else { return own.flatMap(terminalSession) }
        guard
            let entry = Self.attachedEntry(
                among: try await watchedBackgroundEntries(under: configRoot),
                title: record.titlesTerminal ? title : "", parkedJobID: own?.parkedJobId),
            let sessionPID = entry.pid
        else { return .undetermined }
        cache?.storeClaudeAttachment(
            .init(
                pid: pid, start: start, title: title, recordPath: recordPath, sessionPID: String(sessionPID)))
        return try await terminalSession(of: entry, parkedFrom: own, under: configRoot)
    }

    private func terminalSession(
        of entry: ClaudeRegistryEntry, parkedFrom own: ClaudeRegistryEntry?, under configRoot: String
    ) async throws -> ClaudeTerminalSession? {
        let shown = terminalSession(of: entry)
        guard let own, let parkedJobID = own.parkedJobId, entry.jobId == parkedJobID,
            entry.sessionId.hasPrefix(parkedJobID), let original = terminalSession(of: own),
            try await !hasTranscript(shown, under: configRoot),
            try await hasTranscript(original, under: configRoot)
        else { return shown }
        return original
    }

    private func hasTranscript(_ session: ClaudeTerminalSession?, under configRoot: String) async throws -> Bool {
        guard case .shown(let sessionID, let directory)? = session else { return false }
        let found = try await ClaudeTranscriptLocator(files: files).locate(
            sessionID: sessionID, directories: directory.map { [$0] } ?? [], searchesEveryProject: false,
            configRoot: configRoot)
        if case .success = found { return true }
        return false
    }

    private static func attachedEntry(
        among watched: [ClaudeRegistryEntry], title: String, parkedJobID: String?
    ) -> ClaudeRegistryEntry? {
        if watched.count == 1 { return watched[0] }
        let named = title.isEmpty ? [] : watched.filter { $0.name == title }
        if !named.isEmpty { return named.count == 1 ? named[0] : nil }
        guard let parkedJobID else { return nil }
        return watched.first { $0.jobId == parkedJobID }
    }

    private func terminalSession(of entry: ClaudeRegistryEntry) -> ClaudeTerminalSession? {
        ConversationReference.canonicalUUID(entry.sessionId).map {
            .shown(sessionID: $0, directory: startDirectory(entry.cwd))
        }
    }

    private func attachRecord(
        under configRoot: String, pid: String, start: String
    ) async throws -> (path: String, record: ClaudeAttachRecord)? {
        let directory = RemoteFilePath.join(configRoot, "daemon", "attach-journal")
        let listing = try await files.list(
            RemoteFileListingRequest(
                directory: directory, kinds: [.regular], nameSuffixes: [".json"],
                maximumEntries: Self.attachRecordLimit, sortOrder: .newestModifiedFirst))
        for entry in listing?.entries ?? [] {
            let path = RemoteFilePath.join(directory, entry.name)
            if let record = try await attachRecord(at: path, of: pid, start: start) { return (path, record) }
        }
        return nil
    }

    private func attachRecord(
        at path: String, of pid: String, start: String
    ) async throws -> ClaudeAttachRecord? {
        guard let record = try await decoded(ClaudeAttachRecord.self, at: path), String(record.pid) == pid,
            startTime(record.procStart, record.procStartFt) == start
        else { return nil }
        return record
    }

    private func watchedBackgroundEntries(under configRoot: String) async throws -> [ClaudeRegistryEntry] {
        let listing = try await files.list(
            RemoteFileListingRequest(
                directory: RemoteFilePath.join(configRoot, "sessions"), kinds: [.regular],
                nameSuffixes: [".json"], maximumEntries: Self.registryEntryLimit,
                sortOrder: .newestModifiedFirst))
        let pids = (listing?.entries ?? []).map { String($0.name.dropLast(".json".count)) }
            .filter { Int($0) != nil }
        return try await withThrowingTaskGroup(of: ClaudeRegistryEntry?.self) { group in
            for pid in pids {
                group.addTask { try await registryEntry(under: configRoot, pid: pid) }
            }
            var watched: [ClaudeRegistryEntry] = []
            for try await entry in group {
                if let entry, entry.isWatchedInBackground { watched.append(entry) }
            }
            return watched
        }
    }

    private func registryEntry(under configRoot: String, pid: String) async throws -> ClaudeRegistryEntry? {
        let entry = try await decoded(
            ClaudeRegistryEntry.self, at: RemoteFilePath.join(configRoot, "sessions", "\(pid).json"))
        return entry?.pid.map(String.init) == pid ? entry : nil
    }

    private func decoded<Value: Decodable>(_ type: Value.Type, at path: String) async throws -> Value? {
        let slice = try await files.read(RemoteFileRange(path: path, offset: 0, maxBytes: Self.entryLimit))
        guard slice.length != nil, slice.data.count < Self.entryLimit else { return nil }
        return try? JSONDecoder().decode(type, from: slice.data)
    }

    private func startTime(_ text: String?, _ fileTime: String?) -> String? {
        isOnWindows ? fileTime ?? text : text
    }
}
