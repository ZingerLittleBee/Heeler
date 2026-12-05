import Foundation
import Observation

/// The Skills pane's load state. Fetching is lazy — the first time the pane
/// is selected, not on attach — and a manual refresh keeps the previous list
/// on screen instead of flashing back to a spinner.
///
/// Kept off the SSH types (standing repo rule): it talks to one injected
/// closure over the `ConsoleStore`, so it is testable against a script.
@MainActor
@Observable
package final class SkillsPaneStore {
    package enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    package private(set) var phase: Phase = .idle
    package private(set) var skills: [AgentSkill] = []

    /// The invocation prefixes this agent's skill sources use, known before
    /// anything is fetched so typing one can open suggestions immediately.
    private let commandPrefixes: [String]
    /// Which fetched skills this surface lists; Chat keeps out what its
    /// sends would not accept.
    private let include: (AgentSkill) -> Bool
    private let fetch: (_ forceRefresh: Bool) async throws -> [AgentSkill]
    /// Flipped synchronously before the first await so a re-selected pane
    /// racing a manual refresh cannot dispatch a second probe.
    private var isFetching = false

    package init(
        commandPrefixes: [String] = ["/"],
        include: @escaping (AgentSkill) -> Bool = { _ in true },
        fetch: @escaping (_ forceRefresh: Bool) async throws -> [AgentSkill]
    ) {
        self.commandPrefixes = commandPrefixes
        self.include = include
        self.fetch = fetch
    }

    package var projectSkills: [AgentSkill] { skills.filter { $0.scope == .project } }
    package var globalSkills: [AgentSkill] { skills.filter { $0.scope == .global } }

    /// The prefixes that open inline suggestions: the catalog's plus any a
    /// loaded skill actually carries, longest first so `/skill:` is matched
    /// before `/`.
    package var triggerPrefixes: [String] {
        var prefixes = Set(commandPrefixes)
        for skill in skills {
            prefixes.insert(skill.commandPrefix)
        }
        return prefixes.sorted { lhs, rhs in
            lhs.count != rhs.count ? lhs.count > rhs.count : lhs < rhs
        }
    }

    /// Case- and diacritic-insensitive match over the command and the
    /// description — the Snippets rule, plus the prefix so "$" finds Codex
    /// skills.
    package func matching(_ query: String) -> [AgentSkill] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return skills }
        return skills.filter { skill in
            skill.command.localizedStandardContains(trimmed)
                || (skill.description?.localizedStandardContains(trimmed) ?? false)
        }
    }

    /// The pane's appearance hook: loads once, then reuses what is loaded
    /// (the ConsoleStore caches per connection underneath).
    package func loadIfNeeded() async {
        guard phase == .idle else { return }
        await load(forceRefresh: false)
    }

    package func refresh() async {
        await load(forceRefresh: true)
    }

    private func load(forceRefresh: Bool) async {
        guard !isFetching else { return }
        isFetching = true
        defer { isFetching = false }
        phase = .loading
        do {
            skills = try await fetch(forceRefresh).filter(include)
            phase = .loaded
        } catch is CancellationError {
            // The pane went away mid-load; the next appearance starts fresh.
            phase = .idle
        } catch {
            phase = .failed(Self.message(for: error))
        }
    }

    private static func message(for error: any Error) -> String {
        if let transportError = error as? TransportError,
            case .hostFeatureUnavailable = transportError
        {
            return transportError.presentation.message
        }
        return switch error {
        case TransportError.sshUnreachable:
            String(localized: "The Host is not connected.")
        case TransportError.timedOut:
            String(localized: "The Host did not answer in time.")
        default:
            String(localized: "Loading skills failed: \(String(describing: error))")
        }
    }
}
