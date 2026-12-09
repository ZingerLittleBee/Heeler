import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport
import HeelerExtensionCore

@MainActor
@Suite("Agent detail surface settings")
struct AgentDetailSurfaceSettingsTests {
    @Test func defaultsToTheTerminal() {
        let defaults = InMemoryUserDefaults()

        #expect(AgentDetailSurfaceSettings(defaults: defaults).preferred == .terminal)
    }

    @Test func chosenSurfaceIsRememberedAcrossLaunches() {
        let defaults = InMemoryUserDefaults()
        let settings = AgentDetailSurfaceSettings(defaults: defaults)

        settings.select(.chat)

        #expect(settings.preferred == .chat)
        #expect(AgentDetailSurfaceSettings(defaults: defaults).preferred == .chat)

        settings.select(.terminal)

        #expect(AgentDetailSurfaceSettings(defaults: defaults).preferred == .terminal)
    }

    @Test func unknownStoredSurfaceFallsBackToTheTerminal() {
        let defaults = InMemoryUserDefaults()
        defaults.set("timeline", forKey: "agent.detail-surface")

        #expect(AgentDetailSurfaceSettings(defaults: defaults).preferred == .terminal)
    }

    @Test func reselectingTheCurrentSurfaceWritesNothing() {
        let defaults = InMemoryUserDefaults()
        let settings = AgentDetailSurfaceSettings(defaults: defaults)

        settings.select(.terminal)

        #expect(defaults.object(forKey: "agent.detail-surface") == nil)
    }
}

@Suite("Agent Chat availability")
struct AgentChatAvailabilityTests {
    private func agent(kind: String) -> Agent {
        Agent(AgentInfo.fixture(paneID: "w1:p1", kind: kind))
    }

    @Test(arguments: [
        ("claude", ChatProgram.claude), ("codex", .codex), ("pi", .pi), ("omp", .omp), ("grok", .grok),
        ("opencode", .opencode), ("droid", .droid),
    ])
    func supportedProgramsOfferChatOnPOSIXHosts(kind: String, program: ChatProgram) {
        #expect(AgentChatAvailability.program(for: agent(kind: kind), platform: .posix) == program)
        #expect(AgentChatAvailability.mayOfferChat(for: agent(kind: kind)))
    }

    /// Kinds Chat has no program for.
    @Test(arguments: ["gemini", "cursor", "Claude", ""])
    func otherProgramsNeverOfferChat(kind: String) {
        #expect(AgentChatAvailability.program(for: agent(kind: kind), platform: .posix) == nil)
        #expect(!AgentChatAvailability.mayOfferChat(for: agent(kind: kind)))
    }

    /// A program whose case lands before its adapter is not offered yet.
    @Test func aProgramWithoutAnAdapterNeverOffersChat() {
        let hasAdapter: (ChatProgram) -> Bool = { $0 != .codex }

        #expect(
            AgentChatAvailability.program(for: agent(kind: "codex"), platform: .posix, hasAdapter: hasAdapter) == nil)
        #expect(!AgentChatAvailability.mayOfferChat(for: agent(kind: "codex"), hasAdapter: hasAdapter))
        #expect(
            AgentChatAvailability.program(for: agent(kind: "claude"), platform: .posix, hasAdapter: hasAdapter)
                == .claude)
        #expect(AgentChatAvailability.mayOfferChat(for: agent(kind: "claude"), hasAdapter: hasAdapter))
    }

    /// Unknown is not POSIX: the entry stays hidden until the Host says.
    @Test(arguments: [HostPlatform?.none, .some(.nativeWindows)])
    func chatNeedsAHostKnownToBePOSIX(platform: HostPlatform?) {
        #expect(AgentChatAvailability.program(for: agent(kind: "claude"), platform: platform) == nil)
        #expect(AgentChatAvailability.program(for: agent(kind: "codex"), platform: platform) == nil)
    }
}
