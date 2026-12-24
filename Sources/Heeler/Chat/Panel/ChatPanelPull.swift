import HeelerDomain
import SwiftUI

@MainActor
@Observable
final class ChatPanelPull {
    var offset: CGFloat = 0

    static let distance: CGFloat = 120

    func follow(_ translation: CGFloat) {
        offset =
            translation > 0
            ? translation : -AgentComposerKeyboardPull.grabberOffset(translation: -translation)
    }

    func end(
        at distance: CGFloat, isFullScreen: Bool, reduceMotion: Bool,
        setFullScreen: (Bool) -> Void, close: () -> Void
    ) {
        if distance > Self.distance {
            close()
            return
        }
        if distance < -Self.distance, !isFullScreen { setFullScreen(true) }
        withAnimation(reduceMotion ? nil : ChatPanelMotion.spring) { offset = 0 }
    }
}

struct ChatPanelDim: View {
    let pull: ChatPanelPull
    @Environment(\.colorScheme) private var colorScheme

    private static let clearingDistance: CGFloat = 500

    var body: some View {
        Color.black
            .opacity(colorScheme == .dark ? 0.45 : 0.2)
            .opacity(1 - min(1, max(0, pull.offset / Self.clearingDistance)))
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}
