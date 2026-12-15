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

/// Chat's delivery policy: the screen checks around a send, read through
/// `agent.read` and never through the PTY.
@MainActor
@Suite("Chat delivery policy")
struct ChatDeliveryPolicyTests {
    private static let rules = ChatSendRules(
        program: .codex, commands: ChatCommandMenu.commands(skills: [], agentIsIdle: true, program: .codex))
    private static let grokRules = ChatSendRules(
        program: .grok, commands: ChatCommandMenu.commands(skills: [], agentIsIdle: true, program: .grok))

    /// Codex's composer holding a draft the user typed in the terminal.
    private static func draft(_ text: String) -> ANSIScreen {
        ScreenFixture.synthetic(
            ["• Done.", "", SGR.bold + "›" + SGR.reset + " " + text, "",
             "  " + SGR.bold + "? " + SGR.reset + "for shortcuts"])
    }

    @MainActor
    private final class Reads {
        var count = 0
        var pauses: [Duration] = []
    }

    private static func policy(
        activity: ChatAgentActivity = .idle, reads: Reads = Reads(),
        screen: @escaping @MainActor () throws -> ANSIScreen
    ) -> ComposerDeliveryPolicy {
        .chat(
            rules: rules, activity: { activity },
            readScreen: {
                reads.count += 1
                return try screen()
            },
            pause: { duration in await MainActor.run { reads.pauses.append(duration) } })
    }

    @Test func anEmptyInputBoxLetsTheMessageGo() async throws {
        let ready = try ScreenFixture.screen("codex-00-ready")
        let preflight = try #require(Self.policy { ready }.preflight)

        #expect(await preflight("hello") == nil)
    }

    @Test func aBlockedAgentIsRefusedWithoutReadingTheScreen() async throws {
        let reads = Reads()
        let preflight = try #require(Self.policy(activity: .blocked, reads: reads) { Self.draft("") }.preflight)

        #expect(await preflight("hello") == .agentBlocked)
        #expect(reads.count == 0)
    }

    /// Each program's idle capture with an empty input box.
    private static let readyScreens: [ChatProgram: String] = [
        .amp: "amp-01-idle", .droid: "droid-01-idle", .devin: "devin-idle",
        .claude: "claude-01-ready", .codex: "codex-00-ready", .pi: "pi-06-empty-editor-119",
        .omp: "omp-08-empty-120-after-first", .grok: "grok-01-idle-empty",
        .opencode: "opencode-02-session-empty-180", .agy: "agy-02-idle-empty-120x40",
    ]

    /// Without a session check, a send reads the screen once and goes into
    /// an empty box, and a Blocked Agent refuses it unread.
    @Test(arguments: ChatProgram.allCases)
    func withoutASessionCheckNothingChanges(program: ChatProgram) async throws {
        let ready = try ScreenFixture.screen(try #require(Self.readyScreens[program]))
        let rules = ChatSendRules(
            program: program, commands: ChatCommandMenu.commands(skills: [], agentIsIdle: true, program: program))
        let reads = Reads()
        func preflight(_ activity: ChatAgentActivity) throws -> @MainActor (String) async -> ComposerRefusal? {
            try #require(
                ComposerDeliveryPolicy.chat(
                    rules: rules, activity: { activity },
                    readScreen: {
                        reads.count += 1
                        return ready
                    }
                ).preflight)
        }

        let idle = try preflight(.idle)
        let blocked = try preflight(.blocked)

        #expect(await idle("hello") == nil)
        #expect(reads.count == 1)
        #expect(await blocked("hello") == .agentBlocked)
        #expect(reads.count == 1)
    }

    @MainActor
    private final class Calls {
        var names: [String] = []
    }

    /// The session check runs after the Blocked check and before the screen
    /// read: a reason refuses the message unread, and nil lets the read go
    /// on.
    @Test func aSessionCheckRunsBeforeTheScreenAndCanRefuse() async throws {
        let ready = try ScreenFixture.screen("opencode-02-session-empty-180")
        let reason = "OpenCode's terminal shows another conversation (Other). Open this one in the terminal, then send again."
        let calls = Calls()
        func preflight(
            _ activity: ChatAgentActivity, check: String?
        ) throws -> @MainActor (String) async -> ComposerRefusal? {
            try #require(
                ComposerDeliveryPolicy.chat(
                    rules: Self.openCodeRules, activity: { activity },
                    readScreen: {
                        calls.names.append("read")
                        return ready
                    },
                    confirmSession: {
                        calls.names.append("check")
                        return check
                    }
                ).preflight)
        }

        let blocked = try preflight(.blocked, check: reason)
        let refused = try preflight(.idle, check: reason)
        let confirmed = try preflight(.idle, check: nil)

        #expect(await blocked("hello") == .agentBlocked)
        #expect(calls.names.isEmpty)
        #expect(await refused("hello") == .unconfirmedInputBox(reason))
        #expect(calls.names == ["check"])
        #expect(await confirmed("hello") == nil)
        #expect(calls.names == ["check", "check", "read"])
    }

    @Test(arguments: ChatProgram.allCases)
    func reportedWorkingStillChecksEveryProgram(program: ChatProgram) async throws {
        let calls = Calls()
        let preflight = try Self.checkedPreflight(program, activity: .working, calls: calls)

        #expect(await preflight("hello") == nil)
        #expect(calls.names == ["check", "register", "read"])
    }

    /// The preflight over the program's idle, empty input box, with a
    /// session check that passes, noting each step it takes.
    private static func checkedPreflight(
        _ program: ChatProgram, activity: ChatAgentActivity, calls: Calls
    ) throws -> @MainActor (String) async -> ComposerRefusal? {
        let ready = try ScreenFixture.screen(try #require(readyScreens[program]))
        return try #require(
            ComposerDeliveryPolicy.chat(
                rules: ChatSendRules(
                    program: program,
                    commands: ChatCommandMenu.commands(skills: [], agentIsIdle: false, program: program)),
                activity: { activity },
                readScreen: {
                    calls.names.append("read")
                    return ready
                },
                confirmSession: {
                    calls.names.append("check")
                    return nil
                },
                willReadScreen: { calls.names.append("register") }
            ).preflight)
    }

    @Test func textAlreadyInTheBoxHoldsTheMessageUntilSendAnyway() async throws {
        let policy = Self.policy { Self.draft("half typed") }
        let preflight = try #require(policy.preflight)

        #expect(
            await preflight("hello") == .unconfirmedInputBox(InputBoxState.text("half typed").holdReason(for: .codex)))
        #expect(await policy.sendingAnyway().preflight?("hello") == nil)
    }

    /// Esc in Pi and Oh My Pi puts a steer the turn had not taken back into
    /// the input box, which then holds Chat's next message; so does a draft
    /// typed there, with nothing queued.
    @Test func aPiDraftMentionsWhatStopPutBack() {
        for program in [ChatProgram.pi, .omp] {
            #expect(
                InputBoxState.text("steer").holdReason(for: program)
                    == "The Agent's input box already has text, such as a draft or a steer that Stop returned. Send or clear it in the terminal first. Sending anyway adds your message to it."
            )
        }
        #expect(!InputBoxState.text("draft").holdReason(for: .droid).contains("Stop"))
    }

    /// herdr reports Codex idle under its plan selector, so no card names
    /// it; the hold does. Every other dialog keeps the general copy.
    @Test func aCodexPlanSelectorIsNamedInTheHold() {
        let plan = InputBoxState.dialog(title: "Implement this plan?")
        #expect(
            plan.holdReason(for: .codex)
                == "Codex is asking whether to implement the plan. Answer it in the terminal first. Sending anyway presses Enter on its question."
        )
        let general =
            "The Agent is showing a dialog. Answer it in the terminal first. Sending anyway presses Enter in the dialog."
        #expect(InputBoxState.dialog(title: nil).holdReason(for: .codex) == general)
        #expect(plan.holdReason(for: .claude) == general)
    }

    /// Codex 0.162.1's Esc puts a follow-up queued with Tab back into the
    /// composer, which then holds Chat's next message.
    @Test func aCodexDraftMentionsWhatStopPutBack() {
        #expect(
            InputBoxState.text("follow-up").holdReason(for: .codex)
                == "The Agent's input box already has text, such as a draft or a message Stop returned. Send or clear it in the terminal first. Sending anyway adds your message to it."
        )
        #expect(
            InputBoxState.text("draft").holdReason(for: .claude)
                == "The Agent's input box already has text, such as a draft or a message Stop put back. Send or clear it in the terminal first. Sending anyway adds your message to it.")
        #expect(
            InputBoxState.text("draft").holdReason(for: .droid)
                == "The Agent's input box already has text. Send or clear it in the terminal first. Sending anyway adds your message to it.")
    }

    /// OpenCode's `/undo` puts the undone prompt back in the box, and Up
    /// recalls an earlier one; the hold names both beside a draft.
    @Test func openCodeDraftHoldNamesUndoAndHistory() {
        #expect(
            InputBoxState.text("draft").holdReason(for: .opencode)
                == "The Agent's input box already has text, such as a draft, a prompt /undo put back, or one recalled with Up. Send or clear it in the terminal first. Sending anyway adds your message to it."
        )
    }

    /// A home screen, dashboard or picker in place of the conversation's
    /// input box holds with the sentence the program's detector gave.
    @Test(arguments: ChatProgram.allCases)
    func aScreenWithNoComposerHoldsWithItsOwnReason(program: ChatProgram) {
        let reason = "Open this conversation in the terminal first."

        #expect(InputBoxState.noComposer(reason).holdReason(for: program) == reason)
    }

    private static let openCodeRules = ChatSendRules(
        program: .opencode, commands: ChatCommandMenu.commands(skills: [], agentIsIdle: true, program: .opencode))

    /// A message on OpenCode's home screen would start a new conversation,
    /// not continue the one Chat shows.
    @Test func openCodeHomeHoldsWithItsOwnReason() async throws {
        let home = try ScreenFixture.screen("opencode-01-home-empty-180")
        let preflight = try #require(
            ComposerDeliveryPolicy.chat(rules: Self.openCodeRules, activity: { .idle }, readScreen: { home }).preflight)

        #expect(
            await preflight("hello")
                == .unconfirmedInputBox(
                    "OpenCode is on its home screen, where a message starts a new conversation. Open this conversation in the terminal first."
                ))
    }

    @Test(arguments: [ChatAgentActivity.idle, .unknown])
    func openCodeWorkingHoldsWithItsOwnReason(activity: ChatAgentActivity) async throws {
        let working = try ScreenFixture.screen("opencode-08-working-180")
        let reads = Reads()
        let preflight = try #require(
            ComposerDeliveryPolicy.chat(
                rules: Self.openCodeRules, activity: { activity },
                readScreen: {
                    reads.count += 1
                    return working
                }
            ).preflight)

        #expect(await preflight("hello") == nil)
        #expect(reads.count == 1)
    }

    /// Antigravity CLI queues a message sent into an empty box while a turn
    /// runs, even when one is already queued, while a draft or dialog on
    /// screen still holds.
    @Test(arguments: [ChatAgentActivity.idle, .working, .unknown])
    func agyWorkingSendsIntoAnEmptyBoxAndHoldsOnADraftOrDialog(activity: ChatAgentActivity) async throws {
        let working = try ScreenFixture.screen("agy-67-working-tool-running-62x41")
        let queued = try ScreenFixture.screen("agy-70-working-queued-after-approve-62x41")
        let draft = try ScreenFixture.screen("agy-68-working-with-draft-62x41")
        let dialog = try ScreenFixture.screen("agy-69-working-draft-entered-then-perm-dialog-62x41")
        let rules = ChatSendRules(
            program: .agy, commands: ChatCommandMenu.commands(skills: [], agentIsIdle: false, program: .agy))
        func preflight(_ screen: ANSIScreen) throws -> @MainActor (String) async -> ComposerRefusal? {
            try #require(
                ComposerDeliveryPolicy.chat(rules: rules, activity: { activity }, readScreen: { screen }).preflight)
        }

        #expect(await (try preflight(working))("hello") == nil)
        #expect(await (try preflight(queued))("hello") == nil)
        #expect(
            await (try preflight(draft))("hello")
                == .unconfirmedInputBox(
                    "Antigravity CLI's input box already has text, such as a draft or a queued message Stop put back. Send or clear it in the terminal first. Sending anyway adds your message to it."
                ))
        #expect(
            await (try preflight(dialog))("hello")
                == .unconfirmedInputBox(
                    "The Agent is showing a dialog. Answer it in the terminal first. Sending anyway presses Enter in the dialog."
                ))
    }

    @Test func anUnreadableScreenHoldsTheMessage() async throws {
        let preflight = try #require(Self.policy { throw TransportError.timedOut }.preflight)

        let refusal = await preflight("hello")

        guard case .unconfirmedInputBox(let reason) = refusal else {
            Issue.record("Expected unconfirmedInputBox, got \(String(describing: refusal))")
            return
        }
        #expect(reason.hasPrefix("Heeler couldn't check the Agent's input box."))
        #expect(refusal?.suggestsTerminal == true)
    }

    @Test func textLeftInTheBoxAfterTheDelayIsNotDelivered() async throws {
        let reads = Reads()
        let verify = try #require(Self.policy(reads: reads) { Self.draft("hello") }.verify)

        #expect(await verify("hello ") == false)
        #expect(reads.pauses == [DeliveryCheck.delay])
    }

    @Test func anEmptiedBoxOrAnUnreadableScreenCountsAsSent() async throws {
        let ready = try ScreenFixture.screen("codex-00-ready")
        let emptied = try #require(Self.policy { ready }.verify)
        let unreadable = try #require(Self.policy { throw TransportError.timedOut }.verify)

        #expect(await emptied("hello ") == true)
        #expect(await unreadable("hello ") == true)
    }

    @Test func aCommandCodexRefusesMidTaskIsQueuedWithTab() async throws {
        let reads = Reads()
        let calls = Calls()
        let refused = ScreenFixture.synthetic(
            ["■ '/compact' is disabled while a task is in progress.", "",
             SGR.bold + "›" + SGR.reset + " /compact", "", "  tab to queue message"])
        let ready = try ScreenFixture.screen("codex-00-ready")
        let verify = try #require(
            ComposerDeliveryPolicy.chat(
                rules: Self.rules, activity: { .working },
                readScreen: { calls.names.isEmpty ? refused : ready },
                pause: { duration in await MainActor.run { reads.pauses.append(duration) } },
                pressKeys: { keys, _ in calls.names.append(contentsOf: keys) }
            ).verify)

        #expect(await verify("/compact ") == true)
        #expect(calls.names == ["tab"])
        #expect(reads.pauses == [DeliveryCheck.delay, DeliveryCheck.delay])
    }

    /// What the Agent's state held ends with that state, for every program;
    /// what the rules refuse in the text waits for the text to change.
    @Test(arguments: ChatProgram.allCases)
    func holdsOnTheAgentEndWithTheirStateAndRefusalsOfTheTextDoNot(program: ChatProgram) async throws {
        let busy = ChatSendRules(
            program: program, commands: ChatCommandMenu.commands(skills: [], agentIsIdle: false, program: program))
        let blocked = try #require(
            ComposerDeliveryPolicy.chat(rules: busy, activity: { .blocked }, readScreen: { Self.draft("") }).preflight)
        // Unknown, not Working, which would hold Oh My Pi, OpenCode and
        // Antigravity CLI before the read.
        let unreadable = try #require(
            ComposerDeliveryPolicy.chat(
                rules: busy, activity: { .unknown }, readScreen: { throw TransportError.timedOut }
            ).preflight)
        let statuses: [AgentStatus] = [.idle, .working, .blocked, .done, .unknown]
        func ending(_ refusal: ComposerRefusal?) throws -> [AgentStatus] {
            let refusal = try #require(refusal)
            return statuses.filter { refusal.endsWhenStatusBecomes($0) }
        }

        #expect(try ending(await blocked("hello")) == [.idle, .working, .done, .unknown])
        if program == .amp {
            #expect(try ending(busy.validate("/compact")).isEmpty)
        } else {
            #expect(busy.validate("/compact") == nil)
        }
        #expect(try ending(await unreadable("hello")) == statuses)
        for state in [
            InputBoxState.text("draft"), .disabled("Working."), .overlay("/compact"), .dialog(title: nil),
            .noComposer(""), .unknown(""),
        ] {
            let refusal = ComposerRefusal.unconfirmedInputBox(state.holdReason(for: program))
            #expect(try ending(refusal) == statuses)
        }
        let refusedDrafts = program == .amp ? ["!ls", "/nope"] : ["!ls"]
        for refusal in refusedDrafts.map(busy.validate) {
            #expect(try ending(refusal).isEmpty)
        }
        if program != .amp {
            #expect(busy.validate("/nope") == nil)
        }
    }

    @Test func ompRefusalsOfTheTextOutliveEveryStatus() throws {
        let rules = ChatSendRules(
            program: .omp, commands: ChatCommandMenu.commands(skills: [], agentIsIdle: true, program: .omp))

        for draft in ["exit", "$ print(1)", ".", "-> later", "/compact keep the notes"] {
            let refusal = try #require(rules.validate(draft))
            for status in [AgentStatus.idle, .working, .blocked, .done, .unknown] {
                #expect(!refusal.endsWhenStatusBecomes(status), "\(draft)")
            }
        }
    }

    /// Grok Build's holds name what to resolve in the terminal. A wait on
    /// a subagent holds nothing.
    @Test(arguments: [
        "grok-02-idle-draft", "grok-07-slash-popup", "grok-11-dashboard", "grok-21-resume-picker",
        "grok-26-waiting-subagent",
    ])
    func grokNamesWhatHoldsTheSend(stem: String) async throws {
        let expected: [String: ComposerRefusal] = [
            "grok-02-idle-draft": .unconfirmedInputBox(
                "Grok Build's input box already has text, such as a draft or a message Stop put back. Send or clear it in the terminal first. Sending anyway adds your message to it."
            ),
            "grok-07-slash-popup": .unconfirmedInputBox(
                "A menu is open over the Agent's input box. Close it in the terminal first."
            ),
            "grok-11-dashboard": .unconfirmedInputBox(
                "Grok Build is showing its dashboard, where a message starts a new agent. Go back to the conversation in the terminal first."
            ),
            "grok-21-resume-picker": .unconfirmedInputBox(
                "A menu is open over the Agent's input box. Close it in the terminal first."
            ),
        ]
        let screen = try ScreenFixture.screen(stem)
        let policy = ComposerDeliveryPolicy.chat(rules: Self.grokRules, activity: { .working }, readScreen: { screen })
        let preflight = try #require(policy.preflight)

        #expect(await preflight("hello") == expected[stem])
    }

    /// Send Anyway overrides every hold of Chat's own, such as an overlay,
    /// an unrecognized box, a draft, a dialog, shell mode and a send
    /// concern, and still refuses a Blocked Agent.
    @Test func sendAnywayOverridesChatsOwnHoldsAndStillRefusesABlockedAgent() async throws {
        let overlay = try ScreenFixture.screen("agy-85-model-picker-120x40")
        let unknown = ScreenFixture.synthetic(["unrecognized screen"])
        let dialog = try ScreenFixture.screen("agy-47-perm-file-edit-default-120x40")
        let draft = try ScreenFixture.screen("agy-14-idle-draft-oneline-120x40")
        let shell = try ScreenFixture.screen("agy-91-bang-typed-62x41")
        let agyRules = ChatSendRules(
            program: .agy, commands: ChatCommandMenu.commands(skills: [], agentIsIdle: true, program: .agy))

        func policy(
            screen: ANSIScreen,
            activity: ChatAgentActivity = .idle,
            sendConcern: @escaping @MainActor (String, ANSIScreen) -> String? = { _, _ in nil }
        ) -> ComposerDeliveryPolicy {
            ComposerDeliveryPolicy.chat(
                rules: agyRules, activity: { activity }, readScreen: { screen }, sendConcern: sendConcern)
        }

        // Overlay and unknown hold with `.unconfirmedInputBox`, then pass with Send Anyway.
        let overlayPolicy = policy(screen: overlay)
        #expect(
            await overlayPolicy.preflight?("hello")
                == .unconfirmedInputBox("A menu is open over the Agent's input box. Close it in the terminal first."))
        #expect(await overlayPolicy.sendingAnyway().preflight?("hello") == nil)

        let unknownPolicy = policy(screen: unknown)
        #expect(
            await unknownPolicy.preflight?("hello")
                == .unconfirmedInputBox("Heeler can't find Antigravity CLI's input box on screen."))
        #expect(await unknownPolicy.sendingAnyway().preflight?("hello") == nil)

        let draftPolicy = policy(screen: draft)
        #expect(
            await draftPolicy.preflight?("hello")
                == .unconfirmedInputBox(InputBoxState.text("x").holdReason(for: .agy)))
        #expect(await draftPolicy.sendingAnyway().preflight?("hello") == nil)

        // A dialog, shell mode and a send concern hold the same way and pass with Send Anyway; Blocked still refuses.
        let dialogPolicy = policy(screen: dialog)
        #expect(
            await dialogPolicy.preflight?("hello")
                == .unconfirmedInputBox(InputBoxState.dialog(title: nil).holdReason(for: .agy)))
        #expect(await dialogPolicy.sendingAnyway().preflight?("hello") == nil)

        let shellPolicy = policy(screen: shell)
        #expect(
            await shellPolicy.preflight?("hello")
                == .unconfirmedInputBox(InputBoxState.shellMode("").holdReason(for: .agy)))
        #expect(await shellPolicy.sendingAnyway().preflight?("hello") == nil)

        let ready = try ScreenFixture.screen("agy-02-idle-empty-120x40")
        let concernPolicy = policy(screen: ready, sendConcern: { _, _ in "Wrong conversation." })
        #expect(await concernPolicy.preflight?("hello") == .unconfirmedInputBox("Wrong conversation."))
        #expect(await concernPolicy.sendingAnyway().preflight?("hello") == nil)

        #expect(
            await policy(screen: overlay, activity: .blocked).sendingAnyway().preflight?("hello")
                == .agentBlocked)

        // An overlay coexisting with a non-empty draft (`agy-26-slash-popup-filtered-co`,
        // `grok-07-slash-popup`) or full-screen `/swarm board` holds as a menu, and passes with Send Anyway.
        let agySlashDraft = try ScreenFixture.screen("agy-26-slash-popup-filtered-co-120x40")
        #expect(
            await policy(screen: agySlashDraft).preflight?("hello")
                == .unconfirmedInputBox("A menu is open over the Agent's input box. Close it in the terminal first."))
        #expect(await policy(screen: agySlashDraft).sendingAnyway().preflight?("hello") == nil)

        let grokSlashDraft = try ScreenFixture.screen("grok-07-slash-popup")
        let grokPolicy = ComposerDeliveryPolicy.chat(
            rules: Self.grokRules, activity: { .idle }, readScreen: { grokSlashDraft })
        #expect(
            await grokPolicy.preflight?("hello")
                == .unconfirmedInputBox("A menu is open over the Agent's input box. Close it in the terminal first."))
        #expect(await grokPolicy.sendingAnyway().preflight?("hello") == nil)

        let swarmBoard = ScreenFixture.synthetic([
            "  Swarm board \"Auth Audit\" — 2 working · 1 waiting · #4",
            String(repeating: "─", count: 80),
            "  #1 coordinator: @worker-a investigate",
            "  tab switch pane · j/k scroll · esc back",
        ])
        #expect(
            await policy(screen: swarmBoard).preflight?("hello")
                == .unconfirmedInputBox("A menu is open over the Agent's input box. Close it in the terminal first."))
        #expect(await policy(screen: swarmBoard).sendingAnyway().preflight?("hello") == nil)
    }

    /// The re-read compares what the box holds with the text sent: Grok
    /// Build puts a stashed draft back after a send.
    @Test func grokVerifyComparesTheBoxWithTheSentText() async throws {
        let restored = try ScreenFixture.screen("grok-24-restored-draft")
        let verify = try #require(
            ComposerDeliveryPolicy.chat(
                rules: Self.grokRules, activity: { .idle }, readScreen: { restored }, pause: { _ in }
            ).verify)

        #expect(await verify("Reply with the word kiwi. ") == false)
        #expect(await verify("Summarize the README ") == true)
    }

    /// The order a send's steps ran in, or what one was handed.
    @MainActor
    private final class Events {
        var entries: [String] = []
    }

    /// What Chat knows beyond the input box, such as Grok Build showing
    /// another session, holds a send the box would take. It gets the text
    /// as herdr types it and the screen the box was read from.
    @Test func aSendConcernHoldsAfterTheInputBoxPasses() async throws {
        let ready = try ScreenFixture.screen("grok-01-idle-empty")
        let draft = try ScreenFixture.screen("grok-02-idle-draft")
        let asked = Events()
        let concern: @MainActor (String, ANSIScreen) -> String? = { text, screen in
            asked.entries.append(text)
            return screen.rows == ready.rows ? "Held for what Chat knows." : nil
        }
        let preflight = try #require(
            ComposerDeliveryPolicy.chat(
                rules: Self.grokRules, activity: { .idle }, readScreen: { ready }, sendConcern: concern
            ).preflight)
        let gated = try #require(
            ComposerDeliveryPolicy.chat(
                rules: Self.grokRules, activity: { .idle }, readScreen: { draft }, sendConcern: concern
            ).preflight)

        #expect(await preflight("hello") == .unconfirmedInputBox("Held for what Chat knows."))
        #expect(asked.entries == ["hello "])
        // A box the gate holds never gets that far.
        #expect(
            await gated("hello")
                == .unconfirmedInputBox(
                    "Grok Build's input box already has text, such as a draft or a message Stop put back. Send or clear it in the terminal first. Sending anyway adds your message to it."
                ))
        #expect(asked.entries == ["hello "])
    }

    /// Nothing is awaited between the screen read, the check and the
    /// paste, so the check sees the screen the paste meets.
    @Test func theSendConcernRunsBetweenTheGateAndThePrompt() async throws {
        let ready = try ScreenFixture.screen("grok-01-idle-empty")
        let draft = try ScreenFixture.screen("grok-02-idle-draft")
        let events = Events()
        let transport = ScriptedTransport()
        let composer = AgentComposerStore(target: "w1:p1") { params in
            await MainActor.run { events.entries.append("prompt") }
            return try await transport.promptAgent(params)
        }
        func policy(_ screen: ANSIScreen) -> ComposerDeliveryPolicy {
            .chat(
                rules: Self.grokRules, activity: { .idle },
                readScreen: {
                    events.entries.append("read")
                    return screen
                },
                sendConcern: { _, _ in
                    events.entries.append("concern")
                    return nil
                },
                pause: { _ in })
        }

        composer.replaceDraft(with: "hello")
        await composer.send(policy: policy(ready))
        #expect(Array(events.entries.prefix(3)) == ["read", "concern", "prompt"])

        // Held at the input box: neither the check nor the paste runs.
        events.entries = []
        composer.replaceDraft(with: "again")
        await composer.send(policy: policy(draft))
        #expect(events.entries.filter { $0 != "read" }.isEmpty)
        #expect(await transport.agentPromptParams.count == 1)
    }

    /// Chat registers the send just before the screen read, so the
    /// witness mark a new send takes is on its way before `agent.read`. A
    /// Blocked Agent's send, refused first, registers nothing.
    @Test func theSendRegistersBeforeTheScreenRead() async throws {
        let ready = try ScreenFixture.screen("grok-01-idle-empty")
        let events = Events()
        let readScreen: @MainActor () async throws -> ANSIScreen = {
            events.entries.append("read")
            return ready
        }
        let concern: @MainActor (String, ANSIScreen) -> String? = { _, _ in
            events.entries.append("concern")
            return nil
        }
        let register: @MainActor () -> Void = { events.entries.append("register") }
        let preflight = try #require(
            ComposerDeliveryPolicy.chat(
                rules: Self.grokRules, activity: { .idle }, readScreen: readScreen, sendConcern: concern,
                willReadScreen: register
            ).preflight)
        let blocked = try #require(
            ComposerDeliveryPolicy.chat(
                rules: Self.grokRules, activity: { .blocked }, readScreen: readScreen, sendConcern: concern,
                willReadScreen: register
            ).preflight)

        #expect(await preflight("hello") == nil)
        #expect(events.entries == ["register", "read", "concern"])
        events.entries = []
        #expect(await blocked("hello") == .agentBlocked)
        #expect(events.entries.isEmpty)
    }

    @Test func theRulesShapeWhatIsSentAndRefused() {
        let policy = Self.policy { Self.draft("") }

        #expect(policy.route == .chat)
        #expect(!policy.insertsIntoAttachWhenBlocked)
        #expect(policy.outgoingText("/compact") == "/compact ")
        #expect(policy.validate("!rm -rf build") != nil)
    }
}

/// Chat's reading of the Composer's messages: what the store matches, and
/// the echoes it still shows.
@MainActor
@Suite("Chat Composer echoes")
struct ChatComposerEchoesTests {
    private static let rules = ChatSendRules(
        program: .codex,
        commands: ChatCommandMenu.commands(
            skills: [AgentSkill(scope: .global, name: "review", description: nil, commandPrefix: "$")],
            agentIsIdle: true, program: .codex))

    private static func policy(verify: (@MainActor (String) async -> Bool)? = nil) -> ComposerDeliveryPolicy {
        ComposerDeliveryPolicy(
            route: .chat, insertsIntoAttachWhenBlocked: false, outgoingText: { rules.outgoingText($0) },
            validate: { rules.validate($0) }, preflight: nil, verify: verify)
    }

    private static func store(_ transport: ScriptedTransport) -> AgentComposerStore {
        AgentComposerStore(target: "w1:p1") { params in try await transport.promptAgent(params) }
    }

    @Test func onlyChatsMessagesAreMatchedAsHerdrTypedThem() async {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "from the terminal")
        await store.send()
        store.replaceDraft(with: "/review the diff")
        await store.send(policy: Self.policy())

        let sent = ChatComposerEchoes.sentMessages(store.messages, rules: Self.rules)

        #expect(sent.map(\.text) == ["$review the diff "])
        #expect(sent.map(\.isDelivered) == [true])
    }

    @Test func aRecordedMessageGivesWayToItsEntry() async {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "one")
        await store.send(policy: Self.policy())
        store.replaceDraft(with: "two")
        await store.send(policy: Self.policy())
        let ids = store.messages.map(\.id)

        let echoes = ChatComposerEchoes.pending(
            store.messages, statuses: [ids[0]: .recorded, ids[1]: .overdue])

        #expect(echoes.map(\.text) == ["two"])
        #expect(echoes.map(\.state) == [.unconfirmed])
    }

    @Test func aMessageTheStoreHasNotSeenGetsNoEcho() async {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "earlier")
        await store.send(policy: Self.policy())

        #expect(ChatComposerEchoes.pending(store.messages, statuses: [:]).isEmpty)
    }

    @Test func onlyTheLatestFailureShows() async {
        let transport = ScriptedTransport()
        await transport.setAgentPromptFailures([TransportError.timedOut, TransportError.timedOut])
        let store = Self.store(transport)
        store.replaceDraft(with: "first")
        await store.send(policy: Self.policy())
        store.replaceDraft(with: "second")
        await store.send(policy: Self.policy())

        let echoes = ChatComposerEchoes.pending(store.messages, statuses: [:])

        #expect(echoes.map(\.text) == ["second"])
        guard case .failed = echoes.first?.state else {
            Issue.record("Expected a failed echo")
            return
        }
    }

    @Test func textLeftInTheInputBoxShowsAsNotDelivered() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "stuck")
        await store.send(policy: Self.policy(verify: { _ in false }))
        try await waitUntil("the verify task should mark the message") {
            store.messages.first?.state == .undelivered
        }
        let id = try #require(store.messages.first?.id)

        let echoes = ChatComposerEchoes.pending(store.messages, statuses: [id: .awaiting])

        #expect(echoes.map(\.state) == [.notDelivered])
    }

    /// What the store's send guard goes on: a send the Composer saw go, against one
    /// whose text stayed in the box.
    @Test func textLeftInTheInputBoxIsTheOneThatMayNotHaveGone() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "went")
        await store.send(policy: Self.policy())
        store.replaceDraft(with: "stuck")
        await store.send(policy: Self.policy(verify: { _ in false }))
        try await waitUntil("the verify task should mark the message") {
            store.messages.last?.state == .undelivered
        }

        let sent = ChatComposerEchoes.sentMessages(store.messages, rules: Self.rules)

        #expect(sent.map(\.isDelivered) == [true, true])
        #expect(sent.map(\.mayNotHaveGone) == [false, true])
    }

    /// Text left in the input box that the user cleared there since: what
    /// the Chat store last saw in the box outranks the check after the send.
    @Test func textClearedFromTheInputBoxSinceShowsAsDiscarded() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "stuck")
        await store.send(policy: Self.policy(verify: { _ in false }))
        try await waitUntil("the verify task should mark the message") {
            store.messages.first?.state == .undelivered
        }
        let id = try #require(store.messages.first?.id)

        let echoes = ChatComposerEchoes.pending(store.messages, statuses: [id: .discarded])

        #expect(echoes.map(\.state) == [.discarded])
    }

    /// A `/compact` Pi said it had nothing to compact for.
    @Test func aRefusedSendSaysWhatTheProgramSaid() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "/compact")
        await store.send(policy: Self.policy())
        let id = try #require(store.messages.first?.id)

        let echoes = ChatComposerEchoes.pending(
            store.messages, statuses: [id: .refused("Pi had nothing to compact.")])

        #expect(echoes.map(\.state) == [.refused("Pi had nothing to compact.")])
    }

    /// The Agent's own log says another session took the send, which
    /// outranks the check after the send finding its text in the box.
    @Test func aMisdirectedSendSaysWhereItWent() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "say KIWI")
        await store.send(policy: Self.policy())
        store.replaceDraft(with: "stuck")
        await store.send(policy: Self.policy(verify: { _ in false }))
        try await waitUntil("the verify task should mark the message") {
            store.messages.last?.state == .undelivered
        }
        let ids = store.messages.map(\.id)

        let echoes = ChatComposerEchoes.pending(
            store.messages, statuses: [ids[0]: .misdirected, ids[1]: .misdirected])

        #expect(echoes.map(\.state) == [.misdirected, .misdirected])
    }

    /// A steer Esc put back in Pi's or Oh My Pi's input box.
    @Test func aSendFoundBackInTheInputBoxShowsAsNotDelivered() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "say KIWI")
        await store.send(policy: Self.policy())
        let id = try #require(store.messages.first?.id)

        let echoes = ChatComposerEchoes.pending(store.messages, statuses: [id: .returned])

        #expect(echoes.map(\.state) == [.notDelivered])
    }

    /// A steer Esc put back that the user then cleared in the terminal: it
    /// was never delivered, so it never reads as sent.
    @Test func aSendClearedFromTheInputBoxShowsAsDiscarded() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "say KIWI")
        await store.send(policy: Self.policy())
        let id = try #require(store.messages.first?.id)

        let echoes = ChatComposerEchoes.pending(store.messages, statuses: [id: .discarded])

        #expect(echoes.map(\.state) == [.discarded])
    }

    /// Like a failure, a discarded send shows only while it is Chat's
    /// latest message; one sent since moves the conversation on.
    @Test func aDiscardedSendGivesWayToANewerMessage() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "say KIWI")
        await store.send(policy: Self.policy())
        store.replaceDraft(with: "say yes")
        await store.send(policy: Self.policy())
        let ids = store.messages.map(\.id)

        let echoes = ChatComposerEchoes.pending(
            store.messages, statuses: [ids[0]: .discarded, ids[1]: .awaiting])

        #expect(echoes.map(\.text) == ["say yes"])
        #expect(echoes.map(\.state) == [.sent])
    }

    /// What keeps agy's Stop from taking the open turn for the one it
    /// stops: a send whose echo still waits. An overdue one, an earlier send
    /// the program never recorded, must not keep it from every later turn.
    @Test func onlyASendWhoseEchoStillWaitsAwaitsItsRecord() async {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "lost")
        await store.send(policy: Self.policy())
        store.replaceDraft(with: "run sleep 40")
        await store.send(policy: Self.policy())
        let ids = store.messages.map(\.id)

        #expect(!ChatComposerEchoes.awaitsRecord(store.messages, statuses: [ids[0]: .overdue, ids[1]: .recorded]))
        #expect(ChatComposerEchoes.awaitsRecord(store.messages, statuses: [ids[0]: .overdue, ids[1]: .awaiting]))
        #expect(!ChatComposerEchoes.awaitsRecord(store.messages, statuses: [:]), "sent before Chat watched")
    }

    @Test func anAnsweredQuestionEchoShowsOnlyForTheLatestSendAndDoesNotAwaitRecord() async throws {
        let transport = ScriptedTransport()
        let store = Self.store(transport)
        store.replaceDraft(with: "ZZPURPLE")
        await store.send(policy: Self.policy())
        store.replaceDraft(with: "ZZORANGE")
        await store.send(policy: Self.policy())
        let ids = store.messages.map(\.id)

        let statuses: [UUID: AgentChatStore.SendStatus] = [
            ids[0]: .answeredQuestion,
            ids[1]: .answeredQuestion,
        ]
        let echoes = ChatComposerEchoes.pending(store.messages, statuses: statuses)

        #expect(echoes.map(\.text) == ["ZZORANGE"])
        #expect(echoes.map(\.state) == [.answeredQuestion])
        #expect(!ChatComposerEchoes.awaitsRecord(store.messages, statuses: statuses))
        #expect(ComposerRefusal.notSubmitted("check terminal").suggestsTerminal)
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
