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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let lineLimit = 4

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                field
                if let notice {
                    Label(notice, systemImage: "exclamationmark.bubble")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(6)
                        .accessibilityIdentifier("shellTerminal.composerNotice")
                }
                HStack(spacing: 8) {
                    more
                    Spacer(minLength: 0)
                    AgentComposerSendButton(
                        isEnabled: presentation.canSend,
                        accessibilityHint: String(
                            localized: "Types the line into the terminal and presses Return"),
                        action: send)
                        .accessibilityIdentifier("shellTerminal.composerSend")
                }
            }
            .padding(EdgeInsets(top: 12, leading: 12, bottom: 8, trailing: 12))
            strip
        }
        .modifier(ComposerCardSurface(isGlass: false))
        .clipShape(.rect(cornerRadius: ComposerCardSurface.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: ComposerCardSurface.cornerRadius, style: .continuous)
                .stroke(ComposerCardSurface.restingStroke, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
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
            switchKeyboard: toggleKeys,
            modeControl: .init(
                systemImage: "rectangle.bottomhalf.inset.filled",
                accessibilityLabel: AgentDirectInputPresentation.hideComposerAccessibilityLabel,
                accessibilityHint: String(localized: "Goes back to typing straight into the terminal"),
                action: useDirectInput))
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
        .frame(minHeight: 36, alignment: .topLeading)
        .opacity(presentation.acceptsTyping ? 1 : 0.5)
        .accessibilityElement(children: .contain)
    }

    private var placeholder: String {
        presentation.acceptsTyping
            ? String(localized: "Type a command…")
            : String(localized: "Password prompt: use Fill Password")
    }
}
