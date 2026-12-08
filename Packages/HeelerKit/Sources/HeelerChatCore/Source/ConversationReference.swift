import Foundation
import HeelerExtensionCore
import HeelerCore

/// The conversation an Agent's herdr session record names: which program
/// wrote it and the session id its transcript is filed under.
///
/// herdr reports `agent_session` through the official integration hooks.
/// Chat binds by the exact source/agent pair of a program's
/// `ChatSessionNaming` and never parses `source`. Claude/Codex use UUID ids;
/// Pi/OMP also report absolute transcript paths; Grok Build uses lowercase
/// UUIDv7 ids and OpenCode its own `ses_` ids. A value is validated before
/// it becomes a path, path component or query argument.
package struct ConversationReference: Hashable, Sendable {
    package let program: ChatProgram
    /// The id the program's naming accepted (a canonical UUID for Claude,
    /// Codex, Pi and OMP, Grok Build's id and an OpenCode session id as
    /// reported), or Pi/OMP's validated absolute JSONL path. Paths are read
    /// directly, never interpolated into an exec command.
    package let sessionID: String

    /// Whether the two name one conversation: the same reference, or Pi's or Oh My
    /// Pi's id and the file named for it, which its extension's label gives once a
    /// launch has given the id (ADR 0034).
    package func namesSameSession(as other: ConversationReference) -> Bool {
        guard program == other.program else { return false }
        if sessionID == other.sessionID { return true }
        guard program.sessionNaming.acceptsTranscriptPath else { return false }
        return Self.file(sessionID, isNamedFor: other.sessionID) || Self.file(other.sessionID, isNamedFor: sessionID)
    }

    /// The UUID ending a Pi or Oh My Pi session file's name.
    package static func piSession(inFileName name: String) -> String? {
        guard name.hasSuffix(".jsonl") else { return nil }
        let stem = name.dropLast(".jsonl".count)
        guard stem.count >= 36 else { return nil }
        return ConversationReference.canonicalUUID(String(stem.suffix(36)))
    }

    /// Pi can report a UUID first and then the absolute file named for it.
    package var draftSessionID: String {
        guard program.sessionNaming.acceptsTranscriptPath, sessionID.hasPrefix("/"),
              let leaf = sessionID.split(separator: "/").last,
              let id = Self.piSession(inFileName: String(leaf)), Self.file(sessionID, isNamedFor: id)
        else { return sessionID }
        return id
    }

    /// Whether a Pi or Oh My Pi session file carries this session's name.
    package static func file(_ file: String, isNamedFor session: String) -> Bool {
        guard let name = file.split(separator: "/").last else { return false }
        return name == "\(session).jsonl" || name.hasSuffix("_\(session).jsonl")
    }

    package enum Resolution: Hashable, Sendable {
        case bound(ConversationReference)
        /// herdr has no session for the Agent yet. Codex reports one only
        /// after the first prompt.
        case noSession
        /// A session from another program, or of a kind Chat cannot read.
        case unsupported
        /// The right program, but the value is not a session id Chat can
        /// look up, such as a Codex thread name after `resume <name>`.
        case unidentified
    }

    package static func resolve(_ session: AgentSessionInfo?) -> Resolution {
        guard let session else { return .noSession }
        guard
            let program = ChatProgram.allCases.first(where: {
                $0.sessionNaming.source == session.source && $0.sessionNaming.agent == session.agent
            })
        else { return .unsupported }
        let naming = program.sessionNaming
        if naming.acceptsTranscriptPath, session.kind == .path {
            let path = RemoteFilePath.windowsForSFTP(session.value)
            guard RemoteFilePath.isAcceptable(path), path.hasSuffix(".jsonl") else {
                return .unidentified
            }
            return .bound(ConversationReference(program: program, sessionID: path))
        }
        guard session.kind == .id else { return .unsupported }
        guard let sessionID = naming.sessionID(session.value) else { return .unidentified }
        return .bound(ConversationReference(program: program, sessionID: sessionID))
    }

    /// The UUID's lowercased hyphenated text, or nil for anything else.
    /// UUID-based lookup uses lowercase file ids.
    package static func canonicalUUID(_ text: String) -> String? {
        guard text.utf8.count == 36, let uuid = UUID(uuidString: text) else { return nil }
        return uuid.uuidString.lowercased()
    }

    /// The text unchanged when it is a lowercase UUID of any version. Grok Build
    /// keeps a session it was given with `-s` under that id as given, as Heeler
    /// starts it on herdr-core (ADR 0034).
    package static func lowercaseUUID(_ text: String) -> String? {
        guard
            text.utf8.count == 36,
            text.wholeMatch(of: /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/) != nil
        else { return nil }
        return text
    }

    /// The text unchanged when it is a lowercase UUIDv7, the only id Grok
    /// Build creates, or nil. It is never lowercased: Grok names the session
    /// folder and `sessionId` with the id as given, so another case would
    /// name a folder it never wrote.
    package static func lowercaseUUIDv7(_ text: String) -> String? {
        guard
            text.utf8.count == 36,
            text.wholeMatch(of: /[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}/) != nil
        else { return nil }
        return text
    }

    package init(program: ChatProgram, sessionID: String) {
        self.program = program
        self.sessionID = sessionID
    }
}

/// How herdr names one program's sessions, and which values Chat accepts as
/// its id.
package struct ChatSessionNaming: Sendable {
    /// `agent_session.source`, matched exactly.
    package var source: String
    /// `agent_session.agent`, matched exactly.
    package var agent: String
    /// The id Chat files the conversation under, or nil; validated before it
    /// becomes a path, path component or query argument. A transcript's link
    /// to the session it continues in is checked the same way.
    package var sessionID: @Sendable (String) -> String?
    /// Whether herdr may report an absolute `.jsonl` transcript path.
    package var acceptsTranscriptPath: Bool

    package init(
        source: String,
        agent: String,
        sessionID: @escaping @Sendable (String) -> String?,
        acceptsTranscriptPath: Bool
    ) {
        self.source = source
        self.agent = agent
        self.sessionID = sessionID
        self.acceptsTranscriptPath = acceptsTranscriptPath
    }
}

package extension ChatProgram {
    /// How herdr names this program's sessions. No two programs share a
    /// source/agent pair.
    var sessionNaming: ChatSessionNaming {
        switch self {
        case .claude:
            ChatSessionNaming(
                source: "herdr:claude", agent: "claude", sessionID: ConversationReference.canonicalUUID,
                acceptsTranscriptPath: false)
        case .devin:
            ChatSessionNaming(source: "herdr:devin", agent: "devin", sessionID: DevinSession.id, acceptsTranscriptPath: false)
        case .droid:
            ChatSessionNaming(
                source: "herdr:droid", agent: "droid", sessionID: ConversationReference.canonicalUUID,
                acceptsTranscriptPath: false)
        case .amp:
            ChatSessionNaming(
                source: "heeler:amp", agent: "amp", sessionID: AmpChatConnection.threadID,
                acceptsTranscriptPath: false)
        case .codex:
            ChatSessionNaming(
                source: "herdr:codex", agent: "codex", sessionID: ConversationReference.canonicalUUID,
                acceptsTranscriptPath: false)
        case .pi:
            ChatSessionNaming(
                source: "herdr:pi", agent: "pi", sessionID: ConversationReference.canonicalUUID,
                acceptsTranscriptPath: true)
        case .omp:
            ChatSessionNaming(
                source: "herdr:omp", agent: "omp", sessionID: ConversationReference.canonicalUUID,
                acceptsTranscriptPath: true)
        case .grok:
            ChatSessionNaming(
                source: "herdr:grok", agent: "grok", sessionID: ConversationReference.lowercaseUUIDv7,
                acceptsTranscriptPath: false)
        case .agy:
            // herdr names the program `antigravity_cli` and reports the
            // conversation's id, the name of its folder under `brain`.
            ChatSessionNaming(
                source: "herdr:antigravity_cli", agent: "agy", sessionID: ConversationReference.canonicalUUID,
                acceptsTranscriptPath: false)
        case .opencode:
            ChatSessionNaming(
                source: "herdr:opencode", agent: "opencode", sessionID: { OpenCodeSessionID($0)?.rawValue },
                acceptsTranscriptPath: false)
        }
    }
}
