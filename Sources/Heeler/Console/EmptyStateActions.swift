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
        Button(action: action) {
            EmptyStateButtonLabel(title: title, systemImage: systemImage, prominence: prominence)
        }
        .modifier(EmptyStateButtonStyle(prominence: prominence))
    }
}

struct EmptyStateMenu<Items: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let items: Items

    var body: some View {
        Menu {
            items
        } label: {
            EmptyStateButtonLabel(title: title, systemImage: nil, prominence: .secondary)
        }
        .menuStyle(.button)
        .modifier(EmptyStateButtonStyle(prominence: .secondary))
    }
}

private struct EmptyStateButtonLabel: View {
    let title: LocalizedStringKey
    let systemImage: String?
    let prominence: UnavailableCapsuleStyle.Prominence
    @ScaledMetric(relativeTo: .callout) private var minimumWidth: CGFloat = 180

    var body: some View {
        if #available(iOS 26.0, *) {
            label
                .font(prominence == .primary ? .callout.weight(.semibold) : .callout.weight(.medium))
                .multilineTextAlignment(.center)
                .frame(minWidth: minimumWidth, maxWidth: .infinity)
        } else {
            label
        }
    }

    @ViewBuilder
    private var label: some View {
        if let systemImage {
            Label(title, systemImage: systemImage)
        } else {
            Text(title)
        }
    }
}

private struct EmptyStateButtonStyle: ViewModifier {
    let prominence: UnavailableCapsuleStyle.Prominence

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .controlSize(.large)
                .buttonBorderShape(.capsule)
                .modifier(GlassButtonStyleModifier(prominence: prominence == .primary ? .primary : .secondary))
                .hoverEffect(.highlight)
        } else {
            content
                .buttonStyle(UnavailableCapsuleStyle(prominence: prominence))
                .hoverEffect(.highlight)
        }
    }
}

struct NoHostsEmptyActions: View {
    let onScanToPair: () -> Void
    let onAddManually: @MainActor (AddHostMethod) -> Void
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
                EmptyStateMenu(title: "Add Manually") {
                    AddHostMenuItems(onChoose: onAddManually)
                }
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
