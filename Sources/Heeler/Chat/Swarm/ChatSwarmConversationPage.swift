import SwiftUI
import UIKit
import HeelerCore
import HeelerChatCore
import HeelerDomain

struct ChatSwarmConversationPage: View {
    let swarm: ChatSwarmModel
    let panel: ChatSwarmPanelState
    let page: ChatSwarmPanelState.Page
    let isHostConnected: Bool
    let actions: ChatSwarmPanelActions
    let textSize: DynamicTypeSize?
    let font: ChatFontOption

    var body: some View {
        Group {
            if isNarrator {
                ChatSwarmNarratorPage(swarm: swarm, page: page, actions: actions)
            } else {
                ChatSwarmMemberPage(
                    swarm: swarm, panel: panel, page: page, isHostConnected: isHostConnected, actions: actions,
                    textSize: textSize, font: font)
            }
        }
        .id(page)
        .fontDesign(font.design)
        .environment(\.chatFont, font)
        .transformEnvironment(\.dynamicTypeSize) { size in
            if let textSize { size = textSize }
        }
    }

    private var isNarrator: Bool {
        if swarm.member(page.member)?.role == .narrator { return true }
        return page.roundID.flatMap { swarm.round($0) }?.narrator == page.member
    }
}

private struct ChatSwarmMemberPage: View {
    private struct MergeKey: Equatable {
        var revision: Int
        var firstBrief: Int?
        var lastPost: Int?
        var posts: Int
        var relaying: [ChatSwarmRelayed]
    }

    private enum Opening: Equatable {
        case newest
        case post(Int)
    }

    private enum Cover: Equatable {
        case loading
        case offline
        case empty
        case failed(String, canRetry: Bool)
    }

    private static let maximumEarlierPages = 12
    private static let placingAttempts = 40
    private static let controlsSpace: CGFloat = 12

    let swarm: ChatSwarmModel
    let panel: ChatSwarmPanelState
    let page: ChatSwarmPanelState.Page
    let isHostConnected: Bool
    let actions: ChatSwarmPanelActions
    let textSize: DynamicTypeSize?
    let font: ChatFontOption

    @State private var reader = ChatConversationReader()
    @State private var notes = ChatBubbleNotes()
    @State private var bottomEdge = ChatTimelineBottomEdge()
    @State private var conversation: ChatSwarmConversation?
    @State private var conversationRevision = 0
    @State private var mergedRevision = -1
    @State private var opening: Opening?
    @State private var isPlaced = false
    @State private var needsPlacing = false
    @State private var earlierPages = 0
    @State private var earlierRevision = -1
    @State private var stopsLookingForStart = false

    private var member: AgySwarmMember? { swarm.member(page.member) }

    private var isWorking: Bool {
        if case .working? = member?.state { return true }
        return false
    }

    private var firstBrief: Int? {
        for round in swarm.rounds {
            if let task = round.tasks.first(where: { $0.member == page.member }) { return task.brief }
        }
        return nil
    }

    private var isSettled: Bool {
        guard let conversation, let opening else { return false }
        guard case .post(let post) = opening else { return true }
        return stopsLookingForStart || conversation.reachesStart
            || conversation.received[ChatSwarmConversation.entryID(ofPost: post)] != nil
    }

    private var feed: ChatConversationFeed {
        ChatConversationFeed(
            revision: conversationRevision,
            older: !isSettled || conversation?.reachesStart == true ? .reachedStart : reader.older,
            signals: ChatTurnSignals(
                activity: isWorking ? .working : .idle, foldsFinishedTurns: false, isLive: isHostConnected,
                olderAwaitsUser: true),
            isReady: isSettled)
    }

    private var cover: Cover? {
        guard let conversation, isSettled else {
            guard reader.transcript == nil else { return .loading }
            guard isHostConnected else { return .offline }
            guard let failure = reader.failure else { return .loading }
            return .failed(Self.reason(failure), canRetry: failure.canRetry)
        }
        if conversation.entries.isEmpty { return .empty }
        return isPlaced ? nil : .loading
    }

    private var entries: [ChatEntry] {
        guard isSettled, let conversation else { return [] }
        return reader.marking(conversation.entries)
    }

    var body: some View {
        let cover = self.cover
        ZStack(alignment: .topLeading) {
            ChatConversationTimeline(
                feed: feed,
                entries: { entries },
                isCovered: cover != nil,
                bottomEdge: bottomEdge,
                followRequest: panel.conversationFollowRequest,
                restsAtTop: true,
                controlsBottomPadding: Self.controlsSpace - ChatMessageJumpControl.hitInset,
                textSize: textSize,
                font: font,
                actions: timelineActions
            )
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                notes.columnWidth = width
            }
            .padding(.horizontal, ChatSwarmMetrics.layerEdge - ChatTimelineMetrics.horizontalPadding)
            if let cover {
                note(cover)
                    .padding(.horizontal, ChatSwarmMetrics.layerEdge)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.chatBubbleNotes, notes)
        .onAppear(perform: prepare)
        .task(id: isHostConnected) {
            guard isHostConnected else { return }
            reader.retry()
            ChatSwarmReaderQueue.shared.pageOpened()
            defer { ChatSwarmReaderQueue.shared.pageClosed() }
            await reader.run(isRunning: { isWorking }) { isWorking, loadsEarlier in
                await load(isWorking: isWorking, loadsEarlier: loadsEarlier)
            }
        }
        .task(id: mergeKey) {
            await merge()
        }
        .onChange(of: reader.isLoadingEarlier) { _, isLoading in
            if !isLoading { lookForStart() }
        }
        .onChange(of: isSettled) { _, isSettled in
            guard !isSettled else { return }
            isPlaced = false
            needsPlacing = true
        }
        .task(id: isSettled) {
            await placeAgain()
        }
        .onChange(of: isHostConnected, initial: true) { _, isConnected in
            guard !isPlaced else { return }
            stopsLookingForStart = !isConnected
            lookForStart()
        }
        .onChange(of: isWorking) { _, _ in
            reader.wake()
        }
        .onChange(of: swarm.posts.last?.seq) { _, _ in
            reader.wake()
        }
        .onChange(of: panel.conversationFollowRequest) { _, _ in
            reader.wake()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.swarm.conversation.\(page.member)")
    }

    private var mergeKey: MergeKey {
        MergeKey(
            revision: reader.revision, firstBrief: firstBrief, lastPost: swarm.posts.last?.seq,
            posts: swarm.posts.count, relaying: actions.relaying(page.member))
    }

    @ViewBuilder
    private func note(_ cover: Cover) -> some View {
        switch cover {
        case .loading:
            ChatSwarmLoadingNote()
        case .offline:
            ChatSwarmPageNote(text: String(
                localized: "Offline, conversation not read yet",
                comment: "In place of a swarm member's conversation, when the Host is offline and Heeler never read it"))
        case .empty:
            ChatSwarmPageNote(text: Self.noSteps)
        case .failed(let reason, let canRetry):
            ChatSwarmPageNote(text: reason, retry: canRetry ? { reader.retry() } : nil)
        }
    }

    private static var noSteps: String {
        String(
            localized: "No steps yet",
            comment: "In a swarm member's conversation, before the member has done anything")
    }

    private static func reason(_ failure: ChatToolOutputFailure) -> String {
        switch failure {
        case .unreadable(let reason): String(localized: "Couldn't read the conversation. \(reason)")
        case .notFollowing, .tooLong, .gone: String(localized: "Couldn't Read the Conversation")
        }
    }

    private var timelineActions: ChatTimelineActions {
        var timeline = actions.timeline
        timeline.loadOlder = { reader.loadEarlier() }
        timeline.canLoadOlder = { isHostConnected }
        timeline.loadOlderAutomatically = { reader.loadEarlier() }
        timeline.firstPositionedLayout = { place() }
        timeline.loadOutput = { loadOutput($0) }
        timeline.missingOutputText = isHostConnected
            ? String(localized: "Loading output…") : String(localized: "Output is available when connected.")
        timeline.pinnedPromptChanged = { _ in }
        return timeline
    }

    private func load(
        isWorking: Bool, loadsEarlier: Bool
    ) async -> Result<ChatTranscript, ChatToolOutputFailure> {
        guard let conversationID = member?.conversationID else { return .failure(.gone) }
        let queue = ChatSwarmReaderQueue.shared
        let result = await queue.read(for: .page) {
            await actions.loadConversation(conversationID, isWorking, loadsEarlier)
        }
        guard let result else { return .failure(.notFollowing) }
        if case .success(let transcript) = result { queue.keep(transcript, of: conversationID) }
        return result
    }

    private func loadOutput(_ id: ChatEntryID) {
        guard let conversationID = member?.conversationID else { return }
        let load = actions.loadOutput
        reader.loadOutput(id) { tool in
            await load(conversationID, tool)
        }
    }

    private func prepare() {
        guard opening == nil else { return }
        opening = firstPosition()
        reader.show(member.flatMap { ChatSwarmReaderQueue.shared.kept($0.conversationID) })
        let panel = panel
        let bottomEdge = bottomEdge
        let name = page.member
        notes.isOpen = { id in
            panel.openTexts.contains(Self.key(of: id, in: name))
        }
        notes.toggle = { id in
            let key = Self.key(of: id, in: name)
            let isOpening = !panel.openTexts.contains(key)
            let change: () -> Void = {
                panel.openTexts.formSymmetricDifference([key])
            }
            if let controller = bottomEdge.controller {
                controller.resizeBubble(id, isOpening: isOpening, change: change)
            } else {
                change()
            }
        }
    }

    private static func key(of entry: ChatEntryID, in member: String) -> String {
        "conversation|\(member)|\(entry.rawValue)"
    }

    private func firstPosition() -> Opening {
        let name = page.member
        let asked = page.roundID.flatMap { swarm.round($0) }
        let round = asked ?? swarm.rounds.last { round in round.tasks.contains { $0.member == name } }
        guard let round else { return .newest }
        let isCurrent = round.id == swarm.current?.id
        if let task = round.tasks.last(where: { $0.member == name }) {
            guard !isCurrent || task.state.isSettled else { return .newest }
            return task.brief.map(Opening.post) ?? .newest
        }
        guard !isCurrent,
            let post = swarm.posts.first(where: {
                $0.roundID == round.id && ChatSwarmConversation.reaches(name, $0)
            })
        else { return .newest }
        return .post(post.seq)
    }

    private func merge() async {
        guard let transcript = reader.transcript else { return }
        let revision = reader.revision
        let relaying = actions.relaying(page.member)
        let merged = await ChatSwarmConversation.merged(
            transcript, posts: swarm.posts, member: page.member, isFork: member?.isFork == true,
            firstBrief: firstBrief)
        guard !Task.isCancelled else { return }
        show(merged, relaying: relaying)
        mergedRevision = revision
        lookForStart()
    }

    private func show(_ merged: ChatSwarmConversation, relaying: [ChatSwarmRelayed]) {
        let now = Date.now
        var captions = merged.received.mapValues { received in
            let author = received.isAgent ? String(localized: "Agent") : received.author
            let caption = received.date.map { "\(author) · \(ChatSwarmTime.moment($0, now: now))" } ?? author
            return ChatBubbleNotes.Note(caption: caption)
        }
        if !merged.hasSteps, let last = merged.entries.last?.id {
            captions[last]?.footer = Self.noSteps
        }
        var shown = merged
        for (index, relayed) in relaying.enumerated() {
            let id = ChatEntryID("swarm:relay:\(index)")
            shown.entries.append(
                ChatEntry(
                    id: id, sourceOffset: merged.entries.last?.sourceOffset ?? 0,
                    content: .user(ChatUserMessage(text: relayed.message))))
            captions[id] = ChatBubbleNotes.Note(
                caption: String(localized: "You"),
                status: relayed.trouble.flatMap { ChatEchoStatus($0) }
                    ?? ChatEchoStatus(
                        String(
                            localized: "Waiting for the Agent to pass it on…",
                            comment: "Under the user's message to a swarm member, until the Agent has passed it on")))
        }
        notes.show(captions)
        conversation = shown
        conversationRevision &+= 1
    }

    private func lookForStart() {
        guard conversation != nil, !isSettled, !reader.isLoadingEarlier, mergedRevision == reader.revision else {
            return
        }
        if reader.earlierFailure != nil || earlierRevision == reader.revision
            || earlierPages >= Self.maximumEarlierPages
        {
            stopsLookingForStart = true
            return
        }
        earlierPages += 1
        earlierRevision = reader.revision
        reader.loadEarlier()
    }

    private func place() {
        guard !isPlaced, isSettled else { return }
        if case .post(let post)? = opening, let conversation, let controller = bottomEdge.controller {
            let brief = ChatSwarmConversation.entryID(ofPost: post)
            let target = conversation.received[brief] == nil ? conversation.entries.first?.id : brief
            if let target { controller.placeAtTop(target) }
        }
        earlierPages = 0
        isPlaced = true
    }

    private func placeAgain() async {
        guard isSettled, needsPlacing else { return }
        for _ in 0..<Self.placingAttempts {
            if let controller = bottomEdge.controller, !controller.visibleRowIDs.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
        }
        needsPlacing = false
        place()
    }
}

struct ChatSwarmLoadingNote: View {
    var body: some View {
        HStack(spacing: ChatSwarmMetrics.iconGap) {
            ChatSwarmGlyph(kind: .reading, spins: true)
            Text("Reading…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(minHeight: 34)
        .accessibilityElement(children: .combine)
    }
}

private struct ChatSwarmPageNote: View {
    let text: String
    var retry: (() -> Void)? = nil

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) {
                message.fixedSize()
                button
            }
            VStack(alignment: .leading, spacing: 0) {
                message.fixedSize(horizontal: false, vertical: true)
                button.padding(.leading, -8)
            }
        }
        .frame(minHeight: 34)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var message: some View {
        Text(verbatim: text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var button: some View {
        if let retry {
            Button(action: retry) {
                Text("Retry")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 34)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
        }
    }
}

extension ChatTimelineController {
    func placeAtTop(_ entry: ChatEntryID) {
        let list = timeline
        list.layoutIfNeeded()
        guard list.maxOffsetY > list.minOffsetY + 1 else { return }
        UIView.performWithoutAnimation {
            jumpAtOnce(to: entry)
        }
        if list.contentOffset.y >= list.maxOffsetY - 1 { followLatest() }
    }

    func resizeBubble(_ entry: ChatEntryID, isOpening: Bool, change: () -> Void) {
        let list = timeline
        let offset = list.contentOffset.y
        let visibleTop = offset + list.adjustedContentInset.top
        let isClipped = cellFrame(of: .entry(entry)).map { $0.minY < visibleTop - 1 } ?? false
        UIView.performWithoutAnimation {
            jumpAtOnce(to: entry)
            if isOpening || !isClipped { list.contentOffset.y = offset }
        }
        change()
        guard !isOpening else { return }
        Task { @MainActor [weak self] in
            self?.followIfAtEnd()
        }
    }

    private func jumpAtOnce(to entry: ChatEntryID) {
        jumpToEntry(entry)
        scrollViewDidEndScrollingAnimation(timeline)
    }

    private func followIfAtEnd() {
        let list = timeline
        list.layoutIfNeeded()
        guard !list.isTracking, list.contentOffset.y >= list.maxOffsetY - 1 else { return }
        followLatest()
    }
}
