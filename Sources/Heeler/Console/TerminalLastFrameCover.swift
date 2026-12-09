import HeelerDomain
import SwiftUI
import UIKit

/// The last frame an Agent detail's or a shell's terminal drew, shown over
/// the terminal a foreground return is rebuilding (#446).
///
/// Drained of colour and dimmed, so it never reads as live output or live
/// Agent status, and it takes every touch, so nothing reaches a terminal
/// that is not there yet. The picture speaks for nothing to VoiceOver; what
/// is happening is said by the header's status on an Agent detail, and by
/// `status` where no header says it, as on a Shell Terminal.
struct TerminalLastFrameCover: View {
    let frame: TerminalLastFrame
    let background: Color
    /// Said over the picture, for a screen whose header shows no status.
    var status: String?
    var foreground: Color = .primary

    var body: some View {
        background
            .overlay(alignment: .topLeading) {
                Image(decorative: frame.image, scale: frame.scale)
                    .saturation(0)
                    .opacity(0.45)
            }
            .clipped()
            .contentShape(Rectangle())
            .accessibilityHidden(true)
            .overlay(alignment: .top) {
                if let status {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(status)
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(foreground)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .headerGlass(in: Capsule(), opacity: 1)
                    .padding(.top, 8)
                    .accessibilityElement(children: .combine)
                }
            }
    }
}

extension TerminalLastFrame {
    /// A picture of `view` as it last drew, for a return after a possible
    /// suspension to show while it rebuilds the terminal (#446). Nil when the
    /// view is off screen, the capture is incomplete, or another of the app's
    /// windows stays in front.
    @MainActor
    static func capture(_ view: UIView) -> TerminalLastFrame? {
        guard view.window != nil, view.bounds.width > 0, view.bounds.height > 0,
            !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive })
        else { return nil }
        let format = UIGraphicsImageRendererFormat(for: view.traitCollection)
        // Dimmed and drained of colour on return, so full Retina resolution
        // buys nothing; 2x halves what a 3x screen keeps in the background.
        format.scale = min(format.scale, 2)
        format.opaque = true
        // An extended-range picture, the default on a wide-colour screen,
        // draws as nothing in SwiftUI's Image; sRGB also halves the memory.
        format.preferredRange = .standard
        let bounds = view.bounds
        var drew = false
        let picture = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            drew = view.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        // An incomplete capture would stand in for the terminal as a blank.
        guard drew, let image = picture.cgImage else { return nil }
        return TerminalLastFrame(image: image, scale: format.scale)
    }
}
