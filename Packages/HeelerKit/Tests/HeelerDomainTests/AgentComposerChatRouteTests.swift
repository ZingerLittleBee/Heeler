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

/// The Composer's Chat route: the same draft and `agent.prompt` delivery,
/// under a policy that refuses rather than typing into the terminal.
@MainActor
@Suite("Agent Composer Chat route")
struct AgentComposerChatRouteTests {
    private static func chatPolicy(
        validate: @escaping @MainActor (String) -> ComposerRefusal? = { _ in nil },
        outgoingText: @escaping @MainActor (String) -> String = { $0 },
        preflight: (@MainActor (String) async -> ComposerRefusal?)? = nil,
        verify: (@MainActor (String) async -> Bool)? = nil
    ) -> ComposerDeliveryPolicy {
        ComposerDeliveryPolicy(
            route: .chat, insertsIntoAttachWhenBlocked: false, outgoingText: outgoingText,
            validate: validate, preflight: preflight, verify: verify)
    }

    private static func store(
        _ transport: ScriptedTransport, status: AgentStatus = .idle
    ) -> AgentComposerStore {
        AgentComposerStore(target: "w1:p1", initialStatus: status) { params in
            try await transport.promptAgent(params)
        }
    }

    @Test func aSideQuestionSendsBtwWithoutTouchingTheDraftOrTheConversation() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        let idle = try ScreenFixture.screen("agy-02-idle-empty-120x40")
        let io = BlockedScreenIO(readScreen: { idle }, sendKeys: { _ in }, paste: { _ in })
        let policy = Self.chatPolicy().sideQuestion(program: .agy, io: io)
        let rules = ChatSendRules(
            program: .agy, commands: ChatCommandMenu.commands(skills: [], agentIsIdle: true, program: .agy))
        store.replaceDraft(with: "half-written prompt")

        #expect(await store.sendSideQuestion("   ", policy: policy) == .refused(.invalidText("Type a question first.")))
        let id = UUID()
        let result = await store.sendSideQuestion("  why is it\n slow? ", id: id, policy: policy)

        #expect(result == .deliveredViaPrompt)
        #expect(await transport.agentPromptParams.map(\.text) == ["/btw why is it slow? "])
        #expect(store.draft == "half-written prompt")
        #expect(store.messages.map(\.isSideQuestion) == [true])
        #expect(store.sideQuestionState(id) != nil)
        #expect(ChatComposerEchoes.sentMessages(store.messages, rules: rules).isEmpty)
        #expect(ChatComposerEchoes.pending(store.messages, statuses: [:]).isEmpty)
    }

    @Test func anUnsettledSideQuestionDoesNotKeepTheSendLockAfterThePromptIsRecorded() async throws {
        let transport = ScriptedTransport()
        let checkedSend = UnknownOutcomeSend()
        let store = AgentComposerStore(target: "w1:p1", checkedSend: checkedSend) { params in
            try await transport.promptAgent(params)
        }
        let idle = try ScreenFixture.screen("agy-02-idle-empty-120x40")
        let io = BlockedScreenIO(readScreen: { idle }, sendKeys: { _ in }, paste: { _ in })

        #expect(await store.sendSideQuestion("why?", policy: Self.chatPolicy().sideQuestion(program: .agy, io: io)) == .outcomeUnknown)
        store.replaceDraft(with: "fix it")
        #expect(await store.send(policy: Self.chatPolicy()) == .outcomeUnknown)
        let prompt = try #require(store.messages.first { !$0.isSideQuestion })

        store.settleUnknownOutcomes(recorded: [prompt.id])

        #expect(checkedSend.clearedLocks == 1)
    }

    @Test func theMainAgentFinishingWhileASideQuestionIsSentDoesNotConfirmIt() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        let idle = try ScreenFixture.screen("agy-02-idle-empty-120x40")
        let io = BlockedScreenIO(readScreen: { idle }, sendKeys: { _ in }, paste: { _ in })
        let policy = Self.chatPolicy(preflight: { _ in
            store.agentStatusDidChange(.done)
            return nil
        }).sideQuestion(program: .agy, io: io)
        let id = UUID()

        #expect(await store.sendSideQuestion("why?", id: id, policy: policy) == .deliveredViaPrompt)
        #expect(!store.isMessageConfirmed(id))
    }

    @Test func aSideQuestionWaitsForTheOneAgyIsAnswering() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport, status: .working)
        let card = ANSIScreenDecoder.decode(
            [" ┃ /btw first?", " ┃", " ┃ ⣽  Working... (Enter/Esc to cancel)", "────", ">", "────"]
                .joined(separator: "\r\n"))
        let io = BlockedScreenIO(readScreen: { card }, sendKeys: { _ in }, paste: { _ in })

        let result = await store.sendSideQuestion("second?", policy: Self.chatPolicy().sideQuestion(program: .agy, io: io))

        #expect(result == .refused(.inputNotReady(ChatSideQuestionControl.busyReason)))
        #expect(store.messages.isEmpty)
        #expect(await transport.agentPromptParams.isEmpty)
    }

    @Test func aBlockedAgentRefusesASideQuestion() async {
        let transport = ScriptedTransport()
        let store = Self.store(transport, status: .blocked)
        let io = BlockedScreenIO(readScreen: { ANSIScreenDecoder.decode("") }, sendKeys: { _ in }, paste: { _ in })

        let result = await store.sendSideQuestion("why?", policy: Self.chatPolicy().sideQuestion(program: .agy, io: io))

        #expect(result == .refused(.agentBlocked))
        #expect(await transport.agentPromptParams.isEmpty)
    }

    @Test func blockedAgentRefusesWithoutTouchingTheTerminal() async {
        let transport = ScriptedTransport()
        var writes: [Data] = []
        let input = TerminalInputController()
        _ = input.beginSession { writes.append($0) }
        let store = Self.store(transport, status: .blocked)
        store.bindAttachInput(input)
        store.replaceDraft(with: "n")

        let result = await store.send(policy: Self.chatPolicy())

        #expect(result == .refused(.agentBlocked))
        #expect(store.draft == "n")
        #expect(store.messages.isEmpty)
        #expect(writes.isEmpty)
        #expect(await transport.agentPromptParams.isEmpty)
    }

    @Test func agentBlockedRejectionReturnsTheDraft() async {
        let transport = ScriptedTransport()
        await transport.setAgentPromptFailure(
            HerdrAPIError(code: "agent_blocked", message: "agent is blocked"))
        var writes: [Data] = []
        let input = TerminalInputController()
        _ = input.beginSession { writes.append($0) }
        let store = Self.store(transport)
        store.bindAttachInput(input)
        store.replaceDraft(with: "approve")

        let result = await store.send(policy: Self.chatPolicy())

        #expect(result == .refused(.agentBlocked))
        #expect(store.draft == "approve")
        #expect(store.messages.isEmpty)
        #expect(writes.isEmpty)
        #expect(await transport.agentPromptParams.count == 1)
    }

    @Test func aValidationRefusalKeepsTheDraftAndSendsNothing() async {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "!ls")

        let result = await store.send(
            policy: Self.chatPolicy(validate: { _ in .unsafeText("shell") }))

        #expect(result == .refused(.unsafeText("shell")))
        #expect(store.draft == "!ls")
        #expect(store.messages.isEmpty)
        #expect(await transport.agentPromptParams.isEmpty)
    }

    @Test func aPreflightRefusalKeepsTextTypedMeanwhile() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        let gate = AsyncStream<Void>.makeStream()
        store.replaceDraft(with: "first")
        let policy = Self.chatPolicy(preflight: { _ in
            for await _ in gate.stream { break }
            return .inputNotReady("The input box has text in it.")
        })

        let send = Task { await store.send(policy: policy) }
        try await waitUntil("the echo should show while the screen is read") {
            store.messages.count == 1
        }
        store.replaceDraft(with: "second")
        gate.continuation.yield()
        let result = await send.value

        #expect(result == .refused(.inputNotReady("The input box has text in it.")))
        #expect(store.draft == "first\nsecond")
        #expect(store.messages.isEmpty)
        #expect(await transport.agentPromptParams.isEmpty)
    }

    /// The E2E case: Oh My Pi held the draft while it worked, then went
    /// Idle. The hold described an Agent that has moved on, so it ends.
    @Test func aHoldOnTheAgentEndsWhenAgentStatusChanges() async {
        let transport = ScriptedTransport()
        let store = Self.store(transport, status: .working)
        store.replaceDraft(with: "next step")
        let hold = ComposerRefusal.inputNotReady("Oh My Pi is working. Send once it's idle, or steer from the terminal.")

        let result = await store.send(policy: Self.chatPolicy(preflight: { _ in hold }))

        #expect(result == .refused(hold))
        #expect(store.notice == ComposerNotice(refusal: hold, route: .chat))
        store.agentStatusDidChange(.idle)
        #expect(store.notice == nil)
        #expect(store.draft == "next step")
    }

    @MainActor
    private final class Seen {
        var steps: [String] = []
        var echoes: [[AgentComposerStore.DeliveryState]] = []
    }

    /// The herdr-core runs: a Send from a Chat that couldn't tell showed the
    /// timeline with the message as Sending through the session check's exec,
    /// then the Can't Tell page again. Chat knows that check would refuse, so
    /// the refusal comes before it, in the main-actor turn the Send came in.
    @Test func aSessionRefusalChatAlreadyKnowsNeverShowsTheEcho() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        let ready = try ScreenFixture.screen("agy-02-idle-empty-120x40")
        let seen = Seen()
        let refusal = "Heeler can't tell which conversation Antigravity CLI shows, so it sent nothing."
        func policy(held: String?) -> ComposerDeliveryPolicy {
            ComposerDeliveryPolicy.chat(
                rules: ChatSendRules(
                    program: .agy, commands: ChatCommandMenu.commands(skills: [], agentIsIdle: true, program: .agy)),
                activity: { .idle },
                readScreen: {
                    seen.steps.append("read")
                    await Task.yield()
                    return ready
                },
                confirmSession: {
                    seen.steps.append("check")
                    await Task.yield()
                    return nil
                },
                heldSession: { held },
                pause: { _ in })
        }
        store.replaceDraft(with: "hello")

        let send = Task { await store.send(policy: policy(held: refusal)) }
        let look = Task { seen.echoes.append(store.messages.map(\.state)) }
        let result = await send.value
        await look.value

        #expect(result == .refused(.unconfirmedInputBox(refusal)))
        #expect(seen.echoes == [[]])
        #expect(seen.steps.isEmpty)
        #expect(store.draft == "hello")
        #expect(store.messages.isEmpty)
        #expect(await transport.agentPromptParams.isEmpty)

        // With nothing known, the check runs before the read as ever.
        #expect(await store.send(policy: policy(held: nil)) == .deliveredViaPrompt)
        #expect(seen.steps.prefix(2) == ["check", "read"])
        #expect(await transport.agentPromptParams.count == 1)
    }

    /// The Mac pick run: "can't tell" stayed in the Composer after the pick
    /// it asked for. A hold about the conversation Chat followed ends once
    /// it follows another; one noted after the Send's own check moved Chat
    /// stays, and a refusal of the text itself is not about the conversation.
    @Test func aHoldOnTheConversationEndsWhenChatFollowsAnother() async {
        final class Followed { var generation = 1 }
        let followed = Followed()
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "next step")
        let hold = ComposerRefusal.inputNotReady("Codex now shows another conversation.")
        var policy = Self.chatPolicy(preflight: { _ in
            followed.generation = 2
            return hold
        })
        policy.conversation = { followed.generation }

        _ = await store.send(policy: policy)

        #expect(store.notice == ComposerNotice(refusal: hold, route: .chat, conversation: 2))
        store.conversationDidChange(to: 2)
        #expect(store.notice?.refusal == hold)
        store.conversationDidChange(to: 3)
        #expect(store.notice == nil)
        #expect(store.draft == "next step")

        let unsafe = ComposerRefusal.unsafeText("A leading ! runs a shell command.")
        var textPolicy = Self.chatPolicy(validate: { _ in unsafe })
        textPolicy.conversation = { followed.generation }
        _ = await store.send(policy: textPolicy)
        store.conversationDidChange(to: 4)
        #expect(store.notice?.refusal == unsafe)
    }

    @Test(arguments: [ComposerRefusal.agentBlocked, .commandAwaitsIdle("resume")])
    func everyHoldOnTheAgentEndsWithItsStatus(_ hold: ComposerRefusal) async {
        let transport = ScriptedTransport()
        let store = Self.store(transport, status: .blocked)
        store.replaceDraft(with: "/resume")

        _ = await store.send(policy: Self.chatPolicy(validate: { _ in hold }))

        #expect(store.notice?.refusal == hold)
        store.agentStatusDidChange(.idle)
        #expect(store.notice == nil)
    }

    /// `/resume` waits for Idle: a Working Agent turning Blocked is still
    /// not idle, so the same Send would be refused again.
    @Test func aCommandAwaitingIdleHoldsUntilTheAgentIsIdle() async {
        let transport = ScriptedTransport()
        let store = Self.store(transport, status: .working)
        store.replaceDraft(with: "/resume")
        let hold = ComposerRefusal.commandAwaitsIdle("resume")

        _ = await store.send(policy: Self.chatPolicy(validate: { _ in hold }))
        store.agentStatusDidChange(.blocked)
        store.agentStatusDidChange(.working)

        #expect(store.notice == ComposerNotice(refusal: hold, route: .chat))
        store.agentStatusDidChange(.done)
        #expect(store.notice == nil)
    }

    @Test func aHoldOnABlockedAgentOutlivesAChangeToBlocked() async {
        let transport = ScriptedTransport()
        let store = Self.store(transport, status: .working)
        store.replaceDraft(with: "hello")

        _ = await store.send(policy: Self.chatPolicy(preflight: { _ in .agentBlocked }))
        store.agentStatusDidChange(.blocked)

        #expect(store.notice?.refusal == .agentBlocked)
        store.agentStatusDidChange(.working)
        #expect(store.notice == nil)
    }

    /// hc-lab D10 (2026-11-03): after OpenCode's `/new`, a Send just before a prompt
    /// typed in its terminal landed was refused while that prompt made the Agent
    /// Working. The draft came back, and so does the reason, though the change
    /// that would end it came first. The next change ends it as usual.
    @Test func aRefusalThatAStatusChangeUnderTheSendWouldEndStillSaysWhy() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport, status: .idle)
        store.replaceDraft(with: "Reply with the single word NEW.")
        let hold = ComposerRefusal.inputNotReady(
            "OpenCode's terminal isn't showing this conversation. Open it in the terminal, then send again.")
        let policy = Self.chatPolicy(preflight: { _ in
            store.agentStatusDidChange(.working)
            return hold
        })

        let result = await store.send(policy: policy)

        #expect(result == .refused(hold))
        #expect(store.draft == "Reply with the single word NEW.")
        #expect(store.messages.isEmpty)
        #expect(store.notice == ComposerNotice(refusal: hold, route: .chat))
        #expect(await transport.agentPromptParams.isEmpty)
        store.agentStatusDidChange(.idle)
        #expect(store.notice == nil)
    }

    /// A held retry keeps the failure it was retried for and says why in
    /// the notice, even under a status change. Written into the message,
    /// a passing hold outlasted itself as the message's failure.
    @Test func aHeldRetryKeepsItsFailureAndSaysWhyInTheNotice() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport, status: .working)
        store.replaceDraft(with: "next step")
        let hold = ComposerRefusal.inputNotReady("Oh My Pi is working. Send once it's idle, or steer from the terminal.")
        await transport.setAgentPromptFailure(TransportError.sshUnreachable(detail: "offline"))
        _ = await store.send(policy: Self.chatPolicy())
        let failed = try #require(store.messages.first)
        guard case .failed(let reason) = failed.state else {
            Issue.record("the send should have failed: \(failed.state)")
            return
        }

        let result = await store.retry(failed.id, policy: Self.chatPolicy(preflight: { _ in
            store.agentStatusDidChange(.idle)
            return hold
        }))

        #expect(result == .refused(hold))
        #expect(store.messages.map(\.state) == [.failed(reason)])
        #expect(store.notice == ComposerNotice(refusal: hold, route: .chat, retried: failed.id))
        store.agentStatusDidChange(.working)
        #expect(store.notice == nil)
        #expect(store.messages.map(\.state) == [.failed(reason)])
    }

    @Test func aHoldThatAStatusChangeUnderTheSendKeepsStillShows() async {
        let transport = ScriptedTransport()
        let store = Self.store(transport, status: .working)
        store.replaceDraft(with: "hello")

        _ = await store.send(policy: Self.chatPolicy(preflight: { _ in
            store.agentStatusDidChange(.blocked)
            return .agentBlocked
        }))

        #expect(store.notice == ComposerNotice(refusal: .agentBlocked, route: .chat))
    }

    @Test func aRefusalOfTheTextOutlivesAStatusChangeButNotAnEdit() async {
        let transport = ScriptedTransport()
        let store = Self.store(transport, status: .working)
        store.replaceDraft(with: "exit")
        let refusal = ComposerRefusal.unsafeText("Sending this would exit Oh My Pi. Open the terminal to exit.")

        _ = await store.send(policy: Self.chatPolicy(validate: { _ in refusal }))
        store.agentStatusDidChange(.idle)

        #expect(store.notice == ComposerNotice(refusal: refusal, route: .chat))
        store.applyEditorDraft("exit", selection: NSRange(location: 2, length: 0))
        #expect(store.notice != nil)
        store.applyEditorDraft("exit now", selection: NSRange(location: 8, length: 0))
        #expect(store.notice == nil)
    }

    @Test func aSendThatGoesEndsTheNotice() async {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "hello")
        var held = true
        let policy = Self.chatPolicy(preflight: { _ in held ? .inputNotReady("The input box has text in it.") : nil })

        _ = await store.send(policy: policy)
        #expect(store.notice != nil)
        held = false

        #expect(await store.send(policy: policy) == .deliveredViaPrompt)
        #expect(store.notice == nil)
    }

    @Test func thePromptCarriesTheOutgoingTextAndTheEchoTheTypedText() async {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "/review")

        let result = await store.send(
            policy: Self.chatPolicy(outgoingText: { "$" + $0.dropFirst() + " " }))

        #expect(result == .deliveredViaPrompt)
        #expect(store.messages.map(\.text) == ["/review"])
        #expect(store.messages.map(\.route) == [.chat])
        #expect(
            await transport.agentPromptParams == [AgentPromptParams(target: "w1:p1", text: "$review ")])
    }

    @Test func textLeftInTheInputBoxIsMarkedNotDeliveredAndNeverResent() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "hello")

        let result = await store.send(policy: Self.chatPolicy(verify: { _ in false }))

        #expect(result == .deliveredViaPrompt)
        try await waitUntil("the check should mark the message") {
            store.messages.first?.state == .undelivered
        }
        #expect(await store.retry(try #require(store.messages.first).id, policy: Self.chatPolicy()) == .ignored)
        #expect(await transport.agentPromptParams.count == 1)
    }

    @Test func aFailureIsRetriedOnlyByItsOwnRoute() async throws {
        let transport = ScriptedTransport()
        await transport.setAgentPromptFailure(TransportError.sshUnreachable(detail: "offline"))
        let store = Self.store(transport)
        store.replaceDraft(with: "hello")
        _ = await store.send(policy: Self.chatPolicy())
        let failed = try #require(store.messages.first)
        await transport.setAgentPromptFailure(nil)

        #expect(await store.retry(failed.id) == .ignored)
        #expect(await store.retry(failed.id, policy: Self.chatPolicy()) == .deliveredViaPrompt)
        #expect(await transport.agentPromptParams.count == 2)
    }

    /// Chat's own rules for Claude Code with no skills: the menu holds
    /// only `/compact`.
    private static func claudeRulesPolicy(
        preflight: (@MainActor (String) async -> ComposerRefusal?)? = nil
    ) -> ComposerDeliveryPolicy {
        let rules = ChatSendRules(
            program: .claude,
            commands: ChatCommandMenu.commands(skills: [], agentIsIdle: true, program: .claude))
        return chatPolicy(
            validate: { rules.validate($0) }, outgoingText: { rules.outgoingText($0) }, preflight: preflight)
    }

    @Test func commandOutsideTheMenuSendsDirectlyAsTyped() async {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "/clear")
        let policy = Self.claudeRulesPolicy()

        #expect(await store.send(policy: policy) == .deliveredViaPrompt)
        #expect(await transport.agentPromptParams.map(\.text) == ["/clear "])
        #expect(store.draft.isEmpty)
        #expect(store.notice == nil)
    }

    @Test func sendAnywaySendsRefusedTextAsTypedButNotControlCharacters() async {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        let controlBytes = "a\u{1B}[201~b"
        store.replaceDraft(with: controlBytes)
        let policy = Self.claudeRulesPolicy()

        guard case .refused(.invalidText) = await store.send(policy: policy) else {
            Issue.record("control characters were not refused as invalid")
            return
        }
        #expect(!store.canSendAnyway)
        #expect(await store.sendAnyway(policy: policy) == .ignored)
        #expect(store.draft == controlBytes)
        #expect(await transport.agentPromptParams.isEmpty)

        store.replaceDraft(with: "!ls")
        guard case .refused(.unsafeText) = await store.send(policy: policy) else {
            Issue.record("!ls was not refused as unsafe")
            return
        }
        #expect(store.canSendAnyway)
        #expect(await store.sendAnyway(policy: policy) == .deliveredViaPrompt)
        #expect(await transport.agentPromptParams.map(\.text) == ["!ls "])
        #expect(store.draft.isEmpty)
    }

    @Test func sendAnywayRetriesTheRefusedMessageNotTheDraft() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        let hold = ComposerRefusal.unconfirmedInputBox(
            "A menu is open over the Agent's input box. Close it in the terminal first.")
        var shouldHold = false
        let policy = Self.claudeRulesPolicy(preflight: { _ in shouldHold ? hold : nil })
        store.replaceDraft(with: "/clear")
        await transport.setAgentPromptFailure(TransportError.sshUnreachable(detail: "offline"))
        _ = await store.send(policy: policy)
        let failed = try #require(store.messages.first)
        guard case .failed = failed.state else {
            Issue.record("the send should have failed: \(failed.state)")
            return
        }
        await transport.setAgentPromptFailure(nil)
        shouldHold = true
        store.replaceDraft(with: "next step")

        #expect(await store.retry(failed.id, policy: policy) == .refused(hold))
        #expect(store.canSendAnyway)
        #expect(await store.sendAnyway(policy: policy) == .deliveredViaPrompt)

        #expect(await transport.agentPromptParams.map(\.text) == ["/clear ", "/clear "])
        #expect(store.messages.map(\.id) == [failed.id])
        #expect(store.draft == "next step")
        #expect(store.notice == nil)
    }

    @Test func sendAnywayWaitsUntilTheComposerCanSend() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        let hold = ComposerRefusal.unconfirmedInputBox(
            "A menu is open over the Agent's input box. Close it in the terminal first.")
        let policy = Self.claudeRulesPolicy(preflight: { _ in hold })
        store.replaceDraft(with: "/clear")
        _ = await store.send(policy: policy)

        store.isConnectionAvailable = false
        #expect(!store.canSendAnyway)
        #expect(await store.sendAnyway(policy: policy) == .ignored)
        #expect(store.notice?.refusal == hold)
        #expect(await transport.agentPromptParams.isEmpty)

        store.isConnectionAvailable = true
        #expect(store.canSendAnyway)
        #expect(await store.sendAnyway(policy: policy) == .deliveredViaPrompt)
    }

    @Test func sendAnywayOverridesUnconfirmedInputBoxRefusal() async {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        let hold = ComposerRefusal.unconfirmedInputBox(
            "A menu is open over the Agent's input box. Close it in the terminal first.")
        var policy = Self.claudeRulesPolicy(preflight: { _ in hold })
        policy.conversation = { 2 }

        store.replaceDraft(with: "follow recommendation")
        #expect(await store.send(policy: policy) == .refused(hold))
        #expect(store.canSendAnyway)
        #expect(store.notice == ComposerNotice(refusal: hold, route: .chat, conversation: 2))

        store.conversationDidChange(to: 3)
        #expect(store.notice == nil)
        #expect(!store.canSendAnyway)

        #expect(await store.send(policy: policy) == .refused(hold))
        #expect(await store.sendAnyway(policy: policy) == .deliveredViaPrompt)
        #expect(await transport.agentPromptParams.map(\.text) == ["follow recommendation "])
        #expect(store.draft.isEmpty)
        #expect(store.notice == nil)
    }

    private func waitUntil(
        _ comment: Comment,
        timeout: Duration = .seconds(15),
        sourceLocation: SourceLocation = #_sourceLocation,
        condition: () async -> Bool
    ) async throws {
        var budget = PollBudget(timeout)
        while budget.hasTimeLeft {
            if await condition() { return }
            try await budget.nextPoll()
        }
        #expect(await condition(), comment, sourceLocation: sourceLocation)
    }
}

@MainActor
private final class UnknownOutcomeSend: CheckedComposerSend {
    private(set) var clearedLocks = 0

    func send(
        _: String, route _: ComposerRoute, attach _: AgentAttachStore?, verifying _: ComposerWriteVerification?
    ) async -> CheckedSendOutcome {
        .outcomeUnknown
    }

    func clearUnknownOutcomeLock() {
        clearedLocks += 1
    }
}
