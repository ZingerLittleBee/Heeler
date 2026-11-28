import Foundation
import Observation

struct AgentUsageLimitsChoice: Hashable, Sendable {
    var claude = false
    var codex = true
    var agy = true
}

struct AgentUsageHostChoice: Equatable, Sendable {
    var readsUsage = true
    var limits = AgentUsageLimitsChoice()
}

/// Whether the Usage feature is on, for every window and across launches.
/// On by default. `ConsoleStore.setUsageEnabled(_:)` is what turns it off, as
/// it also stops the reads this switch governs.
@MainActor
@Observable
final class AgentUsageSettings {
    private static let defaultsKey = "usage.enabled"

    enum Field: CaseIterable, Sendable {
        case readsUsage
        case claudeLimits
        case codexLimits
        case agyLimits

        var keyPrefix: String {
            switch self {
            case .readsUsage: "usage.reads."
            case .claudeLimits: "usage.claude-limits."
            case .codexLimits: "usage.codex-limits."
            case .agyLimits: "usage.agy-limits."
            }
        }

        func key(for id: Host.ID) -> String { keyPrefix + id.uuidString }

        var choice: WritableKeyPath<AgentUsageHostChoice, Bool> {
            switch self {
            case .readsUsage: \.readsUsage
            case .claudeLimits: \.limits.claude
            case .codexLimits: \.limits.codex
            case .agyLimits: \.limits.agy
            }
        }
    }

    private(set) var isEnabled: Bool
    private var stored: [Host.ID: [Field: Bool]]
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.object(forKey: Self.defaultsKey) as? Bool ?? true
        stored = Self.storedChoices(in: defaults.dictionaryRepresentation())
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.defaultsKey)
    }

    func choice(for records: [Host.ID]) -> AgentUsageHostChoice {
        Self.choice(records.map { stored[$0] ?? [:] })
    }

    func setChoice(_ choice: AgentUsageHostChoice, for records: [Host.ID]) {
        for id in records {
            var fields: [Field: Bool] = [:]
            for field in Field.allCases {
                fields[field] = choice[keyPath: field.choice]
                defaults.set(choice[keyPath: field.choice], forKey: field.key(for: id))
            }
            stored[id] = fields
        }
    }

    nonisolated static func choice(for records: [Host.ID], in defaults: UserDefaults) -> AgentUsageHostChoice {
        choice(records.map { id in
            var fields: [Field: Bool] = [:]
            for field in Field.allCases {
                if let kept = defaults.object(forKey: field.key(for: id)) as? Bool { fields[field] = kept }
            }
            return fields
        })
    }

    nonisolated static func removeChoice(for id: Host.ID, in defaults: UserDefaults) {
        for field in Field.allCases { defaults.removeObject(forKey: field.key(for: id)) }
    }

    private nonisolated static func choice(_ records: [[Field: Bool]]) -> AgentUsageHostChoice {
        var choice = AgentUsageHostChoice()
        for field in Field.allCases {
            let kept = records.compactMap { $0[field] }
            if !kept.isEmpty { choice[keyPath: field.choice] = kept.contains(true) }
        }
        return choice
    }

    private nonisolated static func storedChoices(in values: [String: Any]) -> [Host.ID: [Field: Bool]] {
        var stored: [Host.ID: [Field: Bool]] = [:]
        for (key, value) in values {
            guard let kept = value as? Bool else { continue }
            for field in Field.allCases where key.hasPrefix(field.keyPrefix) {
                guard let id = UUID(uuidString: String(key.dropFirst(field.keyPrefix.count))) else { continue }
                stored[id, default: [:]][field] = kept
            }
        }
        return stored
    }
}
