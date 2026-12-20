import SwiftUI
import UIKit
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore
import HeelerDomain

extension AgentComposerKeyboardPresentation {
    @MainActor static var toolsDockReleasesFocus: Bool {
        TerminalKeyboardMode.controlsReleaseFirstResponder
    }
}

struct AgentComposerSendTo {
    let targets: [SendToTarget]
    let send: (String, SendToTarget) async throws -> SendToDelivery
    let open: (SendToTarget.ID) -> Void
    var offersMentions = true
}

enum AgentComposerSendToNotice: Equatable {
    case sent(String)
    case held(SendToTarget)
    case failed(String)
}

struct AgentComposerPicker {
    var title: String
    var choices: [(id: String, title: String)]
    var selectedID: String?
    var pendingTitle: String?
    var disabledReason: String?
    var isInteractive = true
    var select: (String) -> Void
}

struct AgentComposerModelButtons {
    var model: AgentComposerPicker
    var effort: AgentComposerPicker?
    var taskID: String
    var load: () async -> Void
    var becameIdle: () async -> Void
    var failure: String?
    var dismissFailure: () -> Void
}

struct AgentComposerActions {
    let canBegin: Bool
    let attachLinkCount: Int
    let addImage: (() -> Void)?
    var pasteImage: (() -> Void)? = nil
    var takePhoto: (() -> Void)? = nil
    let addFile: (() -> Void)?
    let showAttachLinks: () -> Void
    let startAgent: (() -> Void)?
    let manageSnippets: () -> Void
    let showSkills: (() -> Void)?
    let showWorktreeDetails: (() -> Void)?
    let renameAgent: (() -> Void)?
    let renameWorkspace: (() -> Void)?
    let closeAgent: (() -> Void)?
    var closeConfirmation: AgentCloseConfirmation? = nil
    var removesSavedChat = false
}




extension View {
    @ViewBuilder
    func agentCloseConfirmation(_ confirmation: AgentCloseConfirmation?) -> some View {
        if let confirmation {
            confirmationDialog(
                confirmation.question,
                isPresented: confirmation.isPresented,
                titleVisibility: .visible
            ) {
                Button(confirmation.confirmLabel, role: .destructive) { confirmation.confirm() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(confirmation.message)
            }
        } else {
            self
        }
    }
}

private struct ComposerAddMenuKey: Equatable, Sendable {
    let snapshot: AgentActionMenuSnapshot
    let isCommandMode: Bool
}

struct AgentComposerLinkPresentation: Equatable {
    let count: Int

    init?(count: Int) {
        guard count > 0 else { return nil }
        self.count = count
    }

    var accessibilityValue: String {
        count == 1 ? String(localized: "1 distinct link") : String(localized: "\(count) distinct links")
    }
}

/// The native, local-first input surface beneath the live terminal. Drafting
/// stays on device; Send emits one `agent.prompt` request except when Agent
/// Status is Blocked, in which case it inserts the draft into Attach without
/// Enter and presents the tools keyboard. Explicit tool-keyboard controls
/// send terminal sequences through Attach. While the Agent is Working and
/// the draft is blank, Send becomes Stop (`AgentComposerStopStore`).
struct AgentComposerView: View {
    let store: AgentComposerStore
    let status: AgentStatus
    /// Read-only projection of the Host's own connection telemetry; nil
    /// whenever there is nothing proven to show.
    let hostTelemetry: HostTelemetryPresentation?
    /// Optional lazy telemetry reader so Host latency updates redraw only the
    /// status row without invalidating `AgentComposerView.body` or the text editor.
    var hostTelemetryProvider: (@MainActor () -> HostTelemetryPresentation?)? = nil
    /// The Agent's Checkout totals for the status row.
    var changes: AgentDetailChanges? = nil
    /// The conversation's model and permission mode for the status row.
    var session: AgentSessionSettings? = nil
    var sessionControls: AgentSessionControls? = nil
    /// The terminal theme's luminance, not the system appearance. The status
    /// row sits directly on the themed terminal surface, so hierarchical
    /// styles and the status inks must resolve against that background — a
    /// dark theme under a light system otherwise renders light-mode grays
    /// into near-black and the row disappears.
    let chromeColorScheme: ColorScheme
    let switcher: TerminalAgentSwitcher
    /// Optional lazy switcher reader so `chatDisplayAgents` churn across other
    /// Agents redraws only `TerminalAgentSwitcherRow` instead of `AgentComposerView`.
    var switcherProvider: (@MainActor () -> TerminalAgentSwitcher)? = nil
    let keyboardHandoff: TerminalKeyboardHandoff
    /// False for the placeholder Agent detail builds before its retained
    /// terminal is prepared: that instance is torn down a moment later, and
    /// spending the one-shot handoff there would leave the real screen
    /// without it. See `AgentDetailView.prepareRetainedAgent`.
    var inheritsKeyboardHandoff = true
    let keyboardHeight: CGFloat
    let actions: AgentComposerActions
    /// Anchors the Attach Links list to the link chip that opens it.
    let attachLinksPopover: AttachLinksPopover
    /// The screen's one Skills store, shared with the tools keyboard and the
    /// explicit picker. Nil for kinds without a skills source catalog, which
    /// disables inline suggestions.
    let skills: SkillsPaneStore?
    @Binding var keyboardPresentation: AgentComposerKeyboardPresentation
    let prepareKeyboardPresentation: (AgentComposerKeyboardPresentation) -> Void
    /// Optional Hide Composer control on the switcher trail.
    var modeControl: TerminalAgentSwitcherModeControl? = nil
    var keyboardHandoffID: UUID?
    var isKeyboardHandoffCurrent: (UUID) -> Bool = { _ in false }
    var onFirstResponderRequest: (UUID, Bool) -> Void = { _, _ in }
    var onKeyboardHandoffSettled: (UUID) -> Void = { _ in }
    /// Drop is Composer-only. Defaults to Composer so existing call sites stay
    /// a drop target; Direct Input must pass `.direct` to keep this inert.
    var inputMode: AgentInputMode = .composer
    /// How Send, Retry and ⌘↩ deliver. Chat passes its own.
    var sendPolicy: ComposerDeliveryPolicy = .terminal
    var commandSendPolicy: (@MainActor () -> ComposerDeliveryPolicy)? = nil
    /// Chat's `/` menu, in place of the inline Skill suggestions; nil
    /// outside Chat.
    var commandMenu: [ChatCommand]? = nil
    /// Offered beside a refusal the terminal can carry out.
    var openAgentTerminal: (() -> Void)? = nil
    /// Shown in the input's place, above the switcher: Chat's Blocked card.
    var inputReplacement: AnyView? = nil
    /// Bumped to put the caret in the input.
    var focusRequest = 0
    /// Bumped to put the keyboard away, as the switcher row's keyboard
    /// button does.
    var keyboardDismissRequest = 0
    /// Chat folds the input to one line while the keyboard is down; see
    /// `AgentComposerCollapse`. The terminal keeps its height, since every
    /// fold would resize the PTY, so each surface says which it wants.
    let collapsesWithoutKeyboard: Bool
    /// Focus has left but the keyboard has not started down. The fold waits, so
    /// that it and the keyboard move the conversation as one motion.
    var keyboardIsLeaving = false
    /// Chat's conversation scrolls beneath its Composer, so there the card is
    /// glass the rows show through, and the status row rides on it instead
    /// of lying bare over them. The terminal ends above its Composer, whose
    /// card stays the theme's background.
    var floatsOverConversation = false
    /// What Stop presses in the Agent's program, its wait and its hint; nil
    /// keeps Send.
    var interrupt: AgentComposerInterrupt? = nil
    /// False on a Host that cannot deliver a draft yet: no Send, no Stop, and
    /// Return and ⌘↩ send nothing.
    var offersSend = true
    var supportsCommandMode = false
    var buttonLayout = ComposerButtonLayout.standard
    var sendTo: AgentComposerSendTo? = nil
    var modelButtons: AgentComposerModelButtons? = nil
    @State private var sendToTarget: SendToTarget?
    @State private var sendToNotice: AgentComposerSendToNotice?
    @State private var isSendingToAgent = false
    /// The app's microphone owner; absent in previews and tests, which
    /// leaves the mic out.
    @Environment(VoiceInputSession.self) private var voiceInput: VoiceInputSession?
    @State private var isVoiceSetupPresented = false
    @State private var previewedImage: ComposerImagePreviewSheet.Item?
    @State private var isInputFocused = false
    /// Until `onAppear` has settled where the keyboard goes; see
    /// `inheritsPendingKeyboard`.
    @State private var isOpening = true
    /// An explicit dismissal hides suggestions for the current trigger token;
    /// removing the token arms them again.
    @State private var isSuggestionsDismissed = false
    @State private var isDropTargeted = false
    @State private var addMenuDispatcher = AgentActionMenuDispatcher()
    @Environment(\.themeColors) private var themeColors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var keyboardPull: CGFloat = 0

    private var isToolsKeyboardPresented: Bool {
        keyboardPresentation == .tools
    }

    private var toolsDockReleasesFocus: Bool {
        AgentComposerKeyboardPresentation.toolsDockReleasesFocus
    }

    var body: some View {
        let _ = PerfTrace.count("AgentComposerView.body")
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                if !floatsOverConversation { statusChrome }

                VStack(spacing: 0) {
                    if floatsOverConversation {
                        // Clear of the keyboard grabber while it shows.
                        statusChrome
                            .padding(.top, isKeyboardPresented ? 16 : 10)
                    }
                    ComposerOverlayReplacementLayout {
                        inputArea
                        if let liveVoiceRecorder {
                            liveVoiceRecorder
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                                .background(Color.black.opacity(0.001))
                                .contentShape(Rectangle())
                                .transition(.opacity)
                        }
                    }
                    .animation(
                        reduceMotion ? nil : .spring(response: 0.266, dampingFraction: 1),
                        value: showsLiveVoiceRecorder)
                    .modifier(ComposerInputReplacement(replacement: inputReplacement))
                    .task(id: modelButtons?.taskID) { await modelButtons?.load() }
                    .onChange(of: status) { _, next in
                        if next != .working { Task { await modelButtons?.becameIdle() } }
                    }
                    .padding(inputAreaInsets)

                    ComposerSwitcherSlot(
                        fallback: switcher,
                        provider: switcherProvider,
                        isInputFocused: isInputFocused,
                        keyboardHandoff: keyboardHandoff,
                        isKeyboardUp: isKeyboardPresented,
                        toggleKeyboard: dismissOrPresentKeyboard,
                        isToolsKeyboardPresented: isToolsKeyboardPresented,
                        switchKeyboard: keyboardSwitchAction,
                        modeControl: modeControl)
                }
                // What the card holds keeps to its corners; the glass behind
                // it draws its own edge.
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .modifier(ComposerCardSurface(isGlass: floatsOverConversation))
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color.accentColor.opacity(dropHighlight.fillOpacity))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(composerCardStroke, lineWidth: composerCardStrokeWidth)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: store.voice.isInRecordingMode)
                }
                .overlay(alignment: .top) { keyboardGrabber }
                .composerDropDestination(
                    isEnabled: ComposerDropPolicy.acceptsDrops(in: inputMode)
                        && offersAttachments && !store.isCommandMode,
                    isTargeted: $isDropTargeted,
                    accept: { store.acceptDrop($0) }
                )
                .padding(.horizontal, 12)
            }
            .padding(.vertical, 8)

        }
        .modifier(ConsoleComposerCommandRegistration(
            agentID: switcher.selectedID,
            isFocused: isInputFocused,
            hasDraft: { offersSend && store.canSend },
            send: {
                guard offersSend else { return }
                if let sendTo, let target = sendToTarget {
                    await sendToAgent(sendTo, target)
                    return
                }
                await deliverDraft { await store.send(policy: activeSendPolicy) }
            }))
        .sheet(isPresented: $isVoiceSetupPresented) {
            if let voiceInput {
                NavigationStack {
                    VoiceInputSettingsView(settings: voiceInput.settings, isSheet: true)
                }
            }
        }
        .sheet(item: $previewedImage) { item in
            switch item.kind {
            case .image:
                ComposerImagePreviewSheet(item: item) {
                    previewedImage = nil
                }
                .presentationDetents([.large])
                .ignoresSafeArea()
            case .video:
                ComposerVideoPreviewSheet(item: item) {
                    previewedImage = nil
                }
                .presentationDetents([.large])
            }
        }
        .onChange(of: store.imageAttachments.map(\.id)) { _, ids in
            if let current = previewedImage, !ids.contains(current.id) {
                previewedImage = nil
            }
        }
        .onAppear {
            defer { isOpening = false }
            guard inheritsKeyboardHandoff else { return }
            let inherits = switcher.selectedID.map { keyboardHandoff.consume($0) } ?? false
            guard inputReplacement == nil, liveVoiceRecorder == nil else { return }
            guard inherits || opensFocusedOnHardwareKeyboard else { return }
            setKeyboardPresentation(.system)
            isInputFocused = true
        }
        .onChange(of: focusRequest) { _, _ in
            // A card still in the input's place keeps the keyboard down.
            if inputReplacement == nil, liveVoiceRecorder == nil { isInputFocused = true }
        }
        .onChange(of: store.voiceFocusRequests) { _, _ in
            guard inputReplacement == nil else { return }
            setKeyboardPresentation(.system)
            isInputFocused = true
        }
        .onChange(of: keyboardDismissRequest) { _, _ in
            if isKeyboardPresented { hideKeyboard() }
        }
        .onChange(of: sendingMessageID) { _, sending in
            if sending != nil { hideKeyboardAfterSend() }
        }
        .onChange(of: isInputFocused) { _, isFocused in
            keyboardPresentationFollowsFocus(isFocused)
            if isFocused { keyboardHandoff.keyboardCameUp() }
        }
        .onChange(of: store.draft) { _, _ in
            if commandSuggestions == nil, mentionTrigger == nil, suggestionTrigger == nil {
                isSuggestionsDismissed = false
            }
            if commandMenu == nil, mentionTrigger == nil, let skills, suggestionTrigger != nil, !isSuggestionsDismissed {
                Task { await skills.loadIfNeeded() }
            }
        }
    }

    @ViewBuilder
    private var statusChrome: some View {
        if let hostTelemetryProvider {
            ComposerStatusChromeSlot(
                status: status,
                hostTelemetryProvider: hostTelemetryProvider,
                changes: changes,
                session: session,
                sessionControls: sessionControls,
                chromeColorScheme: chromeColorScheme)
        } else {
            AgentDetailStatusChrome(
                status: status,
                hostTelemetry: hostTelemetry,
                changes: changes,
                session: session,
                sessionControls: sessionControls,
                chromeColorScheme: chromeColorScheme)
        }
    }

    /// Pull down to hide the keyboard. It sits in the card's top inset, so
    /// showing it moves nothing, and shows only while there is a keyboard to
    /// hide. The Switcher row's keyboard button does the same for VoiceOver.
    private var keyboardGrabber: some View {
        Capsule()
            .fill(keyboardPull > 0 ? HierarchicalShapeStyle.secondary : .tertiary)
            .frame(width: 80, height: 5)
            .offset(y: AgentComposerKeyboardPull.grabberOffset(translation: keyboardPull))
            .padding(.top, 5 + AgentComposerKeyboardPull.touchOverhang)
            .frame(
                width: AgentComposerKeyboardPull.touchWidth,
                height: AgentComposerKeyboardPull.touchHeight,
                alignment: .top
            )
            .contentShape(Rectangle())
            .offset(y: -AgentComposerKeyboardPull.touchOverhang)
            .opacity(isKeyboardPresented ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isKeyboardPresented)
            .allowsHitTesting(isKeyboardPresented)
            .onChange(of: isKeyboardPresented) { _, presented in
                if !presented { keyboardPull = 0 }
            }
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { value in
                        keyboardPull = value.translation.height
                        guard AgentComposerKeyboardPull.reachesHidingDistance(translation: value.translation.height)
                        else { return }
                        hideKeyboardFromPull()
                    }
                    .onEnded { value in
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.4)) {
                            keyboardPull = 0
                        }
                        guard
                            AgentComposerKeyboardPull.isFlickDown(
                                translation: value.translation.height,
                                predictedTranslation: value.predictedEndTranslation.height)
                        else { return }
                        hideKeyboardFromPull()
                    }
            )
            .accessibilityHidden(true)
    }

    /// The input with its suggestions, notices and actions; a card in its
    /// place replaces all of it.
    private var inputArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            suggestions
                .modifier(ComposerVoiceCover(isCovered: showsLiveVoiceRecorder))
            if !store.imageAttachments.isEmpty {
                ComposerImageStrip(
                    attachments: store.imageAttachments,
                    horizontalMargin: 12,
                    onPreview: { previewedImage = $0 },
                    onRetry: { store.retryImageAttachment(id: $0) },
                    onRemove: { store.removeImageAttachment(id: $0) })
                    .modifier(ComposerVoiceCover(isCovered: showsLiveVoiceRecorder))
            }
            editorRow
            if let failure = latestFailure {
                failureRow(failure)
                    .modifier(ComposerVoiceCover(isCovered: showsLiveVoiceRecorder))
            }
            if let unanswered = latestOutcomeUnknown {
                outcomeUnknownRow(unanswered)
                    .modifier(ComposerVoiceCover(isCovered: showsLiveVoiceRecorder))
            }
            if let target = sendToTarget {
                sendToChip(target)
                    .modifier(ComposerVoiceCover(isCovered: showsLiveVoiceRecorder))
            }
            if let notice = sendToNotice {
                sendToNoticeRow(notice)
                    .modifier(ComposerVoiceCover(isCovered: showsLiveVoiceRecorder))
            }
            if let voiceInput, !showsLiveVoiceRecorder, let failure = store.voice.failure {
                ComposerVoiceFailureRow(
                    failure: failure,
                    retry: { voiceInput.retry(store.voice) },
                    openVoiceInputSettings: { isVoiceSetupPresented = true },
                    dismiss: { store.voice.dismissFailure() })
            }
            if let failure = modelButtons?.failure {
                HStack(spacing: 8) {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.errorInk)
                    Spacer(minLength: 0)
                    Button("Dismiss") { modelButtons?.dismissFailure() }
                }
                .font(.footnote)
                .padding(.horizontal, 14)
                .padding(.bottom, 4)
            }
            if let notice = store.notice, notice.route == sendPolicy.route {
                noticeRow(notice)
                    .modifier(ComposerVoiceCover(isCovered: showsLiveVoiceRecorder))
            }
            if status == .working, let stopNotice = store.stop.notice {
                noticeLabel(stopNotice)
                    .accessibilityIdentifier("composer.stop-notice")
                    .modifier(ComposerVoiceCover(isCovered: showsLiveVoiceRecorder))
            }
            if let leftRunning = store.stop.leftRunning {
                leftRunningRow(leftRunning)
                    .modifier(ComposerVoiceCover(isCovered: showsLiveVoiceRecorder))
            }
            if !isCollapsed {
                actionRow
                    .modifier(ComposerVoiceCover(isCovered: showsLiveVoiceRecorder))
            }
        }
    }

    @ViewBuilder
    private var suggestions: some View {
        if let commands = commandSuggestions, isInputFocused, !isSuggestionsDismissed {
            ChatCommandSuggestions(
                commands: commands,
                onSelect: { command in
                    if command.kind == .conversationSwitch, let opensPicker = sendPolicy.opensPicker,
                        opensPicker("/" + command.name)
                    {
                        store.replaceDraft(with: "")
                    } else {
                        store.replaceDraft(with: "/\(command.name) ")
                    }
                },
                onDismiss: { isSuggestionsDismissed = true })
        } else if let sendTo, let mention = mentionTrigger, isInputFocused, !isSuggestionsDismissed,
            case let matches = mention.matches(in: sendTo.targets), !matches.isEmpty
        {
            AgentComposerMentionSuggestions(
                targets: matches,
                onSelect: { target in
                    store.replaceTrailingToken(mention.token, with: target.paneID + " ")
                },
                onDismiss: { isSuggestionsDismissed = true })
        } else if let skills, let trigger = suggestionTrigger,
            isInputFocused, !isSuggestionsDismissed
        {
            AgentComposerSkillSuggestions(
                skills: skills,
                trigger: trigger,
                onSelect: { skill in
                    store.replaceTrailingToken(
                        trigger.token, with: skill.insertionText)
                },
                onDismiss: { isSuggestionsDismissed = true })
        }
    }

    /// The input, with Add and Send beside it while it is folded. The
    /// editor keeps its place in this row in both layouts: a new text view
    /// would drop the focus and any keyboard handoff in flight.
    private var editorRow: some View {
        HStack(spacing: 8) {
            if isCollapsed {
                ForEach(buttonLayout.left.filter(\.showsWhenFolded), id: \.self) { foldedButton($0) }
            }
            HStack(alignment: .top, spacing: 6) {
                if store.isCommandMode {
                    commandPrefixChip
                        .modifier(ComposerVoiceCover(isCovered: coversEditorRow || showsLiveVoiceRecorder))
                }
                ZStack(alignment: .topLeading) {
                    AgentComposerTextEditor(
                        text: store.draft,
                        selectedRange: store.draftSelection,
                        onEdit: { store.applyEditorDraft($0, selection: $1) },
                        isFocused: inputFocus,
                        keyboardPresentation: keyboardPresentation,
                        lineLimit: isCollapsed ? 1 : 5,
                        isMonospaced: store.isCommandMode,
                        isVisuallyHidden: showsLiveVoiceRecorder,
                        keyboardHandoffID: keyboardHandoffID,
                        isKeyboardHandoffCurrent: isKeyboardHandoffCurrent,
                        onFirstResponderRequest: onFirstResponderRequest,
                        onKeyboardHandoffSettled: onKeyboardHandoffSettled,
                        onHardwareReturn: sendDraft,
                        onHardwareEscape: store.isCommandMode
                            ? {
                                withAnimation(
                                    reduceMotion ? nil : .spring(response: 0.266, dampingFraction: 1)
                                ) {
                                    store.setCommandMode(false)
                                }
                            }
                            : nil,
                        onComposingChange: { store.setEditorComposing($0) },
                        onPasteImage: (actions.canBegin && !store.isCommandMode) ? actions.pasteImage : nil)
                    if store.draft.isEmpty {
                        let _ = dynamicTypeSize
                        Text(
                            store.isCommandMode
                                ? String(localized: "Run shell command…")
                                : String(localized: "Message Agent")
                        )
                        .font(
                            store.isCommandMode
                                ? Font(AgentComposerUITextView.typographyMetrics(for: .current).monoFont)
                                : .body
                        )
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .contentTransition(.identity)
                        .padding(
                            .top,
                            AgentComposerUITextView.verticalTextInset(
                                isMonospaced: store.isCommandMode,
                                traits: .current)
                        )
                        .allowsHitTesting(false)
                        .modifier(ComposerVoiceCover(isCovered: coversEditorRow || showsLiveVoiceRecorder))
                    }
                }
            }
            .frame(minHeight: 36, alignment: .topLeading)
            .accessibilityElement(children: .contain)
            .modifier(ComposerVoiceCover(isCovered: coversEditorRow))
            if isCollapsed {
                ForEach(buttonLayout.right.filter(\.showsWhenFolded), id: \.self) { foldedButton($0) }
                primaryButton
                    .modifier(ComposerVoiceCover(isCovered: isVoiceBarShown || showsLiveVoiceRecorder))
            }
        }
        .overlay(alignment: .leading) {
            if coversEditorRow {
                HStack(spacing: 8) {
                    voiceBar
                    Color.clear.frame(width: foldedRightWidth, height: 1)
                }
            }
        }
    }

    @ViewBuilder
    private func foldedButton(_ button: ComposerButton) -> some View {
        switch button {
        case .add:
            if offersAddMenu {
                addMenu
                    .modifier(ComposerVoiceCover(isCovered: coversEditorRow || showsLiveVoiceRecorder))
            }
        case .voice:
            voiceButton
                .modifier(ComposerVoiceCover(isCovered: showsLiveVoiceRecorder))
        case .commandMode, .links, .sendTo, .model, .effort:
            EmptyView()
        }
    }

    private var foldedRightWidth: CGFloat {
        let count = buttonLayout.right.filter(\.showsWhenFolded).count + (offersSend ? 1 : 0)
        return CGFloat(max(count, 1)) * 44 + CGFloat(max(count - 1, 0)) * 8
    }

    private var commandPrefixChip: some View {
        Text("!")
            .font(.system(size: 13, weight: .semibold, design: .monospaced))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 6)
            .frame(height: 22)
            .background(Color.accentColor.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .padding(.top, 7)
            .transition(.opacity)
            .accessibilityIdentifier("composer.commandPrefix")
    }

    /// While folded, the recording bar takes Add's and the draft's place.
    private var coversEditorRow: Bool {
        isCollapsed && isVoiceBarShown
    }

    private func failureRow(
        _ failure: (id: AgentComposerStore.Message.ID, detail: String)
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(failure.detail, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.errorInk)
                .lineLimit(2)
            HStack(spacing: 8) {
                Button("Retry") {
                    Task {
                        await deliverDraft {
                            await store.retry(failure.id, policy: activeSendPolicy)
                        }
                    }
                }
                .disabled(!store.isConnectionAvailable)
                Button("Edit Draft") {
                    store.withdrawToDraft(failure.id)
                    isInputFocused = true
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    /// A step got no answer: Send cannot say what reached the program, and
    /// nothing here sends it again.
    private func outcomeUnknownRow(_ id: AgentComposerStore.Message.ID) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            noticeLabel(
                String(localized: "The Host did not answer, so the message may or may not have reached the Agent. Check the terminal. It will not be sent again."))
            Button("Edit Draft") {
                store.withdrawToDraft(id)
                isInputFocused = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.outcomeUnknown")
    }

    private func noticeRow(_ notice: ComposerNotice) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            noticeLabel(notice.refusal.message)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { noticeActions(notice) }
                VStack(alignment: .leading, spacing: 6) { noticeActions(notice) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.notice")
    }

    @ViewBuilder
    private func noticeActions(_ notice: ComposerNotice) -> some View {
        if notice.refusal.suggestsTerminal, let openAgentTerminal {
            Button("Open in Terminal", action: openAgentTerminal)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        if store.canSendAnyway {
            Button("Send Anyway") {
                Task { await deliverDraft { await store.sendAnyway(policy: activeSendPolicy) } }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityHint(
                String(localized: "Sends the message as the terminal would, without Chat's checks")
            )
            .accessibilityIdentifier("composer.sendAnyway")
        }
    }

    /// What a Stop that ended the turn left running, which the terminal can
    /// end.
    private func leftRunningRow(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            noticeLabel(text)
            if let openAgentTerminal {
                Button("Open in Terminal", action: openAgentTerminal)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.stop-left-running")
    }

    /// Why a send was refused, or why Stop pressed nothing or the Agent
    /// still shows Working, then what to do. Six lines hold the longest
    /// notices whole on a phone at the default text size.
    private func noticeLabel(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.bubble")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(6)
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            leadingActions
                .modifier(ComposerVoiceCover(isCovered: isVoiceBarShown))
                .overlay {
                    if isVoiceBarShown {
                        voiceBar
                    }
                }
            ForEach(buttonLayout.right, id: \.self) { button in
                if button == .voice {
                    voiceButton
                } else {
                    composerButton(button)
                        .modifier(ComposerVoiceCover(isCovered: isVoiceBarShown))
                }
            }
            primaryButton
                .modifier(ComposerVoiceCover(isCovered: isVoiceBarShown))
        }
    }

    private var leadingActions: some View {
        HStack(spacing: 8) {
            ForEach(buttonLayout.left, id: \.self) { composerButton($0) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func composerButton(_ button: ComposerButton) -> some View {
        switch button {
        case .add:
            if offersAddMenu { addMenu }
        case .commandMode:
            if supportsCommandMode { commandModeButton }
        case .links:
            linksButton
        case .sendTo:
            sendToButton
        case .model:
            if let picker = modelButtons?.model { pickerButton(picker, systemImage: "cpu", identifier: "composer.model") }
        case .effort:
            if let picker = modelButtons?.effort {
                pickerButton(picker, systemImage: "brain", identifier: "composer.effort")
            }
        case .voice:
            voiceButton
        }
    }

    private var sendToButton: some View {
        Menu {
            if let sendTo, !sendTo.targets.isEmpty {
                ForEach(sendTo.targets) { target in
                    Button {
                        sendToTarget = target
                        sendToNotice = nil
                    } label: {
                        Text(verbatim: "\(target.name) · \(target.paneID)")
                    }
                }
            } else {
                Text("No other Agents on this Host")
            }
        } label: {
            Image(systemName: "arrowshape.turn.up.right")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(sendToTarget == nil ? secondaryActionTint : Color.white)
                .frame(width: 32, height: 32)
                .background(
                    sendToTarget == nil ? secondaryActionTint.opacity(0.14) : Color.accentColor,
                    in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .opacity(sendTo == nil ? 0.38 : 1)
        .disabled(sendTo == nil)
        .accessibilityLabel("Send To")
        .accessibilityIdentifier("composer.sendTo")
    }

    private func sendToChip(_ target: SendToTarget) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrowshape.turn.up.right")
            Text("Next message goes to \(target.name)")
                .lineLimit(1)
            Button {
                sendToTarget = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop sending to \(target.name)")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func sendToNoticeRow(_ notice: AgentComposerSendToNotice) -> some View {
        HStack(spacing: 8) {
            switch notice {
            case .sent(let name):
                Label("Sent to \(name)", systemImage: "checkmark.circle")
            case .held(let target):
                Text("\(target.name) has not taken the message yet. Claude Code holds it until it is approved in the terminal, and drops it after 5 minutes.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open terminal") { sendTo?.open(target.id) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.errorInk)
            }
            Spacer(minLength: 0)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.bottom, 4)
        .accessibilityIdentifier("composer.sendTo.notice")
    }

    private func sendToAgent(_ sendTo: AgentComposerSendTo, _ target: SendToTarget) async {
        let text = store.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSendingToAgent else { return }
        isSendingToAgent = true
        defer { isSendingToAgent = false }
        do {
            let delivery = try await sendTo.send(text, target)
            store.replaceDraft(with: "")
            sendToTarget = nil
            sendToNotice = delivery == .held ? .held(target) : .sent(target.name)
        } catch {
            sendToNotice = .failed(
                (error as? TransportError)?.presentation.message ?? error.localizedDescription)
        }
    }

    private func pickerButton(_ picker: AgentComposerPicker, systemImage: String, identifier: String) -> some View {
        let isDisabled = picker.disabledReason != nil
        return Menu {
            if let reason = picker.disabledReason {
                Text(verbatim: reason)
            } else {
                Picker(selection: Binding(get: { picker.selectedID ?? "" }, set: { picker.select($0) })) {
                    ForEach(picker.choices, id: \.id) { choice in
                        Text(verbatim: choice.title).tag(choice.id)
                    }
                } label: {
                    Text(verbatim: picker.title)
                }
                if let pending = picker.pendingTitle {
                    Text("Switching to \(pending) when the Agent is idle")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                Text(verbatim: picker.pendingTitle ?? picker.title)
                    .lineLimit(1)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(secondaryActionTint)
            .padding(.horizontal, 10)
            .frame(minHeight: 32)
            .background(secondaryActionTint.opacity(0.14), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(.capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .disabled(!isDisabled && !picker.isInteractive)
        .opacity(isDisabled || !picker.isInteractive || picker.pendingTitle != nil ? 0.5 : 1)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private var linksButton: some View {
        if let links = linkPresentation {
            Button {
                actions.showAttachLinks()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "link")
                    Text("\(links.count)")
                        .monospacedDigit()
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .tint(secondaryActionTint)
            .font(.footnote.weight(.semibold))
            .frame(minHeight: 44)
            .accessibilityLabel("Attach Links")
            .accessibilityValue(links.accessibilityValue)
            .modifier(attachLinksPopover)
        }
    }

    @ViewBuilder
    private var voiceButton: some View {
        if let voiceInput, inputMode == .composer {
            AgentComposerVoiceButton(voice: store.voice, tint: secondaryActionTint) {
                let wasRecording = store.voice.isRecording
                let wasResting = !store.voice.isBusy
                if wasRecording {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                if voiceInput.toggle(store.voice) == .needsSetup {
                    isVoiceSetupPresented = true
                } else if wasResting, store.voice.phase == .starting {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                }
            }
            .disabled(store.isCommandMode)
            .opacity(store.isCommandMode ? 0.38 : 1)
        }
    }

    /// From the first tap until the text lands, the recording bar covers
    /// the controls before the mic, and Send or Stop hides in its place so
    /// a tap meant for the mic cannot send or interrupt.
    private var isVoiceBarShown: Bool {
        voiceInput != nil && inputMode == .composer && store.voice.isBusy && !store.voice.showsRecorder
    }

    private var voiceBar: some View {
        ComposerVoiceBar(voice: store.voice) { store.voice.cancel() }
    }

    private var offersAttachments: Bool {
        actions.addImage != nil || actions.addFile != nil
    }

    private var offersAddMenu: Bool {
        AgentActionMenuPolicy.offersItems(
            in: AgentActionMenuPolicy.composerAddSections, actions: actions)
    }

    private var addMenu: some View {
        let snapshot = AgentActionMenuSnapshot(
            actions: actions, sections: AgentActionMenuPolicy.composerAddSections)
        let isCommandMode = store.isCommandMode
        let tint = secondaryActionTint
        let dispatcher = addMenuDispatcher
        dispatcher.update(actions: actions)
        return KeyedContent(key: ComposerAddMenuKey(snapshot: snapshot, isCommandMode: isCommandMode)) {
            Menu {
                AgentActionMenuContent(snapshot: snapshot, dispatcher: dispatcher)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 32, height: 32)
                    .background(tint.opacity(0.14), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
                    .accessibilityLabel("Add")
            }
            .buttonStyle(.plain)
            .disabled(isCommandMode)
            .opacity(isCommandMode ? 0.38 : 1)
            .accessibilityHint("Adds an image, a file, a skill or a snippet to the draft")
        }
        .equatable()
    }

    private var isCommandModeDisabled: Bool {
        status == .blocked || !store.isConnectionAvailable
    }

    private var commandModeButton: some View {
        let isActive = store.isCommandMode
        return Button {
            withAnimation(reduceMotion ? nil : .spring(response: 0.266, dampingFraction: 1)) {
                store.toggleCommandMode()
            }
        } label: {
            Image(systemName: "exclamationmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isActive ? Color.white : secondaryActionTint)
                .frame(width: 32, height: 32)
                .background(
                    isActive ? Color.accentColor : secondaryActionTint.opacity(0.14),
                    in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(isCommandModeDisabled)
        .opacity(isCommandModeDisabled ? 0.38 : 1)
        .accessibilityLabel(
            isActive
                ? String(localized: "Exit Command Mode")
                : String(localized: "Command Mode"))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityIdentifier("composer.commandMode")
    }

    private var activeSendPolicy: ComposerDeliveryPolicy {
        if store.isCommandMode, let commandSendPolicy {
            return commandSendPolicy()
        }
        return sendPolicy
    }

    private func sendDraft() {
        guard offersSend else { return }
        if let sendTo, let target = sendToTarget {
            Task { await sendToAgent(sendTo, target) }
            return
        }
        Task { await deliverDraft { await store.send(policy: activeSendPolicy) } }
    }

    /// Send, or Stop while the Agent works and the draft is blank.
    @ViewBuilder
    private var primaryButton: some View {
        if offersSend {
            switch primaryControl {
            case .send:
                AgentComposerSendButton(
                    isEnabled: store.canSend,
                    isLoading: store.isConnectionRecovering,
                    isCommandMode: store.isCommandMode,
                    accessibilityHint: store.sendAccessibilityHint
                ) {
                    sendDraft()
                }
            case .stop:
                AgentComposerStopButton(
                    isStopping: store.stop.isStopping,
                    accessibilityHint: stopHint
                ) {
                    guard let interrupt, store.acceptsDelivery else { return }
                    store.stop.stop(waiting: interrupt.wait, using: interrupt.perform)
                }
            }
        }
    }

    private var stopHint: String {
        interrupt?.accessibilityHint ?? AgentComposerInterrupt.escapeHint
    }

    private var primaryControl: AgentComposerPrimaryControl {
        AgentComposerPrimaryControl(
            status: status, draft: store.draft,
            hasAttachments: !store.imageAttachments.isEmpty || store.hasPendingAttachments,
            canStop: store.acceptsDelivery && interrupt != nil && !store.stop.isHeldAfterSend
                && !store.isWorkingInBackgroundOnly,
            alsoWhileBlocked: store.offersStopWhileBlocked)
    }

    private var inputAreaInsets: EdgeInsets {
        // Under the status row on a floating card, which already keeps the
        // input off the card's top edge.
        let top: CGFloat =
            if floatsOverConversation {
                store.imageAttachments.isEmpty ? 4 : 10
            } else if isCollapsed {
                store.imageAttachments.isEmpty ? 6 : 10
            } else {
                store.imageAttachments.isEmpty ? 12 : 14
            }
        return EdgeInsets(
            top: top,
            leading: 12,
            bottom: isCollapsed ? 6 : 8,
            trailing: 12)
    }

    private var isCollapsed: Bool {
        AgentComposerCollapse.isCollapsed(
            isEnabled: collapsesWithoutKeyboard,
            isInputFocused: isInputFocused,
            keyboardPresentation: keyboardPresentation,
            inheritsKeyboard: inheritsPendingKeyboard,
            hasInputReplacement: inputReplacement != nil || liveVoiceRecorder != nil,
            keyboardIsLeaving: keyboardIsLeaving)
    }

    private var showsLiveVoiceRecorder: Bool {
        liveVoiceRecorder != nil
    }

    /// Streaming Voice Input in the input's place, from the first tap until
    /// its text lands in the draft (ADR 0043).
    private var liveVoiceRecorder: AnyView? {
        guard let voiceInput, inputMode == .composer, store.voice.showsRecorder else { return nil }
        return AnyView(
            ComposerLiveVoiceRecorder(
                voice: store.voice,
                draft: store.draft,
                selection: store.draftSelection,
                blocksSend: store.hasPendingAttachments,
                stop: { voiceInput.stop(store.voice) },
                send: { store.sendVoice(using: voiceInput, policy: sendPolicy) },
                downloadModel: { voiceInput.downloadModel(store.voice) },
                restart: { voiceInput.start(store.voice) },
                retry: { voiceInput.retry(store.voice) },
                openVoiceInputSettings: { isVoiceSetupPresented = true }))
    }

    /// A keyboard on its way as the Composer opens, so the first frame is
    /// already open: one handed over by the screen this one replaces, read
    /// without consuming it (`onAppear` does), or a hardware keyboard's.
    private var inheritsPendingKeyboard: Bool {
        guard inheritsKeyboardHandoff else { return false }
        if isOpening, opensFocusedOnHardwareKeyboard { return true }
        guard let selectedID = switcher.selectedID else { return false }
        return keyboardHandoff.mode(for: selectedID) != nil
    }

    /// Whether a hardware keyboard puts the caret in the input as the
    /// Composer opens (`TerminalKeyboardHandoff.opensFocused`). Not while a
    /// responder handoff is settling the keyboard itself, and not under a
    /// card or the recorder in the input's place, which have nothing to type
    /// into.
    private var opensFocusedOnHardwareKeyboard: Bool {
        keyboardHandoff.opensFocused && keyboardHandoffID == nil
            && inputReplacement == nil && liveVoiceRecorder == nil
    }

    /// The invocation token at the end of the draft, when this agent has
    /// skill sources at all. Prefixes ride the skills and their catalog, not
    /// the Composer.
    private var suggestionTrigger: SkillSuggestionTrigger? {
        guard !store.isCommandMode, let skills else { return nil }
        return SkillSuggestionTrigger.detect(
            draft: store.draft, prefixes: skills.triggerPrefixes)
    }

    private var mentionTrigger: AgentMentionTrigger? {
        guard let sendTo, sendTo.offersMentions, !store.isCommandMode else { return nil }
        return AgentMentionTrigger.detect(draft: store.draft)
    }

    private var isKeyboardPresented: Bool {
        isInputFocused || isToolsKeyboardPresented
    }

    private var keyboardSwitchAction: (() -> Void)? {
        guard keyboardHeight > 0 else { return nil }
        return { switchKeyboard() }
    }

    private func dismissOrPresentKeyboard() {
        if isKeyboardPresented {
            hideKeyboard()
            keyboardHandoff.keyboardWasPutAway()
        } else {
            setKeyboardPresentation(.system)
            isInputFocused = true
        }
    }

    private func hideKeyboard() {
        setKeyboardPresentation(.hidden)
        isInputFocused = false
    }

    private func hideKeyboardAfterSend() {
        guard isKeyboardPresented, status != .blocked,
            !keyboardHandoff.isHardwareKeyboardConnected
        else { return }
        hideKeyboard()
    }

    /// Once per pull: the finger is often still moving after this.
    private func hideKeyboardFromPull() {
        guard isKeyboardPresented else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        hideKeyboard()
        keyboardHandoff.keyboardWasPutAway()
    }

    private func switchKeyboard() {
        let expectsSystemKeyboard = isToolsKeyboardPresented
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            setKeyboardPresentation(expectsSystemKeyboard ? .system : .tools)
            isInputFocused = expectsSystemKeyboard || !toolsDockReleasesFocus
        }
    }

    /// The editor's focus, with the presentation changing in the same update
    /// so that the surface animates the fold as one change.
    private var inputFocus: Binding<Bool> {
        Binding {
            isInputFocused
        } set: { isFocused in
            keyboardPresentationFollowsFocus(isFocused)
            isInputFocused = isFocused
        }
    }

    private func keyboardPresentationFollowsFocus(_ isFocused: Bool) {
        if isFocused {
            // A tap into the text while the iPad tools dock is up asks for the
            // system keyboard; on iPhone the dock keeps the caret.
            if keyboardPresentation != .tools || toolsDockReleasesFocus {
                setKeyboardPresentation(.system)
            }
        } else if !(toolsDockReleasesFocus && keyboardPresentation == .tools) {
            setKeyboardPresentation(.hidden)
        }
    }

    private func setKeyboardPresentation(_ presentation: AgentComposerKeyboardPresentation) {
        guard presentation != keyboardPresentation else { return }
        prepareKeyboardPresentation(presentation)
        keyboardPresentation = presentation
    }

    /// The `/` menu's matches for the draft, while it is open.
    private var commandSuggestions: [ChatCommand]? {
        guard !store.isCommandMode,
            let commandMenu,
            let matches = ChatCommandMenu.suggestions(for: store.draft, in: commandMenu),
            !matches.isEmpty
        else { return nil }
        return matches
    }

    /// Blocked delivery types into Attach without Enter; the tools keyboard
    /// is what submits or cancels. A refusal stays as the store's notice and
    /// keeps the keyboard where it is.
    private func deliverDraft(
        _ deliver: () async -> AgentComposerStore.SendResult
    ) async {
        let result = await deliver()
        guard result == .deliveredViaAttach else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            setKeyboardPresentation(.tools)
            isInputFocused = !toolsDockReleasesFocus
        }
    }

    private var focusPreservingSwitcher: TerminalAgentSwitcher {
        TerminalAgentSwitcher(
            items: switcher.items,
            selectedID: switcher.selectedID,
            onSelect: { id in
                if isInputFocused {
                    keyboardHandoff.arm(for: id)
                }
                switcher.onSelect(id)
            },
            onTogglePin: switcher.onTogglePin)
    }

    /// Only this surface's own messages: a failure from the other one is
    /// retried there, the way it was sent.
    private var latestFailure: (id: AgentComposerStore.Message.ID, detail: String)? {
        guard let message = store.messages.last(where: { $0.route == sendPolicy.route && !$0.isSideQuestion }),
              case .failed(let detail) = message.state
        else { return nil }
        return (message.id, detail)
    }

    private var sendingMessageID: AgentComposerStore.Message.ID? {
        guard let message = store.messages.last(where: { $0.route == sendPolicy.route }),
              message.state == .sending
        else { return nil }
        return message.id
    }

    private var latestOutcomeUnknown: AgentComposerStore.Message.ID? {
        guard let message = store.messages.last(where: { $0.route == sendPolicy.route && !$0.isSideQuestion }),
              message.state == .outcomeUnknown
        else { return nil }
        return message.id
    }

    private var linkPresentation: AgentComposerLinkPresentation? {
        AgentComposerLinkPresentation(count: actions.attachLinkCount)
    }

    private var secondaryActionTint: Color {
        Color(uiColor: .label).opacity(0.72)
    }

    private var dropHighlight: ComposerDropHighlight {
        ComposerDropHighlight(isTargeted: isDropTargeted)
    }

    /// Red while On Device records, so recording mode reads at a glance.
    private var composerCardStroke: Color {
        if store.voice.isInRecordingMode { return Color(uiColor: .systemRed) }
        if dropHighlight.usesAccentStroke { return Color.accentColor.opacity(0.72) }
        if store.isCommandMode { return Color.accentColor.opacity(0.65) }
        return Color.secondary.opacity(0.16)
    }

    private var composerCardStrokeWidth: CGFloat {
        if store.voice.isInRecordingMode { return 1.5 }
        if dropHighlight.usesAccentStroke { return dropHighlight.strokeWidth }
        if store.isCommandMode { return 1 }
        return dropHighlight.strokeWidth
    }

}

/// Isolates `HostTelemetryPresentation` observation to the status line so
/// periodic SSH latency samples never re-evaluate `AgentComposerView.body`
/// or `AgentComposerTextEditor.sizeThatFits`.
private struct ComposerStatusChromeSlot: View {
    let status: AgentStatus
    let hostTelemetryProvider: @MainActor () -> HostTelemetryPresentation?
    let changes: AgentDetailChanges?
    let session: AgentSessionSettings?
    let sessionControls: AgentSessionControls?
    let chromeColorScheme: ColorScheme

    var body: some View {
        AgentDetailStatusChrome(
            status: status,
            hostTelemetry: hostTelemetryProvider(),
            changes: changes,
            session: session,
            sessionControls: sessionControls,
            chromeColorScheme: chromeColorScheme)
    }
}

/// Isolates `TerminalAgentSwitcher` item building & `chatDisplayAgents`
/// observation to the switcher strip so status updates on other Agents never
/// rebuild `AgentComposerView.body` or `AgentComposerTextEditor`.
private struct ComposerSwitcherSlot: View {
    let fallback: TerminalAgentSwitcher
    let provider: (@MainActor () -> TerminalAgentSwitcher)?
    let isInputFocused: Bool
    let keyboardHandoff: TerminalKeyboardHandoff
    let isKeyboardUp: Bool
    let toggleKeyboard: () -> Void
    let isToolsKeyboardPresented: Bool
    let switchKeyboard: (() -> Void)?
    let modeControl: TerminalAgentSwitcherModeControl?

    var body: some View {
        let base = provider?() ?? fallback
        let wrapped = TerminalAgentSwitcher(
            items: base.items,
            selectedID: base.selectedID,
            onSelect: { id in
                if isInputFocused {
                    keyboardHandoff.arm(for: id)
                }
                base.onSelect(id)
            },
            onTogglePin: base.onTogglePin)
        TerminalAgentSwitcherRow(
            switcher: wrapped,
            isKeyboardUp: isKeyboardUp,
            toggleKeyboard: toggleKeyboard,
            isToolsKeyboardPresented: isToolsKeyboardPresented,
            switchKeyboard: switchKeyboard,
            modeControl: modeControl)
    }
}

/// The Composer card's surface: the theme's background a step deeper where
/// the card sits on it, glass in that background where the conversation
/// scrolls beneath (`AgentComposerView.floatsOverConversation`).
private struct ComposerCardSurface: ViewModifier {
    let isGlass: Bool
    @Environment(\.themeColors) private var themeColors

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        if isGlass {
            content.themeGlass(in: shape, theme: themeColors)
        } else {
            content.background {
                shape
                    .fill(themeColors.background)
                    .overlay { shape.fill(ThemeVeil.card) }
            }
        }
    }
}

private struct AgentComposerMentionSuggestions: View {
    let targets: [SendToTarget]
    let onSelect: (SendToTarget) -> Void
    let onDismiss: () -> Void
    @State private var listHeight: CGFloat = Self.maximumListHeight

    private static let maximumListHeight: CGFloat = 176

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Agents")
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss Agent Suggestions")
            }
            .padding(.horizontal, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(targets) { target in
                        Button {
                            onSelect(target)
                        } label: {
                            HStack {
                                Text(verbatim: target.paneID)
                                    .font(.body.monospaced())
                                Text(verbatim: target.name)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    listHeight = height
                }
            }
            .frame(height: min(listHeight, Self.maximumListHeight))
            .scrollBounceBehavior(.basedOnSize)
            Divider()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent Suggestions")
    }
}

/// The inline suggestion menu above the Composer's text area: the Skills the
/// typed trigger token matches, or the load in progress behind them. Selecting
/// a row swaps the token for the full invocation in the draft — nothing is
/// sent. Renders nothing when a loaded catalogue has no match, so prose that
/// happens to contain a prefix is not nagged.
private struct AgentComposerSkillSuggestions: View {
    let skills: SkillsPaneStore
    let trigger: SkillSuggestionTrigger
    let onSelect: (AgentSkill) -> Void
    let onDismiss: () -> Void
    /// The suggestion list's measured content height. The scroll view is
    /// sized to it so one match does not reserve the full cap of empty
    /// space; the cap only bounds long lists.
    @State private var listHeight: CGFloat = Self.maximumListHeight

    private static let maximumListHeight: CGFloat = 176

    var body: some View {
        switch skills.phase {
        case .idle, .loading:
            header {
                ProgressView()
                    .controlSize(.small)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 4) {
                header {
                    Button("Retry") { Task { await skills.refresh() } }
                        .font(.caption)
                }
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        case .loaded:
            let matches = trigger.matches(in: skills.skills)
            if !matches.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    header { EmptyView() }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(matches) { @Sendable skill in
                                MainActorContent { row(for: skill) }
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height
                        } action: { height in
                            listHeight = height
                        }
                    }
                    .frame(height: min(listHeight, Self.maximumListHeight))
                    .scrollBounceBehavior(.basedOnSize)
                    Divider()
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Skill Suggestions")
            }
        }
    }

    private func header(@ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text("Skills")
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .foregroundStyle(.secondary)
            trailing()
            Spacer(minLength: 0)
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss Skill Suggestions")
        }
    }

    private func row(for skill: AgentSkill) -> some View {
        Button {
            onSelect(skill)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(skill.command)
                    .font(.subheadline.weight(.medium))
                    .fontDesign(.monospaced)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let description = skill.description {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 7)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(skill.name)
        .accessibilityHint("Inserts \(skill.command) without sending it")
    }
}

struct AgentComposerSendButton: View {
    let isEnabled: Bool
    var isLoading = false
    var isCommandMode = false
    var accessibilityHint: String = String(localized: "Delivers the complete draft to the Agent")
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color(uiColor: .secondaryLabel))
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                }
            }
            .frame(width: 18, height: 18)
        }
        .buttonStyle(AgentComposerSendButtonStyle(isCommandMode: isCommandMode))
        .disabled(!isEnabled || isLoading)
        .accessibilityLabel(isCommandMode ? String(localized: "Run Command") : String(localized: "Send"))
        .accessibilityHint(accessibilityHint)
    }
}

struct AgentComposerSendButtonStyle: ButtonStyle {
    var isCommandMode = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(foregroundColor)
            .frame(width: 32, height: 32)
            .background(backgroundColor, in: Circle())
            .frame(width: 44, height: 44)
            .opacity(configuration.isPressed && isEnabled ? 0.72 : 1)
            .contentShape(.circle)
    }

    private var foregroundColor: Color {
        guard isEnabled else { return Color(uiColor: .secondaryLabel) }
        return isCommandMode ? .white : Color(uiColor: .systemBackground)
    }

    private var backgroundColor: Color {
        guard isEnabled else { return Color(uiColor: .label).opacity(0.12) }
        return isCommandMode ? Color.accentColor : Color(uiColor: .label)
    }
}

private struct AgentComposerVoiceButton: View {
    let voice: ComposerVoiceInput
    let tint: Color
    let action: () -> Void

    var body: some View {
        let activeTint = voice.isRecording ? Color(uiColor: .systemRed) : tint
        Button(action: action) {
            ZStack {
                switch voice.phase {
                case .starting, .transcribing, .downloadingModel:
                    ProgressView()
                        .controlSize(.small)
                case .recording:
                    Image(systemName: "mic.fill")
                        .font(.system(size: 15, weight: .semibold))
                case .idle, .failed:
                    Image(systemName: "mic")
                        .font(.system(size: 15, weight: .semibold))
                }
            }
            .foregroundStyle(activeTint)
            .frame(width: 32, height: 32)
            .background(activeTint.opacity(0.14), in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!isWaiting)
        .accessibilityRespondsToUserInteraction(!isWaiting)
        .accessibilityLabel("Voice Input")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(accessibilityHint)
        .accessibilityIdentifier("composer.voice")
    }

    private var isWaiting: Bool {
        switch voice.phase {
        case .starting, .transcribing, .downloadingModel: true
        case .idle, .recording, .failed: false
        }
    }

    private var accessibilityValue: String {
        switch voice.phase {
        case .starting: String(localized: "Starting")
        case .recording: String(localized: "Recording")
        case .transcribing: String(localized: "Transcribing")
        case .downloadingModel: String(localized: "Downloading Speech Model…")
        case .idle, .failed: ""
        }
    }

    private var accessibilityHint: String {
        switch voice.phase {
        case .idle, .failed: String(localized: "Records speech and adds its text to the draft")
        case .recording: String(localized: "Stops recording and adds its text to the draft")
        case .starting, .transcribing, .downloadingModel: ""
        }
    }
}

private struct ComposerVoiceCover: ViewModifier {
    let isCovered: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isCovered ? 0 : 1)
            .allowsHitTesting(!isCovered)
            .accessibilityHidden(isCovered)
    }
}

/// Send's place while the Agent works on a blank draft: one press of the
/// surface's Stop keys per tap, then a spinner until Agent Status leaves
/// Working or the store's window passes.
struct AgentComposerStopButton: View {
    let isStopping: Bool
    var accessibilityHint = AgentComposerInterrupt.escapeHint
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if isStopping {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 12, weight: .bold))
                }
            }
            .frame(width: 18, height: 18)
        }
        .buttonStyle(AgentComposerStopButtonStyle())
        .disabled(isStopping)
        .accessibilityLabel("Stop")
        .accessibilityValue(isStopping ? "Stopping" : "")
        .accessibilityHint(accessibilityHint)
    }
}

/// Send's geometry in system red, which stays apart from Blocked's red in
/// `AgentStatusPalette`.
private struct AgentComposerStopButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .frame(width: 32, height: 32)
            .background(Color(uiColor: .systemRed), in: Circle())
            .frame(width: 44, height: 44)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .contentShape(.circle)
    }
}

private struct ComposerOverlayReplacementLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        if subviews.count > 1 {
            return subviews[1].sizeThatFits(proposal)
        }
        if let first = subviews.first {
            return first.sizeThatFits(proposal)
        }
        return .zero
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let childProposal = ProposedViewSize(bounds.size)
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: childProposal)
        }
    }
}

/// Puts another view in the input's place. The draft lives in the store,
/// so it comes back with the input.
private struct ComposerInputReplacement: ViewModifier {
    let replacement: AnyView?

    func body(content: Content) -> some View {
        if let replacement { replacement } else { content }
    }
}

private struct AgentComposerTextEditor: UIViewRepresentable {
    let text: String
    let selectedRange: NSRange
    let onEdit: (String, NSRange) -> Void
    @Binding var isFocused: Bool
    let keyboardPresentation: AgentComposerKeyboardPresentation
    /// How many lines show before the draft scrolls; one folds it to its
    /// first line.
    let lineLimit: Int
    var isMonospaced = false
    var isVisuallyHidden = false
    let keyboardHandoffID: UUID?
    let isKeyboardHandoffCurrent: (UUID) -> Bool
    let onFirstResponderRequest: (UUID, Bool) -> Void
    let onKeyboardHandoffSettled: (UUID) -> Void
    let onHardwareReturn: () -> Void
    var onHardwareEscape: (() -> Void)? = nil
    /// Whether the input method holds marked text, which a draft write
    /// from the store would destroy.
    let onComposingChange: (Bool) -> Void
    /// Paste Image, for a system paste of a clipboard holding an image and no text.
    var onPasteImage: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onEdit: onEdit, onComposingChange: onComposingChange, isFocused: $isFocused)
    }

    static func dismantleUIView(_: AgentComposerUITextView, coordinator: Coordinator) {
        coordinator.onComposingChange(false)
    }

    func makeUIView(context: Context) -> AgentComposerUITextView {
        let textView = AgentComposerUITextView()
        textView.delegate = context.coordinator
        textView.backgroundColor = .clear
        textView.adjustsFontForContentSizeCategory = true
        textView.textContainer.lineFragmentPadding = 0
        textView.updateMonospaced(isMonospaced)
        textView.updateVisuallyHidden(isVisuallyHidden)
        textView.onKeyboardHandoffSettled = onKeyboardHandoffSettled
        textView.onHardwareReturn = onHardwareReturn
        textView.onHardwareEscape = onHardwareEscape
        textView.onPasteImage = onPasteImage
        return textView
    }

    func updateUIView(_ textView: AgentComposerUITextView, context: Context) {
        context.coordinator.onEdit = onEdit
        context.coordinator.onComposingChange = onComposingChange
        textView.updateMonospaced(isMonospaced)
        textView.updateVisuallyHidden(isVisuallyHidden)
        if textView.text != text {
            textView.text = text
            textView.undoManager?.removeAllActions()
        }
        if textView.selectedRange != selectedRange {
            textView.selectedRange = selectedRange
        }
        textView.updateLineLimit(lineLimit)
        textView.updateKeyboard(presentation: keyboardPresentation)
        textView.onKeyboardHandoffSettled = onKeyboardHandoffSettled
        textView.onHardwareReturn = onHardwareReturn
        textView.onHardwareEscape = onHardwareEscape
        textView.onPasteImage = onPasteImage
        let shouldFocus = isFocused
        let coordinator = context.coordinator
        coordinator.wantsFocus = shouldFocus
        guard shouldFocus != textView.isFirstResponder else { return }
        // Focus asked for before the view has a window is a keyboard
        // inherited from the screen being replaced (see `onAppear`); it is
        // claimed as the view reaches the window, not a turn later.
        textView.claimsKeyboardWhenReady =
            shouldFocus && keyboardHandoffID == nil && textView.window == nil
        DispatchQueue.main.async { [weak textView] in
            guard let textView else { return }
            if shouldFocus {
                guard !textView.isFirstResponder else { return }
                if let keyboardHandoffID {
                    guard textView.window != nil,
                          isKeyboardHandoffCurrent(keyboardHandoffID)
                    else {
                        onFirstResponderRequest(keyboardHandoffID, false)
                        return
                    }
                    onFirstResponderRequest(
                        keyboardHandoffID,
                        textView.requestKeyboardHandoff(id: keyboardHandoffID))
                } else {
                    textView.becomeFirstResponder()
                }
            } else {
                // UIKit can flush a pending update from inside
                // `becomeFirstResponder`, after the view is first responder
                // but before `textViewDidBeginEditing` records it. That
                // update's stale `false` must not undo the focus it raced.
                guard !coordinator.wantsFocus else { return }
                _ = textView.resignFirstResponder()
            }
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: AgentComposerUITextView,
        context _: Context
    ) -> CGSize? {
        guard let width = proposal.width else { return nil }
        let span = PerfTrace.begin("chat.composer.size")
        defer { PerfTrace.end(span) }
        let minimumHeight = uiView.bodySingleLineHeight
        if uiView.text.isEmpty {
            if uiView.isScrollEnabled {
                uiView.isScrollEnabled = false
            }
            return CGSize(width: width, height: minimumHeight)
        }
        let measured = uiView.draftSize(fitting: width)
        let maximumHeight = max(
            minimumHeight,
            uiView.draftLineHeight * CGFloat(lineLimit)
                + uiView.textContainerInset.top
                + uiView.textContainerInset.bottom)
        let height = min(max(minimumHeight, measured.height), maximumHeight)
        // Written only when it changes: SwiftUI asks for this size many
        // times a layout, and the write alone has the text view lay out.
        let scrolls = lineLimit > 1 && measured.height > maximumHeight
        if uiView.isScrollEnabled != scrolls {
            uiView.isScrollEnabled = scrolls
        }
        return CGSize(width: width, height: height)
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var onEdit: (String, NSRange) -> Void
        var onComposingChange: (Bool) -> Void
        /// The latest focus intent, from either SwiftUI or UIKit, so a
        /// deferred focus change can recheck it before acting.
        var wantsFocus = false
        private var isFocused: Binding<Bool>
        private var foldedSelection: NSRange?

        init(
            onEdit: @escaping (String, NSRange) -> Void,
            onComposingChange: @escaping (Bool) -> Void,
            isFocused: Binding<Bool>
        ) {
            self.onEdit = onEdit
            self.onComposingChange = onComposingChange
            self.isFocused = isFocused
        }

        func textViewDidChange(_ textView: UITextView) {
            onEdit(textView.text, textView.selectedRange)
            onComposingChange(textView.markedTextRange != nil)
            textView.invalidateIntrinsicContentSize()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            onEdit(textView.text, textView.selectedRange)
            onComposingChange(textView.markedTextRange != nil)
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn _: NSRange,
            replacementText text: String
        ) -> Bool {
            (textView as? AgentComposerUITextView)?.acceptsReplacement(text) ?? true
        }

        /// A tap into the folded input lands in the one line it shows; the
        /// caret goes back where the draft was left.
        func textViewShouldBeginEditing(_ textView: UITextView) -> Bool {
            foldedSelection = textView.textContainer.maximumNumberOfLines == 1
                ? textView.selectedRange : nil
            return true
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            wantsFocus = true
            isFocused.wrappedValue = true
            guard let selection = foldedSelection else { return }
            foldedSelection = nil
            // UIKit places a tap's caret after editing begins.
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView, textView.isFirstResponder,
                      NSMaxRange(selection) <= (textView.text as NSString).length
                else { return }
                textView.selectedRange = selection
                onEdit(textView.text, selection)
                textView.scrollRangeToVisible(selection)
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            wantsFocus = false
            isFocused.wrappedValue = false
            onComposingChange(textView.markedTextRange != nil)
        }
    }
}

/// What a hardware Return does in the Composer.
enum ComposerHardwareReturn {
    /// Return and keypad Enter send. Any of Shift, Option, Control or Command
    /// leaves the press to UIKit: a new line, or ⌘↩'s scene command. So does
    /// text the input method is still composing, which Return commits.
    static func sends(
        keyCode: UIKeyboardHIDUsage,
        modifierFlags: UIKeyModifierFlags,
        hasMarkedText: Bool
    ) -> Bool {
        (keyCode == .keyboardReturnOrEnter || keyCode == .keypadEnter)
            && !hasMarkedText
            && modifierFlags.isDisjoint(with: [.shift, .alternate, .control, .command])
    }
}

/// Keeps the Composer first-responder while switching between the system
/// keyboard and an app-owned tools dock. Tools mode suppresses UIKit's soft
/// keyboard with a zero-height input view; the dock already occupies the
/// measured keyboard footprint behind it, so removing the candidate row never
/// exposes an intermediate gap.
final class AgentComposerUITextView: UITextView {
    static var toolsDockReleasesFocus: Bool {
        AgentComposerKeyboardPresentation.toolsDockReleasesFocus
    }

    private lazy var suppressedSoftKeyboard = TerminalSuppressedSoftKeyboardView()
    private var keyboardPresentation: AgentComposerKeyboardPresentation = .hidden
    private var needsInputViewReload = false
    var onKeyboardHandoffSettled: ((UUID) -> Void)?
    private var activeKeyboardHandoffID: UUID?
    private var isRequestingKeyboardHandoff = false
    /// Focus requested before the view is in a window. The keyboard is then
    /// taken over in the same pass the view is inserted — while the surface
    /// it inherits from is still first responder — so UIKit moves it between
    /// responders instead of hiding it when that surface leaves the window
    /// and presenting it again a turn later. `HeelerTerminalView` claims an
    /// inherited keyboard the same way from `didMoveToWindow`.
    var claimsKeyboardWhenReady = false
    private var laidOutHeight: CGFloat = 0
    /// Sends the draft for a hardware Return, the way the Send button does.
    var onHardwareReturn: (() -> Void)?
    var onHardwareEscape: (() -> Void)?
    var onPasteImage: (() -> Void)?
    private var isMonospaced = false
    private var hasAppliedTypography = false
    private var isVisuallyHidden = false

    private var pastesAttachment: Bool {
        let board = UIPasteboard.general
        return onPasteImage != nil
            && ClipboardAttachment.canPasteInTextView(
                types: board.types,
                hasImages: board.hasImages,
                hasStrings: board.hasStrings)
    }

    /// The keyboard's clipboard suggestion, the edit menu and ⌘V all send this.
    /// `paste(itemProviders:)` stays UITextView's: UIKit calls it only after
    /// `canPaste(_:)`, which UITextView grants to text alone, so taking the
    /// clipboard's media there would replace the text it was handed.
    override func paste(_ sender: Any?) {
        if pastesAttachment, let onPasteImage {
            onPasteImage()
        } else {
            super.paste(sender)
        }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(UIResponderStandardEditActions.paste(_:)), pastesAttachment { return true }
        return super.canPerformAction(action, withSender: sender)
    }
    /// Return presses taken for sending. Their releases stay here too, and
    /// UIKit's own new line for them is refused (see `acceptsReplacement`).
    private var sendingReturnPresses: Set<ObjectIdentifier> = []
    private var consumedEscapePresses: Set<ObjectIdentifier> = []

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, claimsKeyboardWhenReady else { return }
        claimsKeyboardWhenReady = false
        holdingViewChainUntilNextTurn { _ = becomeFirstResponder() }
    }

    /// A hardware Return sends and Shift-Return starts a new line. The
    /// software keyboard's Return arrives as text, not a press, so it keeps
    /// starting a new line.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var forwarded: Set<UIPress> = []
        for press in presses {
            if let key = press.key,
               ComposerHardwareReturn.sends(
                   keyCode: key.keyCode,
                   modifierFlags: key.modifierFlags,
                   hasMarkedText: markedTextRange != nil)
            {
                beginHardwareReturn(token: ObjectIdentifier(press))
            } else if let key = press.key,
                let onHardwareEscape,
                key.keyCode == .keyboardEscape,
                markedTextRange == nil,
                key.modifierFlags.isDisjoint(with: [.shift, .alternate, .control, .command])
            {
                consumedEscapePresses.insert(ObjectIdentifier(press))
                onHardwareEscape()
            } else {
                forwarded.insert(press)
            }
        }
        guard !forwarded.isEmpty else { return }
        super.pressesBegan(forwarded, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let forwarded = presses.filter {
            let token = ObjectIdentifier($0)
            let wasReturn = endHardwareReturn(token: token)
            let wasEscape = consumedEscapePresses.remove(token) != nil
            return !wasReturn && !wasEscape
        }
        guard !forwarded.isEmpty else { return }
        super.pressesEnded(forwarded, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let forwarded = presses.filter {
            let token = ObjectIdentifier($0)
            let wasReturn = endHardwareReturn(token: token)
            let wasEscape = consumedEscapePresses.remove(token) != nil
            return !wasReturn && !wasEscape
        }
        guard !forwarded.isEmpty else { return }
        super.pressesCancelled(forwarded, with: event)
    }

    /// The consume path `pressesBegan` uses. Tests drive it directly because
    /// `UIPress` cannot be constructed in the suite.
    func beginHardwareReturn(token: ObjectIdentifier) {
        sendingReturnPresses.insert(token)
        onHardwareReturn?()
    }

    /// Whether the press was one taken for sending.
    @discardableResult
    func endHardwareReturn(token: ObjectIdentifier) -> Bool {
        sendingReturnPresses.remove(token) != nil
    }

    /// While a Return taken for sending is down, a new line UIKit types for it
    /// anyway is not the user's.
    func acceptsReplacement(_ text: String) -> Bool {
        sendingReturnPresses.isEmpty || text != "\n"
    }

    /// A press's release goes to whichever responder holds the keyboard then,
    /// so one taken for sending is forgotten here rather than left to refuse
    /// every later new line.
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            needsInputViewReload = false
            sendingReturnPresses.removeAll()
            consumedEscapePresses.removeAll()
        }
        return resigned
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        applyComposerInputTraits()
        installKeyboardObservers()
        installDraftObserver()
        installTypographyTraitObserver()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        applyComposerInputTraits()
        installKeyboardObservers()
        installDraftObserver()
        installTypographyTraitObserver()
    }

    struct TypographyMetrics {
        let bodyFont: UIFont
        let monoFont: UIFont
        let scale: CGFloat
        let bodySingleLineHeight: CGFloat
        let monoVerticalExtraInset: CGFloat
        let bodyLineHeight: CGFloat
        let monoLineHeight: CGFloat
    }

    private static var cachedTypography: TypographyMetrics?

    static func verticalTextInset(isMonospaced: Bool, traits: UITraitCollection) -> CGFloat {
        8 + (isMonospaced ? typographyMetrics(for: traits).monoVerticalExtraInset : 0)
    }

    static func typographyMetrics(for traitCollection: UITraitCollection) -> TypographyMetrics {
        let body = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        if let cached = Self.cachedTypography, cached.bodyFont == body, cached.scale == scale {
            return cached
        }
        let mono = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .monospacedSystemFont(ofSize: 15, weight: .regular),
            compatibleWith: traitCollection)
        let probe = UITextView()
        probe.textContainer.lineFragmentPadding = 0
        probe.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        let fitting = CGSize(width: CGFloat(200), height: CGFloat.greatestFiniteMagnitude)
        probe.font = body
        probe.text = ""
        let bodyEmpty = probe.sizeThatFits(fitting).height
        probe.text = "Ag"
        let bodySample = probe.sizeThatFits(fitting).height
        let bodyHeight = max(bodyEmpty, bodySample)
        probe.font = mono
        probe.text = ""
        let monoEmpty = probe.sizeThatFits(fitting).height
        probe.text = "Ag"
        let monoSample = probe.sizeThatFits(fitting).height
        let monoHeight = max(monoEmpty, monoSample)
        let extra = (max(0, (bodyHeight - monoHeight) / 2) * scale).rounded(.down) / scale
        let metrics = TypographyMetrics(
            bodyFont: body,
            monoFont: mono,
            scale: scale,
            bodySingleLineHeight: max(36, bodyHeight),
            monoVerticalExtraInset: extra,
            bodyLineHeight: Self.measuredLineHeight(for: body, scale: scale),
            monoLineHeight: Self.measuredLineHeight(for: mono, scale: scale))
        Self.cachedTypography = metrics
        return metrics
    }

    private static func measuredLineHeight(for font: UIFont, scale: CGFloat) -> CGFloat {
        func pitch(_ sample: String) -> CGFloat {
            func height(_ text: String) -> CGFloat {
                NSAttributedString(string: text, attributes: [.font: font]).boundingRect(
                    with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
                ).height
            }
            return height(sample + "\n" + sample) - height(sample)
        }
        return (max(font.lineHeight, pitch("Ag"), pitch("中")) * scale).rounded(.up) / scale
    }

    private func installTypographyTraitObserver() {
        registerForTraitChanges([
            UITraitPreferredContentSizeCategory.self,
            UITraitDisplayScale.self,
        ]) { (self: Self, _: UITraitCollection) in
            self.applyTypography()
        }
    }

    private func typographyMetrics() -> TypographyMetrics {
        Self.typographyMetrics(for: traitCollection)
    }

    var bodySingleLineHeight: CGFloat {
        typographyMetrics().bodySingleLineHeight
    }

    func updateMonospaced(_ monospaced: Bool) {
        if hasAppliedTypography, monospaced == isMonospaced { return }
        isMonospaced = monospaced
        applyTypography()
    }

    func updateVisuallyHidden(_ hidden: Bool) {
        guard isVisuallyHidden != hidden else { return }
        isVisuallyHidden = hidden
        applyVisualVisibility()
    }

    private func applyVisualVisibility() {
        let textColor: UIColor = isVisuallyHidden ? .clear : .label
        if self.textColor != textColor {
            self.textColor = textColor
        }
        var attrs = typingAttributes
        if (attrs[.foregroundColor] as? UIColor) != textColor {
            attrs[.foregroundColor] = textColor
            typingAttributes = attrs
        }
        let targetTint: UIColor? = isVisuallyHidden ? .clear : nil
        if tintColor != targetTint {
            tintColor = targetTint
        }
        showsVerticalScrollIndicator = !isVisuallyHidden
        showsHorizontalScrollIndicator = !isVisuallyHidden
        accessibilityElementsHidden = isVisuallyHidden
    }

    private func applyTypography() {
        hasAppliedTypography = true
        let metrics = typographyMetrics()
        let targetFont = isMonospaced ? metrics.monoFont : metrics.bodyFont
        let verticalInset: CGFloat = 8 + (isMonospaced ? metrics.monoVerticalExtraInset : 0)
        let targetInset = UIEdgeInsets(top: verticalInset, left: 0, bottom: verticalInset, right: 0)
        let targetLabel = isMonospaced
            ? String(localized: "Shell command")
            : String(localized: "Message the Agent")
        if accessibilityLabel != targetLabel {
            accessibilityLabel = targetLabel
        }
        var changed = false
        if font != targetFont {
            font = targetFont
            changed = true
        }
        if (typingAttributes[.font] as? UIFont) != targetFont {
            var attrs = typingAttributes
            attrs[.font] = targetFont
            typingAttributes = attrs
            changed = true
        }
        if textContainerInset != targetInset {
            textContainerInset = targetInset
            changed = true
        }
        applyVisualVisibility()
        if changed {
            invalidateIntrinsicContentSize()
        }
    }

    /// The draft is local text until Send, so it autocorrects and spell
    /// checks like any message field; the terminal never does, because its
    /// keystrokes reach the PTY at once. The candidate bar this adds changes
    /// the keyboard's height across the Direct Input handoff, which
    /// `TerminalKeyboardInset` settles. Smart punctuation and inline
    /// predictions stay off: prompts often carry code.
    private func applyComposerInputTraits() {
        autocorrectionType = .yes
        spellCheckingType = .yes
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        inlinePredictionType = .no
    }

    private func installKeyboardObservers() {
        for name: Notification.Name in [
            UIResponder.keyboardDidShowNotification,
            UIResponder.keyboardDidChangeFrameNotification,
        ] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(keyboardFrameDidSettle(_:)),
                name: name,
                object: nil)
        }
    }

    @objc private func keyboardFrameDidSettle(_ notification: Notification) {
        guard isFirstResponder, let window, window.isKeyWindow,
              let endFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey]
                as? CGRect,
              let guideFrame = TerminalKeyboardInset.keyboardLayoutGuideFrame(in: window)
        else { return }
        let frameInWindow = window.convert(endFrame, from: window.screen.coordinateSpace)
        guard TerminalKeyboardInset.keyboardFrame(
            frameInWindow,
            matches: guideFrame,
            in: window)
        else { return }
        guard let activeKeyboardHandoffID else { return }
        self.activeKeyboardHandoffID = nil
        guard isRequestingKeyboardHandoff else {
            onKeyboardHandoffSettled?(activeKeyboardHandoffID)
            return
        }
        // iOS 26 publishes the settled frame from inside
        // `becomeFirstResponder`, before the requester has learned the
        // request succeeded; reporting it now would be discarded as unknown
        // and leave the handoff to its fallback.
        DispatchQueue.main.async { [weak self] in
            self?.onKeyboardHandoffSettled?(activeKeyboardHandoffID)
        }
    }

    @discardableResult
    func requestKeyboardHandoff(id: UUID) -> Bool {
        guard window != nil else { return false }
        activeKeyboardHandoffID = id
        isRequestingKeyboardHandoff = true
        let accepted = becomeFirstResponder()
        isRequestingKeyboardHandoff = false
        if !accepted {
            activeKeyboardHandoffID = nil
        }
        return accepted
    }

    /// Folding scrolls the draft to its top, so a caret further down comes
    /// back into view as the open Composer grows the view.
    override func layoutSubviews() {
        super.layoutSubviews()
        updateEdgeFade()
        defer { laidOutHeight = bounds.height }
        guard laidOutHeight > 0, bounds.height > laidOutHeight, isFirstResponder,
              textContainer.maximumNumberOfLines == 0
        else { return }
        scrollRangeToVisible(selectedRange)
    }

    /// The height one line of the draft takes as laid out, in whichever
    /// script it is written: Chinese falls back to a taller face than the
    /// body font, so a limit counted in body lines cut its lines short.
    var draftLineHeight: CGFloat {
        guard let font else { return 20 }
        let metrics = typographyMetrics()
        if font == metrics.bodyFont { return metrics.bodyLineHeight }
        if font == metrics.monoFont { return metrics.monoLineHeight }
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        if let lineHeight, lineHeight.font == font, lineHeight.scale == scale {
            return lineHeight.height
        }
        let height = Self.measuredLineHeight(for: font, scale: scale)
        lineHeight = (font, scale, height)
        return height
    }

    /// `draftLineHeight` as last worked out, for the font and scale it was
    /// worked out in.
    private var lineHeight: (font: UIFont, scale: CGFloat, height: CGFloat)?

    /// The size the whole draft takes at `width`, measured again only after
    /// the draft, its font, or how it wraps has changed. SwiftUI asks for it
    /// many times in one layout, and again whenever a view around the
    /// Composer updates, and each measurement lays the text out.
    func draftSize(fitting width: CGFloat) -> CGSize {
        let key = DraftFitting(
            width: width, revision: draftRevision, font: font, inset: textContainerInset,
            padding: textContainer.lineFragmentPadding, maximumLines: textContainer.maximumNumberOfLines)
        if let fitted, fitted.key == key { return fitted.size }
        let size = sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        fitted = (key, size)
        return size
    }

    /// What a measurement of the draft depends on.
    private struct DraftFitting: Equatable {
        let width: CGFloat
        let revision: Int
        let font: UIFont?
        let inset: UIEdgeInsets
        let padding: CGFloat
        let maximumLines: Int
    }

    private var fitted: (key: DraftFitting, size: CGSize)?
    /// Counts the draft's edits, to its text and to how it is styled.
    private var draftRevision = 0

    private func installDraftObserver() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(draftDidChange),
            name: NSTextStorage.didProcessEditingNotification, object: textStorage)
    }

    @objc private func draftDidChange() {
        draftRevision &+= 1
    }

    /// The caret keeps the inset's padding around it, so the line it is on
    /// never ends in the faded band at the editor's edge.
    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
        let padding = UIEdgeInsets(
            top: -textContainerInset.top, left: 0, bottom: -textContainerInset.bottom, right: 0)
        super.scrollRectToVisible(rect.inset(by: padding), animated: animated)
    }

    private lazy var edgeFade = CAGradientLayer()

    /// A draft taller than the editor fades out across the inset at the
    /// edge it continues past, rather than a line cut off against the
    /// Composer's border.
    private func updateEdgeFade() {
        let overflow = contentSize.height - bounds.height
        let fadesTop = isScrollEnabled && overflow > 0.5 && contentOffset.y > 0.5
        let fadesBottom = isScrollEnabled && overflow > 0.5 && contentOffset.y < overflow - 0.5
        guard fadesTop || fadesBottom, bounds.height > 0 else {
            if layer.mask != nil { layer.mask = nil }
            return
        }
        // Clear through most of the inset, where only the next line's edge
        // shows, and opaque just past it, where a whole line starts.
        func stop(_ y: CGFloat) -> NSNumber { NSNumber(value: Double(min(1, max(0, y / bounds.height)))) }
        let top = textContainerInset.top
        let bottom = bounds.height - textContainerInset.bottom
        let clear = UIColor.clear.cgColor
        let opaque = UIColor.black.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edgeFade.frame = bounds
        edgeFade.colors = [
            fadesTop ? clear : opaque, fadesTop ? clear : opaque, opaque,
            opaque, fadesBottom ? clear : opaque, fadesBottom ? clear : opaque,
        ]
        edgeFade.locations = [0, stop(top - 3), stop(top + 2), stop(bottom - 2), stop(bottom + 3), 1]
        layer.mask = edgeFade
        CATransaction.commit()
    }

    /// One line truncates the draft after its first line, shown from the
    /// top; more wraps it in full, as typing needs.
    func updateLineLimit(_ lineLimit: Int) {
        let maximumLines = lineLimit == 1 ? 1 : 0
        guard textContainer.maximumNumberOfLines != maximumLines else { return }
        textContainer.maximumNumberOfLines = maximumLines
        textContainer.lineBreakMode = maximumLines == 1 ? .byTruncatingTail : .byWordWrapping
        if maximumLines == 1 {
            setContentOffset(.zero, animated: false)
        }
        invalidateIntrinsicContentSize()
    }

    func updateKeyboard(presentation: AgentComposerKeyboardPresentation) {
        guard presentation != keyboardPresentation else { return }
        keyboardPresentation = presentation
        let previousInputView = inputView
        switch presentation {
        case .tools:
            inputView = suppressedSoftKeyboard
        case .hidden, .system:
            inputView = nil
        }
        guard isFirstResponder else {
            needsInputViewReload = false
            return
        }
        let inputViewChanged = inputView !== previousInputView
        guard inputViewChanged || needsInputViewReload else { return }
        if presentation == .hidden || (presentation == .tools && Self.toolsDockReleasesFocus) {
            needsInputViewReload = true
            return
        }
        needsInputViewReload = false
        DispatchQueue.main.async { [weak self] in
            guard let self, isFirstResponder else { return }
            UIView.performWithoutAnimation {
                self.reloadInputViews()
            }
        }
    }
}

/// The tools dock's tab row: the terminal's dock and Chat's.
struct ToolsKeyboardTabBar: View {
    let tabs: [TerminalKeysTab]
    @Binding var selection: TerminalKeysTab

    var body: some View {
        HStack(spacing: 4) {
            ForEach(tabs) { @Sendable tab in
                MainActorContent {
                    let isSelected = selection == tab
                    Button {
                        selection = tab
                    } label: {
                        Image(systemName: tab.systemImageName)
                            .font(.body)
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(
                                isSelected ? Color(uiColor: .secondarySystemFill) : .clear,
                                in: .rect(cornerRadius: 8))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tab.accessibilityLabel)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
    }
}

struct AgentToolsKeyboard: View {
    /// The screen routes authored text according to the active input mode.
    let insertText: (String) -> Void
    let context: TerminalKeysContext
    let keyboardControl: TerminalKeyboardControl
    let inputMode: AgentInputMode
    let height: CGFloat
    let quickKeysEnabled: Bool
    let sendQuickKey: (AgentQuickKey) -> Void
    @State private var selectedTab: TerminalKeysTab = .controls

    private var tabs: [TerminalKeysTab] {
        context.tabs
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch selectedTab {
                case .controls:
                    if inputMode == .direct {
                        TerminalFullKeyboard(
                            isEnabled: quickKeysEnabled,
                            keyboardControl: keyboardControl,
                            send: sendQuickKey)
                    } else {
                        AgentControlKeyboard(
                            isEnabled: quickKeysEnabled,
                            keyboardControl: keyboardControl,
                            send: sendQuickKey)
                    }
                case .skills:
                    if let skills = context.skills {
                        SkillsKeyboardPane(
                            store: skills.store,
                            onInsert: { skill in
                                insertText(skill.insertionText)
                                selectedTab = .controls
                            },
                            onViewContent: skills.viewContent)
                    }
                case .snippets:
                    SnippetsKeyboardPane(
                        store: context.settings.snippets,
                        onSend: { snippet in
                            insertText(snippet.body)
                            selectedTab = .controls
                        },
                        onManage: context.manageSnippets)
                case .appearance:
                    TerminalAppearancePane(
                        themes: context.settings.themes,
                        zoom: context.settings.zoom,
                        fonts: context.settings.fonts)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            ToolsKeyboardTabBar(tabs: tabs, selection: $selectedTab)
        }
        .frame(height: height)
        .clipped()
        .background(Color(uiColor: .systemBackground).ignoresSafeArea(edges: .bottom))
        .onChange(of: selectedTab) { _, tab in
            guard tab == .skills, let skills = context.skills else { return }
            Task { await skills.store.loadIfNeeded() }
        }
    }
}
