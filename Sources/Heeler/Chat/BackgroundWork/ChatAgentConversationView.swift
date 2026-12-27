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

struct ChatAgentConversationView: View {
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

    @State private var reader = ChatConversationReader()
    @State private var bottomEdge = ChatTimelineBottomEdge()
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

    private var feed: ChatConversationFeed {
        ChatConversationFeed(
            revision: reader.revision,
            older: reader.older,
            signals: ChatTurnSignals(
                activity: isRunning ? .working : .idle,
                foldsFinishedTurns: foldsFinishedTurns,
                isLive: isHostConnected,
                olderAwaitsUser: true),
            isReady: reader.transcript != nil)
    }

    private var placeholder: Placeholder? {
        guard let transcript = reader.transcript else {
            return reader.failure.map { Placeholder.failed($0.message) } ?? .loading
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
            await reader.run(isRunning: { isRunning }) { isWorking, loadsEarlier in
                await chat.loadAgentTranscript(
                    agentID: destination.agentID, isWorking: isWorking, loadsEarlier: loadsEarlier)
            }
        }
        .onChange(of: work?.isRunning) { _, _ in
            reader.wake()
        }
        .onChange(of: work?.lastActivity) { _, _ in
            reader.wake()
        }
    }

    private var conversation: some View {
        let placeholder = self.placeholder
        return ZStack {
            ChatConversationTimeline(
                feed: feed,
                entries: { reader.marking(reader.transcript?.entries ?? []) },
                isCovered: placeholder != nil,
                bottomEdge: bottomEdge,
                extendsUnderBottom: true,
                controlsBottomPadding: controlsMargin,
                textSize: ChatTextSettings.size(system: dynamicTypeSize, offset: textSizeOffset),
                font: chatFont,
                actions: timelineActions)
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
            loadOlder: { reader.loadEarlier() },
            canLoadOlder: { isHostConnected },
            loadOutput: { loadOutput($0) },
            missingOutputText: isHostConnected
                ? String(localized: "Loading output…") : String(localized: "Output is available when connected."),
            loadImage: { [weak chat] path in
                guard let chat else { throw ChatImagePreviewError.unavailable }
                return try await chat.readImage(at: path)
            },
            findImage: { [weak chat] path, earlier in
                guard let chat else { throw ChatImagePreviewError.unavailable }
                return try await chat.findImage(path, after: earlier)
            },
            thumbnails: chat.thumbnails)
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

    private func loadOutput(_ id: ChatEntryID) {
        let chat = chat
        let agentID = destination.agentID
        reader.loadOutput(id) { tool in
            await chat.loadAgentOutput(agentID: agentID, tool: tool)
        }
    }
}
