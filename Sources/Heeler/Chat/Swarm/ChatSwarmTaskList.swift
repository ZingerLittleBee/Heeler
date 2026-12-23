import HeelerChatCore
import HeelerCore
import HeelerDomain
import SwiftUI

struct ChatSwarmTaskListEntry: Identifiable, Sendable {
    enum Content: Sendable {
        case older(AgySwarmRound, isOpen: Bool, showsLine: Bool)
        case current(AgySwarmRound, showsLine: Bool)
        case conclusion(AgySwarmRound)
        case notice(text: String, reminder: ChatSwarmReminder?)
        case narration(AgySwarmRound, narrator: String, text: String, isSelected: Bool)
        case group(title: String, count: String?, done: Int, total: Int)
        case task(AgySwarmTask, AgySwarmRound, isOpen: Bool, isSelected: Bool, showsLine: Bool)
    }

    let id: ChatSwarmScroller.Row
    let content: Content
}

struct ChatSwarmTaskList: View {
    let context: ChatSwarmTaskContext
    let adopt: (ChatSwarmScroller) -> Void
    let contentHeightChanged: (CGFloat) -> Void
    @State private var scroller = ChatSwarmScroller()
    @State private var commands = ChatSwarmTaskCommands()
    @State private var stacking = ChatSwarmStacking()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let entries = self.entries
        let _ = commands.update(context, scroller: scroller, reduceMotion: reduceMotion)
        let _ = scroller.prepare(entries.map(\.id))
        ScrollViewReader { proxy in
            ScrollView {
                stack(entries)
                    .padding(.bottom, ChatSwarmMetrics.listBottomInset)
                    .background { ChatSwarmScrollProbe(scroller: scroller) }
                    .coordinateSpace(.named(ChatSwarmSpace.content))
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        scroller.contentChanged()
                        contentHeightChanged(height)
                    }
                    .frame(maxWidth: ChatSwarmMetrics.listMaximumWidth)
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                scroller.scrolled(to: offset)
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.containerSize.height
            } action: { _, _ in
                scroller.contentChanged()
            }
            .opacity(scroller.isPlaced ? 1 : 0)
            .onAppear {
                scroller.jump = { proxy.scrollTo($0, anchor: .top) }
                adopt(scroller)
                begin()
            }
        }
        .onDisappear(perform: leave)
        .onChange(of: panel.revealRequest) { _, request in
            if let request { reveal(request) }
        }
        .onChange(of: panel.showsColumns) { bringSelection() }
        .onChange(of: context.isKeyboardUp) { _, isUp in
            if isUp { keyboardRose() }
        }
        .onChange(of: panel.page) { _, page in
            if let page { pageOpened(page) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.swarm.tasks")
    }

    private var swarm: ChatSwarmModel { context.swarm }
    private var panel: ChatSwarmPanelState { context.panel }
    private var now: Date { max(context.clock, .now) }

    @ViewBuilder
    private func stack(_ entries: [ChatSwarmTaskListEntry]) -> some View {
        if stacking.isLazy(swarm.rounds) {
            LazyVStack(alignment: .leading, spacing: 0) { rows(entries) }
        } else {
            VStack(alignment: .leading, spacing: 0) { rows(entries) }
        }
    }

    private func rows(_ entries: [ChatSwarmTaskListEntry]) -> some View {
        ForEach(entries) { @Sendable entry in
            MainActorContent {
                row(entry.content)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .named(ChatSwarmSpace.content))
                    } action: { frame in
                        scroller.moved(entry.id, to: frame)
                    }
                    .onAppear { scroller.entered(entry.id) }
                    .onDisappear { scroller.left(entry.id) }
            }
        }
    }

    @ViewBuilder
    private func row(_ content: ChatSwarmTaskListEntry.Content) -> some View {
        switch content {
        case .older(let round, let isOpen, let showsLine):
            ChatSwarmOlderRoundLine(
                id: round.id, title: round.title, meta: meta(round, isLast: false, isOpen: isOpen), isOpen: isOpen,
                showsLine: showsLine, commands: commands
            )
            .equatable()
        case .current(let round, let showsLine):
            ChatSwarmRoundTitle(
                title: round.title, meta: meta(round, isLast: true, isOpen: true), showsLine: showsLine
            )
            .equatable()
        case .conclusion(let round):
            ChatSwarmRoundConclusion(round: round, panel: panel, commands: commands)
                .modifier(ChatSwarmLinks(actions: context.actions))
        case .notice(let text, let reminder):
            ChatSwarmRoundNotice(text: text, reminder: reminder, commands: commands)
        case .narration(let round, let narrator, let text, let isSelected):
            ChatSwarmRoundNarration(
                round: round.id, narrator: narrator, text: text, isSelected: isSelected, commands: commands
            )
            .equatable()
        case .group(let title, let count, let done, let total):
            ChatSwarmGroupHeading(title: title, count: count, done: done, total: total)
                .equatable()
        case .task(let task, let round, let isOpen, let isSelected, let showsLine):
            ChatSwarmTaskItem(
                task: task, round: round,
                text: ChatSwarmPresentation.row(
                    task, in: round, swarm: swarm, approvals: context.approvals, isOpen: isOpen, now: now),
                isOpen: isOpen, isSelected: isSelected, showsLine: showsLine, selects: context.isColumns,
                context: context, commands: commands, scroller: scroller
            )
            .equatable()
        }
    }

    private func meta(_ round: AgySwarmRound, isLast: Bool, isOpen: Bool) -> String {
        ChatSwarmPresentation.roundMeta(round, isLast: isLast, isOpen: isOpen, swarm: swarm, now: now)
    }

    private var entries: [ChatSwarmTaskListEntry] {
        let rounds = swarm.rounds
        var entries: [ChatSwarmTaskListEntry] = []
        for (index, round) in rounds.enumerated() {
            if index == rounds.count - 1 {
                entries.append(.init(id: .round(round.id), content: .current(round, showsLine: index > 0)))
            } else {
                let isOpen = self.isOpen(round)
                entries.append(
                    .init(id: .round(round.id), content: .older(round, isOpen: isOpen, showsLine: index > 0)))
                guard isOpen else { continue }
            }
            append(round, isLast: index == rounds.count - 1, to: &entries)
        }
        return entries
    }

    private func append(_ round: AgySwarmRound, isLast: Bool, to entries: inout [ChatSwarmTaskListEntry]) {
        if round.conclusion != nil || round.isWrappingUp {
            entries.append(.init(id: .conclusion(round.id), content: .conclusion(round)))
        }
        if let notice = ChatSwarmPresentation.roundNotice(
            round, swarm: swarm, approvals: context.approvals, now: now)
        {
            entries.append(
                .init(id: .notice(round.id), content: .notice(text: notice.text, reminder: notice.reminder)))
        }
        if isLast, let narrator = round.narrator, let narration = round.narration, !narration.isEmpty {
            entries.append(
                .init(
                    id: .narration(round.id),
                    content: .narration(
                        round, narrator: narrator, text: Self.line(narration),
                        isSelected: context.isColumns && panel.page?.member == narrator)))
        }
        let tasks = Dictionary(round.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for section in panel.sections(of: round) {
            let sectionTasks = section.taskIDs.compactMap { tasks[$0] }
            if let title = ChatSwarmPresentation.sectionTitle(section) {
                entries.append(
                    .init(
                        id: .group(round.id, section.id),
                        content: .group(
                            title: title, count: ChatSwarmPresentation.sectionCount(section, in: round),
                            done: sectionTasks.count { $0.state == .done },
                            total: sectionTasks.count { $0.state != .stopped })))
            }
            var isAfterPlainTask = false
            for task in sectionTasks {
                let isSelected = self.isSelected(task, in: round)
                entries.append(
                    .init(
                        id: .task(task.id),
                        content: .task(
                            task, round, isOpen: !context.isColumns && panel.openTasks.contains(task.id),
                            isSelected: isSelected, showsLine: isAfterPlainTask && !isSelected)))
                isAfterPlainTask = !isSelected
            }
        }
    }

    private static func line(_ text: String) -> String {
        String(text.drop { $0.isWhitespace }.prefix { !$0.isNewline }.prefix(240))
    }

    private func isSelected(_ task: AgySwarmTask, in round: AgySwarmRound) -> Bool {
        guard context.isColumns else { return false }
        if let page = panel.page {
            return page.member == task.member && (page.roundID.map { $0 == round.id } ?? (task.id == panel.selectedTask))
        }
        return panel.selectedTask == task.id
    }

    private func isOpen(_ round: AgySwarmRound) -> Bool {
        if panel.openRounds.contains(round.id) { return true }
        guard panel.lastVisitedRound == round.id else { return false }
        if context.isColumns { return panel.selectedTask != nil }
        return round.tasks.contains { panel.openTasks.contains($0.id) }
    }

    private func begin() {
        if let request = panel.revealRequest, request.nonce != panel.tasksPlace?.lastSeq,
            let goal = self.goal(for: request.reveal)
        {
            panel.markRevealed(request.nonce)
            scroller.start(at: goal)
        } else {
            scroller.start(at: panel.tasksPlace.flatMap { self.goal(for: $0) } ?? currentGoal)
        }
    }

    private func leave() {
        if let place = scroller.place(handled: panel.tasksPlace?.lastSeq) { panel.tasksPlace = place }
    }

    private func reveal(_ request: ChatSwarmPanelState.RevealRequest) {
        guard request.nonce != panel.tasksPlace?.lastSeq, let goal = self.goal(for: request.reveal) else { return }
        panel.markRevealed(request.nonce)
        scroller.bring(goal, isAnimated: !reduceMotion)
    }

    private var currentGoal: ChatSwarmScroller.Goal {
        swarm.current.map { .round($0.id) } ?? .top
    }

    private func goal(for reveal: ChatSwarmPanelState.Reveal) -> ChatSwarmScroller.Goal? {
        switch reveal {
        case .top:
            return .top
        case .round(let id):
            guard swarm.round(id) != nil else { return currentGoal }
            openIfOlder(id)
            return .round(id)
        case .task(let id):
            guard let round = swarm.round(containing: id) else { return currentGoal }
            openIfOlder(round.id)
            return .task(id, round: round.id)
        case .newest:
            return nil
        }
    }

    private func goal(for place: ChatSwarmPanelState.Place) -> ChatSwarmScroller.Goal? {
        guard let item = place.item else { return nil }
        if item > 0 {
            guard let round = swarm.round(containing: item) else { return nil }
            guard round.id == swarm.current?.id || isOpen(round) else { return .round(round.id) }
            return .place(.task(item), distance: CGFloat(place.offset))
        }
        guard swarm.round(-item) != nil else { return nil }
        return .place(.round(-item), distance: CGFloat(place.offset))
    }

    private func openIfOlder(_ round: Int) {
        if round != swarm.current?.id, !panel.openRounds.contains(round) { panel.openRounds.insert(round) }
    }

    private func bringSelection() {
        guard let selected = panel.selectedTask, swarm.round(containing: selected) != nil else { return }
        scroller.bring(.visible(.task(selected)), isAnimated: false)
    }

    private func keyboardRose() {
        guard !context.isColumns, panel.page == nil, let selected = panel.selectedTask,
            panel.openTasks.contains(selected)
        else { return }
        scroller.bring(.near(.task(selected)), isAnimated: !reduceMotion, after: ChatSwarmScroller.keyboardDelay)
    }

    private func pageOpened(_ page: ChatSwarmPanelState.Page) {
        guard context.isColumns else { return }
        let round = page.roundID.flatMap { swarm.round($0) } ?? swarm.current
        guard let task = round?.tasks.last(where: { $0.member == page.member }) else { return }
        scroller.bring(.visible(.task(task.id)), isAnimated: !reduceMotion)
    }
}

@MainActor
final class ChatSwarmStacking {
    private var usesLazyStack = false

    private static let eagerRows = 60

    func isLazy(_ rounds: [AgySwarmRound]) -> Bool {
        if Self.isLong(rounds) { usesLazyStack = true }
        return usesLazyStack
    }

    static func isLong(_ rounds: [AgySwarmRound]) -> Bool {
        rounds.reduce(0) { $0 + $1.tasks.count + 1 } > eagerRows
    }
}
