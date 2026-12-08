import SwiftUI
import HeelerExtensionCore
import HeelerCore
import HeelerDomain

/// The in-app Agent Notification banner (#77): a thin top overlay rendering
/// the push copy. Every decision — when to show, suppress, and dismiss —
/// lives in `AgentNotificationBannerStore`; this view only draws the alert
/// and forwards the tap.
struct AgentNotificationBannerView: View {
    let banner: AgentNotificationBanner
    var onDismiss: () -> Void = {}
    let onTap: () -> Void
    @State private var dragOffset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 2) {
                Text(banner.alert.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(banner.alert.body)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: .rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 520)
        .padding(.horizontal)
        .offset(y: min(0, dragOffset))
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in
                    dragOffset = min(0, value.translation.height)
                }
                .onEnded { value in
                    if value.translation.height < -24 || value.predictedEndTranslation.height < -48 {
                        onDismiss()
                    } else {
                        withAnimation(reduceMotion ? nil : .snappy) {
                            dragOffset = 0
                        }
                    }
                }
        )
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens this Agent")
        .accessibilityAction(named: "Dismiss") {
            onDismiss()
        }
        .accessibilityIdentifier("console.agentNotificationBanner")
    }
}

#Preview {
    AgentNotificationBannerView(
        banner: AgentNotificationBanner(
            target: AgentNotificationTarget(hostID: UUID(), paneID: "wV:p1"),
            alert: AgentNotificationAlert(
                title: "heeler · claude",
                body: "Blocked · 排查修复 split 按钮 UI 结构问题"))
    ) {}
}
