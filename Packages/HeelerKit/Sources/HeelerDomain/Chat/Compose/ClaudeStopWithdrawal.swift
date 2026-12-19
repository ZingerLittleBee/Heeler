import Foundation
import HeelerCore
import HeelerChatCore

package struct ClaudeStopWithdrawal: Sendable {
    package struct Timing: Sendable {
        package var returned: Duration = .seconds(2)
        package var armed: Duration = .milliseconds(700)
        package var cleared: Duration = .seconds(1)
        package var poll: Duration = .milliseconds(100)

        package init(
            returned: Duration = .seconds(2),
            armed: Duration = .milliseconds(700),
            cleared: Duration = .seconds(1),
            poll: Duration = .milliseconds(100)
        ) {
            self.returned = returned
            self.armed = armed
            self.cleared = cleared
            self.poll = poll
        }
    }

    package static let clearingKey = "esc"
    package static let armedHint = "esc again to clear"

    package let text: String
    package let io: BlockedScreenIO
    package var timing = Timing()
    package var clock: BlockedCardClock = .live

    package init(
        text: String,
        io: BlockedScreenIO,
        timing: Timing = Timing(),
        clock: BlockedCardClock = .live
    ) {
        self.text = text
        self.io = io
        self.timing = timing
        self.clock = clock
    }

    @MainActor package static func candidate(in messages: [AgentComposerStore.Message]) -> AgentComposerStore.Message? {
        guard let latest = messages.last(where: { $0.route == .chat && !$0.isSideQuestion }),
            case .delivered(let progress) = latest.state, progress != .done
        else { return nil }
        return latest
    }

    package func clearReturnedPrompt() async -> Bool {
        let text = text
        let returned: @Sendable (ANSIScreen) -> Bool = { Self.box($0, holds: text) }
        let armed: @Sendable (ANSIScreen) -> Bool = { returned($0) && Self.isArmed($0) }
        guard await waitForScreen(within: timing.returned, until: returned) else { return false }
        do {
            try await io.type(.keys([Self.clearingKey]), whileShowing: returned)
            guard await waitForScreen(within: timing.armed, until: armed) else { return false }
            try await io.type(.keys([Self.clearingKey]), whileShowing: armed)
        } catch {
            return false
        }
        return await waitForScreen(within: timing.cleared) {
            InputBoxStateDetector.detect($0, program: .claude).isSendable
        }
    }

    package static func box(_ screen: ANSIScreen, holds text: String) -> Bool {
        guard case .text(let shown) = InputBoxStateDetector.detect(screen, program: .claude) else { return false }
        let wanted = text.filter { !$0.isWhitespace }
        guard !wanted.isEmpty else { return false }
        return shown.filter { !$0.isWhitespace } == wanted || isPastePlaceholder(shown, for: text)
    }

    package static func isArmed(_ screen: ANSIScreen) -> Bool {
        screen.rows.contains { $0.text.contains(armedHint) }
    }

    private static func isPastePlaceholder(_ shown: String, for text: String) -> Bool {
        guard let match = shown.trimmingCharacters(in: .whitespaces)
            .wholeMatch(of: /\[Pasted text #\d+(?: \+(\d+) lines)?\]/)
        else { return false }
        let newlines = text.reduce(0) { $1.isNewline ? $0 + 1 : $0 }
        return (match.1.flatMap { Int($0) } ?? 0) == newlines
    }

    private func waitForScreen(within window: Duration, until matches: (ANSIScreen) -> Bool) async -> Bool {
        let deadline = clock.now() + window
        while true {
            if let screen = try? await io.readScreen(), matches(screen) { return true }
            guard clock.now() < deadline else { return false }
            do {
                try await clock.sleep(timing.poll)
            } catch {
                return false
            }
        }
    }
}
