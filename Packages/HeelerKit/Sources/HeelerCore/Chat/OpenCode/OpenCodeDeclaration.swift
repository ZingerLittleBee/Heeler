import Foundation
import HeelerExtensionCore

/// What a Pane's herdr tokens say about an Agent that runs OpenCode under its
/// own name, or with its own database. herdr keeps `agent_session` for the
/// integrations it ships, and OpenCode's database can be anywhere, so a
/// launcher that wraps OpenCode says both itself, through
/// `herdr pane report-metadata --token`.
///
/// Tokens outlive the program that set them, so a declaration names the Agent
/// it is about and counts only while herdr lists that Agent in the Pane.
package struct OpenCodeDeclaration: Equatable, Sendable {
    /// The Agent that is OpenCode, as herdr lists it.
    package static let agentToken = "heeler_opencode_agent"
    /// The session it shows (`ses_…`).
    package static let sessionToken = "heeler_opencode_session"
    /// Its database, as an absolute path or one starting with `~/`. herdr
    /// cuts a token at 80 characters.
    package static let databaseToken = "heeler_opencode_db"

    private static let program = ChatProgram.opencode.rawValue

    package let agent: String
    package let sessionID: OpenCodeSessionID?
    package let database: String?

    /// Nil unless the tokens declare this very Agent. An Agent another Chat
    /// program names stays that program.
    package init?(agent: String?, tokens: [String: String]) {
        guard let agent, !agent.isEmpty, tokens[Self.agentToken] == agent,
            ChatProgram(rawValue: agent).map({ $0 == .opencode }) ?? true
        else { return nil }
        self.agent = agent
        sessionID = tokens[Self.sessionToken].flatMap(OpenCodeSessionID.init)
        database = tokens[Self.databaseToken].flatMap(Self.databasePath)
    }

    /// Whether herdr lists the Agent under a name that is not OpenCode's.
    /// herdr then refuses `agent.prompt` and `agent.send_keys` for it.
    package var hasOwnName: Bool { agent != Self.program }

    /// The session in the form herdr reports OpenCode's own.
    package var agentSession: AgentSessionInfo? {
        sessionID.map {
            AgentSessionInfo(agent: Self.program, kind: .id, source: "herdr:opencode", value: $0.rawValue)
        }
    }

    /// The path when the probe can use it. It reaches the Host's shell in
    /// single quotes (`OpenCodeProbe`).
    package static func databasePath(_ path: String) -> String? {
        guard path.hasPrefix("/") || path.hasPrefix("~/"), !path.hasSuffix("/"),
            !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return path
    }

    /// The tokens without a declaration, for an Agent it is not about.
    package static func removed(from tokens: [String: String]) -> [String: String] {
        tokens.filter { ![agentToken, sessionToken, databaseToken].contains($0.key) }
    }
}
