import Foundation
import HeelerCore

package struct HerdrCoreEnvironmentNotice: Equatable, Sendable {
    package struct Variable: Equatable, Identifiable, Sendable {
        package let name: String
        package let breaks: String

        package var id: String { name }

        package init(
            name: String,
            breaks: String
        ) {
            self.name = name
            self.breaks = breaks
        }
    }

    package static let fix = String(localized: "Restarting the core from your own terminal fixes this. Heeler does not restart it.")
    package static let tmuxFix = String(localized: "Clear these variables with tmux set-environment -gu or restart the Tmux server from your own terminal. Heeler does not restart it.")

    package static func fix(for serverKind: ServerKind) -> String {
        serverKind == .tmux ? tmuxFix : fix
    }

    package let variables: [Variable]

    package init?(names: Set<String>) {
        guard !names.isEmpty else { return nil }
        variables = names.sorted { lhs, rhs in
            let ranks = (Self.rank(lhs), Self.rank(rhs))
            return ranks.0 == ranks.1 ? lhs < rhs : ranks.0 < ranks.1
        }
        .map { Variable(name: $0, breaks: Self.breaks($0)) }
    }

    private static func rank(_ name: String) -> Int {
        HerdrCoreEnvironmentCheck.names.firstIndex(of: name)
            ?? HerdrCoreEnvironmentCheck.names.firstIndex(of: "CLAUDECODE") ?? 0
    }

    private static func breaks(_ name: String) -> String {
        switch name {
        case "CLAUDE_CODE_CHILD_SESSION":
            String(localized: "Set to 1, Claude Code keeps no session record and saves no conversation, so Chat has nothing to show.")
        case "CLAUDE_CODE_SKIP_PROMPT_HISTORY":
            String(localized: "Claude Code saves no conversation, so Chat has nothing to show.")
        case "CLAUDECODE":
            String(localized: "Programs here read as started from inside Claude Code, which can change what they report and record.")
        case "TMUX":
            String(localized: "Grok Build turns its status off inside Tmux, so its Agents read Unknown.")
        case "STY":
            String(localized: "Grok Build turns its status off inside GNU Screen, so its Agents read Unknown.")
        case "ZELLIJ":
            String(localized: "Grok Build turns its status off inside Zellij, so its Agents read Unknown.")
        case "CURSOR_TRACE_ID":
            String(localized: "Claude Code reads Terminals here as Cursor's, which can change what it reports.")
        case "VSCODE_GIT_ASKPASS_MAIN":
            String(localized: "Claude Code reads Terminals here as a code editor's, which can change what it reports.")
        case "CODEX_THREAD_ID":
            String(localized: "Programs here read as started from a Codex thread, which can change what they report and record.")
        case "OMPCODE":
            String(localized: "Programs here read as started from inside Oh My Pi, which can change what they report and record.")
        case "PI_PROGRAM_STATUS":
            String(localized: "Set to 0, it turns Pi's status off, so its Agents read Unknown.")
        case "HERDR_PANE_ID":
            String(localized: "Herdr's agent hooks report to the pane this names, not to the Terminal they run in.")
        default:
            String(localized: "Terminals here inherit it, so a program that reads Herdr's variables may act as if it runs inside Herdr.")
        }
    }
}

