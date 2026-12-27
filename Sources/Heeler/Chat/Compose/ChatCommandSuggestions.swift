import SwiftUI
import HeelerChatCore

/// Chat's `/` menu above the Composer's text: the commands and skills a
/// leading `/` matches. Tapping one completes it in the draft and sends
/// nothing; an unavailable one stays visible but cannot be picked.
struct ChatCommandSuggestions: View {
    let commands: [ChatCommand]
    let showsTitle: Bool
    let onSelect: (ChatCommand) -> Void
    let onDismiss: () -> Void

    var body: some View {
        ComposerSuggestionList(
            title: "Commands", dismissLabel: "Dismiss Commands", showsTitle: showsTitle, onDismiss: onDismiss
        ) {
            EmptyView()
        } rows: {
            ForEach(commands) { @Sendable command in
                MainActorContent {
                    row(for: command)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Commands")
        .accessibilityIdentifier("chat.command-menu")
    }

    private func row(for command: ChatCommand) -> some View {
        Button {
            onSelect(command)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text("/\(command.name)")
                    .font(.subheadline.weight(.medium))
                    .fontDesign(.monospaced)
                    .foregroundStyle(command.isEnabled ? .primary : .secondary)
                    .lineLimit(1)
                if let summary = command.isEnabled ? command.summary : String(localized: "Available once the Agent is idle") {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!command.isEnabled)
        .accessibilityLabel("/\(command.name)")
        .accessibilityHint("Completes the command without sending it")
    }
}
