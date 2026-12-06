import SwiftUI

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
    private enum EarlierOutcome {
        case failed
        case unavailable
    }

    private struct BlocksKey: Equatable {
        var entryCount: Int
        var latestEntryID: ChatEntryID?
        var expandedEntries: Set<ChatEntryID>
    }

    let chat: AgentChatStore
    let destination: ChatAgentConversationDestination
    let isHostConnected: Bool

    @State private var model = ChatSwarmWorkerModel()
    @State private var transcript: ChatTranscript?
    @State private var failureMessage: String?
    @State private var isLoading = true
    @State private var expandedEntries: Set<ChatEntryID> = []
    @State private var disclosureItem: ChatSwarmWorkerItemID?
    @State private var pollSleeper: Task<Void, Never>?
    @State private var wakePollRequested = false
    @State private var wantsEarlier = false
    @State private var earlierOutcome: EarlierOutcome?
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    private var work: ChatBackgroundWork.Row? {
        chat.backgroundWork.rows.first { $0.id == destination.workID }
    }

    private var isRunning: Bool {
        work.map { $0.isRunning && !$0.isStale } ?? false
    }

    private var earlier: ChatSwarmEarlierSteps? {
        guard transcript?.needsOlderHistory == true else { return nil }
        if wantsEarlier { return .loading }
        switch earlierOutcome {
        case .failed: return .failed
        case .unavailable: return .unavailable
        case nil: return .available
        }
    }

    var body: some View {
        let entries = transcript?.entries
        let listState = model.buildState(
            memberName: destination.agentID,
            member: nil,
            assignment: nil,
            isAssignmentExpanded: false,
            isLoading: isLoading,
            failureMessage: failureMessage,
            entries: entries,
            expandedEntries: expandedEntries,
            earlier: earlier)
        let blocksKey = BlocksKey(
            entryCount: entries?.count ?? 0,
            latestEntryID: entries?.last?.id,
            expandedEntries: expandedEntries)

        VStack(spacing: 0) {
            status
            ChatSwarmListView(
                state: listState,
                disclosureAnchor: disclosureItem,
                initialMeasuredHeights: model.measuredHeights,
                onMeasure: { id, height in
                    model.recordMeasuredHeight(height, for: id)
                },
                onForgetMeasurements: { kept in
                    model.forgetMeasuredHeights(keeping: kept)
                },
                accessibilityIdentifier: "chat.background-work.agent.\(destination.agentID)"
            ) { item in
                rowView(item.payload)
            }
            .ignoresSafeArea(.container, edges: .bottom)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(Text(verbatim: destination.title))
        .navigationBarTitleDisplayMode(.inline)
        .consoleSheetFullHeightPage()
        .task(id: isHostConnected) {
            await pollLoop()
        }
        .task(id: blocksKey) {
            model.ensureBlocks(
                memberName: destination.agentID,
                assignment: nil,
                isAssignmentExpanded: false,
                entries: entries ?? [],
                expandedEntries: expandedEntries)
        }
        .onChange(of: work?.isRunning) { _, _ in
            wakePoll()
        }
        .onChange(of: work?.lastActivity) { _, _ in
            wakePoll()
        }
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

    @ViewBuilder
    private func rowView(_ row: ChatSwarmWorkerRow) -> some View {
        switch row {
        case .header, .assignment:
            EmptyView()
        case .earlier(let earlier):
            ChatSwarmEarlierStepsRow(earlier: earlier, load: { loadEarlier() })
        case .loading:
            HStack(spacing: 8) {
                ProgressView()
                Text("Loading conversation…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 28)
        case .failure(let message):
            ContentUnavailableView(
                "Can't Show This Conversation",
                systemImage: "exclamationmark.bubble",
                description: Text(message))
                .padding(.vertical, 20)
        case .empty:
            ContentUnavailableView(
                "No Steps Recorded Yet",
                systemImage: "ellipsis.bubble",
                description: Text("Nothing has been written to this transcript yet."))
                .padding(.vertical, 20)
        case .entry(let entry, let isCollapsible, let lineCount, let isExpanded, let blocks):
            ChatSwarmWorkerEntryView(
                entry: entry,
                isCollapsible: isCollapsible,
                lineCount: lineCount,
                isExpanded: isExpanded,
                blocks: blocks,
                toggle: { toggleEntry(entry.id) })
        }
    }

    private func wakePoll() {
        wakePollRequested = true
        pollSleeper?.cancel()
    }

    private func loadEarlier() {
        guard !wantsEarlier else { return }
        if let first = transcript?.entries.first(where: { ChatSwarmWorkerModel.rendersEntry($0) }) {
            disclosureItem = .entry(first.id)
        }
        earlierOutcome = nil
        wantsEarlier = true
        wakePoll()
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
            }
            failureMessage = nil
        case .failure(let failure):
            if loadsEarlier {
                earlierOutcome = failure == .tooLong ? .unavailable : .failed
            } else {
                failureMessage = failure.message
            }
        }
        isLoading = false
    }

    private func toggleEntry(_ id: ChatEntryID) {
        disclosureItem = .entry(id)
        if expandedEntries.contains(id) {
            expandedEntries.remove(id)
        } else {
            expandedEntries.insert(id)
        }
    }
}
