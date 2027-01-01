import SwiftUI
import UIKit

/// A dissolve over the Console detail column's content swap.
///
/// Replacing the column's screen (an Agent for a terminal, or back) rebuilds
/// a view tree around a terminal surface and moves the keyboard between
/// responders, which keeps the main thread busy for several frames. A
/// SwiftUI transition on the swap is driven from that same thread, so it
/// has no frames to draw and the switch reads as a cut. This keeps a
/// snapshot of the leaving screen over the window while the arriving one
/// is built, then fades it out with a Core Animation animation the render
/// server runs whether or not the main thread is free.
///
/// The whole window is covered, not just the column: the sidebar next to
/// it on iPad changes only its selection mark, which dissolves with the
/// rest, and covering it needs no view in the column to measure — an extra
/// layer around the detail content changed the order the leaving and
/// arriving surfaces move through the window in, and cost the keyboard
/// handoff. The keyboard itself lives in its own window above this one and
/// is untouched.
///
/// `beginSwap(in:)` goes with the selection change; the arriving screen
/// calls `contentDidAppear()` once its surface is in the window, and a
/// fallback reveals the window anyway when nothing reports in (a failure
/// or a missing-Agent placeholder).
@MainActor
final class DetailCrossfade {
    static let duration: TimeInterval = 0.22
    static let revealFallback: Duration = .milliseconds(700)
    static let zoomDuration: TimeInterval = 0.4
    static let zoomHold: TimeInterval = 0.25
    static let zoomLandingGrace: Duration = .milliseconds(300)
    static let zoomLandingRadius: CGFloat = 38
    static let zoomOutline: CGFloat = 1
    static let returnDuration: TimeInterval = 0.35
    static let returnShadowOpacity: Float = 0.18
    static let returnShadowRadius: CGFloat = 14

    struct ZoomSource {
        let frame: CGRect
        let cornerRadius: CGFloat
        let contentInset: CGFloat
        let fill: UIColor
    }

    private struct Zoom {
        let startedAt: CFTimeInterval
        var hasLanded = false
    }

    private(set) var cover: UIView?
    private var fallback: Task<Void, Never>?
    private var zoom: Zoom?
    private var isReturning = false
    private var pendingReturn: (@MainActor () -> Void)?

    var isZooming: Bool { zoom != nil }

    func beginSwap(in window: UIWindow) {
        guard zoom == nil, !isReturning else { return }
        discardCover()
        // The last presented frame: the state change this accompanies has
        // not been committed yet, so this is the leaving screen.
        guard let snapshot = window.snapshotView(afterScreenUpdates: false) else { return }
        let cover = UIView(frame: window.bounds)
        cover.isUserInteractionEnabled = false
        cover.accessibilityElementsHidden = true
        snapshot.frame = cover.bounds
        cover.addSubview(snapshot)
        window.addSubview(cover)
        self.cover = cover
        reveal(after: Self.revealFallback)
    }

    func beginZoom(
        from source: ZoomSource, in window: UIWindow, fillingWindow: Bool, reducesMotion: Bool
    ) -> Bool {
        guard let snapshot = window.snapshotView(afterScreenUpdates: false) else { return false }
        let frame = source.frame
        let thumbnail = reducesMotion || frame.width <= 0
            ? nil
            : window.resizableSnapshotView(
                from: frame.insetBy(dx: Self.zoomOutline, dy: Self.zoomOutline), afterScreenUpdates: false,
                withCapInsets: .zero)
        discardCover()
        let cover = UIView(frame: window.bounds)
        cover.accessibilityElementsHidden = true
        snapshot.frame = cover.bounds
        cover.addSubview(snapshot)
        window.addSubview(cover)
        self.cover = cover
        zoom = Zoom(startedAt: CACurrentMediaTime())
        reveal(after: Self.revealFallback)
        guard let thumbnail else { return true }
        let landing = fillingWindow ? window.bounds : Self.landingFrame(in: window)
        let backdrop = UIView(frame: cover.bounds)
        backdrop.alpha = 0
        if landing != window.bounds,
           let surroundings = window.rootViewController?.view.snapshotView(afterScreenUpdates: false) {
            backdrop.addSubview(surroundings)
        }
        let floor = UIView(frame: landing)
        floor.backgroundColor = source.fill
        backdrop.addSubview(floor)
        cover.addSubview(backdrop)
        let cornerRadius = source.cornerRadius
        let card = UIView(frame: frame)
        card.backgroundColor = source.fill
        card.clipsToBounds = true
        card.layer.cornerRadius = cornerRadius
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = Self.zoomOutline
        card.layer.borderColor = UIColor.label.withAlphaComponent(0.14)
            .resolvedColor(with: window.traitCollection).cgColor
        thumbnail.frame = card.bounds
        thumbnail.clipsToBounds = true
        thumbnail.layer.cornerRadius = cornerRadius
        thumbnail.layer.cornerCurve = .continuous
        card.addSubview(thumbnail)
        cover.addSubview(card)
        let safe = window.bounds.inset(by: window.safeAreaInsets)
        let leading = max(0, safe.minX - landing.minX)
        let top = max(0, safe.minY - landing.minY)
        let width = landing.width - leading - max(0, landing.maxX - safe.maxX)
        let scale = width / max(frame.width - 2 * source.contentInset, 1)
        let inset = source.contentInset * scale
        UIView.animate(withDuration: Self.zoomDuration, delay: 0, options: .curveEaseIn) {
            backdrop.alpha = 1
        }
        UIView.animate(springDuration: Self.zoomDuration, bounce: 0) {
            card.frame = landing
            card.layer.cornerRadius = landing == window.bounds ? Self.zoomLandingRadius : 0
            card.layer.borderWidth = 0
            thumbnail.frame = CGRect(
                x: leading - inset, y: top - inset, width: frame.width * scale, height: frame.height * scale)
            thumbnail.layer.cornerRadius = cornerRadius * scale
        }
        return true
    }

    func beginReturn(
        in window: UIWindow, alongside departure: UIViewControllerTransitionCoordinator, fades: Bool,
        onCancel: @escaping @MainActor () -> Void
    ) -> Bool {
        guard let page = window.rootViewController?.view.snapshotView(afterScreenUpdates: false)
        else { return false }
        discardCover()
        let cover = UIView(frame: window.bounds)
        cover.accessibilityElementsHidden = true
        cover.layer.zPosition = 1
        page.frame = cover.bounds
        page.layer.shadowOpacity = fades ? 0 : Self.returnShadowOpacity
        page.layer.shadowRadius = Self.returnShadowRadius
        page.layer.shadowOffset = .zero
        page.layer.shadowPath = UIBezierPath(rect: page.bounds).cgPath
        cover.addSubview(page)
        window.addSubview(cover)
        let isRightToLeft = window.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let leave: @MainActor () -> Void = {
            if fades {
                page.alpha = 0
            } else {
                page.frame.origin.x = isRightToLeft ? -cover.bounds.width : cover.bounds.width
            }
        }
        guard departure.isInteractive else {
            self.cover = cover
            isReturning = true
            pendingReturn = leave
            reveal(after: Self.revealFallback)
            return true
        }
        let isQueued = departure.animateAlongsideTransition(in: cover) { _ in
            leave()
        } completion: { [weak self] context in
            guard let self, self.cover === cover else { return }
            guard context.isCancelled else { return self.discardCover() }
            page.frame = cover.bounds
            page.alpha = 1
            window.bringSubviewToFront(cover)
            onCancel()
            self.reveal(after: Self.revealFallback)
        }
        guard isQueued else {
            cover.removeFromSuperview()
            return false
        }
        self.cover = cover
        isReturning = true
        return true
    }

    func returnDidLand() {
        guard let leave = pendingReturn, let cover else { return }
        pendingReturn = nil
        fallback?.cancel()
        fallback = nil
        UIView.animate(springDuration: Self.returnDuration, bounce: 0) {
            leave()
        } completion: { [weak self] _ in
            guard let self, self.cover === cover else { return }
            self.discardCover()
        }
    }

    func returnDidUnwind() {
        guard isReturning else { return }
        discardCover()
    }

    func zoomDidLand() {
        guard let zoom, !zoom.hasLanded else { return }
        self.zoom?.hasLanded = true
        reveal(after: Self.zoomLandingGrace)
    }

    func contentDidAppear() {
        if let zoom, !zoom.hasLanded { return }
        guard !isReturning else { return }
        reveal()
    }

    private func reveal(after delay: Duration) {
        fallback?.cancel()
        fallback = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.reveal()
        }
    }

    private func reveal() {
        if let zoom {
            let remaining = zoom.startedAt + Self.zoomHold - CACurrentMediaTime()
            if remaining > 0 { return reveal(after: .seconds(remaining)) }
        }
        fallback?.cancel()
        fallback = nil
        zoom = nil
        isReturning = false
        pendingReturn = nil
        guard let cover else { return }
        self.cover = nil
        UIView.animate(
            withDuration: Self.duration, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]
        ) {
            cover.alpha = 0
        } completion: { _ in
            cover.removeFromSuperview()
        }
    }

    private func discardCover() {
        fallback?.cancel()
        fallback = nil
        zoom = nil
        isReturning = false
        pendingReturn = nil
        cover?.removeFromSuperview()
        cover = nil
    }

    private static func landingFrame(in window: UIWindow) -> CGRect {
        guard let split = window.rootViewController.flatMap(shownSplit), !split.isCollapsed,
              let detail = split.viewController(for: .secondary)?.viewIfLoaded, detail.window === window
        else { return window.bounds }
        return detail.convert(detail.bounds, to: window)
    }

    private static func shownSplit(under controller: UIViewController) -> UISplitViewController? {
        if let split = controller as? UISplitViewController, split.viewIfLoaded?.window != nil { return split }
        for child in controller.children {
            if let split = shownSplit(under: child) { return split }
        }
        return nil
    }
}

extension EnvironmentValues {
    /// The dissolve over the Console detail column, for the screens shown
    /// there to report when their content is up. Nil elsewhere.
    @Entry var detailCrossfade: DetailCrossfade? = nil
}
