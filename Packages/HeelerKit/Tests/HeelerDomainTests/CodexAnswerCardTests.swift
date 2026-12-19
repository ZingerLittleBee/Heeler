import Foundation
import Testing

import HeelerCore
import HeelerExtensionCore
import HeelerChatCore
import HeelerDomain
import HeelerChatCoreTestSupport
import HeelerDomainTestSupport

private actor CodexApprovalHost {
    private let outcome: CodexAnswer.Outcome
    private let closesAfterAnswer: Bool
    private let screen: ANSIScreen?
    private var cleared = false
    private(set) var choices: [CodexAnswer.Choice] = []
    private(set) var keys = 0
    private(set) var recordedAnswers: [BlockedAnswerKind] = []

    init(outcome: CodexAnswer.Outcome, closesAfterAnswer: Bool = true, screen: ANSIScreen? = nil) {
        self.outcome = outcome
        self.closesAfterAnswer = closesAfterAnswer
        self.screen = screen
    }

    func read() throws -> ANSIScreen {
        if cleared || (closesAfterAnswer && outcome == .delivered && !choices.isEmpty) {
            return ANSIScreen(rows: [])
        }
        return try screen ?? ScreenFixture.screen("codex-01-x1-exec")
    }

    func clearScreen() {
        cleared = true
    }

    func typed() {
        keys += 1
    }

    func record(_ kind: BlockedAnswerKind) {
        recordedAnswers.append(kind)
    }

    func deliver(_ choice: CodexAnswer.Choice) -> CodexAnswer.Outcome {
        choices.append(choice)
        return outcome
    }
}

@MainActor
@Suite("Codex answer card", .timeLimit(.minutes(1)))
struct CodexAnswerCardTests {
    private static func approve(on host: CodexApprovalHost) async throws -> BlockedCardStore {
        var io = BlockedScreenIO(
            readScreen: { try await host.read() },
            sendKeys: { _ in await host.typed() },
            paste: { _ in await host.typed() })
        io.answerCodex = { choice in await host.deliver(choice) }
        let store = BlockedCardStore(program: .codex, io: io, clock: ManualClock().clock)
        store.update(activity: .blocked)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("No card")
            return store
        }
        let option = try #require(card.dialog.options.first { $0.role == .approve })
        await store.perform(.choose(ordinal: option.ordinal), shownCard: card)
        return store
    }

    @Test func theServerTakesAnApprovalWithoutKeys() async throws {
        let host = CodexApprovalHost(outcome: .delivered)

        _ = try await Self.approve(on: host)

        #expect(await host.choices.map(\.reply) == [.accept])
        #expect(await host.keys == 0)
    }

    @Test func anApprovalTheServerDoesNotHoldGoesAsKeys() async throws {
        let host = CodexApprovalHost(outcome: .absent)

        _ = try await Self.approve(on: host)

        #expect(await host.keys > 0)
    }

    @Test func anUnconfirmedServerAnswerBlocksResendingUntilTheScreenChanges() async throws {
        let host = CodexApprovalHost(outcome: .unknown)

        let store = try await Self.approve(on: host)

        #expect(store.progress == .unconfirmed)
        guard case .card(let card) = store.content else {
            Issue.record("No card")
            return
        }
        let decline = try #require(card.dialog.options.first { $0.role == .decline })
        await store.perform(.choose(ordinal: decline.ordinal), shownCard: card)

        #expect(await host.choices.map(\.reply) == [.accept])
        #expect(await host.keys == 0)

        await host.clearScreen()
        await store.refresh()
        #expect(store.progress == .ready)
    }

    @Test func aDeliveredAnswerThatStaysOnScreenRemainsUnconfirmedUntilTheScreenChanges() async throws {
        let host = CodexApprovalHost(outcome: .delivered, closesAfterAnswer: false)

        let store = try await Self.approve(on: host)

        #expect(store.progress == .unconfirmed)
        guard case .card(let card) = store.content else {
            Issue.record("No card")
            return
        }
        let decline = try #require(card.dialog.options.first { $0.role == .decline })
        await store.perform(.choose(ordinal: decline.ordinal), shownCard: card)

        #expect(await host.choices.map(\.reply) == [.accept])
        #expect(await host.keys == 0)

        await host.clearScreen()
        await store.refresh()
        #expect(store.progress == .ready)
    }

    @Test func aContinueWithoutRunningDeclineRecordsAsDecline() async throws {
        let screen = ScreenFixture.synthetic([
            "  " + SGR.bold + "Would you like to run the following command?" + SGR.reset,
            "",
            "  $ touch /tmp/probe",
            "",
            SGR.bold + SGR.reverse + "› 1. Yes, proceed (y)" + String(repeating: " ", count: 30) + SGR.reset,
            "  2. No, continue without running it (d)",
            "  3. No, and tell Codex what to do differently (" + SGR.bold + "esc" + SGR.reset + ")",
            "",
            "  " + SGR.dim + "Press " + SGR.reset + SGR.bold + "enter" + SGR.reset + SGR.dim + " to confirm or "
                + SGR.reset + SGR.bold + "esc" + SGR.reset + SGR.dim + " to cancel" + SGR.reset,
        ])
        let host = CodexApprovalHost(outcome: .delivered, screen: screen)
        var io = BlockedScreenIO(
            readScreen: { try await host.read() },
            sendKeys: { _ in await host.typed() },
            paste: { _ in await host.typed() })
        io.answerCodex = { choice in await host.deliver(choice) }
        io.recordAnswer = { kind in await host.record(kind) }
        let clock = ManualClock()
        let store = BlockedCardStore(program: .codex, io: io, clock: clock.clock)
        store.update(activity: .blocked)
        await store.refresh()
        _ = clock.advance(.seconds(5))
        guard case .card(let card) = store.content else {
            Issue.record("No card")
            return
        }
        await store.perform(.choose(ordinal: 2), shownCard: card)

        #expect(await host.choices.map(\.reply) == [.decline])
        #expect(await host.keys == 0)
        #expect(await host.recordedAnswers == [.decline])
        #expect(store.content == .none)
        #expect(store.composerFocusRequest == 1)
        #expect(store.replacesComposer == false)
    }

    @Test func aDeclineThroughTheServerHandsTheTurnBackToTheComposer() async throws {
        let host = CodexApprovalHost(outcome: .delivered)
        var io = BlockedScreenIO(
            readScreen: { try await host.read() },
            sendKeys: { _ in await host.typed() },
            paste: { _ in await host.typed() })
        io.answerCodex = { choice in await host.deliver(choice) }
        let clock = ManualClock()
        let store = BlockedCardStore(program: .codex, io: io, clock: clock.clock)
        store.update(activity: .blocked)
        await store.refresh()
        _ = clock.advance(.seconds(5))
        guard case .card(let card) = store.content else {
            Issue.record("No card")
            return
        }
        let decline = try #require(card.dialog.options.first { $0.role == .decline })
        await store.perform(.choose(ordinal: decline.ordinal), shownCard: card)

        #expect(await host.choices.map(\.reply) == [.cancel])
        #expect(await host.keys == 0)
        #expect(store.content == .none)
        #expect(store.composerFocusRequest == 1)
        #expect(store.replacesComposer == false)
    }

    @Test func anApprovalThroughTheServerLeavesNoUnreadableCard() async throws {
        let host = CodexApprovalHost(outcome: .delivered)
        var io = BlockedScreenIO(
            readScreen: { try await host.read() },
            sendKeys: { _ in await host.typed() },
            paste: { _ in await host.typed() })
        io.answerCodex = { choice in await host.deliver(choice) }
        let clock = ManualClock()
        let store = BlockedCardStore(program: .codex, io: io, clock: clock.clock)
        store.update(activity: .blocked)
        await store.refresh()
        _ = clock.advance(.seconds(5))
        guard case .card(let card) = store.content else {
            Issue.record("No card")
            return
        }
        let approve = try #require(card.dialog.options.first { $0.role == .approve })
        await store.perform(.choose(ordinal: approve.ordinal), shownCard: card)

        #expect(await host.choices.map(\.reply) == [.accept])
        #expect(await host.keys == 0)
        #expect(store.content == .none)
        #expect(store.composerFocusRequest == 0)
    }
}

@Suite("Codex shared server socket lookup")
struct CodexSharedServerSocketLookupTests {
    private static func info(argv: [String] = ["codex"], group: Int = 100) -> PaneProcessInfo {
        PaneProcessInfo(
            paneID: "pane-1",
            foregroundProcessGroupID: group,
            foregroundProcesses: [PaneProcessInfoProcess(name: "codex", pid: group, argv: argv)])
    }

    private static func codexFacts(
        descendants: [String] = [],
        home: HostProcessReader.Variable = .value("/Users/alice"),
        codexHome: HostProcessReader.Variable = .unset,
        openFiles: HostProcessReader.Reading<[String]> = .value([])
    ) -> HostProcessReader.Facts {
        HostProcessReader.Facts(
            variables: ["HOME": home, "CODEX_HOME": codexHome],
            openFiles: openFiles,
            arguments: .value([]),
            name: "codex",
            descendants: .value(descendants))
    }

    @Test func aSharedDaemonCodexUsesItsHomeControlSocketAndIgnoresManagedDaemonChild() {
        let daemon = HostProcessReader.Facts(
            variables: ["HOME": .value("/Users/alice"), "CODEX_HOME": .unset],
            openFiles: .value(["/Users/alice/.codex/sessions/2026/12/19/rollout-2026-12-19T00-00-00-01900000-0000-7000-8000-000000000001.jsonl"]),
            arguments: .value(["--managed-daemon"]),
            name: "codex")
        let facts = [
            "100": Self.codexFacts(descendants: ["101"]),
            "101": daemon,
        ]

        let socket = HostConsoleProjection.codexSharedServerSocketPath(info: Self.info(), root: "100", facts: facts)
        #expect(socket == "/Users/alice/.codex/app-server-control/app-server-control.sock")
    }

    @Test func aCustomCodexHomeResolvesItsOwnControlSocket() {
        let facts = [
            "100": Self.codexFacts(codexHome: .value("/tmp/custom-codex/"))
        ]

        let socket = HostConsoleProjection.codexSharedServerSocketPath(info: Self.info(), root: "100", facts: facts)
        #expect(socket == "/tmp/custom-codex/app-server-control/app-server-control.sock")
    }

    @Test func aCodexHoldingItsOwnRolloutFallsBackToKeys() {
        let rollout = "/Users/alice/.codex/sessions/2026/12/19/rollout-2026-12-19T00-00-00-01900000-0000-7000-8000-000000000001.jsonl"
        let facts = [
            "100": Self.codexFacts(openFiles: .value([rollout]))
        ]

        let socket = HostConsoleProjection.codexSharedServerSocketPath(info: Self.info(), root: "100", facts: facts)
        #expect(socket == nil)
    }

    @Test func aCodexHoldingAThreadLockFallsBackToKeys() {
        let lock = "/Users/alice/.codex/thread-writer-locks/01900000-0000-7000-8000-000000000001.lock"
        let facts = [
            "100": Self.codexFacts(openFiles: .value([lock]))
        ]

        let socket = HostConsoleProjection.codexSharedServerSocketPath(info: Self.info(), root: "100", facts: facts)
        #expect(socket == nil)
    }

    @Test func unreadableOpenFilesOrEnvironmentFallsBackToKeys() {
        let unreadableFiles = ["100": Self.codexFacts(openFiles: .unavailable)]
        let unreadableEnv = ["100": Self.codexFacts(home: .unavailable, codexHome: .unavailable)]

        #expect(HostConsoleProjection.codexSharedServerSocketPath(info: Self.info(), root: "100", facts: unreadableFiles) == nil)
        #expect(HostConsoleProjection.codexSharedServerSocketPath(info: Self.info(), root: "100", facts: unreadableEnv) == nil)
    }

    @Test func aNoDaemonLaunchReturnsNil() {
        let facts = ["100": Self.codexFacts()]
        let socket = HostConsoleProjection.codexSharedServerSocketPath(
            info: Self.info(argv: ["codex", "--no-daemon"]), root: "100", facts: facts)
        #expect(socket == nil)
    }
}
