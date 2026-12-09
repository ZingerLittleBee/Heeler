import SwiftUI
import HeelerCore
import HeelerChatCore
import HeelerDomain

struct ChatAgentConversationDestination: Hashable {
    let workID: String
    let agentID: String
    let title: String

    init?(_ item: ChatBackgroundWorkItem, program: ChatProgram) {
        guard program == .claude, let agentID = item.taskID else { return nil }
        switch item.kind {
        case .teammate:
            guard let name = item.subtitle else { return nil }
            title = "@\(name)"
        case .subagent:
            title = String(localized: "Subagent")
        case .workflow, .command, .timer:
            return nil
        }
        workID = item.id
        self.agentID = agentID
    }
}

@MainActor
@Observable
private final class ChatAgentConversationControls {
    var isFollowing = true
    var canJumpToPreviousMessage = false
    var canCollapseTrajectory = false
}

struct ChatAgentConversationView: View {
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

    private struct BottomGeometry: Equatable {
        var edge: CGFloat
        var margin: CGFloat
    }

    private static let bareEdgeMargin: CGFloat = 12

    private static let theme = ThemeColors(
        colorScheme: nil,
        background: Color(uiColor: .systemGroupedBackground),
        raised: Color(uiColor: .secondarySystemGroupedBackground),
        diffSurface: .system)

    let chat: AgentChatStore
    let destination: ChatAgentConversationDestination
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
    @State private var controlsMargin: CGFloat = 0
    @AppStorage(ChatFoldSettings.defaultsKey) private var foldsFinishedTurns = true
    @AppStorage(ChatTextSettings.sizeOffsetKey) private var textSizeOffset = ChatTextSettings.defaultSizeOffset
    @AppStorage(ChatTextSettings.fontKey) private var chatFont = ChatFontOption.system
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    private var work: ChatBackgroundWork.Row? {
        chat.backgroundWork.rows.first { $0.id == destination.workID }
    }

    private var isRunning: Bool {
        work.map { $0.isRunning && !$0.isStale } ?? false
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
            status
            conversation
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(Text(verbatim: destination.title))
        .navigationBarTitleDisplayMode(.inline)
        .consoleSheetFullHeightPage()
        .task(id: isHostConnected) {
            await pollLoop()
        }
        .onChange(of: feed, initial: true) { _, feed in
            show(feed)
        }
        .onChange(of: work?.isRunning) { _, _ in
            wakePoll()
        }
        .onChange(of: work?.lastActivity) { _, _ in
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
            .ignoresSafeArea(.container, edges: .bottom)
            .opacity(placeholder == nil ? 1 : 0)
            if let placeholder {
                placeholderView(placeholder)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: BottomGeometry.self) { proxy in
            BottomGeometry(
                edge: proxy.frame(in: .global).maxY,
                margin: proxy.safeAreaInsets.bottom > 0 ? 0 : Self.bareEdgeMargin)
        } action: { geometry in
            controlsMargin = geometry.margin
            bottomEdge.update(edge: geometry.edge - geometry.margin, keyboardLift: 0, keyboardIsFalling: false)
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
                .padding(.bottom, controlsMargin)
        }
        .environment(\.themeColors, Self.theme)
        .environment(\.diffSurface, Self.theme.diffSurface)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.background-work.agent.\(destination.agentID)")
    }

    @ViewBuilder
    private func placeholderView(_ placeholder: Placeholder) -> some View {
        switch placeholder {
        case .loading:
            HStack(spacing: 8) {
                ProgressView()
                Text("Loading conversation…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .failed(let message):
            ContentUnavailableView(
                "Can't Show This Conversation",
                systemImage: "exclamationmark.bubble",
                description: Text(message))
        case .empty:
            ContentUnavailableView(
                "No Steps Recorded Yet",
                systemImage: "ellipsis.bubble",
                description: Text("Nothing has been written to this transcript yet."))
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

    @ViewBuilder
    private var status: some View {
        if let work {
            Group {
                if work.isRunning {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        card(for: work, at: context.date)
                    }
                } else {
                    card(for: work, at: .now)
                }
            }
            Divider()
        }
    }

    @ViewBuilder
    private func card(for work: ChatBackgroundWork.Row, at now: Date) -> some View {
        if let row = presentationRow(for: work, at: now) {
            ChatBackgroundWorkActivityCard(row: row, expandedCards: .constant([]), expands: false)
        }
    }

    private func presentationRow(
        for work: ChatBackgroundWork.Row, at now: Date
    ) -> ChatBackgroundWorkPresentation.Row? {
        var own = ChatBackgroundWork()
        own.rows = [work]
        own.isLive = chat.backgroundWork.isLive
        return ChatBackgroundWorkPresentation(
            work: own, isHostConnected: isHostConnected, now: now, locale: locale, calendar: calendar
        ).rows.first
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
            let result = await chat.loadAgentOutput(agentID: destination.agentID, tool: tool)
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
        let result = await chat.loadAgentTranscript(
            agentID: destination.agentID, isWorking: isRunning, loadsEarlier: loadsEarlier)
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

private struct ChatAgentConversationFloatingControls: View {
    let controls: ChatAgentConversationControls
    let isReady: Bool
    let isHoldingTopJump: Bool
    let onCollapseHeightChange: (CGFloat) -> Void
    let collapse: () -> Void
    let jumpPrevious: () -> Void
    let jumpTop: () -> Void
    let jumpTopHoldingChanged: (Bool) -> Void
    let jumpNext: () -> Void
    let jumpLatest: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            Spacer(minLength: 0)
            ChatCollapseTrajectoryButton(
                isVisible: isReady && controls.canCollapseTrajectory,
                action: collapse)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onCollapseHeightChange($0) }
            ChatMessageJumpControl(
                showsPrevious: isReady && (controls.canJumpToPreviousMessage || isHoldingTopJump),
                showsLatest: isReady && !controls.isFollowing,
                jumpPrevious: jumpPrevious,
                jumpTop: jumpTop,
                jumpTopHoldingChanged: jumpTopHoldingChanged,
                jumpNext: jumpNext,
                jumpLatest: jumpLatest)
        }
        .padding(.leading, ChatTimelineMetrics.horizontalPadding)
        .padding(.trailing, max(0, ChatTimelineMetrics.horizontalPadding - ChatMessageJumpControl.hitInset))
        .frame(maxWidth: ChatTimelineMetrics.maximumContentWidth)
        .frame(maxWidth: .infinity)
    }
}
