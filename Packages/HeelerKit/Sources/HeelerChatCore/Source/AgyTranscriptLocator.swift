import Foundation
import HeelerCore

/// Finds an Antigravity CLI conversation's transcript,
/// `brain/<id>/.system_generated/logs/transcript_full.jsonl` under
/// `~/.gemini/antigravity-cli`, then under each added Account's directory.
/// No environment variable is known to move that directory (agy 1.5.3 kept
/// it in place with `ANTIGRAVITY_APP_DATA_DIR` set; the binary's other
/// `ANTIGRAVITY_*` names were not tried), so on Herdr TUI another one is
/// searched only once it is an Account. On herdr-core `configRoot` is the
/// one directory searched.
///
/// The folder is named for the conversation's id, so the lookup is direct:
/// no directory is bucketed by project. Chat reads the full file, whose tool
/// arguments are JSON values; `transcript.jsonl` beside it cuts long fields
/// and encodes every argument as a string.
///
/// The folder can be there before the first message, which brings the file,
/// so a folder without it is a conversation still to start.
///
/// Subagents run in the same `agy` process and fire herdr's `PreInvocation`
/// hook with their own `conversationId` while the terminal stays in the
/// top-level conversation. A subagent's transcript begins with a
/// `SYSTEM_MESSAGE` naming its parent in `[Message] timestamp=… sender=<id>`,
/// optionally after a `SYSTEM_SDK` reminder, so locating walks `sender=<id>`
/// in the same root up to the top-level conversation's transcript.
package struct AgyTranscriptLocator: Sendable {
    package enum Failure: Error, Equatable, Sendable {
        /// No directory holds the conversation's folder.
        case notFound
        /// The conversation's folder is there without its transcript yet.
        case notWritten
    }

    /// The default directory, under the Host's home.
    package static let defaultRoot = ".gemini/antigravity-cli"

    private static let headBytes: UInt64 = 16 << 10
    private static let maximumParentHops = 8

    package let files: ChatHostFiles

    package func locate(sessionID: String, configRoot: String? = nil) async throws -> Result<String, Failure> {
        // The folder's name is the id as agy writes it: a lowercase UUID.
        guard let id = ConversationReference.canonicalUUID(sessionID) else { return .failure(.notFound) }
        let roots: [String]
        if let configRoot {
            roots = [configRoot]
        } else {
            let home = try await files.home()
            roots = try await files.configRoots(
                for: .antigravity, defaultRoot: RemoteFilePath.join(home, Self.defaultRoot))
        }
        var sawUnwritten = false
        let found = try await ChatHostFiles.firstAnswer(across: roots) { root -> String? in
            let folder = Self.folder(in: root, id: id)
            guard RemoteFilePath.isAcceptable(folder),
                let status = try await files.status(folder), status.kind == nil || status.kind == .directory
            else { return nil }
            let path = Self.transcriptPath(inFolder: folder)
            guard let file = try await files.status(path), ClaudeTranscriptLocator.isUsable(file) else {
                sawUnwritten = true
                return nil
            }
            return try await rootTranscriptPath(from: path, id: id, in: root)
        }
        if let found { return .success(found) }
        return .failure(sawUnwritten ? .notWritten : .notFound)
    }

    /// Walks `sender=<id>` in subagent opening steps up to the top-level
    /// conversation's transcript in `root`.
    private func rootTranscriptPath(
        from initialPath: String, id initialID: String, in root: String
    ) async throws -> String? {
        var currentPath = initialPath
        var visited: Set<String> = [initialID]
        for _ in 0...Self.maximumParentHops {
            guard
                let head = try await files.read(
                    path: currentPath, from: 0, to: Self.headBytes, chunk: Int(Self.headBytes))
            else { return nil }
            guard let parentID = Self.parentSessionID(inHead: head) else { return currentPath }
            guard visited.count <= Self.maximumParentHops, visited.insert(parentID).inserted else { return nil }
            let parentFolder = Self.folder(in: root, id: parentID)
            guard RemoteFilePath.isAcceptable(parentFolder),
                let status = try await files.status(parentFolder), status.kind == nil || status.kind == .directory
            else { return nil }
            let parentPath = Self.transcriptPath(inFolder: parentFolder)
            guard let file = try await files.status(parentPath), ClaudeTranscriptLocator.isUsable(file) else {
                return nil
            }
            currentPath = parentPath
        }
        return nil
    }

    /// The parent conversation's id when a transcript's opening steps are a
    /// subagent's or swarm worker's system messages (`[Message] timestamp=…
    /// sender=<id> …`). A subagent may start with a `SYSTEM_SDK` reminder
    /// before that message; a swarm worker (agy 1.5.9) can start with a
    /// `[swarm] new board message` whose `sender` is a sibling worker before
    /// step 1's `You have just started. Your assignment` from the spawner. A
    /// top-level conversation starts with `USER_INPUT` or a `/fork`
    /// checkpoint, before any subagent or worker replies to it.
    private struct OpeningStep: Decodable {
        let type: String?
        let content: String?
    }

    private static let systemMessagePreamble =
        "The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n\n<SYSTEM_MESSAGE>\n"

    package static func parentSessionID(inHead head: Data) -> String? {
        let decoder = JSONDecoder()
        var nonBoardSender: String?
        var fallbackSender: String?
        for rawLine in head.split(separator: 0x0A, omittingEmptySubsequences: true) {
            let lineData = Data(rawLine)
            let content: String?
            if let step = try? decoder.decode(OpeningStep.self, from: lineData) {
                guard step.type == "SYSTEM_MESSAGE" else { break }
                content = step.content
            } else {
                let partial = CodexJSONPrefix.repaired(lineData)
                    .flatMap { try? decoder.decode(OpeningStep.self, from: $0) }
                if let type = partial?.type {
                    guard type == "SYSTEM_MESSAGE" else { break }
                    content = partial?.content ?? Self.partialContentField(in: lineData, using: decoder)
                } else if let partialContent = Self.partialContentField(in: lineData, using: decoder),
                    partialContent.hasPrefix(Self.systemMessagePreamble)
                {
                    content = partialContent
                } else {
                    break
                }
            }
            guard let content, let marker = content.range(of: "<SYSTEM_MESSAGE>\n[Message] ") else { continue }
            let rest = content[marker.upperBound...]
            guard let contentRange = rest.range(of: " content=") else {
                let envelope = rest.prefix(128)
                if let sender = envelope.range(of: "sender=") {
                    let raw = envelope[sender.upperBound...].prefix { $0 != " " && !$0.isNewline }
                    if let id = ConversationReference.canonicalUUID(String(raw)) {
                        fallbackSender = fallbackSender ?? id
                    }
                }
                continue
            }
            let envelope = rest[..<contentRange.lowerBound]
            guard let sender = envelope.range(of: "sender=") else { continue }
            let raw = envelope[sender.upperBound...].prefix { $0 != " " && !$0.isNewline }
            guard let id = ConversationReference.canonicalUUID(String(raw)) else { continue }
            let body = rest[contentRange.upperBound...]
            if body.hasPrefix("You have just started.") {
                return id
            }
            if !body.hasPrefix("[swarm] new board message") {
                nonBoardSender = nonBoardSender ?? id
            } else {
                fallbackSender = fallbackSender ?? id
            }
        }
        return nonBoardSender ?? fallbackSender
    }

    /// Decodes a truncated top-level `"content"` JSON string prefix when an
    /// opening `SYSTEM_MESSAGE` line exceeds `headBytes`.
    private static func partialContentField(in lineData: Data, using decoder: JSONDecoder) -> String? {
        let bytes = Array(lineData)
        var i = 0
        let count = bytes.count
        while i < count, bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0D { i += 1 }
        guard i < count, bytes[i] == UInt8(ascii: "{") else { return nil }
        i += 1
        var depth = 1
        var expectKey = true
        var lastKey: String?
        while i < count {
            let b = bytes[i]
            if b == UInt8(ascii: "\"") {
                let start = i
                i += 1
                var escaped = false
                while i < count {
                    let c = bytes[i]
                    if escaped {
                        escaped = false
                    } else if c == UInt8(ascii: "\\") {
                        escaped = true
                    } else if c == UInt8(ascii: "\"") {
                        break
                    }
                    i += 1
                }
                if i < count {
                    let tokenEnd = i + 1
                    if depth == 1 {
                        if expectKey {
                            lastKey = String(bytes: bytes[(start + 1)..<i], encoding: .utf8)
                            expectKey = false
                        } else if lastKey == "content" {
                            return try? decoder.decode(String.self, from: Data(bytes[start..<tokenEnd]))
                        }
                    }
                    i = tokenEnd
                } else {
                    if depth == 1, !expectKey, lastKey == "content" {
                        return decodeTruncatedJSONString(bytes[(start + 1)...], using: decoder)
                    }
                    return nil
                }
            } else if b == UInt8(ascii: "{") || b == UInt8(ascii: "[") {
                if depth == 1 { lastKey = nil }
                depth += 1
                i += 1
            } else if b == UInt8(ascii: "}") || b == UInt8(ascii: "]") {
                depth -= 1
                if depth <= 0 { return nil }
                i += 1
            } else if b == UInt8(ascii: ","), depth == 1 {
                expectKey = true
                lastKey = nil
                i += 1
            } else {
                i += 1
            }
        }
        return nil
    }

    private static func decodeTruncatedJSONString(_ body: ArraySlice<UInt8>, using decoder: JSONDecoder) -> String? {
        var slice = Array(body)
        // Drop any incomplete trailing UTF-8 sequence.
        if let last = slice.last, last >= 0x80 {
            var cut = slice.count
            while cut > 0, (slice[cut - 1] & 0xC0) == 0x80 { cut -= 1 }
            if cut > 0, slice[cut - 1] >= 0xC0 { cut -= 1 }
            slice.removeSubrange(cut..<slice.count)
        }
        // Drop any incomplete trailing escape (`\`, `\u`, `\u123`, or lone high surrogate).
        var end = slice.count
        var backslashes = 0
        var scan = end
        while scan > 0, slice[scan - 1] == UInt8(ascii: "\\") {
            backslashes += 1
            scan -= 1
        }
        if backslashes % 2 == 1 {
            end -= 1
        } else if end >= 2 {
            // Check for incomplete `\uXXXX` (2..5 bytes at tail).
            for tailLen in 2...min(5, end) {
                let start = end - tailLen
                if slice[start] == UInt8(ascii: "\\"), slice[start + 1] == UInt8(ascii: "u") {
                    var prefixSlashes = 0
                    var s = start
                    while s > 0, slice[s - 1] == UInt8(ascii: "\\") {
                        prefixSlashes += 1
                        s -= 1
                    }
                    if prefixSlashes % 2 == 0 {
                        end = start
                        break
                    }
                }
            }
        }
        // Drop a trailing unmatched high UTF-16 surrogate (`\uD800`..`\uDBFF`).
        if end >= 6, slice[end - 6] == UInt8(ascii: "\\"), slice[end - 5] == UInt8(ascii: "u"),
            let hex = String(bytes: slice[(end - 4)..<end], encoding: .ascii),
            let scalar = UInt16(hex, radix: 16), (0xD800...0xDBFF).contains(scalar)
        {
            var prefixSlashes = 0
            var s = end - 6
            while s > 0, slice[s - 1] == UInt8(ascii: "\\") {
                prefixSlashes += 1
                s -= 1
            }
            if prefixSlashes % 2 == 0 {
                end -= 6
            }
        }
        var wrapped = Data(capacity: end + 2)
        wrapped.append(UInt8(ascii: "\""))
        wrapped.append(contentsOf: slice[..<end])
        wrapped.append(UInt8(ascii: "\""))
        return try? decoder.decode(String.self, from: wrapped)
    }

    /// `<root>/brain/<id>`.
    package static func folder(in root: String, id: String) -> String {
        RemoteFilePath.join(root, "brain", id)
    }

    /// The full transcript in a conversation's folder.
    package static func transcriptPath(inFolder folder: String) -> String {
        RemoteFilePath.join(folder, ".system_generated", "logs", "transcript_full.jsonl")
    }

    /// The conversation id in a path from `transcriptPath(inFolder:)`.
    package static func sessionID(ofTranscript path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 5, parts[parts.count - 5] == "brain" else { return nil }
        return ConversationReference.canonicalUUID(String(parts[parts.count - 4]))
    }

    /// The directory a transcript at `transcriptPath(inFolder:)` is under,
    /// which also holds agy's prompt log.
    package static func root(ofTranscript path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false).dropLast(5).joined(separator: "/")
    }

    package init(files: ChatHostFiles) {
        self.files = files
    }
}
