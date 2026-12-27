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
    let isKeyboardUp: Bool
    let notice: String?
    let more: ShellTerminalMoreMenu
    let toggleKeys: () -> Void
    let toggleKeyboard: () -> Void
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
                field
                AgentComposerSendButton(
                    isEnabled: presentation.canSend,
                    accessibilityHint: String(
                        localized: "Types the line into the terminal and presses Return"),
                    action: send)
                    .accessibilityIdentifier("shellTerminal.composerSend")
            }
            .padding(.horizontal, 8)
            strip
        }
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

    private var strip: some View {
        TerminalAgentSwitcherRow(
            switcher: nil,
            isKeyboardUp: isKeyboardUp,
            toggleKeyboard: toggleKeyboard,
            isToolsKeyboardPresented: isKeysShown,
            switchKeyboard: isKeyboardUp ? toggleKeys : nil,
            modeControl: .init(
                systemImage: "rectangle.bottomhalf.inset.filled",
                accessibilityLabel: AgentDirectInputPresentation.hideComposerAccessibilityLabel,
                accessibilityHint: String(localized: "Goes back to typing straight into the terminal"),
                action: useDirectInput),
            leading: AnyView(more.padding(.leading, 8)))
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
}
