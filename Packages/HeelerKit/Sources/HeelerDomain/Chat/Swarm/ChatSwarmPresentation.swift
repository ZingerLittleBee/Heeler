import Foundation
import HeelerChatCore

@MainActor
package enum ChatSwarmPresentation {
    private static let rotationInterval: TimeInterval = 4

    package static func restingForm(
        _ swarm: ChatSwarmModel, approvals: ChatSwarmApprovalFacts, acknowledged: Set<ChatSwarmPanelState.Notice>
    ) -> ChatSwarmRestingForm {
        guard let round = swarm.current else { return .none }
        if needsShow(swarm, approvals: approvals) { return .line }
        if round.isFinished { return swarm.reading == .waiting ? .none : .button }
        guard swarm.isLive, let notice = acknowledgement(of: swarm), acknowledged.contains(notice) else { return .line }
        return .button
    }

    package static func line(
        _ swarm: ChatSwarmModel, approvals: ChatSwarmApprovalFacts,
        acknowledged: Set<ChatSwarmPanelState.Notice>, now: Date
    ) -> ChatSwarmLine? {
        guard let round = swarm.current else { return nil }
        let count = round.tasks.count > 1 && round.total > 0 ? "\(round.done)/\(round.total)" : nil
        if round.isFinished, !needsShow(swarm, approvals: approvals) {
            return plainLine(round, detail: doneText(round), glyph: .done, compactText: ChatSwarmWording.allDone)
        }
        if let text = unreadText(swarm) {
            let isReading = swarm.isLive && swarm.reading == .waiting
            let glyph: ChatSwarmGlyphKind = isReading ? .reading : swarm.isLive ? .waiting : .offline
            return plainLine(round, detail: text, glyph: glyph, spins: isReading, compactText: text)
        }
        guard swarm.isLive else {
            let text = swarm.updatedAt.map { ChatSwarmWording.updated($0, now: now) } ?? ChatSwarmWording.offline
            return plainLine(round, count: count, detail: text, glyph: .offline)
        }
        if let alert = alert(round, swarm: swarm, approvals: approvals, acknowledged: acknowledged, now: now) {
            return ChatSwarmLine(
                roundID: round.id, title: round.title, detail: alert.text, glyph: alert.glyph, spins: alert.spins,
                isError: alert.isError, isAlert: true, reminder: alert.reminder, offersShow: alert.offersShow,
                focusTask: alert.focusTask, compactText: alert.text,
                spoken: ChatSwarmWording.phrases([round.title, spokenCount(round), alert.text]))
        }
        if round.isWrappingUp {
            let text = ChatSwarmWording.wrappingUp
            return plainLine(round, count: count, detail: text, glyph: .working, spins: true, compactText: text)
        }
        let activity = activity(round, swarm: swarm, approvals: approvals, now: now)
        if case .failed = swarm.reading {
            let text = swarm.updatedAt.map { ChatSwarmWording.updated($0, now: now) } ?? ChatSwarmWording.readFailed
            return plainLine(round, count: count, detail: text, glyph: activity.glyph, spins: activity.spins)
        }
        return plainLine(
            round, count: count, detail: activity.text, tail: activity.tail, glyph: activity.glyph,
            spins: activity.spins)
    }

    package static func row(
        _ task: AgySwarmTask, in round: AgySwarmRound, swarm: ChatSwarmModel, approvals: ChatSwarmApprovalFacts,
        isOpen: Bool, now: Date
    ) -> ChatSwarmRowText {
        let isActive = round.id == swarm.current?.id && !round.isFinished
        let unread = task.state.isSettled ? nil : unreadText(swarm)
        let isMuted = unread != nil || (isActive && !swarm.isLive)
        let subject = isActive && !task.state.isSettled ? approvals.requestedSubject(by: task.member) : nil
        let unanswered = isActive && !task.state.isSettled ? approvals.unansweredRequest(from: task.member) : nil
        let who = owner(of: task)
        let isUrgent = subject != nil || task.state.isTrouble
        let reason = subject.map { ChatSwarmWording.request($0) } ?? ChatSwarmWording.state(task.state, now: now)

        var note: String?
        var tail: String?
        if let unread {
            note = unread
        } else if unanswered != nil, !isUrgent {
            note = ChatSwarmWording.unanswered
        } else if case .working(let activity, let since) = task.state {
            note = activity ?? ChatSwarmWording.working
            tail = since.map { elapsed(since: $0, now: now) }
        } else if task.state == .done {
            note = isOpen ? nil : task.preview
        } else {
            note = reason
        }

        let showsReason = isUrgent && unread == nil
        let subtitle = ChatSwarmWording.joined(showsReason ? [reason, task.member] : [who, note])
        var reminder: ChatSwarmReminder?
        if isActive, swarm.isLive, unread == nil, !approvals.isShownAsCard, approvals.sendingTo == nil,
            subject == nil, roundNotice(round, swarm: swarm, approvals: approvals, now: now) == nil
        {
            if case .trouble(let trouble, _) = task.state {
                reminder = ChatSwarmReminder.trouble(trouble, member: task.member)
            } else if let unanswered {
                reminder = ChatSwarmReminder.unanswered(unanswered)
            }
        }
        let isQuiet: Bool
        switch task.state {
        case .stopped, .noReport: isQuiet = !isOpen
        case .done: isQuiet = !isOpen && !round.isFinished
        case .working, .waiting, .notStarted, .halted, .trouble: isQuiet = false
        }
        return ChatSwarmRowText(
            subtitle: subtitle, subtitleTail: showsReason ? nil : tail,
            glyph: glyph(of: task.state, subject: subject, isMuted: isMuted), isError: isUrgent && !isMuted,
            isStrong: isOpen || isUrgent || task.state.isWorking, isQuiet: isQuiet, reminder: reminder,
            spoken: spokenRow(
                task, subject: subject, reason: reason, note: note, tail: tail, unread: unread))
    }

    package static func roundMeta(
        _ round: AgySwarmRound, isLast: Bool, isOpen: Bool, swarm: ChatSwarmModel, now: Date
    ) -> String {
        let isActive = isLast && !round.isFinished
        if isLast, let unread = unreadText(swarm) { return unread }
        if isActive, !swarm.isLive { return ChatSwarmWording.offline }
        if isActive, case .failed = swarm.reading { return ChatSwarmWording.readFailed }
        let lost = round.unreported > 0 ? ChatSwarmWording.withoutReport(round.unreported) : nil
        if !isOpen {
            let started = round.startedAt.map { ChatSwarmTime.moment($0, now: now) }
            return ChatSwarmWording.joined([started, lost ?? ChatSwarmWording.roundTasks(round.total)])
        }
        if round.isFinished {
            let ended = round.endedAt.map { date -> String in
                let moment = ChatSwarmTime.moment(date, now: now)
                return String(
                    localized: "Done \(moment)",
                    comment: "A Swarm round ended. The argument is a time or a day")
            }
            let parts: [String?] = [ended, lost ?? span(of: round)]
            return parts.compactMap { $0 }.joined(separator: isLast ? "\n" : " · ")
        }
        let count = round.tasks.count > 1 && round.total > 0 ? "\(round.done)/\(round.total)" : nil
        return ChatSwarmWording.joined([count, round.startedAt.map { ChatSwarmTime.span(from: $0, to: now) }])
    }

    package static func roundNotice(
        _ round: AgySwarmRound, swarm: ChatSwarmModel, approvals: ChatSwarmApprovalFacts, now: Date
    ) -> (text: String, reminder: ChatSwarmReminder?)? {
        guard let notice = activeNotice(of: round, swarm: swarm, approvals: approvals) else { return nil }
        let reminder = approvals.isShownAsCard ? nil : ChatSwarmReminder.notice(notice, now: now)
        return (ChatSwarmWording.notice(notice, now: now), reminder)
    }

    package static func memberSubtitle(
        _ member: AgySwarmMember, swarm: ChatSwarmModel, approvals: ChatSwarmApprovalFacts, now: Date
    ) -> [String] {
        if member.role == .narrator {
            let newest = swarm.posts.last { $0.author == member.name }?.date
            let title = String(localized: "Narrator", comment: "A Swarm member that sums up what the others do")
            guard let newest else { return [title] }
            return [title, ChatSwarmWording.updated(newest, now: now)]
        }
        let state: String
        if member.state.isSettled {
            state = ChatSwarmWording.state(member.state, now: now)
        } else if let unread = unreadText(swarm) {
            state = unread
        } else if !swarm.isLive {
            state = ChatSwarmWording.offline
        } else if approvals.requestedSubject(by: member.name) != nil {
            state = ChatSwarmWording.needsApproval
        } else {
            state = ChatSwarmWording.state(member.state, now: now)
        }
        let copy =
            member.hasOwnCopy
            ? String(localized: "Own copy", comment: "A Swarm member works in its own copy of the project") : nil
        let parts: [String?] = [state, member.model, member.effort, copy]
        return parts.compactMap { $0 }
    }

    package static func taskFooter(
        _ task: AgySwarmTask, in round: AgySwarmRound, swarm: ChatSwarmModel, now: Date
    ) -> String {
        var time: String?
        if let started = task.startedAt {
            if task.state == .done, let finished = task.finishedAt {
                let span = ChatSwarmTime.span(from: started, to: finished)
                time = String(localized: "Took \(span)", comment: "How long a finished Swarm task took, such as 12 min")
            } else if !task.state.isSettled, !round.isFinished, round.id == swarm.current?.id {
                let span = ChatSwarmTime.span(from: started, to: now)
                time = String(
                    localized: "\(span) so far",
                    comment: "How long an open Swarm task has run, such as 28 min")
            }
        }
        guard let member = swarm.member(task.member), member.differsFromAgent else { return time ?? "" }
        return ChatSwarmWording.joined([time, member.model, member.effort])
    }

    package static func finishedText(_ round: AgySwarmRound) -> String {
        let stopped = round.stopped > 0 ? String(localized: "\(round.stopped) stopped") : nil
        let main: String
        if round.unreported > 0 {
            main = ChatSwarmWording.phrases([
                ChatSwarmWording.tasks(round.total), ChatSwarmWording.withoutReport(round.unreported), stopped,
            ])
        } else {
            let done = String(
                localized: "\(round.total) tasks done",
                comment: "A Swarm round ended with every task reported")
            main = ChatSwarmWording.phrases([done, stopped])
        }
        return ChatSwarmWording.joined([main, span(of: round)])
    }

    package static func conclusion(of round: AgySwarmRound) -> String? {
        round.isWrappingUp ? ChatSwarmWording.wrappingUp : round.conclusion
    }

    package static func sectionTitle(_ section: AgySwarmRound.Section) -> String? {
        switch section.title {
        case .thread(let title): title
        case .other: String(
            localized: "Swarm Other", defaultValue: "Other",
            comment: "Heading over Swarm tasks in no group")
        case nil: nil
        }
    }

    package static func sectionCount(_ section: AgySwarmRound.Section, in round: AgySwarmRound) -> String? {
        guard section.title != nil, !round.isFinished else { return nil }
        let members = Set(section.taskIDs)
        let tasks = round.tasks.filter { members.contains($0.id) && $0.state != .stopped }
        guard !tasks.isEmpty else { return nil }
        let done = tasks.count { $0.state == .done }
        return "\(done)/\(tasks.count)"
    }

    package static func readFailure(_ swarm: ChatSwarmModel, now: Date) -> String? {
        guard case .failed = swarm.reading else { return nil }
        guard let updated = swarm.updatedAt else { return ChatSwarmWording.readFailed }
        let moment = ChatSwarmTime.moment(updated, now: now)
        return String(
            localized: "Read Failed, updated \(moment)",
            comment: "Below the last Swarm message: when reading last worked")
    }

    package static var openHint: String {
        String(localized: "Opens the panel", comment: "Spoken hint of the Swarm line over the composer")
    }

    static func unansweredKind(_ item: ChatSwarmApprovalFacts.Unanswered) -> String {
        "unanswered:\(item.member)#\(item.step)"
    }

    static func acknowledgement(of swarm: ChatSwarmModel) -> ChatSwarmPanelState.Notice? {
        guard let round = swarm.current, let notice = round.notice else { return nil }
        switch notice {
        case .limit:
            return nil
        case .restarted:
            return ChatSwarmPanelState.Notice(roundID: round.id, kind: "restarted-\(swarm.posts.last?.seq ?? 0)")
        case .idle(let since):
            return ChatSwarmPanelState.Notice(
                roundID: round.id, kind: "idle-\(Int(since.timeIntervalSinceReferenceDate))")
        }
    }
}

private extension ChatSwarmPresentation {
    struct Alert {
        var text: String
        var glyph: ChatSwarmGlyphKind
        var spins = false
        var isError = true
        var reminder: ChatSwarmReminder?
        var offersShow = false
        var focusTask: Int?
    }

    struct Activity {
        var text: String
        var tail: String?
        var glyph: ChatSwarmGlyphKind
        var spins: Bool
    }

    static func needsShow(_ swarm: ChatSwarmModel, approvals: ChatSwarmApprovalFacts) -> Bool {
        swarm.isLive && unreadText(swarm) == nil && approvals.isAsking && !approvals.isShownAsCard
    }

    static func unreadText(_ swarm: ChatSwarmModel) -> String? {
        switch swarm.reading {
        case .current:
            return nil
        case .waiting:
            return swarm.isLive ? ChatSwarmWording.reading : ChatSwarmWording.offline
        case .failed:
            guard swarm.updatedAt == nil else { return nil }
            return swarm.isLive ? ChatSwarmWording.readFailed : ChatSwarmWording.offline
        }
    }

    static func plainLine(
        _ round: AgySwarmRound, count: String? = nil, detail: String, tail: String? = nil, glyph: ChatSwarmGlyphKind,
        spins: Bool = false, compactText: String? = nil
    ) -> ChatSwarmLine {
        ChatSwarmLine(
            roundID: round.id, title: round.title, detail: ChatSwarmWording.joined([count, detail]), detailTail: tail,
            glyph: glyph, spins: spins, compactText: compactText ?? round.title, compactCount: count,
            spoken: ChatSwarmWording.phrases([
                round.title, count == nil ? nil : spokenCount(round), detail + (tail ?? ""),
            ]))
    }

    static func alert(
        _ round: AgySwarmRound, swarm: ChatSwarmModel, approvals: ChatSwarmApprovalFacts,
        acknowledged: Set<ChatSwarmPanelState.Notice>, now: Date
    ) -> Alert? {
        if approvals.isAsking { return requestAlert(round, approvals: approvals) }
        let troubled = round.tasks.filter { $0.state.isTrouble }
        let notice = activeNotice(of: round, swarm: swarm, approvals: approvals)
        let problems = troubled.count + (notice == nil ? 0 : 1)
        var lead: String?
        if problems > 1 {
            lead = String(localized: "\(problems) problems", comment: "How many Swarm tasks need help")
        }
        if let notice {
            let text =
                lead == nil ? ChatSwarmWording.notice(notice, now: now) : ChatSwarmWording.shortNotice(notice, now: now)
            return Alert(
                text: ChatSwarmWording.joined([lead, text]), glyph: .trouble,
                reminder: ChatSwarmReminder.notice(notice, now: now))
        }
        if let task = troubled.first, case .trouble(let trouble, _) = task.state {
            let text =
                lead == nil
                ? ChatSwarmWording.joined([ChatSwarmWording.trouble(trouble, now: now), task.member])
                : ChatSwarmWording.trouble(trouble, of: task.member, now: now)
            return Alert(
                text: ChatSwarmWording.joined([lead, text]), glyph: .trouble,
                reminder: ChatSwarmReminder.trouble(trouble, member: task.member), focusTask: task.id)
        }
        for item in approvals.unanswered {
            let kind = unansweredKind(item)
            guard let task = round.tasks.last(where: { $0.member == item.member && !$0.state.isSettled }),
                !acknowledged.contains(ChatSwarmPanelState.Notice(roundID: round.id, kind: kind))
            else { continue }
            return Alert(
                text: ChatSwarmWording.joined([ChatSwarmWording.unanswered, item.member]),
                glyph: ChatSwarmWording.glyph(item.subject), isError: false,
                reminder: ChatSwarmReminder.unanswered(item), focusTask: task.id)
        }
        return nil
    }

    static func requestAlert(_ round: AgySwarmRound, approvals: ChatSwarmApprovalFacts) -> Alert? {
        guard !approvals.isShownAsCard else { return nil }
        let asked = approvals.sendingTo ?? approvals.waiting.first?.member
        let focus = round.tasks.last { $0.member == asked }?.id
        if let member = approvals.sendingTo {
            let text = String(
                localized: "Sending the answer…",
                comment: "The answer to a Swarm member's request is on its way")
            return Alert(
                text: ChatSwarmWording.joined([text, member]), glyph: .reading, spins: true, isError: false,
                focusTask: focus)
        }
        guard let first = approvals.waiting.first else { return nil }
        let members = Set(approvals.waiting.map(\.member)).count
        let text =
            members > 1
            ? String(
                localized: "\(members) members need your approval",
                comment: "Several Swarm members ask for approval")
            : ChatSwarmWording.joined([ChatSwarmWording.request(first.subject), first.member])
        return Alert(
            text: text, glyph: ChatSwarmWording.glyph(first.subject), offersShow: true, focusTask: focus)
    }

    static func activeNotice(
        of round: AgySwarmRound, swarm: ChatSwarmModel, approvals: ChatSwarmApprovalFacts
    ) -> AgySwarmRound.Notice? {
        guard let notice = round.notice, swarm.isLive, !round.isFinished, round.id == swarm.current?.id else {
            return nil
        }
        if case .idle = notice, approvals.isAsking { return nil }
        return notice
    }

    static func activity(
        _ round: AgySwarmRound, swarm: ChatSwarmModel, approvals: ChatSwarmApprovalFacts, now: Date
    ) -> Activity {
        let busy = round.tasks.filter { $0.state.isWorking && approvals.requestedSubject(by: $0.member) == nil }
        let telling = busy.filter {
            if case .working(let activity, _) = $0.state { return activity != nil }
            return false
        }
        let candidates = telling.isEmpty ? busy : telling
        if !candidates.isEmpty {
            let turn = Int(now.timeIntervalSinceReferenceDate / rotationInterval)
            let task = candidates[abs(turn) % candidates.count]
            if case .working(let activity, let since) = task.state {
                return Activity(
                    text: ChatSwarmWording.joined([task.member, activity ?? ChatSwarmWording.working]),
                    tail: since.map { elapsed(since: $0, now: now) }, glyph: .working, spins: true)
            }
        }
        if let first = approvals.waiting.first {
            return Activity(
                text: ChatSwarmWording.joined([first.member, ChatSwarmWording.needsApproval]), glyph: .working,
                spins: true)
        }
        if case .working(let activity) = swarm.agent {
            return Activity(
                text: ChatSwarmWording.joined([ChatSwarmWording.agent, activity ?? ChatSwarmWording.working]),
                glyph: .working, spins: true)
        }
        return Activity(text: ChatSwarmWording.waiting, glyph: .waiting, spins: false)
    }

    static func glyph(
        of state: AgySwarmTaskState, subject: ChatSwarmApprovalFacts.Subject?, isMuted: Bool
    ) -> ChatSwarmGlyphKind {
        switch state {
        case .done: return .done
        case .stopped, .noReport: return .stopped
        case .working, .waiting, .notStarted, .halted, .trouble: break
        }
        if isMuted { return .waiting }
        if let subject { return ChatSwarmWording.glyph(subject) }
        if state.isTrouble { return .trouble }
        return state.isWorking ? .working : .waiting
    }

    static func spokenRow(
        _ task: AgySwarmTask, subject: ChatSwarmApprovalFacts.Subject?, reason: String, note: String?, tail: String?,
        unread: String?
    ) -> String {
        let who = owner(of: task)
        if let unread { return ChatSwarmWording.phrases([unread, task.title, who]) }
        if subject != nil {
            return ChatSwarmWording.phrases([ChatSwarmWording.needsApproval, task.title, who, reason])
        }
        if task.state.isTrouble {
            return ChatSwarmWording.phrases([ChatSwarmWording.problem, task.title, who, reason])
        }
        let detail = note == reason ? nil : note.map { $0 + (tail ?? "") }
        return ChatSwarmWording.phrases([reason, task.title, who, detail])
    }

    static func owner(of task: AgySwarmTask) -> String {
        guard let author = task.helps else { return task.member }
        let help = String(
            localized: "helping \(author)",
            comment: "After a Swarm member's name: it helps the named member")
        return ChatSwarmWording.joined([task.member, help])
    }

    static func elapsed(since: Date, now: Date) -> String {
        " · " + ChatSwarmTime.span(from: since, to: now)
    }

    static func span(of round: AgySwarmRound) -> String? {
        guard let started = round.startedAt, let ended = round.endedAt else { return nil }
        return ChatSwarmTime.span(from: started, to: ended)
    }

    static func doneText(_ round: AgySwarmRound) -> String {
        guard let span = span(of: round) else { return ChatSwarmWording.allDone }
        return String(localized: "Done in \(span)", comment: "How long a finished Swarm round took, such as 42 min")
    }

    static func spokenCount(_ round: AgySwarmRound) -> String? {
        guard round.tasks.count > 1, round.total > 0 else { return nil }
        let done = round.done
        let total = round.total
        return String(
            localized: "\(done) of \(total) done",
            comment: "Spoken: how many Swarm tasks are reported, then how many there are")
    }
}
