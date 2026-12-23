import HeelerChatCore
import HeelerDomain
import SwiftUI

struct ChatSwarmTaskContext {
    let swarm: ChatSwarmModel
    let panel: ChatSwarmPanelState
    let approvals: ChatSwarmApprovalFacts
    let clock: Date
    let isHostConnected: Bool
    let isKeyboardUp: Bool
    let isColumns: Bool
    let actions: ChatSwarmPanelActions
    let font: ChatFontOption
}

@MainActor
final class ChatSwarmTaskCommands {
    private var context: ChatSwarmTaskContext?
    private weak var scroller: ChatSwarmScroller?
    private var reduceMotion = false

    func update(_ context: ChatSwarmTaskContext, scroller: ChatSwarmScroller, reduceMotion: Bool) {
        self.context = context
        self.scroller = scroller
        self.reduceMotion = reduceMotion
    }

    func tap(_ task: Int) {
        guard let context else { return }
        let panel = context.panel
        let swarm = context.swarm
        if context.isColumns {
            guard panel.page != nil || panel.selectedTask != task else { return }
            withAnimation(animation) {
                panel.toggleTask(task, swarm: swarm)
                panel.dropUnfinishedReport(of: task, in: swarm)
            }
            return
        }
        let isOpen = panel.openTasks.contains(task)
        if isOpen { scroller?.keepTop(of: .task(task)) }
        withAnimation(animation) {
            panel.toggleTask(task, swarm: swarm)
            panel.dropUnfinishedReport(of: task, in: swarm)
        }
        if !isOpen { scroller?.bring(.visible(.task(task)), isAnimated: !reduceMotion, after: openingDelay) }
    }

    func toggleRound(_ round: Int) {
        guard let context else { return }
        let panel = context.panel
        let swarm = context.swarm
        let isOpen = panel.openRounds.contains(round)
        if isOpen { scroller?.keepTop(of: .round(round)) }
        withAnimation(animation) {
            panel.toggleRound(round)
            if isOpen, let selected = panel.selectedTask, swarm.round(round)?.task(selected) != nil {
                panel.selectedTask = context.isColumns ? panel.choice(in: swarm, approvals: context.approvals) : nil
                if context.isColumns { panel.page = nil }
            }
        }
        if !isOpen { scroller?.bring(.visible(.round(round)), isAnimated: !reduceMotion, after: openingDelay) }
    }

    func toggleText(_ key: String, row: ChatSwarmScroller.Row) {
        guard let panel = context?.panel else { return }
        let isOpen = panel.openTexts.contains(key)
        if isOpen { scroller?.keepTop(of: row) }
        withAnimation(animation) { panel.openTexts.formSymmetricDifference([key]) }
    }

    func toggleQuote(_ key: String) {
        guard let panel = context?.panel else { return }
        withAnimation(animation) { panel.openQuotes.formSymmetricDifference([key]) }
    }

    func openMember(_ member: String, round: Int) {
        guard let context else { return }
        withAnimation(animation) {
            context.panel.openMember(member, roundID: round, swarm: context.swarm)
        }
    }

    func remind(_ reminder: ChatSwarmReminder) {
        context?.actions.remind(reminder)
    }

    private var openingDelay: Duration {
        reduceMotion ? ChatSwarmScroller.layoutDelay : ChatSwarmScroller.openingDelay
    }

    private var animation: Animation? {
        reduceMotion ? nil : ChatPanelMotion.spring
    }
}

extension ChatSwarmPanelState {
    func choice(in swarm: ChatSwarmModel, approvals: ChatSwarmApprovalFacts) -> Int? {
        guard let chosen = selection(in: swarm) else { return nil }
        guard chosen != selectedTask, !openTasks.contains(chosen), let tasks = swarm.current?.tasks else { return chosen }
        if case .trouble? = tasks.first(where: { $0.id == chosen })?.state { return chosen }
        let asking = Set(approvals.waiting.map(\.member))
        return tasks.first { !$0.state.isSettled && asking.contains($0.member) }?.id ?? chosen
    }

    func showColumns(of swarm: ChatSwarmModel, approvals: ChatSwarmApprovalFacts) {
        let selected = selectedTask.flatMap { swarm.round(containing: $0) == nil ? nil : $0 }
        let chosen = page == nil ? choice(in: swarm, approvals: approvals) : selected
        let held = heldReports
        enterColumns(swarm: swarm)
        if let chosen, chosen != selectedTask { selectedTask = chosen }
        guard let selectedTask else { return }
        if let report = held[selectedTask] {
            heldReports[selectedTask] = report
        } else {
            dropUnfinishedReport(of: selectedTask, in: swarm)
        }
    }

    func follow(_ swarm: ChatSwarmModel, approvals: ChatSwarmApprovalFacts) {
        let isReadingEarlier = !showsColumns && openRounds.contains { id in
            swarm.round(id)?.tasks.contains { openTasks.contains($0.id) } ?? false
        }
        let previous = revealRequest?.nonce
        follow(swarm)
        if isReadingEarlier, let request = revealRequest, request.nonce != previous { markRevealed(request.nonce) }
        guard showsColumns, selectedTask.flatMap({ swarm.round(containing: $0) }) == nil else { return }
        selectedTask = choice(in: swarm, approvals: approvals)
    }

    func markRevealed(_ nonce: Int) {
        var place = tasksPlace ?? Place(item: nil, offset: 0, isAtEnd: false, lastSeq: nil)
        place.lastSeq = nonce
        tasksPlace = place
    }

    func dropUnfinishedReports(in swarm: ChatSwarmModel) {
        for id in heldReports.keys { dropUnfinishedReport(of: id, in: swarm) }
    }

    func dropUnfinishedReport(of task: Int, in swarm: ChatSwarmModel) {
        guard heldReports[task] != nil, swarm.round(containing: task)?.task(task)?.state != .done else { return }
        heldReports[task] = nil
    }
}
