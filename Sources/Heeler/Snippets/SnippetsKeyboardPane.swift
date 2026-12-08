import SwiftUI
import HeelerCore

/// The Snippets pane inside the Keys keyboard: a single scrolling column, one
/// Snippet per row.
///
/// There is deliberately no search field here. A `UITextField` inside a
/// `UIInputView` becomes first responder by replacing the keyboard it lives
/// in, which would take the search field and the list it filters off screen
/// together. Search lives in the management sheet, where the responder
/// environment is ordinary.
struct SnippetsKeyboardPane: View {
    let store: SnippetStore
    let onSend: (Snippet) -> Void
    let onManage: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    if store.snippets.isEmpty {
                        emptyState
                    } else {
                        ForEach(store.snippets) { @Sendable snippet in
                            MainActorContent {
                                SnippetRowButton(snippet: snippet) { onSend(snippet) }
                            }
                            .contextMenu {
                                Button("Manage Snippets", systemImage: "slider.horizontal.3") {
                                    onManage()
                                }
                            }
                            Divider().padding(.leading, 16)
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)

            if !store.snippets.isEmpty {
                Divider()
                manageRow
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Text("No Snippets yet")
                .font(.subheadline.weight(.medium))
            Text("Keep the phrases you send an Agent over and over, one tap away.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("New Snippet", systemImage: "plus") { onManage() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity)
    }

    /// Pinned below the list rather than scrolling with it: with two Snippets
    /// it would otherwise sit halfway up an empty pane, and it would move every
    /// time the list grew. Not reachable behind an over-scroll gesture either,
    /// which would fire every time a fast flick overshoots the last Snippet.
    private var manageRow: some View {
        Button(action: onManage) {
            Label("Manage Snippets", systemImage: "slider.horizontal.3")
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
    }
}

/// One Snippet as a row: its Title on top and its text below, or just its
/// text when it has no Title and there is nothing to put on the first line.
struct SnippetRowButton: View {
    let snippet: Snippet
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(snippet.displayTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(snippet.displaySubtitle == nil ? 2 : 1)
                    .multilineTextAlignment(.leading)
                if let subtitle = snippet.displaySubtitle {
                    Text(subtitle)
                        .font(.caption)
                        .fontDesign(.monospaced)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(snippet.displayTitle)
        .accessibilityHint("Inserts this Snippet without sending it")
    }
}
