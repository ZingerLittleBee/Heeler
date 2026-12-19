import HeelerChatCore
import HeelerDomain
import SwiftUI
import UIKit

struct ChatSideChatPanel: View {
    let thread: ChatSideChat
    let isAgentWorking: Bool
    let heldReason: String?
    let isSending: Bool
    @Binding var draft: String
    let notice: String?
    let focusesOnAppear: Bool
    let voice: ComposerVoiceInput
    let send: (String) -> Void
    let stop: () -> Void
    let clear: () -> Void
    let collapse: () -> Void

    @FocusState private var isFieldFocused: Bool
    @State private var isVoiceSetupPresented = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(VoiceInputSession.self) private var voiceInput: VoiceInputSession?

    private static let cornerRadius: CGFloat = 24

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        VStack(spacing: 0) {
            header
            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(height: 1 / 3)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            inputBar
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.94), in: shape)
        .headerGlass(in: shape)
        .clipShape(shape)
        .overlay { shape.stroke(Color.secondary.opacity(0.2), lineWidth: 1) }
        .shadow(color: .black.opacity(0.22), radius: 28, y: 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.side-chat.panel")
        .onAppear {
            voice.onTranscript = landVoiceText
            if focusesOnAppear, heldReason == nil { isFieldFocused = true }
        }
        .onDisappear {
            voice.composerDidLeaveScreen()
        }
        .sheet(isPresented: $isVoiceSetupPresented) {
            if let voiceInput {
                NavigationStack {
                    VoiceInputSettingsView(settings: voiceInput.settings, isSheet: true)
                }
            }
        }
    }

    private func landVoiceText() {
        guard let landed = voice.takeDraftText() else { return }
        if !landed.text.isEmpty {
            draft += VoiceInputSpacing.fitted(landed.text, after: draft.last, before: nil)
        }
        if landed.sends {
            if canSend {
                let question = draft
                isFieldFocused = false
                send(question)
            }
        } else if voice.streams, !landed.text.isEmpty, heldReason == nil {
            isFieldFocused = true
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: ChatSideChatButton.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 32, height: 32)
                .background(Color.accentColor.opacity(0.14), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Side Chat")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 5) {
                    Circle()
                        .fill(
                            isAgentWorking
                                ? Color(uiColor: AgentStatusPalette.yellow) : Color(uiColor: .tertiaryLabel)
                        )
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text("Won't interrupt the Agent")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            if !thread.isEmpty {
                moreMenu
            }
            Button(action: collapse) {
                circleGlyph("chevron.down")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Collapse Side Chat"))
            .accessibilityIdentifier("chat.side-chat.collapse")
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
    }

    private var moreMenu: some View {
        Menu {
            if showsStop {
                Button(action: stop) {
                    Label("Stop Answering", systemImage: "stop.circle")
                }
            }
            if let answer = thread.lastAnswer {
                Button {
                    UIPasteboard.general.string = answer
                } label: {
                    Label("Copy Last Answer", systemImage: "doc.on.doc")
                }
            }
            Divider()
            Button(role: .destructive, action: clear) {
                Label("Clear Side Chat", systemImage: "trash")
            }
            .disabled(isSending)
        } label: {
            circleGlyph("ellipsis")
        }
        .accessibilityLabel(Text("More"))
        .accessibilityIdentifier("chat.side-chat.more")
    }

    private func circleGlyph(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.secondary)
            .frame(width: 30, height: 30)
            .background(Color.secondary.opacity(0.14), in: Circle())
            .frame(width: 40, height: 40)
            .contentShape(.rect)
    }

    @ViewBuilder
    private var content: some View {
        if thread.isEmpty {
            emptyState
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(thread.entries.enumerated()), id: \.element.id) { index, entry in
                            ChatSideChatEntryView(entry: entry)
                                .id(entry.id)
                                .accessibilityIdentifier("chat.side-chat.entry.\(index)")
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .defaultScrollAnchor(.bottom)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: thread.entries.last.map(scrollKey)) { _, _ in
                    scrollToLast(proxy)
                }
            }
        }
    }

    private func scrollToLast(_ proxy: ScrollViewProxy) {
        guard let last = thread.entries.last else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            proxy.scrollTo(last.id, anchor: .bottom)
        }
    }

    private func scrollKey(_ entry: ChatSideChat.Entry) -> String {
        "\(entry.id)-\(entry.answer?.count ?? -1)-\(entry.state.isActive)"
    }

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 14) {
                if !isFieldFocused {
                    Image(systemName: ChatSideChatButton.symbol)
                        .font(.system(size: 30))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                Text("Ask about this task without interrupting the Agent.")
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.center)
                Text("Answers stay here and never join the conversation.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                VStack(spacing: 8) {
                    suggestion(String(localized: "What has changed so far?"))
                    suggestion(String(localized: "What are you working on right now?"))
                }
                .padding(.top, 6)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center)
    }

    private func suggestion(_ text: String) -> some View {
        Button {
            draft = text
            isFieldFocused = true
        } label: {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 14)
                .frame(minHeight: 34)
                .background(Color.accentColor.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(heldReason != nil)
    }

    private var hasDraft: Bool {
        draft.contains { !$0.isWhitespace }
    }

    private var showsStop: Bool {
        thread.activeEntry?.state == .answering
    }

    private var canSend: Bool {
        hasDraft && heldReason == nil && thread.activeEntry == nil && !isSending && !voice.blocksSend
    }

    private var showsVoiceBar: Bool {
        voiceInput != nil && voice.isBusy && !voice.showsRecorder
    }

    private var showsVoiceRecorder: Bool {
        voiceInput != nil && voice.showsRecorder
    }

    private var caption: String? {
        if let heldReason { return heldReason }
        if let notice { return notice }
        if hasDraft, thread.activeEntry != nil { return ChatSideQuestionControl.busyReason }
        return nil
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let voiceInput, !showsVoiceRecorder, let failure = voice.failure {
                ComposerVoiceFailureRow(
                    failure: failure,
                    retry: { voiceInput.retry(voice) },
                    openVoiceInputSettings: { isVoiceSetupPresented = true },
                    dismiss: { voice.dismissFailure() })
                    .padding(.horizontal, 6)
            }
            if let caption {
                Text(caption)
                    .font(.footnote)
                    .foregroundStyle(heldReason != nil || notice != nil ? Color.red : Color.secondary)
                    .padding(.horizontal, 16)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("chat.side-chat.notice")
            }
            Group {
                if let voiceInput, showsVoiceRecorder {
                    ComposerLiveVoiceRecorder(
                        voice: voice,
                        draft: draft,
                        selection: NSRange(location: (draft as NSString).length, length: 0),
                        blocksSend: heldReason != nil || thread.activeEntry != nil || isSending,
                        stop: { voiceInput.stop(voice) },
                        send: { voiceInput.stop(voice, sending: true) },
                        downloadModel: { voiceInput.downloadModel(voice) },
                        restart: { voiceInput.start(voice) },
                        retry: { voiceInput.retry(voice) },
                        openVoiceInputSettings: { isVoiceSetupPresented = true })
                    .padding(.vertical, 8)
                    .padding(.trailing, 4)
                } else {
                    HStack(alignment: .bottom, spacing: 4) {
                        if showsVoiceBar {
                            ComposerVoiceBar(voice: voice) { voice.cancel() }
                                .padding(.vertical, 6)
                                .padding(.leading, -10)
                        } else {
                            TextField(
                                thread.isEmpty
                                    ? String(localized: "Ask on the side…") : String(localized: "Ask a follow-up…"),
                                text: $draft, axis: .vertical
                            )
                            .lineLimit(1...4)
                            .font(.body)
                            .focused($isFieldFocused)
                            .disabled(heldReason != nil)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("chat.side-chat.field")
                        }
                        voiceButton
                            .padding(.bottom, 2)
                        if !showsVoiceBar {
                            trailingButton
                                .padding(.bottom, 4)
                        }
                    }
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .padding(.vertical, 2)
            .background(
                Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .overlay {
                if voice.isInRecordingMode {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color(uiColor: .systemRed), lineWidth: 1.5)
                } else if isFieldFocused || hasDraft {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.accentColor.opacity(0.65), lineWidth: 1)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .padding(.top, 4)
    }

    @ViewBuilder
    private var voiceButton: some View {
        if let voiceInput {
            ComposerVoiceButton(voice: voice, tint: Color(uiColor: .label).opacity(0.72)) {
                let wasRecording = voice.isRecording
                let wasResting = !voice.isBusy
                if wasRecording {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                if voiceInput.toggle(voice) == .needsSetup {
                    isVoiceSetupPresented = true
                } else if wasResting, voice.phase == .starting {
                    isFieldFocused = false
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                }
            }
            .disabled(heldReason != nil)
            .opacity(heldReason != nil ? 0.38 : 1)
        }
    }

    @ViewBuilder
    private var trailingButton: some View {
        if showsStop {
            Button(action: stop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(Color(uiColor: .systemRed), in: Circle())
                    .frame(width: 40, height: 40)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Stop Answering"))
            .accessibilityIdentifier("chat.side-chat.stop")
        } else {
            Button {
                let question = draft
                isFieldFocused = false
                send(question)
            } label: {
                if isSending {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 32, height: 32)
                        .frame(width: 40, height: 40)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(canSend ? Color.white : Color(uiColor: .label).opacity(0.35))
                        .frame(width: 32, height: 32)
                        .background(
                            canSend ? Color.accentColor : Color(uiColor: .label).opacity(0.12), in: Circle()
                        )
                        .frame(width: 40, height: 40)
                        .contentShape(.rect)
                }
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel(Text("Ask Side Question"))
            .accessibilityHint(Text("Asks without interrupting the Agent's current work"))
            .accessibilityIdentifier("chat.side-chat.send")
        }
    }
}

private struct ChatSideChatEntryView: View {
    let entry: ChatSideChat.Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer(minLength: 44)
                Text(entry.question)
                    .font(.callout)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        Color(uiColor: .secondarySystemFill),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            if entry.origin == .terminal {
                Text("Asked in the terminal")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            reply
        }
    }

    @ViewBuilder
    private var reply: some View {
        switch entry.state {
        case .asking:
            progress(String(localized: "Asking…"))
        case .answering:
            progress(String(localized: "Answering…"))
        case .answered(let answer):
            VStack(alignment: .leading, spacing: 8) {
                Text(Self.markdown(answer))
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 16) {
                    Button {
                        UIPasteboard.general.string = answer
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Copy Answer"))
                    if let duration = entry.answerDuration {
                        Text("Answered in \(Self.durationText(duration))")
                            .foregroundStyle(.tertiary)
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        case .cancelled:
            caption(String(localized: "Cancelled"), color: .secondary)
        case .failed(let reason):
            caption(reason, color: .red)
        case .unconfirmed:
            caption(
                String(localized: "Check the terminal: Chat couldn't confirm the side question started."),
                color: .secondary)
        }
    }

    private func progress(_ title: String) -> some View {
        HStack(spacing: 8) {
            ChatSideChatSpinner(diameter: 13)
                .accessibilityHidden(true)
            Text(title)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private func caption(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    private static func durationText(_ seconds: TimeInterval) -> String {
        Duration.seconds(max(1, seconds.rounded()))
            .formatted(.units(allowed: [.minutes, .seconds], width: .narrow))
    }
}
