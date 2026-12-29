import Foundation
import HeelerCore

package enum AgentRequest {
    package struct Open: Equatable, Sendable {
        package let name: String
        package let input: Data

        package init(name: String, input: Data) {
            self.name = name
            self.input = input
        }
    }

    package struct Built: Equatable, Sendable {
        package let name: String
        package let dialog: BlockedDialog
        package let request: ChatPendingRequest
        package let isSubagent: Bool

        package init(
            name: String, dialog: BlockedDialog, request: ChatPendingRequest, isSubagent: Bool = false
        ) {
            self.name = name
            self.dialog = dialog
            self.request = request
            self.isSubagent = isSubagent
        }
    }

    package struct Dialect: Sendable {
        package let program: ChatProgram
        package let listOpenScript: Data
        package let listScript: @Sendable (_ processIDs: [Int]) -> Data
        package let isOff: @Sendable (_ stdout: String) -> Bool
        package let openProcessIDs: @Sendable (_ stdout: String) -> Set<Int>
        package let waiting: @Sendable (_ stdout: String) -> [Open]
        package let card: @Sendable (Open) -> Built?

        package init(
            program: ChatProgram,
            listOpenScript: Data,
            listScript: @escaping @Sendable (_ processIDs: [Int]) -> Data,
            isOff: @escaping @Sendable (_ stdout: String) -> Bool,
            openProcessIDs: @escaping @Sendable (_ stdout: String) -> Set<Int>,
            waiting: @escaping @Sendable (_ stdout: String) -> [Open],
            card: @escaping @Sendable (Open) -> Built?
        ) {
            self.program = program
            self.listOpenScript = listOpenScript
            self.listScript = listScript
            self.isOff = isOff
            self.openProcessIDs = openProcessIDs
            self.waiting = waiting
            self.card = card
        }

        package func first(in open: [Open], preferring name: String? = nil) -> Built? {
            AgentRequest.first(in: open, preferring: name, card: card)
        }
    }

    package static func first(
        in open: [Open], preferring name: String? = nil, card: @escaping (Open) -> Built?
    ) -> Built? {
        if let name, let kept = open.first(where: { $0.name == name }), let built = card(kept) { return built }
        return open.lazy.compactMap(card).first
    }

    package static func card(for program: ChatProgram) -> (@Sendable (Open) -> Built?)? {
        if program == .codex { return { CodexRequestCard.built(from: $0) } }
        return dialect(for: program)?.card
    }

    package static let dialects: [Dialect] = [ClaudeAnswer.dialect]

    package static func dialect(for program: ChatProgram) -> Dialect? {
        dialects.first { $0.program == program }
    }

    package static let entryPrefix = "request:"

    package static func name(of request: ChatPendingRequest) -> String? {
        let raw = request.entryID.rawValue
        return raw.hasPrefix(entryPrefix) ? String(raw.dropFirst(entryPrefix.count)) : nil
    }

    package actor Availability {
        private var offUntil: ContinuousClock.Instant?
        private let now: @Sendable () -> ContinuousClock.Instant
        private let retryAfter: Duration

        package init(
            now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
            retryAfter: Duration = .seconds(60)
        ) {
            self.now = now
            self.retryAfter = retryAfter
        }

        package var skips: Bool { offUntil.map { now() < $0 } ?? false }
        package func noteOff() { offUntil = now() + retryAfter }
    }

    package actor Remembered<Value: Sendable> {
        private var stored: (value: Value?, at: ContinuousClock.Instant)?
        package init() {}

        package func value(maxAge: Duration, load: @Sendable () async throws -> Value?) async throws -> Value? {
            if let stored, ContinuousClock.now - stored.at < maxAge { return stored.value }
            let value = try await load()
            stored = (value, ContinuousClock.now)
            return value
        }
    }

    package actor ProcessIDs {
        private var stored: (ids: [Int], at: ContinuousClock.Instant)?
        package init() {}

        package func ids(maxAge: Duration, load: @Sendable () async throws -> [Int]) async throws -> [Int] {
            if let stored, ContinuousClock.now - stored.at < maxAge { return stored.ids }
            let ids = try await load()
            stored = ids.isEmpty ? nil : (ids, ContinuousClock.now)
            return ids
        }
    }
}
