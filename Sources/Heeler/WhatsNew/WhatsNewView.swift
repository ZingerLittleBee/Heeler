import SwiftUI
import HeelerCore

@MainActor
final class WhatsNewConsoleActions {
    var perform: (WhatsNewAction) -> Void = { _ in }
}

extension EnvironmentValues {
    @Entry var whatsNewActions: WhatsNewConsoleActions? = nil
}

struct WhatsNewSettingsLink: View {
    static let unseenLabel = String(
        localized: "What's New unseen mark", defaultValue: "New",
        comment: "VoiceOver label of the dot on a What's New highlight not yet seen")

    let store: WhatsNewStore

    var body: some View {
        NavigationLink {
            WhatsNewView(store: store)
        } label: {
            LabeledContent {
                if store.hasUnseen {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 10, height: 10)
                        .accessibilityLabel(WhatsNewSettingsLink.unseenLabel)
                }
            } label: {
                Label(String(localized: "What's New", comment: "Settings row and page listing new features"), systemImage: "megaphone")
            }
        }
        .accessibilityIdentifier("settings.whatsNew")
    }
}

struct WhatsNewView: View {
    let store: WhatsNewStore

    @State private var showsAll = false

    private var offersFilter: Bool {
        !store.relevantHighlights.isEmpty && store.relevantHighlights.count < store.highlights.count
    }

    private var shown: [WhatsNewHighlight] {
        showsAll || store.relevantHighlights.isEmpty ? store.highlights : store.relevantHighlights
    }

    private var versions: [String] {
        shown.map(\.version).reduce(into: []) { versions, version in
            if !versions.contains(version) { versions.append(version) }
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if offersFilter {
                    Picker(selection: $showsAll) {
                        Text("For You", comment: "What's New filter: highlights that apply to this user's Hosts").tag(false)
                        Text("All").tag(true)
                    } label: {
                        Text("Show")
                    }
                    .pickerStyle(.segmented)
                    .padding(.bottom, 6)
                }
                ForEach(versions, id: \.self) { version in
                    Text("Heeler \(version)", comment: "What's New section heading; the argument is a version number")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(shown.filter { $0.version == version }) { highlight in
                        NavigationLink {
                            WhatsNewDetailView(store: store, highlight: highlight)
                        } label: {
                            WhatsNewCard(highlight: highlight, isUnseen: store.isUnseen(highlight))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
        .readableColumnPage()
        .navigationTitle(String(localized: "What's New", comment: "Settings row and page listing new features"))
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { store.markSeen(shown.map(\.id)) }
    }
}

private struct WhatsNewCard: View {
    let highlight: WhatsNewHighlight
    let isUnseen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WhatsNewMediaView(media: highlight.media, isActive: false, cornerRadius: 0)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(highlight.title)
                        .font(.headline)
                    if isUnseen {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 8, height: 8)
                            .accessibilityLabel(WhatsNewSettingsLink.unseenLabel)
                    }
                }
                Text(highlight.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

struct WhatsNewDetailView: View {
    let store: WhatsNewStore
    let highlight: WhatsNewHighlight

    @Environment(\.whatsNewActions) private var actions
    @Environment(\.openURL) private var openURL
    @State private var isVisible = false
    @ScaledMetric(relativeTo: .footnote) private var stepBadgeSize: CGFloat = 24

    private var action: WhatsNewAction? {
        switch highlight.action {
        case .resumeConversation, .browseByGroup:
            actions != nil && highlight.isRelevant(in: store.context) ? highlight.action : nil
        case .openURL, nil:
            highlight.action
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                WhatsNewMediaView(media: highlight.media, isActive: isVisible, cornerRadius: 22)
                Text("Heeler \(highlight.version)", comment: "What's New section heading; the argument is a version number")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 20)
                Text(highlight.title)
                    .font(.title.bold())
                    .padding(.top, 2)
                    .accessibilityAddTraits(.isHeader)
                Text(highlight.summary)
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
                if !highlight.steps.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(highlight.steps.enumerated()), id: \.offset) { index, step in
                            HStack(alignment: .top, spacing: 12) {
                                Text(index + 1, format: .number)
                                    .font(.footnote.weight(.bold))
                                    .monospacedDigit()
                                    .frame(width: stepBadgeSize, height: stepBadgeSize)
                                    .background(Color(.tertiarySystemFill), in: Circle())
                                Text(step)
                                    .font(.subheadline)
                                    .padding(.top, 3)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(.top, 18)
                }
                if let action {
                    Button {
                        perform(action)
                    } label: {
                        Text(action.title).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.top, 24)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .readableColumnPage()
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            isVisible = true
            store.markSeen([highlight.id])
        }
        .onDisappear { isVisible = false }
    }

    private func perform(_ action: WhatsNewAction) {
        switch action {
        case .resumeConversation, .browseByGroup: actions?.perform(action)
        case .openURL(let url): openURL(url)
        }
    }
}
