import Foundation
import HeelerCore

package struct GrokSideQuestionFollower: Sendable {
    package static let fileName = "btw_history.jsonl"

    package struct Limits: Sendable, Equatable {
        package var journal = WorkflowJournalFollower.Limits(
            lineCap: 1 << 20, prefixCap: 16 << 10, maximumBytes: 16 << 20)
        package var callBudget = 1 << 20
        package var idleInterval: TimeInterval = 10
        package var backoff: [TimeInterval] = [2, 4, 8, 16, 30]

        package init(
            journal: WorkflowJournalFollower.Limits = WorkflowJournalFollower.Limits(
                lineCap: 1 << 20, prefixCap: 16 << 10, maximumBytes: 16 << 20),
            callBudget: Int = 1 << 20,
            idleInterval: TimeInterval = 10,
            backoff: [TimeInterval] = [2, 4, 8, 16, 30]
        ) {
            self.journal = journal
            self.callBudget = callBudget
            self.idleInterval = idleInterval
            self.backoff = backoff
        }
    }

    private struct Record: Decodable {
        var btwSessionId: String?
        var question: String?
        var answer: String?
        var success: Bool?
    }

    private var journal: WorkflowJournalFollower?
    private var observations: [ChatSideQuestionObservation] = []
    private var nextLook: Date?
    private var failures = 0
    private var isUnreadable = false

    package init() {}

    package static func path(ofTranscript transcript: String) -> String {
        let directory = transcript.split(separator: "/", omittingEmptySubsequences: false).dropLast()
            .joined(separator: "/")
        return RemoteFilePath.join(directory, fileName)
    }

    package mutating func wake() {
        nextLook = nil
    }

    package mutating func reset() {
        journal = nil
        observations = []
        nextLook = nil
        failures = 0
        isUnreadable = false
    }

    package func snapshot(isLive: Bool) -> ChatSideQuestionSnapshot? {
        observations.isEmpty ? nil : ChatSideQuestionSnapshot(observations: observations, isLive: isLive)
    }

    package mutating func poll(
        transcript: String,
        files: ChatHostFiles,
        limits: Limits = Limits(),
        expectingActivity: Bool = false,
        at date: Date,
        isCancellation: (any Error) -> Bool
    ) async -> ChatSideQuestionSnapshot? {
        let path = Self.path(ofTranscript: transcript)
        if journal?.path != path {
            reset()
            journal = WorkflowJournalFollower(path: path, limits: limits.journal)
        }
        guard RemoteFilePath.isAcceptable(path), !isUnreadable, var follower = journal else {
            return snapshot(isLive: true)
        }
        if !expectingActivity, let nextLook, date < nextLook {
            return snapshot(isLive: true)
        }
        do {
            switch try await follower.poll(files, budget: limits.callBudget) {
            case .unchanged:
                break
            case .appended(let lines):
                observations.append(contentsOf: Self.observations(in: lines))
            case .restarted(let lines):
                observations = Self.observations(in: lines)
            case .missing:
                observations = []
            case .tooLarge:
                isUnreadable = true
            }
            journal = follower
            failures = 0
            nextLook = follower.isCaughtUp ? date.addingTimeInterval(limits.idleInterval) : nil
        } catch {
            if isCancellation(error) { return snapshot(isLive: true) }
            if case .hostFileUnreadable? = error as? TransportError {
                isUnreadable = true
            } else {
                nextLook = date.addingTimeInterval(limits.backoff[min(failures, limits.backoff.count - 1)])
                failures += 1
            }
        }
        return snapshot(isLive: true)
    }

    private static func observations(in lines: [ChatLine]) -> [ChatSideQuestionObservation] {
        lines.compactMap { line in
            guard let record = try? JSONDecoder().decode(Record.self, from: line.data),
                let question = record.question.map(ChatSideQuestionRules.recorded), !question.isEmpty
            else { return nil }
            let id = record.btwSessionId.flatMap { $0.isEmpty ? nil : $0 } ?? "line-\(line.offset)"
            let answer = ChatSideQuestionRules.answer(record.answer)
            let phase: ChatSideQuestionObservation.Phase
            if record.success == true, let answer {
                phase = .answered(answer)
            } else {
                phase = .failed(answer ?? failure)
            }
            return ChatSideQuestionObservation(id: id, question: question, phase: phase)
        }
    }

    private static let failure = String(localized: "Grok Build couldn't answer the side question.")
}
