import SwiftUI
import UIKit
import HeelerCore

@MainActor
@Observable
final class ShellTerminalPasswordPrompts {
    private(set) var offered: TerminalPasswordPrompt?
    private(set) var showsEnteredNotice = false

    @ObservationIgnored private var viewport = ""
    @ObservationIgnored private var filledLines: [String]?

    var onScreen: TerminalPasswordPrompt? { TerminalPasswordPrompt(viewport: viewport) }

    func viewportDidChange(_ text: String) {
        viewport = text
        if let filledLines {
            let lines = TerminalPasswordPrompt.textLines(of: text)
            guard !Self.isSameScreen(filled: filledLines, current: lines) else { return }
            self.filledLines = nil
            if showsEnteredNotice { showsEnteredNotice = false }
        }
        let prompt = TerminalPasswordPrompt(viewport: text)
        if prompt != offered { offered = prompt }
    }

    func didFill() {
        filledLines = TerminalPasswordPrompt.textLines(of: viewport)
        if offered != nil { offered = nil }
        if !showsEnteredNotice { showsEnteredNotice = true }
    }

    func didSendInput(_ data: Data) {
        guard showsEnteredNotice, Self.submitsOrCancelsPassword(data) else { return }
        showsEnteredNotice = false
    }

    func reset() {
        viewport = ""
        filledLines = nil
        if offered != nil { offered = nil }
        if showsEnteredNotice { showsEnteredNotice = false }
    }

    static func isSameScreen(filled: [String], current: [String]) -> Bool {
        if current.count == filled.count {
            return current == filled
        }
        if filled.isEmpty || current.isEmpty {
            return false
        }
        if current.count < filled.count {
            return filled.suffix(current.count).elementsEqual(current)
        }
        return current.suffix(filled.count).elementsEqual(filled)
            && !current.prefix(filled.count).elementsEqual(filled)
    }

    private static func submitsOrCancelsPassword(_ data: Data) -> Bool {
        data.contains { $0 == 0x0D || $0 == 0x0A || $0 == 0x03 || $0 == 0x04 }
    }
}

/// One opening of the password sheet.
struct ShellTerminalPasswordRequest: Identifiable {
    let id = UUID()
    /// The prompt on screen when the sheet opened; nil when there was none.
    let prompt: TerminalPasswordPrompt?
}

/// Floats over the terminal's bottom trailing corner while a password prompt
/// is on screen, in the terminal's own colours like the other floating
/// controls.
struct ShellTerminalPasswordButton: View {
    let palette: TerminalThemePalette
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Fill Password", systemImage: "key.fill")
                .font(.subheadline.weight(.semibold))
                .labelStyle(ShellTerminalPasswordButtonLabelStyle())
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background { TerminalFloatingControlBackground(palette: palette) }
                // The capsule is 36 points tall; the touch area is not.
                .padding(.vertical, 4)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.foreground)
        .hoverEffect(.highlight)
        .accessibilityHint("Opens a secure field for the password prompt on screen")
    }
}

private struct ShellTerminalPasswordButtonLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 7) {
            configuration.icon.foregroundStyle(.tint)
            configuration.title
        }
    }
}

struct ShellTerminalPasswordEnteredNotice: View {
    let palette: TerminalThemePalette

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Password entered, press Return")
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 36)
        .background { TerminalFloatingControlBackground(palette: palette) }
        .padding(.vertical, 4)
        .foregroundStyle(palette.foreground)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("shellTerminal.passwordEnteredNotice")
    }
}

/// A secure field that iOS Password AutoFill can fill, whose text goes into
/// the terminal without Return (`TerminalInputController.insertSecret`).
/// The text lives only in this view's state and leaves with it.
struct ShellTerminalPasswordSheet: View {
    let prompt: TerminalPasswordPrompt?
    let canInsert: Bool
    /// Returns whether the password reached the terminal.
    let onInsert: (String) -> Bool
    let onCancel: () -> Void

    @State private var password = ""
    @State private var isRevealed = false
    @State private var insertError: String?
    /// Just tall enough for the field and its notes, so the terminal's
    /// prompt stays in sight above the sheet and the keyboard. Larger text
    /// scrolls the form.
    @ScaledMetric(relativeTo: .body) private var sheetHeight: CGFloat = 230

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 8) {
                        ShellTerminalPasswordField(
                            text: $password, isRevealed: isRevealed, onSubmit: insert)
                        revealButton
                    }
                } header: {
                    if let prompt {
                        Text(verbatim: prompt.line)
                            .font(.system(.footnote, design: .monospaced))
                            .textCase(nil)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                } footer: {
                    if let insertError {
                        Label(insertError, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("shellTerminal.passwordInsertError")
                    } else {
                        Text(footer)
                    }
                }
            }
            .onChange(of: password) { _, _ in
                if insertError != nil { insertError = nil }
            }
            .navigationTitle("Password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel, action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Insert", action: insert)
                        .disabled(password.isEmpty || !canInsert)
                }
            }
        }
        .presentationDetents([.height(sheetHeight)])
    }

    private var revealButton: some View {
        Button {
            isRevealed.toggle()
        } label: {
            Image(systemName: isRevealed ? "eye.slash" : "eye")
                .foregroundStyle(Color.secondary)
                .frame(width: 32, height: 32)
                .contentShape(.rect)
        }
        // Borderless, or the whole row would be the button.
        .buttonStyle(.borderless)
        .accessibilityLabel(
            isRevealed ? String(localized: "Hide Password") : String(localized: "Show Password"))
    }

    private var footer: String {
        if !canInsert {
            String(localized: "The terminal isn’t ready for input.")
        } else if prompt == nil {
            String(localized: "No password prompt is on screen. If nothing is asking for one, the password will show in the terminal. It’s typed in without Return.")
        } else {
            String(localized: "The password is typed in without Return. Press Return in the terminal to submit it.")
        }
    }

    private func insert() {
        guard !password.isEmpty else { return }
        guard canInsert else {
            showInsertError(
                String(localized: "Couldn’t enter the password. Check that the terminal is connected and try again."))
            return
        }
        if onInsert(password) {
            insertError = nil
            password = ""
        } else if password.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            showInsertError(
                String(localized: "Couldn’t enter the password. Remove line breaks or control characters and try again."))
        } else {
            showInsertError(
                String(localized: "Couldn’t enter the password. Check that the terminal is connected and try again."))
        }
    }

    private func showInsertError(_ message: String) {
        insertError = message
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        AccessibilityNotification.Announcement(message).post()
    }
}

/// The sheet's password field. One UIKit text field rather than SwiftUI's
/// `SecureField` and `TextField`, so showing the password keeps the same
/// field, keyboard and AutoFill bar, and nothing rewrites what is typed
/// while it shows: SwiftUI's `TextField` turned `"`, `--` and `'` into
/// smart quotes and a dash, which changes the password.
struct ShellTerminalPasswordField: UIViewRepresentable {
    @Binding var text: String
    let isRevealed: Bool
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> ShellTerminalPasswordTextField {
        let field = ShellTerminalPasswordTextField()
        field.placeholder = String(localized: "Password")
        field.textContentType = .password
        field.isSecureTextEntry = !isRevealed
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.returnKeyType = .done
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.delegate = context.coordinator
        field.addTarget(
            context.coordinator, action: #selector(Coordinator.textDidChange(_:)),
            for: .editingChanged)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: ShellTerminalPasswordTextField, context: Context) {
        context.coordinator.parent = self
        if field.text != text {
            field.text = text
            field.undoManager?.removeAllActions()
        }
        if field.isSecureTextEntry == isRevealed { field.setSecure(!isRevealed) }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize, uiView: ShellTerminalPasswordTextField, context: Context
    ) -> CGSize? {
        CGSize(
            width: proposal.width ?? uiView.intrinsicContentSize.width,
            height: uiView.intrinsicContentSize.height)
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: ShellTerminalPasswordField

        init(_ parent: ShellTerminalPasswordField) {
            self.parent = parent
        }

        @objc func textDidChange(_ field: UITextField) {
            parent.text = field.text ?? ""
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.onSubmit()
            return false
        }
    }
}

final class ShellTerminalPasswordTextField: UITextField {
    private var hasTakenFocus = false

    /// Takes the keyboard as the sheet presents, once.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !hasTakenFocus else { return }
        hasTakenFocus = true
        holdingViewChainUntilNextTurn { _ = becomeFirstResponder() }
    }

    /// Hiding the text again while editing would make the next keystroke
    /// replace all of it, as a secure field does when editing begins. Typing
    /// the text back in counts as that keystroke, so the next one appends.
    func setSecure(_ secure: Bool) {
        isSecureTextEntry = secure
        guard secure, isFirstResponder, let text, !text.isEmpty else { return }
        self.text = ""
        undoManager?.removeAllActions()
        insertText(text)
    }
}
