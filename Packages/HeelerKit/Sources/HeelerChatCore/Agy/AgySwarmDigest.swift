import Foundation
import HeelerCore

struct AgySwarmDigest: Sendable {
    private static let recentSteps = 24
    private static let compactsAbove = 160
    private static let maximumCommands = 32

    private struct Batch {
        var offset: Int
        var index: Int
        var date: Date?
        var calls: [AgySwarmDigestStep.Call]
        var answered: Set<Int> = []
    }

    private struct Opened {
        var offsets: [Int]
        var command: AgySwarmMemberDigest.Command
    }

    private struct Killing {
        var offset: Int
        var result: Int
        var kill: AgySwarmMemberDigest.Kill
    }

    let isCoordinator: Bool
    private(set) var steps: [AgySwarmDigestStep] = []
    private(set) var value = AgySwarmMemberDigest()
    private(set) var waitsForApproval = false
    private(set) var needsWholeRead = false

    init(isCoordinator: Bool) {
        self.isCoordinator = isCoordinator
    }

    var isEmpty: Bool { steps.isEmpty }

    mutating func replace(with next: [AgySwarmDigestStep], startsMidway: Bool = false) {
        steps = []
        value = AgySwarmMemberDigest()
        needsWholeRead = false
        take(next, resolvesRewinds: true)
        evaluate(keepingWorked: startsMidway && !next.contains { $0.kind == .start })
    }

    mutating func append(_ next: [AgySwarmDigestStep]) {
        guard !next.isEmpty else { return }
        let hadWorked = value.hasWorked && !next.contains { $0.kind == .start }
        take(next, resolvesRewinds: false)
        evaluate(keepingWorked: hadWorked)
    }

    private mutating func take(_ next: [AgySwarmDigestStep], resolvesRewinds: Bool) {
        var newest = steps.map(\.index).max() ?? Int.min
        for step in next {
            if step.rewinds, step.index <= newest {
                while let last = steps.last, last.index >= step.index { steps.removeLast() }
                newest = step.index
                if !resolvesRewinds { needsWholeRead = true }
            }
            newest = max(newest, step.index)
            if step.kind == .start {
                steps.removeAll()
            } else {
                steps.append(step)
            }
        }
    }

    private mutating func evaluate(keepingWorked hadWorked: Bool) {
        var next = AgySwarmMemberDigest()
        next.isCaughtUp = value.isCaughtUp
        next.hasWorked = hadWorked
        var latest: Batch?
        var opened: [String: Opened] = [:]
        var work: Int?
        var told: Int?
        var parked: [Int] = []
        var failed: Int?
        var kills: [Killing] = []

        for (offset, step) in steps.enumerated() {
            if let date = step.date { next.lastStepAt = max(next.lastStepAt ?? date, date) }
            if step.failure == nil { failed = nil } else if failed == nil { failed = offset }
            switch step.kind {
            case .planner(let calls, let model):
                next.hasSteps = true
                if let model, !model.isEmpty { next.model = model }
                latest = Batch(offset: offset, index: step.index, date: step.date, calls: calls)
                guard step.failure == nil else { continue }
                for (position, call) in calls.enumerated() {
                    guard let name = call.kills else { continue }
                    kills.append(
                        Killing(
                            offset: offset, result: step.index + position + 1,
                            kill: AgySwarmMemberDigest.Kill(member: name, date: step.date)))
                }
                let own = calls.filter { $0.isWork(byCoordinator: isCoordinator) }
                if !own.isEmpty {
                    work = offset
                    parked = []
                    next.hasWorked = true
                    if let label = own.compactMap(\.label).last {
                        told = offset
                        next.activity = label
                    }
                    next.lastWorkAt = step.date
                    next.pausedSince = nil
                } else if calls.isEmpty, parked.isEmpty {
                    parked = [offset]
                    next.pausedSince = step.date
                }
            case .result(let status, let taskID):
                next.hasSteps = true
                if status == .error { kills.removeAll { $0.result == step.index } }
                guard let batch = latest else { continue }
                let position = step.index - batch.index - 1
                guard batch.calls.indices.contains(position) else { continue }
                latest?.answered.insert(position)
                let call = batch.calls[position]
                if let taskID, call.goesToBackground {
                    opened[taskID] = Opened(
                        offsets: [batch.offset, offset],
                        command: .init(id: taskID, label: call.label ?? call.name, startedAt: step.date ?? batch.date))
                }
                if call.name == "swarm_wait", status == .done, parked.isEmpty {
                    parked = [batch.offset, offset]
                    next.pausedSince = step.date
                }
            case .message(let endedTaskID, let isRestart):
                if let endedTaskID {
                    opened[endedTaskID] = nil
                    parked = []
                    next.pausedSince = nil
                }
                if isRestart { opened = [:] }
            case .error:
                next.hasSteps = true
            case .start, .other:
                break
            }
        }

        next.openCommands = opened.values
            .sorted { $0.offsets[0] == $1.offsets[0] ? $0.offsets[1] < $1.offsets[1] : $0.offsets[0] < $1.offsets[0] }
            .suffix(Self.maximumCommands)
            .map(\.command)
        next.kills = kills.map(\.kill)
        if let failed { next.failure = Self.failure(in: steps[failed...]) }
        waitsForApproval = Self.waitsForApproval(latest, isFailing: failed != nil)
        value = next

        guard steps.count > Self.compactsAbove else { return }
        var kept = Set(parked)
        kept.formUnion([work, told, failed, latest?.offset].compactMap { $0 })
        kept.formUnion(kills.map(\.offset))
        for item in opened.values { kept.formUnion(item.offsets) }
        let recent = steps.count - Self.recentSteps
        let batch = latest?.offset ?? steps.count
        steps = steps.enumerated().compactMap { offset, step -> AgySwarmDigestStep? in
            if offset >= recent || kept.contains(offset) { return step }
            guard offset > batch, case .result = step.kind else { return nil }
            return step
        }
    }

    mutating func noteRead(modified: UInt32?, isCaughtUp: Bool) {
        value.isCaughtUp = isCaughtUp
        guard let modified, let last = value.lastStepAt else { return }
        value.lastStepAt = max(last, Date(timeIntervalSince1970: TimeInterval(modified)))
    }

    private static func waitsForApproval(_ batch: Batch?, isFailing: Bool) -> Bool {
        guard let batch, !isFailing else { return false }
        return batch.calls.enumerated().contains { position, call in
            !batch.answered.contains(position) && AgyToolCall.userGatedTools.contains(call.name)
        }
    }

    private static func failure(in run: ArraySlice<AgySwarmDigestStep>) -> AgySwarmMemberDigest.Failure? {
        guard let first = run.first, let last = run.last else { return nil }
        let told = run.last { $0.failure?.isEmpty == false }
        let detail = AgySwarmDigestText.oneLine(told?.failure ?? "", limit: 180)
        let limit = run.last { $0.failure.map(isLimit) == true }
        let resetsAt = run.compactMap { step in
            step.failure.flatMap { AgySwarmQuotaReset.date(in: $0, writtenAt: step.date ?? last.date) }
        }.last
        return AgySwarmMemberDigest.Failure(
            kind: limit != nil || resetsAt != nil ? .limit : .model, firstAt: first.date, detail: detail,
            resetsAt: resetsAt)
    }

    private static func isLimit(_ text: String) -> Bool {
        text.range(
            of: #"RESOURCE_EXHAUSTED|quota|\b429\b|exhausted your capacity|rate.?limit"#,
            options: [.regularExpression, .caseInsensitive]) != nil
    }
}

enum AgySwarmQuotaReset {
    static func date(in text: String, writtenAt: Date?) -> Date? {
        guard let writtenAt, let seconds = Self.seconds(in: text) else { return nil }
        return writtenAt.addingTimeInterval(seconds)
    }

    static func seconds(in text: String) -> TimeInterval? {
        guard
            let lead = text.range(
                of: #"\bresets?\s+(?:after|in)\s+(?=\d)"#, options: [.regularExpression, .caseInsensitive])
        else { return nil }
        var rest = text[lead.upperBound...]
        var total: TimeInterval = 0
        var isKnown = false
        while let part = rest.range(
            of: #"\A[\s,]*(?:and\s+)?\d+(?:\.\d+)?\s*(?:days?|d|hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)(?![A-Za-z])"#,
            options: [.regularExpression, .caseInsensitive])
        {
            let piece = rest[part].lowercased()
            let digits = piece.drop { !$0.isNumber }.prefix { $0.isNumber || $0 == "." }
            let unit = piece[digits.endIndex...].first { $0.isLetter }
            guard let amount = Double(digits), let unit else { break }
            switch unit {
            case "d": total += amount * 86_400
            case "h": total += amount * 3_600
            case "m": total += amount * 60
            default: total += amount
            }
            isKnown = true
            rest = rest[part.upperBound...]
        }
        return isKnown ? total : nil
    }
}
