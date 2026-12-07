import HeelerDomain
import SwiftUI

/// The last frame an Agent detail's terminal drew, shown over the terminal a
/// foreground return is rebuilding (#446).
///
/// Drained of colour and dimmed, so it never reads as live output or live
/// Agent status, and it takes every touch, so nothing reaches a terminal
/// that is not there yet. It speaks for nothing to VoiceOver: the header's
/// "Reconnecting…" says what is happening.
struct TerminalLastFrameCover: View {
    let frame: TerminalLastFrame
    let background: Color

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
    }
}
