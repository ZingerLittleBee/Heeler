import SwiftUI
import UIKit

extension View {
    func pullDownToClose(_ close: @escaping () -> Void) -> some View {
        background { PresentationPullDown(close: close) }
            .presentationBackground(.clear)
            .accessibilityElement(children: .contain)
            .accessibilityAction(.escape, close)
    }
}

private struct PresentationPullDown: UIViewRepresentable {
    let close: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.onLayout = { [coordinator = context.coordinator] anchor in
            coordinator.attach(from: anchor)
        }
        return anchor
    }

    func updateUIView(_ anchor: Anchor, context: Context) {
        let coordinator = context.coordinator
        coordinator.close = close
        coordinator.reducesMotion = context.environment.accessibilityReduceMotion
        coordinator.dimOpacity = context.environment.colorScheme == .dark ? 0.45 : 0.2
        coordinator.attach(from: anchor)
    }

    static func dismantleUIView(_ anchor: Anchor, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Anchor: UIView {
        var onLayout: ((Anchor) -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is unavailable")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onLayout?(self)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?(self)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var close: () -> Void = {}
        var reducesMotion = false
        var dimOpacity: CGFloat = 0.2

        private weak var controller: UIViewController?
        private weak var page: UIView?
        private weak var backdrop: UIView?
        private var backdropColor: UIColor?
        private var recognizer: UIPanGestureRecognizer?
        private var card: UIView?
        private var grabbedAt: CGFloat = 0
        private var pulls = 0
        private let scrolling = PullDownGestureDelegate()

        private static let cornerRadius: CGFloat = 38
        private static let closingDistance: CGFloat = 120
        private static let clearingDistance: CGFloat = 500
        private static let leavingOvershoot: CGFloat = 40

        func attach(from anchor: UIView) {
            guard recognizer == nil, anchor.window != nil else { return }
            var responder: UIResponder? = anchor
            while let current = responder, !(current is UIViewController) { responder = current.next }
            guard var controller = responder as? UIViewController else { return }
            while let parent = controller.parent { controller = parent }
            guard controller.presentingViewController != nil, let page = controller.viewIfLoaded,
                  let backdrop = page.superview
            else { return }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(pull(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = scrolling
            backdrop.addGestureRecognizer(pan)
            page.alpha = 1
            self.controller = controller
            self.page = page
            self.backdrop = backdrop
            backdropColor = backdrop.backgroundColor
            recognizer = pan
        }

        func detach() {
            if let backdrop, let recognizer { backdrop.removeGestureRecognizer(recognizer) }
            recognizer = nil
            drop()
        }

        @objc private func pull(_ pan: UIPanGestureRecognizer) {
            switch pan.state {
            case .began:
                guard let controller, !controller.isBeingPresented, !controller.isBeingDismissed else {
                    pan.isEnabled = false
                    pan.isEnabled = true
                    return
                }
                pulls += 1
                lift()
                shift(to: offset(of: pan))
            case .changed:
                shift(to: offset(of: pan))
            case .ended:
                let offset = offset(of: pan)
                let velocity = pan.velocity(in: nil).y
                if offset + velocity * PullDownGesture.projection > Self.closingDistance {
                    leave(from: offset, velocity: velocity)
                } else {
                    settle()
                }
            case .cancelled:
                settle()
            default:
                break
            }
        }

        private func offset(of pan: UIPanGestureRecognizer) -> CGFloat {
            max(0, grabbedAt + pan.translation(in: nil).y)
        }

        private func lift() {
            if let card {
                grabbedAt = card.layer.presentation()?.affineTransform().ty ?? 0
                card.layer.removeAllAnimations()
                backdrop?.layer.removeAllAnimations()
                return
            }
            grabbedAt = 0
            guard let page, let backdrop, let card = page.snapshotView(afterScreenUpdates: false) else { return }
            card.frame = page.frame
            card.isUserInteractionEnabled = false
            card.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            card.layer.cornerCurve = .continuous
            card.layer.masksToBounds = true
            backdrop.addSubview(card)
            page.alpha = 0
            self.card = card
        }

        private func shift(to offset: CGFloat) {
            guard let card else { return }
            card.transform = CGAffineTransform(translationX: 0, y: offset)
            card.layer.cornerRadius = min(Self.cornerRadius, offset)
            let dim = dimOpacity * (1 - min(1, offset / Self.clearingDistance))
            backdrop?.backgroundColor = UIColor.black.withAlphaComponent(dim)
        }

        private func drop() {
            guard let card else { return }
            backdrop?.backgroundColor = backdropColor
            card.removeFromSuperview()
            self.card = nil
            page?.alpha = 1
        }

        private func settle() {
            guard !reducesMotion else { return drop() }
            let pull = pulls
            UIView.animate(springDuration: 0.3, bounce: 0, options: .allowUserInteraction) {
                shift(to: 0)
            } completion: { _ in
                if self.pulls == pull { self.drop() }
            }
        }

        private func leave(from offset: CGFloat, velocity: CGFloat) {
            guard let card, let window = card.window else {
                drop()
                close()
                return
            }
            recognizer?.isEnabled = false
            let curtain = UIView(frame: window.bounds)
            curtain.isUserInteractionEnabled = false
            curtain.backgroundColor = backdrop?.backgroundColor
            backdrop?.backgroundColor = backdropColor
            curtain.addSubview(card)
            window.addSubview(curtain)
            self.card = nil
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction, close)
            guard !reducesMotion else {
                UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseOut) {
                    curtain.alpha = 0
                } completion: { _ in
                    curtain.removeFromSuperview()
                }
                return
            }
            let target = card.bounds.height + Self.leavingOvershoot
            UIView.animate(
                springDuration: 0.45, bounce: 0, initialSpringVelocity: max(0, velocity) / (target - offset)
            ) {
                card.transform = CGAffineTransform(translationX: 0, y: target)
                curtain.backgroundColor = .clear
            } completion: { _ in
                curtain.removeFromSuperview()
            }
        }
    }
}
