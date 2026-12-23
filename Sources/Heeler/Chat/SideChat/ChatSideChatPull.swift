import SwiftUI

@MainActor
@Observable
final class ChatSideChatPull {
    var offset: CGFloat = 0
}

struct ChatSideChatDim: View {
    let pull: ChatSideChatPull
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
