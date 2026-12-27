import Foundation
import HeelerExtensionCore
import HeelerCore

package enum PiTranscriptUnavailable: Error, Equatable, Sendable {
    case notFound(searchedAll: Bool)
    /// The reported path holds nothing yet: Pi and OMP name a session's
    /// file when it starts and write it with the first reply.
    case notWritten
    case mismatched
    case unsupportedVersion(Int)
}

/// Pi and OMP integrations normally report the exact session file. Older
/// integrations may report its UUID instead: search only the program's own
/// session root, validating the header rather than choosing the newest file.
/// On herdr-core the Agent's own environment names that root (ADR 0034), and it
/// is the one place searched, with no fallback to the Host's default.
package struct PiTranscriptLocator: Sendable {
    package let files: ChatHostFiles
    package var directoryBudget = 200

    /// `searchesEveryProject` false looks only where the Agent's directories and
    /// `sessionsRoot` say.
    package func locate(
        reference: ConversationReference, directories: [String], sessionsRoot: String? = nil,
        searchesEveryProject: Bool = true
    ) async throws -> Result<String, PiTranscriptUnavailable> {
        guard reference.program == .pi || reference.program == .omp else { return .failure(.mismatched) }
        if reference.sessionID.hasPrefix("/") {
            guard RemoteFilePath.isAcceptable(reference.sessionID), reference.sessionID.hasSuffix(".jsonl") else {
                return .failure(.mismatched)
            }
            return try await verify(path: reference.sessionID, sessionID: nil)
        }
        guard let id = ConversationReference.canonicalUUID(reference.sessionID) else { return .failure(.mismatched) }
        let home = try await files.home()
        // On herdr-core the Agent's own sessions root is the one searched.
        // Otherwise each agent directory (`PI_CODING_AGENT_DIR`): the
        // default's, then each added Account's.
        let roots: [String]
        if let sessionsRoot {
            roots = [sessionsRoot]
        } else {
            let kind: SupportedAgentKind = reference.program == .pi ? .pi : .omp
            let agentDirectories = try await files.configRoots(
                for: kind, defaultRoot: RemoteFilePath.join(home, reference.program == .pi ? ".pi" : ".omp", "agent"))
            roots = agentDirectories.map { RemoteFilePath.join($0, "sessions") }
        }
        var searchedAll = true
        var mismatch = false
        let answer = try await ChatHostFiles.firstAnswer(across: roots) {
            root -> Result<String, PiTranscriptUnavailable>? in
            switch try await search(
                root: root, id: id, home: home, reference: reference, directories: directories,
                isAgentsOwn: sessionsRoot != nil, searchesEveryProject: searchesEveryProject)
            {
            case .failure(.mismatched): mismatch = true
            case .failure(.notFound(let all)): searchedAll = searchedAll && all
            case let result: return result
            }
            return nil
        }
        if let answer { return answer }
        return .failure(mismatch ? .mismatched : .notFound(searchedAll: searchedAll))
    }

    private func search(
        root: String, id: String, home: String, reference: ConversationReference, directories: [String],
        isAgentsOwn: Bool, searchesEveryProject: Bool
    ) async throws -> Result<String, PiTranscriptUnavailable> {
        let directories = directories.map(Self.hostDirectory)
        var queue = directories.filter(RemoteFilePath.isAcceptable).map { directory in
            RemoteFilePath.join(root, Self.projectKey(directory))
        }
        // A folder from `PI_CODING_AGENT_SESSION_DIR` holds its files directly.
        if isAgentsOwn { queue.append(root) }
        // OMP also uses home-relative keys in recent releases.
        if reference.program == .omp {
            queue += directories.compactMap { Self.homeRelativeKey(forDirectory: $0, home: home) }
                .map { RemoteFilePath.join(root, $0) }
        }
        var searchedAll = searchesEveryProject
        if searchesEveryProject {
            let projects = try await files.list(
                RemoteFileListingRequest(directory: root, kinds: [.directory], maximumEntries: directoryBudget))
            queue += (projects?.entries ?? []).map { RemoteFilePath.join(root, $0.name) }
            searchedAll = !(projects?.truncated ?? false) && !(projects?.scanIncomplete ?? false)
        }
        var visited = Set<String>()
        var mismatch = false
        for directory in queue where visited.insert(directory).inserted {
            guard visited.count <= directoryBudget else {
                searchedAll = false
                break
            }
            let listing = try await files.list(
                RemoteFileListingRequest(
                    directory: directory, kinds: [.regular], nameSuffixes: ["_\(id).jsonl", "\(id).jsonl"],
                    maximumEntries: 20))
            searchedAll = searchedAll && !(listing?.truncated ?? false) && !(listing?.scanIncomplete ?? false)
            for entry in listing?.entries ?? [] {
                let path = RemoteFilePath.join(directory, entry.name)
                guard RemoteFilePath.isAcceptable(path) else { continue }
                switch try await verify(path: path, sessionID: id) {
                case .success: return .success(path)
                case .failure(.mismatched): mismatch = true
                case .failure(.unsupportedVersion(let version)): return .failure(.unsupportedVersion(version))
                case .failure(.notFound), .failure(.notWritten): break
                }
            }
        }
        return .failure(mismatch ? .mismatched : .notFound(searchedAll: searchedAll))
    }

    /// The session id the header names, read from a file's first bytes:
    /// the conversation's identity across rewrites of the header and of
    /// the title slot before it. Nil when the header is not in them whole.
    package static func sessionID(inHead head: Data) -> String? {
        PiSessionHead(inHead: head)?.id
    }

    package static func projectKey(_ directory: String) -> String {
        "--" + encoded(String(directory.dropFirst())) + "--"
    }

    package static func homeRelativeKey(forDirectory directory: String, home: String) -> String? {
        let prefix = home + "/"
        let isWindows = WindowsStagePath.windowsPath(fromSFTP: home) != nil
        guard isWindows ? directory.lowercased().hasPrefix(prefix.lowercased()) : directory.hasPrefix(prefix)
        else { return nil }
        return "-" + encoded(String(directory.dropFirst(prefix.count)))
    }

    package static func hostDirectory(_ directory: String) -> String {
        RemoteFilePath.windowsForSFTP(RemoteHostPath.trimmingWindowsSeparators(directory))
    }

    private static func encoded(_ path: String) -> String {
        path.map { $0 == "/" || $0 == "\\" || $0 == ":" ? "-" : String($0) }.joined()
    }

    /// `sessionID` is nil for a path herdr reported, which may not be
    /// written yet.
    private func verify(path: String, sessionID: String?) async throws -> Result<String, PiTranscriptUnavailable> {
        let status = try await files.status(path)
        if sessionID == nil, status == nil || (status?.kind == .regular && status?.size == 0) {
            return .failure(.notWritten)
        }
        guard let status, status.kind == .regular, (status.size ?? 0) > 0,
            let head = try await files.read(path: path, from: 0, to: 64 << 10, chunk: 64 << 10)
        else { return .failure(.notFound(searchedAll: true)) }
        // OMP 18 writes a fixed-width title slot before the session header.
        for line in JSONLLineFramer.lines(in: head).prefix(2) {
            guard let record = try? JSONDecoder().decode(JSONValue.self, from: line.data) else {
                return .failure(.mismatched)
            }
            if record["type"]?.stringValue == "title" { continue }
            guard record["type"]?.stringValue == "session",
                let id = record["id"]?.stringValue.flatMap(ConversationReference.canonicalUUID),
                sessionID == nil || sessionID == id
            else { return .failure(.mismatched) }
            // Tree ids and parents were introduced in v2; v1 cannot be
            // projected safely by the tree reducer.
            guard case .number(let number)? = record["version"], number == 2 || number == 3 else {
                let version: Int
                if case .number(let number)? = record["version"], number.isFinite, (0...1_000).contains(number) {
                    version = Int(number)
                } else {
                    version = 1
                }
                return .failure(.unsupportedVersion(version))
            }
            return .success(path)
        }
        return .failure(.mismatched)
    }

    package init(files: ChatHostFiles) {
        self.files = files
    }
}

package struct PiSessionHead: Equatable, Sendable {
    package let id: String
    package let directory: String?
    package let title: String?

    package init?(inHead head: Data) {
        self.init(lines: JSONLLineFramer.lines(in: head).prefix(2).map(\.data))
    }

    package init?(lines: [Data]) {
        var title: String?
        for line in lines.prefix(2) {
            guard let record = try? JSONDecoder().decode(JSONValue.self, from: line) else { return nil }
            if let named = record["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !named.isEmpty {
                title = named
            }
            switch record["type"]?.stringValue {
            case "title":
                continue
            case "session":
                guard let id = record["id"]?.stringValue else { return nil }
                self.id = id
                directory = record["cwd"]?.stringValue
                self.title = title
                return
            default:
                return nil
            }
        }
        return nil
    }
}
