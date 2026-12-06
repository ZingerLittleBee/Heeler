import SwiftUI
import UIKit

/// How a Host's connection reads at a glance, shared by the Hosts list and
/// the Console's Host headers so one state never wears two looks. Wherever
/// color alone would tell two tones apart, text says the state too: the
/// Hosts rows' groups and details, and the headers' VoiceOver readiness.
extension HostConnectionTone {
    var tint: Color {
        switch self {
        case .connected: .green.opacity(0.7)
        case .pending, .paused: .secondary
        case .reconnecting, .warning: .orange.opacity(0.7)
        case .unavailable: .red.opacity(0.7)
        }
    }
}

/// The server glyph leading a Host's row or header. A badge on its corner
/// carries the connection state, cut out of the glyph so it reads on any
/// background: a green dot once connected, a spinning arc while
/// reconnecting.
struct HostStatusGlyph: View {
    let tone: HostConnectionTone

    private static let badgeSize: CGFloat = 8
    /// Clear ring between badge and glyph.
    private static let cutoutRing: CGFloat = 2
    /// How far the badge hangs past the glyph's bottom-trailing corner.
    private static let overhang: CGFloat = 3

    var body: some View {
        Image(systemName: "server.rack")
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(tone == .unavailable ? .tertiary : .secondary)
            .frame(width: 20, height: 18)
            .mask {
                Rectangle()
                    .overlay(alignment: .bottomTrailing) {
                        let cutout = Self.badgeSize + Self.cutoutRing * 2
                        Circle()
                            .frame(width: cutout, height: cutout)
                            .offset(
                                x: Self.overhang + Self.cutoutRing,
                                y: Self.overhang + Self.cutoutRing)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
            }
            .overlay(alignment: .bottomTrailing) {
                HostToneBadge(tone: tone)
                    .frame(width: Self.badgeSize, height: Self.badgeSize)
                    .offset(x: Self.overhang, y: Self.overhang)
            }
            .accessibilityHidden(true)
    }
}

/// A connection state on its own: the badge on `HostStatusGlyph`'s corner,
/// and the mark beside a Host's name where no glyph leads it. It fills the
/// frame it is given.
struct HostToneBadge: View {
    let tone: HostConnectionTone

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isSidebarListShown) private var isSidebarListShown

    private static let reconnectingStrokeColor = UIColor.systemOrange.withAlphaComponent(0.7)

    var body: some View {
        switch tone {
        case .reconnecting:
            SpinningArcLayerView(
                lineWidth: 1.5,
                strokeColor: Self.reconnectingStrokeColor,
                startAngle: 0,
                trimFraction: 0.7,
                period: 1.0,
                isSpinning: !reduceMotion && scenePhase == .active && isSidebarListShown)
        case .pending:
            Circle().strokeBorder(tone.tint, style: StrokeStyle(lineWidth: 1.5, dash: [2, 1.6]))
        case .connected, .paused, .warning, .unavailable:
            Circle().fill(tone.tint)
        }
    }
}

struct HostToneMenuLabel: View {
    private let title: String
    private let tone: HostConnectionTone
    @Environment(\.colorScheme) private var colorScheme

    nonisolated init(_ title: String, tone: HostConnectionTone) {
        self.title = title
        self.tone = tone
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(uiImage: HostToneMenuImage.image(for: tone, style: colorScheme == .dark ? .dark : .light))
        }
    }
}

@MainActor
private enum HostToneMenuImage {
    private struct Key: Hashable {
        let tone: HostConnectionTone
        let style: UIUserInterfaceStyle
    }

    private static var images: [Key: UIImage] = [:]

    static func image(for tone: HostConnectionTone, style: UIUserInterfaceStyle) -> UIImage {
        let key = Key(tone: tone, style: style)
        if let cached = images[key] { return cached }
        let traits = UITraitCollection(userInterfaceStyle: style)
        let color = UIColor(tone.tint).resolvedColor(with: traits)
        let format = UIGraphicsImageRendererFormat(for: traits)
        format.scale = 3
        format.opaque = false
        let dot = CGRect(x: 6, y: 6, width: 8, height: 8)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20), format: format).image { context in
            switch tone {
            case .pending, .reconnecting:
                color.setStroke()
                let ring = UIBezierPath(ovalIn: dot.insetBy(dx: 0.75, dy: 0.75))
                ring.lineWidth = 1.5
                ring.stroke()
            case .connected, .paused, .warning, .unavailable:
                color.setFill()
                context.cgContext.fillEllipse(in: dot)
            }
        }
        .withRenderingMode(.alwaysOriginal)
        images[key] = image
        return image
    }
}

extension HostNameEmphasis {
    /// Absolute colors, not hierarchical styles: a section header resolves
    /// `.primary` against its own gray, which left a connected Host's name
    /// as gray as a reconnecting one's.
    var color: Color {
        switch self {
        case .full: Color.primary
        case .receded: Color.secondary
        case .dimmed: Color(uiColor: .tertiaryLabel)
        }
    }
}
