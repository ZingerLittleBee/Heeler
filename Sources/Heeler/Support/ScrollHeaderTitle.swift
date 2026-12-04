import SwiftUI
import UIKit

struct ScrollHeaderTitle<Title: View, Subtitle: View>: View {
    let barBottom: CGFloat
    @Binding var isUnderBar: Bool
    let showsSubtitle: Bool
    @ViewBuilder let title: () -> Title
    @ViewBuilder let subtitle: () -> Subtitle
    @State private var waitsForBar = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            title()
                .modifier(FadesUnderBar(barBottom: barBottom, isHeld: waitsForBar))
            if showsSubtitle {
                subtitle()
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .modifier(FadesUnderBar(barBottom: barBottom, isHeld: waitsForBar))
            }
        }
        .accessibilityHidden(isUnderBar || waitsForBar)
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.frame(in: .global).maxY <= barBottom
        } action: { isUnder in
            if isUnderBar && !isUnder { waitsForBar = true }
            isUnderBar = isUnder
        }
        .task(id: isUnderBar) {
            guard !isUnderBar, waitsForBar else { return }
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.15)) { waitsForBar = false }
        }
    }
}

struct BarTitleFade: UIViewRepresentable {
    let isShown: Bool

    func makeUIView(context: Context) -> FadeView { FadeView(isShown: isShown) }

    func updateUIView(_ view: FadeView, context: Context) {
        view.update(isShown: isShown)
    }

    final class FadeView: UIView {
        private var isShown: Bool

        init(isShown: Bool) {
            self.isShown = isShown
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        func update(isShown: Bool) {
            guard isShown != self.isShown else { return }
            self.isShown = isShown
            guard let bar = enclosingNavigationController()?.navigationBar else { return }
            UIView.transition(
                with: bar, duration: 0.2,
                options: [.transitionCrossDissolve, .allowUserInteraction, .curveEaseInOut],
                animations: nil)
        }

        private func enclosingNavigationController() -> UINavigationController? {
            var responder: UIResponder? = self
            while let current = responder {
                if let controller = current as? UIViewController, let navigation = controller.navigationController {
                    return navigation
                }
                responder = current.next
            }
            return nil
        }
    }
}

struct FadesUnderBar: ViewModifier {
    let barBottom: CGFloat
    let isHeld: Bool

    func body(content: Content) -> some View {
        let barBottom = barBottom
        let isHeld = isHeld
        content.visualEffect { effect, proxy in
            guard !isHeld else { return effect.opacity(0) }
            let frame = proxy.frame(in: .global)
            guard frame.height > 0 else { return effect.opacity(1) }
            let shown = min(max((frame.maxY - barBottom) / frame.height, 0), 1)
            return effect.opacity(shown)
        }
    }
}
