import GhosttyTerminal
import UIKit
import UIKit.UIGestureRecognizerSubclass

struct TerminalPointerClick {
    let press: CGPoint
    let moves: [CGPoint]
    let release: CGPoint
}

/// Only unmodified touch and primary pointer input can activate terminal links.
/// Caps Lock does not turn ordinary pointer or finger input into a chord.
@MainActor
final class TerminalLinkTapRecognizer: UITapGestureRecognizer {
    let isPointer: Bool
    let delaysReportedInput: Bool
    private(set) var captured: String?
    private(set) var owner: Int?
    private(set) var completedClicks: [TerminalPointerClick] = []
    private var pressPoint: CGPoint?
    private var pointerMoves: [CGPoint] = []

    init(
        isPointer: Bool, delaysReportedInput: Bool = false, count: Int = 1,
        target: Any?, action: Selector?
    ) {
        self.isPointer = isPointer
        self.delaysReportedInput = delaysReportedInput
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: (
            isPointer ? UITouch.TouchType.indirectPointer : .direct
        ).rawValue)]
        buttonMaskRequired = .primary
        numberOfTapsRequired = count
        // Ghostty normally sends the pointer press as soon as the view sees
        // it. Hold candidate presses until the single-click decision.
        delaysTouchesBegan = delaysReportedInput
        cancelsTouchesInView = delaysReportedInput
        if isPointer {
            delaysTouchesEnded = delaysReportedInput
        }
    }

    static func isUnmodified(_ flags: UIKeyModifierFlags) -> Bool {
        flags.isDisjoint(with: [.shift, .control, .alternate, .command])
    }

    override func shouldReceive(_ event: UIEvent) -> Bool {
        if isPointer, let terminal = view as? HeelerTerminalView {
            return terminal.isMouseCaptured == delaysReportedInput
        }
        return true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard Self.isUnmodified(event.modifierFlags),
              !isPointer || event.buttonMask == .primary,
              let terminal = view as? HeelerTerminalView, let touch = touches.first else {
            state = .failed
            return
        }
        let point = touch.location(in: terminal)
        if captured == nil {
            captured = terminal.linkCandidate(at: point, isPointer: isPointer)
            owner = terminal.linkGestureOwner
            if captured == nil {
                state = .failed
                return
            }
        }
        pressPoint = point
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if delaysReportedInput, numberOfTapsRequired > 1, pressPoint != nil, let touch = touches.first {
            pointerMoves.append(touch.location(in: view))
        }
        super.touchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if Self.isUnmodified(event.modifierFlags), let pressPoint, let touch = touches.first {
            completedClicks.append(TerminalPointerClick(
                press: pressPoint, moves: pointerMoves, release: touch.location(in: view)))
            self.pressPoint = nil
            pointerMoves.removeAll()
        } else {
            state = .failed
        }
        super.touchesEnded(touches, with: event)
    }

    override func reset() {
        super.reset()
        captured = nil
        owner = nil
        pressPoint = nil
        completedClicks.removeAll()
        pointerMoves.removeAll()
    }
}

/// Watches for touches elsewhere in the window while the terminal's edit
/// menu is open. It neither recognizes a gesture nor delays native input.
@MainActor
final class TerminalMenuDismissalObserver: UIGestureRecognizer {
    weak var terminal: HeelerTerminalView?

    init(terminal: HeelerTerminalView) {
        self.terminal = terminal
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        state = .failed
        guard let terminal,
              touches.contains(where: { $0.view?.isDescendant(of: terminal) == false })
        else { return }
        terminal.clearPendingTouchMenu()
    }
}
