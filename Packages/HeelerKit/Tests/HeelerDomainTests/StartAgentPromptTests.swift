import Foundation
import Testing

import HeelerCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport

/// New Agent's optional Prompt field (#989): what reaches `agent.start`.
@MainActor
@Suite("New Agent first prompt", .timeLimit(.minutes(1)))
struct StartAgentPromptTests {
    private let host = Host.fixture(address: "a.example")

    @MainActor
    private final class Launches {
        var requests: [AgentLaunchRequest] = []
    }

    private func form(
        _ kind: SupportedAgentKind, recording launches: Launches
    ) async -> StartAgentStore {
        let form = StartAgentStore(
            hosts: [host],
            workspaces: { _ in [] },
            existingAgentNames: { _ in [] },
            discoverAgentKinds: { _ in [kind] },
            remoteHome: { _ in "/home/dev" },
            start: { request, _, _ in
                launches.requests.append(request)
                throw TransportError.cancelled
            },
            awaitAgentVisible: { _ in },
            recents: RecentLaunchStore(defaults: InMemoryUserDefaults()))
        form.selectedHostID = host.id
        await form.discoverAgents()
        form.launchTarget = .newWorkspace
        return form
    }

    @Test(arguments: [
        (SupportedAgentKind.claude, ["--", "fix the tests"]),
        (.codex, ["--", "fix the tests"]),
        (.gemini, ["--prompt-interactive", "fix the tests"]),
    ])
    func thePromptFollowsTheArguments(kind: SupportedAgentKind, expected: [String]) async throws {
        let launches = Launches()
        let form = await form(kind, recording: launches)
        form.arguments = "--model fast"
        form.prompt = "fix the tests"

        #expect(form.offersPrompt)
        await form.submit()

        #expect(try #require(launches.requests.last).arguments == ["--model", "fast"] + expected)
    }

    @Test func aPromptNeedsNoQuotingAndGoesAsOneLine() async throws {
        let launches = Launches()
        let form = await form(.claude, recording: launches)
        form.prompt = "  -v isn't \"verbose\" here\r\n\n\tcheck $HOME  \n"

        await form.submit()

        #expect(
            try #require(launches.requests.last).arguments
                == ["--", "-v isn't \"verbose\" here check $HOME"])
    }

    /// herdr refuses an argument holding any of these, which pasted terminal
    /// output can carry.
    @Test func controlCharactersAreDroppedAndEmojiKept() async throws {
        let launches = Launches()
        let form = await form(.claude, recording: launches)
        form.prompt = "\u{1B}[31mred\u{1B}[0m\u{0} a\u{7F}b\u{9B}c \u{1F469}\u{200D}\u{1F4BB}"

        await form.submit()

        #expect(
            try #require(launches.requests.last).arguments
                == ["--", "[31mred[0m abc \u{1F469}\u{200D}\u{1F4BB}"])
    }

    @Test func aBlankPromptAddsNothing() async throws {
        let launches = Launches()
        let form = await form(.claude, recording: launches)
        form.prompt = " \n\t "

        await form.submit()

        #expect(try #require(launches.requests.last).arguments.isEmpty)
    }

    @Test func anAgentWithNoKnownWayGetsNoPrompt() async throws {
        let launches = Launches()
        let form = await form(.amp, recording: launches)
        form.prompt = "left over from another Agent"

        #expect(!form.offersPrompt)
        await form.submit()

        #expect(try #require(launches.requests.last).arguments.isEmpty)
    }
}
