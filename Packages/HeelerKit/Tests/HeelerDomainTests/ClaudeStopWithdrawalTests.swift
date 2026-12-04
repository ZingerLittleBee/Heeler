import Foundation
import Synchronization
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport

@Suite("Claude Code Stop withdrawal")
struct ClaudeStopWithdrawalTests {
    private static let prompt = "line one\n\nline two "

    @Test func theBoxHoldsThePromptWhateverItsLineBreaks() {
        #expect(ClaudeStopWithdrawal.box(Self.screen(["❯\u{00A0}line one", "  line two"]), holds: Self.prompt))
        #expect(!ClaudeStopWithdrawal.box(Self.screen(["❯\u{00A0}line one", "  line two and more"]), holds: Self.prompt))
        #expect(!ClaudeStopWithdrawal.box(Self.screen([Self.placeholder]), holds: Self.prompt))
        #expect(!ClaudeStopWithdrawal.box(Self.screen(["❯\u{00A0}" + Self.cursor]), holds: " "))
    }

    @Test func aLongPromptIsKnownByItsPastePlaceholder() {
        #expect(ClaudeStopWithdrawal.box(Self.screen(["❯\u{00A0}[Pasted text #2 +2 lines]" + Self.cursor]), holds: Self.prompt))
        #expect(!ClaudeStopWithdrawal.box(Self.screen(["❯\u{00A0}[Pasted text #2 +5 lines]" + Self.cursor]), holds: Self.prompt))
        #expect(ClaudeStopWithdrawal.box(Self.screen(["❯\u{00A0}[Pasted text #4]" + Self.cursor]), holds: "one long line "))
    }

    @Test func aPromptPutBackIsClearedByTwoCheckedEscapes() async {
        let host = FakeBox(screens: [Self.empty, Self.returned])
        let withdrawal = ClaudeStopWithdrawal(text: Self.prompt, io: host.io, clock: SteppingClock().clock)

        #expect(await withdrawal.clearReturnedPrompt())
        #expect(host.pressed == [["esc"], ["esc"]])
    }

    @Test func anotherTextInTheBoxIsLeftAlone() async {
        let host = FakeBox(screens: [Self.screen(["❯\u{00A0}something I typed"])])
        let withdrawal = ClaudeStopWithdrawal(text: Self.prompt, io: host.io, clock: SteppingClock().clock)

        #expect(!(await withdrawal.clearReturnedPrompt()))
        #expect(host.pressed.isEmpty)
    }

    @Test func aFirstEscapeThatDoesNotArmIsNotFollowed() async {
        let host = FakeBox(screens: [Self.returned], arms: false)
        let withdrawal = ClaudeStopWithdrawal(text: Self.prompt, io: host.io, clock: SteppingClock().clock)

        #expect(!(await withdrawal.clearReturnedPrompt()))
        #expect(host.pressed == [["esc"]])
    }

    @Test func aBoxThatDoesNotEmptyIsNotTakenBack() async {
        let host = FakeBox(screens: [Self.returned], clears: false)
        let withdrawal = ClaudeStopWithdrawal(text: Self.prompt, io: host.io, clock: SteppingClock().clock)

        #expect(!(await withdrawal.clearReturnedPrompt()))
        #expect(host.pressed == [["esc"], ["esc"]])
    }

    private static let cursor = SGR.reverse + " " + SGR.reset
    private static let placeholder = "❯\u{00A0}" + SGR.reverse + "T" + SGR.reset + SGR.dim + "ry \"fix lint errors\"" + SGR.reset
    private static let returnedRows = ["❯\u{00A0}line one", "  line two" + cursor]

    fileprivate static let empty = screen([placeholder])
    fileprivate static let returned = screen(returnedRows)
    fileprivate static let armed = screen(returnedRows, footer: "esc again to clear")

    private static func screen(_ inputRows: [String], footer: String = "⏵⏵ auto mode on") -> ANSIScreen {
        ScreenFixture.synthetic(
            ["⏺ Done.", "", SGR.claudeRule(60)] + inputRows + [SGR.claudeRule(60)]
                + ["  " + SGR.claudeInactive + footer + SGR.reset])
    }
}

private final class FakeBox: Sendable {
    private struct State {
        var screens: [ANSIScreen]
        var pressed: [[String]] = []
    }

    private let state: Mutex<State>
    private let arms: Bool
    private let clears: Bool

    init(screens: [ANSIScreen], arms: Bool = true, clears: Bool = true) {
        state = Mutex(State(screens: screens))
        self.arms = arms
        self.clears = clears
    }

    var pressed: [[String]] { state.withLock { $0.pressed } }

    var io: BlockedScreenIO {
        BlockedScreenIO(
            readScreen: { [self] in
                state.withLock { state in
                    switch state.pressed.count {
                    case 0: state.screens.count > 1 ? state.screens.removeFirst() : state.screens[0]
                    case 1: arms ? ClaudeStopWithdrawalTests.armed : ClaudeStopWithdrawalTests.returned
                    default: clears ? ClaudeStopWithdrawalTests.empty : ClaudeStopWithdrawalTests.returned
                    }
                }
            },
            sendKeys: { [self] keys in
                state.withLock { $0.pressed.append(keys) }
            },
            paste: { _ in })
    }
}

private final class SteppingClock: Sendable {
    private let elapsed = Mutex(Duration.zero)
    private let start = ContinuousClock.now

    var clock: BlockedCardClock {
        BlockedCardClock(
            now: { [self] in start + elapsed.withLock { $0 } },
            sleep: { [self] duration in elapsed.withLock { $0 += duration } })
    }
}
