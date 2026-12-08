import Foundation
import HeelerCore

package enum AgentUsageLimitsCard: Identifiable, Equatable {
    case limits(accountID: String?, program: String, account: String?, limits: AgentUsageReport.Program.UsageLimits)
    case unread(accountID: String, program: String, account: String, reason: String)

    package var id: String {
        switch self {
        case .limits(let accountID, let program, _, _): accountID.map { "\(program).\($0)" } ?? program
        case .unread(let accountID, let program, _, _): "\(program).\(accountID)"
        }
    }

    package var program: String {
        switch self {
        case .limits(_, let program, _, _), .unread(_, let program, _, _): program
        }
    }

    package var account: String? {
        switch self {
        case .limits(_, _, let account, _): account
        case .unread(_, _, let account, _): account
        }
    }

    package var isOff: Bool {
        if case .limits(_, _, _, let limits) = self { limits.state == "disabled" } else { false }
    }

    package static func activeReadings(for report: AgentUsageReport) -> [Self] {
        readings(for: report).filter { !$0.isOff }
    }

    package static func readings(for report: AgentUsageReport) -> [Self] {
        (report.programs ?? []).flatMap { program -> [Self] in
            let whole = Self.limits(
                accountID: nil, program: program.program, account: nil, limits: program.usageLimits)
            if (program.program == "claude" || program.program == "codex" || program.program == "agy"),
                program.usageLimits.state == "disabled"
            {
                return [whole]
            }
            return accountCards(program)
        }
    }

    private static func accountCards(_ program: AgentUsageReport.Program) -> [Self] {
        let accounts = program.accounts ?? []
        guard accounts.count > 1 else {
            return [.limits(accountID: nil, program: program.program, account: nil, limits: program.usageLimits)]
        }
        let unknown = AgentUsageReport.Program.UsageLimits(
            state: "error", reason: nil, source: nil, observedAt: nil, retryAt: nil, plan: nil, windows: nil)
        let counted = accounts.filter(\.isReadable).map { account in
            Self.limits(
                accountID: account.id, program: program.program, account: account.displayName,
                limits: account.usageLimits ?? (account.isDefault ? program.usageLimits : unknown))
        }
        let uncounted = accounts.filter { !$0.isReadable }.map { account in
            Self.unread(
                accountID: account.id, program: program.program, account: account.displayName,
                reason: AccountsListing.stateLine(account.state) ?? "")
        }
        return counted + uncounted
    }
}

