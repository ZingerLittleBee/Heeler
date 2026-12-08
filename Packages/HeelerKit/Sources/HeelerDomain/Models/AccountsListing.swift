import Foundation
import HeelerCore

package enum AccountsListing {
    package static func footer(for kind: SupportedAgentKind, variable: String?) -> String {
        let name = kind.displayName
        switch (HostAccountsStore.usageKinds.contains(kind), variable) {
        case (true, let variable?):
            return String(localized: "Default is the folder \(name) uses in Herdr’s environment. It can be renamed, not removed. A Launch Preset with an Account sets \(variable) to its folder.")
        case (true, nil):
            return String(localized: "Default is the folder \(name) uses in Herdr’s environment. It can be renamed, not removed. Name the variable \(name) reads its folder from to launch an Account.")
        case (false, let variable?):
            return String(localized: "Default is the folder \(name) picks itself. A Launch Preset with an Account sets \(variable) to its folder.")
        case (false, nil):
            return String(localized: "Default is the folder \(name) picks itself. Name the variable \(name) reads its folder from to launch an Account.")
        }
    }

    package static func variableMessage(for kind: SupportedAgentKind) -> String {
        if let fallback = kind.configDirectoryVariable {
            return String(localized: "The environment variable \(kind.displayName) reads its settings folder from. Left empty, Heeler uses \(fallback).")
        }
        return String(localized: "The environment variable \(kind.displayName) reads its settings folder from. Launch Presets set it to an Account’s folder.")
    }

    package static let suggestionsFooter =
        String(localized: "Folders that hold a sign-in or Transcripts. None counts until you add it.")
    package static var fullFooter: String { AgentAccountError.limitReached.message }

    package static func noticeTitle(state: AgentUsageStore.State, supportsAccounts: Bool) -> String? {
        guard supportsAccounts, case .available(let report) = state else { return nil }
        let count = (report.programs ?? []).reduce(0) { $0 + ($1.accountSuggestions?.count ?? 0) }
        switch count {
        case 0: return nil
        case 1: return String(localized: "Found 1 Account folder")
        default: return String(localized: "Found \(count.formatted()) Account folders")
        }
    }

    package static func stateLine(_ state: AgentUsageReport.Account.State?) -> String? {
        switch state {
        case .ok?, nil: nil
        case .missing?: String(localized: "Directory not found")
        case .duplicate?: String(localized: "Same directory as another Account")
        case .overLimit?, .other?: String(localized: "Not counted")
        }
    }

    package static func sourceLine(_ source: AgentUsageReport.AccountSuggestion.Source) -> (text: String, symbol: String)? {
        switch source {
        case .agent: (String(localized: "Used by a running Agent"), "sparkles")
        case .home: (String(localized: "In your home folder"), "house")
        case .other: nil
        }
    }

    package static func displayDirectory(_ directory: String, home: String?) -> String {
        guard var home, home.count > 1 else { return directory }
        while home.count > 1, home.hasSuffix("/") { home.removeLast() }
        if directory == home { return "~" }
        guard directory.hasPrefix(home + "/") else { return directory }
        return "~" + directory.dropFirst(home.count)
    }

    package static func renameCheck(
        _ name: String, for row: HostAccountsStore.Row, hostName: String, isTaken: Bool
    ) -> (message: String, canSave: Bool) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if isTaken {
            let shown = trimmed.isEmpty ? AgentUsageReport.Account.defaultDisplayName : trimmed
            return (String(localized: "Another Account on \(hostName) is named \(shown)."), false)
        }
        return (
            String(localized: "Names appear in Usage, widgets and Launch Presets. Each Account of a harness on \(hostName) needs its own."),
            row.isDefault || !trimmed.isEmpty
        )
    }
}

