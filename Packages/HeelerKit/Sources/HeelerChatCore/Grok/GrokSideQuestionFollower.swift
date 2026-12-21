import Foundation
import HeelerCore

package struct GrokSideQuestionFollower: Sendable {
    package struct Limits: Sendable, Equatable {
        package var journalFollower = WorkflowJournalFollower.Limits(
            lineCap: 256 << 10, prefixCap: 16 << 10, maximumBytes: 16 << 20)
        package var callBudget = 256 << 10
        package var activeInterval: TimeInterval = 2
        package var inactiveInterval: TimeInterval = 10
        package var backoff: [TimeInterval] = [2, 4, 8, 16, 30]

        package init(
            journalFollower: WorkflowJournalFollower.Limits = WorkflowJournalFollower.Limits(
                lineCap: 256 << 10, prefixCap: 16 << 10, maximumBytes: 16 << 20),
            callBudget: Int = 256 << 10,
            activeInterval: TimeInterval = 2,
            inactiveInterval: TimeInterval = 10,
            backoff: [TimeInterval] = [2, 4, 8, 16, 30]
        ) {
            self.journalFollower = journalFollower
            self.callBudget = callBudget
            self.activeInterval = activeInterval
            self.inactiveInterval = inactiveInterval
            self.backoff = backoff
        }
    }

    private struct Record: Decodable {
        let btwSessionId: String?
        let parentSessionId: String?
        let question: String?
        let answer: String?
        let success: Bool?
        let error: String?
    }

    private static let questionCap = ChatSideQuestionRules.recordedQuestionCap
    private static let replyCap = 32000

    private let limits: Limits
    private var trackedPath: String?
    private var trackedSessionID: String?
    private var follower: WorkflowJournalFollower?
    private var observations: [ChatSideQuestionObservation] = []
    private var seenIDs: Set<String> = []
    private var failures = 0
    private var backoffUntil: Date?
    private var lastLookDate: Date?
    private var lastPollDate: Date?
    private var wakeRequested = false
    private var hasCaughtUpOnce = false
    private var isUnreadable = false

    package init(limits: Limits = Limits()) {
        self.limits = limits
    }

    package mutating func wake() {
        if failures == 0 {
            wakeRequested = true
            lastLookDate = nil
        }
    }

    package mutating func reset() {
        trackedPath = nil
        trackedSessionID = nil
        follower = nil
        observations = []
        seenIDs = []
        failures = 0
        backoffUntil = nil
        lastLookDate = nil
        lastPollDate = nil
        wakeRequested = false
        hasCaughtUpOnce = false
        isUnreadable = false
    }

    package mutating func poll(
        transcriptPath: String,
        sessionID: String,
        files: ChatHostFiles,
        expectingActivity: Bool = false,
        at date: Date,
        isCancellation: (any Error) -> Bool
    ) async -> ChatSideQuestionPoll {
        let historyPath = GrokTranscriptLocator.btwHistoryPath(forTranscript: transcriptPath)
        let normalizedSessionID = sessionID.lowercased()
        if trackedPath != historyPath || trackedSessionID != normalizedSessionID {
            reset()
            trackedPath = historyPath
            trackedSessionID = normalizedSessionID
        }
        guard RemoteFilePath.isAcceptable(historyPath), !isUnreadable else {
            return snapshot(isLive: true)
        }

        let clockAdvanced = lastPollDate.map { date > $0 } ?? false
        lastPollDate = date

        if let backoffUntil, date < backoffUntil {
            return snapshot(isLive: true)
        }
        if !wakeRequested, hasCaughtUpOnce, clockAdvanced, let lastLookDate {
            let interval = expectingActivity ? limits.activeInterval : limits.inactiveInterval
            if date < lastLookDate.addingTimeInterval(interval) {
                return snapshot(isLive: true)
            }
        }
        wakeRequested = false

        var current = follower ?? WorkflowJournalFollower(path: historyPath, limits: limits.journalFollower)
        do {
            let change = try await current.poll(files, budget: limits.callBudget)
            follower = current
            failures = 0
            backoffUntil = nil
            switch change {
            case .unchanged:
                if current.isCaughtUp {
                    hasCaughtUpOnce = true
                    lastLookDate = date
                }
            case .appended(let lines):
                apply(lines, sessionID: normalizedSessionID)
                if current.isCaughtUp {
                    hasCaughtUpOnce = true
                    lastLookDate = date
                } else {
                    lastLookDate = nil
                }
            case .restarted(let lines):
                observations = []
                seenIDs = []
                apply(lines, sessionID: normalizedSessionID)
                if current.isCaughtUp {
                    hasCaughtUpOnce = true
                    lastLookDate = date
                } else {
                    lastLookDate = nil
                }
            case .missing:
                follower = nil
                observations = []
                seenIDs = []
                hasCaughtUpOnce = true
                lastLookDate = date
            case .tooLarge:
                isUnreadable = true
                lastLookDate = date
            }
        } catch {
            if isCancellation(error) { return snapshot(isLive: true) }
            if case .hostFileUnreadable? = error as? TransportError {
                isUnreadable = true
            } else {
                backOff(at: date)
            }
        }

        return snapshot(isLive: true)
    }

    package func snapshot(isLive: Bool) -> ChatSideQuestionPoll {
        ChatSideQuestionPoll(observations: observations, isLive: isLive)
    }

    private mutating func apply(_ lines: [ChatLine], sessionID: String) {
        let decoder = JSONDecoder()
        for line in lines where !line.isTruncated {
            guard let record = try? decoder.decode(Record.self, from: line.data) else { continue }
            guard let id = Self.trimmedNonEmpty(record.btwSessionId) else { continue }
            if let parent = Self.trimmedNonEmpty(record.parentSessionId), parent.lowercased() != sessionID {
                continue
            }
            guard seenIDs.insert(id).inserted else { continue }

            let question = Self.trimmedNonEmpty(record.question).map {
                Self.capped($0, maxLength: Self.questionCap)
            }
            let nonEmptyAnswer = Self.trimmedNonEmpty(record.answer)
            let nonEmptyError = Self.trimmedNonEmpty(record.error)
            let phase: ChatSideQuestionObservation.Phase
            if record.success == false {
                let reason = nonEmptyError ?? nonEmptyAnswer ?? ChatSideQuestionRules.genericFailure
                phase = .failed(Self.capped(reason, maxLength: Self.questionCap))
            } else if let answer = nonEmptyAnswer {
                phase = .answered(Self.capped(answer, maxLength: Self.replyCap))
            } else if let error = nonEmptyError {
                phase = .failed(Self.capped(error, maxLength: Self.questionCap))
            } else {
                phase = .ended
            }
            observations.append(
                ChatSideQuestionObservation(
                    id: id,
                    question: question,
                    phase: phase,
                    finishedAt: nil))
        }
    }

    private mutating func backOff(at date: Date) {
        let delay = limits.backoff.isEmpty ? 0 : limits.backoff[min(failures, limits.backoff.count - 1)]
        failures += 1
        backoffUntil = date.addingTimeInterval(delay)
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func capped(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        return String(text.prefix(maxLength - 1)) + "…"
    }
}
