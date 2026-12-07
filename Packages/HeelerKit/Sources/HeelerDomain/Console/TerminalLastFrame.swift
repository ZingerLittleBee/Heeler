import CoreGraphics

/// A picture of a terminal as it last drew, taken as its scene left the
/// foreground, for an Agent detail to show while a foreground recovery
/// rebuilds the terminal under it (#446).
///
/// A picture rather than the surface itself: after a possible suspension
/// the old Ghostty surface cannot be trusted to draw again (#141), which is
/// why the recovery replaces it.
package struct TerminalLastFrame {
    package let image: CGImage
    /// Pixels per point, to draw the picture at the size it was taken.
    package let scale: CGFloat

    package init(image: CGImage, scale: CGFloat) {
        self.image = image
        self.scale = scale
    }
}
