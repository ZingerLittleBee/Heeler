import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerDomain
import HeelerChatCoreTestSupport
import HeelerDomainTestSupport

private actor CodexApprovalHost {
    private let outcome: CodexAnswer.Outcome
    private let closesAfterAnswer: Bool
    private var cleared = false
    private(set) var choices: [CodexAnswer.Choice] = []
    private(set) var keys = 0

    init(outcome: CodexAnswer.Outcome, closesAfterAnswer: Bool = true) {
        self.outcome = outcome
        self.closesAfterAnswer = closesAfterAnswer
    }

    func read() throws -> ANSIScreen {
        if cleared || (closesAfterAnswer && outcome == .delivered && !choices.isEmpty) {
            return ANSIScreen(rows: [])
        }
        return try ScreenFixture.screen("codex-01-x1-exec")
    }

    func clearScreen() {
        cleared = true
    }

    func typed() {
        keys += 1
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
}
