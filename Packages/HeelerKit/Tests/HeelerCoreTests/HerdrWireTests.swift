import Foundation
import Testing

@testable import HeelerCore
import HeelerCoreTestSupport
import HeelerExtensionCore

// Pure wire-format tests: no sshd, no sockets. Response fixtures mirror
// herdr 0.7.5 (protocol 17) server responses.
@Suite struct HerdrWireTests {
    @Test func requestLineHasEnvelopeShapeAndTrailingNewline() throws {
        let line = try HerdrWire.requestLine(id: "req-1", method: "agent.list")

        #expect(line.hasSuffix("\n"))
        #expect(!line.dropLast().contains("\n"))
        let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        let envelope = try #require(object)
        #expect(envelope["id"] as? String == "req-1")
        #expect(envelope["method"] as? String == "agent.list")
        #expect((envelope["params"] as? [String: Any])?.isEmpty == true)
        #expect(envelope.count == 3)
    }

    @Test func pingResultDecodesLeniently() throws {
        // Live capture; "type" and "capabilities" are unknown fields to us.
        let line = #"{"id":"req-1","result":{"type":"pong","version":"0.7.5","protocol":17,"capabilities":{"live_handoff":true,"detached_server_daemon":true}}}"#

        let pong = try HerdrWire.decodeResult(
            PongResponse.self, fromResponseLine: Data(line.utf8), requestID: "req-1")

        #expect(pong.version == "0.7.5")
        #expect(pong.protocolVersion == 17)
    }

    @Test func agentListResponseMapsToDomainAgents() throws {
        // Live capture, trimmed to one agent; unknown fields left in place.
        let line = #"{"id":"req-1","result":{"type":"agent_list","agents":[{"terminal_id":"term_656c59f7b902d1e","agent":"codex","terminal_title":"✳ GoDrop","terminal_title_stripped":"GoDrop","agent_status":"working","workspace_id":"w3","tab_id":"w3:t2","pane_id":"w3:pB","focused":false,"cwd":"/Users/u/GoDrop","foreground_cwd":"/Users/u/GoDrop","revision":5}]}}"#

        let result = try HerdrWire.decodeResult(
            AgentListResponse.self, fromResponseLine: Data(line.utf8), requestID: "req-1")

        let expected = Agent(
            terminalID: "term_656c59f7b902d1e",
            kind: "codex",
            title: "GoDrop",
            status: .working,
            workspaceID: "w3",
            tabID: "w3:t2",
            paneID: "w3:pB",
            cwd: "/Users/u/GoDrop",
            revision: 5,
            terminalTitle: "✳ GoDrop",
            terminalTitleStripped: "GoDrop",
            foregroundCwd: "/Users/u/GoDrop"
        )
        #expect(result.agents.map(Agent.init) == [expected])
    }

    @Test func agentMappingDegradesMissingWireFields() throws {
        // herdr's API has no stability guarantee: nullable wire fields must
        // degrade in the domain mapping, never drop the Agent.
        let json = #"{"terminal_id":"t","agent_status":"haunted","workspace_id":"w","tab_id":"w:t","pane_id":"w:p","focused":false,"revision":0}"#

        let agent = Agent(try JSONDecoder().decode(AgentInfo.self, from: Data(json.utf8)))

        #expect(agent.kind == "unknown")
        #expect(agent.name == nil)
        #expect(agent.displayName == "unknown")
        #expect(agent.title == "")
        #expect(agent.terminalTitle == nil && agent.terminalTitleStripped == nil && agent.paneTitle == nil)
        #expect(agent.tokens.isEmpty && agent.stateLabels.isEmpty && agent.stateChangeSeq == nil)
        #expect(agent.cwd == "")
        #expect(agent.foregroundCwd == nil)
        // An unrecognized status survives with its raw value intact.
        #expect(agent.status == AgentStatus(rawValue: "haunted"))
    }

    @Test func agentMappingPreservesForegroundDirectorySeparatelyFromLaunchDirectory() throws {
        let json = #"{"terminal_id":"t","agent_status":"idle","workspace_id":"w","tab_id":"w:t","pane_id":"w:p","focused":false,"revision":1,"cwd":"/launch","foreground_cwd":"/current"}"#

        let agent = Agent(try JSONDecoder().decode(AgentInfo.self, from: Data(json.utf8)))

        #expect(agent.cwd == "/launch")
        #expect(agent.foregroundCwd == "/current")
    }

    @Test func agentMappingResolvesNameWithDisplayAgentPrecedence() throws {
        // `herdr agent start testbash` shape: unrecognized program, but the
        // server reports a meaningful name (#41).
        let json = #"{"terminal_id":"t","display_agent":"testbash","name":"agent-3","agent_status":"working","workspace_id":"w","tab_id":"w:t","pane_id":"w:p","focused":false,"revision":1}"#

        let agent = Agent(try JSONDecoder().decode(AgentInfo.self, from: Data(json.utf8)))

        #expect(agent.name == "testbash")
        #expect(agent.displayName == "testbash")
        #expect(agent.kind == "unknown")
    }

    @Test func agentMappingFallsBackToWireNameThenKind() throws {
        let named = #"{"terminal_id":"t","name":"agent-3","agent_status":"working","workspace_id":"w","tab_id":"w:t","pane_id":"w:p","focused":false,"revision":1}"#
        let detectedOnly = #"{"terminal_id":"t","agent":"claude","agent_status":"working","workspace_id":"w","tab_id":"w:t","pane_id":"w:p","focused":false,"revision":1}"#

        let namedAgent = Agent(try JSONDecoder().decode(AgentInfo.self, from: Data(named.utf8)))
        let detectedAgent = Agent(
            try JSONDecoder().decode(AgentInfo.self, from: Data(detectedOnly.utf8)))

        #expect(namedAgent.displayName == "agent-3")
        // A recognized agent without a server-reported name renders as today.
        #expect(detectedAgent.name == nil)
        #expect(detectedAgent.displayName == "claude")
    }

    @Test func agentMappingTreatsEmptyWireNamesAsMissing() throws {
        let json = #"{"terminal_id":"t","agent":"codex","display_agent":"","name":"","agent_status":"working","workspace_id":"w","tab_id":"w:t","pane_id":"w:p","focused":false,"revision":1}"#

        let agent = Agent(try JSONDecoder().decode(AgentInfo.self, from: Data(json.utf8)))

        #expect(agent.name == nil)
        #expect(agent.displayName == "codex")
    }

    @Test func agentMappingFallsBackToRawTitleAndStripsSpinnerGlyphs() throws {
        let json = #"{"terminal_id":"t","agent":"claude","terminal_title":"⠐ Fix","agent_status":"working","workspace_id":"w","tab_id":"w:t","pane_id":"w:p","focused":true,"revision":1}"#

        let agent = Agent(try JSONDecoder().decode(AgentInfo.self, from: Data(json.utf8)))

        // The raw terminal title still backfills a missing stripped title,
        // but agent spinner glyphs are shaved off either way.
        #expect(agent.title == "Fix")
        #expect(agent.terminalTitle == "⠐ Fix")
        #expect(agent.terminalTitleStripped == "Fix")
    }

    @Test func agentMappingPreservesSidebarMetadataAndLegacyTitleBehavior() throws {
        let json = #"""
            {"terminal_id":"t","agent":"claude","terminal_title":"◑ ✳ Fix",
             "terminal_title_stripped":"✳ Fix","title":"Manual pane title",
             "tokens":{"pin_icon":"📌","custom":"**literal**"},"state_labels":{"working":"Busy"},
             "state_change_seq":42,"agent_status":"working","workspace_id":"w",
             "tab_id":"w:t","pane_id":"opaque-pane","focused":true,"revision":1}
            """#
        let agent = Agent(try JSONDecoder().decode(AgentInfo.self, from: Data(json.utf8)))
        #expect(agent.title == "Fix")
        #expect(agent.terminalTitle == "◑ ✳ Fix")
        #expect(agent.terminalTitleStripped == "✳ Fix")
        #expect(agent.paneTitle == "Manual pane title")
        #expect(agent.tokens == ["pin_icon": "📌", "custom": "**literal**"])
        #expect(agent.stateLabels == ["working": "Busy"])
        #expect(agent.stateChangeSeq == 42)
    }

    @Test func sidebarTitleFallbackStripsOneSeparatedGlyphOnly() {
        for (raw, expected) in [
            ("◑ ✳ Fix", "✳ Fix"), ("◑Fix", "◑Fix"), (" ● Fix ", "● Fix"),
            ("⠋ Fix", "Fix"), ("◑", ""), ("  Fix  ", "Fix"),
        ] {
            let info = AgentInfo(agentStatus: .idle, focused: false, paneID: "p", revision: 0,
                                 tabID: "t", terminalID: "terminal", workspaceID: "w", terminalTitle: raw)
            #expect(Agent(info).terminalTitle == raw)
            #expect(Agent(info).terminalTitleStripped == expected)
        }
        let empty = AgentInfo(agentStatus: .idle, focused: false, paneID: "p", revision: 0,
                              tabID: "t", terminalID: "terminal", workspaceID: "w",
                              terminalTitle: "◑ Fix", terminalTitleStripped: "")
        #expect(Agent(empty).terminalTitleStripped == "")
        #expect(Agent(empty).title == "")
    }

    @Test func errorEnvelopeThrowsHerdrAPIError() throws {
        let line = #"{"id":"req-1","error":{"code":404,"message":"no such method"}}"#

        #expect(throws: HerdrAPIError(code: "404", message: "no such method")) {
            try HerdrWire.decodeResult(
                PongResponse.self, fromResponseLine: Data(line.utf8), requestID: "req-1")
        }
    }

    @Test func stringErrorCodeIsAccepted() throws {
        let line = #"{"id":"req-1","error":{"code":"not_found","message":"gone"}}"#

        #expect(throws: HerdrAPIError(code: "not_found", message: "gone")) {
            try HerdrWire.decodeResult(
                PongResponse.self, fromResponseLine: Data(line.utf8), requestID: "req-1")
        }
    }

    @Test func errorEnvelopeWithBlankIDStillThrowsAPIError() throws {
        // Live capture: herdr 0.8.0 answers a request it could not parse with
        // id "" — the error must surface as the server's rejection, not an
        // id-mismatch complaint that leaves the caller without the payload.
        // One request per connection makes the empty id attributable to the
        // sole in-flight request on that connection (#177).
        let line =
            #"{"id":"","error":{"code":"invalid_request","message":"invalid request: missing field `source` at line 1 column 123"}}"#

        #expect(
            throws: HerdrAPIError(
                code: "invalid_request",
                message: "invalid request: missing field `source` at line 1 column 123")
        ) {
            try HerdrWire.decodeResult(
                PongResponse.self, fromResponseLine: Data(line.utf8), requestID: "req-1")
        }
    }

    @Test func blankIDErrorIsNotReportedAsIDMismatch() throws {
        // Regression guard for #177: the empty-id path must fail with the
        // server's error, never TransportError.malformedResponse("response id …").
        let line =
            #"{"id":"","error":{"code":"invalid_request","message":"invalid request: missing field `source` at line 1 column 123"}}"#

        do {
            _ = try HerdrWire.decodeResult(
                PongResponse.self, fromResponseLine: Data(line.utf8), requestID: "req-1")
            Issue.record("expected empty-id error envelope to throw")
        } catch is HerdrAPIError {
            // expected
        } catch {
            Issue.record("empty-id error must surface as HerdrAPIError, got \(error)")
        }
    }

    @Test func mismatchedErrorIDStillThrowsAPIError() throws {
        // herdr 0.8.0 to 0.9.1 answer events.subscribe probe failures with a
        // derived id (`<requestID>:sub:<index>:probe`) that does not echo the
        // request id; 0.9.2 and later echo it. Same fallback as empty-id: the
        // error is the actionable part.
        let line =
            #"{"id":"req-1:sub:0:probe","error":{"code":"pane_not_found","message":"pane not found"}}"#

        #expect(
            throws: HerdrAPIError(code: "pane_not_found", message: "pane not found")
        ) {
            try HerdrWire.decodeResult(
                PongResponse.self, fromResponseLine: Data(line.utf8), requestID: "req-1")
        }
    }

    @Test func matchedSuccessResponseIsUnaffectedByErrorFallback() throws {
        // AC #177: normal id-correlated success responses still require an
        // exact id match and still return the decoded result.
        let line =
            #"{"id":"req-1","result":{"type":"pong","version":"0.8.0","protocol":19}}"#

        let pong = try HerdrWire.decodeResult(
            PongResponse.self, fromResponseLine: Data(line.utf8), requestID: "req-1")

        #expect(pong.version == "0.8.0")
        #expect(pong.protocolVersion == 19)
    }

    @Test func matchedErrorResponseStillThrowsAPIError() throws {
        // AC #177: a correctly correlated error envelope is unchanged.
        let line =
            #"{"id":"req-1","error":{"code":"agent_not_found","message":"no such agent"}}"#

        #expect(
            throws: HerdrAPIError(code: "agent_not_found", message: "no such agent")
        ) {
            try HerdrWire.decodeResult(
                PongResponse.self, fromResponseLine: Data(line.utf8), requestID: "req-1")
        }
    }

    @Test func blankIDSuccessResultIsStillRejected() throws {
        // Empty id is only a fallback for *error* envelopes. A success with
        // id "" is not attributable as a normal result and stays malformed.
        let line = #"{"id":"","result":{"type":"pong","version":"0.8.0","protocol":19}}"#

        #expect(throws: TransportError.self) {
            try HerdrWire.decodeResult(
                PongResponse.self, fromResponseLine: Data(line.utf8), requestID: "req-1")
        }
    }

    @Test func responseIDMismatchIsMalformed() throws {
        let line = #"{"id":"someone-else","result":{"version":"0.7.5","protocol":17}}"#

        #expect(throws: TransportError.self) {
            try HerdrWire.decodeResult(
                PongResponse.self, fromResponseLine: Data(line.utf8), requestID: "req-1")
        }
    }

    @Test func missingResultAndErrorIsMalformed() throws {
        let line = #"{"id":"req-1"}"#

        #expect(throws: TransportError.self) {
            try HerdrWire.decodeResult(
                PongResponse.self, fromResponseLine: Data(line.utf8), requestID: "req-1")
        }
    }

    @Test func nonJSONResponseIsMalformed() throws {
        let line = "bash: line 1: herdr: command not found"

        #expect(throws: TransportError.self) {
            try HerdrWire.decodeResult(
                PongResponse.self, fromResponseLine: Data(line.utf8), requestID: "req-1")
        }
    }
}
