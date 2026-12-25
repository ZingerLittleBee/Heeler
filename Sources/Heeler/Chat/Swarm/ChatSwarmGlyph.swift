import SwiftUI
import HeelerChatCore
import HeelerDomain

struct ChatSwarmGlyph: View {
    let kind: ChatSwarmGlyphKind
    var spins = false
    var size: CGFloat = 16
    var ink: Color? = nil
    @ScaledMetric(relativeTo: .subheadline) private var percent: CGFloat = 100

    private var side: CGFloat {
        size * max(percent / 100, 1)
    }

    var body: some View {
        glyph
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var glyph: some View {
        switch kind {
        case .working:
            if spins {
                arc(ink ?? ChatBackgroundWorkPalette.statusInk(.running))
            } else {
                dot(ink ?? Color(uiColor: AgentStatusPalette.yellow))
            }
        case .waiting:
            ring
        case .reading:
            if spins {
                arc(ink ?? .secondary)
            } else {
                ring
            }
        case .stopped:
            dot(ink ?? Color(uiColor: .tertiaryLabel))
        case .done:
            symbol("checkmark", points: 13, weight: .bold, color: ChatBackgroundWorkPalette.statusInk(.completed))
        case .trouble:
            symbol(
                "exclamationmark.triangle", points: 14, weight: .medium,
                color: ChatBackgroundWorkPalette.statusInk(.failed))
        case .command:
            symbol("terminal", points: 14, weight: .medium, color: ChatBackgroundWorkPalette.statusInk(.failed))
        case .file:
            symbol("pencil", points: 14, weight: .medium, color: ChatBackgroundWorkPalette.statusInk(.failed))
        case .offline:
            symbol("wifi.slash", points: 14, weight: .medium, color: .secondary)
        }
    }

    private func arc(_ color: Color) -> some View {
        ChatBackgroundWorkSpinningArc(size: side * 15 / 16, lineWidth: 2, ink: UIColor(color))
            .equatable()
            .foregroundStyle(color)
    }

    private func dot(_ color: Color) -> some View {
        Circle()
            .fill(color)
            .frame(width: side * 7 / 16, height: side * 7 / 16)
    }

    private var ring: some View {
        Circle()
            .strokeBorder(ink ?? Color(uiColor: AgentStatusPalette.mutedInk).opacity(0.75), lineWidth: side * 1.4 / 16)
            .frame(width: side / 2, height: side / 2)
    }

    private func symbol(_ name: String, points: CGFloat, weight: Font.Weight, color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: side * points / 16, weight: weight))
            .foregroundStyle(ink ?? color)
    }
}
