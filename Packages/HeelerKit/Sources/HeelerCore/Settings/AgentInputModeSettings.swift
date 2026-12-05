import Foundation
import Observation

/// How Agent detail accepts authored input. Composer is the ADR 0013 default;
/// Direct Input is the opt-in exception that routes the system keyboard into
/// the live Attach PTY (ADR 0016).
package enum AgentInputMode: String, CaseIterable, Identifiable, Sendable {
    case composer
    case direct

    package var id: Self { self }

    /// Short segment title for the iPad mode control. VoiceOver speaks this
    /// value under the "Input mode" label.
    package var segmentTitle: String {
        switch self {
        case .composer: String(localized: "Composer")
        case .direct: String(localized: "Keyboard")
        }
    }
}

/// App-wide Agent detail input mode. Persists across navigation, reconnect,
/// and Agent switches. Default remains Composer; unknown stored values fall
/// back to Composer rather than inventing Direct Input.
@MainActor
@Observable
package final class AgentInputModeSettings {
    private static let defaultsKey = "agent-input-mode"

    package private(set) var mode: AgentInputMode
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mode =
            defaults.string(forKey: Self.defaultsKey)
            .flatMap(AgentInputMode.init(rawValue:)) ?? .composer
    }

    package var isDirect: Bool { mode == .direct }

    package func select(_ mode: AgentInputMode) {
        guard mode != self.mode else { return }
        self.mode = mode
        defaults.set(mode.rawValue, forKey: Self.defaultsKey)
    }
}
