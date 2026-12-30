import SwiftUI
import UIKit
import HeelerCore
import HeelerDomain
import HeelerExtensionCore

struct ShellComposerRow: View {
    let draft: ShellComposerDraft
    let presentation: ShellComposerPresentation
    @Binding var isFocused: Bool
    let keyboardPresentation: AgentComposerKeyboardPresentation
    let isKeysShown: Bool
    let isKeyboardUp: Bool
    let notice: String?
    let more: ShellTerminalMoreMenu
    var buttonLayout = ComposerButtonLayout.standard
    var sendTo: (@MainActor () -> AgentComposerSendTo?)? = nil
    var keyboardInset: TerminalKeyboardInset? = nil
    let toggleKeys: () -> Void
    let toggleKeyboard: () -> Void
    let useDirectInput: () -> Void
    let send: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(VoiceInputSession.self) private var voiceInput: VoiceInputSession?
    @State private var sendToModel = ShellComposerSendToModel()
    @State private var isVoiceSetupPresented = false
    @ScaledMetric(relativeTo: .body) private var pickerRowHeight = SendToPickerPresentation.rowHeight

    private static let lineLimit = 4

    var body: some View {
        let sendTo = self.sendTo?()
        return VStack(spacing: 0) {
            if let sendTo, let line = sendToModel.line(for: draft) {
                sendToLine(line, sendTo)
            }
            ComposerOverlayReplacementLayout {
                inputArea(sendTo: sendTo)
                if let liveRecorder {
                    liveRecorder
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .background(Color.black.opacity(0.001))
                        .contentShape(Rectangle())
                        .transition(.opacity)
                }
            }
            .animation(
                reduceMotion ? nil : .spring(response: 0.266, dampingFraction: 1), value: showsLiveRecorder)
            .padding(EdgeInsets(top: 12, leading: 12, bottom: 8, trailing: 12))
            strip
        }
        .modifier(ComposerCardSurface(isGlass: false))
        .clipShape(.rect(cornerRadius: ComposerCardSurface.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: ComposerCardSurface.cornerRadius, style: .continuous)
                .stroke(
                    draft.voice.isInRecordingMode
                        ? Color(uiColor: .systemRed) : ComposerCardSurface.restingStroke,
                    lineWidth: 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: draft.voice.isInRecordingMode)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .modifier(ComposerVoiceSetupSheet(isPresented: $isVoiceSetupPresented))
        .sheet(isPresented: pickerShown(asPopover: false), onDismiss: pickerDidClose) { picker(sendTo) }
        .onChange(of: sendToModel.isPickerShown) { _, isShown in
            if !isShown { pickerWillClose() }
        }
        .task(id: sendToModel.noticeSerial) {
            let serial = sendToModel.noticeSerial
            guard let lifetime = sendToModel.noticeLifetime else { return }
            try? await Task.sleep(for: lifetime)
            guard !Task.isCancelled else { return }
            sendToModel.lifetimeEnded(serial: serial)
        }
        .onChange(of: draft.text) { _, text in sendToModel.draftDidChange(text) }
        .onChange(of: draft.voiceFocusRequests) { _, _ in
            if presentation.acceptsTyping { isFocused = true }
        }
        .onChange(of: !presentation.acceptsTyping, initial: true) { _, locked in
            draft.setPasswordLock(locked)
            if locked {
                isFocused = false
                sendToModel.isPickerShown = false
            }
        }
        .onChange(of: isFocused) { _, focused in
            if focused, !presentation.acceptsTyping { isFocused = false }
        }
        .onDisappear {
            keyboardInset?.leaveSheet(keyboardReturns: false)
            draft.voice.composerDidLeaveScreen()
        }
    }

    private func inputArea(sendTo: AgentComposerSendTo?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            field
            if let notice {
                Label(notice, systemImage: "exclamationmark.bubble")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(6)
                    .accessibilityIdentifier("shellTerminal.composerNotice")
            }
            if let voiceInput, !showsLiveRecorder, let failure = draft.voice.failure {
                ComposerVoiceFailureRow(
                    failure: failure,
                    retry: { voiceInput.retry(draft.voice) },
                    openVoiceInputSettings: { isVoiceSetupPresented = true },
                    dismiss: { draft.voice.dismissFailure() })
            }
            buttons(sendTo: sendTo)
                .modifier(ComposerVoiceCover(isCovered: showsLiveRecorder))
        }
    }

    private func buttons(sendTo: AgentComposerSendTo?) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                more
                if buttonLayout.left.contains(.sendTo) { sendToButton(sendTo) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(ComposerVoiceCover(isCovered: isVoiceBarShown))
            .overlay {
                if isVoiceBarShown { ComposerVoiceBar(voice: draft.voice) { draft.voice.cancel() } }
            }
            ForEach(buttonLayout.right.filter { $0 == .sendTo || $0 == .voice }, id: \.self) { button in
                if button == .voice {
                    voiceButton
                } else {
                    sendToButton(sendTo)
                        .modifier(ComposerVoiceCover(isCovered: isVoiceBarShown))
                }
            }
            AgentComposerSendButton(
                isEnabled: presentation.canSend && (!presentation.sendsToAgent || sendTo != nil),
                accessibilityHint: presentation.sendsToAgent
                    ? String(localized: "Sends the message to the chosen Agent")
                    : String(localized: "Types the line into the terminal and presses Return"),
                action: activate)
                .accessibilityIdentifier("shellTerminal.composerSend")
                .modifier(ComposerVoiceCover(isCovered: isVoiceBarShown))
        }
    }

    private func activate() {
        guard !presentation.isLockedForPassword else { return }
        if presentation.sendsToAgent, !draft.isLockedForPassword {
            guard let target = draft.recipientForSend, let sendTo = self.sendTo?() else { return }
            Task { await sendToModel.send(draft, via: sendTo, to: target) }
        } else {
            send()
        }
    }

    @ViewBuilder
    private var voiceButton: some View {
        if let voiceInput {
            ComposerVoiceButton(
                voice: draft.voice, session: voiceInput, tint: ComposerControlStyle.secondaryTint
            ) {
                isVoiceSetupPresented = true
            }
            .disabled(!presentation.offersVoice)
            .opacity(presentation.offersVoice ? 1 : 0.38)
        }
    }

    private func sendToButton(_ sendTo: AgentComposerSendTo?) -> some View {
        ComposerSendToButton(
            isActive: draft.recipient != nil,
            recipientName: draft.recipient?.name,
            isEnabled: sendTo != nil && presentation.offersSendTo,
            identifier: "shellTerminal.composerSendTo",
            action: openPicker)
            .popover(isPresented: pickerShown(asPopover: true), arrowEdge: .bottom) {
                picker(sendTo).onDisappear(perform: pickerDidClose)
            }
    }

    private func sendToLine(
        _ line: (phase: ComposerSendToLine.Phase, target: SendToTarget), _ sendTo: AgentComposerSendTo
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ComposerSendToLine(
                phase: line.phase, target: line.target, rows: sendTo.rows,
                change: openPicker,
                open: { sendTo.open(line.target.id) },
                dismiss: { sendToModel.dismissLine(of: draft) })
                .fixedSize(horizontal: false, vertical: true)
            if line.phase == .failed, case .failed(_, let reason) = sendToModel.notice {
                Text(verbatim: reason)
                    .font(.footnote)
                    .foregroundStyle(.errorInk)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(EdgeInsets(top: 4, leading: 16, bottom: 0, trailing: 16))
                    .accessibilityIdentifier("shellTerminal.composerSendToFailure")
            }
        }
        .padding(.top, 10)
        .transition(.opacity)
    }

    private var isVoiceBarShown: Bool {
        voiceInput != nil && draft.voice.isBusy && !draft.voice.showsRecorder
    }

    private var showsLiveRecorder: Bool { liveRecorder != nil }

    private var liveRecorder: AnyView? {
        guard let voiceInput, draft.voice.showsRecorder else { return nil }
        return AnyView(
            ComposerLiveVoiceRecorder(
                voice: draft.voice,
                draft: draft.text,
                selection: draft.selection,
                stop: { voiceInput.stop(draft.voice) },
                send: { draft.sendVoice(using: voiceInput, deliver: activate) },
                downloadModel: { voiceInput.downloadModel(draft.voice) },
                restart: { voiceInput.start(draft.voice) },
                retry: { voiceInput.retry(draft.voice) },
                openVoiceInputSettings: { isVoiceSetupPresented = true }))
    }

    private func pickerShown(asPopover: Bool) -> Binding<Bool> {
        Binding {
            sendToModel.isPickerShown && sendToModel.pickerPresentation?.isPopover == asPopover
        } set: { isShown in
            if !isShown { sendToModel.isPickerShown = false }
        }
    }

    @ViewBuilder
    private func picker(_ sendTo: AgentComposerSendTo?) -> some View {
        if let sendTo, let presentation = sendToModel.pickerPresentation {
            SendToPicker(
                presentation: presentation, hostName: sendTo.hostName, rows: sendTo.rows,
                selectedID: draft.recipient?.id,
                pick: { sendToModel.picked($0, for: draft) },
                cancel: { sendToModel.isPickerShown = false })
        }
    }

    private func openPicker() {
        guard presentation.offersSendTo, let sendTo = self.sendTo?(), sendToModel.sendingTo == nil,
              !sendToModel.isPickerShown else { return }
        let window = keyboardInset?.windowMetrics
        sendToModel.pickerPresentation = SendToPickerPresentation(
            isPopover: UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular,
            rowCount: sendTo.targets.count, rowHeight: pickerRowHeight,
            windowHeight: window?.height ?? 800,
            covering: isKeysShown ? (keyboardInset?.height ?? 0) : max(0, (window?.keyboard ?? 0) - 8))
        sendToModel.returnsFocusFromPicker = isFocused
        keyboardInset?.holdUnderSheet()
        sendToModel.isPickerShown = true
    }

    private func pickerWillClose() {
        guard sendToModel.returnsFocusFromPicker else { return }
        sendToModel.returnsFocusFromPicker = false
        guard presentation.acceptsTyping else {
            keyboardInset?.leaveSheet(keyboardReturns: false)
            return
        }
        let keptFocus = isFocused
        isFocused = true
        keyboardInset?.leaveSheet(keyboardReturns: !keptFocus)
    }

    private func pickerDidClose() {
        keyboardInset?.leaveSheet(keyboardReturns: false)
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
                onHardwareReturn: { if presentation.canSend { activate() } },
                onComposingChange: { draft.setEditorComposing($0) },
                isCommandLine: true,
                isEditable: presentation.acceptsTyping)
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
        if presentation.returnIsPending {
            return String(localized: "Password entered, press Return")
        }
        return presentation.acceptsTyping
            ? String(localized: "Type a command…")
            : String(localized: "Password prompt: use Fill Password")
    }
}
