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
    let hostName: String
    let targets: [SendToTarget]
    let rows: @MainActor () -> [SendToRow]
    let send: (String, SendToTarget) async throws -> SendToDelivery
    let open: (SendToTarget.ID) -> Void
    let offersMentions: Bool

    @MainActor
    init?(
        from sender: ConsoleAgent, console: ConsoleStore, offersMentions: Bool = true,
        open: @escaping (SendToTarget.ID) -> Void
    ) {
        guard console.capabilities(for: sender.hostID).composerSend else { return nil }
        hostName = sender.hostName
        targets = console.sendToTargets(for: sender)
        rows = { [console] in console.sendToRows(for: sender) }
        send = { [console] text, target in
            try await console.sendToAgent(text, from: sender, to: target.id)
        }
        self.open = open
        self.offersMentions = offersMentions
    }
}

enum AgentComposerSendToNotice: Equatable {
    case sent(SendToTarget)
    case held(SendToTarget)
    case failed(SendToTarget, String)

    var kind: SendToNoticeKind {
        switch self {
        case .sent: .sent
        case .held: .held
        case .failed: .failed
        }
    }

    var target: SendToTarget {
        switch self {
        case .sent(let target), .held(let target), .failed(let target, _): target
        }
    }
}

private enum ComposerSuggestions {
    case commands([ChatCommand])
    case mentions(AgentComposerSendTo, AgentMentionTrigger)
    case skills(SkillsPaneStore, SkillSuggestionTrigger)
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

struct AgentComposerKeyPath {
    enum Route: Equatable, Sendable {
        case unavailable
        case herdrNames
        case encoded
    }

    var route: Route
    let keys: ChatAgentKeysStore
    var isChangingSetting = false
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

    var offersAttachments: Bool {
        addImage != nil || addFile != nil
    }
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
    var keyboardInset: TerminalKeyboardInset? = nil
    var suggestionCeiling: CGFloat = 0
    var suggestionsCoverCeiling: (Bool) -> Void = { _ in }
    var modelButtons: AgentComposerModelButtons? = nil
    var keyPath: AgentComposerKeyPath? = nil
    var addressee: String? = nil
    var statusOverride: AgentStatus? = nil
    var onEscape: (() -> Void)? = nil
    @State private var declinedAddressee: String?
    @State private var sendToNotice: AgentComposerSendToNotice?
    @State private var sendToNoticeShownAt: ContinuousClock.Instant?
    @State private var sendToNoticeSerial = 0
    @State private var sendToNoticeDraft = ""
    @State private var sendingTo: SendToTarget?
    @State private var pickerPresentation: SendToPickerPresentation?
    @State private var isPickerShown = false
    @State private var returnsFocusFromPicker = false
    @State private var lacksRoomAboveCard = false
    @State private var editorBottom = CGFloat.zero
    @State private var keyNotice: String?
    @State private var isKeyFailureDismissed = false
    @State private var keyRowWidth: CGFloat = 0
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
    @Environment(\.themeColors) private var themeColors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ScaledMetric(relativeTo: .body) private var pickerRowHeight = SendToPickerPresentation.rowHeight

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
                if !floatsOverConversation {
                    statusPlace
                        .environment(\.colorScheme, chromeColorScheme)
                }

                ComposerCardLayout(suggestionOverlap: suggestionOverlap, suggestionTop: suggestionTop) {
                    cardSurface
                        .layoutValue(key: ComposerCardLayout.PartKey.self, value: .card)
                    VStack(spacing: 0) {
                        if floatsOverConversation {
                            // Clear of the keyboard grabber while it shows.
                            if isMemberInStatusPlace, let member = shownMember {
                                memberChip(member)
                                    .padding(.horizontal, inputAreaInsets.leading)
                                    .padding(.top, 10)
                            } else {
                                statusPlace
                                    .padding(.top, statusPlaceTop)
                                    .opacity(suggestionOverlap > 0 ? 0 : 1)
                            }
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
                    .clipShape(
                        UnevenRoundedRectangle(
                            topLeadingRadius: opensCardTop ? 0 : 24, bottomLeadingRadius: 24,
                            bottomTrailingRadius: 24, topTrailingRadius: opensCardTop ? 0 : 24, style: .continuous))
                    .coordinateSpace(.named(Self.cardSpace))
                    .onGeometryChange(for: Bool.self) {
                        $0.frame(in: .global).minY - ComposerSuggestionPlace.screenMargin
                            < ComposerSuggestionPlace.minimumRoom
                    } action: {
                        lacksRoomAboveCard = $0
                    }
                    .layoutValue(key: ComposerCardLayout.PartKey.self, value: .content)
                    if let suggestions = shownSuggestions {
                        ComposerSuggestionPanel(
                            isBelowText: suggestionTop != nil, ceiling: suggestionCeiling,
                            coversCeiling: suggestionsCoverCeiling
                        ) {
                            suggestionList(suggestions)
                        }
                        .clipShape(
                            UnevenRoundedRectangle(
                                topLeadingRadius: opensCardTop ? 24 : 0, bottomLeadingRadius: opensCardTop ? 0 : 24,
                                bottomTrailingRadius: opensCardTop ? 0 : 24, topTrailingRadius: opensCardTop ? 24 : 0,
                                style: .continuous))
                        .layoutValue(key: ComposerCardLayout.PartKey.self, value: .suggestions)
                    }
                    cardFrame
                        .layoutValue(key: ComposerCardLayout.PartKey.self, value: .card)
                }
                .composerDropDestination(
                    isEnabled: ComposerDropPolicy.acceptsDrops(in: inputMode)
                        && actions.offersAttachments && !store.isCommandMode,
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
                guard offersSend, !isPickerShown else { return }
                if let sendTo, let target = store.recipient?.agent {
                    await sendToAgent(sendTo, target)
                    return
                }
                await deliverDraft { await store.send(policy: activeSendPolicy) }
            }))
        .modifier(ComposerVoiceSetupSheet(isPresented: $isVoiceSetupPresented))
        .sheet(isPresented: pickerShown(asPopover: false), onDismiss: pickerDidClose) { picker }
        .onChange(of: isPickerShown) { _, isShown in
            if !isShown { pickerWillClose() }
        }
        .onDisappear { keyboardInset?.leaveSheet(keyboardReturns: false) }
        .modifier(ComposerAttachmentPreview(item: $previewedImage, attachments: store.imageAttachments))
        .modifier(ComposerRecipientWatch(
            store: store,
            addressee: addressee,
            isKeyboardPresented: isKeyboardPresented,
            declinedAddressee: $declinedAddressee,
            focus: {
                guard inputReplacement == nil, liveVoiceRecorder == nil else { return }
                setKeyboardPresentation(.system)
                isInputFocused = true
            }))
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
        .task(id: sendToNoticeSerial) {
            let serial = sendToNoticeSerial
            guard let notice = sendToNotice,
                  let lifetime = SendToNoticeLifetime.lifetime(of: notice.kind) else { return }
            try? await Task.sleep(for: lifetime)
            guard !Task.isCancelled, sendToNoticeSerial == serial else { return }
            clearSendToNotice()
        }
        .onChange(of: status) { _, next in
            if next == .working || next == .blocked { retireSendToNotice(on: .incomingActivity) }
        }
        .onChange(of: store.draft) { _, draft in
            if !draft.isEmpty, draft != sendToNoticeDraft { retireSendToNotice(on: .draftEdited) }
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
                status: statusOverride ?? status,
                hostTelemetryProvider: hostTelemetryProvider,
                changes: changes,
                session: session,
                sessionControls: sessionControls,
                chromeColorScheme: chromeColorScheme)
        } else {
            AgentDetailStatusChrome(
                status: statusOverride ?? status,
                hostTelemetry: hostTelemetry,
                changes: changes,
                session: session,
                sessionControls: sessionControls,
                chromeColorScheme: chromeColorScheme)
        }
    }

    private var statusPlaceTop: CGFloat {
        isKeyboardPresented ? isSingleRow ? 12 : 16 : 10
    }

    private var suggestionOverlap: CGFloat {
        floatsOverConversation && isSingleRow && showsSuggestions ? statusPlaceTop + 14 : 0
    }

    private static var cardSpace: String { "composer.card" }

    private var suggestionTop: CGFloat? {
        lacksRoomAboveCard && !isSingleRow && showsSuggestions ? editorBottom : nil
    }

    private var opensCardTop: Bool { showsSuggestions && suggestionTop == nil }

    private var showsSuggestionTitle: Bool { !isSingleRow && suggestionTop == nil }

    private var cardSurface: some View {
        Color.clear
            .background {
                if showsSuggestions, floatsOverConversation {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(themeColors.background.opacity(0.86))
                }
            }
            .modifier(ComposerCardSurface(isGlass: floatsOverConversation))
    }

    private var cardFrame: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .fill(Color.accentColor.opacity(dropHighlight.fillOpacity))
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(composerCardStroke, lineWidth: composerCardStrokeWidth)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: store.voice.isInRecordingMode)
            }
            .allowsHitTesting(false)
            .overlay(alignment: .top) {
                KeyboardPullGrabber(isKeyboardPresented: isKeyboardPresented) {
                    hideKeyboard()
                    keyboardHandoff.keyboardWasPutAway()
                }
            }
    }

    private var sendToLine: (phase: ComposerSendToLine.Phase, target: SendToTarget)? {
        guard sendTo != nil, inputReplacement == nil else { return nil }
        if let sendingTo { return (.sending, sendingTo) }
        if case .failed(let target, _) = sendToNotice { return (.failed, target) }
        if let target = store.recipient?.agent { return (.chosen, target) }
        guard let sendToNotice else { return nil }
        return (sendToNotice.kind == .held ? .held : .sent, sendToNotice.target)
    }

    private var statusPlace: some View {
        let line = sendToLine
        return VStack(alignment: .leading, spacing: 0) {
            statusChrome
                .opacity(line == nil ? 1 : 0)
                .allowsHitTesting(line == nil)
                .accessibilityHidden(line != nil)
                .overlay {
                    if let sendTo, let line {
                        ComposerSendToLine(
                            phase: line.phase, target: line.target, rows: sendTo.rows,
                            change: openPicker,
                            open: { sendTo.open(line.target.id) },
                            dismiss: dismissSendToLine)
                            .fixedSize(horizontal: false, vertical: true)
                            .transition(.opacity)
                    }
                }
            if line?.phase == .failed, case .failed(_, let reason) = sendToNotice {
                Text(verbatim: reason)
                    .font(.footnote)
                    .foregroundStyle(.errorInk)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(EdgeInsets(top: 8, leading: 44, bottom: 2, trailing: 16))
                    .accessibilityIdentifier("composer.sendTo.failure")
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: line?.phase)
    }

    private func dismissSendToLine() {
        if store.recipient?.agent != nil { store.recipient = nil }
        clearSendToNotice()
    }

    private func pickerShown(asPopover: Bool) -> Binding<Bool> {
        Binding {
            isPickerShown && pickerPresentation?.isPopover == asPopover
        } set: { isShown in
            if !isShown { isPickerShown = false }
        }
    }

    @ViewBuilder
    private var picker: some View {
        if let sendTo, let pickerPresentation {
            SendToPicker(
                presentation: pickerPresentation, hostName: sendTo.hostName, rows: sendTo.rows,
                selectedID: store.recipient?.agent?.id,
                pick: { target in
                    store.recipient = .agent(target)
                    retireSendToNotice(on: .pickedTarget)
                    isPickerShown = false
                },
                cancel: { isPickerShown = false })
        }
    }

    private func openPicker() {
        guard let sendTo, sendingTo == nil, !isPickerShown else { return }
        let window = keyboardInset?.windowMetrics
        pickerPresentation = SendToPickerPresentation(
            isPopover: UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular,
            rowCount: sendTo.targets.count, rowHeight: pickerRowHeight,
            windowHeight: window?.height ?? 800,
            covering: isToolsKeyboardPresented ? keyboardHeight : max(0, (window?.keyboard ?? 0) - 8))
        returnsFocusFromPicker = isInputFocused
        keyboardInset?.holdUnderSheet()
        isPickerShown = true
    }

    private func pickerWillClose() {
        guard returnsFocusFromPicker else { return }
        let keptFocus = isInputFocused
        isInputFocused = true
        returnsFocusFromPicker = false
        keyboardInset?.leaveSheet(keyboardReturns: !keptFocus)
    }

    private func pickerDidClose() {
        keyboardInset?.leaveSheet(keyboardReturns: false)
    }

    /// The input with its notices and actions; a card in its place replaces
    /// all of it.
    private var inputArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !store.imageAttachments.isEmpty {
                ComposerImageStrip(
                    attachments: store.imageAttachments,
                    horizontalMargin: 12,
                    onPreview: { previewedImage = $0 },
                    onRetry: { store.retryImageAttachment(id: $0) },
                    onRemove: { store.removeImageAttachment(id: $0) })
                    .modifier(ComposerVoiceCover(isCovered: showsLiveVoiceRecorder))
            }
            VStack(alignment: .leading, spacing: 0) {
                if !isMemberInStatusPlace, let member = shownMember {
                    memberChip(member)
                        .modifier(ComposerVoiceCover(isCovered: showsLiveVoiceRecorder))
                        .transition(.opacity)
                }
                editorRow
                    .onGeometryChange(for: CGFloat.self) {
                        $0.frame(in: .named(Self.cardSpace)).maxY
                    } action: {
                        editorBottom = $0
                    }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: store.recipient?.member)
            if let failure = latestFailure {
                failureRow(failure)
                    .modifier(ComposerVoiceCover(isCovered: showsLiveVoiceRecorder))
            }
            if let unanswered = latestOutcomeUnknown {
                outcomeUnknownRow(unanswered)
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
            if let feedback = keyFeedback {
                keyFeedbackRow(feedback)
                    .modifier(ComposerVoiceCover(isCovered: showsLiveVoiceRecorder))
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
            if !isSingleRow {
                actionRow
                    .modifier(ComposerVoiceCover(isCovered: showsLiveVoiceRecorder))
            }
        }
        .onChange(of: keyUnavailable) { _, _ in keyNotice = nil }
    }

    private var shownSuggestions: ComposerSuggestions? {
        guard isInputFocused, !isSuggestionsDismissed, inputReplacement == nil, !showsLiveVoiceRecorder
        else { return nil }
        if let commands = commandSuggestions { return .commands(commands) }
        if let sendTo, let mention = mentionTrigger, !mention.matches(in: sendTo.targets).isEmpty {
            return .mentions(sendTo, mention)
        }
        if let skills, let trigger = suggestionTrigger {
            if case .loaded = skills.phase, trigger.matches(in: skills.skills).isEmpty { return nil }
            return .skills(skills, trigger)
        }
        return nil
    }

    @ViewBuilder
    private func suggestionList(_ suggestions: ComposerSuggestions) -> some View {
        switch suggestions {
        case .commands(let commands):
            ChatCommandSuggestions(
                commands: commands,
                showsTitle: showsSuggestionTitle,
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
        case .mentions(let sendTo, let mention):
            AgentComposerMentionSuggestions(
                rows: sendTo.rows,
                mention: mention,
                showsTitle: showsSuggestionTitle,
                onSelect: { store.mention($0.mention, replacing: mention.token) },
                onDismiss: { isSuggestionsDismissed = true })
        case .skills(let skills, let trigger):
            AgentComposerSkillSuggestions(
                skills: skills,
                trigger: trigger,
                showsTitle: showsSuggestionTitle,
                onSelect: { store.replaceTrailingToken(trigger.token, with: $0.insertionText) },
                onDismiss: { isSuggestionsDismissed = true })
        }
    }

    /// The input, with the buttons beside it while they share one row. The
    /// editor keeps its place in this row in both layouts: a new text view
    /// would drop the focus and any keyboard handoff in flight.
    private var editorRow: some View {
        HStack(alignment: rowAlignment, spacing: 8) {
            coverableEditorRow
            if isSingleRow {
                keyScroller(cap: ComposerKeyRowPresentation.singleRowCap(rowWidth: keyRowWidth))
                ForEach(rowButtons(buttonLayout.right), id: \.self) { rowButton($0) }
                primaryButton
                    .modifier(ComposerVoiceCover(isCovered: isVoiceBarShown || showsLiveVoiceRecorder))
            }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width in
            keyRowWidth = width
        }
    }

    private var coverableEditorRow: some View {
        HStack(alignment: rowAlignment, spacing: 8) {
            if isSingleRow {
                ForEach(rowButtons(buttonLayout.left), id: \.self) { rowButton($0) }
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
                        lineLimit: isCollapsed ? 1 : isSingleRow ? 3 : 5,
                        mentions: store.isCommandMode ? [] : store.mentions,
                        isMonospaced: store.isCommandMode,
                        isVisuallyHidden: showsLiveVoiceRecorder || coversEditorRow,
                        draftLabel: draftLabel,
                        keyboardHandoffID: keyboardHandoffID,
                        isKeyboardHandoffCurrent: isKeyboardHandoffCurrent,
                        onFirstResponderRequest: onFirstResponderRequest,
                        onKeyboardHandoffSettled: onKeyboardHandoffSettled,
                        onHardwareReturn: sendDraft,
                        onHardwareEscape: hardwareEscape,
                        onComposingChange: { store.setEditorComposing($0) },
                        onPasteImage: (actions.canBegin && !store.isCommandMode) ? actions.pasteImage : nil)
                    if store.draft.isEmpty {
                        let _ = dynamicTypeSize
                        Text(verbatim: placeholder)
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
            .frame(minWidth: keyEditorMinimumWidth, minHeight: 36, alignment: .topLeading)
            .padding(.vertical, isSingleRow && !isCollapsed ? editorRowInset : 0)
            .accessibilityElement(children: .contain)
        }
        .overlay {
            if coversEditorRow {
                voiceBar
                    .frame(height: 44)
                    .frame(maxHeight: .infinity, alignment: Alignment(horizontal: .center, vertical: rowAlignment))
                    .background(Color.black.opacity(0.001))
                    .contentShape(Rectangle())
            }
        }
    }

    private var placeholder: String {
        if store.isCommandMode { return String(localized: "Run shell command…") }
        if store.recipient?.member != nil {
            return String(
                localized: "The Agent passes it on",
                comment: "Placeholder of the message field while the message is addressed to a swarm member")
        }
        if let addressee, store.recipient == nil, declinedAddressee != addressee {
            return String(
                localized: "Tell \(addressee)",
                comment: "Placeholder of the message field: a message for this swarm member, passed on by the Agent")
        }
        return String(localized: "Message Agent")
    }

    private var draftLabel: String {
        guard !store.isCommandMode, let member = store.recipient?.member else {
            return String(localized: "Message the Agent")
        }
        return String(
            localized: "Tell \(member)",
            comment: "Placeholder of the message field: a message for this swarm member, passed on by the Agent")
    }

    private var showsSuggestions: Bool { shownSuggestions != nil }

    private var hardwareEscape: (() -> Void)? {
        if store.isCommandMode {
            return {
                withAnimation(reduceMotion ? nil : .spring(response: 0.266, dampingFraction: 1)) {
                    store.setCommandMode(false)
                }
            }
        }
        guard let onEscape else { return nil }
        return showsSuggestions ? { isSuggestionsDismissed = true } : onEscape
    }

    private var shownMember: String? {
        store.isCommandMode ? nil : store.recipient?.member
    }

    private var isMemberInStatusPlace: Bool {
        shownMember != nil && isSingleRow && isKeyboardPresented
    }

    private func memberChip(_ member: String) -> some View {
        HStack(spacing: 5) {
            Text(
                "To \(Text(verbatim: member).fontWeight(.semibold).foregroundStyle(.primary))",
                comment: "Recipient of the message above the message field: swarm member name")
                .lineLimit(1)
                .truncationMode(.middle)
            Button {
                declinedAddressee = addressee
                store.recipient = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .frame(width: 36, height: 30)
                    .contentShape(Rectangle().inset(by: -7))
            }
            .buttonStyle(.plain)
            .padding(.leading, -4)
            .accessibilityLabel(Text("Send directly to the Agent"))
            .accessibilityIdentifier("composer.member.remove")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.member")
    }

    private func rowButtons(_ side: [ComposerButton]) -> [ComposerButton] {
        side.filter { !isCollapsed || $0.showsWhenFolded }
    }

    private func rowButton(_ button: ComposerButton) -> some View {
        composerButton(button)
            .modifier(
                ComposerVoiceCover(isCovered: showsLiveVoiceRecorder || coversEditorRow && button != .voice))
    }

    private var editorRowInset: CGFloat {
        let _ = dynamicTypeSize
        return max(0, (44 - AgentComposerUITextView.typographyMetrics(for: .current).bodySingleLineHeight) / 2)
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

    /// In a single row, the recording bar takes Add's and the draft's place.
    private var coversEditorRow: Bool {
        isSingleRow && isVoiceBarShown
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
            HStack(spacing: 8) {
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
    }

    private var leadingActions: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(buttonLayout.left, id: \.self) { composerButton($0) }
            }
            keyScroller(cap: nil)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var keyVisibility: ComposerKeyRowPresentation.Visibility {
        guard keyPath != nil else { return .absent }
        let visibility = ComposerKeyRowPresentation.visibility(
            keyCount: buttonLayout.keys.count,
            isFolded: isCollapsed,
            isCovered: isVoiceBarShown || showsLiveVoiceRecorder)
        if isSingleRow, !ComposerKeyRowPresentation.singleRowFits(rowWidth: keyRowWidth) { return .absent }
        return visibility
    }

    private var keyEditorMinimumWidth: CGFloat? {
        isSingleRow && keyVisibility != .absent ? ComposerKeyRowPresentation.minimumEditorWidth : nil
    }

    private var keyUnavailable: ComposerKeyRowPresentation.Unavailable? {
        guard let keyPath else { return .noKeyPath }
        return ComposerKeyRowPresentation.unavailable(
            .init(
                hasKeyPath: keyPath.route != .unavailable,
                isConnectionAvailable: store.acceptsDelivery,
                isConnectionRecovering: store.isConnectionRecovering,
                isMessageSending: store.messages.contains { $0.state == .sending },
                isChangingSetting: keyPath.isChangingSetting,
                isStopping: store.stop.isStopping,
                isCommandMode: store.isCommandMode))
    }

    @ViewBuilder
    private func keyScroller(cap: CGFloat?) -> some View {
        let visibility = keyVisibility
        if visibility != .absent, let keyPath {
            ComposerKeyScroller(
                buttons: buttonLayout.keys,
                unavailable: keyUnavailable,
                usesHerdrNames: keyPath.route == .herdrNames,
                widthCap: cap,
                press: pressKey,
                explain: { keyNotice = $0 }
            )
            .modifier(ComposerVoiceCover(isCovered: visibility == .covered))
        }
    }

    private func pressKey(_ button: ComposerKeyButton) {
        guard let keys = keyPath?.keys else { return }
        keyNotice = nil
        isKeyFailureDismissed = false
        let names = button.names
        Task { @MainActor [store] in
            let delivery = await keys.deliver(names) {
                store.messages.contains { $0.state == .sending }
                    ? ComposerKeyCopy.reason(for: .messageSending) : nil
            }
            if case .withheld(let reason) = delivery { keyNotice = reason }
        }
    }

    private var keyFeedback: (text: String, isError: Bool)? {
        guard keyVisibility != .absent else { return nil }
        if let keyNotice { return (keyNotice, false) }
        if !isKeyFailureDismissed, let failure = keyPath?.keys.failure { return (failure, true) }
        return nil
    }

    private func keyFeedbackRow(_ feedback: (text: String, isError: Bool)) -> some View {
        HStack(spacing: 8) {
            Label(feedback.text, systemImage: feedback.isError ? "exclamationmark.triangle" : "keyboard")
                .foregroundStyle(feedback.isError ? Color.errorInk : Color.secondary)
            Spacer(minLength: 0)
            Button("Dismiss") {
                keyNotice = nil
                isKeyFailureDismissed = true
            }
        }
        .font(.footnote)
        .padding(.horizontal, 14)
        .padding(.bottom, 4)
        .accessibilityIdentifier("composer.keys.notice")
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
        let isActive = store.recipient?.agent != nil
        return Button(action: openPicker) {
            Image(systemName: "arrowshape.turn.up.right")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isActive ? Color.white : secondaryActionTint)
                .frame(width: 32, height: 32)
                .background(isActive ? Color.accentColor : secondaryActionTint.opacity(0.14), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .popover(isPresented: pickerShown(asPopover: true), arrowEdge: .bottom) {
            picker.onDisappear(perform: pickerDidClose)
        }
        .opacity(sendTo == nil ? 0.38 : 1)
        .disabled(sendTo == nil)
        .accessibilityLabel("Send To")
        .accessibilityValue(store.recipient?.agent.map { Text(verbatim: $0.name) } ?? Text(verbatim: ""))
        .accessibilityIdentifier("composer.sendTo")
    }

    private func showSendToNotice(_ notice: AgentComposerSendToNotice) {
        sendToNotice = notice
        sendToNoticeShownAt = ContinuousClock.now
        sendToNoticeDraft = store.draft
        sendToNoticeSerial += 1
    }

    private func clearSendToNotice() {
        sendToNotice = nil
        sendToNoticeShownAt = nil
        sendToNoticeSerial += 1
    }

    private func retireSendToNotice(on event: SendToNoticeEvent) {
        guard let notice = sendToNotice,
              let clearing = SendToNoticeLifetime.clearing(notice.kind, on: event) else { return }
        guard clearing == .afterDwell, let shownAt = sendToNoticeShownAt else {
            clearSendToNotice()
            return
        }
        let wait = SendToNoticeLifetime.remainingDwell(shownFor: ContinuousClock.now - shownAt)
        guard wait > .zero else {
            clearSendToNotice()
            return
        }
        let serial = sendToNoticeSerial
        Task {
            try? await Task.sleep(for: wait)
            guard sendToNoticeSerial == serial else { return }
            clearSendToNotice()
        }
    }

    private func sendToAgent(_ sendTo: AgentComposerSendTo, _ target: SendToTarget) async {
        let text = store.deliveredDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, sendingTo == nil, !store.isSendHeld else { return }
        sendingTo = target
        defer { sendingTo = nil }
        retireSendToNotice(on: .sentMessage)
        do {
            let delivery = try await sendTo.send(text, target)
            store.didSendToRecipient()
            showSendToNotice(delivery == .held ? .held(target) : .sent(target))
        } catch {
            showSendToNotice(.failed(
                target, (error as? TransportError)?.presentation.message ?? error.localizedDescription))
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
            if isSingleRow {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(secondaryActionTint)
                    .frame(width: 32, height: 32)
                    .background(secondaryActionTint.opacity(0.14), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
                    .accessibilityLabel(Text(verbatim: picker.pendingTitle ?? picker.title))
            } else {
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
            ComposerVoiceButton(voice: store.voice, session: voiceInput, tint: secondaryActionTint) {
                isVoiceSetupPresented = true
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

    private var offersAddMenu: Bool {
        AgentActionMenuPolicy.offersItems(
            in: AgentActionMenuPolicy.composerAddSections, actions: actions)
    }

    private var addMenu: some View {
        ComposerAddMenu(actions: actions, tint: secondaryActionTint, isDisabled: store.isCommandMode)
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
        if let sendTo, let target = store.recipient?.agent {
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
                    isEnabled: store.canSend && sendingTo == nil,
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
            bottom: isSingleRow ? 6 : 8,
            trailing: 12)
    }

    private var isSingleRow: Bool {
        isCollapsed || floatsOverConversation && verticalSizeClass == .compact
    }

    private var rowAlignment: VerticalAlignment { isCollapsed ? .center : .bottom }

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
        guard let trigger = AgentMentionTrigger.detect(draft: store.draft),
            !store.mentions.contains(where: { $0.token == trigger.token })
        else { return nil }
        return trigger
    }

    private var isKeyboardPresented: Bool {
        isInputFocused || isToolsKeyboardPresented || returnsFocusFromPicker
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
        } else if !returnsFocusFromPicker, !(toolsDockReleasesFocus && keyboardPresentation == .tools) {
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
        switch result {
        case .deliveredViaPrompt, .deliveredViaAttach, .pressedKey, .submittedViaAttach:
            retireSendToNotice(on: .sentMessage)
        case .ignored, .failed, .refused, .outcomeUnknown:
            break
        }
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

    private var secondaryActionTint: Color { ComposerControlStyle.secondaryTint }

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
    let rows: @MainActor () -> [SendToRow]
    let mention: AgentMentionTrigger
    let showsTitle: Bool
    let onSelect: (SendToTarget) -> Void
    let onDismiss: () -> Void

    var body: some View {
        ComposerSuggestionList(
            title: "Agents", dismissLabel: "Dismiss Agent Suggestions", showsTitle: showsTitle, onDismiss: onDismiss
        ) {
            EmptyView()
        } rows: {
            ForEach(rows().filter { $0.target.matches(mention.query) }) { @Sendable row in
                MainActorContent {
                    Button {
                        onSelect(row.target)
                    } label: {
                        SendToRowLabel(row: row, isInline: true)
                    }
                    .buttonStyle(SendToRowButtonStyle())
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent Suggestions")
    }
}

/// The Skills the typed trigger token matches, or the load in progress behind
/// them. Selecting a row swaps the token for the full invocation in the
/// draft — nothing is sent.
private struct AgentComposerSkillSuggestions: View {
    let skills: SkillsPaneStore
    let trigger: SkillSuggestionTrigger
    let showsTitle: Bool
    let onSelect: (AgentSkill) -> Void
    let onDismiss: () -> Void

    var body: some View {
        ComposerSuggestionList(
            title: "Skills", dismissLabel: "Dismiss Skill Suggestions",
            showsTitle: showsTitle || !isLoaded, onDismiss: onDismiss
        ) {
            switch skills.phase {
            case .idle, .loading:
                ProgressView()
                    .controlSize(.small)
            case .failed:
                Button("Retry") { Task { await skills.refresh() } }
                    .font(.caption)
            case .loaded:
                EmptyView()
            }
        } rows: {
            switch skills.phase {
            case .idle, .loading:
                EmptyView()
            case .failed(let message):
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
            case .loaded:
                ForEach(trigger.matches(in: skills.skills)) { @Sendable skill in
                    MainActorContent { row(for: skill) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Skill Suggestions")
    }

    private var isLoaded: Bool {
        if case .loaded = skills.phase { return true }
        return false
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
            .padding(.horizontal, 16)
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

struct ComposerOverlayReplacementLayout: Layout {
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

private struct ComposerRecipientWatch: ViewModifier {
    let store: AgentComposerStore
    let addressee: String?
    let isKeyboardPresented: Bool
    @Binding var declinedAddressee: String?
    let focus: () -> Void

    private struct Key: Equatable {
        let addressee: String?
        let takesInput: Bool
        let isBlank: Bool
    }

    private var key: Key {
        Key(
            addressee: addressee,
            takesInput: isKeyboardPresented || store.voice.blocksSend || !store.imageAttachments.isEmpty,
            isBlank: store.recipient == nil && store.draft.isEmpty && !store.isCommandMode)
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: store.inputFocusRequests) { _, _ in focus() }
            .onChange(of: addressee) { _, _ in
                declinedAddressee = nil
                store.settleRecipient()
            }
            .onChange(of: key.takesInput) { _, takesInput in
                guard !takesInput else { return }
                declinedAddressee = nil
                store.settleRecipient()
            }
            .onChange(of: key, initial: true) { _, key in
                guard key.takesInput, key.isBlank, let addressee = key.addressee, addressee != declinedAddressee
                else { return }
                store.address(addressee)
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

struct AgentComposerTextEditor: UIViewRepresentable {
    let text: String
    let selectedRange: NSRange
    let onEdit: (String, NSRange) -> Void
    @Binding var isFocused: Bool
    let keyboardPresentation: AgentComposerKeyboardPresentation
    /// How many lines show before the draft scrolls; one folds it to its
    /// first line.
    let lineLimit: Int
    var mentions: [ComposerMention] = []
    var isMonospaced = false
    var isVisuallyHidden = false
    var draftLabel = String(localized: "Message the Agent")
    var keyboardHandoffID: UUID? = nil
    var isKeyboardHandoffCurrent: (UUID) -> Bool = { _ in false }
    var onFirstResponderRequest: (UUID, Bool) -> Void = { _, _ in }
    var onKeyboardHandoffSettled: (UUID) -> Void = { _ in }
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
        textView.contentInsetAdjustmentBehavior = .never
        textView.textContainer.lineFragmentPadding = 0
        textView.draftLabel = draftLabel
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
        textView.draftLabel = draftLabel
        textView.updateMonospaced(isMonospaced)
        textView.updateVisuallyHidden(isVisuallyHidden)
        textView.mentions = mentions
        if textView.text != text {
            textView.text = text
            textView.paintMentions()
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
        if width.isFinite, uiView.isScrollEnabled != scrolls {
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
            (textView as? AgentComposerUITextView)?.paintMentions()
            textView.invalidateIntrinsicContentSize()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            onEdit(textView.text, textView.selectedRange)
            onComposingChange(textView.markedTextRange != nil)
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            guard let textView = textView as? AgentComposerUITextView else { return true }
            guard textView.acceptsReplacement(text) else { return false }
            guard text.isEmpty, textView.deleteWholeMentions(touching: range) else { return true }
            textViewDidChange(textView)
            return false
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
                (textView as? AgentComposerUITextView)?.revealCaret()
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
    private var laidOutSize: CGSize = .zero
    private var showedCaret = false
    /// Sends the draft for a hardware Return, the way the Send button does.
    var onHardwareReturn: (() -> Void)?
    var onHardwareEscape: (() -> Void)?
    var onPasteImage: (() -> Void)?
    var draftLabel = String(localized: "Message the Agent") {
        didSet { applyDraftLabel() }
    }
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

    var mentions: [ComposerMention] = [] {
        didSet { if mentions != oldValue { paintMentions() } }
    }
    private var paintsMentions = false

    func paintMentions() {
        guard markedTextRange == nil, !isVisuallyHidden else { return }
        let matches = mentions.matches(in: text)
        guard paintsMentions || !matches.isEmpty else { return }
        paintsMentions = !matches.isEmpty
        textStorage.beginEditing()
        textStorage.addAttribute(
            .foregroundColor, value: UIColor.label, range: NSRange(location: 0, length: textStorage.length))
        for match in matches {
            textStorage.addAttribute(.foregroundColor, value: UIColor.tintColor, range: match.range)
        }
        textStorage.endEditing()
        typingAttributes[.foregroundColor] = UIColor.label
    }

    func deleteWholeMentions(touching range: NSRange) -> Bool {
        guard range.length > 0, markedTextRange == nil else { return false }
        let whole = mentions.wholeMentions(touching: range, in: text)
        guard whole != range,
            let start = position(from: beginningOfDocument, offset: whole.location),
            let end = position(from: start, offset: whole.length),
            let mention = textRange(from: start, to: end)
        else { return false }
        replace(mention, withText: "")
        return true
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
        paintMentions()
    }

    private func applyDraftLabel() {
        let targetLabel = isMonospaced
            ? String(localized: "Shell command")
            : draftLabel
        if accessibilityLabel != targetLabel {
            accessibilityLabel = targetLabel
        }
    }

    private func applyTypography() {
        hasAppliedTypography = true
        let metrics = typographyMetrics()
        let targetFont = isMonospaced ? metrics.monoFont : metrics.bodyFont
        let verticalInset: CGFloat = 8 + (isMonospaced ? metrics.monoVerticalExtraInset : 0)
        let targetInset = UIEdgeInsets(top: verticalInset, left: 0, bottom: verticalInset, right: 0)
        applyDraftLabel()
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
    /// back into view as the open Composer grows the view, and one that was in
    /// view stays there when the size changes.
    override func layoutSubviews() {
        super.layoutSubviews()
        if isFirstResponder, textContainer.maximumNumberOfLines == 0, laidOutSize.height > 0,
           bounds.height > laidOutSize.height || bounds.size != laidOutSize && showedCaret {
            revealCaret()
        }
        laidOutSize = bounds.size
        showedCaret = isFirstResponder && selectedTextRange.map { bounds.intersects(caretRect(for: $0.end)) } ?? false
        updateEdgeFade()
    }

    func revealCaret() {
        guard isScrollEnabled, let caret = selectedTextRange?.end else { return }
        scrollRectToVisible(caretRect(for: caret), animated: true)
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
        guard !isUnfolding else { return }
        let padding = UIEdgeInsets(
            top: -textContainerInset.top, left: 0, bottom: -textContainerInset.bottom, right: 0)
        super.scrollRectToVisible(rect.inset(by: padding), animated: animated && bounds.size == laidOutSize)
    }

    private var isUnfolding: Bool {
        isScrollEnabled && bounds.height < bodySingleLineHeight + 1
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

struct ComposerKeyScroller: View {
    let buttons: [ComposerKeyButton]
    let unavailable: ComposerKeyRowPresentation.Unavailable?
    let usesHerdrNames: Bool
    var widthCap: CGFloat?
    let press: (ComposerKeyButton) -> Void
    let explain: (String) -> Void

    @State private var contentWidth: CGFloat = 0
    @State private var fade = Fade(leading: 0, trailing: 0)

    private struct Fade: Equatable {
        var leading: CGFloat
        var trailing: CGFloat
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: ComposerKeyRowPresentation.chipSpacing) {
                ForEach(buttons) { @Sendable button in
                    MainActorContent { chip(button) }
                }
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { contentWidth = $0 }
        }
        .scrollBounceBehavior(.always, axes: .horizontal)
        .onScrollGeometryChange(for: Fade.self) { geometry in
            Fade(
                leading: ComposerKeyRowPresentation.fadeStrength(distanceToEdge: geometry.contentOffset.x),
                trailing: ComposerKeyRowPresentation.fadeStrength(
                    distanceToEdge: geometry.contentSize.width - geometry.containerSize.width
                        - geometry.contentOffset.x))
        } action: { _, next in
            fade = next
        }
        .mask { fadeMask }
        .frame(
            maxWidth: ComposerKeyRowPresentation.scrollerMaxWidth(contentWidth: contentWidth, cap: widthCap)
                ?? .infinity,
            alignment: .leading
        )
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.keys")
    }

    private var fadeMask: some View {
        HStack(spacing: 0) {
            LinearGradient(
                colors: [.black.opacity(1 - fade.leading), .black], startPoint: .leading, endPoint: .trailing
            )
            .frame(width: ComposerKeyRowPresentation.fadeWidth)
            Rectangle()
            LinearGradient(
                colors: [.black, .black.opacity(1 - fade.trailing)], startPoint: .leading, endPoint: .trailing
            )
            .frame(width: ComposerKeyRowPresentation.fadeWidth)
        }
    }

    private func chip(_ button: ComposerKeyButton) -> some View {
        let reason = ComposerKeyCopy.reason(
            unavailable: unavailable, issue: button.pressIssue(usesHerdrNames: usesHerdrNames))
        return Button {
            if let reason {
                explain(reason)
            } else {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                press(button)
            }
        } label: {
            Text(verbatim: button.displayLabel)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(ComposerControlStyle.secondaryTint)
                .padding(.horizontal, 10)
                .frame(
                    minWidth: ComposerKeyRowPresentation.minimumChipWidth,
                    minHeight: ComposerKeyRowPresentation.chipHeight
                )
                .background(ComposerControlStyle.secondaryTint.opacity(0.14), in: Capsule())
                .frame(minHeight: ComposerKeyRowPresentation.hitHeight)
                .contentShape(.rect)
        }
        .buttonStyle(ComposerKeyChipStyle())
        .opacity(reason == nil ? 1 : 0.38)
        .accessibilityLabel(Text(verbatim: button.accessibilityDescription))
        .accessibilityHint(Text(verbatim: reason ?? ComposerKeyCopy.hint))
        .accessibilityValue(reason == nil ? Text(verbatim: "") : Text("Unavailable"))
        .accessibilityIdentifier("composer.key.\(button.id.uuidString)")
    }
}

private struct ComposerKeyChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.5 : 1)
    }
}

enum ComposerKeyCopy {
    static let hint = String(localized: "Presses these keys in the Agent's program")

    static func reason(
        unavailable: ComposerKeyRowPresentation.Unavailable?, issue: ComposerKeyButton.PressIssue?
    ) -> String? {
        if let unavailable { return reason(for: unavailable) }
        return issue.map(reason(for:))
    }

    static func reason(for unavailable: ComposerKeyRowPresentation.Unavailable) -> String {
        switch unavailable {
        case .noKeyPath: String(localized: "Keys aren't available in this Chat. Open the terminal.")
        case .notConnected: String(localized: "The Host isn't ready for keys.")
        case .reconnecting: String(localized: "Reconnecting to the Host.")
        case .messageSending: String(localized: "Wait for the message to send.")
        case .settingChanging: String(localized: "The Agent is changing a setting.")
        case .stopping: String(localized: "Stop is in progress.")
        case .commandMode: String(localized: "Command Mode types into a shell, not into the Agent.")
        }
    }

    static func reason(for issue: ComposerKeyButton.PressIssue) -> String {
        switch issue {
        case .invalidKeys: String(localized: "This key button is no longer valid. Edit it in Settings.")
        case .hostHasNoSuchKey: String(localized: "This Host can't press that key.")
        }
    }
}
