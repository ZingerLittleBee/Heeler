import Foundation
import Observation

/// A menu or bar glyph: an SF Symbol, or one drawn from SF Symbols where
/// none fits.
package enum AgentGlyph: Equatable, Sendable {
    case symbol(String)
    /// `text.bubble`'s outline with `<>` in place of its lines.
    case codeBubble
}

/// What an Agent detail shows in its body: the live Agent terminal, or Chat,
/// the native conversation read from the Agent's own transcript (ADR 0024).
package enum AgentDetailSurface: String, CaseIterable, Sendable {
    case terminal
    case chat

    /// The glyph for this surface, on the detail header's button that
    /// brings it up and in the More menu.
    package var showGlyph: AgentGlyph {
        switch self {
        case .terminal: .codeBubble
        case .chat: .symbol("text.bubble")
        }
    }

    /// The More-menu title that brings this surface up.
    package var showTitle: String {
        switch self {
        case .terminal: String(localized: "Show Agent Terminal")
        case .chat: String(localized: "Show Chat")
        }
    }

    package var showAccessibilityHint: String {
        switch self {
        case .terminal: String(localized: "Shows this Agent's live terminal in place of Chat.")
        case .chat: String(localized: "Shows this Agent's conversation in place of its terminal.")
        }
    }
}

/// The app-wide surface an Agent detail opens on. Terminal is the default;
/// Chat is remembered once chosen. Each detail takes its own copy when it
/// opens, so a choice made in one window does not swap another window's
/// screen from under it. Unknown stored values fall back to Terminal.
@MainActor
@Observable
package final class AgentDetailSurfaceSettings {
    private static let defaultsKey = "agent.detail-surface"

    package private(set) var preferred: AgentDetailSurface
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        preferred =
            defaults.string(forKey: Self.defaultsKey)
            .flatMap(AgentDetailSurface.init(rawValue:)) ?? .terminal
    }

    package func select(_ surface: AgentDetailSurface) {
        guard surface != preferred else { return }
        preferred = surface
        defaults.set(surface.rawValue, forKey: Self.defaultsKey)
    }
}
