import Foundation
import HeelerCore

package struct OmpSideQuestionFollower: Sendable {
    package static let directoryName = "btw-history"
    package static let stuckInterval = ChatSideQuestionRules.stuckInterval

    package struct Limits: Sendable, Equatable {
        package var maximumEntries = 64
        package var recordMaxBytes = 1 << 20
        package var callBudget = 1 << 20
        package var recordsPerCall = 8
        package var activeInterval: TimeInterval = 2
        package var idleInterval: TimeInterval = 10
        package var backoff: [TimeInterval] = [2, 4, 8, 16, 30]

        package init(
            maximumEntries: Int = 64,
            recordMaxBytes: Int = 1 << 20,
            callBudget: Int = 1 << 20,
            recordsPerCall: Int = 8,
            activeInterval: TimeInterval = 2,
            idleInterval: TimeInterval = 10,
            backoff: [TimeInterval] = [2, 4, 8, 16, 30]
        ) {
            self.maximumEntries = maximumEntries
            self.recordMaxBytes = recordMaxBytes
            self.callBudget = callBudget
            self.recordsPerCall = recordsPerCall
            self.activeInterval = activeInterval
            self.idleInterval = idleInterval
            self.backoff = backoff
        }
    }

    private struct Record: Decodable {
        var id: String?
        var question: String?
        var answer: String?
        var status: String?
        var error: String?
        var createdAt: Double?
        var updatedAt: Double?
    }

    private struct Followed: Sendable {
        var status: RemoteFileStatus
        var createdAt: Double
        var updatedAt: Date?
        var observation: ChatSideQuestionObservation?
        var isRunning: Bool
        var isUnreadable = false
    }

    private var directory: String?
    private var records: [String: Followed] = [:]
    private var nextLook: Date?
    private var failures = 0

    package init() {}

    package static func directory(ofTranscript transcript: String) -> String {
        let base = transcript.hasSuffix(".jsonl") ? String(transcript.dropLast(".jsonl".count)) : transcript
        return RemoteFilePath.join(base, directoryName)
    }

    package mutating func wake() {
        nextLook = nil
    }

    package mutating func reset() {
        directory = nil
        records = [:]
        nextLook = nil
        failures = 0
    }

    package func snapshot(isLive: Bool, at date: Date) -> ChatSideQuestionSnapshot? {
        let observations = records.values
            .filter { $0.observation != nil }
            .sorted { $0.createdAt < $1.createdAt }
            .compactMap { followed -> ChatSideQuestionObservation? in
                guard var observation = followed.observation else { return nil }
                if observation.phase == .answering, !isLive
                    || followed.updatedAt.map({ date.timeIntervalSince($0) >= Self.stuckInterval }) == true
                {
                    observation.phase = .ended
                }
                return observation
            }
        return observations.isEmpty ? nil : ChatSideQuestionSnapshot(observations: observations, isLive: isLive)
    }

    package mutating func poll(
        transcript: String,
        files: ChatHostFiles,
        limits: Limits = Limits(),
        expectingActivity: Bool = false,
        at date: Date,
        isCancellation: (any Error) -> Bool
    ) async -> ChatSideQuestionSnapshot? {
        let folder = Self.directory(ofTranscript: transcript)
        if directory != folder {
            reset()
            directory = folder
        }
        guard RemoteFilePath.isAcceptable(folder) else { return snapshot(isLive: true, at: date) }
        if !expectingActivity, let nextLook, date < nextLook {
            return snapshot(isLive: true, at: date)
        }
        do {
            guard
                let listing = try await files.list(
                    RemoteFileListingRequest(
                        directory: folder, kinds: [.regular], namePrefix: "entry-", nameSuffixes: [".json"],
                        maximumEntries: limits.maximumEntries, sortOrder: .newestModifiedFirst))
            else {
                records = [:]
                failures = 0
                nextLook = date.addingTimeInterval(limits.idleInterval)
                return nil
            }
            let listed = Dictionary(
                listing.entries.map { ($0.name, $0.status) }, uniquingKeysWith: { first, _ in first })
            if !listing.truncated, !listing.scanIncomplete {
                records = records.filter { listed[$0.key] != nil }
            }
            let due = listing.entries.filter { entry in
                guard let followed = records[entry.name] else { return true }
                return !followed.isUnreadable && (followed.status != entry.status || followed.isRunning)
            }
            var budget = limits.callBudget
            for entry in due.prefix(limits.recordsPerCall) where budget > 0 {
                let path = RemoteFilePath.join(folder, entry.name)
                let size = Int(entry.status.size ?? UInt64(limits.recordMaxBytes))
                guard size <= limits.recordMaxBytes else {
                    records[entry.name] = Followed(
                        status: entry.status, createdAt: 0, observation: nil, isRunning: false, isUnreadable: true)
                    continue
                }
                guard
                    let data = try await files.read(
                        path: path, from: 0, to: UInt64(limits.recordMaxBytes), chunk: 64 << 10)
                else {
                    records[entry.name] = nil
                    continue
                }
                budget -= data.count
                guard let record = try? JSONDecoder().decode(Record.self, from: data) else {
                    if records[entry.name] == nil {
                        records[entry.name] = Followed(
                            status: entry.status, createdAt: 0, observation: nil, isRunning: true)
                    }
                    continue
                }
                records[entry.name] = Self.followed(record, name: entry.name, status: entry.status)
            }
            failures = 0
            let isActive = expectingActivity || records.values.contains { $0.isRunning && !$0.isUnreadable }
            nextLook = date.addingTimeInterval(isActive ? limits.activeInterval : limits.idleInterval)
        } catch {
            if isCancellation(error) { return snapshot(isLive: true, at: date) }
            nextLook = date.addingTimeInterval(limits.backoff[min(failures, limits.backoff.count - 1)])
            failures += 1
        }
        return snapshot(isLive: true, at: date)
    }

    private static func followed(_ record: Record, name: String, status: RemoteFileStatus) -> Followed {
        let createdAt = record.createdAt ?? Double(status.modificationTime ?? 0) * 1000
        let updatedAt = (record.updatedAt ?? record.createdAt).map { Date(timeIntervalSince1970: $0 / 1000) }
        let id = record.id.flatMap { $0.isEmpty ? nil : $0 }
            ?? String(name.dropFirst("entry-".count).dropLast(".json".count))
        guard let question = record.question.map(ChatSideQuestionRules.recorded), !question.isEmpty else {
            return Followed(status: status, createdAt: createdAt, observation: nil, isRunning: false)
        }
        let answer = ChatSideQuestionRules.answer(record.answer)
        let phase: ChatSideQuestionObservation.Phase
        var finishedAt: Date?
        switch record.status {
        case "running":
            phase = .answering
        case "complete":
            phase = answer.map { .answered($0) } ?? .failed(failure)
            finishedAt = updatedAt
        case "cancelled", "interrupted":
            phase = .cancelled
        default:
            phase = .failed(ChatSideQuestionRules.answer(record.error) ?? failure)
        }
        return Followed(
            status: status, createdAt: createdAt, updatedAt: updatedAt,
            observation: ChatSideQuestionObservation(
                id: id, question: question, phase: phase, finishedAt: finishedAt),
            isRunning: record.status == "running")
    }

    private static let failure = String(localized: "Oh My Pi couldn't answer the side question.")
}
