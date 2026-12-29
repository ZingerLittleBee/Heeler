import Foundation
import Testing

import HeelerChatCore
import HeelerChatCoreTestSupport
import HeelerCore
import HeelerCoreTestSupport
import HeelerDomain
import HeelerDomainTestSupport
import HeelerExtensionCore

@Suite("After I answer ring")
struct AfterAnswerRingTests {
    private let studio = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
    private let laptop = UUID(uuidString: "00000000-0000-0000-0000-0000000000B2")!

    private func agent(
        _ paneID: String, _ status: AgentStatus, host: UUID? = nil, hostName: String = "Studio",
        workspace: String? = nil, snapshotOrder: Int? = nil
    ) -> ConsoleAgent {
        ConsoleAgent(
            hostID: host ?? studio, hostName: hostName,
            agent: Agent(.fixture(paneID: paneID, status: status, kind: "claude", title: "Task", name: nil)),
            workspaceLabel: workspace, repositoryCheckout: nil, snapshotOrder: snapshotOrder)
    }

    private func next(
        after current: String, in agents: [ConsoleAgent], pins: [String: Int] = [:], offline: Set<UUID> = [],
        filter: Set<UUID> = [], includingDone: Bool = false
    ) -> AfterAnswerRing.Target? {
        AfterAnswerRing.next(
            after: ConsoleAgent.ID(hostID: studio, paneID: current), in: agents, serverOrder: [:],
            pinRank: { pins[$0.agent.paneID] }, isConnected: { !offline.contains($0) }, hostFilter: filter,
            includingDone: includingDone)
    }

    @Test func theNextBlockedAgentFollowsInOrderAndSkipsTheOthers() {
        let agents = [
            agent("p1", .blocked, snapshotOrder: 1), agent("p2", .working, snapshotOrder: 2),
            agent("p3", .blocked, snapshotOrder: 3), agent("p4", .idle, snapshotOrder: 4),
            agent("p5", .blocked, snapshotOrder: 5),
        ]
        let target = next(after: "p1", in: agents)
        #expect(target?.agent.agent.paneID == "p3")
        #expect(target?.othersWaiting == 1)
    }

    @Test func theRingWrapsAndNeverReturnsToTheAgentJustAnswered() {
        let agents = [agent("p1", .blocked, snapshotOrder: 1), agent("p2", .working, snapshotOrder: 2),
                      agent("p3", .blocked, snapshotOrder: 3)]
        #expect(next(after: "p3", in: agents)?.agent.agent.paneID == "p1")
        let alone = [agent("p1", .blocked, snapshotOrder: 1), agent("p2", .working, snapshotOrder: 2)]
        #expect(next(after: "p1", in: alone) == nil)
    }

    @Test func theAgentJustAnsweredIsStillBlockedAndStillSkipped() {
        let agents = [agent("p1", .blocked, snapshotOrder: 1), agent("p2", .blocked, snapshotOrder: 2)]
        #expect(next(after: "p2", in: agents)?.agent.agent.paneID == "p1")
        #expect(next(after: "p2", in: agents)?.othersWaiting == 0)
    }

    @Test func theRingKeepsItsPlaceWhenTheAnsweredAgentStopsBeingBlocked() {
        let agents = [agent("p1", .blocked, snapshotOrder: 1), agent("p2", .working, snapshotOrder: 2),
                      agent("p3", .blocked, snapshotOrder: 3), agent("p4", .blocked, snapshotOrder: 4)]
        #expect(next(after: "p2", in: agents)?.agent.agent.paneID == "p3")
    }

    @Test func anAgentThatIsGoneStartsTheRingFromItsTop() {
        let agents = [agent("p1", .blocked, snapshotOrder: 1), agent("p3", .blocked, snapshotOrder: 3)]
        #expect(next(after: "gone", in: agents)?.agent.agent.paneID == "p1")
    }

    @Test func pinnedAgentsComeFirstInTheRing() {
        let agents = [agent("p1", .blocked, snapshotOrder: 1), agent("p2", .blocked, snapshotOrder: 2),
                      agent("p3", .blocked, snapshotOrder: 3), agent("p4", .working, snapshotOrder: 4)]
        let pins = ["p3": 0, "p2": 1]
        #expect(next(after: "p4", in: agents, pins: pins)?.agent.agent.paneID == "p3")
        #expect(next(after: "p3", in: agents, pins: pins)?.agent.agent.paneID == "p2")
        #expect(next(after: "p2", in: agents, pins: pins)?.agent.agent.paneID == "p1")
    }

    @Test func theDefaultTargetsAreBlockedAndErrorAndNeverDone() {
        let statuses = AfterAnswerRing.targetStatuses(includingDone: false)
        #expect(statuses == [.blocked, .error])
        #expect(AfterAnswerRing.targetStatuses(includingDone: true) == [.blocked, .error, .done])
    }

    @Test func theTargetsAreTheStatusesAnInAppBannerAnnouncesNoMoreAndNoLess() {
        #expect(AfterAnswerRing.targetStatuses(includingDone: true) == AgentStatus.inAppBannerStatuses)
        #expect(AgentStatus.inAppBannerStatuses == [.blocked, .error, .done])
        for status in [AgentStatus.blocked, .error, .done] { #expect(status.raisesInAppBanner) }
        for status in [AgentStatus.idle, .working, .unknown, AgentStatus(rawValue: "paused")] {
            #expect(!status.raisesInAppBanner)
            #expect(!AfterAnswerRing.targetStatuses(includingDone: true).contains(status))
        }
    }

    @Test func anErrorAgentIsATargetWhetherOrNotFinishedAgentsAreIncluded() {
        let agents = [agent("p1", .blocked, snapshotOrder: 1), agent("p2", .error, snapshotOrder: 2)]
        for includingDone in [false, true] {
            let target = next(after: "p1", in: agents, includingDone: includingDone)
            #expect(target?.agent.agent.paneID == "p2")
            #expect(target?.othersWaiting == 0)
        }
    }

    @Test func aDoneAgentIsSkippedUntilFinishedAgentsAreIncluded() {
        let agents = [agent("p1", .blocked, snapshotOrder: 1), agent("p2", .done, snapshotOrder: 2),
                      agent("p3", .blocked, snapshotOrder: 3)]
        #expect(next(after: "p1", in: agents)?.agent.agent.paneID == "p3")
        #expect(next(after: "p1", in: agents)?.othersWaiting == 0)
        #expect(next(after: "p1", in: agents, includingDone: true)?.agent.agent.paneID == "p2")
        #expect(next(after: "p1", in: agents, includingDone: true)?.othersWaiting == 1)
        let onlyDone = [agent("p1", .blocked, snapshotOrder: 1), agent("p2", .done, snapshotOrder: 2)]
        #expect(next(after: "p1", in: onlyDone) == nil)
        #expect(next(after: "p1", in: onlyDone, includingDone: true)?.agent.agent.paneID == "p2")
    }

    @Test func workingIdleAndUnknownAgentsAreNeverTargets() {
        let agents = [agent("p1", .blocked, snapshotOrder: 1), agent("p2", .working, snapshotOrder: 2),
                      agent("p3", .idle, snapshotOrder: 3), agent("p4", .unknown, snapshotOrder: 4),
                      agent("p5", AgentStatus(rawValue: "paused"), snapshotOrder: 5)]
        #expect(next(after: "p1", in: agents, includingDone: true) == nil)
    }

    @Test func aDoneAgentFollowsTheSameOrderWrapPinsAndCount() {
        let agents = [agent("p1", .done, snapshotOrder: 1), agent("p2", .blocked, snapshotOrder: 2),
                      agent("p3", .done, snapshotOrder: 3), agent("p4", .error, snapshotOrder: 4)]
        #expect(next(after: "p2", in: agents, includingDone: true)?.agent.agent.paneID == "p3")
        #expect(next(after: "p2", in: agents, includingDone: true)?.othersWaiting == 2)
        #expect(next(after: "p4", in: agents, includingDone: true)?.agent.agent.paneID == "p1")
        #expect(next(after: "p4", in: agents)?.agent.agent.paneID == "p2")
        let pins = ["p3": 0]
        #expect(next(after: "p2", in: agents, pins: pins, includingDone: true)?.agent.agent.paneID == "p4")
        #expect(next(after: "p4", in: agents, pins: pins, includingDone: true)?.agent.agent.paneID == "p3")
        #expect(next(after: "p3", in: agents, pins: pins, includingDone: true)?.agent.agent.paneID == "p1")
    }

    @Test func aDoneAgentOnAHiddenOrDisconnectedHostIsSkipped() {
        let agents = [
            agent("p1", .blocked, snapshotOrder: 1),
            agent("q1", .done, host: laptop, hostName: "Studio2", snapshotOrder: 1),
        ]
        #expect(next(after: "p1", in: agents, includingDone: true)?.agent.agent.paneID == "q1")
        #expect(next(after: "p1", in: agents, filter: [studio], includingDone: true) == nil)
        #expect(next(after: "p1", in: agents, offline: [laptop], includingDone: true) == nil)
    }

    @Test func agentsOnADisconnectedHostAreSkipped() {
        let alpha = UUID(uuidString: "00000000-0000-0000-0000-0000000000C3")!
        let beta = UUID(uuidString: "00000000-0000-0000-0000-0000000000D4")!
        let gamma = UUID(uuidString: "00000000-0000-0000-0000-0000000000E5")!
        let agents = [
            agent("a1", .blocked, host: alpha, hostName: "Alpha"),
            agent("b1", .blocked, host: beta, hostName: "Beta"),
            agent("g1", .blocked, host: gamma, hostName: "Gamma"),
        ]
        let current = ConsoleAgent.ID(hostID: alpha, paneID: "a1")
        func target(offline: Set<UUID>) -> AfterAnswerRing.Target? {
            AfterAnswerRing.next(
                after: current, in: agents, serverOrder: [:], pinRank: { _ in nil },
                isConnected: { !offline.contains($0) }, hostFilter: [])
        }
        #expect(target(offline: [])?.agent.agent.paneID == "b1")
        #expect(target(offline: [beta])?.agent.agent.paneID == "g1")
        #expect(target(offline: [beta])?.othersWaiting == 0)
        #expect(target(offline: [beta, gamma]) == nil)
    }

    @Test func theHostFilterHidesAgentsFromTheRing() {
        let agents = [
            agent("p1", .blocked, snapshotOrder: 1),
            agent("q1", .blocked, host: laptop, hostName: "Studio2", snapshotOrder: 1),
        ]
        #expect(next(after: "p1", in: agents)?.agent.agent.paneID == "q1")
        #expect(next(after: "p1", in: agents, filter: [studio]) == nil)
        #expect(next(after: "p1", in: agents, filter: [studio, laptop])?.agent.agent.paneID == "q1")
    }

    @Test func theCountIsEveryOtherAgentWaiting() {
        let agents = (1...4).map { (number: Int) -> ConsoleAgent in agent("p\(number)", .blocked, snapshotOrder: number) }
        #expect(next(after: "p1", in: agents)?.othersWaiting == 2)
    }

    @Test func equalKeysKeepOneOrderWhateverTheInputOrder() {
        let a = agent("p1", .blocked, workspace: "Same")
        let b = agent("p2", .blocked, workspace: "Same")
        let c = agent("p3", .blocked, workspace: "Same")
        #expect(next(after: "p1", in: [c, a, b])?.agent.agent.paneID == "p2")
        #expect(next(after: "p1", in: [b, c, a])?.agent.agent.paneID == "p2")
    }
}

@MainActor
@Suite("After I answer mode and label")
struct AfterAnswerModeTests {
    @Test func stayIsTheDefaultAndOnlyNextIsGo() {
        #expect(AfterAnswerMode(stored: nil) == .stay)
        #expect(AfterAnswerMode(stored: "stay") == .stay)
        #expect(AfterAnswerMode(stored: "ask") == .stay)
        #expect(AfterAnswerMode(stored: "next") == .next)
        #expect(AfterAnswerMode.next.rawValue == "next")
    }

    @Test func togglingSwapsTheTwoModes() {
        #expect(AfterAnswerMode.stay.toggled == .next)
        #expect(AfterAnswerMode.next.toggled == .stay)
    }

    @Test func theModeIsStoredUnderItsKeyAndReadBackAtFireTime() {
        let defaults = InMemoryUserDefaults()
        #expect(AfterAnswerMode.defaultsKey == "chat.after-answer")
        #expect(AfterAnswerMode.current(in: defaults) == .stay)
        defaults.set("next", forKey: AfterAnswerMode.defaultsKey)
        #expect(AfterAnswerMode.current(in: defaults) == .next)
        defaults.set("stay", forKey: AfterAnswerMode.defaultsKey)
        #expect(AfterAnswerMode.current(in: defaults) == .stay)
    }

    @Test func finishedAgentsAreOffByDefaultAndAMissingValueReadsOff() {
        let defaults = InMemoryUserDefaults()
        #expect(AfterAnswerFinished.defaultsKey == "chat.after-answer-finished")
        #expect(!AfterAnswerFinished.current(in: defaults))
        defaults.set(true, forKey: AfterAnswerFinished.defaultsKey)
        #expect(AfterAnswerFinished.current(in: defaults))
        defaults.set(false, forKey: AfterAnswerFinished.defaultsKey)
        #expect(!AfterAnswerFinished.current(in: defaults))
        defaults.removeObject(forKey: AfterAnswerFinished.defaultsKey)
        #expect(!AfterAnswerFinished.current(in: defaults))
    }

    @Test func theFinishedChoiceDoesNotChangeTheModeAndTheModeDoesNotChangeIt() {
        let defaults = InMemoryUserDefaults()
        defaults.set(true, forKey: AfterAnswerFinished.defaultsKey)
        #expect(AfterAnswerMode.current(in: defaults) == .stay)
        defaults.set("next", forKey: AfterAnswerMode.defaultsKey)
        #expect(AfterAnswerFinished.current(in: defaults))
    }

    @Test func theLabelNamesTheAgentAndHowManyMoreNeedYou() {
        #expect(AfterAnswerLabelText.wentTo("Checkout · Claude", status: .blocked, othersWaiting: 2) == "Went to Checkout · Claude. 2 more need you")
        #expect(AfterAnswerLabelText.wentTo("Checkout · Claude", status: .blocked, othersWaiting: 1) == "Went to Checkout · Claude. 1 more needs you")
        #expect(AfterAnswerLabelText.wentTo("Checkout · Claude", status: .blocked, othersWaiting: 0) == "Went to Checkout · Claude")
        #expect(AfterAnswerLabelText.noOtherAgent == "No other Agent needs you")
    }

    @Test func theLabelNamesTheStatusOfADoneOrErrorAgentOnly() {
        #expect(AfterAnswerLabelText.wentTo("Docs · Claude", status: .done, othersWaiting: 0) == "Went to Docs · Claude (Done)")
        #expect(AfterAnswerLabelText.wentTo("Docs · Claude", status: .done, othersWaiting: 2) == "Went to Docs · Claude (Done). 2 more need you")
        #expect(AfterAnswerLabelText.wentTo("Docs · Claude", status: .error, othersWaiting: 1) == "Went to Docs · Claude (Error). 1 more needs you")
    }

    @Test func switchingTheModeSaysWhatItIsNow() {
        #expect(AfterAnswerLabelText.switched(to: .stay) == "After I answer: Stay on this screen")
        #expect(AfterAnswerLabelText.switched(to: .next) == "After I answer: Go to the next Agent that needs you")
    }
}

@MainActor
@Suite("After I answer confirmed answers")
struct AfterAnswerCountTests {
    private func dialog() throws -> BlockedDialog {
        let screen = try ScreenFixture.screen("claude-03-bash-touch-permission")
        return try #require(BlockedDialogParser.parse(screen, program: .claude).dialog)
    }

    @Test func anApprovalCountsAndEscAndDeclinesDoNot() throws {
        let dialog = try dialog()
        let approve = try #require(dialog.options.first { $0.role == .approve })
        let decline = try #require(dialog.options.first { $0.role == .decline })
        #expect(BlockedCardStore.countsAsAnswer(.choose(ordinal: approve.ordinal), kind: .answer, on: dialog))
        #expect(!BlockedCardStore.countsAsAnswer(.dismiss, kind: .answer, on: dialog))
        #expect(!BlockedCardStore.countsAsAnswer(.choose(ordinal: decline.ordinal), kind: .decline, on: dialog))
        #expect(!BlockedCardStore.countsAsAnswer(.amend(ordinal: decline.ordinal, note: "use b"), kind: .answer, on: dialog))
        #expect(!BlockedCardStore.countsAsAnswer(.choose(ordinal: approve.ordinal), kind: .unknown, on: dialog))
    }

    @Test func aFollowUpCardImmediatelyAfterApprovalDoesNotCount() async throws {
        let first = try ScreenFixture.screen("codex-01-x1-exec")
        let followUp = try ScreenFixture.screen("codex-02-x2-patch")
        actor ScreenBox {
            var answered = false
            func markAnswered() { answered = true }
            func isAnswered() -> Bool { answered }
        }
        let box = ScreenBox()
        var io = BlockedScreenIO(
            readScreen: { await box.isAnswered() ? followUp : first },
            sendKeys: { _ in },
            paste: { _ in })
        io.answerCodex = { _ in
            await box.markAnswered()
            return .delivered
        }
        let store = BlockedCardStore(program: .codex, io: io, clock: ManualClock().clock)
        store.update(activity: .blocked)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("No initial card")
            return
        }
        let approve = try #require(card.dialog.options.first { $0.role == .approve })
        await store.perform(.choose(ordinal: approve.ordinal), shownCard: card)

        #expect(store.confirmedAnswerCount == 0)
        guard case .card(let nextCard) = store.content else {
            Issue.record("Expected follow-up card")
            return
        }
        #expect(nextCard.dialog.fingerprint != card.dialog.fingerprint)
    }

    @Test func canLeaveAfterAnswerRejectsWhenAFollowUpDialogAppearsOnScreen() async throws {
        let first = try ScreenFixture.screen("codex-01-x1-exec")
        let followUp = try ScreenFixture.screen("codex-02-x2-patch")
        let empty = ANSIScreen(rows: [])
        actor ScreenBox {
            var current: ANSIScreen
            init(_ initial: ANSIScreen) { current = initial }
            func set(_ next: ANSIScreen) { current = next }
            func read() -> ANSIScreen { current }
        }
        let box = ScreenBox(first)
        var io = BlockedScreenIO(
            readScreen: { await box.read() },
            sendKeys: { _ in },
            paste: { _ in })
        io.answerCodex = { _ in
            await box.set(empty)
            return .delivered
        }
        let store = BlockedCardStore(program: .codex, io: io, clock: ManualClock().clock)
        store.update(activity: .blocked)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("No initial card")
            return
        }
        let approve = try #require(card.dialog.options.first { $0.role == .approve })
        await store.perform(.choose(ordinal: approve.ordinal), shownCard: card)

        #expect(store.confirmedAnswerCount == 1)
        #expect(store.content == .none)

        await box.set(followUp)
        #expect(await store.canLeaveAfterAnswer() == false)
        guard case .card(let nextCard) = store.content else {
            Issue.record("Expected follow-up card to be presented")
            return
        }
        #expect(nextCard.dialog.fingerprint != card.dialog.fingerprint)
    }

    @Test func canLeaveAfterAnswerRejectsWhenFollowUpDialogDrawsWhileActivityIsStillWorking() async throws {
        let first = try ScreenFixture.screen("codex-01-x1-exec")
        let followUp = try ScreenFixture.screen("codex-02-x2-patch")
        let empty = ANSIScreen(rows: [])
        actor ScreenBox {
            var current: ANSIScreen
            init(_ initial: ANSIScreen) { current = initial }
            func set(_ next: ANSIScreen) { current = next }
            func read() -> ANSIScreen { current }
        }
        let box = ScreenBox(first)
        var io = BlockedScreenIO(
            readScreen: { await box.read() },
            sendKeys: { _ in },
            paste: { _ in })
        io.answerCodex = { _ in
            await box.set(empty)
            return .delivered
        }
        let store = BlockedCardStore(program: .codex, io: io, clock: ManualClock().clock)
        store.update(activity: .blocked)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("No initial card")
            return
        }
        let approve = try #require(card.dialog.options.first { $0.role == .approve })
        await store.perform(.choose(ordinal: approve.ordinal), shownCard: card)

        store.update(activity: .working)
        await box.set(followUp)
        #expect(await store.canLeaveAfterAnswer() == false)
    }

    @Test func canLeaveAfterAnswerRejectsWhenActivityReentersBlockedBeforeDialogDraws() async throws {
        let first = try ScreenFixture.screen("codex-01-x1-exec")
        let empty = ANSIScreen(rows: [])
        actor ScreenBox {
            var current: ANSIScreen
            init(_ initial: ANSIScreen) { current = initial }
            func set(_ next: ANSIScreen) { current = next }
            func read() -> ANSIScreen { current }
        }
        let box = ScreenBox(first)
        var io = BlockedScreenIO(
            readScreen: { await box.read() },
            sendKeys: { _ in },
            paste: { _ in })
        io.answerCodex = { _ in
            await box.set(empty)
            return .delivered
        }
        let store = BlockedCardStore(program: .codex, io: io, clock: ManualClock().clock)
        store.update(activity: .blocked)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("No initial card")
            return
        }
        let approve = try #require(card.dialog.options.first { $0.role == .approve })
        await store.perform(.choose(ordinal: approve.ordinal), shownCard: card)

        store.update(activity: .working)
        store.update(activity: .blocked)
        #expect(store.content == .none)
        #expect(await store.canLeaveAfterAnswer() == false)
    }

    @Test func canLeaveAfterAnswerAllowsLeavingWhenStaleBlockedHasNoDialogOnScreen() async throws {
        let first = try ScreenFixture.screen("codex-01-x1-exec")
        let empty = ANSIScreen(rows: [])
        actor ScreenBox {
            var current: ANSIScreen
            init(_ initial: ANSIScreen) { current = initial }
            func set(_ next: ANSIScreen) { current = next }
            func read() -> ANSIScreen { current }
        }
        let box = ScreenBox(first)
        var io = BlockedScreenIO(
            readScreen: { await box.read() },
            sendKeys: { _ in },
            paste: { _ in })
        io.answerCodex = { _ in
            await box.set(empty)
            return .delivered
        }
        let store = BlockedCardStore(program: .codex, io: io, clock: ManualClock().clock)
        store.update(activity: .blocked)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("No initial card")
            return
        }
        let approve = try #require(card.dialog.options.first { $0.role == .approve })
        await store.perform(.choose(ordinal: approve.ordinal), shownCard: card)

        #expect(store.confirmedAnswerCount == 1)
        #expect(store.content == .none)
        #expect(await store.canLeaveAfterAnswer() == true)
    }
}
