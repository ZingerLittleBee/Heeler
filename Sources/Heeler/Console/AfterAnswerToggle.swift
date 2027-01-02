import HeelerCore
import HeelerDomain
import SwiftUI

extension AfterAnswerMode {
    var symbol: String {
        switch self {
        case .stay: "lock.rectangle"
        case .next: "rectangle.2.swap"
        }
    }
}

@MainActor @Observable
final class AfterAnswerFeedback {
    static let shared = AfterAnswerFeedback()
    static let visibleDuration: Duration = .milliseconds(1_500)

    private(set) var text: String?
    private(set) var owner: ConsoleAgent.ID?
    private(set) var sequence = 0
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    func say(_ message: String, for agentID: ConsoleAgent.ID) {
        sequence += 1
        let seen = sequence
        owner = agentID
        text = message
        AccessibilityNotification.Announcement(message).post()
        dismissTask?.cancel()
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.visibleDuration)
            guard !Task.isCancelled else { return }
            self?.clear(ifSequence: seen)
        }
    }

    func clear(ifOwnedBy agentID: ConsoleAgent.ID) {
        guard owner == agentID else { return }
        dismissTask?.cancel()
        dismissTask = nil
        owner = nil
        text = nil
    }

    func clear(ifSequence seen: Int) {
        guard sequence == seen else { return }
        dismissTask = nil
        owner = nil
        text = nil
    }
}

struct AfterAnswerToggle: View {
    let agentID: ConsoleAgent.ID
    @AppStorage(AfterAnswerMode.defaultsKey) private var stored = AfterAnswerMode.stay.rawValue

    private var mode: AfterAnswerMode { AfterAnswerMode(stored: stored) }

    var body: some View {
        Button {
            let next = mode.toggled
            stored = next.rawValue
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            AfterAnswerFeedback.shared.say(AfterAnswerLabelText.switched(to: next), for: agentID)
        } label: {
            Image(systemName: mode.symbol)
                .font(.system(size: 14))
                .foregroundStyle(Color(uiColor: .secondaryLabel))
                .frame(width: 28, height: 28)
                .background(Color.secondary.opacity(0.14), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, -2)
        .accessibilityLabel(String(localized: "After I answer"))
        .accessibilityValue(mode.title)
        .accessibilityHint(String(localized: "Double tap to switch"))
        .accessibilityIdentifier("chat.after-answer-toggle")
        .accessibilityShowsLargeContentViewer {
            Label(String(localized: "After I answer: \(mode.title)"), systemImage: mode.symbol)
        }
    }
}

struct AfterAnswerLabel: View {
    let agentID: ConsoleAgent.ID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let feedback = AfterAnswerFeedback.shared
        let shownText = feedback.owner == agentID ? feedback.text : nil
        ZStack {
            if let text = shownText {
                Text(verbatim: text)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 68)
                    .transition(.opacity)
                    .accessibilityIdentifier("chat.after-answer-label")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: shownText)
        .allowsHitTesting(false)
    }
}
