import SwiftUI

struct EmptyStateActions<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 10) {
            content
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct EmptyStateButton: View {
    let title: LocalizedStringKey
    let prominence: UnavailableCapsuleStyle.Prominence
    let action: () -> Void

    init(
        _ title: LocalizedStringKey, prominence: UnavailableCapsuleStyle.Prominence = .secondary,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.prominence = prominence
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
        }
        .buttonStyle(UnavailableCapsuleStyle(prominence: prominence))
        .hoverEffect(.highlight)
    }
}
