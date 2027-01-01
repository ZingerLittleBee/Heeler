import SwiftUI

struct HostActionBar<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 6) {
            content
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
        .overlay(alignment: .top) {
            Divider()
        }
    }
}

struct HostActionBarButton: View {
    let title: String
    var isBusy = false
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isBusy { ProgressView() }
                Text(title)
            }
            .frame(maxWidth: .infinity)
        }
        .modifier(GlassButtonStyleModifier(prominence: .primary))
        .buttonBorderShape(.capsule)
        .controlSize(.large)
    }
}
