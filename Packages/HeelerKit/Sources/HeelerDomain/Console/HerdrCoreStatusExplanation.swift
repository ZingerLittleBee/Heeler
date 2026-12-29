import Foundation
import HeelerExtensionCore
import HeelerCore
import HeelerTransport

/// Why a core or tmux Agent reads Unknown, from what its Terminal or Pane
/// reported and never from its screen (ADRs 0034 and 0046).
package struct HerdrCoreStatusExplanation: Equatable, Sendable {
    package let text: String
    /// Grok Build's automatic check left Program Status off, so the one edit that
    /// turns it on is worth offering (ADR 0033).
    package let offersGrokBuildEdit: Bool
    /// The process whose environment says where its program keeps its configuration.
    package let agentProcess: Int?

    /// The first release of each program that reports a Program Status, from
    /// herdr compatibility's notes. Grok Build's is not known.
    private static let firstReportingReleases = [
        "claude": (program: "Claude Code", release: "2.1.295"),
        "codex": (program: "Codex", release: "0.163"),
        "opencode": (program: "OpenCode", release: "2.1"),
        "pi": (program: "Pi", release: "1.1.0"),
        "omp": (program: "Oh My Pi", release: "18.8.7"),
        // From agy's own changelog, embedded in its 1.5.3 binary.
        "agy": (program: "Antigravity CLI", release: "1.4.0"),
    ]

    /// Programs whose reports on tmux the Host Helper reads through `pipe-pane` (ADR 0046).
    private static let pipePanePrograms: Set<String> = ["codex", "grok", "opencode", "omp", "agy"]

    /// Nil unless the record holds an Agent reading Unknown.
    package init?(record: HerdrCoreTerminalRecord, isOnWindowsCore: Bool = false) {
        guard let agent = HerdrCoreAgentRule.agent(in: record), agent.status == .unknown else {
            return nil
        }
        let noted = Self.firstReportingReleases[agent.kind]
        // Nil for a program Heeler does not know, which its own sentences name.
        let program: String? =
            agent.isKnownProgram
            ? noted?.program ?? SupportedAgentKind(rawValue: agent.kind)?.displayName ?? agent.kind
            : nil
        agentProcess = record.foreground?.pid ?? record.pid
        if Self.reportedForItself(record, kind: agent.kind) {
            text = program.map { String(localized: "\($0) has not reported a state yet.") }
                ?? String(localized: "This program has not reported a state yet.")
            offersGrokBuildEdit = false
            return
        }
        offersGrokBuildEdit = agent.kind == "grok"
        if let noted, isOnWindowsCore, agent.kind == "agy" {
            text = String(localized: "\(noted.program) hasn't reported a status. On Windows, start version \(noted.release) or later from New Agent, or set AGY_CLI_OSC7501 to on before you start it yourself.")
        } else if let noted {
            text = String(localized: "\(noted.program) hasn't reported a status. It reports one from version \(noted.release), so an older version stays Unknown.")
        } else {
            text = program.map { String(localized: "\($0) hasn't reported a status.") }
                ?? String(localized: "This program hasn't reported a status.")
        }
    }

    /// Nil unless the tmux Pane hosts an Agent reading Unknown (ADR 0046).
    package init?(pane: TmuxInventory.Pane, agentStatus: AgentStatus) {
        guard let kind = TmuxAgentRule.agentKind(in: pane), agentStatus == .unknown else {
            return nil
        }
        let noted = Self.firstReportingReleases[kind]
        let program = noted?.program ?? SupportedAgentKind(rawValue: kind)?.displayName ?? kind
        agentProcess = pane.processID
        if TmuxProgramStatus(option: pane.status).word(forAgent: kind) != nil {
            text = String(localized: "\(program) has not reported a state yet.")
            offersGrokBuildEdit = false
            return
        }
        let hasUserPipe = pane.hasPipe && pane.pipeMark.isEmpty
        let hasHelperPipe = pane.hasPipe && !pane.pipeMark.isEmpty
        if Self.pipePanePrograms.contains(kind), hasUserPipe {
            text = String(
                localized:
                    "\(program) has no status because this Pane already has a pipe-pane of your own, which Heeler leaves alone.")
            offersGrokBuildEdit = false
            return
        }
        offersGrokBuildEdit = kind == "grok"
        switch kind {
        case "grok":
            text =
                hasHelperPipe
                ? String(localized: "Grok Build hasn't reported a status.")
                : String(localized: "Grok Build hasn't reported a status. In Tmux its status is read by the Host Helper.")
        case "codex", "opencode", "omp", "agy":
            if let release = noted?.release {
                text =
                    hasHelperPipe
                    ? String(
                        localized:
                            "\(program) hasn't reported a status. It reports one from version \(release), so an older version stays Unknown.")
                    : String(
                        localized:
                            "\(program) hasn't reported a status. In Tmux its status is read by the Host Helper, from \(program) \(release).")
            } else {
                text = String(localized: "\(program) hasn't reported a status.")
            }
        case "claude":
            text = String(
                localized: "Claude Code hasn't reported a status. In Tmux its status comes from Heeler's Claude Code hooks.")
        case "pi":
            text = String(
                localized: "\(program) hasn't reported a status. In Tmux its status comes from the Host Helper's extension.")
        default:
            text = String(localized: "\(program) hasn't reported a status.")
        }
    }

    /// A report from another known program is what the core kept of the one before.
    private static func reportedForItself(_ record: HerdrCoreTerminalRecord, kind: String) -> Bool {
        guard record.reported else { return false }
        guard let report = record.status else { return true }
        let app = report.app.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let reported = HerdrCoreAgentRule.reportedApps[app] else { return true }
        return reported == kind
    }
}
