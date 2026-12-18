import SwiftUI
import HeelerCore
import HeelerChatCore
import HeelerDomain

/// Read-only sheet presenting active Antigravity CLI `/btw` side-question
/// threads with a pill switcher when two or more threads are active.
struct ChatSideQuestionsSheet: View {
    let chat: AgentChatStore
    let isHostConnected: Bool
    let sheetPresentation: ConsoleSheetPresentation

    @State private var selectedID: String?
    @State private var sheetDetent: PresentationDetent = .large
    @Environment(\.dismiss) private var dismiss

    private var activeItems: [AgySideQuestionSnapshot.Item] {
        chat.agySideQuestions?.items ?? []
    }

    private var selectedItem: AgySideQuestionSnapshot.Item? {
        if let selectedID, let found = activeItems.first(where: { $0.id == selectedID }) {
            return found
        }
        return activeItems.first
    }

    private var navigationTitleText: String {
        if activeItems.count == 1 {
            return activeItems[0].title
        }
        return String(localized: "Side Questions")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if activeItems.count > 1 {
                    pillSwitcher
                    Divider()
                }
                if let item = selectedItem {
                    ChatSideQuestionConversationView(
                        chat: chat,
                        item: item,
                        isHostConnected: isHostConnected)
                        .id(item.id)
                } else {
                    ContentUnavailableView(
                        "Side Question Dismissed",
                        systemImage: "arrow.turn.down.right",
                        description: Text("This side question is no longer active."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(uiColor: .systemGroupedBackground))
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(Text(verbatim: navigationTitleText))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .modifier(ChatSwarmSheetPresentationModifier(presentation: sheetPresentation, detent: $sheetDetent))
        .accessibilityIdentifier("chat.side-questions.sheet")
        .onAppear {
            if selectedID == nil {
                selectedID = activeItems.first?.id
            }
        }
        .onChange(of: activeItems.map(\.id)) { _, ids in
            guard let current = selectedID else {
                selectedID = ids.first
                return
            }
            if !ids.contains(current) {
                selectedID = ids.first
            }
        }
    }

    private var pillSwitcher: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(activeItems) { item in
                    let isSelected = item.id == selectedItem?.id
                    Button {
                        selectedID = item.id
                    } label: {
                        HStack(spacing: 6) {
                            ChatSideQuestionStatusDots(statuses: [item.status])
                            Text(verbatim: item.title)
                                .lineLimit(1)
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .padding(.horizontal, 11)
                        .frame(minHeight: 30)
                        .background(
                            Capsule().fill(isSelected ? Color.primary.opacity(0.14) : Color.primary.opacity(0.06)))
                        .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("chat.side-questions.pill.\(item.id)")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Active Side Questions")
    }
}

private struct ChatSideQuestionConversationView: View {
    private struct Feed: Equatable {
        var entriesRevision: Int
        var older: ChatOlderHistory
        var signals: ChatTurnSignals
        var isReady: Bool
    }

    private enum Placeholder: Equatable {
        case loading
        case failed(String)
        case empty
    }

    private static let bareEdgeMargin: CGFloat = 12

    private static let theme = ThemeColors(
        colorScheme: nil,
        background: Color(uiColor: .systemGroupedBackground),
        raised: Color(uiColor: .secondarySystemGroupedBackground),
        diffSurface: .system)

    let chat: AgentChatStore
    let item: AgySideQuestionSnapshot.Item
    let isHostConnected: Bool

    @State private var timeline = ChatTimelineModel()
    @State private var controls = ChatAgentConversationControls()
    @State private var bottomEdge = ChatTimelineBottomEdge()
    @State private var transcript: ChatTranscript?
    @State private var outputs = ChatToolOutputs()
    @State private var entriesRevision = 0
    @State private var failureMessage: String?
    @State private var pollSleeper: Task<Void, Never>?
    @State private var wakePollRequested = false
    @State private var wantsEarlier = false
    @State private var earlierFailure: String?
    @State private var jumpRequest = 0
    @State private var previousMessageRequest = 0
    @State private var nextMessageRequest = 0
    @State private var topJumpRequest = 0
    @State private var isHoldingTopJump = false
    @State private var collapseRequest = 0
    @State private var collapseControlHeight: CGFloat = 0
    @AppStorage(ChatFoldSettings.defaultsKey) private var foldsFinishedTurns = true
    @AppStorage(ChatTextSettings.sizeOffsetKey) private var textSizeOffset = ChatTextSettings.defaultSizeOffset
    @AppStorage(ChatTextSettings.fontKey) private var chatFont = ChatFontOption.system
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isRunning: Bool {
        isHostConnected && item.status == .working
    }

    private var older: ChatOlderHistory {
        guard transcript?.needsOlderHistory == true else { return .reachedStart }
        if wantsEarlier { return .loading }
        if let earlierFailure { return .failed(earlierFailure) }
        return .available
    }

    private var feed: Feed {
        Feed(
            entriesRevision: entriesRevision,
            older: older,
            signals: ChatTurnSignals(
                activity: isRunning ? .working : .idle,
                foldsFinishedTurns: foldsFinishedTurns,
                isLive: isHostConnected,
                olderAwaitsUser: true),
            isReady: transcript != nil)
    }

    private var placeholder: Placeholder? {
        guard let transcript else {
            return failureMessage.map(Placeholder.failed) ?? .loading
        }
        return transcript.entries.isEmpty ? .empty : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            conversation
            readOnlyFooter
        }
        .task(id: isHostConnected) {
            await pollLoop()
        }
        .onChange(of: feed, initial: true) { _, feed in
            show(feed)
        }
        .onChange(of: item.status) { _, _ in
            wakePoll()
        }
        .onChange(of: item.lastActivityAt) { _, _ in
            wakePoll()
        }
        .onChange(of: item.previewText) { _, _ in
            wakePoll()
        }
    }

    private var conversation: some View {
        let placeholder = self.placeholder
        return ZStack {
            ChatTimelineView(
                state: timeline.state,
                timelineModel: timeline,
                jumpRequest: jumpRequest,
                previousMessageRequest: previousMessageRequest,
                nextMessageRequest: nextMessageRequest,
                topJumpRequest: topJumpRequest,
                isHoldingTopJump: isHoldingTopJump,
                followRequest: 0,
                collapseRequest: collapseRequest,
                bottomEdge: bottomEdge,
                collapseControlClearance: collapseControlHeight,
                jumpControlClearance: AgentDetailHeader.controlSize,
                textSize: ChatTextSettings.size(system: dynamicTypeSize, offset: textSizeOffset),
                font: chatFont,
                hidesFromAccessibility: placeholder != nil,
                actions: timelineActions)
            .opacity(placeholder == nil ? 1 : 0)
            if let placeholder {
                placeholderView(placeholder)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .global).maxY
        } action: { maxY in
            bottomEdge.update(edge: maxY - Self.bareEdgeMargin, keyboardLift: 0, keyboardIsFalling: false)
        }
        .overlay(alignment: .bottom) {
            ChatAgentConversationFloatingControls(
                controls: controls,
                isReady: timeline.state.isReady && placeholder == nil,
                isHoldingTopJump: isHoldingTopJump,
                onCollapseHeightChange: { collapseControlHeight = $0 },
                collapse: { collapseRequest += 1 },
                jumpPrevious: { previousMessageRequest += 1 },
                jumpTop: { topJumpRequest += 1 },
                jumpTopHoldingChanged: { isHoldingTopJump = $0 },
                jumpNext: { nextMessageRequest += 1 },
                jumpLatest: { jumpRequest += 1 })
                .padding(.bottom, Self.bareEdgeMargin)
        }
        .environment(\.themeColors, Self.theme)
        .environment(\.diffSurface, Self.theme.diffSurface)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.side-questions.thread.\(item.id)")
    }

    private var readOnlyFooter: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.turn.down.right")
                .font(.caption2)
                .accessibilityHidden(true)
            Text("Read-only /btw side question. Reply in the terminal to continue.")
                .font(.caption)
        }
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
        .overlay(alignment: .top) { Divider() }
        .accessibilityIdentifier("chat.side-questions.readonly-footer")
    }

    @ViewBuilder
    private func placeholderView(_ placeholder: Placeholder) -> some View {
        switch placeholder {
        case .loading:
            HStack(spacing: 8) {
                ProgressView()
                Text("Loading side question…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .failed(let message):
            ContentUnavailableView(
                "Can't Show This Side Question",
                systemImage: "exclamationmark.bubble",
                description: Text(message))
        case .empty:
            ContentUnavailableView(
                "No Steps Recorded Yet",
                systemImage: "ellipsis.bubble",
                description: Text("Nothing has been written to this side question yet."))
        }
    }

    private var timelineActions: ChatTimelineActions {
        ChatTimelineActions(
            loadOlder: { loadEarlier() },
            canLoadOlder: { isHostConnected },
            followingChanged: { controls.isFollowing = $0 },
            loadOutput: { loadOutput($0) },
            missingOutputText: isHostConnected
                ? String(localized: "Loading output…") : String(localized: "Output is available when connected."),
            loadImage: { [weak chat] path in
                guard let chat else { throw ChatImagePreviewError.unavailable }
                return try await chat.readImage(at: path)
            },
            thumbnails: chat.thumbnails,
            collapseAvailabilityChanged: { controls.canCollapseTrajectory = $0 },
            previousMessageAvailabilityChanged: { controls.canJumpToPreviousMessage = $0 })
    }

    private func show(_ feed: Feed) {
        timeline.updateIfNeeded(
            conversation: 0,
            input: ChatTimelineInput(
                entries: outputs.marking(transcript?.entries ?? []),
                older: feed.older,
                entriesRevision: feed.entriesRevision),
            signals: feed.signals,
            isReady: feed.isReady)
    }

    private func wakePoll() {
        wakePollRequested = true
        pollSleeper?.cancel()
    }

    private func loadEarlier() {
        guard !wantsEarlier, transcript?.needsOlderHistory == true else { return }
        earlierFailure = nil
        wantsEarlier = true
        wakePoll()
    }

    private func loadOutput(_ id: ChatEntryID) {
        guard case .tool(let tool)? = transcript?.entries.last(where: { $0.id == id })?.content,
            let reference = tool.output, outputs.needsRead(id, at: reference)
        else { return }
        outputs.begin(id, at: reference)
        entriesRevision &+= 1
        Task {
            let result = await chat.loadSideQuestionOutput(conversationID: item.id, tool: tool)
            outputs.finish(id, at: reference, with: result)
            entriesRevision &+= 1
        }
    }

    private func pollLoop() async {
        await refresh()
        while !Task.isCancelled {
            var wokeEarly = false
            if wakePollRequested {
                wakePollRequested = false
                wokeEarly = true
            } else {
                let sleeper = Task<Void, Never> { try? await Task.sleep(for: .seconds(2)) }
                pollSleeper = sleeper
                await withTaskCancellationHandler {
                    await sleeper.value
                } onCancel: {
                    sleeper.cancel()
                }
                pollSleeper = nil
                if wakePollRequested {
                    wakePollRequested = false
                    wokeEarly = true
                }
            }
            guard !Task.isCancelled else { return }
            if wokeEarly || isRunning {
                await refresh()
            }
        }
    }

    private func refresh() async {
        let loadsEarlier = wantsEarlier
        let result = await chat.loadSideQuestionTranscript(
            conversationID: item.id, isWorking: isRunning, loadsEarlier: loadsEarlier)
        if loadsEarlier { wantsEarlier = false }
        switch result {
        case .success(let loaded):
            if transcript != loaded {
                transcript = loaded
                entriesRevision &+= 1
            }
            failureMessage = nil
        case .failure(let failure):
            if loadsEarlier, case .unreadable(let reason) = failure {
                earlierFailure = reason
            } else {
                failureMessage = failure.message
            }
        }
    }
}
