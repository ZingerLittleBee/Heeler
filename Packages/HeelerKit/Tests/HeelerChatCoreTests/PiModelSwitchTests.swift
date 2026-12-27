import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore

struct PiModelSwitchTests {
    private let sonnet = PiModelSwitch.Model(provider: "anthropic", id: "sonnet", name: "Sonnet")

    @Test func requestEncodesOnlyWhatIsSet() throws {
        let both = PiModelSwitch.Request(model: sonnet, thinking: "high")
        let object = try #require(try JSONSerialization.jsonObject(with: both.json) as? [String: String])
        #expect(object == ["provider": "anthropic", "modelId": "sonnet", "thinking": "high"])
        let thinkingOnly = try #require(
            try JSONSerialization.jsonObject(with: PiModelSwitch.Request(thinking: "low").json) as? [String: String])
        #expect(thinkingOnly == ["thinking": "low"])
    }

    @Test func readParsesTheExtensionsStateFile() {
        let json = #"{"models":[{"provider":"anthropic","id":"sonnet","name":"Sonnet"},{"provider":"openai","id":"gpt"},{"provider":"anthropic","id":"sonnet","name":"Again"},{"id":"x"}],"current":{"provider":"openai","id":"gpt"},"thinking":"medium","levels":["off","high"],"canSetThinking":true}"#
        let read = PiModelSwitch.read(stdout: "HEELER_PIM_STATE\n\(json)\n")
        guard case .ready(let state) = read else {
            Issue.record("not ready: \(read)")
            return
        }
        #expect(state.models.map(\.key) == ["anthropic/sonnet", "openai/gpt"])
        #expect(state.models[1].name == "gpt")
        #expect(state.current?.key == "openai/gpt")
        #expect(state.thinking == "medium")
        #expect(state.levels == ["off", "high"])
        #expect(state.canSetThinking)
    }

    @Test func readReportsAnAbsentOrUnreadableBridge() {
        #expect(PiModelSwitch.read(stdout: "HEELER_PIM_ABSENT\n") == .absent)
        #expect(PiModelSwitch.read(stdout: "") == .unknown)
        #expect(PiModelSwitch.read(stdout: "HEELER_PIM_STATE\n{nope\n") == .unknown)
    }

    @Test func outcomeMapsTheResultFile() {
        func result(_ json: String) -> PiModelSwitch.Outcome {
            PiModelSwitch.outcome(stdout: "HEELER_PIM_RESULT\n\(json)\n")
        }
        #expect(result(#"{"ok":true}"#) == .delivered)
        #expect(result(#"{"ok":false,"code":"busy"}"#) == .busy)
        #expect(result(#"{"ok":false,"code":"not_found"}"#) == .refused(code: "not_found", reason: nil))
        #expect(result(#"{"ok":false,"code":"no_credentials","reason":"no key"}"#)
            == .refused(code: "no_credentials", reason: "no key"))
        #expect(PiModelSwitch.outcome(stdout: "HEELER_PIM_ABSENT\n") == .absent)
        #expect(PiModelSwitch.outcome(stdout: "HEELER_PIM_PENDING\n") == .unknown)
    }

    @Test func scriptsQuoteTheSessionAndPayload() {
        let script = String(decoding: PiModelSwitch.switchScript(
            sessionID: "a/b'c", request: PiModelSwitch.Request(thinking: "it's")), as: UTF8.self)
        #expect(script.contains("s='a_b_c'"))
        #expect(script.contains(#"'{"thinking":"it'\''s"}'"#))
        #expect(String(decoding: PiModelSwitch.readScript(sessionID: "abc"), as: UTF8.self).contains("s='abc'"))
    }

    @Test func aSessionFilePathNamesTheSameFilesAsItsUUID() {
        let uuid = "01a28d10-ba6f-715c-9778-c7997a425231"
        let path = "/home/user/.pi/agent/sessions/--work--/2026-12-19T06-50-13-488Z_\(uuid).jsonl"
        for program in [ChatProgram.pi, .omp] {
            let reference = ConversationReference(program: program, sessionID: path)
            #expect(PiQuestionAnswer.stem(for: reference.draftSessionID) == uuid)
            #expect(PiQuestionAnswer.stem(for: ConversationReference(program: program, sessionID: uuid).draftSessionID) == uuid)
        }
    }
}
