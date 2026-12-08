import Foundation
import Testing

@testable import HeelerCore
import HeelerCoreTestSupport

@MainActor
@Suite("Agent input mode settings")
struct AgentInputModeSettingsTests {
    @Test func defaultsToComposer() {
        let defaults = InMemoryUserDefaults()

        let settings = AgentInputModeSettings(defaults: defaults)

        #expect(settings.mode == .composer)
        #expect(!settings.isDirect)
    }

    @Test func selectionPersistsAcrossStoreInstances() {
        let defaults = InMemoryUserDefaults()
        let settings = AgentInputModeSettings(defaults: defaults)

        settings.select(.direct)

        #expect(AgentInputModeSettings(defaults: defaults).mode == .direct)
        #expect(AgentInputModeSettings(defaults: defaults).isDirect)
    }

    @Test func unknownStoredOptionFallsBackToComposer() {
        let defaults = InMemoryUserDefaults()
        defaults.set("keys-mode", forKey: "agent-input-mode")

        #expect(AgentInputModeSettings(defaults: defaults).mode == .composer)
    }

    @Test func everyModeIsOfferedInAStableOrder() {
        #expect(AgentInputMode.allCases == [.composer, .direct])
        #expect(AgentInputMode.allCases.map(\.segmentTitle) == ["Composer", "Keyboard"])
    }
}
