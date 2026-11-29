import GhosttyTerminal
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// A finger tap that opens a web link and, only then, keeps Ghostty's own
/// single tap from also clicking. It waits for Ghostty's double tap to fail,
/// so a double tap still selects a word. The view decides whether it may
/// begin, including the link lookup.
@MainActor
final class TerminalLinkTapRecognizer: UITapGestureRecognizer {
    /// The browser link read when this tap was allowed to begin.
    var captured: String?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        cancelsTouchesInView = false
    }
}


/// Hold the terminal's pointer events only on a candidate link. Failure
/// delivers them to Ghostty for its ordinary selection or mouse reporting.
@MainActor
final class TerminalPointerLinkClickRecognizer: UITapGestureRecognizer {
    private(set) var captured: String?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        buttonMaskRequired = .primary
        delaysTouchesBegan = true
        cancelsTouchesInView = true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard event.buttonMask == .primary, event.modifierFlags.isEmpty,
              let terminal = view as? HeelerTerminalView, let touch = touches.first else {
            state = .failed
            return
        }
        captured = terminal.pointerLink(at: touch.location(in: terminal))
        if captured == nil {
            state = .failed
        }
    }

    override func reset() {
        super.reset()
        captured = nil
    }
}
