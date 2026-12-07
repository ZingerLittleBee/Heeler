import SwiftUI

struct GlassButtonStyleModifier: ViewModifier {
    enum Prominence {
        case primary
        case secondary
    }

    let prominence: Prominence

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            switch prominence {
            case .primary:
                content.buttonStyle(.glassProminent)
            case .secondary:
                content.buttonStyle(.glass)
            }
        } else {
            switch prominence {
            case .primary:
                content.buttonStyle(.borderedProminent)
            case .secondary:
                content.buttonStyle(.bordered)
            }
        }
    }
}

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
    let systemImage: String?
    let prominence: UnavailableCapsuleStyle.Prominence
    let action: () -> Void
    @ScaledMetric(relativeTo: .callout) private var minimumWidth: CGFloat = 180

    init(
        _ title: LocalizedStringKey,
        systemImage: String? = nil,
        prominence: UnavailableCapsuleStyle.Prominence = .secondary,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.prominence = prominence
        self.action = action
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            glassButton
                .hoverEffect(.highlight)
        } else {
            Button(action: action) {
                buttonLabel
            }
            .buttonStyle(UnavailableCapsuleStyle(prominence: prominence))
            .hoverEffect(.highlight)
        }
    }

    @available(iOS 26.0, *)
    @ViewBuilder
    private var glassButton: some View {
        let base = Button(action: action) {
            buttonLabel
                .font(prominence == .primary ? .callout.weight(.semibold) : .callout.weight(.medium))
                .multilineTextAlignment(.center)
                .frame(minWidth: minimumWidth, maxWidth: .infinity)
        }
        .controlSize(.large)
        .buttonBorderShape(.capsule)

        switch prominence {
        case .primary:
            base.buttonStyle(.glassProminent)
        case .secondary:
            base.buttonStyle(.glass)
        }
    }

    @ViewBuilder
    private var buttonLabel: some View {
        if let systemImage {
            Label(title, systemImage: systemImage)
        } else {
            Text(title)
        }
    }
}

struct NoHostsEmptyActions: View {
    let onScanToPair: () -> Void
    let onAddManually: () -> Void
    let onSetupGuide: () -> Void
    var onTryDemo: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 16) {
            EmptyStateActions {
                EmptyStateButton(
                    "Scan to Pair",
                    systemImage: "qrcode.viewfinder",
                    prominence: .primary,
                    action: onScanToPair
                )
                EmptyStateButton(
                    "Add Manually",
                    prominence: .secondary,
                    action: onAddManually
                )
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) {
                    secondaryLinks
                }
                VStack(spacing: 10) {
                    secondaryLinks
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var secondaryLinks: some View {
        Button(action: onSetupGuide) {
            Text("Setup Guide")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .tint(.secondary)
        .hoverEffect(.highlight)

        if let onTryDemo {
            Button(action: onTryDemo) {
                Label("Try Demo", systemImage: "play.circle")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .tint(.secondary)
            .hoverEffect(.highlight)
        }
    }
}
