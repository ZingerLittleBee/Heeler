import Foundation
import HeelerExtensionCore
import HeelerTransport

/// Which Rex terminal is an Agent, and its Agent Status (ADR 0054). A terminal
/// is one while a known agent program holds its foreground, read as
/// `HerdrCoreAgentRule` reads a herdr-core Terminal's and `TmuxAgentRule` a
/// tmux Pane's: Rex gives the foreground's name, its first argument and, for
/// an interpreter, its script, never its other arguments. A shell, any other
/// program and no foreground are terminals only, whatever they reported.
///
/// The status is the terminal's root Program Status while its owner, the
/// foreground when it was reported, is the foreground now: Rex keeps an exited
/// program's idle, done and error records, and the system reuses process ids. A
/// report whose `app` names another known program is that program's. Anything
/// else reads Unknown. Done and idle both read Idle here; whether this device
/// has seen the turn a record finished, and so whether it reads Done, is
/// `RexTurnState`'s.
package enum RexAgentRule {
    /// The kind of the Agent this terminal hosts, if it hosts one.
    package static func agentKind(in details: RexTerminalDetails) -> String? {
        guard let name = details.program,
            case .known(let kind) = HerdrCoreAgentRule.program(arguments: arguments(of: details), name: name)
        else { return nil }
        return kind
    }

    package static func arguments(of details: RexTerminalDetails) -> [String] {
        guard let name = details.program else { return [] }
        return [details.argv0 ?? name] + (details.script.map { [$0] } ?? [])
    }

    /// The status of the Agent of `kind` this terminal hosts.
    package static func status(of details: RexTerminalDetails, heldBy kind: String) -> AgentStatus {
        report(of: details, heldBy: kind).map { HerdrCoreAgentRule.agentStatus($0.state) } ?? .unknown
    }

    /// The root record, while it is the Agent of `kind`'s own.
    package static func report(of details: RexTerminalDetails, heldBy kind: String) -> RexProgramStatus? {
        guard let report = details.status, let owner = report.ownerProcessID, owner == details.processID
        else { return nil }
        let app = report.app?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let reported = HerdrCoreAgentRule.reportedApps[app]
        if let reported, reported != kind { return nil }
        let isRenamed = reported != nil && mayName(report.ownerName, kind) && mayName(details.program, kind)
        guard report.ownerName == details.program || isRenamed else { return nil }
        return report
    }

    private static func mayName(_ name: String?, _ kind: String) -> Bool {
        guard let name else { return false }
        switch HerdrCoreAgentRule.program(arguments: [], name: name) {
        case .known(let named): return named == kind
        case .other: return true
        case .shell: return false
        }
    }
}
