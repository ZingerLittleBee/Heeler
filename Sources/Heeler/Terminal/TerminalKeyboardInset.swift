import SwiftUI
import UIKit

/// The terminal's own keyboard avoidance.
///
/// SwiftUI's built-in avoidance retracts its inset in two stages: the software
/// keyboard's own height goes first, and the input accessory's follows about a
/// third of a second later, once UIKit has torn the accessory down. Ghostty
/// sizes its grid from the view's bounds, so each dismissal cost two grid
/// changes — two reflows, two PTY resizes, and a second full-screen TUI redraw
/// that landed well after the keyboard had already gone. Reading the
/// keyboard's frame directly settles the height in one step.
///
/// A dismissal is the case that has to be exact, and it is also the
/// unambiguous one: the keyboard is leaving, so the inset is zero, whatever
/// UIKit still has on screen. A presentation may well arrive in two
/// notifications (the accessory is measured after the keyboard itself), which
/// is why those coalesce — the terminal must not resize twice on the way up
/// either, and nobody can see the difference while the keyboard covers that
/// edge anyway.
@MainActor
@Observable
final class TerminalKeyboardInset {
    /// How much of the terminal's bottom edge the keyboard stack covers.
    private(set) var height: CGFloat = 0
    /// The last complete keyboard footprint. It survives dismissal so an
    /// in-app keyboard can replace UIKit's keyboard without changing layout.
    private(set) var lastPresentedHeight: CGFloat = 0
    /// Whether the software keyboard really left since it was last presented
    /// or expected. A hardware keyboard attaching hides the software keyboard
    /// without moving first responder, so a presentation that pins its inset
    /// to ``lastPresentedHeight`` would otherwise keep a keyboard-sized gap
    /// forever. Set only once a will-hide stays unanswered for
    /// ``dismissalConfirmationDelay``: swapping input views publishes a
    /// transient will-hide right before the next will-show, and that must
    /// not drop the pin for a frame.
    private(set) var isSoftwareKeyboardDismissed = false
    private(set) var isSoftwareKeyboardUndocked = false
    var releasesLastPresentedHeight: Bool {
        isSoftwareKeyboardDismissed || isSoftwareKeyboardUndocked
    }
    var isKeyboardShown: Bool {
        isKeyboardShown(focused: hasActiveKeyboardResponder())
    }
    func isKeyboardShown(focused: Bool) -> Bool {
        height > 0 || (isSoftwareKeyboardUndocked && focused)
    }
    /// How much of the window the keyboard covers right now, frame by frame,
    /// where ``height`` jumps to the end of the motion so the terminal resizes
    /// once. Measured from the window's edge, where the keyboard's own travel
    /// starts; see `View.ridesKeyboard`.
    private(set) var keyboardRideCoverage: CGFloat = 0
    /// Where ``keyboardRideCoverage`` is heading.
    private(set) var keyboardRideTarget: CGFloat = 0
    /// How far above the window's edge the row rests with no keyboard.
    private(set) var keyboardRideContentInset: CGFloat = 0
    /// How far the keyboard has raised a row resting on the content edge: the
    /// row holds still until the keyboard reaches it.
    var keyboardRideRaise: CGFloat {
        Self.insetHeight(covered: keyboardRideCoverage, bottomSafeArea: keyboardRideContentInset)
    }
    /// Where a surface with no terminal to resize once keeps its input row
    /// above the content edge. `restingInset` is where it goes with no keyboard
    /// to follow, such as on the tools dock.
    func keyboardLift(restingInset: CGFloat, isEnabled: Bool) -> CGFloat {
        isEnabled && !isHoldingHandoffHeight && !isSkippingKeyboardRide
            ? keyboardRideRaise : restingInset
    }
    @ObservationIgnored private var rideMotion: KeyboardRideMotion?
    @ObservationIgnored private var rideLink: CADisplayLink?
    /// Leaving the tools dock, whose footprint the input row already rests on,
    /// moves the keyboard but not the row. A time rather than one motion,
    /// since that swap publishes a hide and then a show.
    private(set) var isSkippingKeyboardRide = false
    @ObservationIgnored private var keyboardRideSkipTask: Task<Void, Never>?
    private static let toolsDockExitDuration = Duration.milliseconds(800)
    private static let activationSettleDelay = Duration.milliseconds(250)
    private static let activationFollowUpSettleDelay = Duration.milliseconds(350)
    @ObservationIgnored private var activationSettleTask: Task<Void, Never>?
    static let dismissalConfirmationDelay = Duration.milliseconds(350)
    @ObservationIgnored private var dismissalConfirmationTask: Task<Void, Never>?
    /// Whether a will-hide is still waiting on ``dismissalConfirmationDelay``.
    var isConfirmingDismissal: Bool { dismissalConfirmationTask != nil }
    /// Long enough to fold a presentation's follow-up frame into the first,
    /// short enough to stay inside the keyboard's own animation.
    static let coalesceDelay = Duration.milliseconds(60)
    @ObservationIgnored private var coalesceTask: Task<Void, Never>?
    /// The height ``coalesceTask`` applies, while it is pending.
    @ObservationIgnored private var coalescingHeight: CGFloat = 0
    /// Waits out the keyboard's own timing: a presentation's coalesce, a
    /// will-hide's confirmation, and the tools-dock exit. These measure gaps
    /// between UIKit's keyboard notifications.
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    /// Waits out the responder-handoff guards. Apart from ``sleep``, since
    /// these are the app's own deadlines: a test can hold or pass them while
    /// the keyboard's timing follows real notifications.
    @ObservationIgnored private let handoffSleep: @Sendable (Duration) async throws -> Void
    /// Nil in production, where the keyboard is measured against `window`.
    @ObservationIgnored private let measureOverride: (@MainActor (CGRect) -> CGFloat?)?
    /// Nil in production, where `window`'s keyboard layout guide is read.
    @ObservationIgnored private let measureWindowKeyboardOverride: (@MainActor () -> CGFloat?)?
    @ObservationIgnored private let hasKeyboardResponderOverride: (@MainActor () -> Bool)?
    /// A presentation published a keyboard-sized end frame that covered none
    /// of the window, so it was dropped; see `keyboardDidShow()`.
    @ObservationIgnored private var missedPresentationFrame = false
    /// The window this inset's terminal lives in. Keyboard notifications are
    /// process-wide; with two windows on iPad only the terminal's own window
    /// can say how much of it the keyboard covers.
    @ObservationIgnored private weak var window: UIWindow?
    /// A view inside the terminal's screen, when the terminal can rest above
    /// a bar rather than on the home indicator; see
    /// ``contentBottomInset(of:in:)``.
    @ObservationIgnored private weak var contentAnchor: UIView?
    @ObservationIgnored private var capturesPresentedHeight = true
    /// Composer-to-terminal responder handoff can publish transient show,
    /// change-frame, and even hide notifications while the software keyboard
    /// never visibly leaves. Keep the last settled footprint until the new
    /// terminal confirms that its own keyboard frame settled.
    private(set) var activeResponderHandoffID: UUID?
    @ObservationIgnored private var responderHandoffFallbackTask: Task<Void, Never>?
    /// The active handoff's owner-side fallback, kept so acceptance can
    /// re-arm it with the settle guard's delay.
    @ObservationIgnored private var responderHandoffFallback: ResponderHandoffFallback?
    /// A dismissal the handoff has to settle on exit: a hide inside the
    /// freeze, or one still unconfirmed when the freeze began or expiring
    /// during it. Every exit reconciles it against the owning window, so a
    /// hardware keyboard attached just before a mode switch cannot leave the
    /// inset pinned with nothing left to confirm it.
    @ObservationIgnored private var owesDismissalAfterResponderHandoff = false
    /// A presentation from before the freeze whose coalesce the freeze cut
    /// short. Only a cancel lands it; see
    /// ``cancelResponderHandoff(_:currentHeight:)``.
    @ObservationIgnored private var presentationCutShortByResponderHandoff: CGFloat?
    /// How long a handoff waits, from the switch, for its destination to
    /// accept first responder. It only has to catch a destination that never
    /// receives the request: until one accepts, the outgoing responder keeps
    /// the keyboard, and the frozen inset still matches it. A slow main
    /// thread delays the request well past the destination's own timeouts on
    /// a loaded runner (over a second, #634), and expiring here drops the
    /// switch, so this is long.
    static let responderHandoffAcceptanceDelay = Duration.seconds(2)
    /// How long an accepted destination with no timeout of its own (the
    /// Composer) has for its keyboard frame to settle. This is its timeout.
    static let responderHandoffFallbackDelay = Duration.milliseconds(500)
    /// How long past an accepted destination's own timeout (the terminal's
    /// leash) the owner waits before treating the destination as gone: one
    /// deallocated, or replaced, before it could report an outcome. A live
    /// destination normally ends the handoff first; should a late timer let
    /// this expire under one, it ends the handoff as that settle would.
    static let destinationResponderHandoffGrace = Duration.milliseconds(500)

    var isHoldingHandoffHeight: Bool { activeResponderHandoffID != nil }

    private enum SheetHold {
        case covered
        case returning
    }

    static let sheetKeyboardReturnDelay = Duration.milliseconds(900)
    @ObservationIgnored private var sheetHold: SheetHold?
    @ObservationIgnored private var sheetHoldTask: Task<Void, Never>?
    private var ignoresKeyboard: Bool { isHoldingHandoffHeight || sheetHold != nil }

    /// Where this inset hears the keyboard: UIKit's center in the app, and a
    /// test's own where the test posts the keyboard's notifications.
    let notificationCenter: NotificationCenter
    @ObservationIgnored private var observerTokens: [KeyboardNotificationObserver] = []

    /// `measure` and `measureWindowKeyboard` replace the window measurements
    /// in tests; production leaves them nil and attaches the terminal's
    /// window instead. `sleep` and `handoffSleep` let tests move time
    /// themselves.
    init(
        notificationCenter: NotificationCenter = .default,
        measure: (@MainActor (CGRect) -> CGFloat?)? = nil,
        measureWindowKeyboard: (@MainActor () -> CGFloat?)? = nil,
        hasKeyboardResponder: (@MainActor () -> Bool)? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        },
        handoffSleep: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        }
    ) {
        self.notificationCenter = notificationCenter
        measureOverride = measure
        measureWindowKeyboardOverride = measureWindowKeyboard
        hasKeyboardResponderOverride = hasKeyboardResponder
        self.sleep = sleep
        self.handoffSleep = handoffSleep
        observerTokens.append(
            KeyboardNotificationObserver(
                center: notificationCenter,
                token: notificationCenter.addObserver(
                    forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main
                ) { [weak self] notification in
                    guard Self.keyboardIsLocal(notification.userInfo) else { return }
                    let endFrame = notification.userInfo?[
                        UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                    let animates = Self.keyboardAnimates(notification.userInfo)
                    MainActor.assumeIsolated {
                        self?.keyboardWillPresent(
                            endFrame: endFrame, animates: animates, dismissesZeroHeight: false)
                    }
                }))
        observerTokens.append(
            KeyboardNotificationObserver(
                center: notificationCenter,
                token: notificationCenter.addObserver(
                    forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main
                ) { [weak self] notification in
                    guard Self.keyboardIsLocal(notification.userInfo) else { return }
                    let endFrame = notification.userInfo?[
                        UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                    let animates = Self.keyboardAnimates(notification.userInfo)
                    MainActor.assumeIsolated {
                        self?.keyboardWillPresent(
                            endFrame: endFrame, animates: animates, dismissesZeroHeight: true)
                    }
                }))
        observerTokens.append(
            KeyboardNotificationObserver(
                center: notificationCenter,
                token: notificationCenter.addObserver(
                    forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main
                ) { [weak self] notification in
                    guard Self.keyboardIsLocal(notification.userInfo) else { return }
                    let animates = Self.keyboardAnimates(notification.userInfo)
                    MainActor.assumeIsolated {
                        self?.keyboardWillDismiss(animates: animates)
                    }
                }))
        observerTokens.append(
            KeyboardNotificationObserver(
                center: notificationCenter,
                token: notificationCenter.addObserver(
                    forName: UIResponder.keyboardDidShowNotification, object: nil, queue: .main
                ) { [weak self] notification in
                    guard Self.keyboardIsLocal(notification.userInfo) else { return }
                    MainActor.assumeIsolated {
                        self?.keyboardDidShow()
                    }
                }))
        observerTokens.append(
            KeyboardNotificationObserver(
                center: notificationCenter,
                token: notificationCenter.addObserver(
                    forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.keyboardDidHide()
                    }
                }))
        observerTokens.append(
            KeyboardNotificationObserver(
                center: notificationCenter,
                token: notificationCenter.addObserver(
                    forName: UIResponder.keyboardDidChangeFrameNotification, object: nil, queue: .main
                ) { [weak self] notification in
                    guard Self.keyboardIsLocal(notification.userInfo) else { return }
                    let endFrame = notification.userInfo?[
                        UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                    MainActor.assumeIsolated {
                        self?.keyboardDidChangeFrame(endFrame: endFrame)
                    }
                }))
        observerTokens.append(
            KeyboardNotificationObserver(
                center: notificationCenter,
                token: notificationCenter.addObserver(
                    forName: UIScene.didActivateNotification, object: nil, queue: .main
                ) { [weak self] notification in
                    let scene = notification.object.map { ObjectIdentifier($0 as AnyObject) }
                    MainActor.assumeIsolated {
                        self?.sceneDidActivate(scene)
                    }
                }))
    }

    deinit {
        coalesceTask?.cancel()
        dismissalConfirmationTask?.cancel()
        keyboardRideSkipTask?.cancel()
        responderHandoffFallbackTask?.cancel()
        activationSettleTask?.cancel()
        sheetHoldTask?.cancel()
    }

    var windowMetrics: (height: CGFloat, keyboard: CGFloat)? {
        window.map { ($0.bounds.height, keyboardRideTarget) }
    }

    func holdUnderSheet() {
        guard !isHoldingHandoffHeight else { return }
        if coalesceTask != nil {
            coalesceTask?.cancel()
            apply(coalescingHeight)
        }
        sheetHoldTask?.cancel()
        sheetHoldTask = nil
        dismissalConfirmationTask?.cancel()
        dismissalConfirmationTask = nil
        sheetHold = .covered
    }

    func leaveSheet(keyboardReturns: Bool) {
        guard sheetHold == .covered else { return }
        guard keyboardReturns, height > 0 else {
            endSheetHold()
            return
        }
        sheetHold = .returning
        let sleep = sleep
        sheetHoldTask = Task { [weak self] in
            try? await sleep(Self.sheetKeyboardReturnDelay)
            guard !Task.isCancelled else { return }
            self?.endSheetHold()
        }
    }

    private func endSheetHold() {
        guard sheetHold != nil else { return }
        dropSheetHold()
        guard height > 0 || keyboardRideTarget > 0 else { return }
        if hasActiveKeyboardResponder(), let measured = measureWindowKeyboard(), measured > 0 {
            adoptSettledKeyboardHeight(measured)
        } else {
            keyboardWillDismiss(animates: true)
        }
    }

    private func dropSheetHold() {
        sheetHoldTask?.cancel()
        sheetHoldTask = nil
        sheetHold = nil
    }

    /// Measures against the window the terminal is mounted in, which its view
    /// reports from a `WindowReader` in its background. Idempotent; the inset
    /// keeps the last window it was given, and the last `contentAnchor`.
    func attach(to window: UIWindow, contentAnchor: UIView? = nil) {
        if let contentAnchor { self.contentAnchor = contentAnchor }
        guard self.window !== window else { return }
        self.window = window
    }

    /// Leaving the tools dock: the keyboard's motions right after move nothing
    /// that rides them, since the row already rests at the dock's height.
    func skipKeyboardRideLeavingToolsDock() {
        isSkippingKeyboardRide = true
        keyboardRideSkipTask?.cancel()
        let sleep = sleep
        keyboardRideSkipTask = Task { [weak self] in
            try? await sleep(Self.toolsDockExitDuration)
            guard !Task.isCancelled else { return }
            self?.isSkippingKeyboardRide = false
        }
    }

    private func measure(_ endFrame: CGRect) -> CGFloat? {
        if let measureOverride {
            return measureOverride(endFrame)
        }
        guard let window else { return nil }
        return Self.coveredHeight(
            of: endFrame, in: window,
            contentBottomInset: Self.contentBottomInset(of: contentAnchor, in: window))
    }

    private func measureWindowKeyboard() -> CGFloat? {
        if let measureWindowKeyboardOverride {
            return measureWindowKeyboardOverride()
        }
        guard let window else { return nil }
        return keyboardHeight(in: window)
    }

    /// The keyboard's reach above the terminal's bottom edge in `window`, as
    /// the layout guide tracks it, measured the way this inset measures:
    /// against ``contentBottomInset(of:in:)`` for its content anchor.
    func keyboardHeight(in window: UIWindow) -> CGFloat? {
        Self.layoutGuideHeight(
            in: window,
            contentBottomInset: Self.contentBottomInset(of: contentAnchor, in: window))
    }

    private nonisolated static func keyboardAnimates(_ userInfo: [AnyHashable: Any]?) -> Bool {
        (userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval) != 0
    }

    private nonisolated static func keyboardIsLocal(_ userInfo: [AnyHashable: Any]?) -> Bool {
        (userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool) ?? true
    }

    private func keyboardWillPresent(
        endFrame: CGRect?, animates: Bool, dismissesZeroHeight: Bool
    ) {
        guard !isHoldingHandoffHeight else { return }
        guard capturesPresentedHeight else { return }
        guard let endFrame, let height = measure(endFrame) else { return }
        if let sheetHold {
            guard sheetHold == .returning, height > 0, hasActiveKeyboardResponder() else { return }
            dropSheetHold()
        }
        guard height > 0 else {
            noteUndockedKeyboard(endFrame)
            if dismissesZeroHeight {
                if self.height > 0 || keyboardRideTarget > 0 {
                    keyboardWillDismiss(animates: animates)
                }
            } else {
                missedPresentationFrame = endFrame.height > 0
            }
            return
        }
        guard hasActiveKeyboardResponder() else {
            if self.height > 0 || keyboardRideTarget > 0 {
                keyboardWillDismiss(animates: animates)
            }
            return
        }
        if !dismissesZeroHeight {
            activationSettleTask?.cancel()
            activationSettleTask = nil
        }
        missedPresentationFrame = false
        dismissalConfirmationTask?.cancel()
        dismissalConfirmationTask = nil
        isSoftwareKeyboardDismissed = false
        rideKeyboard(height: height, animates: animates)
        coalesceTask?.cancel()
        coalescingHeight = height
        let sleep = sleep
        coalesceTask = Task { [weak self] in
            try? await sleep(Self.coalesceDelay)
            guard !Task.isCancelled else { return }
            self?.apply(height)
        }
    }

    private func noteUndockedKeyboard(_ endFrame: CGRect) {
        guard measureOverride == nil, let window,
            let footprint = Self.undockedKeyboardFootprint(
                of: endFrame, in: window,
                contentBottomInset: Self.contentBottomInset(of: contentAnchor, in: window))
        else { return }
        if !isSoftwareKeyboardUndocked { isSoftwareKeyboardUndocked = true }
        if lastPresentedHeight == 0 { lastPresentedHeight = footprint }
    }

    private func keyboardWillDismiss(animates: Bool) {
        guard sheetHold == nil else { return }
        missedPresentationFrame = false
        guard !isHoldingHandoffHeight else {
            owesDismissalAfterResponderHandoff = true
            return
        }
        coalesceTask?.cancel()
        coalesceTask = nil
        rideKeyboard(height: 0, animates: animates)
        apply(0)
        confirmDismissalIfUnanswered()
    }

    /// UIKit can publish a presentation whose end frame has the keyboard's
    /// size but lies wholly below the screen. Observed on the iPad simulator
    /// after windowed multitasking: detaching the hardware keyboard posted
    /// `willShow` with `(0, 1376, 1032, 403)` while the keyboard sat at
    /// `y = 973`, and no corrected frame followed. That frame covers none of
    /// the window and is dropped above, which left the inset at zero, with a
    /// confirmed dismissal, under a visible keyboard. The window's keyboard
    /// layout guide still tracks the real keyboard, so the did-show settles
    /// against it. Only a dropped presentation is reconciled: any measured
    /// frame stays authoritative.
    private func keyboardDidShow() {
        guard missedPresentationFrame, !ignoresKeyboard, capturesPresentedHeight,
            hasActiveKeyboardResponder()
        else { return }
        missedPresentationFrame = false
        guard let measuredHeight = measureWindowKeyboard(), measuredHeight > 0 else { return }
        coalesceTask?.cancel()
        settleDismissal(measuredHeight: measuredHeight)
    }

    private func keyboardDidHide() {
        guard !ignoresKeyboard else { return }
        guard height > 0 || keyboardRideTarget > 0 else { return }
        guard isWindowKeyboardHidden(treatsBackgroundAsHidden: true) else { return }
        keyboardWillDismiss(animates: false)
    }

    private func keyboardDidChangeFrame(endFrame: CGRect?) {
        guard !ignoresKeyboard, capturesPresentedHeight else { return }
        guard height > 0 || keyboardRideTarget > 0 else { return }
        if !hasActiveKeyboardResponder() {
            keyboardWillDismiss(animates: false)
            return
        }
        guard let endFrame, let measuredFrame = measure(endFrame), measuredFrame == 0 else { return }
        guard isWindowKeyboardHidden(treatsBackgroundAsHidden: false) else { return }
        keyboardWillDismiss(animates: false)
    }

    private func isWindowKeyboardHidden(treatsBackgroundAsHidden: Bool) -> Bool {
        if !hasActiveKeyboardResponder() {
            return true
        }
        if let measureWindowKeyboardOverride {
            return measureWindowKeyboardOverride() == 0
        }
        guard let window else { return true }
        if treatsBackgroundAsHidden,
            let state = window.windowScene?.activationState,
            state == .background || state == .unattached
        {
            return true
        }
        return Self.layoutGuideHeight(
            in: window,
            contentBottomInset: Self.contentBottomInset(of: contentAnchor, in: window),
            acceptsSceneKeyWindow: true,
            updatesLayout: true) == 0
    }

    private func hasActiveKeyboardResponder() -> Bool {
        if let hasKeyboardResponderOverride {
            return hasKeyboardResponderOverride()
        }
        guard let window else { return true }
        return Self.hasKeyboardResponder(in: window)
    }

    private func sceneDidActivate(_ scene: ObjectIdentifier?) {
        if let windowScene = window?.windowScene, scene != ObjectIdentifier(windowScene) {
            return
        }
        reconcileActivatedScene()
        activationSettleTask?.cancel()
        let sleep = sleep
        activationSettleTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled, self != nil else { return }
            self?.reconcileActivatedScene()
            try? await sleep(Self.activationSettleDelay)
            guard !Task.isCancelled, self != nil else { return }
            self?.reconcileActivatedScene()
            try? await sleep(Self.activationFollowUpSettleDelay)
            guard !Task.isCancelled, let self else { return }
            self.reconcileActivatedScene()
            self.activationSettleTask = nil
        }
    }

    private func reconcileActivatedScene() {
        guard !ignoresKeyboard, height > 0 || keyboardRideTarget > 0 else { return }
        if !hasActiveKeyboardResponder() {
            keyboardWillDismiss(animates: true)
            return
        }
        guard let measured = measureActivatedWindowKeyboard() else { return }
        if measured == 0 {
            keyboardWillDismiss(animates: true)
        } else if capturesPresentedHeight, coalesceTask == nil, abs(measured - height) > 1 {
            adoptSettledKeyboardHeight(measured)
        }
    }

    private func measureActivatedWindowKeyboard() -> CGFloat? {
        if let measureWindowKeyboardOverride {
            return measureWindowKeyboardOverride()
        }
        guard let window else { return nil }
        return Self.layoutGuideHeight(
            in: window,
            contentBottomInset: Self.contentBottomInset(of: contentAnchor, in: window),
            acceptsSceneKeyWindow: true,
            updatesLayout: true)
    }

    /// Adopts a keyboard that is already on screen when this inset's screen
    /// comes up: a Shell Terminal inheriting the keyboard from the Agent it
    /// was opened from. A fresh inset starts at zero, so its input row would
    /// be laid out at the bottom of the screen and ride up to the keyboard
    /// once UIKit's next frame notification arrived — the same motion as a
    /// keyboard being presented, under a keyboard that never left. The
    /// window's keyboard layout guide already knows the footprint, so the
    /// first layout can use it. Measures nothing while the window does not
    /// own the keyboard, and leaves a keyboard-free window alone.
    func inheritPresentedKeyboard(in window: UIWindow) {
        attach(to: window)
        guard let measured = measureWindowKeyboard(), measured > 0 else { return }
        dismissalConfirmationTask?.cancel()
        dismissalConfirmationTask = nil
        isSoftwareKeyboardDismissed = false
        missedPresentationFrame = false
        coalesceTask?.cancel()
        apply(measured)
    }

    /// The app is about to ask UIKit for the software keyboard (Tools→iOS,
    /// or the Composer taking focus), so the pin to ``lastPresentedHeight``
    /// applies again until the keyboard's own frame arrives. If nothing
    /// presents (a hardware keyboard is attached), the dismissal is
    /// confirmed after the same delay as an unanswered will-hide.
    func expectSoftwareKeyboard() {
        isSoftwareKeyboardDismissed = false
        confirmDismissalIfUnanswered()
    }

    private func confirmDismissalIfUnanswered() {
        dismissalConfirmationTask?.cancel()
        let sleep = sleep
        dismissalConfirmationTask = Task { @MainActor [weak self] in
            try? await sleep(Self.dismissalConfirmationDelay)
            guard !Task.isCancelled, let self else { return }
            self.dismissalConfirmationTask = nil
            guard self.height == 0 else { return }
            // A handoff freezes the inset; its exit settles the dismissal.
            guard !self.isHoldingHandoffHeight else {
                self.owesDismissalAfterResponderHandoff = true
                return
            }
            self.isSoftwareKeyboardDismissed = true
        }
    }

    /// Candidate bars publish smaller positive frames while UIKit removes the
    /// system keyboard. Tools mode keeps the last complete measurement and
    /// ignores those transition-only frames; an actual hide still clears the
    /// current overlap through `keyboardWillDismiss()`.
    ///
    /// Callers pause before the mode change that publishes those frames, so
    /// a presentation still coalescing here is the keyboard on screen at the
    /// switch. It lands now: the ride already moved to it, and dropping it
    /// would leave the ride off the height the dock keeps (#634).
    func pauseHeightCapture() {
        capturesPresentedHeight = false
        guard coalesceTask != nil else { return }
        coalesceTask?.cancel()
        apply(coalescingHeight)
    }

    func resumeHeightCapture() {
        capturesPresentedHeight = true
    }

    /// Freezes the app-owned keyboard inset while UIKit transfers responder
    /// ownership. All frames inside the handoff are transient by definition:
    /// retaining one would let a candidate-row or another window's frame
    /// replace the settled height. The destination's settle measures the
    /// keyboard it actually kept; see ``endResponderHandoff(_:currentHeight:)``.
    ///
    /// The destination has no timeout of its own (the Composer): once it
    /// accepts, ``responderHandoffFallbackDelay`` is the handoff's timeout.
    /// See ``acceptResponderHandoff(_:destinationTimeout:)``.
    func beginResponderHandoff(
        currentHeight: @escaping @MainActor () -> CGFloat? = { nil },
        onFallback: @escaping @MainActor (UUID) -> Void = { _ in }
    ) -> UUID {
        beginResponderHandoff(
            ResponderHandoffFallback(
                destinationOwnsTimeout: false,
                currentHeight: currentHeight,
                onFallback: onFallback))
    }

    /// Starts a freeze whose destination owns the primary timeout (the
    /// terminal's leash). The owner-side guard only catches a destination
    /// that is gone, so the shared inset and handoff token cannot stay
    /// active forever; see ``acceptResponderHandoff(_:destinationTimeout:)``.
    func beginDestinationOwnedResponderHandoff(
        currentHeight: @escaping @MainActor () -> CGFloat? = { nil },
        onFallback: @escaping @MainActor (UUID) -> Void = { _ in }
    ) -> UUID {
        beginResponderHandoff(
            ResponderHandoffFallback(
                destinationOwnsTimeout: true,
                currentHeight: currentHeight,
                onFallback: onFallback))
    }

    /// Until the destination accepts, the owner only guards against a
    /// request that never arrives.
    private func beginResponderHandoff(_ fallback: ResponderHandoffFallback) -> UUID {
        let id = prepareResponderHandoff()
        responderHandoffFallback = fallback
        armResponderHandoffFallback(id, after: Self.responderHandoffAcceptanceDelay)
        return id
    }

    /// The destination took first responder, so the handoff is now its to
    /// settle. The guard from the switch is replaced by one that starts now:
    /// past `destinationTimeout` and ``destinationResponderHandoffGrace`` for
    /// a destination with its own timeout, which then only catches one that
    /// is gone, and ``responderHandoffFallbackDelay`` otherwise. A guard
    /// started at the switch could expire under a destination that accepted
    /// late but is still settling: it released the freeze to transient
    /// frames and dropped that destination's settle (#634). Should this one
    /// expire, it ends the handoff as the destination's settle would.
    func acceptResponderHandoff(_ id: UUID, destinationTimeout: Duration = .zero) {
        guard activeResponderHandoffID == id, let responderHandoffFallback else { return }
        armResponderHandoffFallback(
            id,
            after: responderHandoffFallback.destinationOwnsTimeout
                ? destinationTimeout + Self.destinationResponderHandoffGrace
                : Self.responderHandoffFallbackDelay)
    }

    private func armResponderHandoffFallback(_ id: UUID, after delay: Duration) {
        responderHandoffFallbackTask?.cancel()
        let handoffSleep = handoffSleep
        responderHandoffFallbackTask = Task { @MainActor [weak self] in
            try? await handoffSleep(delay)
            guard !Task.isCancelled else { return }
            guard let self, self.activeResponderHandoffID == id,
                  let fallback = self.responderHandoffFallback
            else { return }
            self.responderHandoffFallbackTask = nil
            let owesDismissal = self.releaseResponderHandoff()
            let measuredHeight = fallback.currentHeight()
            // Without a measurement, a handoff to the Composer trusts a hide
            // it carried; one to a terminal leaves the frozen height
            // standing.
            self.reconcileResponderHandoffExit(
                owesDismissal: owesDismissal,
                measuredHeight: owesDismissal && !fallback.destinationOwnsTimeout
                    ? measuredHeight ?? 0 : measuredHeight,
                keepsVisibleHeight: true)
            fallback.onFallback(id)
        }
    }

    private func prepareResponderHandoff() -> UUID {
        dropSheetHold()
        let id = UUID()
        // Carried across a replaced freeze, like an owed dismissal: no
        // presentation coalesces inside one.
        presentationCutShortByResponderHandoff =
            coalesceTask != nil
            ? coalescingHeight
            : isHoldingHandoffHeight ? presentationCutShortByResponderHandoff : nil
        coalesceTask?.cancel()
        coalesceTask = nil
        // A presentation moves the ride at once and the height only after
        // its coalesce, which the freeze just dropped. The ride returns to
        // the height the freeze holds, or an exit that measures that same
        // height would leave the input chrome off the keyboard by the
        // difference (#634).
        rideKeyboard(height: height)
        responderHandoffFallbackTask?.cancel()
        // An unconfirmed hide from before the freeze, or one a replaced
        // freeze still owed, is carried into it rather than dropped.
        owesDismissalAfterResponderHandoff =
            (isHoldingHandoffHeight && owesDismissalAfterResponderHandoff)
            || isConfirmingDismissal
        activeResponderHandoffID = id
        dismissalConfirmationTask?.cancel()
        dismissalConfirmationTask = nil
        return id
    }

    /// Releases a responder-handoff freeze after the destination terminal's
    /// own keyboard frame settles (or its own timeout gives up). While the
    /// keyboard is still measured up, the inset eases to that measurement:
    /// the two endpoints can carry different correction traits (Composer
    /// autocorrect shows a candidate bar Direct Input never does), and UIKit
    /// published the resized frame inside the freeze, where it was dropped.
    /// Matching endpoints measure the frozen height and nothing moves. An
    /// owed dismissal is settled against `currentHeight` otherwise.
    func endResponderHandoff(
        _ id: UUID,
        currentHeight: @escaping @MainActor () -> CGFloat? = { nil }
    ) {
        guard activeResponderHandoffID == id else { return }
        reconcileResponderHandoffExit(
            owesDismissal: releaseResponderHandoff(),
            measuredHeight: currentHeight(),
            keepsVisibleHeight: true)
    }

    private func releaseResponderHandoff() -> Bool {
        responderHandoffFallbackTask?.cancel()
        responderHandoffFallbackTask = nil
        responderHandoffFallback = nil
        activeResponderHandoffID = nil
        presentationCutShortByResponderHandoff = nil
        let owesDismissal = owesDismissalAfterResponderHandoff
        owesDismissalAfterResponderHandoff = false
        return owesDismissal
    }

    /// Cancels a transfer without committing any frame emitted while neither
    /// responder had stable ownership. A presentation from before the freeze
    /// that it cut short still lands, as it would have without the handoff,
    /// before the exit reconciles a dismissal it owes: the freeze returned
    /// the ride to the frozen height, so leaving that height would hold the
    /// input chrome off the keyboard by the difference. An end measures the
    /// destination's keyboard instead.
    func cancelResponderHandoff(
        _ id: UUID,
        currentHeight: @escaping @MainActor () -> CGFloat? = { nil }
    ) {
        guard activeResponderHandoffID == id else { return }
        let cutShortPresentation = presentationCutShortByResponderHandoff
        let owesDismissal = releaseResponderHandoff()
        if let cutShortPresentation {
            apply(cutShortPresentation)
        }
        reconcileResponderHandoffExit(
            owesDismissal: owesDismissal,
            measuredHeight: currentHeight())
    }

    /// Every handoff exit reconciles against the owning window. An owed
    /// dismissal is settled against the measurement; `keepsVisibleHeight`
    /// keeps a positive inset while the keyboard still measures up (the
    /// destination's settle contract, which the fallbacks share), easing it
    /// to that measurement. With
    /// nothing owed, a frozen zero inset still adopts a keyboard measured up
    /// at exit: its presentation was discarded inside the freeze (a hardware
    /// keyboard detached during the transfer), and no later frame would
    /// restore it.
    private func reconcileResponderHandoffExit(
        owesDismissal: Bool,
        measuredHeight: CGFloat?,
        keepsVisibleHeight: Bool = false
    ) {
        if keepsVisibleHeight, let measuredHeight, measuredHeight > 0, height > 0 {
            adoptSettledKeyboardHeight(measuredHeight)
            return
        }
        if owesDismissal {
            settleDismissal(measuredHeight: measuredHeight)
        } else if height == 0, let measuredHeight, measuredHeight > 0 {
            settleDismissal(measuredHeight: measuredHeight)
        }
    }

    /// Moves a visible inset to the keyboard the destination settled on.
    /// The keyboard itself already changed height; easing the inset closes
    /// (or opens) the difference instead of snapping the input chrome.
    private func adoptSettledKeyboardHeight(_ measuredHeight: CGFloat) {
        guard abs(measuredHeight - height) > 1 else { return }
        withAnimation(Self.settledHeightAnimation) {
            apply(measuredHeight)
        }
    }

    private static let settledHeightAnimation = Animation.easeOut(duration: 0.25)

    /// Commits an owed dismissal. A measurement is authoritative; without
    /// one (no owning window) the frozen height stands, and a zero height
    /// still gets its confirmation.
    private func settleDismissal(measuredHeight: CGFloat?) {
        if let measuredHeight {
            apply(max(0, measuredHeight))
        }
        if height > 0 {
            dismissalConfirmationTask?.cancel()
            dismissalConfirmationTask = nil
            isSoftwareKeyboardDismissed = false
        } else {
            confirmDismissalIfUnanswered()
        }
    }

    private func apply(_ height: CGFloat) {
        coalesceTask = nil
        if height > 0 {
            lastPresentedHeight = height
            if isSoftwareKeyboardUndocked { isSoftwareKeyboardUndocked = false }
        }
        // A keyboard that arrived without a presentation to ride, such as an
        // inherited one, is already where it is going.
        rideKeyboard(height: height)
        guard height != self.height else { return }
        self.height = height
    }

    /// `animates` starts the keyboard's motion from where the ride is. Without
    /// it the ride only follows a height the keyboard is already headed to, so
    /// a motion on its way there is left to finish.
    private func rideKeyboard(height: CGFloat, animates: Bool = false) {
        let contentInset =
            window.map {
                Self.contentBottomInset(of: contentAnchor, in: $0) ?? $0.safeAreaInsets.bottom
            } ?? 0
        let target = height > 0 ? height + contentInset : 0
        if contentInset != keyboardRideContentInset { keyboardRideContentInset = contentInset }
        guard target != keyboardRideTarget else { return }
        keyboardRideTarget = target
        guard animates else {
            stopRideMotion()
            keyboardRideCoverage = target
            return
        }
        let now = CACurrentMediaTime()
        rideMotion = KeyboardRideMotion(
            from: keyboardRideCoverage,
            target: target,
            start: now,
            initialVelocity: rideMotion?.velocity(at: now) ?? 0)
        guard rideLink == nil else { return }
        let link = CADisplayLink(target: KeyboardRideTicker(self), selector: #selector(KeyboardRideTicker.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        rideLink = link
    }

    /// The position for the frame this tick will reach the screen in, which
    /// is what the keyboard's own animation shows then.
    fileprivate func advanceRideMotion(toward time: CFTimeInterval) {
        guard let rideMotion else { return stopRideMotion() }
        if rideMotion.isSettled(at: time) {
            keyboardRideCoverage = rideMotion.target
            stopRideMotion()
        } else {
            keyboardRideCoverage = rideMotion.coverage(at: time)
        }
    }

    private func stopRideMotion() {
        rideMotion = nil
        rideLink?.invalidate()
        rideLink = nil
    }

    /// How far the keyboard's end frame reaches above the terminal's own
    /// bottom edge. Keyboard frames are published in screen coordinates, which
    /// differ from the window's under split view and Stage Manager, and they
    /// are measured from the very bottom of the screen — while the terminal
    /// stops at the home indicator. Subtracting that safe area is what keeps
    /// the last row against the toolbar instead of a strip of background.
    ///
    /// The frame is measured against the terminal's own window, and only
    /// while that window owns the keyboard (see `windowOwnsKeyboard`): the
    /// notification is process-wide, and on iPad another window of the app
    /// can be the one typing (#157).
    ///
    /// `contentBottomInset` is how far above the window's bottom edge the
    /// terminal stops; nil means the home indicator's safe area.
    static func coveredHeight(
        of endFrame: CGRect, in window: UIWindow, contentBottomInset: CGFloat? = nil
    ) -> CGFloat? {
        guard let scene = window.windowScene,
            windowOwnsKeyboard(
                isKeyWindow: window.isKeyWindow,
                isSceneKeyWindow: scene.keyWindow === window,
                activationState: scene.activationState)
        else { return nil }
        guard reachesBottomEdge(endFrame, of: window.screen.coordinateSpace.bounds) else { return 0 }
        let frameInWindow = window.convert(endFrame, from: window.screen.coordinateSpace)
        return insetHeight(
            covered: window.bounds.intersection(frameInWindow).height,
            bottomSafeArea: contentBottomInset ?? window.safeAreaInsets.bottom)
    }

    static func undockedKeyboardFootprint(
        of endFrame: CGRect, in window: UIWindow, contentBottomInset: CGFloat? = nil
    ) -> CGFloat? {
        let screenBounds = window.screen.coordinateSpace.bounds
        guard !endFrame.isEmpty, endFrame.intersects(screenBounds),
            !reachesBottomEdge(endFrame, of: screenBounds)
        else { return nil }
        return insetHeight(
            covered: endFrame.height,
            bottomSafeArea: contentBottomInset ?? window.safeAreaInsets.bottom)
    }

    private static func reachesBottomEdge(_ frame: CGRect, of screenBounds: CGRect) -> Bool {
        frame.maxY >= screenBounds.maxY - 1
    }

    /// How far the keyboard reaches above the terminal's bottom edge as the
    /// keyboard layout guide tracks it, under the same ownership rule as
    /// `coveredHeight(of:in:contentBottomInset:)`. The guide rests on the
    /// bottom safe area while no keyboard is docked, which measures zero.
    static func layoutGuideHeight(
        in window: UIWindow,
        contentBottomInset: CGFloat? = nil,
        acceptsSceneKeyWindow: Bool = false,
        updatesLayout: Bool = false
    ) -> CGFloat? {
        guard let scene = window.windowScene,
            windowOwnsKeyboard(
                isKeyWindow: window.isKeyWindow || (acceptsSceneKeyWindow && scene.keyWindow === window),
                isSceneKeyWindow: scene.keyWindow === window,
                activationState: scene.activationState),
            let guideFrame = keyboardLayoutGuideFrame(in: window, updatesLayout: updatesLayout)
        else { return nil }
        let frame = window.bounds.intersection(guideFrame)
        let includesBottomSafeArea = abs(frame.maxY - window.bounds.maxY) <= 1
        return insetHeight(
            covered: frame.height,
            bottomSafeArea: includesBottomSafeArea
                ? contentBottomInset ?? window.safeAreaInsets.bottom : 0)
    }

    /// How far above `window`'s bottom edge a terminal containing `anchor`
    /// stops: the bottom safe area of the view controller hosting it. That is
    /// the home indicator's, unless a bar stays below the terminal, as the
    /// Console's tab bar does beside a selection in a regular-width iPhone
    /// window (an unfolded iPhone). Measured from the window's edge, the
    /// keyboard then left a bar's height of gap above it. UIKit's safe area
    /// never includes the keyboard, so this holds while it moves. Nil without
    /// an anchor in `window`, which measures the window's own safe area.
    static func contentBottomInset(of anchor: UIView?, in window: UIWindow) -> CGFloat? {
        guard let anchor, anchor.window === window else { return nil }
        var responder: UIResponder? = anchor
        while let current = responder, !(current is UIViewController) {
            responder = current.next
        }
        guard let host = (responder as? UIViewController)?.view else { return nil }
        let safeFrame = host.convert(host.safeAreaLayoutGuide.layoutFrame, to: window)
        return max(0, window.bounds.maxY - safeFrame.maxY)
    }

    /// The keyboard layout guide's frame in `window`'s coordinates, or nil
    /// while the window has no root view. Every reader of the guide goes
    /// through here.
    ///
    /// The guide is read from the window's root view: a `UIWindow`'s own
    /// `keyboardLayoutGuide` is never laid out, and its `layoutFrame` stayed
    /// `.zero` on the iPad under a visible keyboard while the root hosting
    /// view's guide reported `(0, 973, 1032, 403)`.
    static func keyboardLayoutGuideFrame(
        in window: UIWindow,
        updatesLayout: Bool = false
    ) -> CGRect? {
        guard let rootView = window.rootViewController?.view else { return nil }
        if updatesLayout {
            rootView.layoutIfNeeded()
        }
        return rootView.convert(rootView.keyboardLayoutGuide.layoutFrame, to: window)
    }

    static func hasKeyboardResponder(in window: UIWindow) -> Bool {
        if let responder = firstResponder(in: window) {
            return responderPresentsSystemKeyboard(responder)
        }
        if let root = window.rootViewController, let responder = firstResponder(in: root) {
            return responderPresentsSystemKeyboard(responder)
        }
        return false
    }

    private static func firstResponder(in view: UIView) -> UIResponder? {
        if view.isFirstResponder { return view }
        for subview in view.subviews {
            if let found = firstResponder(in: subview) { return found }
        }
        return nil
    }

    private static func firstResponder(in controller: UIViewController) -> UIResponder? {
        if controller.isFirstResponder { return controller }
        if let presented = controller.presentedViewController,
            let found = firstResponder(in: presented)
        {
            return found
        }
        for child in controller.children {
            if let found = firstResponder(in: child) { return found }
        }
        return nil
    }

    private static func responderPresentsSystemKeyboard(_ responder: UIResponder) -> Bool {
        if responder.inputView is TerminalSuppressedSoftKeyboardView {
            return false
        }
        return responder is UIKeyInput
            || responder.inputView != nil
            || responder.inputViewController != nil
    }

    /// Whether a keyboard notification can belong to this window. The key
    /// window is the one receiving keyboard input, which is how the terminal
    /// itself decides a frame is its own (#157).
    ///
    /// Foreground-inactive scenes count too: UIKit restores the keyboard
    /// during foregrounding, before the scene reaches `.foregroundActive` and
    /// before any window is key again, so there the scene's own key window
    /// stands in. Requiring an active scene dropped exactly that measure, and
    /// the inset stayed at zero under a visible keyboard — with the Agent
    /// strip buried behind it.
    nonisolated static func windowOwnsKeyboard(
        isKeyWindow: Bool,
        isSceneKeyWindow: Bool,
        activationState: UIScene.ActivationState
    ) -> Bool {
        switch activationState {
        case .foregroundActive:
            isKeyWindow
        case .foregroundInactive:
            isKeyWindow || isSceneKeyWindow
        case .background, .unattached:
            false
        @unknown default:
            false
        }
    }

    nonisolated static func insetHeight(covered: CGFloat, bottomSafeArea: CGFloat) -> CGFloat {
        max(0, covered - bottomSafeArea)
    }

    /// Normalizes docked keyboard frames to the content edge above the home
    /// indicator while leaving floating keyboard geometry unchanged.
    static func normalizedKeyboardFrame(_ frame: CGRect, in window: UIWindow) -> CGRect {
        var visible = window.bounds.intersection(frame)
        if abs(visible.maxY - window.bounds.maxY) <= 1 {
            visible.size.height = max(
                0, window.safeAreaLayoutGuide.layoutFrame.maxY - visible.minY)
        }
        return visible
    }

    static func keyboardFrame(
        _ frame: CGRect, matches otherFrame: CGRect, in window: UIWindow
    ) -> Bool {
        let lhs = normalizedKeyboardFrame(frame, in: window)
        let rhs = normalizedKeyboardFrame(otherFrame, in: window)
        return lhs.height > 0
            && rhs.height > 0
            && abs(lhs.minX - rhs.minX) <= 1
            && abs(lhs.minY - rhs.minY) <= 1
            && abs(lhs.maxX - rhs.maxX) <= 1
            && abs(lhs.maxY - rhs.maxY) <= 1
    }
}

extension View {
    /// Sizes this view to the keyboard directly, instead of through SwiftUI's
    /// two-stage avoidance. See ``TerminalKeyboardInset``.
    func terminalKeyboardInset(_ inset: TerminalKeyboardInset) -> some View {
        padding(.bottom, inset.height)
            .ignoresSafeArea(.keyboard)
    }

    /// Keeps an input row on the keyboard while it moves. `layoutInset` is how
    /// far above the content edge the row is laid out.
    func ridesKeyboard(
        _ inset: TerminalKeyboardInset, layoutInset: CGFloat, isEnabled: Bool
    ) -> some View {
        modifier(KeyboardRide(inset: inset, layoutInset: layoutInset, isEnabled: isEnabled))
    }

    /// Keeps an input row on the keyboard, for a surface with no terminal to
    /// resize once. See ``TerminalKeyboardInset/keyboardLift(restingInset:isEnabled:)``.
    func keyboardLiftPadding(
        _ inset: TerminalKeyboardInset, restingInset: CGFloat, isEnabled: Bool
    ) -> some View {
        modifier(KeyboardLiftPadding(inset: inset, restingInset: restingInset, isEnabled: isEnabled))
    }
}

/// The keyboard's own motion, up or down, on the clock of its notification.
///
/// Keyboard notifications publish `UIView.AnimationCurve` 7, a
/// `CASpringAnimation` of mass 3, stiffness 1000 and damping 500 that ignores
/// the published duration. SwiftUI's `Spring` solves those three numbers
/// differently, up to 10% of the travel behind, so ``spring`` is fitted to the
/// curve, within 3pt of the keyboard's 335; `KeyboardRideTests` watches the
/// numbers it was fitted to.
///
/// It is not a SwiftUI animation: those start at their first rendered frame,
/// about 70ms after the keyboard, and leave a hole of about 50ms after it.
struct KeyboardRideMotion {
    static let spring = Spring(response: 0.266, dampingRatio: 1)

    let from: CGFloat
    let target: CGFloat
    let start: CFTimeInterval
    let initialVelocity: CGFloat

    func coverage(at time: CFTimeInterval) -> CGFloat {
        from + Self.spring.value(
            target: target - from, initialVelocity: initialVelocity, time: max(0, time - start))
    }

    func velocity(at time: CFTimeInterval) -> CGFloat {
        Self.spring.velocity(
            target: target - from, initialVelocity: initialVelocity, time: max(0, time - start))
    }

    func isSettled(at time: CFTimeInterval) -> Bool {
        time - start >= Self.spring.settlingDuration
    }
}

/// What an owner-side handoff guard measures and reports when it expires.
private struct ResponderHandoffFallback {
    /// Whether the destination ends the handoff on its own timeout (the
    /// terminal's leash), leaving the owner to catch only its loss.
    let destinationOwnsTimeout: Bool
    let currentHeight: @MainActor () -> CGFloat?
    let onFallback: @MainActor (UUID) -> Void
}

/// Keeps a display link from retaining the inset it advances.
@MainActor
private final class KeyboardRideTicker: NSObject {
    private weak var inset: TerminalKeyboardInset?

    init(_ inset: TerminalKeyboardInset) {
        self.inset = inset
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let inset else { return link.invalidate() }
        inset.advanceRideMotion(toward: link.targetTimestamp)
    }
}

/// On its own so the surface does not re-evaluate each frame of the ride.
private struct KeyboardRide: ViewModifier {
    let inset: TerminalKeyboardInset
    let layoutInset: CGFloat
    let isEnabled: Bool

    func body(content: Content) -> some View {
        let rides = isEnabled && !inset.isHoldingHandoffHeight && !inset.isSkippingKeyboardRide
        content.offset(y: rides ? layoutInset - inset.keyboardRideRaise : 0)
    }
}

/// On its own for the same reason as ``KeyboardRide``.
private struct KeyboardLiftPadding: ViewModifier {
    let inset: TerminalKeyboardInset
    let restingInset: CGFloat
    let isEnabled: Bool

    func body(content: Content) -> some View {
        content.padding(
            .bottom, inset.keyboardLift(restingInset: restingInset, isEnabled: isEnabled))
    }
}

private final class KeyboardNotificationObserver {
    private let center: NotificationCenter
    private let token: any NSObjectProtocol

    init(center: NotificationCenter, token: any NSObjectProtocol) {
        self.center = center
        self.token = token
    }

    deinit {
        center.removeObserver(token)
    }
}
