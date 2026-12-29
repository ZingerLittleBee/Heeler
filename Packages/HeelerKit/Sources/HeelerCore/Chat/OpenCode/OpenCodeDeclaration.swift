import Foundation
import HeelerExtensionCore

package struct OpenCodeDeclaration: Equatable, Sendable {
    package static let agentToken = "heeler_opencode_agent"
    package static let sessionToken = "heeler_opencode_session"
    package static let databaseToken = "heeler_opencode_db"

    private static let program = ChatProgram.opencode.rawValue

    package let agent: String
    package let sessionID: OpenCodeSessionID?
    package let database: String?
    package let windowsDatabase: String?

    package init?(agent: String?, tokens: [String: String]) {
        guard let agent, !agent.isEmpty, tokens[Self.agentToken] == agent,
            ChatProgram(rawValue: agent).map({ $0 == .opencode }) ?? true
        else { return nil }
        self.agent = agent
        sessionID = tokens[Self.sessionToken].flatMap(OpenCodeSessionID.init)
        database = tokens[Self.databaseToken].flatMap(Self.databasePath)
        windowsDatabase = tokens[Self.databaseToken].flatMap(Self.windowsDatabasePath)
    }

    package var hasOwnName: Bool { agent != Self.program }

    package var agentSession: AgentSessionInfo? {
        sessionID.map {
            AgentSessionInfo(agent: Self.program, kind: .id, source: "herdr:opencode", value: $0.rawValue)
        }
    }

    package static func databasePath(_ path: String) -> String? {
        guard path.hasPrefix("/") || path.hasPrefix("~/"), !path.hasSuffix("/"),
            !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return path
    }

    package static func windowsDatabasePath(_ path: String) -> String? {
        guard path.hasPrefix("~/") || path.hasPrefix("~\\") || RemoteHostPath.isWindowsAbsolute(path),
            path.last != "/", path.last != "\\",
            !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return path
    }

    package static func removed(from tokens: [String: String]) -> [String: String] {
        tokens.filter { ![agentToken, sessionToken, databaseToken].contains($0.key) }
    }
}
