import Foundation
import HeelerChatCore
import HeelerCore

extension ChatSwarmPanelState {
    package func open(_ target: Target, swarm: ChatSwarmModel, line: ChatSwarmLine?) {
        guard let current = swarm.current else { return }
        switch target {
        case .line, .button:
            let alert = target == .line ? line.flatMap { $0.isAlert ? $0 : nil } : nil
            let isUnchanged = lastVisitedRound == current.id && (sawFinishedRound || !current.isFinished)
            if alert != nil || !isUnchanged {
                arrive(at: current, focus: alert?.focusTask, opensOnlyTask: alert == nil, swarm: swarm)
            }
        case .round(let id):
            arrive(at: swarm.round(id) ?? current, focus: nil, opensOnlyTask: true, swarm: swarm)
        case .member(let name, let roundID):
            let round = round(of: name, roundID: roundID, swarm: swarm) ?? current
            arrive(at: round, focus: task(of: name, in: round), opensOnlyTask: false, swarm: swarm)
            openMember(name, roundID: round.id, swarm: swarm)
        case .members(let names, let roundID):
            let first = names.first
            let round = first.flatMap { self.round(of: $0, roundID: roundID, swarm: swarm) } ?? current
            arrive(at: round, focus: first.flatMap { task(of: $0, in: round) }, opensOnlyTask: false, swarm: swarm)
        case .messages:
            show(.messages)
            page = nil
        }
        holdContent(of: swarm)
        visit(current)
    }

    package func close(swarm: ChatSwarmModel, facts: ChatSwarmApprovalFacts) {
        if showsColumns { leaveColumns(swarm: swarm) }
        heldReports = [:]
        heldSections = [:]
        guard let current = swarm.current else { return }
        for item in facts.unanswered {
            acknowledged.insert(Notice(roundID: current.id, kind: ChatSwarmPresentation.unansweredKind(item.member)))
        }
        if let notice = ChatSwarmPresentation.acknowledgement(of: swarm) { acknowledged.insert(notice) }
        visit(current)
    }

    package func stepBack() -> Bool {
        guard page != nil else { return false }
        page = nil
        return true
    }

    package func toggleTask(_ id: Int, swarm: ChatSwarmModel) {
        if showsColumns {
            page = nil
            select(id, swarm: swarm)
        } else if openTasks.contains(id) {
            openTasks.remove(id)
            heldReports[id] = nil
            if selectedTask == id { selectedTask = nil }
        } else {
            openTasks.insert(id)
            select(id, swarm: swarm)
        }
    }

    package func toggleRound(_ id: Int) {
        if openRounds.contains(id) { openRounds.remove(id) } else { openRounds.insert(id) }
    }

    package func show(_ tab: Tab) {
        guard self.tab != tab else { return }
        self.tab = tab
        page = nil
    }

    package func openMember(_ name: String, roundID: Int?, swarm: ChatSwarmModel) {
        let round = round(of: name, roundID: roundID, swarm: swarm)
        page = Page(member: name, roundID: round?.id ?? roundID ?? swarm.current?.id)
        pageTakesMessages = swarm.member(name)?.takesMessages ?? !AgySwarmParser.isRoleWorkerName(name)
        if let round, let task = task(of: name, in: round) { selectedTask = task }
    }

    package func pick(_ filter: Filter?) {
        self.filter = filter
        filteredPlace = nil
        if filter != nil { reveal(.newest) }
    }

    package var composerRecipient: String? {
        guard let page, pageTakesMessages, !AgySwarmParser.isRoleWorkerName(page.member) else { return nil }
        return page.member
    }

    package func follow(_ swarm: ChatSwarmModel) {
        guard let current = swarm.current else { return }
        if let previous = lastVisitedRound, previous != current.id {
            let wasReading = swarm.round(previous)?.tasks.contains { openTasks.contains($0.id) } ?? false
            if wasReading || (showsColumns && selectedTask != nil) {
                openRounds.insert(previous)
            } else {
                reveal(.round(current.id))
            }
        }
        if heldSections[current.id] == nil { heldSections[current.id] = current.sections }
        visit(current)
    }

    package func enterColumns(swarm: ChatSwarmModel) {
        guard !showsColumns else { return }
        let selected = selection(in: swarm)
        showsColumns = true
        guard let selected else { return }
        select(selected, swarm: swarm)
    }

    package func leaveColumns(swarm: ChatSwarmModel) {
        guard showsColumns else { return }
        let selected = selection(in: swarm)
        showsColumns = false
        guard let selected, let round = swarm.round(containing: selected) else { return }
        openTasks.insert(selected)
        selectedTask = selected
        if round.id != swarm.current?.id { openRounds.insert(round.id) }
    }

    package func selection(in swarm: ChatSwarmModel) -> Int? {
        guard let current = swarm.current else { return nil }
        if let selectedTask, let round = swarm.round(containing: selectedTask),
            round.id == current.id || openRounds.contains(round.id),
            showsColumns || openTasks.contains(selectedTask)
        {
            return selectedTask
        }
        let tasks = current.tasks
        let candidate =
            tasks.first { openTasks.contains($0.id) } ?? tasks.first { $0.state.isTrouble }
            ?? tasks.first { $0.state.isWorking } ?? tasks.first
        return candidate?.id
    }

    package func sections(of round: AgySwarmRound) -> [AgySwarmRound.Section] {
        guard let held = heldSections[round.id], held != round.sections else { return round.sections }
        let live = Set(round.tasks.map(\.id))
        var sections = held.map { section in
            AgySwarmRound.Section(title: section.title, taskIDs: section.taskIDs.filter { live.contains($0) })
        }
        let placed = Set(sections.flatMap(\.taskIDs))
        for section in round.sections {
            for id in section.taskIDs where !placed.contains(id) {
                if let place = sections.firstIndex(where: { $0.title == section.title && $0.title != nil }) {
                    sections[place].taskIDs.append(id)
                } else if let place = sections.firstIndex(where: { $0.title == nil || $0.title == .other }) {
                    sections[place].taskIDs.append(id)
                } else {
                    sections.append(AgySwarmRound.Section(title: .other, taskIDs: [id]))
                }
            }
        }
        return sections.filter { !$0.taskIDs.isEmpty }
    }

    private func arrive(at round: AgySwarmRound, focus: Int?, opensOnlyTask: Bool, swarm: ChatSwarmModel) {
        tab = .tasks
        page = nil
        filter = nil
        filteredPlace = nil
        openQuotes = []
        if round.id != swarm.current?.id { openRounds.insert(round.id) }
        let only = opensOnlyTask && round.tasks.count == 1 ? round.tasks.first?.id : nil
        if let task = focus ?? only {
            openTasks.insert(task)
            selectedTask = task
        }
        reveal(focus.map { Reveal.task($0) } ?? .round(round.id))
    }

    private func visit(_ current: AgySwarmRound) {
        lastVisitedRound = current.id
        sawFinishedRound = current.isFinished
    }

    private func holdContent(of swarm: ChatSwarmModel) {
        for round in swarm.rounds {
            if heldSections[round.id] == nil { heldSections[round.id] = round.sections }
            for task in round.tasks
            where openTasks.contains(task.id) && heldReports[task.id] == nil && task.state == .done {
                heldReports[task.id] = task.report
            }
        }
    }

    private func select(_ id: Int, swarm: ChatSwarmModel) {
        selectedTask = id
        let task = swarm.round(containing: id)?.task(id)
        heldReports[id] = task?.state == .done ? task?.report : nil
    }

    private func task(of member: String, in round: AgySwarmRound) -> Int? {
        round.tasks.last { $0.member == member }?.id
    }

    private func round(of member: String, roundID: Int?, swarm: ChatSwarmModel) -> AgySwarmRound? {
        if let roundID, let round = swarm.round(roundID) { return round }
        return swarm.rounds.last { round in round.tasks.contains { $0.member == member } }
    }
}

extension AgySwarmTaskState {
    var isTrouble: Bool {
        if case .trouble = self { return true }
        return false
    }

    var isWorking: Bool {
        if case .working = self { return true }
        return false
    }
}
