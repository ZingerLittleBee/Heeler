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

struct NoHostsEmptyActions: View {
    let onScanToPair: () -> Void
    let onAddManually: () -> Void
    let onSetupGuide: () -> Void
    var onTryDemo: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 14) {
            Button(action: onScanToPair) {
                Label("Scan to Pair", systemImage: "qrcode.viewfinder")
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .hoverEffect(.highlight)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) {
                    secondaryButtons
                }
                VStack(spacing: 12) {
                    secondaryButtons
                }
            }
            .font(.subheadline)

            if let onTryDemo {
                Button(action: onTryDemo) {
                    Label("Try Demo", systemImage: "play.circle")
                }
                .buttonStyle(.borderless)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .hoverEffect(.highlight)
                .padding(.top, 6)
            }
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var secondaryButtons: some View {
        Button("Add Manually", action: onAddManually)
            .buttonStyle(.borderless)
            .tint(.accentColor)
            .hoverEffect(.highlight)
        Button("Setup Guide", action: onSetupGuide)
            .buttonStyle(.borderless)
            .tint(.accentColor)
            .hoverEffect(.highlight)
    }
}
