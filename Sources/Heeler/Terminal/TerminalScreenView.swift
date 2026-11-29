import GhosttyKit
import GhosttyTerminal
import Observation
import SwiftUI
import Synchronization
import UIKit

/// Remote terminal output is untrusted. Only ordinary web links cross from
/// Ghostty into the system URL opener; local files and executable schemes do not.
enum TerminalLinkPolicy {
    static func url(for link: String) -> URL? {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased() else {
            return nil
        }
        guard scheme == "http" || scheme == "https", url.host != nil else { return nil }
        return url
    }

    static func preservesFingerTap(
        localInputEnabled: Bool, isFirstResponder: Bool,
        isOnCursorRow: @autoclosure () -> Bool, tapAction: @autoclosure () -> TerminalTapAction
    ) -> Bool {
        guard localInputEnabled else { return false }
        return isOnCursorRow() || (!isFirstResponder && tapAction() == .report(raisesKeyboard: true))
    }
}

/// The standard keyboard asks the terminal for clipboard state synchronously.
/// Keep that system IPC behind a seam so unit tests never depend on the
/// Simulator pasteboard service being responsive.
@MainActor
struct TerminalClipboard {
    let string: () -> String?
    let hasStrings: () -> Bool

    static let system = TerminalClipboard(
        string: { UIPasteboard.general.string },
        hasStrings: { UIPasteboard.general.hasStrings })
}

/// A handle on the live terminal for chrome that sits outside it. The reference
/// is weak and set by the surface itself, so an Agent switch rebuilding the
/// terminal cannot leave the keyboard toggle or Composer quick keys driving a
/// dead one. First-responder state is observable so Direct Input chrome can
/// refresh without waiting on an unrelated SwiftUI invalidation.
@MainActor
@Observable
final class TerminalKeyboardControl {
    weak var terminal: HeelerTerminalView? {
        didSet {
            oldValue?.onFirstResponderChange = nil
            if oldValue?.keyboardControl === self {
                oldValue?.keyboardControl = nil
            }
            terminal?.onFirstResponderChange = { [weak self] in
                self?.syncFirstResponder()
            }
            terminal?.keyboardControl = self
            syncFirstResponder()
        }
    }

    /// Ghostty first-responder intent. Distinct from software-keyboard inset:
    /// a hardware keyboard can keep this true with a zero footprint.
    private(set) var isFirstResponder = false

    var isKeyboardUp: Bool { isFirstResponder }

    func toggleKeyboard() {
        guard let terminal else { return }
        if terminal.isFirstResponder {
            terminal.dismissKeyboard()
        } else {
            terminal.requestKeyboard()
        }
    }

    func requestKeyboard() {
        terminal?.requestKeyboard()
    }

    func dismissKeyboard() {
        _ = terminal?.dismissKeyboard()
    }

    /// One-shot sticky modifiers for the ⌃/⌥ caps on the terminal key
    /// surfaces (#270). Tapping a modifier arms it for the next key only —
    /// on-screen `sendQuickKey` or the next physical press / `insertText`.
    /// Firing any mapped key consumes and clears it; tapping the armed
    /// modifier again disarms it. No lock mode.
    private(set) var pendingModifiers = TerminalKeyModifiers()

    func isModifierArmed(_ modifier: TerminalKeyModifiers) -> Bool {
        pendingModifiers.contains(modifier)
    }

    func setModifierArmed(_ modifier: TerminalKeyModifiers, armed: Bool) {
        if armed {
            pendingModifiers.insert(modifier)
        } else {
            pendingModifiers.remove(modifier)
        }
    }

    func toggleModifier(_ modifier: TerminalKeyModifiers) {
        setModifierArmed(modifier, armed: !isModifierArmed(modifier))
    }

    @discardableResult
    func sendQuickKey(
        _ key: AgentQuickKey,
        combining physicalModifiers: TerminalKeyModifiers = []
    ) -> Bool {
        let modifiers = pendingModifiers.union(physicalModifiers)
        guard let terminal, terminal.sendQuickKey(key, modifiers: modifiers) else {
            return false
        }
        pendingModifiers = []
        return true
    }

    /// Control-only interrupt (Ctrl-C). Pre-armed Alt/Shift are discarded so
    /// the advertised chord cannot become Ctrl+Alt+C.
    func sendInterrupt() {
        pendingModifiers = []
        guard let terminal, terminal.sendQuickKey(.character("c"), modifiers: .control) else {
            return
        }
    }

    /// Open Terminal uses the same key encoding while retaining the Shell's
    /// local-input gate. A blocked key must not consume pending modifiers.
    func sendTerminalKey(_ key: AgentQuickKey) {
        guard let terminal, terminal.isLocalInputEnabled else { return }
        sendQuickKey(key)
    }

    /// Stops inertial remote scroll, matching `sendQuickKey`'s reliable-input
    /// side effect, for routes that do not go through Ghostty `sendInput`.
    func noteReliableInputBegan() {
        terminal?.noteReliableInputBegan()
    }

    func setKeyboardMode(_ mode: TerminalKeyboardMode) {
        terminal?.setKeyboardMode(mode)
    }

    func paste(_ text: String) {
        terminal?.requestPaste(text)
    }

    private func syncFirstResponder() {
        let next = terminal?.isFirstResponder ?? false
        guard isFirstResponder != next else { return }
        isFirstResponder = next
    }
}

/// The interactive Ghostty surface. PTY bytes flow into an in-memory Ghostty
/// session, while its write and resize callbacks flow back to Attach.
enum TerminalTextInputStyle: Equatable {
    case terminal
    case naturalLanguage
}

enum TerminalKeyboardHandoffOutcome: Equatable {
    case settled
    case timedOut
    case cancelled
}

extension HeelerTerminalView: RetainedTerminalSurface {
    func detachForRetention(keepingKeyboard: Bool) {
        updateCallbacks(
            onSizeChanged: nil, onViewportTextChanged: nil,
            onSend: nil, onScroll: nil, onPaste: nil)
        onOpenLink = nil
        onFontSizeChanged = nil
        onKeyboardHandoffEnded = nil
        setSurfaceVisible(false)
        retireLocalInput(keepingKeyboard: keepingKeyboard)
    }
}

struct TerminalScreenView: UIViewRepresentable {
    let feed: TerminalByteFeed
    var retention: TerminalSurfaceRetention?
    #if DEBUG
    /// Reports creation and feed attachment of the concrete UIKit surface.
    /// It does not claim that Ghostty presented a frame.
    var onSurfaceAttached: (() -> Void)?
    #endif
    var onSizeChanged: ((_ cols: Int, _ rows: Int) -> Void)?
    var onViewportTextChanged: ((String) -> Void)?
    var onSend: ((Data) -> Void)?
    var onScroll: ((_ sequence: Data, _ rows: Int) -> Void)?
    var onPaste: ((_ text: String, _ bracketed: Bool) -> Void)?
    /// Asked exactly once, as the surface is created: does this terminal
    /// inherit the keyboard from the one it replaced? Asking through a
    /// closure rather than a stored flag keeps the answer tied to the
    /// surface's creation instead of to how often SwiftUI evaluates the body.
    var claimsKeyboard: (@MainActor () -> Bool)?
    /// Reports whether an update-time responder handoff reached the current,
    /// visible terminal. The owner keeps Composer mounted on failure.
    var keyboardHandoffID: UUID?
    var isKeyboardHandoffCurrent: (@MainActor (_ id: UUID) -> Bool)?
    var onKeyboardHandoffResult: (@MainActor (_ id: UUID, _ succeeded: Bool) -> Void)?
    /// Reports whether this terminal settled the handoff or had to abandon it.
    var onKeyboardHandoffEnded: (@MainActor (
        _ id: UUID, _ outcome: TerminalKeyboardHandoffOutcome
    ) -> Void)?
    /// Handed the surface once it exists, so the Agent strip's toggle can
    /// raise and lower this terminal's keyboard.
    var keyboardControl: TerminalKeyboardControl?
    /// Handed the surface once it exists, so the message-jump chrome can
    /// drive remote scroll without holding the UIKit view itself.
    var scrollControl: TerminalScrollControl?
    var isLocalInputEnabled = true
    /// Independent of keyboard mode: Composer still permits remote scrolling.
    var isRemoteScrollEnabled = true
    /// Applied before the first focus claim, including Agent tools handoffs.
    var initialKeyboardMode = TerminalKeyboardMode.text
    var textInputStyle = TerminalTextInputStyle.terminal
    var theme: TerminalTheme = .default
    /// The colors `theme` shows in this appearance, which a herdr-core attach
    /// reports as its display facts.
    var displayColors: TerminalThemeColors?
    var fontSize: Float = TerminalZoomSettings.defaultFontSize
    var fontFamily: String?
    /// Pinch-to-zoom and the ⌘+/⌘- shortcut change the size in place; the
    /// screen forwards the new value so it lands in the global setting.
    var onFontSizeChanged: ((Float) -> Void)?
    @Environment(\.openURL) private var openURL

    func makeUIView(context: Context) -> HeelerTerminalView {
        let openURL = openURL
        let onKeyboardHandoffEnded = onKeyboardHandoffEnded
        let make = { Self.makeConfiguredTerminal(
            onSizeChanged: onSizeChanged,
            onViewportTextChanged: onViewportTextChanged,
            onSend: onSend,
            onScroll: onScroll,
            onPaste: onPaste,
            theme: theme,
            fontSize: fontSize,
            fontFamily: fontFamily) }
        var isKept = retention != nil
        let view = retention?.surface(for: feed) {
            isKept = false
            return make()
        } ?? make()
        view.updateCallbacks(
            onSizeChanged: onSizeChanged, onViewportTextChanged: onViewportTextChanged,
            onSend: onSend, onScroll: onScroll, onPaste: onPaste)
        view.applyTheme(theme)
        view.applyFontSize(fontSize)
        view.applyFontFamily(fontFamily)
        view.onOpenLink = { url in openURL(url) }
        // Only here, never in updateUIView: the intent belongs to this
        // terminal's first appearance, not to every state change after it.
        view.setKeyboardMode(initialKeyboardMode)
        view.raisesKeyboardWhenReady = claimsKeyboard?() ?? false
        keyboardControl?.terminal = view
        scrollControl?.terminal = view
        view.onKeyboardHandoffEnded = { [weak view, weak keyboardControl] id, outcome in
            guard let view else { return }
            if let keyboardControl, keyboardControl.terminal !== view { return }
            onKeyboardHandoffEnded?(id, outcome)
        }
        view.setTextInputStyle(textInputStyle)
        view.setLocalInputEnabled(isLocalInputEnabled)
        view.setRemoteScrollEnabled(isRemoteScrollEnabled)
        view.setSurfaceVisible(true)
        reportDisplayColors()
        view.onCellPixelsChange = { [weak feed] width, height in
            feed?.updateDisplayFacts { $0.cell = .init(width: width, height: height) }
        }
        // The feed holds the surface weakly so a replaced UIKit view cannot be
        // kept alive by an obsolete terminal pipeline.
        feed.attach(view)
        // A kept surface comes back showing what it showed, and what it
        // received while away reached no screen. This one hears it now, not
        // at the next output, which a quiet terminal may never send.
        if isKept {
            view.reportViewportTextSoon()
            view.reportGridSoon()
        }
        #if DEBUG
        onSurfaceAttached?()
        #endif
        return view
    }

    private func reportDisplayColors() {
        guard let displayColors else { return }
        feed.updateDisplayFacts {
            $0.foreground = displayColors.foreground
            $0.background = displayColors.background
            $0.cursor = displayColors.cursor
        }
    }

    @MainActor
    static func makeConfiguredTerminal(
        onSizeChanged: ((_ cols: Int, _ rows: Int) -> Void)? = nil,
        onViewportTextChanged: ((String) -> Void)? = nil,
        onSend: ((Data) -> Void)? = nil,
        onScroll: ((_ sequence: Data, _ rows: Int) -> Void)? = nil,
        onPaste: ((_ text: String, _ bracketed: Bool) -> Void)? = nil,
        theme: TerminalTheme = .default,
        fontSize: Float = TerminalZoomSettings.defaultFontSize,
        fontFamily: String? = nil,
        notificationCenter: NotificationCenter = .default,
        clipboard: TerminalClipboard = .system,
        terminalController: TerminalController? = nil
    ) -> HeelerTerminalView {
        let view = HeelerTerminalView(
            frame: .zero,
            onSizeChanged: onSizeChanged,
            onViewportTextChanged: onViewportTextChanged,
            onSend: onSend,
            onScroll: onScroll,
            onPaste: onPaste,
            theme: theme,
            fontSize: fontSize,
            fontFamily: fontFamily,
            clipboard: clipboard,
            terminalController: terminalController)
        view.installKeyboardSwitcher(notificationCenter: notificationCenter)
        return view
    }

    func updateUIView(_ view: HeelerTerminalView, context: Context) {
        reportDisplayColors()
        let openURL = openURL
        let onKeyboardHandoffEnded = onKeyboardHandoffEnded
        view.updateCallbacks(
            onSizeChanged: onSizeChanged,
            onViewportTextChanged: onViewportTextChanged,
            onSend: onSend,
            onScroll: onScroll,
            onPaste: onPaste)
        // Ownership is established in makeUIView. An outgoing surface can
        // still update while its replacement is mounted; reclaiming these
        // observable controls here makes the two surfaces invalidate each
        // other indefinitely and routes input back to the retired surface.
        view.onKeyboardHandoffEnded = { [weak view, weak keyboardControl] id, outcome in
            guard let view else { return }
            if let keyboardControl, keyboardControl.terminal !== view { return }
            onKeyboardHandoffEnded?(id, outcome)
        }
        let claimsKeyboardOnEnable = !view.isLocalInputEnabled
            && isLocalInputEnabled
            && (claimsKeyboard?() ?? false)
        view.setTextInputStyle(textInputStyle)
        view.setLocalInputEnabled(isLocalInputEnabled)
        view.setRemoteScrollEnabled(isRemoteScrollEnabled)
        if claimsKeyboardOnEnable, let keyboardHandoffID {
            DispatchQueue.main.async { [weak view, weak keyboardControl] in
                guard let view,
                      view.window != nil,
                      view.isLocalInputEnabled,
                      keyboardControl?.terminal === view,
                      isKeyboardHandoffCurrent?(keyboardHandoffID) == true
                else {
                    onKeyboardHandoffResult?(keyboardHandoffID, false)
                    return
                }
                onKeyboardHandoffResult?(
                    keyboardHandoffID,
                    view.requestKeyboardHandoff(id: keyboardHandoffID))
            }
        }
        view.applyTheme(theme)
        view.applyFontSize(fontSize)
        view.applyFontFamily(fontFamily)
        view.onFontSizeChanged = onFontSizeChanged
        // Deliberately no viewport read here. A SwiftUI update must not write
        // back into the state it was driven by: reporting the viewport text
        // feeds the Attach Link index, whose observers include this very view,
        // and the update loops on itself until the app is wedged. Terminal
        // output already schedules a snapshot in `receive`, and a grid change
        // in the engine schedules one too (`onEngineResize`).
        view.onOpenLink = { url in openURL(url) }
    }
}

/// When a terminal re-asserts its Ghostty layer scale after a size change.
///
/// libghostty rebuilds the surface's IOSurface asynchronously. Until its
/// renderer has, the layer's `contentsScale` is derived from the old surface's
/// pixel height over the new point height, and libghostty corrects that drift
/// only after a render it drives itself (`TerminalSurfaceCoordinator`'s
/// `onPostRender`). A terminal with nothing to draw, such as an idle Agent
/// behind a focused Composer with no cursor blink, renders no such frame, so a
/// keyboard raise can leave its content drawn at old-height / new-height of
/// its size in the top-left corner (2/3 on a 13-inch iPad in portrait). A
/// later layout pass sets the scale directly and requests that render.
struct TerminalSurfaceScaleSettle: Equatable, Sendable {
    /// When the follow-up passes run after a size change, in seconds from
    /// that change: once the renderer has had a few frames, and again for a
    /// large surface that takes longer to rebuild.
    static let followUpDelays: [TimeInterval] = [0.1, 0.5]
    private var lastBoundsSize: CGSize?

    /// Records one layout pass at `size`. True when the size changed since
    /// the previous pass, including the first one with a real size. The
    /// follow-up passes themselves keep the size, so they never reschedule.
    mutating func boundsDidLayout(size: CGSize) -> Bool {
        defer { lastBoundsSize = size }
        guard size.width > 0, size.height > 0 else { return false }
        return lastBoundsSize != size
    }
}

/// A grid as the Host is told about it: the columns and rows a resize report
/// carries, with the pixel metrics Ghostty measures them from left behind.
struct TerminalGridSize: Equatable, Sendable, CustomStringConvertible {
    let columns: Int
    let rows: Int

    var description: String { "\(columns)x\(rows)" }
}

/// What the keyboard-transition grid freeze is doing.
///
/// The freeze's edges are lifecycle facts — a keyboard claimed, a settled
/// frame published, the last in-flight callback consumed — but until this
/// existed the only trace of them was *when* resize reports happened to reach
/// the Host. Timing is exactly what cannot be read back: the thaw rides
/// Ghostty's asynchronous resize callbacks, so silence means "still frozen",
/// "nothing to report" and "the engine has not answered yet" all at once, and
/// a caller waiting on reports cannot tell which (#263).
enum TerminalGridReportPhase: Equatable, Sendable {
    /// Reports reach the Host as they arrive.
    case live
    /// Every report is held back; the keyboard is still moving.
    case deferring
    /// The thaw was asked for and is waiting on the callbacks that had
    /// already left Ghostty when it was.
    case flushing
}

/// Bridges Ghostty's sendable session callbacks onto the UI's main-actor
/// closures without making the transport layer depend on Ghostty types.
private final class TerminalResizeSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: UInt64 = 0

    func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        latest &+= 1
        return latest
    }

    func current() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return latest
    }
}

@MainActor
final class TerminalSessionCallbackBridge {
    var onSizeChanged: ((Int, Int) -> Void)?
    var onViewportTextChanged: ((String) -> Void)?
    var onSend: ((Data) -> Void)?
    var onScroll: ((Data, Int) -> Void)?
    var onPaste: ((String, Bool) -> Void)?
    var onViewport: ((InMemoryTerminalViewport) -> Void)?
    /// Hears every grid the engine resizes to, whether or not the Host is
    /// told: what the viewport shows moves with it.
    var onEngineResize: (() -> Void)?
    var isSizeReportCurrent: ((_ columns: Int, _ rows: Int) -> Bool)?
    var onReliableInput: (() -> Void)?
    /// Reports every freeze transition. The return to `.live` carries the grid
    /// the thaw forwarded, or `nil` when the freeze had none to forward —
    /// the difference between "the settled grid reached the Host" and "the
    /// freeze ended having told it nothing", which nothing else records.
    var onGridReportPhaseChanged: ((
        _ phase: TerminalGridReportPhase, _ forwarded: TerminalGridSize?
    ) -> Void)?
    nonisolated private let resizeSequence = TerminalResizeSequence()
    private var pendingResizeReports: [UInt64: InMemoryTerminalViewport] = [:]
    private var lastProcessedResizeSequence: UInt64 = 0
    private var discardsResizeReportsThrough: UInt64 = 0
    private var defersSizeReports = false
    private var deferredSize: (columns: Int, rows: Int)?
    private var finishesSizeReportDeferralThrough: UInt64?
    private var suppressesDuplicateSize: (columns: Int, rows: Int)?
    private var lastNotifiedGridReportPhase = TerminalGridReportPhase.live

    /// Derived from the deferral bookkeeping rather than tracked alongside it,
    /// so the phase callers observe cannot drift from the one the reports obey.
    var gridReportPhase: TerminalGridReportPhase {
        guard defersSizeReports else { return .live }
        return finishesSizeReportDeferralThrough == nil ? .deferring : .flushing
    }

    init(
        onSizeChanged: ((Int, Int) -> Void)?,
        onViewportTextChanged: ((String) -> Void)?,
        onSend: ((Data) -> Void)?,
        onScroll: ((Data, Int) -> Void)?,
        onPaste: ((String, Bool) -> Void)?
    ) {
        self.onSizeChanged = onSizeChanged
        self.onViewportTextChanged = onViewportTextChanged
        self.onSend = onSend
        self.onScroll = onScroll
        self.onPaste = onPaste
    }

    nonisolated func send(_ data: Data) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                onReliableInput?()
                onSend?(data)
            }
            return
        }
        Task { @MainActor [weak self] in
            self?.onReliableInput?()
            self?.onSend?(data)
        }
    }

    func scroll(_ sequence: Data, rows: Int) {
        onScroll?(sequence, rows)
    }

    nonisolated func resize(_ viewport: InMemoryTerminalViewport) {
        let sequence = resizeSequence.next()
        Task { @MainActor [weak self] in
            self?.receiveResize(viewport, sequence: sequence)
        }
    }

    func beginSizeReportDeferral() {
        // A Ghostty resize may already have left its callback thread while its
        // main-actor delivery is still queued. It describes the layout before
        // this freeze and must not become the deferred result merely because
        // its Task happens to run after the handoff begins.
        discardsResizeReportsThrough = max(
            discardsResizeReportsThrough, resizeSequence.current())
        defersSizeReports = true
        deferredSize = nil
        finishesSizeReportDeferralThrough = nil
        suppressesDuplicateSize = nil
        notifyGridReportPhase()
    }

    func finishSizeReportDeferral() {
        guard defersSizeReports else { return }
        // `resize` crosses onto the main actor asynchronously. Keep the freeze
        // in force until every callback that had already left Ghostty when the
        // thaw was requested has been consumed in sequence.
        finishesSizeReportDeferralThrough = resizeSequence.current()
        notifyGridReportPhase()
        completeSizeReportDeferralIfReady()
    }

    func provideAuthoritativeDeferredSize(columns: Int, rows: Int) {
        guard defersSizeReports else { return }
        deferredSize = (columns, rows)
    }

    /// Tells the Host a grid it may have missed: a cancelled freeze discards
    /// the grid it held, and Ghostty reports again only when the grid
    /// changes. Held like any other report while a freeze is in force; the
    /// engine's matching callback, if still in flight, is consumed once.
    func reportSettledSize(columns: Int, rows: Int) {
        guard !defersSizeReports else {
            deferredSize = (columns, rows)
            return
        }
        onSizeChanged?(columns, rows)
        suppressesDuplicateSize = (columns, rows)
    }

    func cancelSizeReportDeferral() {
        discardsResizeReportsThrough = max(
            discardsResizeReportsThrough, resizeSequence.current())
        defersSizeReports = false
        deferredSize = nil
        finishesSizeReportDeferralThrough = nil
        suppressesDuplicateSize = nil
        notifyGridReportPhase()
    }

    private func receiveResize(
        _ viewport: InMemoryTerminalViewport,
        sequence: UInt64
    ) {
        onEngineResize?()
        pendingResizeReports[sequence] = viewport

        while let viewport = pendingResizeReports.removeValue(
            forKey: lastProcessedResizeSequence &+ 1)
        {
            lastProcessedResizeSequence &+= 1
            if lastProcessedResizeSequence > discardsResizeReportsThrough {
                let size = (columns: Int(viewport.columns), rows: Int(viewport.rows))
                if isSizeReportCurrent?(size.columns, size.rows) != false {
                    onViewport?(viewport)
                    if defersSizeReports {
                        deferredSize = size
                    } else {
                        deliverSize(size)
                    }
                }
            }
            completeSizeReportDeferralIfReady()
        }
    }

    private func completeSizeReportDeferralIfReady() {
        guard let finishSequence = finishesSizeReportDeferralThrough,
              lastProcessedResizeSequence >= finishSequence
        else { return }
        finishesSizeReportDeferralThrough = nil
        defersSizeReports = false
        // The Host hears the settled grid first, and the phase says `.live`
        // only once it has: an observer woken by the thaw must find the
        // report already delivered, not on its way.
        let forwarded = forwardDeferredSize()
        notifyGridReportPhase(forwarded: forwarded)
    }

    /// Hands the Host the one grid the freeze settled on and returns it, or
    /// returns `nil` when the freeze never learned a grid to forward — the
    /// next ordinary report speaks for it then.
    private func forwardDeferredSize() -> TerminalGridSize? {
        guard let deferredSize else { return nil }
        self.deferredSize = nil
        guard let onSizeChanged else { return nil }
        onSizeChanged(deferredSize.columns, deferredSize.rows)
        // The surface delegate supplied the settled grid synchronously. The
        // equivalent engine callback can still be in Ghostty's IO pipeline;
        // consume that one duplicate when it arrives. A different current
        // grid clears the token and is delivered normally.
        suppressesDuplicateSize = deferredSize
        return TerminalGridSize(
            columns: deferredSize.columns, rows: deferredSize.rows)
    }

    private func notifyGridReportPhase(forwarded: TerminalGridSize? = nil) {
        let phase = gridReportPhase
        guard phase != lastNotifiedGridReportPhase else { return }
        lastNotifiedGridReportPhase = phase
        onGridReportPhaseChanged?(phase, forwarded)
    }

    private func deliverSize(_ size: (columns: Int, rows: Int)) {
        if let suppressedSize = suppressesDuplicateSize {
            suppressesDuplicateSize = nil
            if suppressedSize.columns == size.columns,
               suppressedSize.rows == size.rows
            {
                return
            }
        }
        onSizeChanged?(size.columns, size.rows)
    }

    func paste(_ text: String, bracketed: Bool) {
        onPaste?(text, bracketed)
    }

    func viewportTextDidChange(_ text: String) {
        onViewportTextChanged?(text)
    }
}

private final class TerminalInputTextPosition: UITextPosition {
    let index: Int

    init(index: Int) {
        self.index = index
        super.init()
    }
}

private final class TerminalInputTextRange: UITextRange {
    private let startPosition: TerminalInputTextPosition
    private let endPosition: TerminalInputTextPosition

    override var start: UITextPosition { startPosition }
    override var end: UITextPosition { endPosition }
    override var isEmpty: Bool { startPosition.index == endPosition.index }
    var location: Int { startPosition.index }
    var length: Int { endPosition.index - startPosition.index }

    init(location: Int, length: Int) {
        startPosition = TerminalInputTextPosition(index: location)
        endPosition = TerminalInputTextPosition(index: location + length)
        super.init()
    }
}

/// Where ``HeelerTerminalView`` sends one hardware key press.
enum HardwarePressRoute: Equatable {
    /// ⌘+ / ⌘−: the view steps the terminal zoom and swallows the press.
    case zoom(Float)
    /// Any other ⌘ chord: past Ghostty, up the responder chain to the scene's
    /// key commands.
    case sceneCommand
    /// Everything else: Ghostty, as before.
    case terminal
}

/// Identity of a physical key plus the modifiers that were actually held.
/// `pressesBegan` maps `UIPress` to this and calls
/// ``HeelerTerminalView/beginPhysicalKeyForArmedModifiers(_:token:)`` — the
/// only consume path for hardware presses.
struct ArmedModifierPhysicalKey: Equatable {
    var key: AgentQuickKey
    var physicalModifiers: TerminalKeyModifiers
}

private struct ArmedModifierEchoSuppression {
    let pressToken: ObjectIdentifier
    let expectedInsert: Character?
    let expectBackspace: Bool
}

/// A pan fed by trackpad and mouse-wheel scroll events alone. A scroll event
/// is not a touch, so it reaches a pan only through `allowedScrollTypesMask`;
/// refusing every other event keeps fingers on the touch-scroll pan.
private final class TerminalPointerScrollGestureRecognizer: UIPanGestureRecognizer {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedScrollTypesMask = .all
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func shouldReceive(_ event: UIEvent) -> Bool {
        event.type == .scroll
    }
}

/// The app-owned seam around libghostty-spm. It keeps keyboard policy and the
/// host-managed session lifecycle out of the SwiftUI screen.
final class HeelerTerminalView: UITerminalView, TerminalByteSink {
    private let callbackBridge: TerminalSessionCallbackBridge
    private let terminalController: TerminalController
    private let clipboard: TerminalClipboard
    let terminalSession: InMemoryTerminalSession
    private(set) var appliedTheme: TerminalTheme
    private(set) var appliedFontSize: Float
    private(set) var appliedFontFamily: String?
    var onFontSizeChanged: ((Float) -> Void)?
    var onOpenLink: ((URL) -> Void)?
    /// Set while ``webLink(at:)`` is asking Ghostty which link occupies the requested cell.
    private var isProbingLink = false
    private(set) var linkGestureOwner = 0
    private var probedLink: String?
    /// The cell's size in device pixels changed.
    var onCellPixelsChange: ((_ width: Int, _ height: Int) -> Void)? {
        didSet { reportCellPixels() }
    }
    private var cellPixels: (width: Int, height: Int)?
    /// Raises the keyboard once this surface reaches a window. An Agent switch
    /// rebuilds the whole terminal, and the user who tapped a switcher chip
    /// was mid-conversation — dropping the keyboard would hide the switcher
    /// along with it.
    var raisesKeyboardWhenReady = false
    /// Notifies ``TerminalKeyboardControl`` when first-responder intent changes.
    var onFirstResponderChange: (() -> Void)?
    /// One-shot ⌃/⌥/⇧ from the app-owned key surfaces. Physical presses and
    /// `insertText` consult this so an armed modifier applies to the next
    /// hardware key; empty means Ghostty owns the event unchanged.
    weak var keyboardControl: TerminalKeyboardControl?
    /// Notifies ``TerminalScrollControl`` when DECSET alternate-screen state
    /// flips. `refs #268`.
    var onAlternateScreenChange: (() -> Void)?
    /// Notifies ``TerminalScrollControl`` that a touch (drag or momentum)
    /// scrolled by at least one row, and in which direction. Programmatic
    /// steps through ``scrollRows(towardOlderContent:rows:)`` do not fire it.
    var onTouchScroll: ((_ towardOlderContent: Bool) -> Void)?
    /// Completes the app-owned inset freeze for a responder handoff after the
    /// terminal's own keyboard frame has settled.
    var onKeyboardHandoffEnded: ((UUID, TerminalKeyboardHandoffOutcome) -> Void)?
    private var activeKeyboardHandoffID: UUID?
    /// How many times the input views have been rebuilt. Nothing else observes
    /// the rebuild that republishes the keyboard's settled frame after a
    /// handoff, and a lost rebuild costs the terminal a toolbar's worth of
    /// height without a crash to show for it.
    private(set) var inputViewRebuildCount = 0
    private static var sharedTerminalController: TerminalController?
    private static let outputBacklogHighWater = 256 * 1_024
    private static let outputBacklogLowWater = 64 * 1_024
    private static let viewportSnapshotIdleDelay: Duration = .milliseconds(300)
    private static let viewportSnapshotJumpDelay: Duration = .milliseconds(50)
    private static let pinchZoomApplyInterval: CFTimeInterval = 0.1
    private static let boundsResizeSettleDelay: TimeInterval = 0.1
    private static let maximumTextInputUTF16Length = 256

    private static func sharedController(
        theme: TerminalTheme,
        fontSize: Float,
        fontFamily: String?
    ) -> TerminalController {
        let configuration = terminalConfiguration(size: fontSize, family: fontFamily)
        if let existing = sharedTerminalController {
            if existing.theme != theme {
                _ = existing.setTheme(theme)
            }
            if existing.terminalConfiguration != configuration {
                _ = existing.setTerminalConfiguration(configuration)
            }
            return existing
        }
        let created = TerminalController(
            theme: theme,
            terminalConfiguration: configuration)
        sharedTerminalController = created
        return created
    }

    private var zoomBaseFontSize: Float?
    private var pinchZoomPendingFontSize: Float?
    private var pinchZoomLastApplyTime: CFTimeInterval = 0
    private var pinchZoomThrottleTask: Task<Void, Never>?
    private var pinchZoomOwnsSizeDeferral = false
    private var terminalInputView: UIView?
    /// The modes of the stream this surface shows: the feed's once one attaches
    /// it, and until then its own.
    private var modeSource = TerminalModeSource()
    private var modeTracker: TerminalModeTracker { modeSource.tracker }
    private var lastInputWindowSize: CGSize?
    private var defersLayoutForKeyboardTransition = false
    /// What ends the current freeze. A dismissal waits for `keyboardDidHide`;
    /// an inherited keyboard never leaves, so its settled signal is the frame
    /// change instead.
    private var keyboardTransitionEndsOnFrameChange = false
    /// An inherited keyboard first publishes the frame that still includes
    /// both responders' accessories. Rebuilding the input views publishes the
    /// destination-only frame; the handoff cannot settle before that second
    /// owned frame arrives.
    private var didReloadInputViewsForKeyboardHandoff = false
    /// The first owned keyboard frame can arrive synchronously from
    /// `becomeFirstResponder()`. Defer rebuilding until the responder-handoff
    /// owner has accepted the request, and coalesce any duplicate first
    /// frames that arrive in the meantime.
    private var keyboardHandoffReloadIsScheduled = false
    private var keyboardTransitionCycleID: UUID?
    private var keyboardTransitionFallbackTask: Task<Void, Never>?
    /// Test seam for process-wide keyboard notification ownership. Production
    /// reads the window-local layout guide directly.
    var keyboardLayoutFrameProvider: ((UIWindow) -> CGRect)?
    /// How long an unsettled handoff may keep the grid frozen before the
    /// freeze force-ends anyway — a leash for production, where the settle
    /// signal can fail to arrive. The Agent's keyboard inset guards an
    /// accepted handoff for longer than this, read when the terminal
    /// accepts; see `TerminalKeyboardInset.acceptResponderHandoff`.
    nonisolated static let keyboardTransitionFallbackDelay = Duration.milliseconds(500)
    /// Waits out ``keyboardTransitionFallbackDelay``. Tests pass a
    /// `ManualClock` sleeper so a loaded runner cannot end a handoff out
    /// from under them (#225), and a test that wants the leash passes it.
    var keyboardTransitionSleep: @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }
    private var keyboardGridReportTask: Task<Void, Never>?
    /// How long Ghostty gets to answer a settled layout before its grid is
    /// forwarded to the Host — long enough to coalesce one layout pass's
    /// several viewport reports into the final one.
    private static let gridSettleDelay: TimeInterval = 0.05
    /// How long the window must keep one size before its grid is forwarded.
    /// Longer than `gridSettleDelay`: a Stage Manager live resize pauses
    /// between drag samples, and every intermediate grid the Host hears is a
    /// full TUI redraw.
    private static let windowResizeSettleDelay: TimeInterval = 0.15
    private var windowResizeTracker = TerminalWindowResizeTracker()
    private var lastLayoutBoundsSize: CGSize?
    private var isFinishingKeyboardTransitionLayout = false
    private var surfaceScaleSettle = TerminalSurfaceScaleSettle()
    private var surfaceScaleSettleTask: Task<Void, Never>?
    private var windowResizeGridIsPending = false
    private var responderGate = TerminalKeyboardResponderGate()
    var wantsKeyboard: Bool { responderGate.userWantsKeyboard }
    private var viewportSnapshotTask: Task<Void, Never>?
    private var viewportSnapshotDeadline: ContinuousClock.Instant?
    private var hasPendingViewportSnapshot = false
    private var isViewportSnapshotHighFrequency = false
    private var lastReportedViewportText: String?
    private var forcesNextViewportReport = false
    private(set) var isLocalInputEnabled = true
    private var isRemoteScrollEnabled = true
    private var textInputStyle = TerminalTextInputStyle.terminal
    private var defaultLeadingAssistantGroups: [UIBarButtonItemGroup]?
    private var defaultTrailingAssistantGroups: [UIBarButtonItemGroup]?
    private var textInputStorage = ""
    private var textInputSelection = NSRange(location: 0, length: 0)
    private var koreanResyllabification = HangulInput.ResyllabificationTransaction()
    private var terminalGridSize = (columns: 80, rows: 24)
    private var hasTerminalGridMetrics = false
    private var terminalCellSize = CGSize(width: 8, height: 16)
    private var touchScrollAccumulator = TerminalTouchScrollAccumulator()
    private nonisolated(unsafe) var touchScrollMomentumDisplayLink: CADisplayLink?
    private var touchScrollMomentumVelocityY: CGFloat = 0
    private var touchScrollMomentumTimestamp: CFTimeInterval = 0
    /// Where the pointer sat when its scroll began.
    private var pointerScrollLocation: CGPoint?
    /// Presses whose began event was rewritten through armed modifiers, so
    /// Ghostty must not also see their ended/cancelled counterparts.
    private var pressesConsumedByArmedModifiers: Set<ObjectIdentifier> = []
    /// ⌘ presses sent past Ghostty to the scene's key commands. Their
    /// releases follow the same path, so Ghostty never sees a release for a
    /// press it never received.
    private var pressesRoutedToSceneCommands: Set<ObjectIdentifier> = []
    /// Echo de-dup for the originating consumed press only. Cleared on that
    /// press's ended/cancelled, or on any non-matching insert/delete.
    private var echoSuppression: ArmedModifierEchoSuppression?

    private lazy var touchScrollGesture = UIPanGestureRecognizer(
        target: self,
        action: #selector(handleHerdrTouchScrollGesture(_:)))

    private lazy var pointerScrollGesture = TerminalPointerScrollGestureRecognizer(
        target: self,
        action: #selector(handleHerdrPointerScrollGesture(_:)))

    private lazy var zoomGesture = UIPinchGestureRecognizer(
        target: self,
        action: #selector(handleHerdrZoomGesture(_:)))

    private weak var inlineSelectionPan: UIPanGestureRecognizer?
    private weak var inlineSelectionTap: UITapGestureRecognizer?
    private var lastNativePointerPosition: (point: CGPoint, modifiers: TerminalInputModifiers)?
    private var touchMenuDismissalObserver: TerminalMenuDismissalObserver?
    private var nativeTapWillReportPosition = false
    private var tapStartedWithEditMenu = false
    /// Lets the native single tap stop a fling without clicking.
    private var touchStoppedMomentum = false

    override var inputView: UIView? {
        terminalInputView
    }

    // Correction traits are pinned .no in every style: a terminal never
    // autocorrects (QuickType turns Space into accept-suggestion AND
    // send-key — double input to the PTY). The Composer's local draft does
    // autocorrect (see AgentComposerUITextView), so its candidate bar leaves
    // the keyboard at the Direct Input responder transfer; the keyboard inset
    // settles that height change. Only autocapitalization still varies with
    // the style.
    override var autocapitalizationType: UITextAutocapitalizationType {
        get { textInputStyle == .naturalLanguage ? .sentences : .none }
        set {}
    }

    override var beginningOfDocument: UITextPosition {
        guard super.markedTextRange == nil else {
            return super.beginningOfDocument
        }
        return TerminalInputTextPosition(index: 0)
    }

    override var endOfDocument: UITextPosition {
        guard super.markedTextRange == nil else {
            return super.endOfDocument
        }
        return TerminalInputTextPosition(index: textInputStorage.utf16.count)
    }

    override var selectedTextRange: UITextRange? {
        get {
            guard super.markedTextRange == nil else {
                return super.selectedTextRange
            }
            return TerminalInputTextRange(
                location: textInputSelection.location,
                length: textInputSelection.length)
        }
        set {
            guard super.markedTextRange == nil,
                  let range = newValue as? TerminalInputTextRange
            else {
                super.selectedTextRange = newValue
                return
            }
            let length = textInputStorage.utf16.count
            let location = min(max(range.location, 0), length)
            let end = min(max(range.location + range.length, location), length)
            textInputSelection = NSRange(location: location, length: end - location)
        }
    }

    override func textRange(
        from fromPosition: UITextPosition,
        to toPosition: UITextPosition
    ) -> UITextRange? {
        guard super.markedTextRange == nil,
              let from = fromPosition as? TerminalInputTextPosition,
              let to = toPosition as? TerminalInputTextPosition
        else {
            return super.textRange(from: fromPosition, to: toPosition)
        }
        return TerminalInputTextRange(
            location: min(from.index, to.index),
            length: abs(to.index - from.index))
    }

    override func position(
        from position: UITextPosition,
        offset: Int
    ) -> UITextPosition? {
        guard super.markedTextRange == nil,
              let position = position as? TerminalInputTextPosition
        else {
            return super.position(from: position, offset: offset)
        }
        let index = position.index + offset
        guard index >= 0, index <= textInputStorage.utf16.count else { return nil }
        return TerminalInputTextPosition(index: index)
    }

    override func position(
        from position: UITextPosition,
        in direction: UITextLayoutDirection,
        offset: Int
    ) -> UITextPosition? {
        guard position is TerminalInputTextPosition else {
            return super.position(from: position, in: direction, offset: offset)
        }
        return self.position(from: position, offset: offset)
    }

    override func compare(
        _ position: UITextPosition,
        to other: UITextPosition
    ) -> ComparisonResult {
        guard let lhs = position as? TerminalInputTextPosition,
              let rhs = other as? TerminalInputTextPosition
        else {
            return super.compare(position, to: other)
        }
        if lhs.index < rhs.index { return .orderedAscending }
        if lhs.index > rhs.index { return .orderedDescending }
        return .orderedSame
    }

    override func offset(
        from: UITextPosition,
        to toPosition: UITextPosition
    ) -> Int {
        guard let from = from as? TerminalInputTextPosition,
              let to = toPosition as? TerminalInputTextPosition
        else {
            return super.offset(from: from, to: toPosition)
        }
        return to.index - from.index
    }

    override func text(in range: UITextRange) -> String? {
        guard super.markedTextRange == nil,
              let range = range as? TerminalInputTextRange
        else {
            return super.text(in: range)
        }
        let text = textInputStorage as NSString
        guard range.location >= 0, range.length >= 0,
              range.location + range.length <= text.length
        else { return nil }
        return text.substring(
            with: NSRange(location: range.location, length: range.length))
    }

    /// Nothing rides the keyboard any more: the input row lives in the app
    /// (see `ShellTerminalView`), where a keyboard-mode switch cannot tear it
    /// down, and where UIKit's candidate-row teardown cannot move it.
    override var inputAccessoryView: UIView? {
        nil
    }

    /// Only a tap on the input row raises the keyboard, so the surface refuses
    /// first responder until asked. The gate tracks the *user's* intent, and
    /// that intent survives a UIKit-initiated resign on purpose: backgrounding
    /// the app or presenting a sheet resigns the first responder, and UIKit
    /// restores it afterwards by asking again. Refusing there would leave the
    /// accessory bar on screen with no keyboard behind it and no way to type.
    /// `dismissKeyboard()` is what clears the intent.
    ///
    /// The gate also refuses mid-touch requests: Ghostty's `touchesBegan`
    /// calls `becomeFirstResponder()` on every body touch, which with the
    /// intent armed would raise the keyboard from taps the input-row policy
    /// never approved.
    override var canBecomeFirstResponder: Bool {
        isLocalInputEnabled && responderGate.mayBecomeFirstResponder
    }

    /// UIKit skips the `canBecomeFirstResponder` check when the view already
    /// *is* first responder — and a short backgrounding leaves exactly that
    /// state behind: the keyboard hides but the first responder survives.
    /// Ghostty's `touchesBegan` re-assert would then re-present the keyboard
    /// from any body tap, so the gate has to be applied here as well.
    @discardableResult
    override func becomeFirstResponder() -> Bool {
        if isFirstResponder, !responderGate.mayBecomeFirstResponder {
            return true
        }
        let accepted = super.becomeFirstResponder()
        onFirstResponderChange?()
        return accepted
    }

    /// Ghostty's `touchesEnded` dismisses the keyboard after any body tap or
    /// scroll. The accessory's dismiss button is this app's only intended
    /// dismissal, so a resign arriving mid-touch is Ghostty's and is refused;
    /// UIKit's resigns (sheets, backgrounding) arrive outside touch sequences
    /// and pass.
    @discardableResult
    override func resignFirstResponder() -> Bool {
        guard responderGate.mayResignFirstResponder else { return false }
        let resigned = super.resignFirstResponder()
        if resigned {
            onFirstResponderChange?()
        }
        return resigned
    }

    init(
        frame: CGRect,
        onSizeChanged: ((Int, Int) -> Void)?,
        onViewportTextChanged: ((String) -> Void)?,
        onSend: ((Data) -> Void)?,
        onScroll: ((Data, Int) -> Void)?,
        onPaste: ((String, Bool) -> Void)?,
        theme: TerminalTheme,
        fontSize: Float,
        fontFamily: String?,
        clipboard: TerminalClipboard,
        terminalController: TerminalController? = nil
    ) {
        self.clipboard = clipboard
        let callbackBridge = TerminalSessionCallbackBridge(
            onSizeChanged: onSizeChanged,
            onViewportTextChanged: onViewportTextChanged,
            onSend: onSend,
            onScroll: onScroll,
            onPaste: onPaste)
        self.callbackBridge = callbackBridge
        terminalSession = InMemoryTerminalSession(
            write: { [weak callbackBridge] data in
                callbackBridge?.send(data)
            },
            resize: { [weak callbackBridge] viewport in
                callbackBridge?.resize(viewport)
            },
            suppressesPixelOnlyResizes: true)
        let clampedFontSize = TerminalZoomSettings.clamped(fontSize)
        self.terminalController = terminalController ?? Self.sharedController(
            theme: theme,
            fontSize: clampedFontSize,
            fontFamily: fontFamily)
        appliedTheme = theme
        appliedFontSize = clampedFontSize
        appliedFontFamily = fontFamily
        super.init(frame: frame)
        isOpaque = true
        updateOpaqueBackgroundColor()
        delegate = self
        pasteConfiguration = UIPasteConfiguration(forAccepting: String.self)
        inputAccessoryItems = []
        configuration = TerminalSurfaceOptions(backend: .inMemory(terminalSession))
        controller = self.terminalController
        callbackBridge.isSizeReportCurrent = { [weak self] columns, rows in
            guard let self, hasTerminalGridMetrics else { return true }
            return terminalGridSize.columns == columns && terminalGridSize.rows == rows
        }
        callbackBridge.onReliableInput = { [weak self] in
            self?.reliableInputDidBegin()
        }
        callbackBridge.onEngineResize = { [weak self] in
            self?.scheduleViewportSnapshot()
        }
        observeModeSource()
        installTouchScrolling()
        installZoom()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.updateOpaqueBackgroundColor()
        }
        installLinkTap()
    }

    /// Asks Ghostty which link occupies the cell without reporting the
    /// synthetic mouse motion to the remote application.
    func webLink(at point: CGPoint, isPointer: Bool = false) -> String? {
        guard hasTerminalGridMetrics else { return nil }
        let grid = gridPointMapper
        let textArea = CGRect(origin: grid.gridOrigin, size: CGSize(
            width: grid.cellSize.width * CGFloat(grid.columns),
            height: grid.cellSize.height * CGFloat(grid.rows)))
        guard textArea.contains(point) else { return nil }

        // Terminal configuration starts with reporting enabled. The binding
        // flips only this surface's reporting switch, synchronously. The
        // remote application's DEC modes stay in effect and determine which
        // modifiers Ghostty expects for link lookup.
        let reporting = "toggle_mouse_reporting"
        guard performBindingAction(reporting) else { return nil }
        defer { performBindingAction(reporting) }

        let modifiers: TerminalInputModifiers = isMouseCaptured ? [.shift, .super_] : .super_
        // Leaving the grid clears Ghostty's cached link cell before lookup.
        sendMousePos(x: -1, y: -1)
        probedLink = nil
        isProbingLink = true
        sendMousePos(x: Double(point.x), y: Double(point.y), modifiers: modifiers)
        isProbingLink = false
        let found = probedLink.flatMap { TerminalLinkPolicy.url(for: $0) == nil ? nil : $0 }
        probedLink = nil
        // Restore native pointer state while reporting is still suspended.
        // The indirect pan handler can send its press before processing
        // motion or replaying delayed touches. Never leave it at (-1, -1).
        let restorePoint: CGPoint
        if isPointer && (found != nil || lastNativePointerPosition == nil) {
            restorePoint = point
        } else {
            restorePoint = lastNativePointerPosition?.point ?? CGPoint(x: -1, y: -1)
        }
        let restoreModifiers = lastNativePointerPosition?.modifiers ?? []
        sendMousePos(x: -1, y: -1)
        sendMousePos(x: Double(restorePoint.x), y: Double(restorePoint.y), modifiers: restoreModifiers)
        return found
    }

    private func installLinkTap() {
        let tap = TerminalLinkTapRecognizer(
            isPointer: false, target: self, action: #selector(openCapturedLink(_:)))
        tap.delegate = self
        if let doubleTap = gestureRecognizers?
            .compactMap({ $0 as? UITapGestureRecognizer })
            .first(where: { $0.numberOfTapsRequired == 2 }) {
            tap.require(toFail: doubleTap)
        }
        inlineSelectionTap?.require(toFail: tap)
        inlineSelectionTap?.addTarget(self, action: #selector(noteNativeTerminalTap(_:)))
        addGestureRecognizer(tap)

        installPointerLinkGestures(reportsMouse: false)
        installPointerLinkGestures(reportsMouse: true)

        gestureRecognizers?.first(where: { $0 is UIHoverGestureRecognizer })?
            .addTarget(self, action: #selector(noteLinkPointerHover(_:)))
    }

    private func installPointerLinkGestures(reportsMouse: Bool) {
        // Captured multi-clicks win over single-link opening. UIKit drops an
        // earlier delayed press if more than one click wins, so capture every
        // click in that case and deliver its original coordinates to Ghostty.
        // Outside capture, native selection receives the real touches.
        var higherCount: UITapGestureRecognizer?
        for count in (1 ... 3).reversed() {
            let click = TerminalLinkTapRecognizer(
                isPointer: true, delaysReportedInput: reportsMouse, count: count,
                target: self, action: #selector(openCapturedLink(_:)))
            click.delegate = self
            if let higherCount { click.require(toFail: higherCount) }
            addGestureRecognizer(click)
            higherCount = click
        }
    }

    @objc private func noteLinkPointerHover(_ hover: UIHoverGestureRecognizer) {
        guard hover.state == .began || hover.state == .changed else { return }
        noteNativePointerPosition(hover.location(in: self), modifiers: hover.modifierFlags)
    }

    @objc private func noteNativeTerminalTap(_ tap: UITapGestureRecognizer) {
        guard tap.state == .ended, nativeTapWillReportPosition else { return }
        nativeTapWillReportPosition = false
        noteNativePointerPosition(tap.location(in: self), modifiers: tap.modifierFlags)
    }

    func noteNativePointerPosition(_ point: CGPoint, modifiers: UIKeyModifierFlags) {
        lastNativePointerPosition = (point, TerminalInputModifiers(from: modifiers))
    }

    func linkCandidate(at point: CGPoint, isPointer: Bool) -> String? {
        guard !hasInlineSelection, touchMenuDismissalObserver == nil,
              !isTouchScrollMomentumRunning else { return nil }
        if !isPointer, TerminalLinkPolicy.preservesFingerTap(
            localInputEnabled: isLocalInputEnabled,
            isFirstResponder: isFirstResponder,
            isOnCursorRow: TerminalKeyboardTapTarget.isOnCursorRow(
                point, caretRect: caretRect(for: endOfDocument)),
            tapAction: tapAction(at: point))
        {
            return nil
        }
        return webLink(at: point, isPointer: isPointer)
    }

    @objc private func openCapturedLink(_ gesture: TerminalLinkTapRecognizer) {
        guard gesture.state == .ended, gesture.owner == linkGestureOwner else { return }
        if gesture.numberOfTapsRequired > 1 {
            guard gesture.delaysReportedInput else { return }
            for click in gesture.completedClicks {
                forwardCapturedPointerClick(click)
            }
            return
        }
        guard let captured = gesture.captured,
              captured == linkCandidate(at: gesture.location(in: self), isPointer: gesture.isPointer),
              let url = TerminalLinkPolicy.url(for: captured) else { return }
        onOpenLink?(url)
    }

    func forwardCapturedPointerClick(_ click: TerminalPointerClick) {
        guard isMouseCaptured else { return }
        movePointerForReplay(to: click.press)
        sendMouseButton(state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT)
        for point in click.moves {
            sendMousePos(x: Double(point.x), y: Double(point.y))
        }
        sendMousePos(x: Double(click.release.x), y: Double(click.release.y))
        sendMouseButton(state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT)
        noteNativePointerPosition(click.release, modifiers: [])
    }

    private func movePointerForReplay(to point: CGPoint) {
        // Only report the original button events, not synthetic repositioning.
        let reporting = "toggle_mouse_reporting"
        guard performBindingAction(reporting) else { return }
        defer { performBindingAction(reporting) }
        sendMousePos(x: Double(point.x), y: Double(point.y))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func updateCallbacks(
        onSizeChanged: ((Int, Int) -> Void)?,
        onViewportTextChanged: ((String) -> Void)?,
        onSend: ((Data) -> Void)?,
        onScroll: ((Data, Int) -> Void)?,
        onPaste: ((String, Bool) -> Void)?
    ) {
        callbackBridge.onSizeChanged = onSizeChanged
        callbackBridge.onViewportTextChanged = onViewportTextChanged
        callbackBridge.onSend = onSend
        callbackBridge.onScroll = onScroll
        callbackBridge.onPaste = onPaste
    }

    @discardableResult
    func applyTheme(_ theme: TerminalTheme) -> Bool {
        guard theme != appliedTheme else { return false }
        if terminalController.theme != theme {
            guard terminalController.setTheme(theme) else { return false }
        }
        appliedTheme = theme
        updateOpaqueBackgroundColor()
        return true
    }

    @discardableResult
    func applyFontSize(_ fontSize: Float) -> Bool {
        let clamped = TerminalZoomSettings.clamped(fontSize)
        guard clamped != appliedFontSize else { return false }
        let nextConfiguration = Self.terminalConfiguration(size: clamped, family: appliedFontFamily)
        if terminalController.terminalConfiguration != nextConfiguration {
            guard terminalController.setTerminalConfiguration(nextConfiguration) else { return false }
        }
        appliedFontSize = clamped
        return true
    }

    @discardableResult
    func applyFontFamily(_ family: String?) -> Bool {
        guard family != appliedFontFamily else { return false }
        let nextConfiguration = Self.terminalConfiguration(size: appliedFontSize, family: family)
        if terminalController.terminalConfiguration != nextConfiguration {
            guard terminalController.setTerminalConfiguration(nextConfiguration) else { return false }
        }
        appliedFontFamily = family
        return true
    }

    private func updateOpaqueBackgroundColor() {
        let color = terminalController.backgroundColor
        backgroundColor = UIColor(
            red: CGFloat(color.red) / 255,
            green: CGFloat(color.green) / 255,
            blue: CGFloat(color.blue) / 255,
            alpha: 1)
    }

    /// ghostty treats `font-family` as a set that repeated values append to,
    /// so switching fonts has to clear it with an empty value first or the
    /// old family stays in the fallback chain ahead of the new one.
    private static func terminalConfiguration(size: Float, family: String?) -> TerminalConfiguration {
        // These surfaces forward keys to a remote application. Host shortcuts
        // (paste, zoom, selection) are handled by UIKit/Heeler, so Ghostty's
        // desktop bindings must not intercept the shared keyboard's chords.
        var configuration = TerminalConfiguration()
            .custom("keybind", "clear")
            .custom("mouse-reporting", "true")
            .fontSize(size)
            .fontFamily("")
        if let family {
            configuration = configuration.fontFamily(family)
        }
        return configuration
    }

    /// Applies a zoom the user performed on this terminal and reports it, so
    /// the global setting follows the gesture instead of fighting it.
    private func zoom(to fontSize: Float) {
        guard applyFontSize(fontSize) else { return }
        onFontSizeChanged?(appliedFontSize)
    }

    /// Output handed straight to the surface, as tests do: it counts toward the
    /// surface's modes on its way in. A feed uses ``receiveTracked(_:)``.
    func receive(_ data: Data) {
        modeSource.receive(data)
        receiveTracked(data)
    }

    func receiveTracked(_ data: Data) {
        terminalSession.receive(data)
        scheduleViewportSnapshot()
    }

    private final class BacklogStateRelay: Sendable {
        private struct State {
            var generation: UInt64 = 0
            var isBacklogged = false
            var handler: (@MainActor @Sendable (Bool) -> Void)?
        }

        private let state = Mutex(State())

        deinit {
            let handler = state.withLock { current -> (@MainActor @Sendable (Bool) -> Void)? in
                guard current.isBacklogged, let handler = current.handler else { return nil }
                current.isBacklogged = false
                current.handler = nil
                current.generation &+= 1
                return handler
            }
            if let handler {
                Task { @MainActor in
                    handler(false)
                }
            }
        }

        func install(_ handler: (@MainActor @Sendable (Bool) -> Void)?) {
            state.withLock { current in
                current.generation &+= 1
                current.isBacklogged = false
                current.handler = handler
            }
        }

        func record(_ isBacklogged: Bool) -> (generation: UInt64, handler: (@MainActor @Sendable (Bool) -> Void))? {
            state.withLock { current in
                guard let handler = current.handler else { return nil }
                current.generation &+= 1
                current.isBacklogged = isBacklogged
                return (current.generation, handler)
            }
        }

        func latest(ifStill generation: UInt64) -> Bool? {
            state.withLock { current in
                guard current.generation == generation, current.handler != nil else { return nil }
                return current.isBacklogged
            }
        }
    }

    private let backlogRelay = BacklogStateRelay()

    func setBacklogHandler(_ handler: (@MainActor @Sendable (Bool) -> Void)?) {
        backlogRelay.install(handler)
        guard handler != nil else {
            terminalSession.setOutputBacklogHandler(
                highWater: Self.outputBacklogHighWater,
                lowWater: Self.outputBacklogLowWater,
                nil)
            return
        }
        let relay = backlogRelay
        terminalSession.setOutputBacklogHandler(
            highWater: Self.outputBacklogHighWater,
            lowWater: Self.outputBacklogLowWater
        ) { isBacklogged in
            guard let delivery = relay.record(isBacklogged) else { return }
            Task { @MainActor in
                guard let latest = relay.latest(ifStill: delivery.generation) else { return }
                delivery.handler(latest)
            }
        }
    }

    func setViewportSnapshotHighFrequency(_ enabled: Bool) {
        guard isViewportSnapshotHighFrequency != enabled else { return }
        isViewportSnapshotHighFrequency = enabled
        if enabled, viewportSnapshotDeadline != nil {
            scheduleViewportSnapshot(after: Self.viewportSnapshotJumpDelay)
        }
    }

    /// A remounted surface takes over modes already set, which its
    /// ``onAlternateScreenChange`` listener has not read yet.
    func adoptModes(_ modes: TerminalModeSource) {
        guard modes !== modeSource else { return }
        modeSource.onScrollModesChange = nil
        modeSource = modes
        observeModeSource()
        onAlternateScreenChange?()
    }

    private func observeModeSource() {
        modeSource.onScrollModesChange = { [weak self] in
            self?.onAlternateScreenChange?()
        }
    }

    /// Whether the remote application currently has the alternate screen
    /// active (DECSET 47 / 1047 / 1049). Read by ``TerminalScrollControl``.
    var isAlternateScreen: Bool { modeTracker.isAlternateScreen }

    /// Whether the remote application asked for mouse reporting. Only then can
    /// a scroll step reach its own history: without it, `applyScroll` falls
    /// back to cursor keys, which a non-TUI application reads as input rather
    /// than as scrolling. Read by ``TerminalScrollControl``. `refs #268`.
    var remoteTracksMouse: Bool { modeTracker.tracksMouse }

    /// Rows the grid currently shows, or nil until the surface has reported
    /// real metrics. The jump control sizes its scroll steps from this: a step
    /// larger than the viewport would move content past without it ever being
    /// rendered, and a message in that gap would be skipped. `refs #268`.
    var viewportRows: Int? {
        hasTerminalGridMetrics ? terminalGridSize.rows : nil
    }

    func reportViewportText() {
        guard callbackBridge.onViewportTextChanged != nil else { return }
        guard let text = terminalSession.readViewportText() else { return }
        forcesNextViewportReport = false
        lastReportedViewportText = text
        callbackBridge.viewportTextDidChange(text)
    }

    func reportViewportTextSoon() {
        forcesNextViewportReport = true
        scheduleViewportSnapshot(after: .zero)
    }

    func reportGridSoon() {
        Task { @MainActor [weak self] in
            guard let self, hasTerminalGridMetrics else { return }
            callbackBridge.reportSettledSize(
                columns: terminalGridSize.columns, rows: terminalGridSize.rows)
        }
    }

    deinit {
        viewportSnapshotTask?.cancel()
        pinchZoomThrottleTask?.cancel()
        touchScrollMomentumDisplayLink?.invalidate()
    }

    private func scheduleViewportSnapshot(after delay: Duration? = nil) {
        guard callbackBridge.onViewportTextChanged != nil else {
            viewportSnapshotTask?.cancel()
            viewportSnapshotTask = nil
            viewportSnapshotDeadline = nil
            hasPendingViewportSnapshot = false
            return
        }
        guard window != nil else {
            hasPendingViewportSnapshot = true
            viewportSnapshotTask?.cancel()
            viewportSnapshotTask = nil
            viewportSnapshotDeadline = nil
            return
        }
        let effectiveDelay = delay ?? (
            isViewportSnapshotHighFrequency
                ? Self.viewportSnapshotJumpDelay
                : Self.viewportSnapshotIdleDelay)
        let target = ContinuousClock.now + effectiveDelay
        if effectiveDelay == .zero {
            viewportSnapshotDeadline = target
        } else if let existing = viewportSnapshotDeadline {
            if isViewportSnapshotHighFrequency {
                viewportSnapshotDeadline = target
            } else if target > existing {
                viewportSnapshotDeadline = target
            }
        } else {
            viewportSnapshotDeadline = target
        }
        guard viewportSnapshotTask == nil else { return }
        viewportSnapshotTask = Task { @MainActor [weak self] in
            await self?.runViewportSnapshotLoop()
        }
    }

    private func runViewportSnapshotLoop() async {
        defer {
            viewportSnapshotTask = nil
            viewportSnapshotDeadline = nil
        }
        while !Task.isCancelled, let deadline = viewportSnapshotDeadline {
            let remaining = deadline - ContinuousClock.now
            if remaining > .zero {
                try? await Task.sleep(for: remaining)
                continue
            }
            viewportSnapshotDeadline = nil
            guard !Task.isCancelled else { return }
            guard window != nil else {
                hasPendingViewportSnapshot = true
                return
            }
            guard callbackBridge.onViewportTextChanged != nil else {
                hasPendingViewportSnapshot = false
                return
            }
            hasPendingViewportSnapshot = false
            let session = terminalSession
            let text = await Task.detached(priority: .utility) {
                session.readViewportText()
            }.value
            guard !Task.isCancelled else { return }
            guard window != nil else {
                hasPendingViewportSnapshot = true
                return
            }
            guard let text else { continue }
            if !forcesNextViewportReport, text == lastReportedViewportText {
                continue
            }
            forcesNextViewportReport = false
            lastReportedViewportText = text
            callbackBridge.viewportTextDidChange(text)
        }
    }

    /// Takes over the keyboard from the terminal this one replaced.
    ///
    /// The keyboard must not drop between the two: it carries the switcher, so
    /// a dip would make every switch flash the row the user is switching from.
    /// So the surface claims first responder in the same pass it reaches the
    /// window — and freezes its grid until UIKit has settled the keyboard,
    /// because Ghostty's first viewport report on a fresh surface carries a
    /// zero cell size. Measured against that half-built grid, the surface
    /// draws a band shorter than the view and leaves an unpainted strip above
    /// the toolbar.
    private func inheritKeyboard() {
        guard raisesKeyboardWhenReady, window != nil else { return }
        raisesKeyboardWhenReady = false
        // A keyboard that never left reports no did-show, only a frame change.
        beginKeyboardTransitionLayoutDeferral(endsOnFrameChange: true)
        holdingViewChainUntilNextTurn { raiseKeyboard() }
        // Only a first responder is handed the settle signal that ends this
        // freeze (see `notificationSettlesOwnKeyboard`), so a claim UIKit
        // refused leaves nothing that can end it: the grid stays frozen and
        // `layoutSubviews` stays suppressed until the wall-clock leash fires.
        // No keyboard is coming, so end it here on the same terms the leash
        // would have — thawing rather than cancelling, because the surface's
        // first grid still has to reach the Host.
        if !isFirstResponder {
            finishKeyboardTransitionLayout(handoffOutcome: .cancelled)
        }
    }

    /// Raises the keyboard, and records that the user wants it up.
    func requestKeyboard() {
        guard isLocalInputEnabled else { return }
        if activeKeyboardHandoffID == nil {
            finishKeyboardTransitionLayout(handoffOutcome: .cancelled)
        }
        raiseKeyboard()
    }

    /// Transfers an already-visible keyboard to this terminal without
    /// exposing the intermediate layouts UIKit publishes between responders.
    @discardableResult
    func requestKeyboardHandoff(id: UUID) -> Bool {
        guard isLocalInputEnabled, window != nil else { return false }
        activeKeyboardHandoffID = id
        beginKeyboardTransitionLayoutDeferral(endsOnFrameChange: true)
        raiseKeyboard()
        guard isFirstResponder else {
            cancelKeyboardTransitionLayoutDeferral()
            return false
        }
        return true
    }

    private func raiseKeyboard() {
        responderGate.beginUserDrivenChange(wantsKeyboard: true)
        defer { responderGate.endUserDrivenChange() }
        _ = becomeFirstResponder()
    }

    /// Takes the keyboard down on the user's behalf. This is the *only* way
    /// the keyboard goes away for good: a plain `resignFirstResponder()` is
    /// something UIKit does on its own (backgrounding, a sheet taking focus)
    /// and must stay recoverable.
    ///
    /// Only the first responder may release it. A surface whose keyboard
    /// another responder has already taken over is not first responder any
    /// more, yet resigning it still tears the keyboard down on iOS 27 —
    /// traced on an iPhone 17 Pro Max: a replaced Shell Terminal surface
    /// released its keyboard a turn after its replacement had claimed it,
    /// and the keyboard dropped under the new owner and rose again. The
    /// intent is still recorded, so the surface stays down if it returns.
    @discardableResult
    func dismissKeyboard() -> Bool {
        responderGate.beginUserDrivenChange(wantsKeyboard: false)
        defer { responderGate.endUserDrivenChange() }
        guard isFirstResponder else { return false }
        return resignFirstResponder()
    }

    func setLocalInputEnabled(_ isEnabled: Bool) {
        guard isLocalInputEnabled != isEnabled else { return }
        isLocalInputEnabled = isEnabled
        if !isEnabled {
            cancelKeyboardTransitionLayoutDeferral()
        }
        if !isEnabled, isFirstResponder {
            _ = dismissKeyboard()
        }
    }

    func setRemoteScrollEnabled(_ isEnabled: Bool) {
        isRemoteScrollEnabled = isEnabled
        if !canScrollCurrentScreen {
            stopTouchScrollMomentum()
            touchScrollAccumulator.reset()
        }
    }

    private var canScrollCurrentScreen: Bool {
        isRemoteScrollEnabled || (!modeTracker.isAlternateScreen && !modeTracker.tracksMouse)
    }

    /// Ends local input for a surface leaving the stage or being replaced,
    /// without resigning first responder on the spot.
    ///
    /// `TerminalSurfaceRetention` retires a surface from inside
    /// `makeUIView`, which SwiftUI runs during its attribute-graph update.
    /// Resigning there makes UIKit look for the next responder and ask the
    /// hosting view `canBecomeFirstResponder`, which re-enters the graph and
    /// aborts in AttributeGraph (crash seen live on iOS 27 while switching
    /// between an Agent and a Workspace terminal). Input is refused at once;
    /// the responder itself is released on the next run-loop turn, and only
    /// if nothing re-enabled the surface in between.
    ///
    /// `keepingKeyboard` is the surface leaving for a screen that takes the
    /// keyboard over: it must not resign at all, or the keyboard drops before
    /// the destination can claim it. Leaving the window ends its responder
    /// status regardless, and the destination's claim moves the keyboard
    /// across without a hide.
    func retireLocalInput(keepingKeyboard: Bool = false) {
        linkGestureOwner += 1
        setLocalInputEnabledWithoutResigning(false)
        guard !keepingKeyboard else { return }
        DispatchQueue.main.async { [self] in
            guard !isLocalInputEnabled else { return }
            _ = dismissKeyboard()
        }
    }

    private func setLocalInputEnabledWithoutResigning(_ isEnabled: Bool) {
        guard isLocalInputEnabled != isEnabled else { return }
        isLocalInputEnabled = isEnabled
        if !isEnabled {
            cancelKeyboardTransitionLayoutDeferral()
        }
    }

    func setTextInputStyle(_ style: TerminalTextInputStyle) {
        guard textInputStyle != style else { return }
        textInputStyle = style
        applyInputAssistantStyle()
    }

    func installInputAssistantStyle() {
        defaultLeadingAssistantGroups = inputAssistantItem.leadingBarButtonGroups
        defaultTrailingAssistantGroups = inputAssistantItem.trailingBarButtonGroups
        applyInputAssistantStyle()
    }

    private func applyInputAssistantStyle() {
        switch textInputStyle {
        case .terminal:
            inputAssistantItem.leadingBarButtonGroups = []
            inputAssistantItem.trailingBarButtonGroups = []
        case .naturalLanguage:
            inputAssistantItem.leadingBarButtonGroups = defaultLeadingAssistantGroups ?? []
            inputAssistantItem.trailingBarButtonGroups = defaultTrailingAssistantGroups ?? []
        }
    }

    func requestPaste(_ text: String?) {
        guard isLocalInputEnabled, let text else { return }
        reliableInputDidBegin()
        recordCommittedText(text)
        callbackBridge.paste(text, bracketed: usesBracketedPaste)
    }

    /// Soft-keyboard Return arrives here as `"\n"` (UIKeyInput). Direct Input
    /// and Shell treat Enter as PTY CR (`0x0D`), matching shortcut Enter and
    /// `AgentQuickKey.enter` — not LF.
    override func insertText(_ text: String) {
        guard isLocalInputEnabled else { return }
        if consumeMatchingInsertEcho(text) {
            return
        }
        if applyArmedModifiers(toInsertedText: text) {
            return
        }
        if applyKoreanComposition(text) {
            return
        }
        if text == "\n" {
            // Ghostty sends Return as a key, which ends the line without
            // telling UIKit; the keyboard must not keep it as context.
            inputDelegate?.textWillChange(self)
            recordCommittedText(text)
            super.insertText("\r")
            inputDelegate?.textDidChange(self)
            return
        }
        commitText(text)
    }

    /// Ghostty's own `replace` inserts without removing the range. Ranges
    /// ending at the caret are erased with one Backspace per character, which
    /// is what a remote line editor understands.
    override func replace(_ range: UITextRange, withText text: String) {
        guard isLocalInputEnabled else { return }
        guard markedTextRange == nil,
              let range = range as? TerminalInputTextRange,
              range.location + range.length == textInputSelection.location
        else {
            recordCommittedText(text)
            super.replace(range, withText: text)
            return
        }
        let replaced = NSRange(location: range.location, length: range.length)
        let replacedText = (textInputStorage as NSString).substring(with: replaced)

        inputDelegate?.textWillChange(self)
        inputDelegate?.selectionWillChange(self)
        for _ in replacedText {
            super.deleteBackward()
        }
        deleteFromTextInputStorage(in: replaced)
        inputDelegate?.selectionDidChange(self)
        inputDelegate?.textDidChange(self)

        if !text.isEmpty {
            commitText(text)
        }
    }

    override func unmarkText() {
        if let markedTextRange, let committed = text(in: markedTextRange) {
            recordCommittedText(committed)
        }
        super.unmarkText()
    }

    /// Ghostty brackets the send with `textWillChange`/`textDidChange`.
    private func commitText(_ text: String) {
        recordCommittedText(text)
        super.insertText(text)
    }

    override func deleteBackward() {
        if consumeMatchingBackspaceEcho() {
            return
        }
        guard isLocalInputEnabled else { return }

        // Ghostty already synchronizes marked-text deletion with UIKit. Raw
        // terminal deletion also changes the remote document, so it must send
        // the same notifications or the software keyboard stops key repeat.
        guard markedTextRange == nil else {
            super.deleteBackward()
            return
        }

        guard let deletionRange = textInputDeletionRange() else {
            koreanResyllabification.reset()
            super.deleteBackward()
            return
        }
        trackKoreanDeletion(in: deletionRange)

        // The Korean keyboard composes by selecting the trailing syllables it
        // is rebuilding and deleting them in one call ("지ㅇ" + ㅜ → select 2,
        // delete, insert "지", "우"). The PTY holds one cell per character, so
        // it needs one Backspace per deleted character, not one per call.
        let deletedCharacters = (textInputStorage as NSString)
            .substring(with: deletionRange).count
        inputDelegate?.textWillChange(self)
        inputDelegate?.selectionWillChange(self)
        deleteFromTextInputStorage(in: deletionRange)
        for _ in 0..<max(deletedCharacters, 1) {
            super.deleteBackward()
        }
        inputDelegate?.selectionDidChange(self)
        inputDelegate?.textDidChange(self)
    }

    private func recordCommittedText(_ text: String) {
        let currentLength = textInputStorage.utf16.count
        if textInputSelection.length == 0 && textInputSelection.location == currentLength {
            textInputStorage.append(text)
        } else {
            let storage = NSMutableString(string: textInputStorage)
            storage.replaceCharacters(in: textInputSelection, with: text)
            textInputStorage = storage as String
        }

        if let lineBreak = textInputStorage.rangeOfCharacter(
            from: .newlines, options: .backwards)
        {
            textInputStorage = String(textInputStorage[lineBreak.upperBound...])
        }
        let utf16 = textInputStorage.utf16
        let utf16Count = utf16.count
        if utf16Count > Self.maximumTextInputUTF16Length {
            let dropCount = utf16Count - Self.maximumTextInputUTF16Length
            var cut = utf16.index(utf16.startIndex, offsetBy: dropCount)
            while cut < utf16.endIndex && cut.samePosition(in: textInputStorage) == nil {
                cut = utf16.index(after: cut)
            }
            let aligned = cut.samePosition(in: textInputStorage) ?? textInputStorage.endIndex
            textInputStorage = String(textInputStorage[aligned...])
        }
        textInputSelection = NSRange(
            location: textInputStorage.utf16.count,
            length: 0)
    }

    // MARK: Korean composition

    private var isKoreanTextInput: Bool {
        textInputMode?.primaryLanguage?.hasPrefix("ko") == true
    }

    private var isCaretAtEndOfTextInput: Bool {
        markedTextRange == nil
            && textInputSelection.length == 0
            && textInputSelection.location == textInputStorage.utf16.count
    }

    /// Rewrites a Korean keyboard commit the way a text view would compose it
    /// ("하" + "ㄴ" → "한", "핫" + "ㅔ" → "하세"), replacing the trailing
    /// syllable on the PTY. Returns true when the commit was handled.
    private func applyKoreanComposition(_ text: String) -> Bool {
        guard isKoreanTextInput, isCaretAtEndOfTextInput else {
            koreanResyllabification.reset()
            return false
        }

        switch koreanResyllabification.consumeInsertion(text) {
        case .prefixReinserted:
            return false
        case let .replacement(edit):
            let replaced = String(textInputStorage.suffix(edit.charactersToDelete))
            guard edit.charactersToDelete <= textInputStorage.count,
                  edit.textToInsert.hasPrefix(replaced)
            else { return false }
            replaceTrailingTextInput(edit.charactersToDelete, with: edit.textToInsert)
            return true
        case .noMatch:
            break
        }

        guard text.count == 1, let jamo = text.first,
              let previous = textInputStorage.last
        else { return false }
        if HangulInput.vowelIndexByJamo[jamo] != nil,
           let edit = HangulInput.resyllabificationEdit(base: previous, followingVowel: jamo)
        {
            replaceTrailingTextInput(edit.charactersToDelete, with: edit.textToInsert)
            return true
        }
        if let composed = HangulInput.composeCompoundVowel(base: previous, followingVowel: jamo)
            ?? HangulInput.finalIndexByJamo[jamo].flatMap({
                HangulInput.composeSyllable(base: previous, finalIndex: $0)
            })
            ?? HangulInput.composeDoubleFinal(base: previous, consonant: jamo)
        {
            replaceTrailingTextInput(1, with: String(composed))
            return true
        }
        return false
    }

    /// Records a selection delete that may open the keyboard's
    /// resyllabification sequence (delete → prefix reinsert → syllable).
    private func trackKoreanDeletion(in range: NSRange) {
        guard isKoreanTextInput, markedTextRange == nil,
              range.length > 0,
              NSMaxRange(range) == textInputStorage.utf16.count
        else {
            koreanResyllabification.reset()
            return
        }
        koreanResyllabification.begin(
            deletedText: (textInputStorage as NSString).substring(with: range))
    }

    /// Deletes `count` trailing characters (one Backspace each) and sends
    /// `text` in their place, keeping the document in step with the PTY.
    private func replaceTrailingTextInput(_ count: Int, with text: String) {
        inputDelegate?.textWillChange(self)
        inputDelegate?.selectionWillChange(self)
        for _ in 0..<count {
            guard let range = textInputDeletionRange() else { break }
            deleteFromTextInputStorage(in: range)
            super.deleteBackward()
        }
        commitText(text)
        inputDelegate?.selectionDidChange(self)
        inputDelegate?.textDidChange(self)
    }

    /// App-owned keys and snippets reach the pane past this document, so the
    /// line the keyboard knew about no longer describes what precedes the
    /// remote cursor.
    func forgetTypedLine() {
        koreanResyllabification.reset()
        guard !textInputStorage.isEmpty else { return }
        inputDelegate?.textWillChange(self)
        inputDelegate?.selectionWillChange(self)
        textInputStorage = ""
        textInputSelection = NSRange(location: 0, length: 0)
        inputDelegate?.selectionDidChange(self)
        inputDelegate?.textDidChange(self)
    }

    private func textInputDeletionRange() -> NSRange? {
        let storage = NSMutableString(string: textInputStorage)
        if textInputSelection.length > 0 {
            return textInputSelection
        }
        guard textInputSelection.location > 0 else { return nil }
        return storage.rangeOfComposedCharacterSequence(
            at: textInputSelection.location - 1)
    }

    private func deleteFromTextInputStorage(in deletionRange: NSRange) {
        let storage = NSMutableString(string: textInputStorage)
        storage.deleteCharacters(in: deletionRange)
        textInputStorage = storage as String
        textInputSelection = NSRange(location: deletionRange.location, length: 0)
    }

    override func paste(_ sender: Any?) {
        guard isLocalInputEnabled, let text = clipboard.string() else { return }
        clearPendingTouchMenu()

        // The keyboard's clipboard suggestion invokes this standard action
        // directly, bypassing Ghostty's text-input handler. Tell UIKit about
        // the external document change or the IME keeps its pre-paste context
        // and subsequent phonetic input can remain Latin marked text.
        inputDelegate?.textWillChange(self)
        requestPaste(text)
        inputDelegate?.textDidChange(self)
    }

    override func touchMenuItems(for context: TerminalTouchMenuContext) -> [UIMenuElement] {
        let items = hostPasteMenuItems(super.touchMenuItems(for: context), selecting: false)
        if !items.isEmpty, touchMenuDismissalObserver == nil, let window {
            let observer = TerminalMenuDismissalObserver(terminal: self)
            window.addGestureRecognizer(observer)
            touchMenuDismissalObserver = observer
        }
        return items
    }

    func clearPendingTouchMenu() {
        if let observer = touchMenuDismissalObserver {
            observer.view?.removeGestureRecognizer(observer)
            touchMenuDismissalObserver = nil
        }
    }

    override func touchSelectionMenuItems(
        for context: TerminalTouchSelectionMenuContext
    ) -> [UIMenuElement] {
        hostPasteMenuItems(super.touchSelectionMenuItems(for: context), selecting: true)
    }

    private func hostPasteMenuItems(
        _ items: [UIMenuElement], selecting: Bool
    ) -> [UIMenuElement] {
        // The upstream action bypasses paste(_:), including host routing and
        // the input gate, and can paste a device-local image path into SSH.
        let identifier = UIAction.Identifier("terminal.paste")
        var items = items.filter { ($0 as? UIAction)?.identifier != identifier }
        if canPerformAction(#selector(paste(_:)), withSender: nil) {
            let paste = UIAction(
                title: String(localized: "Paste"),
                image: UIImage(systemName: "doc.on.clipboard"),
                identifier: identifier
            ) { [weak self] _ in
                guard let self, self.isLocalInputEnabled else { return }
                self.dismissInlineSelection()
                self.paste(nil)
            }
            items.insert(paste, at: selecting ? 1 : 0)
        }
        return items
    }

    private func dismissInlineSelection() {
        // 2.2 has no public dismiss-selection action. This clears its overlay
        // and edit menu, then restores the native selection gestures.
        clearPendingTouchMenu()
        usesInlineTextSelection = false
        usesInlineTextSelection = true
    }

    private var hasInlineSelection: Bool {
        // In the pinned 2.2 API, only an inline range disables Select while
        // leaving Select All available. Copy also sees pointer selections,
        // which must not admit a remote click while local input is disabled.
        usesInlineTextSelection
            && super.canPerformAction(#selector(selectAll(_:)), withSender: nil)
            && !super.canPerformAction(#selector(select(_:)), withSender: nil)
    }

    override func paste(itemProviders: [NSItemProvider]) {
        guard isLocalInputEnabled else { return }
        for provider in itemProviders where provider.canLoadObject(ofClass: NSString.self) {
            provider.loadObject(ofClass: NSString.self) { [weak self] object, _ in
                guard let text = object as? String else { return }
                Task { @MainActor [weak self] in
                    self?.requestPaste(text)
                }
            }
            return
        }
    }

    override func canPaste(_ itemProviders: [NSItemProvider]) -> Bool {
        isLocalInputEnabled
            && itemProviders.contains {
                $0.canLoadObject(ofClass: NSString.self)
            }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)) {
            return isLocalInputEnabled && clipboard.hasStrings()
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func reloadInputViews() {
        inputViewRebuildCount += 1
        super.reloadInputViews()
    }

    override func layoutSubviews() {
        guard !defersLayoutForKeyboardTransition else { return }
        deferGridReportsForResize()
        super.layoutSubviews()
        reloadInputViewsAfterWindowResize()
        settleSurfaceScaleAfterResize()
    }

    private func settleSurfaceScaleAfterResize() {
        guard surfaceScaleSettle.boundsDidLayout(size: bounds.size) else { return }
        surfaceScaleSettleTask?.cancel()
        surfaceScaleSettleTask = Task { @MainActor [weak self] in
            var elapsed: TimeInterval = 0
            for delay in TerminalSurfaceScaleSettle.followUpDelays {
                try? await Task.sleep(for: .seconds(delay - elapsed))
                elapsed = delay
                guard !Task.isCancelled, let self, self.window != nil else { return }
                guard self.hasDriftedSublayerScale() else { continue }
                self.setNeedsLayout()
                self.layoutIfNeeded()
            }
        }
    }

    private func hasDriftedSublayerScale() -> Bool {
        let expectedScale = window?.screen.nativeScale ?? traitCollection.displayScale
        guard expectedScale > 0, let sublayers = layer.sublayers else { return false }
        for sublayer in sublayers where !(sublayer.delegate is UIView) {
            if abs(sublayer.contentsScale - expectedScale) > 0.001 {
                return true
            }
        }
        return false
    }

    private func deferGridReportsForResize() {
        if let windowSize = window?.bounds.size,
           windowResizeTracker.windowDidLayout(size: windowSize)
        {
            if bounds.size.width > 0, bounds.size.height > 0 {
                lastLayoutBoundsSize = bounds.size
            }
            armDeferredGridSettle(after: Self.windowResizeSettleDelay)
            return
        }
        let currentSize = bounds.size
        guard currentSize.width > 0, currentSize.height > 0 else { return }
        defer { lastLayoutBoundsSize = currentSize }
        guard !isFinishingKeyboardTransitionLayout,
              !pinchZoomOwnsSizeDeferral,
              hasTerminalGridMetrics,
              let previousSize = lastLayoutBoundsSize,
              previousSize != currentSize
        else { return }
        armDeferredGridSettle(after: Self.boundsResizeSettleDelay)
    }

    private func armDeferredGridSettle(after settleDelay: TimeInterval) {
        if callbackBridge.gridReportPhase != .deferring {
            callbackBridge.beginSizeReportDeferral()
        }
        windowResizeGridIsPending = true
        keyboardGridReportTask?.cancel()
        keyboardGridReportTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(settleDelay))
            guard !Task.isCancelled, let self else { return }
            keyboardGridReportTask = nil
            windowResizeGridIsPending = false
            if hasTerminalGridMetrics {
                callbackBridge.provideAuthoritativeDeferredSize(
                    columns: terminalGridSize.columns,
                    rows: terminalGridSize.rows)
            }
            callbackBridge.finishSizeReportDeferral()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            setSurfaceVisible(false)
            linkGestureOwner += 1
            clearPendingTouchMenu()
            lastNativePointerPosition = nil
            stopTouchScrollMomentum()
            responderGate.invalidateTouches()
            surfaceScaleSettleTask?.cancel()
            surfaceScaleSettleTask = nil
            pinchZoomThrottleTask?.cancel()
            pinchZoomThrottleTask = nil
            if viewportSnapshotDeadline != nil || viewportSnapshotTask != nil {
                hasPendingViewportSnapshot = true
            }
            viewportSnapshotTask?.cancel()
            viewportSnapshotTask = nil
            viewportSnapshotDeadline = nil
        } else {
            setSurfaceVisible(true)
            updateOpaqueBackgroundColor()
            inheritKeyboard()
            if hasPendingViewportSnapshot {
                scheduleViewportSnapshot(after: .zero)
            }
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let dismissesMenu = touchMenuDismissalObserver != nil
        clearPendingTouchMenu()
        let directTouches = Self.directTouchCount(in: touches)
        if directTouches > 0 {
            tapStartedWithEditMenu = dismissesMenu
            // The native single tap waits for double/triple taps to fail.
            // Remember the halt until that decision, even after touches end.
            touchStoppedMomentum = isTouchScrollMomentumRunning
            stopTouchScrollMomentum()
            touchScrollAccumulator.reset()
        }
        responderGate.directTouchesBegan(directTouches)
        super.touchesBegan(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Ghostty's touchesEnded is where its tap-to-dismiss resign fires, so
        // the touches stay counted until super returns.
        super.touchesEnded(touches, with: event)
        responderGate.directTouchesEnded(Self.directTouchCount(in: touches))
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        responderGate.directTouchesEnded(Self.directTouchCount(in: touches))
    }

    private static func directTouchCount(in touches: Set<UITouch>) -> Int {
        touches.count { $0.type == .direct }
    }

    override func gestureRecognizerShouldBegin(
        _ gestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer === inlineSelectionPan {
            return hasInlineSelection || inlineSelectionPan?.numberOfTouches == 2
        }
        if gestureRecognizer === touchScrollGesture {
            let velocity = touchScrollGesture.velocity(in: self)
            return !hasInlineSelection && abs(velocity.y) > abs(velocity.x)
        }
        if let tap = gestureRecognizer as? TerminalLinkTapRecognizer {
            // Recheck after the tap arbitration, with the destination bound
            // to touch-down. A redraw or a late modifier leaves it to Ghostty.
            guard TerminalLinkTapRecognizer.isUnmodified(tap.modifierFlags),
                  tap.completedClicks.count == tap.numberOfTapsRequired,
                  tap.owner == linkGestureOwner, let captured = tap.captured else { return false }
            if tap.numberOfTapsRequired > 1 {
                return !tap.delaysReportedInput || isMouseCaptured
            }
            return captured == linkCandidate(at: tap.location(in: self), isPointer: tap.isPointer)
        }
        if gestureRecognizer === inlineSelectionTap {
            nativeTapWillReportPosition = false
            defer { touchStoppedMomentum = false }
            guard !touchStoppedMomentum else { return false }
            if hasInlineSelection {
                return super.gestureRecognizerShouldBegin(gestureRecognizer)
            }
            let canClick = isLocalInputEnabled && (
                modeTracker.tracksMouse || modeTracker.isAlternateScreen
                    || keyboardActivationRegion.contains(gestureRecognizer.location(in: self)))
            guard canClick else {
                // Close a menu on an inert output row or a read-only terminal
                // without a remote click. Do not reset selection gestures:
                // UIKit asks here before the double/triple tap has failed.
                DispatchQueue.main.async { [weak self] in
                    for case let menu as UIEditMenuInteraction in self?.interactions ?? [] {
                        menu.dismissMenu()
                    }
                }
                return false
            }
            nativeTapWillReportPosition = isMouseCaptured && !tapStartedWithEditMenu
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    private func reloadInputViewsAfterWindowResize() {
        guard let windowSize = window?.bounds.size else { return }
        defer { lastInputWindowSize = windowSize }
        guard let lastInputWindowSize, lastInputWindowSize != windowSize, isFirstResponder else {
            return
        }

        DispatchQueue.main.async { [weak self] in
            guard let self, self.isFirstResponder else { return }
            UIView.performWithoutAnimation {
                self.reloadInputViews()
            }
        }
    }

    /// Ghostty synchronizes its grid and reports a PTY resize from every
    /// `layoutSubviews` pass, and a keyboard changing hands passes through
    /// several transient heights — both accessories ride the keyboard at once
    /// while it does. Each one would cost a full-screen TUI redraw, so the
    /// grid stays fixed until the keyboard has settled.
    ///
    /// Only a handoff needs this. An ordinary presentation or dismissal moves
    /// in one step, because the terminal sizes itself to the keyboard's own
    /// frame rather than through SwiftUI's two-stage avoidance — see
    /// ``TerminalKeyboardInset``.
    private func beginKeyboardTransitionLayoutDeferral(endsOnFrameChange: Bool = false) {
        keyboardGridReportTask?.cancel()
        keyboardGridReportTask = nil
        defersLayoutForKeyboardTransition = true
        keyboardTransitionEndsOnFrameChange = endsOnFrameChange
        didReloadInputViewsForKeyboardHandoff = false
        keyboardHandoffReloadIsScheduled = false
        keyboardTransitionCycleID = UUID()
        callbackBridge.beginSizeReportDeferral()
        keyboardTransitionFallbackTask?.cancel()
        let sleep = keyboardTransitionSleep
        keyboardTransitionFallbackTask = Task { @MainActor [weak self] in
            try? await sleep(Self.keyboardTransitionFallbackDelay)
            guard !Task.isCancelled else { return }
            self?.finishKeyboardTransitionLayout(handoffOutcome: .timedOut)
        }
    }

    private func scheduleGridReport(after delay: TimeInterval) {
        keyboardGridReportTask?.cancel()
        keyboardGridReportTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.keyboardGridReportTask = nil
            // This thaw forwards the authoritative grid, covering any window
            // resize the freeze had absorbed.
            self?.windowResizeGridIsPending = false
            self?.callbackBridge.finishSizeReportDeferral()
        }
    }

    /// The keyboard reached its end frame. An inherited keyboard never leaves,
    /// so this is the only settled signal it gets — there is no did-show to
    /// wait for. Show/hide notifications are process-wide and carry no scene
    /// ownership, so they cannot safely end a handoff. Whose keyboard it is,
    /// the caller answers from the end frame: only one that leaves the
    /// keyboard covering this terminal's own window may thaw the freeze
    /// (#157).
    func keyboardFrameDidSettle() {
        guard keyboardTransitionEndsOnFrameChange else { return }
        guard didReloadInputViewsForKeyboardHandoff else {
            guard !keyboardHandoffReloadIsScheduled,
                  let cycleID = keyboardTransitionCycleID
            else { return }
            keyboardHandoffReloadIsScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.keyboardTransitionCycleID == cycleID,
                      self.keyboardTransitionEndsOnFrameChange,
                      self.keyboardHandoffReloadIsScheduled
                else { return }
                // Set the phase first because UIKit may synchronously publish
                // the repopulated frame from inside reloadInputViews().
                self.keyboardHandoffReloadIsScheduled = false
                self.didReloadInputViewsForKeyboardHandoff = true
                UIView.performWithoutAnimation { self.reloadInputViews() }
            }
            return
        }
        finishKeyboardTransitionLayout(handoffOutcome: .settled)
    }

    func finishKeyboardTransitionLayout(
        handoffOutcome: TerminalKeyboardHandoffOutcome = .settled
    ) {
        guard defersLayoutForKeyboardTransition else { return }
        let inheritedTheKeyboard = keyboardTransitionEndsOnFrameChange
        let alreadyReloadedInputViews = didReloadInputViewsForKeyboardHandoff
        let settledHandoffID = activeKeyboardHandoffID
        activeKeyboardHandoffID = nil
        defersLayoutForKeyboardTransition = false
        keyboardTransitionEndsOnFrameChange = false
        didReloadInputViewsForKeyboardHandoff = false
        keyboardHandoffReloadIsScheduled = false
        keyboardTransitionCycleID = nil
        keyboardTransitionFallbackTask?.cancel()
        keyboardTransitionFallbackTask = nil
        if inheritedTheKeyboard, !alreadyReloadedInputViews {
            // Both terminals' accessories were on the keyboard while it
            // changed hands, and that is the frame the keyboard published:
            // one accessory too tall. UIKit does not publish another when the
            // outgoing one leaves, so the layout keeps reserving room for an
            // accessory that is gone. Rebuilding the input views makes it
            // publish the settled frame.
            UIView.performWithoutAnimation { reloadInputViews() }
        }
        isFinishingKeyboardTransitionLayout = true
        setNeedsLayout()
        layoutIfNeeded()
        isFinishingKeyboardTransitionLayout = false
        if hasTerminalGridMetrics {
            // A fresh surface can publish its first grid just before the
            // handoff freeze begins. The bridge correctly rejects that queued
            // pre-freeze callback, and libghostty may suppress an identical
            // post-layout callback. Seed the deferral from the surface
            // delegate's synchronous final metrics so Attach still receives
            // its initial size, without letting the stale grid escape.
            callbackBridge.provideAuthoritativeDeferredSize(
                columns: terminalGridSize.columns,
                rows: terminalGridSize.rows)
        }
        scheduleGridReport(after: Self.gridSettleDelay)
        if inheritedTheKeyboard, let settledHandoffID {
            onKeyboardHandoffEnded?(settledHandoffID, handoffOutcome)
        }
    }

    private func cancelKeyboardTransitionLayoutDeferral() {
        let cancelledHandoffID = activeKeyboardHandoffID
        activeKeyboardHandoffID = nil
        defersLayoutForKeyboardTransition = false
        keyboardTransitionEndsOnFrameChange = false
        didReloadInputViewsForKeyboardHandoff = false
        keyboardHandoffReloadIsScheduled = false
        keyboardTransitionCycleID = nil
        keyboardTransitionFallbackTask?.cancel()
        keyboardTransitionFallbackTask = nil
        keyboardGridReportTask?.cancel()
        keyboardGridReportTask = nil
        callbackBridge.cancelSizeReportDeferral()
        if windowResizeGridIsPending {
            windowResizeGridIsPending = false
            if hasTerminalGridMetrics {
                // The cancelled freeze held the grid a window resize settled
                // on. Without this the Host keeps the pre-resize PTY size
                // until the grid happens to change again.
                callbackBridge.reportSettledSize(
                    columns: terminalGridSize.columns,
                    rows: terminalGridSize.rows)
            }
        }
        if let cancelledHandoffID {
            onKeyboardHandoffEnded?(cancelledHandoffID, .cancelled)
        }
    }

    var usesApplicationCursorKeys: Bool {
        modeTracker.usesApplicationCursorKeys
    }

    var usesBracketedPaste: Bool {
        modeTracker.usesBracketedPaste
    }

    func setTerminalInputView(_ inputView: UIView?) {
        terminalInputView = inputView
    }

    var keyboardActivationRegion: CGRect {
        let caret = caretRect(for: endOfDocument)
        return TerminalKeyboardTapTarget.region(
            caretRect: caret,
            in: bounds,
            minimumHeight: modeTracker.isAlternateScreen
                ? TerminalKeyboardTapTarget.alternateScreenMinimumHeight
                : TerminalKeyboardTapTarget.minimumHeight)
    }

    /// The grid Ghostty last measured this surface against, or `nil` before
    /// the surface has reported one. This is the value a thawing freeze
    /// forwards to the Host as the settled grid.
    var measuredGrid: TerminalGridSize? {
        guard hasTerminalGridMetrics else { return nil }
        return TerminalGridSize(
            columns: terminalGridSize.columns, rows: terminalGridSize.rows)
    }

    /// Where the keyboard-transition grid freeze currently stands.
    var gridReportPhase: TerminalGridReportPhase {
        callbackBridge.gridReportPhase
    }

    /// Observes the freeze's transitions. See ``TerminalGridReportPhase``.
    var onGridReportPhaseChanged: ((
        _ phase: TerminalGridReportPhase, _ forwarded: TerminalGridSize?
    ) -> Void)? {
        get { callbackBridge.onGridReportPhaseChanged }
        set { callbackBridge.onGridReportPhaseChanged = newValue }
    }

    /// Where Ghostty's grid currently sits inside the view, rebuilt from the
    /// metrics of the last resize.
    var gridPointMapper: TerminalGridPointMapper {
        TerminalGridPointMapper(
            viewSize: bounds.size,
            cellSize: terminalCellSize,
            columns: terminalGridSize.columns,
            rows: terminalGridSize.rows,
            scale: window?.screen.nativeScale ?? traitCollection.displayScale)
    }

    /// `point` is where a trackpad or mouse pointer sits; a finger has none,
    /// so its wheel reports aim at the grid's centre.
    @discardableResult
    func scrollTouch(translationY: CGFloat, at point: CGPoint? = nil) -> Int {
        guard canScrollCurrentScreen else { return 0 }
        let rows = touchScrollAccumulator.rows(
            for: translationY,
            pointsPerRow: max(8, terminalCellSize.height))
        guard rows != 0 else { return 0 }
        applyScroll(towardOlderContent: rows > 0, rowCount: abs(rows), at: point)
        onTouchScroll?(rows > 0)
        return rows
    }

    /// One scroll step of `rowCount` lines for chrome that is not a gesture.
    /// Shares ``applyScroll(towardOlderContent:rowCount:)`` with
    /// ``scrollTouch(translationY:)`` and leaves the touch accumulator alone.
    func scrollRows(towardOlderContent: Bool, rows rowCount: Int) {
        guard rowCount > 0 else { return }
        applyScroll(towardOlderContent: towardOlderContent, rowCount: rowCount)
    }

    /// Test seam observing local Ghostty binding actions from scroll paths.
    var didPerformBindingAction: ((String) -> Void)?

    /// Remote wheel / cursor sequence when the mode tracker supplies one;
    /// otherwise local `scroll_page_lines`. Shared by touch and the jump
    /// control so they cannot drift. `refs #268`.
    private func applyScroll(towardOlderContent: Bool, rowCount: Int, at point: CGPoint? = nil) {
        if let sequence = modeTracker.remoteScrollSequence(
            towardOlderContent: towardOlderContent,
            columns: terminalGridSize.columns,
            rows: terminalGridSize.rows,
            at: point.flatMap { gridPointMapper.cell(at: $0) })
        {
            guard isRemoteScrollEnabled else { return }
            callbackBridge.scroll(sequence, rows: rowCount)
        } else {
            let localRows = towardOlderContent ? -rowCount : rowCount
            let action = "scroll_page_lines:\(localRows)"
            _ = performBindingAction(action)
            didPerformBindingAction?(action)
        }
    }

    private func installTouchScrolling() {
        let directTouch = NSNumber(value: UITouch.TouchType.direct.rawValue)
        for case let pan as UIPanGestureRecognizer in gestureRecognizers ?? [] {
            if !pan.allowedScrollTypesMask.isEmpty {
                pan.isEnabled = false
            } else if pan.allowedTouchTypes.contains(directTouch) {
                // Keep native selection extension and two-finger scrollback.
                // The delegate admits ordinary one-finger scrolling only to
                // Heeler, which preserves semantic remote TUI wheel input.
                inlineSelectionPan = pan
                touchScrollGesture.require(toFail: pan)
            }
        }
        inlineSelectionTap = gestureRecognizers?
            .compactMap { $0 as? UITapGestureRecognizer }
            .first { $0.numberOfTapsRequired == 1 && $0.allowedTouchTypes.contains(directTouch) }

        touchScrollGesture.allowedTouchTypes = [directTouch]
        touchScrollGesture.maximumNumberOfTouches = 1
        touchScrollGesture.cancelsTouchesInView = false
        touchScrollGesture.delegate = self
        addGestureRecognizer(touchScrollGesture)

        pointerScrollGesture.delegate = self
        addGestureRecognizer(pointerScrollGesture)
    }

    /// Ghostty ships its own pinch handler that mutates the surface font size
    /// behind the app's back. Zoom has to be app state to persist, so that
    /// gesture steps aside for one that routes through `onFontSizeChanged`.
    private func installZoom() {
        for case let pinch as UIPinchGestureRecognizer in gestureRecognizers ?? [] {
            pinch.isEnabled = false
        }
        addGestureRecognizer(zoomGesture)
    }

    @objc private func handleHerdrZoomGesture(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            zoomBaseFontSize = appliedFontSize
            pinchZoomPendingFontSize = nil
            pinchZoomLastApplyTime = 0
            pinchZoomThrottleTask?.cancel()
            pinchZoomThrottleTask = nil
            if callbackBridge.gridReportPhase != .deferring {
                pinchZoomOwnsSizeDeferral = true
                callbackBridge.beginSizeReportDeferral()
            } else {
                pinchZoomOwnsSizeDeferral = false
            }
        case .changed:
            guard let zoomBaseFontSize else { return }
            let raw = zoomBaseFontSize * Float(gesture.scale)
            let quantized = (raw * 2).rounded() / 2
            let clamped = TerminalZoomSettings.clamped(quantized)
            guard clamped != (pinchZoomPendingFontSize ?? appliedFontSize) else { return }
            pinchZoomPendingFontSize = clamped
            let now = CACurrentMediaTime()
            let elapsed = now - pinchZoomLastApplyTime
            if elapsed >= Self.pinchZoomApplyInterval {
                pinchZoomThrottleTask?.cancel()
                pinchZoomThrottleTask = nil
                pinchZoomLastApplyTime = now
                _ = applyFontSize(clamped)
            } else if pinchZoomThrottleTask == nil {
                let remaining = Self.pinchZoomApplyInterval - elapsed
                pinchZoomThrottleTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(remaining))
                    guard !Task.isCancelled, let self else { return }
                    self.pinchZoomThrottleTask = nil
                    guard let target = self.pinchZoomPendingFontSize else { return }
                    self.pinchZoomLastApplyTime = CACurrentMediaTime()
                    _ = self.applyFontSize(target)
                }
            }
        case .ended, .cancelled, .failed:
            pinchZoomThrottleTask?.cancel()
            pinchZoomThrottleTask = nil
            if let target = pinchZoomPendingFontSize {
                _ = applyFontSize(target)
                pinchZoomPendingFontSize = nil
            }
            if let base = zoomBaseFontSize, appliedFontSize != base {
                onFontSizeChanged?(appliedFontSize)
            }
            zoomBaseFontSize = nil
            if pinchZoomOwnsSizeDeferral {
                pinchZoomOwnsSizeDeferral = false
                armDeferredGridSettle(after: Self.gridSettleDelay)
            }
        default:
            break
        }
    }

    /// ⌘+ / ⌘- would otherwise reach Ghostty's own font-size keybinds, which
    /// leaves the global setting stale. Handle them here and swallow both the
    /// press and its release so Ghostty never sees the shortcut.
    ///
    /// Every other ⌘ chord goes up the responder chain instead of to Ghostty,
    /// whose `pressesBegan` never calls super: a text-input first responder
    /// gets key presses before the scene's key commands, so a swallowed chord
    /// would leave every app shortcut dead while the terminal is focused.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let incoming = Set(presses.map(ObjectIdentifier.init))
        if let token = echoSuppression?.pressToken, !incoming.contains(token) {
            echoSuppression = nil
        }
        var forwarded: Set<UIPress> = []
        var sceneCommands: Set<UIPress> = []
        for press in presses {
            if press.key.map({ Self.hardwarePressRoute(for: $0) }) == .sceneCommand {
                pressesRoutedToSceneCommands.insert(ObjectIdentifier(press))
                sceneCommands.insert(press)
                continue
            }
            guard let step = Self.zoomShortcutStep(for: press) else {
                if let key = press.key,
                    let physical = Self.physicalKey(
                        keyCode: key.keyCode,
                        characters: key.characters,
                        charactersIgnoringModifiers: key.charactersIgnoringModifiers,
                        modifierFlags: key.modifierFlags),
                    beginPhysicalKeyForArmedModifiers(
                        physical, token: ObjectIdentifier(press))
                {
                    pressesConsumedByArmedModifiers.insert(ObjectIdentifier(press))
                    continue
                }
                forwarded.insert(press)
                continue
            }
            zoom(to: appliedFontSize + step)
        }
        if !sceneCommands.isEmpty {
            next?.pressesBegan(sceneCommands, with: event)
        }
        guard !forwarded.isEmpty else { return }
        for press in forwarded where press.key?.keyCode == .keyboardDeleteOrBackspace
            && press.key?.modifierFlags.isDisjoint(with: [.command, .control, .alternate]) == true
        {
            deleteBackwardFromTextInputForHardwareKey()
        }
        super.pressesBegan(forwarded, with: event)
    }

    /// A hardware Backspace reaches the PTY through Ghostty's key path, not
    /// `deleteBackward`, so the document would keep the deleted character —
    /// and the Korean keyboard, which rebuilds syllables from that document,
    /// would bring it back on the next keystroke ("지원" ⌫ "안" → "원안").
    private func deleteBackwardFromTextInputForHardwareKey() {
        guard markedTextRange == nil, let range = textInputDeletionRange() else { return }
        koreanResyllabification.reset()
        inputDelegate?.textWillChange(self)
        inputDelegate?.selectionWillChange(self)
        deleteFromTextInputStorage(in: range)
        inputDelegate?.selectionDidChange(self)
        inputDelegate?.textDidChange(self)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let sceneCommands = presses.filter { forgetSceneCommandPress($0) }
        if !sceneCommands.isEmpty {
            next?.pressesEnded(sceneCommands, with: event)
        }
        let forwarded = presses.subtracting(sceneCommands).filter { press in
            let consumed = forgetConsumedArmedModifierPress(press)
            endPhysicalKeyForArmedModifiers(token: ObjectIdentifier(press))
            return Self.zoomShortcutStep(for: press) == nil && !consumed
        }
        guard !forwarded.isEmpty else { return }
        super.pressesEnded(Set(forwarded), with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // Filter only presses this feature consumed. Zoom ⌘+/⌘− cancellations
        // must reach the superclass exactly as they did before this override.
        let sceneCommands = presses.filter { forgetSceneCommandPress($0) }
        if !sceneCommands.isEmpty {
            next?.pressesCancelled(sceneCommands, with: event)
        }
        var forwarded: Set<UIPress> = []
        for press in presses.subtracting(sceneCommands) {
            let consumed = forgetConsumedArmedModifierPress(press)
            cancelPhysicalKeyForArmedModifiers(token: ObjectIdentifier(press))
            if !consumed {
                forwarded.insert(press)
            }
        }
        guard !forwarded.isEmpty else { return }
        super.pressesCancelled(Set(forwarded), with: event)
    }

    /// Applies a one-shot ⌃/⌥/⇧, unioned with modifiers the physical key
    /// already held. Returns false when nothing is armed, or when encoding
    /// the key fails, so Ghostty still receives the original event. A failed
    /// send leaves the armed set in place for a later key the encoder can
    /// represent.
    @discardableResult
    func applyArmedModifiers(
        to key: AgentQuickKey,
        physicalModifiers: TerminalKeyModifiers = []
    ) -> Bool {
        guard let keyboardControl, !keyboardControl.pendingModifiers.isEmpty else {
            return false
        }
        return keyboardControl.sendQuickKey(key, combining: physicalModifiers)
    }

    /// The only consume path `pressesBegan` uses. Tests drive the same seam
    /// with `(key identity, physical modifier flags)` because `UIPress` cannot
    /// be constructed in the suite.
    @discardableResult
    func beginPhysicalKeyForArmedModifiers(
        _ key: ArmedModifierPhysicalKey,
        token: ObjectIdentifier
    ) -> Bool {
        guard applyArmedModifiers(to: key.key, physicalModifiers: key.physicalModifiers) else {
            return false
        }
        switch key.key {
        case .character(let character):
            echoSuppression = ArmedModifierEchoSuppression(
                pressToken: token, expectedInsert: character, expectBackspace: false)
        case .backspace:
            echoSuppression = ArmedModifierEchoSuppression(
                pressToken: token, expectedInsert: nil, expectBackspace: true)
        default:
            echoSuppression = ArmedModifierEchoSuppression(
                pressToken: token, expectedInsert: nil, expectBackspace: false)
        }
        return true
    }

    func endPhysicalKeyForArmedModifiers(token: ObjectIdentifier) {
        clearEchoSuppression(for: token)
    }

    func cancelPhysicalKeyForArmedModifiers(token: ObjectIdentifier) {
        clearEchoSuppression(for: token)
    }

    /// Maps a hardware `UIKey` to the press seam. ⌘ chords return nil so they
    /// are never intercepted. Printable identity prefers `characters` so
    /// Shift+c stays `"C"`. Characters the Ghostty US-key encoder cannot
    /// represent also return nil; `applyArmedModifiers` still refuses a
    /// failed send so an unmapped or unencodable press is forwarded.
    static func physicalKey(
        keyCode: UIKeyboardHIDUsage,
        characters: String,
        charactersIgnoringModifiers: String,
        modifierFlags: UIKeyModifierFlags
    ) -> ArmedModifierPhysicalKey? {
        guard !modifierFlags.contains(.command),
            let identity = quickKey(
                keyCode: keyCode,
                characters: characters,
                charactersIgnoringModifiers: charactersIgnoringModifiers)
        else { return nil }
        return ArmedModifierPhysicalKey(
            key: identity,
            physicalModifiers: physicalModifiers(from: modifierFlags))
    }

    private func applyArmedModifiers(toInsertedText text: String) -> Bool {
        if text == "\n" || text == "\r" {
            return applyArmedModifiers(to: .enter)
        }
        guard text.count == 1, let character = text.first else { return false }
        return applyArmedModifiers(to: .character(character))
    }

    private func consumeMatchingInsertEcho(_ text: String) -> Bool {
        guard let suppression = echoSuppression else { return false }
        if text.count == 1, text.first == suppression.expectedInsert {
            echoSuppression = nil
            return true
        }
        echoSuppression = nil
        return false
    }

    private func consumeMatchingBackspaceEcho() -> Bool {
        guard let suppression = echoSuppression else { return false }
        if suppression.expectBackspace {
            echoSuppression = nil
            return true
        }
        echoSuppression = nil
        return false
    }

    private func clearEchoSuppression(for pressToken: ObjectIdentifier) {
        if echoSuppression?.pressToken == pressToken {
            echoSuppression = nil
        }
    }

    private func forgetSceneCommandPress(_ press: UIPress) -> Bool {
        pressesRoutedToSceneCommands.remove(ObjectIdentifier(press)) != nil
    }

    private func forgetConsumedArmedModifierPress(_ press: UIPress) -> Bool {
        pressesConsumedByArmedModifiers.remove(ObjectIdentifier(press)) != nil
    }

    private static func physicalModifiers(
        from flags: UIKeyModifierFlags
    ) -> TerminalKeyModifiers {
        var modifiers = TerminalKeyModifiers()
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.alternate) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        return modifiers
    }

    private static func printableCharacter(_ string: String) -> Character? {
        guard string.count == 1, let character = string.first,
            !character.unicodeScalars.contains(where: {
                $0.properties.generalCategory == .control
            })
        else {
            return nil
        }
        return character
    }

    private static func quickKey(
        keyCode: UIKeyboardHIDUsage,
        characters: String,
        charactersIgnoringModifiers: String
    ) -> AgentQuickKey? {
        switch keyCode {
        case .keyboardEscape: return .escape
        case .keyboardTab: return .tab
        case .keyboardReturnOrEnter: return .enter
        case .keyboardDeleteOrBackspace: return .backspace
        case .keyboardDeleteForward: return .forwardDelete
        case .keyboardLeftArrow: return .left
        case .keyboardRightArrow: return .right
        case .keyboardUpArrow: return .up
        case .keyboardDownArrow: return .down
        case .keyboardHome: return .home
        case .keyboardEnd: return .end
        case .keyboardPageUp: return .pageUp
        case .keyboardPageDown: return .pageDown
        case .keyboardInsert: return .insert
        case .keyboardF1: return .function(.f1)
        case .keyboardF2: return .function(.f2)
        case .keyboardF3: return .function(.f3)
        case .keyboardF4: return .function(.f4)
        case .keyboardF5: return .function(.f5)
        case .keyboardF6: return .function(.f6)
        case .keyboardF7: return .function(.f7)
        case .keyboardF8: return .function(.f8)
        case .keyboardF9: return .function(.f9)
        case .keyboardF10: return .function(.f10)
        case .keyboardF11: return .function(.f11)
        case .keyboardF12: return .function(.f12)
        default:
            if let character = printableCharacter(characters)
                ?? printableCharacter(charactersIgnoringModifiers),
                TerminalKeyPress(typing: character) != nil
            {
                return .character(character)
            }
            return nil
        }
    }

    private static func zoomShortcutStep(for press: UIPress) -> Float? {
        guard let key = press.key,
            case .zoom(let step) = hardwarePressRoute(for: key)
        else { return nil }
        return step
    }

    private static func hardwarePressRoute(for key: UIKey) -> HardwarePressRoute {
        hardwarePressRoute(
            charactersIgnoringModifiers: key.charactersIgnoringModifiers,
            modifierFlags: key.modifierFlags)
    }

    /// Where a hardware press goes. ⌘+ / ⌘− step the zoom here, any other ⌘
    /// chord belongs to the scene's key commands, and everything else,
    /// including Ctrl, Esc, and arrows, reaches Ghostty unchanged.
    static func hardwarePressRoute(
        charactersIgnoringModifiers: String,
        modifierFlags: UIKeyModifierFlags
    ) -> HardwarePressRoute {
        guard modifierFlags.contains(.command) else { return .terminal }
        switch charactersIgnoringModifiers {
        case "+", "=": return .zoom(1)
        case "-", "_": return .zoom(-1)
        default: return .sceneCommand
        }
    }

    override func toggleSoftwareKeyboard() {
        // Ghostty calls this only after selection/menu dismissal declined the
        // tap and the native handler sent its click. Do not send a second one.
        guard isLocalInputEnabled, let tap = inlineSelectionTap, tap.state == .ended,
            tapAction(at: tap.location(in: self)) == .report(raisesKeyboard: true)
        else { return }
        requestKeyboard()
    }

    /// What a tap means, given what the terminal is currently doing.
    ///
    /// In the normal buffer the keyboard follows the input row alone, so that a
    /// touch meant for native scrollback is never answered with a keyboard-driven
    /// viewport resize.
    ///
    /// The alternate screen reaches further, two ways. The caret band grows to
    /// three rows' worth, because an agent TUI parks its caret below the row
    /// the user reads as the prompt (Claude Code's visible `>` measured
    /// 16–40 pt above it, #90). And the bottom quarter always answers, because
    /// chat-style TUIs (Claude Code, Codex, Amp, Droid, …) pin their input box
    /// there while parking the caret in tool-specific spots the band cannot
    /// chase. Whole-screen activation was tried first (#92) and answered every
    /// output-area tap with the keyboard.
    func tapAction(at location: CGPoint) -> TerminalTapAction {
        if isTouchScrollMomentumRunning { return .haltMomentum }
        if keyboardActivationRegion.contains(location) {
            return .report(raisesKeyboard: true)
        }
        let inBottomBand = modeTracker.isAlternateScreen
            && TerminalKeyboardTapTarget.alternateScreenBottomRegion(in: bounds)
                .contains(location)
        return .report(raisesKeyboard: inBottomBand)
    }

    var isTouchScrollMomentumRunning: Bool {
        touchScrollMomentumDisplayLink != nil
    }

    @objc private func handleHerdrTouchScrollGesture(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            stopTouchScrollMomentum()
            touchScrollAccumulator.reset()
        case .changed:
            _ = scrollTouch(translationY: gesture.translation(in: self).y)
            gesture.setTranslation(.zero, in: self)
        case .ended:
            startTouchScrollMomentum(velocityY: gesture.velocity(in: self).y)
        case .cancelled, .failed:
            stopTouchScrollMomentum()
            touchScrollAccumulator.reset()
        default:
            break
        }
    }

    /// Trackpad and mouse-wheel scrolling take the touch path to the remote
    /// application. Like Ghostty's own wheel handler, this adds no momentum;
    /// a scroll only halts a running flick. The row remainder carries across
    /// gestures because a wheel notch can be shorter than a row. Wheel reports
    /// aim at the pointer's cell, so a split TUI (tmux, vim) scrolls the pane
    /// under it. A scroll pan's location moves with its translation as though
    /// a finger dragged, already by the recognition threshold at `.began`, so
    /// the pointer sits at the location less the translation.
    @objc private func handleHerdrPointerScrollGesture(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began, .changed, .ended:
            if gesture.state == .began {
                stopTouchScrollMomentum()
                let location = gesture.location(in: self)
                let translation = gesture.translation(in: self)
                pointerScrollLocation = CGPoint(
                    x: location.x - translation.x,
                    y: location.y - translation.y)
            }
            _ = scrollTouch(
                translationY: gesture.translation(in: self).y,
                at: pointerScrollLocation ?? gesture.location(in: self))
            gesture.setTranslation(.zero, in: self)
            if gesture.state == .ended {
                pointerScrollLocation = nil
            }
        default:
            pointerScrollLocation = nil
        }
    }

    func startTouchScrollMomentum(velocityY: CGFloat) {
        guard canScrollCurrentScreen else {
            stopTouchScrollMomentum()
            touchScrollAccumulator.reset()
            return
        }
        guard abs(velocityY) >= 80 else {
            touchScrollAccumulator.reset()
            return
        }
        stopTouchScrollMomentum()
        touchScrollMomentumVelocityY = max(-4_000, min(4_000, velocityY))
        touchScrollMomentumTimestamp = 0
        let displayLink = CADisplayLink(
            target: TouchScrollMomentumTicker(self),
            selector: #selector(TouchScrollMomentumTicker.tick(_:)))
        touchScrollMomentumDisplayLink = displayLink
        displayLink.add(to: .main, forMode: .common)
    }

    fileprivate func advanceTouchScrollMomentum(_ displayLink: CADisplayLink) {
        guard canScrollCurrentScreen, abs(touchScrollMomentumVelocityY) >= 20 else {
            stopTouchScrollMomentum()
            touchScrollAccumulator.reset()
            return
        }
        guard touchScrollMomentumTimestamp > 0 else {
            touchScrollMomentumTimestamp = displayLink.timestamp
            return
        }

        let elapsed = min(1.0 / 30.0, displayLink.timestamp - touchScrollMomentumTimestamp)
        touchScrollMomentumTimestamp = displayLink.timestamp
        _ = scrollTouch(translationY: touchScrollMomentumVelocityY * elapsed)
        touchScrollMomentumVelocityY *= pow(0.998, elapsed * 1_000)
    }

    private func stopTouchScrollMomentum() {
        touchScrollMomentumDisplayLink?.invalidate()
        touchScrollMomentumDisplayLink = nil
        touchScrollMomentumVelocityY = 0
        touchScrollMomentumTimestamp = 0
    }

    private func reliableInputDidBegin() {
        stopTouchScrollMomentum()
        touchScrollAccumulator.reset()
    }

    /// Stops inertial remote scroll. App-owned Esc no longer goes through
    /// Ghostty `sendInput`, so it calls this instead of relying on that hook.
    func noteReliableInputBegan() {
        reliableInputDidBegin()
        forgetTypedLine()
    }
}

extension HeelerTerminalView: TerminalSurfaceOpenURLDelegate,
    TerminalSurfaceHoverLinkDelegate,
    TerminalSurfaceLifecycleDelegate, TerminalSurfaceGridResizeDelegate
{
    func terminalDidUpdateHoverLink(_ url: String?) {
        guard isProbingLink else { return }
        probedLink = url
    }

    func terminalDidRequestOpenURL(_ url: String, kind _: TerminalOpenURLKind) {
        guard let url = TerminalLinkPolicy.url(for: url) else { return }
        onOpenLink?(url)
    }

    /// The one metrics source that still carries cell dimensions. Since
    /// GhosttyTerminal 1.4.0 the in-memory session's resize dispatches come
    /// from the engine's receive-resize callback, which reports the logical
    /// grid to the Host, while this delegate keeps `terminalCellSize` real so
    /// tap-to-cell mapping and touch-scroll row heights don't fall back to the
    /// 8×16 default.
    func terminalDidResize(_ size: TerminalGridMetrics) {
        terminalGridSize = (Int(size.columns), Int(size.rows))
        hasTerminalGridMetrics = true
        guard size.cellWidthPixels > 0, size.cellHeightPixels > 0 else { return }
        cellPixels = (Int(size.cellWidthPixels), Int(size.cellHeightPixels))
        reportCellPixels()
        let scale = window?.screen.nativeScale ?? traitCollection.displayScale
        guard scale > 0 else { return }
        terminalCellSize = CGSize(
            width: CGFloat(size.cellWidthPixels) / scale,
            height: CGFloat(size.cellHeightPixels) / scale)
    }

    private func reportCellPixels() {
        guard let cellPixels else { return }
        onCellPixelsChange?(cellPixels.width, cellPixels.height)
    }

    func terminalDidAttachSurface(_: TerminalSurface) {}

    func terminalDidDetachSurface() {
        linkGestureOwner += 1
        lastNativePointerPosition = nil
        removeOrphanedSurfaceLayers()
    }
}

@MainActor
private final class TouchScrollMomentumTicker: NSObject {
    private weak var terminal: HeelerTerminalView?

    init(_ terminal: HeelerTerminalView) {
        self.terminal = terminal
    }

    @objc func tick(_ displayLink: CADisplayLink) {
        guard let terminal else { return displayLink.invalidate() }
        terminal.advanceTouchScrollMomentum(displayLink)
    }
}
