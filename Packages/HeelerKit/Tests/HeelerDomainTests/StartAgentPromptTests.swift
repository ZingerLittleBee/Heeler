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
        var staged: [String] = []
        var stagingFails = false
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
            recents: RecentLaunchStore(defaults: InMemoryUserDefaults()),
            stagePrompt: { text, _ in
                if launches.stagingFails { throw TransportError.cancelled }
                launches.staged.append(text)
                return "/tmp/heeler.test/prompt.md"
            })
        form.selectedHostID = host.id
        await form.discoverAgents()
        form.launchTarget = .newWorkspace
        return form
    }

    @Test(arguments: [
        (SupportedAgentKind.claude, ["--", "fix the tests"]),
        (.codex, ["--", "fix the tests"]),
        (.pi, ["--", "fix the tests"]),
        (.omp, ["--", "fix the tests"]),
        (.gemini, ["--prompt-interactive=fix the tests"]),
        (.qwen, ["--prompt-interactive=fix the tests"]),
        (.antigravity, ["--prompt-interactive=fix the tests"]),
        (.qodercli, ["--prompt-interactive=fix the tests"]),
        (.copilot, ["--interactive=fix the tests"]),
        (.opencode, ["--prompt=fix the tests"]),
        (.kilo, ["--prompt=fix the tests"]),
        (.devin, ["--", "fix the tests"]),
        (.droid, ["fix the tests"]),
        (.hermes, ["chat", "--query=fix the tests"]),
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

    @Test func aGeminiPromptStartingWithADashUsesInlineFlagValue() async throws {
        let launches = Launches()
        let form = await form(.gemini, recording: launches)
        form.prompt = "- fix X\n- add tests"

        await form.submit()

        #expect(
            try #require(launches.requests.last).arguments
                == ["--prompt-interactive=- fix X - add tests"])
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

    @Test(arguments: [SupportedAgentKind.pi, .omp])
    func aPromptStartingWithAtIsSavedForAgentsThatReadItAsAFile(kind: SupportedAgentKind) async throws {
        let launches = Launches()
        let form = await form(kind, recording: launches)
        form.prompt = "@notes.md summarize\nthis"

        await form.submit()

        #expect(launches.staged == ["@notes.md summarize\nthis"])
        #expect(
            try #require(launches.requests.last).arguments
                == ["--", "Read /tmp/heeler.test/prompt.md and follow the instructions in it."])
    }

    @Test func aDashPromptIsSavedForDroidAndInlineForDevin() async throws {
        let droid = Launches()
        let droidForm = await form(.droid, recording: droid)
        droidForm.prompt = "- fix X\n- add tests"
        await droidForm.submit()
        #expect(droid.staged == ["- fix X\n- add tests"])
        #expect(
            try #require(droid.requests.last).arguments
                == ["Read /tmp/heeler.test/prompt.md and follow the instructions in it."])

        let devin = Launches()
        let devinForm = await form(.devin, recording: devin)
        devinForm.prompt = "- fix X"
        await devinForm.submit()
        #expect(devin.staged.isEmpty)
        #expect(try #require(devin.requests.last).arguments == ["--", "- fix X"])
    }

    @Test func aPromptStartingWithAtGoesInlineForClaude() async throws {
        let launches = Launches()
        let form = await form(.claude, recording: launches)
        form.prompt = "@notes.md summarize"

        await form.submit()

        #expect(launches.staged.isEmpty)
        #expect(try #require(launches.requests.last).arguments == ["--", "@notes.md summarize"])
    }

    @Test func aLongPromptIsSavedOnTheHostWithItsLineBreaks() async throws {
        let launches = Launches()
        let form = await form(.claude, recording: launches)
        let long = "first line\n" + String(repeating: "x", count: StartAgentStore.inlinePromptByteLimit)
        form.prompt = long

        await form.submit()

        #expect(launches.staged == [long])
        #expect(
            try #require(launches.requests.last).arguments
                == ["--", "Read /tmp/heeler.test/prompt.md and follow the instructions in it."])
    }

    @Test func apostrophesCountAsTheShellQuotesThem() async throws {
        let launches = Launches()
        let form = await form(.claude, recording: launches)
        form.prompt = String(repeating: "'", count: StartAgentStore.inlinePromptByteLimit / 4 + 1)

        await form.submit()

        #expect(launches.staged.count == 1)
    }

    @Test func nothingStartsWhenTheLongPromptCannotBeSaved() async {
        let launches = Launches()
        launches.stagingFails = true
        let form = await form(.claude, recording: launches)
        form.prompt = String(repeating: "x", count: StartAgentStore.inlinePromptByteLimit + 1)

        await form.submit()

        #expect(launches.requests.isEmpty)
        guard case .failed = form.state else {
            Issue.record("expected a failure, got \(form.state)")
            return
        }
    }

    @Test func aPromptPastTheCapCannotBeSubmitted() async {
        let launches = Launches()
        let form = await form(.claude, recording: launches)
        form.prompt = String(repeating: "x", count: StartAgentStore.promptByteLimit + 1)

        #expect(form.promptErrorMessage != nil)
        #expect(!form.canSubmit)
        await form.submit()

        #expect(launches.requests.isEmpty)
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
