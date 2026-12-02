import Foundation

struct AgentRestart: Equatable, Sendable {
    let program: ResumableProgram
    let sessionID: String
    var accountVariable: String?
    var accountDirectory: String?

    var arguments: [String] { program.arguments(resuming: sessionID) }

    var environment: [String: String] {
        guard let accountVariable, let accountDirectory else { return [:] }
        return [accountVariable: accountDirectory]
    }

    var shownCommand: String {
        ([program.agentKind.executable] + arguments).joined(separator: " ")
    }

    var typedLine: String {
        let assignments = environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        let prefix = assignments.isEmpty ? [] : ["env"] + assignments
        let flags = program == .codex ? ["--no-daemon"] : []
        return (prefix + [program.agentKind.executable] + flags + arguments).map(HerdrCommandLine.word)
            .joined(separator: " ")
    }

    func launchRequest(name: String) -> AgentLaunchRequest {
        AgentLaunchRequest(
            kind: program.agentKind.rawValue, name: name, arguments: arguments, environment: environment)
    }

    static let shellNotReady = String(
        localized: "The terminal isn't at its shell prompt anymore, so Heeler typed nothing. Open Terminal to see what's running.")
}
