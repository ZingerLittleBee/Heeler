import HeelerChatCore
import HeelerCore
import HeelerDomain
import SwiftUI
import UIKit

struct ChatSideChatPanel: View {
    let thread: ChatSideChat
    let heldReason: String?
    let isSending: Bool
    let composer: AgentComposerStore
    let staging: ComposerStagingStore
    let actions: AgentComposerActions
    let buttonLayout: ComposerButtonLayout
    let notice: String?
    let focusesOnAppear: Bool
    let isKeyboardUp: Bool
    let isFullScreen: Bool
    let showsTopEdge: Bool
    let screenMargins: EdgeInsets
    let keyboardLift: () -> CGFloat
    let pull: ChatSideChatPull
    let textSize: DynamicTypeSize
    let font: ChatFontOption
    let didFocus: () -> Void
    let didEdit: () -> Void
    let send: () -> Void
    let stop: () -> Void
    let clear: () -> Void
    let setFullScreen: (Bool) -> Void
    let collapse: () -> Void

    @State private var isFieldFocused = false
    @State private var isDropTargeted = false
    @State private var isVoiceSetupPresented = false
    @State private var previewedAttachment: ComposerImagePreviewSheet.Item?
    @State private var disclosures: [ChatSideChat.Entry.ID: Bool] = [:]
    @State private var isScrolledUnderHeader = false
    @State private var questionVisibility: [ChatSideChat.Entry.ID: Bool] = [:]
    @State private var holdsEnd = false
    @State private var pullTarget: PullTarget?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.themeColors) private var themeColors
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(VoiceInputSession.self) private var voiceInput: VoiceInputSession?

    static let motion = Animation.spring(response: 0.32, dampingFraction: 0.9)

    private static let cardCornerRadius: CGFloat = 24
    private static let fullScreenCornerRadius: CGFloat = 38
    private static let grabberInset: CGFloat = 12
    private static let horizontalPadding: CGFloat = 18
    private static let barPadding: CGFloat = 12
    private static let buttonInset: CGFloat = 6
    private static let fieldPadding: CGFloat = 4
    private static let pullDistance: CGFloat = 120
    private static let suggestionSpacing: CGFloat = 8

    private enum PullTarget {
        case keyboard
        case panel
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if !isCondensed {
                    header(proxy)
                        .geometryGroup()
                        .zIndex(1)
                }
                content(proxy)
                    .dynamicTypeSize(textSize)
                    .fontDesign(font.design)
                separator
                inputBar
                    .modifier(ReadingColumn(isLimited: isFullScreen))
                    .geometryGroup()
            }
        }
        .clipShape(shape.inset(by: isFullScreen ? -max(screenMargins.leading, screenMargins.trailing) : 0))
        .background {
            ChatSideChatSurface(
                cornerRadius: cornerRadius, color: panelColors.background, isFullScreen: isFullScreen,
                showsTopEdge: showsTopEdge, isRecording: composer.voice.isInRecordingMode,
                isDropTargeted: isDropTargeted, screenMargins: screenMargins, keyboardLift: keyboardLift)
        }
        .contentShape(.accessibility, shape)
        .contentShape(.interaction, shape.inset(by: isFullScreen ? -(screenMargins.bottom + cornerRadius) : 0))
        .overlay(alignment: .top) {
            KeyboardPullGrabber(
                isKeyboardPresented: !isFullScreen && isFieldFocused && isKeyboardUp,
                isAlwaysVisible: isFullScreen && showsTopEdge,
                hideKeyboard: { isFieldFocused = false },
                pullUp: { setFullScreen(true) })
                .onTapGesture(perform: close)
                .geometryGroup()
                .offset(x: isFullScreen ? (screenMargins.trailing - screenMargins.leading) / 2 : 0)
        }
        .gesture(fullScreenPull)
        .animation(reduceMotion ? nil : Self.motion, value: thread.entries)
        .animation(reduceMotion ? nil : Self.motion, value: isCondensed)
        .animation(reduceMotion ? nil : Self.motion, value: composer.imageAttachments.map(\.id))
        .animation(reduceMotion ? nil : Self.motion, value: showsVoiceRecorder)
        .animation(reduceMotion ? nil : Self.motion, value: showsVoiceFailure)
        .animation(reduceMotion ? nil : Self.motion, value: showsStagingStatus)
        .environment(\.themeColors, panelColors)
        .offset(y: pull.offset)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isFullScreen ? .isModal : [])
        .accessibilityIdentifier("chat.side-chat.panel")
        .accessibilityAction(.escape, close)
        .onAppear {
            if focusesOnAppear, heldReason == nil { isFieldFocused = true }
        }
        .onChange(of: isFieldFocused) { _, focused in
            if focused { didFocus() }
        }
        .onChange(of: isKeyboardUp) { _, isUp in
            if isUp, isFieldFocused { didFocus() }
        }
        .onChange(of: heldReason != nil) { _, isHeld in
            if isHeld { isFieldFocused = false }
        }
        .onChange(of: composer.voiceFocusRequests) { _, _ in
            if heldReason == nil { isFieldFocused = true }
        }
        .onDisappear { composer.voice.composerDidLeaveScreen() }
        .composerDropDestination(
            isEnabled: actions.offersAttachments && heldReason == nil,
            isTargeted: $isDropTargeted,
            accept: { composer.acceptDrop($0) })
        .modifier(ComposerVoiceSetupSheet(isPresented: $isVoiceSetupPresented))
        .modifier(ComposerAttachmentPreview(item: $previewedAttachment, attachments: composer.imageAttachments))
    }

    private func close() {
        isFieldFocused = false
        collapse()
    }

    private var cornerRadius: CGFloat {
        isFullScreen ? Self.fullScreenCornerRadius : Self.cardCornerRadius
    }

    private var panelColors: ThemeColors {
        ThemeColors(
            colorScheme: themeColors.colorScheme,
            background: colorScheme == .dark ? themeColors.raised : themeColors.background,
            raised: ThemeVeil.strip,
            diffSurface: themeColors.diffSurface)
    }

    private var separator: some View {
        Divider()
            .padding(.leading, isFullScreen ? -screenMargins.leading : 0)
            .padding(.trailing, isFullScreen ? -screenMargins.trailing : 0)
    }

    private var isCondensed: Bool {
        isKeyboardUp && verticalSizeClass == .compact
    }

    private func header(_ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 0) {
            title(proxy)
            if !thread.isEmpty {
                moreMenu
            }
            fullScreenButton
            collapseButton
        }
        .padding(.leading, Self.horizontalPadding)
        .padding(.trailing, 6)
        .frame(minHeight: 44)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.top, isFullScreen && showsTopEdge ? Self.grabberInset : 0)
        .contentShape(.rect)
        .onTapGesture(perform: close)
        .gesture(headerPull, isEnabled: !isFullScreen)
        .modifier(ReadingColumn(isLimited: isFullScreen))
        .overlay(alignment: .bottom) {
            separator.opacity(isScrolledUnderHeader ? 1 : 0)
        }
    }

    private var pinnedEntry: ChatSideChat.Entry? {
        guard let last = thread.entries.last, questionVisibility[last.id] == false else { return nil }
        return last
    }

    private func title(_ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ChatSideChatButton.symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            ZStack(alignment: .leading) {
                if let pinnedEntry {
                    Text(pinnedEntry.displayQuestion)
                        .font(.body.weight(.semibold))
                        .fontDesign(font.design)
                        .dynamicTypeSize(min(textSize, .xxxLarge))
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(.rect)
                        .onTapGesture {
                            withAnimation(reduceMotion ? nil : Self.motion) { revealLatest(proxy) }
                        }
                        .accessibilityAddTraits([.isHeader, .isButton])
                        .accessibilityHint(Text("Scrolls to this question"))
                        .accessibilityIdentifier("chat.side-chat.pinned-question")
                        .transition(titleTransition(from: 10))
                } else {
                    Text("Side Chat")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                        .transition(titleTransition(from: -10))
                }
            }
            .lineLimit(1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: pinnedEntry?.id)
        }
        .padding(.trailing, 8)
    }

    private func titleTransition(from offset: CGFloat) -> AnyTransition {
        reduceMotion ? .opacity : .offset(y: offset).combined(with: .opacity)
    }

    private var headerPull: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                let distance = value.translation.height
                let target = pullTarget ?? (isFieldFocused && isKeyboardUp && distance > 0 ? .keyboard : .panel)
                pullTarget = target
                switch target {
                case .keyboard:
                    if AgentComposerKeyboardPull.reachesHidingDistance(translation: distance) {
                        isFieldFocused = false
                    }
                case .panel:
                    pull.offset = distance > 0 ? distance : -AgentComposerKeyboardPull.grabberOffset(translation: -distance)
                }
            }
            .onEnded { value in
                defer { pullTarget = nil }
                guard pullTarget == .panel else { return }
                endPull(at: value.predictedEndTranslation.height)
            }
    }

    private var fullScreenPull: ChatSideChatPullDown {
        ChatSideChatPullDown(
            isEnabled: isFullScreen,
            changed: { pull.offset = max(0, $0) },
            ended: { endPull(at: $0) })
    }

    private func endPull(at distance: CGFloat) {
        if distance > Self.pullDistance {
            close()
            return
        }
        if distance < -Self.pullDistance, !isFullScreen { setFullScreen(true) }
        withAnimation(reduceMotion ? nil : Self.motion) { pull.offset = 0 }
    }

    private var fullScreenButton: some View {
        Button {
            setFullScreen(!isFullScreen)
        } label: {
            glyph(isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .contentTransition(.symbolEffect(.replace))
                .geometryGroup()
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(isFullScreen ? Text("Exit Full Screen") : Text("Full Screen"))
        .accessibilityIdentifier("chat.side-chat.full-screen")
    }

    private var collapseButton: some View {
        Button(action: close) {
            glyph("chevron.down")
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(Text("Collapse Side Chat"))
        .accessibilityIdentifier("chat.side-chat.collapse")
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
            glyph("ellipsis")
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(Text("More"))
        .accessibilityIdentifier("chat.side-chat.more")
    }

    private func glyph(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 40, height: 44)
            .contentShape(.rect)
    }

    private func content(_ proxy: ScrollViewProxy) -> some View {
        ContentHeightLayout(fillsHeight: isFullScreen) {
            ScrollView {
                Group {
                    if thread.isEmpty {
                        emptyState
                            .transition(.replacingText)
                    } else {
                        entries
                            .transition(.replacingText)
                    }
                }
                .modifier(ReadingColumn(isLimited: isFullScreen))
            }
            .scrollClipDisabled()
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .gesture(TapGesture().onEnded { isFieldFocused = false }, isEnabled: isFullScreen && isFieldFocused)
            .onScrollGeometryChange(for: Bool.self) {
                $0.contentOffset.y + $0.contentInsets.top > 1
            } action: { _, isUnder in
                isScrolledUnderHeader = isUnder
            }
            .onScrollGeometryChange(for: ScrollExtent.self, of: ScrollExtent.init) { old, new in
                if new.viewportHeight < old.viewportHeight {
                    if old.showsEnd { holdsEnd = true }
                    guard holdsEnd, new.contentHeight > new.viewportHeight, let last = thread.entries.last
                    else { return }
                    proxy.scrollTo(last.id, anchor: .bottom)
                } else if new.viewportHeight > old.viewportHeight || new.contentHeight != old.contentHeight {
                    holdsEnd = false
                }
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { holdsEnd = false }
            }
        }
        .clipped()
        .padding(.top, isCondensed ? 12 : 0)
        .onAppear { revealLatest(proxy) }
        .onChange(of: thread.entries.last.map(RevealKey.init)) {
            withAnimation(reduceMotion ? nil : Self.motion) { revealLatest(proxy) }
        }
    }

    private struct RevealKey: Equatable {
        let id: ChatSideChat.Entry.ID
        let isActive: Bool

        init(_ entry: ChatSideChat.Entry) {
            id = entry.id
            isActive = entry.state.isActive
        }
    }

    private func revealLatest(_ proxy: ScrollViewProxy) {
        guard let last = thread.entries.last else { return }
        proxy.scrollTo(last.id, anchor: .top)
    }

    private var entries: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(thread.entries.enumerated()), id: \.element.id) { index, entry in
                VStack(alignment: .leading, spacing: 0) {
                    if index > 0 {
                        Divider().padding(.leading, Self.horizontalPadding)
                    }
                    ChatSideChatEntryView(
                        entry: entry, isFoldable: thread.entries.count > 1, isExpanded: disclosure(of: entry),
                        questionVisibilityChanged: { isVisible in
                            if isVisible || questionVisibility[entry.id] != nil {
                                questionVisibility[entry.id] = isVisible
                            }
                        })
                        .padding(.horizontal, Self.horizontalPadding)
                        .padding(.top, index == 0 ? 4 : 12)
                        .padding(.bottom, 12)
                }
                .id(entry.id)
                .accessibilityIdentifier("chat.side-chat.entry.\(index)")
                .transition(.replacingText)
            }
        }
    }

    private func disclosure(of entry: ChatSideChat.Entry) -> Binding<Bool> {
        let entries = thread.entries
        let firstOpen = entries.lastIndex { $0.origin == .chat } ?? entries.index(before: entries.endIndex)
        let opensByDefault = entries[firstOpen...].contains { $0.id == entry.id }
        return Binding(
            get: { disclosures[entry.id] ?? opensByDefault },
            set: { disclosures[entry.id] = $0 })
    }

    @ViewBuilder
    private var emptyState: some View {
        if isCondensed {
            HStack(spacing: Self.suggestionSpacing) { suggestions }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Self.horizontalPadding)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("Won't interrupt the Agent. Answers stay here.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Self.suggestionSpacing) { suggestions }
                    VStack(alignment: .leading, spacing: 0) { suggestions }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Self.horizontalPadding)
            .padding(.bottom, 6)
        }
    }

    @ViewBuilder
    private var suggestions: some View {
        suggestion(String(localized: "What has changed so far?"))
        suggestion(String(localized: "What are you working on right now?"))
    }

    private func suggestion(_ text: String) -> some View {
        Button {
            composer.replaceDraft(with: text)
            didEdit()
            isFieldFocused = true
        } label: {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.fill.tertiary, in: .rect(cornerRadius: 16, style: .continuous))
                .frame(minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(heldReason != nil)
    }

    private var showsStop: Bool {
        thread.activeEntry?.state == .answering
    }

    private var takesQuestion: Bool {
        heldReason == nil && thread.activeEntry == nil && !isSending
    }

    private var canSend: Bool {
        takesQuestion && composer.isDraftReady
    }

    private var caption: String? {
        if let heldReason { return heldReason }
        if let notice { return notice }
        if composer.hasDraftContent, thread.activeEntry != nil { return ChatSideQuestionControl.busyReason }
        return nil
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let caption {
                Text(caption)
                    .font(.footnote)
                    .foregroundStyle(heldReason != nil || notice != nil ? Color.errorInk : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Self.horizontalPadding)
                    .padding(.top, 10)
                    .accessibilityIdentifier("chat.side-chat.notice")
            }
            if let voiceInput, showsVoiceFailure, let failure = composer.voice.failure {
                ComposerVoiceFailureRow(
                    failure: failure,
                    retry: { voiceInput.retry(composer.voice) },
                    openVoiceInputSettings: openVoiceSetup,
                    dismiss: { composer.voice.dismissFailure() })
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Self.horizontalPadding)
                    .padding(.top, 10)
                    .padding(.bottom, 4)
                    .transition(.replacingText)
            }
            if showsStagingStatus {
                ComposerStagingStatusBar(staging: staging, isEmbedded: true)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.replacingText)
            }
            ComposerOverlayReplacementLayout {
                draftArea
                if let voiceInput, showsVoiceRecorder {
                    recorder(voiceInput)
                        .transition(.replacingDraft)
                }
            }
            .geometryGroup()
        }
    }

    private var draftArea: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !composer.imageAttachments.isEmpty {
                ComposerImageStrip(
                    attachments: composer.imageAttachments,
                    horizontalMargin: Self.barPadding,
                    onPreview: { previewedAttachment = $0 },
                    onRetry: { composer.retryImageAttachment(id: $0) },
                    onRemove: { composer.removeImageAttachment(id: $0) })
                    .padding(.horizontal, Self.barPadding)
                    .padding(.top, 10)
                    .padding(.bottom, 2)
                    .modifier(ComposerVoiceCover(isCovered: showsVoiceRecorder))
                    .transition(.replacingText)
            }
            inputRow
                .geometryGroup()
        }
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 0) {
            let leading = shownButtons(buttonLayout.left)
            ForEach(leading, id: \.self) { button in
                control(button)
                    .padding(.bottom, controlInset)
            }
            field
                .padding(.leading, leading.isEmpty ? Self.horizontalPadding - Self.buttonInset : 6)
                .padding(.trailing, 4)
                .contentShape(.rect)
                .onTapGesture { isFieldFocused = heldReason == nil }
            ForEach(shownButtons(buttonLayout.right), id: \.self) { button in
                control(button)
                    .padding(.bottom, controlInset)
            }
            trailingButton
                .modifier(ComposerVoiceCover(isCovered: coversDraft))
                .padding(.bottom, controlInset)
            if isCondensed {
                collapseButton
                    .modifier(ComposerVoiceCover(isCovered: showsVoiceRecorder))
                    .padding(.bottom, controlInset)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if showsVoiceBar {
                ComposerVoiceBar(voice: composer.voice) { composer.voice.cancel() }
                    .padding(.leading, 6)
                    .padding(.trailing, voiceBarTrailingInset)
                    .padding(.bottom, controlInset + 4)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, Self.buttonInset)
        .padding(.vertical, 2)
    }

    private var field: some View {
        ZStack(alignment: .topLeading) {
            AgentComposerTextEditor(
                text: composer.draft,
                selectedRange: composer.draftSelection,
                onEdit: { text, selection in
                    if text != composer.draft { didEdit() }
                    composer.applyEditorDraft(text, selection: selection)
                },
                isFocused: $isFieldFocused,
                keyboardPresentation: .system,
                lineLimit: isCondensed ? 2 : 4,
                isVisuallyHidden: coversDraft,
                draftLabel: prompt,
                onHardwareReturn: { if canSend { submit() } },
                onComposingChange: { composer.setEditorComposing($0) },
                onPasteImage: actions.canBegin ? actions.pasteImage : nil)
                .accessibilityIdentifier("chat.side-chat.field")
                .allowsHitTesting(heldReason == nil)
                .transaction { $0.animation = nil }
                .animation(coversDraft || reduceMotion ? nil : .easeOut(duration: 0.2).delay(0.08)) {
                    $0.opacity(coversDraft ? 0 : 1)
                }
            if composer.draft.isEmpty {
                Text(prompt)
                    .font(.body)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .padding(.top, AgentComposerUITextView.verticalTextInset(isMonospaced: false, traits: .current))
                    .allowsHitTesting(false)
                    .modifier(ComposerVoiceCover(isCovered: coversDraft))
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Self.fieldPadding)
    }

    private var controlInset: CGFloat {
        let _ = dynamicTypeSize
        let lineHeight = AgentComposerUITextView.typographyMetrics(for: .current).bodySingleLineHeight
        return max(0, (lineHeight + Self.fieldPadding * 2 - 44) / 2)
    }

    private var prompt: String {
        thread.isEmpty ? String(localized: "Ask on the side…") : String(localized: "Ask a follow-up…")
    }

    private func shownButtons(_ side: [ComposerButton]) -> [ComposerButton] {
        side.filter { button in
            switch button {
            case .add: AgentActionMenuPolicy.offersItems(in: AgentActionMenuPolicy.composerAddSections, actions: actions)
            case .voice: voiceInput != nil
            case .commandMode, .links, .sendTo, .model, .effort: false
            }
        }
    }

    @ViewBuilder
    private func control(_ button: ComposerButton) -> some View {
        switch button {
        case .add:
            ComposerAddMenu(actions: actions, tint: ComposerControlStyle.secondaryTint, isDisabled: heldReason != nil)
                .modifier(ComposerVoiceCover(isCovered: coversDraft))
        case .voice:
            if let voiceInput {
                ComposerVoiceButton(
                    voice: composer.voice, session: voiceInput, tint: ComposerControlStyle.secondaryTint,
                    openSetup: openVoiceSetup)
                    .modifier(ComposerVoiceCover(isCovered: showsVoiceRecorder))
            }
        case .commandMode, .links, .sendTo, .model, .effort:
            EmptyView()
        }
    }

    private var showsVoiceRecorder: Bool {
        voiceInput != nil && composer.voice.showsRecorder
    }

    private var showsVoiceFailure: Bool {
        !showsVoiceRecorder && composer.voice.failure != nil
    }

    private var showsStagingStatus: Bool {
        ComposerStagingStatusBar.showsBar(for: staging.state, isPill: staging.activeOperationIsPill)
    }

    private var showsVoiceBar: Bool {
        voiceInput != nil && composer.voice.isBusy && !composer.voice.showsRecorder
    }

    private var coversDraft: Bool { showsVoiceRecorder || showsVoiceBar }

    private var voiceBarTrailingInset: CGFloat {
        CGFloat(shownButtons(buttonLayout.right).count + 1) * 44 + (isCondensed ? 40 : 0) + 4
    }

    private func recorder(_ voiceInput: VoiceInputSession) -> some View {
        ComposerLiveVoiceRecorder(
            voice: composer.voice,
            draft: composer.draft,
            selection: composer.draftSelection,
            blocksSend: !takesQuestion || composer.hasPendingAttachments,
            textTrailingInset: Self.barPadding - Self.buttonInset,
            stop: { voiceInput.stop(composer.voice) },
            send: { composer.sendVoice(using: voiceInput) { submit() } },
            downloadModel: { voiceInput.downloadModel(composer.voice) },
            restart: { voiceInput.start(composer.voice) },
            retry: { voiceInput.retry(composer.voice) },
            openVoiceInputSettings: openVoiceSetup)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.top, 8)
            .padding(.leading, Self.barPadding)
            .padding(.trailing, Self.buttonInset)
            .padding(.bottom, 2)
            .background(Color.black.opacity(0.001))
            .contentShape(.rect)
    }

    private func openVoiceSetup() {
        isFieldFocused = false
        isVoiceSetupPresented = true
    }

    private func submit() {
        isFieldFocused = false
        disclosures = [:]
        send()
    }

    private var trailingButton: some View {
        ZStack {
            sendOrStop
        }
        .frame(width: 44, height: 44)
        .geometryGroup()
    }

    @ViewBuilder
    private var sendOrStop: some View {
        if showsStop {
            Button(action: stop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(AgentComposerSendButtonStyle())
            .accessibilityLabel(Text("Stop Answering"))
            .accessibilityIdentifier("chat.side-chat.stop")
        } else {
            Button(action: submit) {
                ZStack {
                    if isSending {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 15, weight: .bold))
                    }
                }
                .frame(width: 18, height: 18)
            }
            .buttonStyle(AgentComposerSendButtonStyle())
            .disabled(!canSend)
            .accessibilityLabel(Text("Ask Side Question"))
            .accessibilityHint(Text("Asks without interrupting the Agent's current work"))
            .accessibilityIdentifier("chat.side-chat.send")
        }
    }
}

private extension ChatSideChat.Entry {
    var displayQuestion: String {
        String(ChatImageLink.marking(question).characters)
    }
}

private extension AnyTransition {
    static var replacingText: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.08)),
            removal: .opacity.animation(.easeOut(duration: 0.1)))
    }

    static var replacingDraft: AnyTransition {
        .asymmetric(insertion: .opacity, removal: .opacity.animation(.easeOut(duration: 0.1)))
    }
}

private struct ScrollExtent: Equatable {
    let contentHeight: CGFloat
    let viewportHeight: CGFloat
    let offset: CGFloat

    init(_ geometry: ScrollGeometry) {
        contentHeight = geometry.contentSize.height
        viewportHeight = geometry.containerSize.height
        offset = geometry.contentOffset.y
    }

    var showsEnd: Bool {
        offset + viewportHeight >= contentHeight - 1
    }
}

private struct ReadingColumn: ViewModifier {
    let isLimited: Bool

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: isLimited ? ChatTimelineMetrics.maximumContentWidth : .infinity)
            .frame(maxWidth: .infinity)
    }
}

private struct ChatSideChatSurface: View {
    let cornerRadius: CGFloat
    let color: Color
    let isFullScreen: Bool
    let showsTopEdge: Bool
    let isRecording: Bool
    let isDropTargeted: Bool
    let screenMargins: EdgeInsets
    let keyboardLift: () -> CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let cardOpacity: Double = 0.92

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if #available(iOS 26, *) {
                Color.clear.glassEffect(.regular, in: shape)
            } else {
                shape.fill(.ultraThinMaterial)
            }
        }
        .overlay {
            shape.fill(color.opacity(isFullScreen ? 1 : Self.cardOpacity))
                .shadow(color: .black.opacity(isFullScreen && !showsTopEdge ? 0 : 0.12), radius: 20, y: 6)
        }
        .overlay {
            outline(shape, color: Color(uiColor: .systemRed), isShown: isRecording)
            outline(shape, color: Color.accentColor.opacity(0.72), isShown: isDropTargeted)
        }
        .padding(outset)
    }

    private func outline(_ shape: RoundedRectangle, color: Color, isShown: Bool) -> some View {
        shape.stroke(color, lineWidth: 1.5)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                $0.opacity(isShown && !isFullScreen ? 1 : 0)
            }
    }

    private var outset: EdgeInsets {
        guard isFullScreen else { return EdgeInsets() }
        return EdgeInsets(
            top: showsTopEdge ? 0 : -(screenMargins.top + cornerRadius), leading: -screenMargins.leading,
            bottom: -(screenMargins.bottom + keyboardLift() + cornerRadius), trailing: -screenMargins.trailing)
    }
}

private struct ContentHeightLayout: Layout {
    let fillsHeight: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(
            width: proposal.width ?? ideal.width,
            height: fillsHeight
                ? proposal.height ?? ideal.height : min(ideal.height, proposal.height ?? ideal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private struct ChatSideChatEntryView: View {
    let entry: ChatSideChat.Entry
    let isFoldable: Bool
    @Binding var isExpanded: Bool
    let questionVisibilityChanged: (Bool) -> Void

    private static let visibleHeight: CGFloat = 12

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            reply
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.displayQuestion)
                    .font(isExpanded ? .body.weight(.semibold) : .body)
                    .foregroundStyle(isExpanded ? .primary : .secondary)
                    .lineLimit(isExpanded ? nil : 1)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: Bool.self) { proxy in
                        guard let viewport = proxy.bounds(of: .scrollView) else { return true }
                        return viewport.maxY > Self.visibleHeight
                            && viewport.minY < proxy.size.height - Self.visibleHeight
                    } action: {
                        questionVisibilityChanged($0)
                    }
                if entry.origin == .terminal {
                    Image(systemName: "terminal")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("Asked in the terminal"))
                }
            }
        }
        .disclosureGroupStyle(ChatSideChatDisclosureStyle(isFoldable: isFoldable, copied: entry.question))
    }

    @ViewBuilder
    private var reply: some View {
        switch entry.state {
        case .asking, .answering:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(entry.state == .asking ? String(localized: "Asking…") : String(localized: "Answering…"))
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            .transition(.replacingText)
        case .answered(let answer):
            VStack(alignment: .leading, spacing: 6) {
                ChatSideChatAnswer(text: answer)
                HStack(spacing: 0) {
                    ChatCopyButton(source: answer, label: "Copy Answer")
                        .padding(.leading, -14)
                    if let duration = entry.answerDuration {
                        Text("Answered in \(Self.durationText(duration))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(.primary)
            }
            .transition(.replacingText)
        case .cancelled:
            caption(String(localized: "Cancelled"))
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(Color.errorInk)
                .fixedSize(horizontal: false, vertical: true)
        case .unconfirmed:
            caption(String(localized: "Check the terminal: Chat couldn't confirm the side question started."))
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private static func durationText(_ seconds: TimeInterval) -> String {
        Duration.seconds(max(1, seconds.rounded()))
            .formatted(.units(allowed: [.minutes, .seconds], width: .narrow))
    }
}

private struct ChatSideChatAnswer: View {
    let text: String

    var body: some View {
        ChatMarkdownView(blocks: ChatMarkdown.blocks(from: text))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ChatSideChatDisclosureStyle: DisclosureGroupStyle {
    let isFoldable: Bool
    let copied: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let touchOverhang: CGFloat = 12

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(reduceMotion ? nil : ChatSideChatPanel.motion) { configuration.isExpanded.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    configuration.label
                    if isFoldable {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                            .accessibilityHidden(true)
                    }
                }
                .padding(.vertical, Self.touchOverhang)
                .contentShape(.rect)
                .padding(.vertical, -Self.touchOverhang)
            }
            .buttonStyle(.plain)
            .allowsHitTesting(isFoldable)
            .accessibilityRemoveTraits(isFoldable ? [] : .isButton)
            .accessibilityValue(
                isFoldable ? (configuration.isExpanded ? Text("Expanded") : Text("Collapsed")) : Text(verbatim: ""))
            .contentShape(.rect)
            .contextMenu {
                Button {
                    UIPasteboard.general.string = copied
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
            }
            if configuration.isExpanded {
                configuration.content
                    .transition(.replacingText)
            }
        }
    }
}
