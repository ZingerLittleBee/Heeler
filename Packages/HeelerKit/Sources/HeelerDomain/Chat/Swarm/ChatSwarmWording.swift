import Foundation
import HeelerChatCore

enum ChatSwarmWording {
    static var agent: String { String(localized: "Agent") }
    static var working: String { String(localized: "Working") }
    static var reading: String { String(localized: "Reading…") }
    static var offline: String { String(localized: "Offline") }
    static var readFailed: String { String(localized: "Read Failed") }
    static var allDone: String { String(localized: "All done") }

    static var done: String {
        String(localized: "Swarm Done", defaultValue: "Done", comment: "A Swarm member's state: its task is reported")
    }

    static var waiting: String {
        String(
            localized: "Swarm Waiting", defaultValue: "Waiting",
            comment: "A Swarm member's state: it does nothing until someone answers it")
    }

    static var wrappingUp: String {
        String(
            localized: "Agent is wrapping up…",
            comment: "Under a Swarm round's title: every task is reported and the Agent writes the conclusion")
    }

    static var needsApproval: String {
        String(localized: "Needs your approval", comment: "A Swarm member's state: it asks before it goes on")
    }

    static var wentOnUnanswered: String {
        String(
            localized: "No answer in time, went on",
            comment: "A Swarm member asked for approval, got no answer within 60 seconds and went on without it")
    }

    static var problem: String {
        String(
            localized: "Swarm Problem", defaultValue: "Problem",
            comment: "Spoken state of a Swarm task that needs help")
    }

    static func joined(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func phrases(_ parts: [String?]) -> String {
        let parts = parts.compactMap { $0 }.filter { !$0.isEmpty }
        guard let first = parts.first else { return "" }
        return parts.dropFirst().reduce(first) { result, next in
            String(
                localized: "Swarm Phrases", defaultValue: "\(result), \(next)",
                comment: "Joins two parts of one Swarm sentence")
        }
    }

    static func updated(_ date: Date, now: Date) -> String {
        String(localized: "Updated \(ChatSwarmTime.moment(date, now: now))")
    }

    static func wait(_ wait: AgySwarmTaskState.Wait) -> String {
        switch wait {
        case .nobody:
            return waiting
        case .agent:
            return String(localized: "Waiting for Agent", comment: "A Swarm member waits for the Agent that leads it")
        case .member(let name):
            return String(localized: "Waiting for \(name)", comment: "A Swarm member waits for the named member")
        case .members(let count):
            return String(localized: "Waiting for \(count) members", comment: "A Swarm member waits for several others")
        }
    }

    static func request(_ subject: ChatSwarmApprovalFacts.Subject) -> String {
        switch subject {
        case .command:
            String(localized: "Wants to run a command", comment: "A Swarm member asks for approval")
        case .editFile:
            String(localized: "Wants to edit a file", comment: "A Swarm member asks for approval")
        case .createFile:
            String(localized: "Wants to create a file", comment: "A Swarm member asks for approval")
        case .other:
            needsApproval
        }
    }

    static func glyph(_ subject: ChatSwarmApprovalFacts.Subject) -> ChatSwarmGlyphKind {
        switch subject {
        case .command, .other: .command
        case .editFile, .createFile: .file
        }
    }

    static func isOver(_ resetsAt: Date?, now: Date) -> Bool {
        resetsAt.map { $0 <= now } ?? false
    }

    static func limit(resetsAt: Date?, now: Date) -> String {
        guard let resetsAt else {
            return String(localized: "Model limit", comment: "A Swarm member or its Agent used up the model's quota")
        }
        if resetsAt <= now {
            return String(
                localized: "Limit is over, not resumed",
                comment: "The model's quota is back, but the Swarm member has not gone on")
        }
        let moment = ChatSwarmTime.reset(resetsAt, now: now)
        if Calendar.current.isDate(resetsAt, inSameDayAs: now) {
            return String(
                localized: "Model limit, back at \(moment)",
                comment: "The argument is a time today, such as 17:08")
        }
        return String(
            localized: "Model limit, back \(moment)",
            comment: "The argument is a day and a time, such as Fri 17:08")
    }

    static func trouble(_ trouble: AgySwarmTaskState.Trouble, now: Date) -> String {
        switch trouble {
        case .limit(let resetsAt):
            return limit(resetsAt: resetsAt, now: now)
        case .model:
            return String(localized: "Model error, stopped", comment: "The model failed and the Swarm member stopped")
        case .stuck(let since):
            let span = ChatSwarmTime.span(from: since, to: now)
            return String(
                localized: "Stuck for \(span)",
                comment: "A Swarm member took no step for this long, such as 12 min")
        }
    }

    static func trouble(_ trouble: AgySwarmTaskState.Trouble, of member: String, now: Date) -> String {
        switch trouble {
        case .limit(let resetsAt) where isOver(resetsAt, now: now):
            return String(
                localized: "\(member) has not resumed",
                comment: "A Swarm member did not go on after its limit was over")
        case .limit:
            return String(localized: "\(member) hit the model limit", comment: "The argument is a Swarm member's name")
        case .model:
            return String(localized: "\(member) had a model error", comment: "The argument is a Swarm member's name")
        case .stuck(let since):
            let span = ChatSwarmTime.span(from: since, to: now)
            return String(
                localized: "\(member) stuck for \(span)",
                comment: "A Swarm member's name, then how long, such as 12 min")
        }
    }

    static func notice(_ notice: AgySwarmRound.Notice, now: Date) -> String {
        switch notice {
        case .limit(let resetsAt):
            return joined([limit(resetsAt: resetsAt, now: now), agent])
        case .restarted:
            return String(localized: "agy restarted, members stopped", comment: "agy is a program's name")
        case .idle(let since):
            let span = ChatSwarmTime.span(from: since, to: now)
            return String(
                localized: "Everyone idle for \(span)",
                comment: "No Swarm member and no command did anything for this long")
        }
    }

    static func shortNotice(_ notice: AgySwarmRound.Notice, now: Date) -> String {
        switch notice {
        case .limit(let resetsAt) where isOver(resetsAt, now: now):
            return String(
                localized: "Agent has not resumed",
                comment: "The Agent did not go on after its model limit was over")
        case .limit:
            return String(
                localized: "Agent hit the model limit",
                comment: "The Agent that leads a Swarm used up its quota")
        case .restarted:
            return String(localized: "agy restarted", comment: "agy is a program's name")
        case .idle:
            return String(localized: "Everyone idle", comment: "No Swarm member and no command does anything")
        }
    }

    static func state(_ state: AgySwarmTaskState, now: Date) -> String {
        switch state {
        case .working:
            return working
        case .waiting(let wait):
            return self.wait(wait)
        case .notStarted:
            return String(localized: "Not started", comment: "A Swarm member has a task and took no step yet")
        case .done:
            return done
        case .stopped:
            return String(localized: "Stopped")
        case .noReport:
            return String(localized: "No report", comment: "A Swarm member ended without reporting its task")
        case .halted:
            return String(localized: "Halted", comment: "A Swarm member stopped because agy restarted")
        case .trouble(let trouble, _):
            return self.trouble(trouble, now: now)
        }
    }

    static func tasks(_ count: Int) -> String {
        String(
            localized: "\(count) tasks",
            comment: "A Swarm round ended: how many tasks it had, before how many lack a report")
    }

    static func roundTasks(_ count: Int) -> String {
        String(
            localized: "Swarm Round Tasks", defaultValue: "\(count) tasks",
            comment: "Beside an earlier Swarm round's title, after its time: how many tasks it had")
    }

    static func withoutReport(_ count: Int) -> String {
        String(localized: "\(count) without a report", comment: "How many Swarm tasks ended without a report")
    }
}

extension ChatSwarmReminder {
    static func limit(member: String?) -> ChatSwarmReminder {
        ChatSwarmReminder(
            kind: .limit, member: member, button: goOn,
            message: String(
                localized: "Please go on",
                comment: "Written into the composer for a Swarm member or its Agent"))
    }

    static func trouble(_ trouble: AgySwarmTaskState.Trouble, member: String) -> ChatSwarmReminder {
        switch trouble {
        case .limit:
            return limit(member: member)
        case .model:
            return ChatSwarmReminder(
                kind: .model, member: member,
                button: String(
                    localized: "Swarm Try Again", defaultValue: "Try again",
                    comment: "Button: writes a message that asks a Swarm member to repeat its failed step"),
                message: String(
                    localized: "Try the failed step again", comment: "Written into the composer for a Swarm member"))
        case .stuck:
            return ChatSwarmReminder(
                kind: .stuck, member: member, button: nudge,
                message: String(
                    localized: "How is it going? Say so if you are stuck",
                    comment: "Written into the composer for a Swarm member"))
        }
    }

    static func notice(_ notice: AgySwarmRound.Notice, now: Date) -> ChatSwarmReminder? {
        switch notice {
        case .limit(let resetsAt):
            guard resetsAt == nil || ChatSwarmWording.isOver(resetsAt, now: now) else { return nil }
            return limit(member: nil)
        case .restarted:
            return ChatSwarmReminder(
                kind: .restarted, member: nil, button: goOn,
                message: String(
                    localized: "Please let the members go on",
                    comment: "Written into the composer for the Agent that leads a Swarm, after agy restarted"))
        case .idle:
            return ChatSwarmReminder(
                kind: .idle, member: nil, button: nudge,
                message: String(
                    localized: "Everyone is idle. See what blocks them and go on",
                    comment: "Written into the composer for the Agent that leads a Swarm"))
        }
    }

    static func unanswered(_ item: ChatSwarmApprovalFacts.Unanswered) -> ChatSwarmReminder {
        ChatSwarmReminder(
            kind: .unanswered, member: item.member,
            button: String(
                localized: "Ask again", comment: "Button: writes a message that asks a Swarm member to request approval again"),
            message: askingAgain(item))
    }

    private static var goOn: String {
        String(
            localized: "Swarm Continue", defaultValue: "Continue",
            comment: "Button: writes a message that asks a Swarm member or its Agent to go on")
    }

    private static var nudge: String {
        String(
            localized: "Nudge",
            comment: "Button: writes a message that asks a Swarm member or its Agent what is going on")
    }

    private static func firstLine(ofCommand command: String) -> String {
        let limit = 80
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = command.prefix { !$0.isNewline }
        guard line.count < command.count || line.count > limit else { return command }
        return line.prefix(limit).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func askingAgain(_ item: ChatSwarmApprovalFacts.Unanswered) -> String {
        let target = item.target
        guard !target.isEmpty else { return askingAgainForAnything }
        switch item.subject {
        case .command:
            return String(
                localized: "Ask again to run \(firstLine(ofCommand: target)), I will approve it",
                comment: "Written into the composer for a Swarm member. The argument is a command")
        case .editFile:
            return String(
                localized: "Ask again to edit \(target), I will approve it",
                comment: "Written into the composer for a Swarm member. The argument is a file")
        case .createFile:
            return String(
                localized: "Ask again to create \(target), I will approve it",
                comment: "Written into the composer for a Swarm member. The argument is a file")
        case .other:
            return askingAgainForAnything
        }
    }

    private static var askingAgainForAnything: String {
        String(
            localized: "Ask for approval again, I will approve it", comment: "Written into the composer for a Swarm member")
    }
}
