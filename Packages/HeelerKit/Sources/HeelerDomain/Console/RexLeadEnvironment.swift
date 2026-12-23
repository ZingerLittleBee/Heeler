import Foundation
import HeelerCore
import HeelerTransport

package struct RexLeadEnvironment: Equatable, Sendable {
    package static let variableName = "HEELER_LEAD"
    package static let retryDelays: [Duration] = [.seconds(10), .seconds(30), .seconds(120), .seconds(300)]
    package static let attemptLimit = retryDelays.count + 1
    package static let valueLimit = 256

    package struct Candidate: Equatable, Hashable, Sendable {
        package let paneID: String
        package let sessionID: String
        package let processID: Int

        package init(paneID: String, sessionID: String, processID: Int) {
            self.paneID = paneID
            self.sessionID = sessionID
            self.processID = processID
        }
    }

    private enum Outcome: Equatable, Sendable {
        case lead(String)
        case none
        case failed(attempts: Int, at: ContinuousClock.Instant)
    }

    private struct Entry: Equatable, Sendable {
        var processID: Int
        var outcome: Outcome
    }

    private var entries: [String: Entry] = [:]

    package init() {}

    package static func lead(fromValue value: String) -> String? {
        guard !value.isEmpty, value.utf8.count <= valueLimit,
            !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return value
    }

    package static func candidates(
        in inventory: RexInventory, agentPaneIDs: Set<String>, excludingSessions: Set<String> = []
    ) -> [Candidate] {
        var found: [Candidate] = []
        for session in inventory.sessions where !excludingSessions.contains(session.id) {
            for terminal in session.terminals {
                let paneID = RexPaneAddress(sessionID: session.id, blockID: terminal.blockID).paneID
                guard agentPaneIDs.contains(paneID), let processID = terminal.details.processID, processID > 0
                else { continue }
                found.append(Candidate(paneID: paneID, sessionID: session.id, processID: processID))
            }
        }
        return found
    }

    package func pending(_ candidates: [Candidate], now: ContinuousClock.Instant) -> [Candidate] {
        let unread = candidates.filter { candidate in
            guard let entry = entries[candidate.paneID], entry.processID == candidate.processID else {
                return true
            }
            if case .failed(let attempts, let failedAt) = entry.outcome {
                return attempts < Self.attemptLimit && now >= failedAt + Self.retryDelays[attempts - 1]
            }
            return false
        }
        return Array(unread.prefix(HostProcessReader.processCap))
    }

    @discardableResult
    package mutating func record(
        _ asked: [Candidate], facts: [String: HostProcessReader.Facts]?, now: ContinuousClock.Instant
    ) -> Bool {
        var anyFailed = false
        for candidate in asked {
            let answer = facts?[String(candidate.processID)]
            guard let answer else {
                anyFailed = true
                var attempts = 1
                if let previous = entries[candidate.paneID], previous.processID == candidate.processID,
                    case .failed(let before, _) = previous.outcome
                {
                    attempts = before + 1
                }
                entries[candidate.paneID] = Entry(
                    processID: candidate.processID, outcome: .failed(attempts: attempts, at: now))
                continue
            }
            var outcome = Outcome.none
            if case .value(let value)? = answer.variables[Self.variableName], let lead = Self.lead(fromValue: value) {
                outcome = .lead(lead)
            }
            entries[candidate.paneID] = Entry(processID: candidate.processID, outcome: outcome)
        }
        return anyFailed
    }

    package mutating func retain(_ candidates: [Candidate]) {
        let current = Dictionary(candidates.map { ($0.paneID, $0.processID) }, uniquingKeysWith: { first, _ in first })
        entries = entries.filter { current[$0.key] == $0.value.processID }
    }

    package mutating func forgetAll() {
        entries = [:]
    }

    package func leads(among candidates: [Candidate]) -> [String: String] {
        var found: [String: String] = [:]
        for candidate in candidates {
            guard found[candidate.sessionID] == nil, let entry = entries[candidate.paneID],
                entry.processID == candidate.processID, case .lead(let lead) = entry.outcome
            else { continue }
            found[candidate.sessionID] = lead
        }
        return found
    }
}
