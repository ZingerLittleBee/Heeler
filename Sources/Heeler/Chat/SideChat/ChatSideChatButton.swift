import HeelerChatCore
import HeelerDomain
import SwiftUI
import UIKit

struct ChatSideChatButton: View {
    static let symbol = "bubble.left.and.text.bubble.right"

    let isAnswering: Bool
    let unreadCount: Int
    let open: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            open()
        } label: {
            ZStack {
                ChatFloatingIcon(systemImage: Self.symbol)
                if isAnswering {
                    ChatSideChatSpinner(diameter: ChatFloatingIcon.diameter + 4, lineWidth: 2.5)
                        .accessibilityHidden(true)
                }
                if unreadCount > 0 {
                    badge
                        .frame(
                            width: ChatFloatingIcon.diameter, height: ChatFloatingIcon.diameter,
                            alignment: .topTrailing
                        )
                        .offset(x: 4, y: -4)
                }
            }
            .frame(width: AgentDetailHeader.controlSize, height: AgentDetailHeader.controlSize)
            .contentShape(.rect)
        }
        .buttonStyle(ChatFloatingIconButtonStyle())
        .hoverEffect(.highlight)
        .accessibilityLabel(Text("Side Chat"))
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(Text("Ask about this task without interrupting the Agent."))
        .accessibilityIdentifier("chat.side-chat.button")
        .transition(reduceMotion ? .opacity : .scale(scale: 0.85, anchor: .bottomLeading).combined(with: .opacity))
    }

    private var badge: some View {
        let text = unreadCount > 99 ? "99+" : "\(unreadCount)"
        return Text(verbatim: text)
            .font(.system(size: 10, weight: .bold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, unreadCount > 9 ? 4.5 : 0)
            .frame(minWidth: 16, minHeight: 16)
            .background(Color.accentColor, in: Capsule())
            .overlay {
                Capsule().stroke(Color(uiColor: .systemBackground).opacity(0.85), lineWidth: 1.25)
            }
            .accessibilityHidden(true)
    }

    private var accessibilityValue: String {
        if isAnswering { return String(localized: "Answering…") }
        if unreadCount > 0 { return String(localized: "\(unreadCount) new answers") }
        return ""
    }
}

struct ChatFloatingIconButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct ChatSideChatSpinner: View {
    let diameter: CGFloat
    var lineWidth: CGFloat = 2

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isSidebarListShown) private var isSidebarListShown

    var body: some View {
        if reduceMotion {
            Circle()
                .trim(from: 0.08, to: 0.78)
                .stroke(
                    Color(uiColor: AgentStatusPalette.yellowMark),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-30))
                .frame(width: diameter, height: diameter)
        } else {
            Color.clear
                .frame(width: diameter, height: diameter)
                .overlay {
                    SpinningArcLayerView(
                        lineWidth: lineWidth,
                        strokeColor: AgentStatusPalette.yellowMark,
                        startAngle: 0.08 * 2 * .pi,
                        trimFraction: 0.70,
                        period: 1.1,
                        isSpinning: scenePhase == .active && isSidebarListShown)
                        .frame(width: diameter + lineWidth, height: diameter + lineWidth)
                }
        }
    }
}
