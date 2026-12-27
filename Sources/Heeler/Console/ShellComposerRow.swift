import SwiftUI
import UIKit
import HeelerCore
import HeelerDomain

struct ShellComposerRow: View {
    let draft: ShellComposerDraft
    let presentation: ShellComposerPresentation
    @Binding var isFocused: Bool
    let keyboardPresentation: AgentComposerKeyboardPresentation
    let isKeysShown: Bool
    let notice: String?
    let more: ShellTerminalMoreMenu
    let toggleKeys: () -> Void
    let useDirectInput: () -> Void
    let send: () -> Void
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let lineLimit = 4
    private static let fieldMinHeight: CGFloat = 36
    private static let fieldCornerRadius: CGFloat = 18

    var body: some View {
        VStack(spacing: 0) {
            if let notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .accessibilityIdentifier("shellTerminal.composerNotice")
            }
            HStack(alignment: .bottom, spacing: 0) {
                more
                directInputButton
                keysButton
                field
                AgentComposerSendButton(
                    isEnabled: presentation.canSend,
                    accessibilityHint: String(
                        localized: "Types the line into the terminal and presses Return"),
                    action: send)
                    .accessibilityIdentifier("shellTerminal.composerSend")
            }
        }
        .padding(.horizontal, 8)
        .background(alignment: .top) {
            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(height: 1 / max(displayScale, 1))
        }
        .background(Color(uiColor: .secondarySystemBackground))
        .onChange(of: presentation.isLockedForPassword) { _, locked in
            if locked { isFocused = false }
        }
    }

    private var field: some View {
        let _ = dynamicTypeSize
        return ZStack(alignment: .topLeading) {
            AgentComposerTextEditor(
                text: draft.text,
                selectedRange: draft.selection,
                onEdit: { draft.applyEditorDraft($0, selection: $1) },
                isFocused: $isFocused,
                keyboardPresentation: keyboardPresentation,
                lineLimit: Self.lineLimit,
                isMonospaced: true,
                draftLabel: String(localized: "Command to send to the terminal"),
                onHardwareReturn: { if presentation.canSend { send() } },
                onComposingChange: { _ in },
                isCommandLine: true)
                .allowsHitTesting(presentation.acceptsTyping)
                .accessibilityIdentifier("shellTerminal.composerField")
            if draft.text.isEmpty {
                Text(placeholder)
                    .font(Font(AgentComposerUITextView.typographyMetrics(for: .current).monoFont))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .padding(
                        .top,
                        AgentComposerUITextView.verticalTextInset(isMonospaced: true, traits: .current)
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: Self.fieldMinHeight, alignment: .topLeading)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(
            Color(uiColor: .tertiarySystemFill),
            in: .rect(cornerRadius: Self.fieldCornerRadius)
        )
        .padding(.vertical, 4)
        .padding(.horizontal, 4)
        .opacity(presentation.acceptsTyping ? 1 : 0.5)
        .accessibilityElement(children: .contain)
    }

    private var placeholder: String {
        presentation.acceptsTyping
            ? String(localized: "Type a command…")
            : String(localized: "Password prompt: use Fill Password")
    }

    private var directInputButton: some View {
        Button(action: useDirectInput) {
            Image(systemName: "terminal")
                .font(.system(size: ShellTerminalInputRow.glyphPointSize))
                .foregroundStyle(Color(uiColor: .label))
                .frame(
                    width: InputChromeLayout.shellAccessoryButtonWidth,
                    height: InputChromeLayout.shortcutRowHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Use Direct Input")
        .accessibilityHint("Goes back to typing straight into the terminal")
        .accessibilityIdentifier("shellTerminal.composerDirectInput")
    }

    private var keysButton: some View {
        Button(action: toggleKeys) {
            Image(systemName: isKeysShown ? "keyboard" : "keyboard.badge.ellipsis")
                .font(.system(size: ShellTerminalInputRow.glyphPointSize))
                .foregroundStyle(Color(uiColor: .label))
                .frame(
                    width: InputChromeLayout.shellAccessoryButtonWidth,
                    height: InputChromeLayout.shortcutRowHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isKeysShown ? String(localized: "Text") : String(localized: "Keys"))
        .accessibilityHint(
            isKeysShown
                ? String(localized: "Brings back the text keyboard for the field")
                : String(localized: "Shows the Keys keyboard: Esc, Tab, arrows and Ctrl keys"))
    }
}
