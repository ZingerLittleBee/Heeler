import Foundation

/// What answers given on Blocked cards did that the transcript can't tell
/// (ADR 0024), for the timeline's history rows. Neither program records an
/// approval, so one given in Chat reads like an automatic one, and Stop
/// reads like a decline. Codex records an asynchronous answer only once it
/// sends it, after its next tool call. Kept while the Chat lives, never
/// saved.
package struct BlockedHistory: Equatable, Sendable {
    /// Card answers by the call they answered.
    package private(set) var calls: [String: ChatToolActivity.CardAnswer] = [:]
    /// Codex's asynchronous answers by question id.
    package private(set) var queuedAnswers: [String: String] = [:]

    /// The reply above an open question, read from the terminal while the
    /// transcript does not have it.
    package var terminalReply: TerminalReply?

    package struct TerminalReply: Equatable, Sendable {
        package var id: ChatEntryID
        package var text: String

        package init(id: ChatEntryID, text: String) {
            self.id = id
            self.text = text
        }
    }

    package var isEmpty: Bool { calls.isEmpty && queuedAnswers.isEmpty && terminalReply == nil }

    package mutating func record(_ answer: ChatToolActivity.CardAnswer, forCall id: String) {
        calls[id] = answer
    }

    package mutating func queue(_ answer: String, forQuestion id: String) {
        queuedAnswers[id] = answer
    }

    /// `entries` with each answer marked where the transcript agrees: an
    /// allowed call that ran, a stopped one that didn't, and a queued answer
    /// to a question the transcript still shows open.
    package func marking(_ entries: [ChatEntry]) -> [ChatEntry] {
        guard !isEmpty else { return entries }
        let marked = entries.map { entry in
            var entry = entry
            switch entry.content {
            case .tool(var tool):
                guard let id = tool.callID, let answer = calls[id], Self.agrees(answer, with: tool.status) else {
                    break
                }
                tool.cardAnswer = answer
                entry.content = .tool(tool)
            case .plan(var plan):
                guard let id = plan.callID, let answer = calls[id], Self.agrees(answer, with: plan.status) else {
                    break
                }
                plan.cardAnswer = answer
                entry.content = .plan(plan)
            case .questions(var set):
                var isMarked = false
                for index in set.questions.indices where set.questions[index].answer == nil {
                    guard let id = set.questions[index].id, let answer = queuedAnswers[id] else { continue }
                    set.questions[index].queuedAnswer = answer
                    isMarked = true
                }
                if isMarked { entry.content = .questions(set) }
            default:
                break
            }
            return entry
        }
        guard let terminalReply else { return marked }
        return marked + [
            ChatEntry(
                id: terminalReply.id, sourceOffset: entries.last?.sourceOffset ?? 0,
                content: .assistant(ChatAssistantMessage(text: terminalReply.text)))
        ]
    }

    private static func agrees(_ answer: ChatToolActivity.CardAnswer, with status: ChatToolActivity.Status) -> Bool {
        switch answer {
        case .allowed: [.running, .succeeded, .failed, .started].contains(status)
        case .stopped: [.declined, .interrupted, .notCompleted, .noResult].contains(status)
        }
    }

    package init(calls: [String: ChatToolActivity.CardAnswer] = [:], queuedAnswers: [String: String] = [:]) {
        self.calls = calls
        self.queuedAnswers = queuedAnswers
    }
}
