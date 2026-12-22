import SwiftUI
import UIKit

struct ChatSideChatSheet<Panel: View>: View {
    let keyboardInset: TerminalKeyboardInset
    let didAppear: () -> Void
    @ViewBuilder let panel: @MainActor () -> Panel

    var body: some View {
        panel()
            .background { SheetAppearanceReader(didAppear: didAppear) }
            .modifier(IgnoresAbsentKeyboard(keyboardInset: keyboardInset))
            .presentationDetents([.large])
            .presentationSizing(.page)
            .presentationDragIndicator(.visible)
    }
}

private struct IgnoresAbsentKeyboard: ViewModifier {
    let keyboardInset: TerminalKeyboardInset

    func body(content: Content) -> some View {
        let isKeyboardUp = keyboardInset.keyboardRideTarget > 0
        content
            .ignoresSafeArea(.keyboard, edges: isKeyboardUp ? [] : .bottom)
            .animation(.spring(KeyboardRideMotion.spring), value: isKeyboardUp)
    }
}

private struct SheetAppearanceReader: UIViewControllerRepresentable {
    let didAppear: () -> Void

    func makeUIViewController(context: Context) -> Controller {
        Controller()
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.didAppear = didAppear
    }

    final class Controller: UIViewController {
        var didAppear: () -> Void = {}

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            didAppear()
        }
    }
}
