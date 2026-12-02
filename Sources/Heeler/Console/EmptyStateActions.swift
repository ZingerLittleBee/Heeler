import SwiftUI

struct EmptyStateActions<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 10) {
            content
        }
        .controlSize(.large)
        .frame(maxWidth: 280)
    }
}

struct EmptyStateButton: View {
    enum Prominence {
        case primary
        case secondary
    }

    let title: LocalizedStringKey
    let prominence: Prominence
    let action: () -> Void

    init(_ title: LocalizedStringKey, prominence: Prominence = .secondary, action: @escaping () -> Void) {
        self.title = title
        self.prominence = prominence
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity)
        }
        .modifier(EmptyStateButtonStyle(prominence: prominence))
        .hoverEffect(.highlight)
    }
}

private struct EmptyStateButtonStyle: ViewModifier {
    let prominence: EmptyStateButton.Prominence

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            switch prominence {
            case .primary: content.buttonStyle(.glassProminent)
            case .secondary: content.buttonStyle(.glass)
            }
        } else {
            switch prominence {
            case .primary: content.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            case .secondary: content.buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        }
    }
}
