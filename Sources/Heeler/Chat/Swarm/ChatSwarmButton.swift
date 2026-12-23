import HeelerChatCore
import HeelerCore
import HeelerDomain
import SwiftUI

struct ChatSwarmButton: View {
    static let symbol = "point.3.connected.trianglepath.dotted"

    let strip: ChatSwarmStrip
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if strip.stage.restsAsButton {
            let hasNewResult = ChatSwarmSeenStore.shared.hasUnseenResult(strip.model)
            Button(action: strip.open) {
                ChatFloatingIcon(systemImage: Self.symbol)
                    .overlay(alignment: .topTrailing) {
                        if hasNewResult {
                            dot
                                .offset(x: -4, y: 4)
                                .transition(.opacity)
                        }
                    }
            }
            .buttonStyle(ChatFloatingIconButtonStyle())
            .hoverEffect(.highlight)
            .accessibilityLabel(Text("Swarm"))
            .accessibilityValue(value(hasNewResult: hasNewResult))
            .accessibilityHint(Text("Opens the panel"))
            .accessibilityIdentifier("chat.swarm.button")
            .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
        }
    }

    private var dot: some View {
        Circle()
            .fill(Color.accentColor)
            .frame(width: 10, height: 10)
            .overlay {
                Circle().stroke(Color(uiColor: .systemBackground).opacity(0.85), lineWidth: 1.25)
            }
            .accessibilityHidden(true)
    }

    private func value(hasNewResult: Bool) -> String {
        var parts: [String] = []
        if let round = strip.model.current {
            parts.append(round.isFinished ? ChatSwarmPresentation.finishedText(round) : round.title)
        }
        if hasNewResult { parts.append(String(localized: "New messages")) }
        return parts.joinedAsPhrases()
    }
}
