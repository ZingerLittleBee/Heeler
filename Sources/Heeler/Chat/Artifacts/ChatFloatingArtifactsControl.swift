import SwiftUI
import UIKit
import HeelerCore
import HeelerDomain

struct ChatFloatingArtifactsControl: View {
    let chat: AgentChatStore?
    let isVisible: Bool
    let onClearanceChange: (CGFloat) -> Void
    let open: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let snapshot = chat?.artifacts ?? ChatArtifactSnapshot()
        let shouldShow = isVisible && !snapshot.isEmpty
        Group {
            if shouldShow {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    open()
                } label: {
                    ZStack {
                        ChatFloatingIcon(systemImage: "cube")
                        badge(count: snapshot.count)
                            .frame(
                                width: ChatFloatingIcon.diameter,
                                height: ChatFloatingIcon.diameter,
                                alignment: .topTrailing
                            )
                            .offset(x: 4, y: -4)
                        if snapshot.hasFeedbackRequest {
                            Circle()
                                .fill(Color(uiColor: AgentStatusPalette.yellowInk))
                                .frame(width: 7, height: 7)
                                .overlay {
                                    Circle()
                                        .stroke(Color(uiColor: .systemBackground), lineWidth: 1.25)
                                }
                                .frame(
                                    width: ChatFloatingIcon.diameter,
                                    height: ChatFloatingIcon.diameter,
                                    alignment: .topLeading
                                )
                                .offset(x: -1, y: -1)
                        }
                    }
                    .frame(
                        width: AgentDetailHeader.controlSize,
                        height: AgentDetailHeader.controlSize
                    )
                    .contentShape(.rect)
                }
                .buttonStyle(ChatFloatingArtifactsButtonStyle())
                .hoverEffect(.highlight)
                .accessibilityLabel(Text("Artifacts"))
                .accessibilityValue(accessibilityValue(for: snapshot))
                .accessibilityHint(Text("Shows deliverables from this conversation."))
                .accessibilityIdentifier("chat.artifacts-button")
                .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: shouldShow)
        .onChange(of: shouldShow, initial: true) { _, shown in
            onClearanceChange(shown ? AgentDetailHeader.controlSize : 0)
        }
        .onDisappear {
            onClearanceChange(0)
        }
    }

    private func badge(count: Int) -> some View {
        let text = count > 99 ? "99+" : "\(count)"
        return Text(verbatim: text)
            .font(.system(size: 10, weight: .bold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, count > 9 ? 4.5 : 0)
            .frame(minWidth: 16, minHeight: 16)
            .background(Color.accentColor, in: Capsule())
            .overlay {
                Capsule()
                    .stroke(Color(uiColor: .systemBackground).opacity(0.85), lineWidth: 1.25)
            }
            .accessibilityHidden(true)
    }

    private func accessibilityValue(for snapshot: ChatArtifactSnapshot) -> String {
        let countText = String(localized: "\(snapshot.count) items")
        if snapshot.hasFeedbackRequest {
            return [countText, String(localized: "Needs review")].joinedAsPhrases()
        }
        return countText
    }
}

private struct ChatFloatingArtifactsButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
