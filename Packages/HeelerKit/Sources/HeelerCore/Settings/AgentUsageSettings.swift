import Foundation
import Observation

package struct AgentUsageLimitsChoice: Hashable, Sendable {
    package var claude = false
    package var codex = true
    package var agy = true

    package init(claude: Bool = false, codex: Bool = true, agy: Bool = true) {
        self.claude = claude
        self.codex = codex
        self.agy = agy
    }
}

package struct AgentUsageHostChoice: Equatable, Sendable {
    package var readsUsage = true
    package var limits = AgentUsageLimitsChoice()

    package init(readsUsage: Bool = true, limits: AgentUsageLimitsChoice = AgentUsageLimitsChoice()) {
        self.readsUsage = readsUsage
        self.limits = limits
    }
}

/// Whether the Usage feature is on, for every window and across launches.
/// On by default. `ConsoleStore.setUsageEnabled(_:)` is what turns it off, as
/// it also stops the reads this switch governs.
@MainActor
@Observable
package final class AgentUsageSettings {
    private static let defaultsKey = "usage.enabled"

    package enum Field: CaseIterable, Sendable {
        case readsUsage
        case claudeLimits
        case codexLimits
        case agyLimits

        package var keyPrefix: String {
            switch self {
            case .readsUsage: "usage.reads."
            case .claudeLimits: "usage.claude-limits."
            case .codexLimits: "usage.codex-limits."
            case .agyLimits: "usage.agy-limits."
            }
        }

        package func key(for id: Host.ID) -> String { keyPrefix + id.uuidString }

        package var choice: WritableKeyPath<AgentUsageHostChoice, Bool> {
            switch self {
            case .readsUsage: \.readsUsage
            case .claudeLimits: \.limits.claude
            case .codexLimits: \.limits.codex
            case .agyLimits: \.limits.agy
            }
        }
    }

    package private(set) var isEnabled: Bool
    private var revision: UInt64 = 0
    @ObservationIgnored private var stored: [Host.ID: [Field: Bool]] = [:]
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.object(forKey: Self.defaultsKey) as? Bool ?? true
    }

    package func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.defaultsKey)
    }

    package func choice(for records: [Host.ID]) -> AgentUsageHostChoice {
        _ = revision
        return Self.choice(records.map { id in
            if let cached = stored[id] { return cached }
            let loaded = Self.fields(for: id, in: defaults)
            stored[id] = loaded
            return loaded
        })
    }

    package func setChoice(_ choice: AgentUsageHostChoice, for records: [Host.ID]) {
        for id in records {
            var fields: [Field: Bool] = [:]
            for field in Field.allCases {
                fields[field] = choice[keyPath: field.choice]
                defaults.set(choice[keyPath: field.choice], forKey: field.key(for: id))
            }
            stored[id] = fields
        }
        revision &+= 1
    }

    package nonisolated static func choice(for records: [Host.ID], in defaults: UserDefaults) -> AgentUsageHostChoice {
        choice(records.map { Self.fields(for: $0, in: defaults) })
    }

    package nonisolated static func moveChoice(from source: Host.ID, to destination: Host.ID, in defaults: UserDefaults) {
        guard source != destination else { return }
        for field in Field.allCases {
            let key = field.key(for: source)
            if let kept = defaults.object(forKey: key) as? Bool,
                defaults.object(forKey: field.key(for: destination)) == nil
            {
                defaults.set(kept, forKey: field.key(for: destination))
            }
        }
    }

    package nonisolated static func removeChoice(for id: Host.ID, in defaults: UserDefaults) {
        for field in Field.allCases { defaults.removeObject(forKey: field.key(for: id)) }
    }

    private nonisolated static func fields(for id: Host.ID, in defaults: UserDefaults) -> [Field: Bool] {
        var fields: [Field: Bool] = [:]
        for field in Field.allCases {
            if let kept = defaults.object(forKey: field.key(for: id)) as? Bool { fields[field] = kept }
        }
        return fields
    }

    private nonisolated static func choice(_ records: [[Field: Bool]]) -> AgentUsageHostChoice {
        var choice = AgentUsageHostChoice()
        for field in Field.allCases {
            let kept = records.compactMap { $0[field] }
            if !kept.isEmpty { choice[keyPath: field.choice] = kept.contains(true) }
        }
        return choice
    }
}
