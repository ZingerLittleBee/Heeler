import Foundation
import HeelerCore

/// Whether Chat may type a message into the Agent's input box now.
package enum PreSendDecision: Equatable, Sendable {
    /// The box is empty: herdr may type the message and press Enter.
    case send
    /// herdr reports the Agent Blocked. A prompt waits for an answer, and
    /// Codex refuses messages until it gets one.
    case holdBlocked
    /// The box is not empty, no box for this conversation shows, or Heeler
    /// cannot tell; the state says what to show beside Open in Terminal.
    case hold(InputBoxState)
}

/// The check before Chat sends a message. Only a box positively read as
/// empty passes; Heeler never clears one that is not.
package enum PreSendGate {
    package static func check(_ state: InputBoxState, activity: ChatAgentActivity) -> PreSendDecision {
        // Blocked wins over the screen: Codex keeps its composer in view
        // while queued questions wait.
        if activity == .blocked { return .holdBlocked }
        return state.isSendable ? .send : .hold(state)
    }

    package static func check(_ screen: ANSIScreen, program: ChatProgram, activity: ChatAgentActivity) -> PreSendDecision {
        check(InputBoxStateDetector.detect(screen, program: program), activity: activity)
    }
}

/// What a re-read after sending says about the message.
package enum DeliveryVerdict: Equatable, Sendable {
    /// The box emptied, or a dialog or Blocked took over: the program took
    /// the message.
    case delivered
    /// Text still sits in the box, so Enter did not submit it. Chat never
    /// resends; the user finishes it in the terminal.
    case notDelivered(String)
    /// The screen does not say, for example when it shows no box for this
    /// conversation; the message stays marked as sent.
    case unconfirmed
}

/// The check after Chat sends a message.
package enum DeliveryCheck {
    package static let delay: Duration = .seconds(3)
    package static let confirmNotDeliveredDelay: Duration = .seconds(4)

    package static func verdict(_ state: InputBoxState, activity: ChatAgentActivity) -> DeliveryVerdict {
        if activity == .blocked { return .delivered }
        switch state {
        case .empty, .dialog:
            return .delivered
        case .text(let text):
            return .notDelivered(text)
        case .shellMode(let command) where !command.isEmpty:
            return .notDelivered(command)
        case .shellMode, .disabled, .overlay, .noComposer, .unknown:
            return .unconfirmed
        }
    }

    /// The verdict for `program`, which may put other text in the box
    /// after taking the message: then only text the sent message contains
    /// is the message left behind, and other text says nothing. Without the
    /// sent text the verdict is the plain one.
    package static func verdict(
        _ state: InputBoxState, program: ChatProgram, activity: ChatAgentActivity, sent: String?
    ) -> DeliveryVerdict {
        let plain = verdict(state, activity: activity)
        guard program.mayRefillInputBoxAfterSend, let sent, case .notDelivered(let text) = plain else {
            return plain
        }
        let left = squeezed(text)
        return !left.isEmpty && squeezed(sent).contains(left) ? plain : .unconfirmed
    }

    package static func verdict(
        _ screen: ANSIScreen, program: ChatProgram, activity: ChatAgentActivity, sent: String? = nil
    ) -> DeliveryVerdict {
        let state = InputBoxStateDetector.detect(screen, program: program)
        return verdict(state, program: program, activity: activity, sent: sent)
    }

    /// The text without whitespace: the box wraps a long message across
    /// rows and trims each, and may show only its end.
    private static func squeezed(_ text: String) -> String {
        String(text.filter { !$0.isWhitespace })
    }
}

package enum CodexTaskQueue {
    package static let key = "tab"

    package static func offers(_ sent: String, on screen: ANSIScreen) -> Bool {
        let command = sent.filter { !$0.isWhitespace }
        guard command.hasPrefix("/"),
            case .text(let left) = InputBoxStateDetector.detect(screen, program: .codex),
            left.filter({ !$0.isWhitespace }) == command
        else { return false }
        let name = sent.trimmingCharacters(in: .whitespacesAndNewlines).prefix { !$0.isWhitespace }
        let rows = screen.rows.map(\.trimmedText)
        return rows.contains { $0.contains("'\(name)' is disabled while a task is in progress") }
            && rows.contains { $0.contains("tab to queue message") }
    }
}

package extension ChatProgram {
    /// Whether the program can put other text in its input box right after
    /// taking a message. Grok Build restores a draft stashed with Ctrl+S
    /// after the next send (its keyboard shortcuts guide), so a draft there
    /// is not necessarily the message.
    var mayRefillInputBoxAfterSend: Bool {
        switch self {
        case .claude, .codex, .pi, .omp, .opencode, .agy, .droid, .devin, .amp: false
        case .grok: true
        }
    }
}

package extension ClaudeImagePaste {
    static let longestInputWait: Duration = .milliseconds(1500)
    static let inputLookInterval: Duration = .milliseconds(50)

    static func mayDropEnter(after text: String) -> Bool {
        parse(text) != nil
    }

    @MainActor
    static func waitUntilInputShows(
        since pasteStart: ContinuousClock.Instant,
        within submitWindow: Duration,
        clock: BlockedCardClock,
        readScreen: @MainActor () async throws -> ANSIScreen
    ) async {
        var roundTrip = clock.now() - pasteStart
        while true {
            let elapsed = clock.now() - pasteStart
            guard elapsed < longestInputWait, elapsed + roundTrip * 3 < submitWindow else { return }
            let lookStart = clock.now()
            guard let screen = try? await readScreen() else { return }
            roundTrip = max(roundTrip, (clock.now() - lookStart) / 2)
            guard case .empty = InputBoxStateDetector.detect(screen, program: .claude) else { return }
            guard (try? await clock.sleep(inputLookInterval)) != nil else { return }
        }
    }
}
