import SwiftUI
import UIKit
import HeelerCore
import HeelerDomain

extension EnvironmentValues {
    @Entry var blockedCardComposerButtons = ComposerButtonLayout.standard
}

struct BlockedAnswerEntry: View {
    struct Control {
        let title: String
        var isEnabled = true
        let action: () -> Void
    }

    let placeholder: String
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    let answerVoice: CardAnswerVoice
    var keyboardType: UIKeyboardType = .default
    var offersVoice = true
    var isHeld = false
    var stop: Control?
    var send: Control?

    @Environment(VoiceInputSession.self) private var voiceInput: VoiceInputSession?
    @Environment(\.blockedCardComposerButtons) private var buttonLayout
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVoiceSetupPresented = false
    @State private var explained: ComposerButton?

    private var voice: ComposerVoiceInput { answerVoice.voice }
    private var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var row: ComposerCardAnswerRow {
        ComposerCardAnswerRow(layout: buttonLayout, offersVoice: offersVoice && voiceInput != nil)
    }

    private var isCompactRow: Bool { verticalSizeClass == .compact }
    private var showsButtonRow: Bool { !row.isEmpty && !isCompactRow }
    private var showsInlineVoice: Bool { !row.isEmpty && isCompactRow }
    private var streamsWords: Bool {
        guard voiceInput != nil, offersVoice, voice.streams else { return false }
        switch voice.phase {
        case .starting, .recording, .transcribing: return true
        case .idle, .downloadingModel, .failed: return false
        }
    }

    private var showsWordsInField: Bool { streamsWords && showsButtonRow }
    private var showsRecorder: Bool { voiceInput != nil && offersVoice && voice.showsRecorder && !showsWordsInField }
    private var showsFailure: Bool { !showsRecorder && voice.failure != nil }
    private var showsBar: Bool { voiceInput != nil && voice.isBusy && !showsRecorder }

    var body: some View {
        let _ = bindVoice()
        VStack(alignment: .leading, spacing: 8) {
            if let voiceInput, showsFailure, let failure = voice.failure {
                ComposerVoiceFailureRow(
                    failure: failure,
                    retry: { voiceInput.retry(voice) },
                    openVoiceInputSettings: openVoiceSetup,
                    dismiss: { voice.dismissFailure() })
                    .fixedSize(horizontal: false, vertical: true)
            }
            ComposerOverlayReplacementLayout {
                VStack(alignment: .leading, spacing: 8) {
                    fieldRow
                    if showsButtonRow {
                        buttonRow
                        if let explained, case .unavailable(let reason) = ComposerCardAnswerRow.slot(
                            for: explained, offersVoice: true)
                        {
                            Label {
                                Text(verbatim: Self.message(for: reason))
                            } icon: {
                                Image(systemName: "info.circle")
                            }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("blocked.answer.reason")
                        }
                    }
                }
                .modifier(ComposerVoiceCover(isCovered: showsRecorder))
                if let voiceInput, showsRecorder {
                    recorder(voiceInput)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: showsRecorder)
        .modifier(ComposerVoiceSetupSheet(isPresented: $isVoiceSetupPresented))
        .onChange(of: showsRecorder) { _, shown in
            if shown { explained = nil }
        }
        .onChange(of: showsBar) { _, shown in
            if shown { explained = nil }
        }
    }

    private func bindVoice() {
        let binding = $text
        var deliver: (@MainActor () -> Void)?
        if let action = send?.action {
            deliver = { action() }
        }
        answerVoice.bind(
            read: { binding.wrappedValue }, write: { binding.wrappedValue = $0 }, send: deliver)
    }

    @ViewBuilder
    private var fieldRow: some View {
        if stop == nil && send == nil {
            HStack(spacing: 8) {
                field
                    .modifier(ComposerVoiceCover(isCovered: showsInlineVoice && showsBar))
                    .overlay {
                        if showsInlineVoice && showsBar {
                            ComposerVoiceBar(voice: voice) { voice.cancel() }
                        }
                    }
                if showsInlineVoice {
                    inlineVoiceButton
                }
            }
        } else if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 8) {
                field
                    .modifier(ComposerVoiceCover(isCovered: showsInlineVoice && showsBar))
                    .overlay {
                        if showsInlineVoice && showsBar {
                            ComposerVoiceBar(voice: voice) { voice.cancel() }
                        }
                    }
                HStack(spacing: 8) {
                    stopButton(fillsWidth: true)
                    if showsInlineVoice {
                        inlineVoiceButton
                    }
                    sendButton(fillsWidth: true)
                }
            }
        } else {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    stopButton(fillsWidth: false)
                    field
                }
                .modifier(ComposerVoiceCover(isCovered: showsInlineVoice && showsBar))
                .overlay {
                    if showsInlineVoice && showsBar {
                        ComposerVoiceBar(voice: voice) { voice.cancel() }
                    }
                }
                if showsInlineVoice {
                    inlineVoiceButton
                }
                sendButton(fillsWidth: false)
                    .modifier(ComposerVoiceCover(isCovered: showsInlineVoice && showsBar))
            }
        }
    }

    @ViewBuilder
    private var inlineVoiceButton: some View {
        if let voiceInput {
            ComposerVoiceButton(
                voice: voice, session: voiceInput, tint: ComposerControlStyle.secondaryTint,
                openSetup: openVoiceSetup)
                .disabled(isHeld)
        }
    }

    private var field: some View {
        ComposerOverlayReplacementLayout {
            BlockedTextField(
                placeholder: placeholder, text: $text, isFocused: isFocused, keyboardType: keyboardType,
                isVisuallyHidden: showsWordsInField)
                .disabled(isHeld)
            if showsWordsInField {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "pencil")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    ComposerLiveVoiceText(
                        draft: text, selection: NSRange(location: NSNotFound, length: 0), heard: voice.heard,
                        placeholder: String(localized: "Start speaking"), showsCaret: voice.isRecording)
                }
                .padding(.horizontal, BlockedCardStyle.rowInset)
                .padding(.vertical, 4)
                .frame(minHeight: 46)
                .fixedSize(horizontal: false, vertical: true)
                .background(ThemeVeil.control, in: BlockedCardStyle.shape)
                .overlay {
                    if isFocused.wrappedValue {
                        BlockedCardStyle.shape.strokeBorder(Color.accentColor, lineWidth: 1.5)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func stopButton(fillsWidth: Bool) -> some View {
        if let stop {
            Button(role: .destructive, action: stop.action) {
                Text(verbatim: stop.title)
                    .frame(maxWidth: fillsWidth ? .infinity : nil)
            }
                .buttonStyle(BlockedButtonStyle(tone: .destructive))
                .disabled(!stop.isEnabled)
                .accessibilityIdentifier("blocked.answer.stop")
        }
    }

    private func sendIsDisabled(_ send: Control) -> Bool {
        if showsWordsInField {
            return isHeld || !send.isEnabled || !voice.isRecording || (voice.heard.text.isEmpty && !hasText)
        }
        return isHeld || !send.isEnabled || !hasText || voice.blocksSend
    }

    @ViewBuilder
    private func sendButton(fillsWidth: Bool) -> some View {
        if let send {
            Button(action: sendAction(send)) {
                Text(verbatim: send.title)
                    .frame(maxWidth: fillsWidth ? .infinity : nil)
            }
                .buttonStyle(BlockedButtonStyle())
                .disabled(sendIsDisabled(send))
                .accessibilityIdentifier("blocked.answer.send")
        }
    }

    private func sendAction(_ send: Control) -> () -> Void {
        guard showsWordsInField, let voiceInput else { return send.action }
        return { answerVoice.sendVoice(using: voiceInput) }
    }

    private func recorder(_ voiceInput: VoiceInputSession) -> some View {
        ComposerLiveVoiceRecorder(
            voice: voice,
            draft: text,
            selection: NSRange(location: NSNotFound, length: 0),
            offersSend: send != nil,
            blocksSend: isHeld || send?.isEnabled == false,
            stop: { voiceInput.stop(voice) },
            send: { answerVoice.sendVoice(using: voiceInput) },
            downloadModel: { voiceInput.downloadModel(voice) },
            restart: { voiceInput.start(voice) },
            retry: { voiceInput.retry(voice) },
            openVoiceInputSettings: openVoiceSetup)
            .padding(.horizontal, BlockedCardStyle.rowInset - 4)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(ThemeVeil.control, in: BlockedCardStyle.shape)
            .disabled(isHeld)
    }

    private var buttonRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(row.left, id: \.button) { item in
                    control(item)
                        .modifier(ComposerVoiceCover(isCovered: showsBar))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay {
                if showsBar {
                    ComposerVoiceBar(voice: voice) { voice.cancel() }
                }
            }
            ForEach(row.right, id: \.button) { item in
                control(item)
                    .modifier(ComposerVoiceCover(isCovered: showsBar && item.slot != .voice))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("blocked.answer.buttons")
    }

    @ViewBuilder
    private func control(_ item: ComposerCardAnswerRow.Item) -> some View {
        switch item.slot {
        case .voice:
            if let voiceInput {
                ComposerVoiceButton(
                    voice: voice, session: voiceInput, tint: ComposerControlStyle.secondaryTint,
                    openSetup: openVoiceSetup)
                    .disabled(isHeld)
            }
        case .unavailable(let reason):
            dimmed(item.button, reason: reason)
        }
    }

    private func dimmed(_ button: ComposerButton, reason: ComposerCardAnswerRow.Reason) -> some View {
        let tint = ComposerControlStyle.secondaryTint
        let message = Self.message(for: reason)
        return Button {
            explained = explained == button ? nil : button
        } label: {
            Image(systemName: button.systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(tint.opacity(0.14), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .opacity(0.38)
        .accessibilityLabel(Text(verbatim: button.title))
        .accessibilityHint(Text(verbatim: message))
        .accessibilityValue(Text("Unavailable"))
        .accessibilityIdentifier("blocked.answer.\(button.rawValue)")
    }

    static func message(for reason: ComposerCardAnswerRow.Reason) -> String {
        switch reason {
        case .attachments: String(localized: "Files can't be attached to an answer yet.")
        case .commandMode: String(localized: "Command Mode is for messages, not answers.")
        case .links: String(localized: "Links go with a message, not an answer.")
        case .sendTo: String(localized: "Send To is for messages, not answers.")
        case .notForAnswers: String(localized: "This button works on messages, not answers.")
        }
    }

    private func openVoiceSetup() {
        isFocused.wrappedValue = false
        isVoiceSetupPresented = true
    }
}
