import CoreGraphics
import Observation

/// A picture of a terminal as it last drew, taken as its scene left the
/// foreground, for its screen to show while a foreground recovery rebuilds
/// the terminal under it (#446).
///
/// A picture rather than the surface itself: after a possible suspension
/// the old Ghostty surface cannot be trusted to draw again (#141), which is
/// why the recovery replaces it.
package struct TerminalLastFrame {
    package let image: CGImage
    /// Pixels per point, to draw the picture at the size it was taken.
    package let scale: CGFloat
    /// When the picture must give way, set the first time it stands in. A
    /// picture handed to another store keeps it: the limit is on how long
    /// the user looks at it, not on how long any one store shows it.
    var until: ContinuousClock.Instant?

    package init(image: CGImage, scale: CGFloat) {
        self.image = image
        self.scale = scale
    }
}

/// The last frame a terminal store keeps and shows across a foreground
/// return (#446), shared by the Agent detail's and the shell's stores. The
/// store decides when its terminal is worth picturing and when its own
/// recovery may show the picture; this holds the picture, the pipeline it
/// shows, and the limit on how long it may stand in.
@MainActor
@Observable
package final class TerminalLastFrameKeeper {
    /// How long a kept frame may stand in for the terminal a foreground
    /// return is rebuilding. A recovery that takes longer gets the full
    /// connecting state back, so a slow or dead Host is seen as one.
    package static let limit: Duration = .seconds(3)

    /// The picture taken as the scene left the foreground, the pipeline it
    /// stands for, and whether that pipeline replaced the pictured one for a
    /// newer Transport before it drew. Only a return after a possible
    /// suspension uses it; any other return throws it away.
    @ObservationIgnored private var kept: (frame: TerminalLastFrame, surface: TerminalSurfaceID, carried: Bool)?
    /// The picture standing in now, and the pipeline the recovery replaces:
    /// nil for a picture handed over from an evicted store, which replaces
    /// nothing in the store that shows it.
    private var shown: (frame: TerminalLastFrame, predecessor: TerminalSurfaceID?)?
    /// Takes `shown` away once `limit` has passed.
    @ObservationIgnored private var expiry: Task<Void, Never>?
    /// Waits out `limit`; a test states the wait instead.
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    /// What `until` is read against; a test moves it instead.
    @ObservationIgnored private let now: @Sendable () -> ContinuousClock.Instant

    /// The store's own answer to a pipeline's run ending. A store's first
    /// pipeline is built before the store can hand it a closure of its own,
    /// so it reports to the keeper, which passes the report on.
    @ObservationIgnored var onPipelineFinish: (@MainActor (TerminalSurfaceID) -> Void)?

    package init(
        sleep: @escaping @Sendable (Duration) async throws -> Void,
        now: @escaping @Sendable () -> ContinuousClock.Instant
    ) {
        self.sleep = sleep
        self.now = now
    }

    func pipelineDidFinish(_ pipelineID: TerminalSurfaceID) {
        onPipelineFinish?(pipelineID)
    }

    /// Keeps `frame`, a picture of `surface`, replacing any older one.
    func keep(_ frame: TerminalLastFrame, of surface: TerminalSurfaceID) {
        kept = (frame, surface, false)
    }

    /// `next` replaced `previous` for a newer Transport, as a redial inside
    /// the grace period does. Until `next` draws, the picture of `previous`
    /// is still the last screen the user saw.
    func carryKept(from previous: TerminalSurfaceID, to next: TerminalSurfaceID) {
        guard let kept, kept.surface == previous else { return }
        self.kept = (kept.frame, next, true)
    }

    func forgetKept() {
        kept = nil
    }

    /// Gives up the kept picture, once, if it shows `surface`.
    func take(of surface: TerminalSurfaceID) -> TerminalLastFrame? {
        defer { kept = nil }
        guard let kept, kept.surface == surface else { return nil }
        return kept.frame
    }

    /// Gives up the picture for the store that replaces this one, once: the
    /// one standing in, which a teardown that came after the return left on
    /// screen, or else the one kept of `surface`.
    func handOver(of surface: TerminalSurfaceID) -> TerminalLastFrame? {
        if let shown {
            kept = nil
            drop()
            return shown.frame
        }
        return take(of: surface)
    }

    /// The store left before the return, with the picture of `surface`
    /// kept: it stands in while its screen opens the store that replaces
    /// this one.
    func showKeptWhileReopening(of surface: TerminalSurfaceID) {
        guard shown == nil, let frame = take(of: surface) else { return }
        show(frame, replacing: nil)
    }

    /// A foreground recovery replaces `surface`: the picture of it, if one
    /// was kept, stands in for the replacement.
    func showKept(replacing surface: TerminalSurfaceID) {
        guard let frame = take(of: surface) else { return }
        show(frame, replacing: surface)
    }

    /// `surface`, a pipeline the picture was carried to, ended before it
    /// drew: the picture no longer stands for anything that is coming. A
    /// picture of the pipeline the user saw stays, for the teardown handover.
    func forgetCarried(of surface: TerminalSurfaceID) {
        guard let kept, kept.carried, kept.surface == surface else { return }
        self.kept = nil
    }

    /// A return finds `surface`, a pipeline the picture was carried to, still
    /// on its way: the picture stands in for it, as a handed one does.
    func showKept(over surface: TerminalSurfaceID) {
        guard let frame = take(of: surface) else { return }
        showHanded(frame)
    }

    /// Shows a picture handed over from an evicted store, unless one shows.
    func showHanded(_ frame: TerminalLastFrame) {
        guard shown == nil else { return }
        show(frame, replacing: nil)
    }

    /// The picture standing in, whatever the terminal on screen.
    var shownFrame: TerminalLastFrame? { shown?.frame }

    /// The picture standing in for `surface` in `status`: none once the
    /// terminal on screen is the one being replaced, or has ended, finished
    /// or stopped. A live attach whose first bytes drew nothing is still on
    /// its way.
    func frame(over surface: TerminalSurfaceID, status: AttachTerminalStore.Status) -> TerminalLastFrame? {
        guard let shown, surface != shown.predecessor else { return nil }
        switch status {
        case .waitingForSize, .connecting, .reconnecting, .live:
            return shown.frame
        case .ended, .restarting, .finished, .stopped:
            return nil
        }
    }

    /// `terminal` reported its viewport text: once the replacement shows
    /// something, it is newer than the picture, whatever becomes of it.
    func viewportDidChange(on terminal: AttachTerminalStore) {
        guard terminal.showsText else { return }
        // A pipeline the picture was carried to drew something newer.
        if let kept, kept.carried, kept.surface == terminal.surfaceID {
            self.kept = nil
        }
        guard let shown, terminal.surfaceID != shown.predecessor else { return }
        drop()
    }

    /// Takes the picture away for good.
    func drop() {
        expiry?.cancel()
        expiry = nil
        shown = nil
    }

    private func show(_ frame: TerminalLastFrame, replacing predecessor: TerminalSurfaceID?) {
        var frame = frame
        let wait: Duration
        if let until = frame.until {
            wait = now().duration(to: until)
            guard wait > .zero else { return }
        } else {
            wait = Self.limit
            frame.until = now().advanced(by: Self.limit)
        }
        shown = (frame, predecessor)
        expiry?.cancel()
        expiry = Task { @MainActor [weak self, sleep] in
            do {
                try await sleep(wait)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.drop()
        }
    }
}

extension AttachTerminalStore {
    /// The surface has reported text someone can read: drawn output, not
    /// just modes, a title or a cursor move.
    var showsText: Bool {
        latestViewportText?.contains(where: { !$0.isWhitespace }) ?? false
    }
}
