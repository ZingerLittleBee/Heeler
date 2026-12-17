import Foundation
import Testing

import HeelerCore
import HeelerCoreTestSupport
import HeelerExtensionCore

/// A launcher that runs OpenCode under its own name declares it in its
/// Pane's tokens, and `Agent` reads it as OpenCode.
@Suite("OpenCode declaration")
struct OpenCodeDeclarationTests {
    private static let session = "ses_e6a000000001Abcdefghijklmn"

    private static func tokens(agent: String, database: String? = "~/.local/share/wrapper/opencode.db") -> [String: String] {
        var tokens = [
            "heeler_opencode_agent": agent, "heeler_opencode_session": session, "summary": "Fix login",
        ]
        tokens["heeler_opencode_db"] = database
        return tokens
    }

    @Test func aDeclaredAgentReadsAsOpenCodeUnderItsOwnName() throws {
        let agent = Agent(.fixture(paneID: "w1:p1", kind: "wrapper", tokens: Self.tokens(agent: "wrapper")))

        #expect(agent.kind == "opencode")
        #expect(agent.displayName == "wrapper")
        #expect(agent.reportedKind == "wrapper")
        #expect(
            agent.agentSession
                == AgentSessionInfo(agent: "opencode", kind: .id, source: "herdr:opencode", value: Self.session))
        let declaration = try #require(agent.openCodeDeclaration)
        #expect(declaration.database == "~/.local/share/wrapper/opencode.db")
        #expect(declaration.hasOwnName)
    }

    @Test func aNameTheUserGaveWinsOverTheLaunchersOwn() {
        let agent = Agent(
            .fixture(paneID: "w1:p1", kind: "wrapper", name: "reviewer", tokens: Self.tokens(agent: "wrapper")))
        #expect(agent.displayName == "reviewer")
    }

    @Test func openCodeItselfCanDeclareOnlyItsDatabase() throws {
        let tokens = ["heeler_opencode_agent": "opencode", "heeler_opencode_db": "/srv/opencode.db"]
        let agent = Agent(.fixture(paneID: "w1:p1", kind: "opencode", tokens: tokens))

        #expect(agent.kind == "opencode")
        #expect(agent.name == nil)
        #expect(agent.agentSession == nil)
        let declaration = try #require(agent.openCodeDeclaration)
        #expect(declaration.database == "/srv/opencode.db")
        #expect(!declaration.hasOwnName)
    }

    /// herdr keeps a Pane's tokens after the program that set them ends.
    @Test(arguments: ["claude", "opencode", "another"])
    func tokensLeftByAnotherAgentAreIgnored(_ kind: String) {
        let agent = Agent(.fixture(paneID: "w1:p1", kind: kind, tokens: Self.tokens(agent: "wrapper")))

        #expect(agent.kind == kind)
        #expect(agent.agentSession == nil)
        #expect(agent.openCodeDeclaration == nil)
        #expect(agent.tokens == ["summary": "Fix login"])
    }

    @Test func anotherChatProgramCannotBeDeclaredAsOpenCode() {
        let agent = Agent(.fixture(paneID: "w1:p1", kind: "claude", tokens: Self.tokens(agent: "claude")))
        #expect(agent.kind == "claude")
        #expect(agent.openCodeDeclaration == nil)
    }

    @Test func aMalformedSessionIsNoSession() {
        var tokens = Self.tokens(agent: "wrapper")
        tokens["heeler_opencode_session"] = "ses_x'; DROP"
        let agent = Agent(.fixture(paneID: "w1:p1", kind: "wrapper", tokens: tokens))
        #expect(agent.kind == "opencode")
        #expect(agent.agentSession == nil)
    }

    @Test(arguments: ["opencode.db", "~other/opencode.db", "$HOME/opencode.db", "/data/", "/a\nb", ""])
    func aPathTheProbeCannotUseIsNoDatabase(_ path: String) {
        let declaration = OpenCodeDeclaration(agent: "wrapper", tokens: Self.tokens(agent: "wrapper", database: path))
        #expect(declaration != nil)
        #expect(declaration?.database == nil)
    }
}
