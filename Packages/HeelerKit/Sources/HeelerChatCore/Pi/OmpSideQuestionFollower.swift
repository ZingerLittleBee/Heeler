import Foundation
import HeelerCore

package struct OmpSideQuestionFollower: Sendable {
    package struct Limits: Sendable, Equatable {
        package var maximumEntries: Int
        package var maxFileBytes: Int
        package var callBudget: Int
        package var readsPerCall: Int
        package var activeInterval: TimeInterval
        package var idleInterval: TimeInterval
        package var backoff: [TimeInterval]

        package init(
            maximumEntries: Int = 200,
            maxFileBytes: Int = 512 << 10,
            callBudget: Int = 256 << 10,
            readsPerCall: Int = 16,
            activeInterval: TimeInterval = 2,
            idleInterval: TimeInterval = 10,
            backoff: [TimeInterval] = [2, 4, 8, 16, 30]
        ) {
            self.maximumEntries = maximumEntries
            self.maxFileBytes = maxFileBytes
            self.callBudget = callBudget
            self.readsPerCall = readsPerCall
            self.activeInterval = activeInterval
            self.idleInterval = idleInterval
            self.backoff = backoff
        }
    }

    private struct StatFingerprint: Equatable, Sendable {
        var size: UInt64?
        var modificationTime: UInt32?
    }

    private struct Record: Decodable, Equatable, Sendable {
        struct FollowUp: Decodable, Equatable, Sendable {
            var question: String
            var answer: String
            var status: String
            var createdAt: Double
            var updatedAt: Double
            var error: String?
        }

        var id: String
        var leafId: String?
        var question: String
        var answer: String
        var status: String
        var createdAt: Double
        var updatedAt: Double
        var error: String?
        var followUps: [FollowUp]?

        var hasRunningTurn: Bool {
            if status == "running" { return true }
            return followUps?.contains { $0.status == "running" } == true
        }
    }

    private struct CachedEntry: Sendable {
        var record: Record
        var settledStat: StatFingerprint?
    }

    private var limits: Limits
    private var trackedTranscriptPath: String?
    private var entries: [String: CachedEntry] = [:]
    private var unreadableFiles: [String: StatFingerprint] = [:]
    private var failures = 0
    private var nextRetryDate: Date?
    private var lastListDate: Date?
    private var lastPollDate: Date?

    package init(limits: Limits = Limits()) {
        self.limits = limits
    }

    package mutating func wake() {
        if failures == 0 {
            lastListDate = nil
            nextRetryDate = nil
        }
        for name in entries.keys where entries[name]?.record.hasRunningTurn == true {
            entries[name]?.settledStat = nil
        }
    }

    package mutating func reset() {
        trackedTranscriptPath = nil
        entries = [:]
        unreadableFiles = [:]
        failures = 0
        nextRetryDate = nil
        lastListDate = nil
        lastPollDate = nil
    }

    package static func historyDirectory(forTranscript path: String) -> String? {
        guard path.hasSuffix(".jsonl") else { return nil }
        let stem = String(path.dropLast(".jsonl".count))
        let directory = RemoteFilePath.join(stem, "btw-history")
        return RemoteFilePath.isAcceptable(directory) ? directory : nil
    }

    package mutating func poll(
        transcriptPath: String,
        files: ChatHostFiles,
        expectingActivity: Bool = false,
        at date: Date,
        isCancellation: (any Error) -> Bool
    ) async -> ChatSideQuestionPoll {
        if trackedTranscriptPath != transcriptPath {
            reset()
            trackedTranscriptPath = transcriptPath
        }
        guard let directory = Self.historyDirectory(forTranscript: transcriptPath) else {
            entries = [:]
            unreadableFiles = [:]
            return ChatSideQuestionPoll(observations: [], isLive: true)
        }

        let clockAdvanced = lastPollDate.map { date > $0 } ?? false
        lastPollDate = date

        if let nextRetryDate, date < nextRetryDate {
            return snapshot(isLive: true)
        }
        let hasRunning = entries.values.contains { $0.record.hasRunningTurn }
        let interval = (expectingActivity || hasRunning) ? limits.activeInterval : limits.idleInterval
        if failures == 0, clockAdvanced, let lastListDate, date.timeIntervalSince(lastListDate) < interval {
            return snapshot(isLive: true)
        }

        do {
            let listing = try await files.list(
                RemoteFileListingRequest(
                    directory: directory,
                    kinds: [.regular],
                    namePrefix: "entry-",
                    nameSuffixes: [".json"],
                    maximumEntries: limits.maximumEntries,
                    sortOrder: .newestModifiedFirst))
            failures = 0
            nextRetryDate = nil
            lastListDate = date

            guard let listing else {
                entries = [:]
                unreadableFiles = [:]
                return ChatSideQuestionPoll(observations: [], isLive: true)
            }

            let matching = listing.entries.filter {
                $0.name.hasPrefix("entry-") && $0.name.hasSuffix(".json")
            }
            if !listing.truncated, !listing.scanIncomplete {
                let present = Set(matching.map(\.name))
                entries = entries.filter { present.contains($0.key) }
                unreadableFiles = unreadableFiles.filter { present.contains($0.key) }
            }

            var remainingBytes = limits.callBudget
            var remainingReads = limits.readsPerCall

            for file in matching {
                guard remainingReads > 0, remainingBytes > 0 else { break }
                let fingerprint = StatFingerprint(
                    size: file.status.size, modificationTime: file.status.modificationTime)
                let settled = Self.isStatSettled(file.status, at: date)

                if let badStat = unreadableFiles[file.name], badStat == fingerprint, settled {
                    continue
                }
                if let cached = entries[file.name],
                    !cached.record.hasRunningTurn,
                    cached.settledStat == fingerprint
                {
                    continue
                }
                if let size = file.status.size, size > UInt64(limits.maxFileBytes) {
                    entries.removeValue(forKey: file.name)
                    unreadableFiles[file.name] = settled ? fingerprint : nil
                    continue
                }

                let filePath = RemoteFilePath.join(directory, file.name)
                guard RemoteFilePath.isAcceptable(filePath) else { continue }

                remainingReads -= 1
                let slice: RemoteFileSlice
                do {
                    slice = try await files.read(
                        RemoteFileRange(path: filePath, offset: 0, maxBytes: limits.maxFileBytes + 1))
                } catch {
                    if isCancellation(error) { return snapshot(isLive: true) }
                    if case .hostFileUnreadable? = error as? TransportError {
                        entries.removeValue(forKey: file.name)
                        unreadableFiles[file.name] = settled ? fingerprint : nil
                        continue
                    }
                    throw error
                }

                remainingBytes -= min(remainingBytes, slice.data.count)
                guard let length = slice.length else {
                    entries.removeValue(forKey: file.name)
                    unreadableFiles.removeValue(forKey: file.name)
                    continue
                }
                if length > UInt64(limits.maxFileBytes) {
                    entries.removeValue(forKey: file.name)
                    unreadableFiles[file.name] = settled ? fingerprint : nil
                    continue
                }
                guard UInt64(slice.data.count) == length else { continue }
                guard let decoded = try? JSONDecoder().decode(Record.self, from: slice.data),
                    "entry-\(decoded.id).json" == file.name
                else {
                    continue
                }
                unreadableFiles.removeValue(forKey: file.name)
                entries[file.name] = CachedEntry(
                    record: decoded,
                    settledStat: (!decoded.hasRunningTurn && settled) ? fingerprint : nil)
            }
        } catch {
            if isCancellation(error) { return snapshot(isLive: true) }
            Self.backOff(
                failures: &failures, nextRetryDate: &nextRetryDate,
                delays: limits.backoff, at: date)
        }

        return snapshot(isLive: true)
    }

    package func snapshot(isLive: Bool) -> ChatSideQuestionPoll {
        let sorted = entries.values.map(\.record).sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt < rhs.createdAt
            }
            return lhs.id < rhs.id
        }
        var observations: [ChatSideQuestionObservation] = []
        observations.reserveCapacity(sorted.count)
        for record in sorted {
            observations.append(
                ChatSideQuestionObservation(
                    id: record.id,
                    question: Self.question(record.question),
                    phase: Self.phase(
                        status: record.status,
                        answer: record.answer,
                        error: record.error,
                        isLive: isLive),
                    finishedAt: Self.date(fromMilliseconds: record.updatedAt)))
            if let followUps = record.followUps {
                for (index, followUp) in followUps.enumerated() {
                    observations.append(
                        ChatSideQuestionObservation(
                            id: "\(record.id)#\(index)",
                            question: Self.question(followUp.question),
                            phase: Self.phase(
                                status: followUp.status,
                                answer: followUp.answer,
                                error: followUp.error,
                                isLive: isLive),
                            finishedAt: Self.date(fromMilliseconds: followUp.updatedAt)))
                }
            }
        }
        return ChatSideQuestionPoll(observations: observations, isLive: isLive)
    }

    private static let replyCap = 32_000

    private static func phase(
        status: String,
        answer: String,
        error: String?,
        isLive: Bool
    ) -> ChatSideQuestionObservation.Phase {
        switch status {
        case "running":
            return isLive ? .answering : .ended
        case "complete":
            let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return .ended }
            return .answered(capped(text, maxLength: replyCap))
        case "cancelled", "interrupted":
            return .cancelled
        case "error":
            let trimmed = error?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let trimmed, !trimmed.isEmpty {
                return .failed(capped(trimmed, maxLength: ChatSideQuestionRules.recordedQuestionCap))
            }
            return .failed(ChatSideQuestionRules.genericFailure)
        default:
            return .ended
        }
    }

    private static func question(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return capped(trimmed, maxLength: ChatSideQuestionRules.recordedQuestionCap)
    }

    private static func capped(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        return String(text.prefix(maxLength - 1)) + "…"
    }

    private static func date(fromMilliseconds ms: Double) -> Date? {
        guard ms.isFinite, ms > 0 else { return nil }
        return Date(timeIntervalSince1970: ms / 1000)
    }

    private static func isStatSettled(_ status: RemoteFileStatus, at date: Date) -> Bool {
        guard let mtime = status.modificationTime else { return false }
        let nowSeconds = max(0, Int64(date.timeIntervalSince1970))
        return Int64(mtime) + 2 <= nowSeconds
    }

    private static func backOff(
        failures: inout Int, nextRetryDate: inout Date?, delays: [TimeInterval], at date: Date
    ) {
        let delay = delays.isEmpty ? 0 : delays[min(failures, delays.count - 1)]
        failures += 1
        nextRetryDate = date.addingTimeInterval(delay)
    }
}
