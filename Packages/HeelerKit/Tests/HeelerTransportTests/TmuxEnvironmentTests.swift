import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
@testable import HeelerTransport
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport

/// Names from tmux `show-environment -s` after the Host strips values
/// (ADR 0045). Each line crossing SSH is `NAME` or `-NAME` for a session
/// removal; any line carrying `=` or a non-POSIX name is ignored.
@Suite("tmux environment names", .timeLimit(.minutes(1)))
struct TmuxEnvironmentTests {
    @Test func showEnvironmentReadsFilteredNamesAndRejectsUnfilteredAssignments() {
        let stdout = Data(
            """
            CLAUDECODE
            CLAUDE_CONFIG_DIR
            PATH
            -HEELER_REMOVED
            not a variable
            =has-no-name
            LEAKED_WITH_EQUALS=secret-value
            %hidden
            HERDR_SESSION
            CODEX_HOME
            1BAD
            -not a name

            """.utf8)

        let scope = TmuxEnvironment.parse(stdout)

        #expect(scope.assigned == ["CLAUDECODE", "CLAUDE_CONFIG_DIR", "PATH", "HERDR_SESSION", "CODEX_HOME"])
        #expect(scope.removed == ["HEELER_REMOVED"])
        let kept = scope.assigned.union(scope.removed).sorted().joined(separator: "\n")
        #expect(!kept.contains("secret"))
        #expect(!kept.contains("LEAKED_WITH_EQUALS"))
    }

    @Test func aSessionInheritsGlobalNamesExceptOnesItRemoved() {
        let global = TmuxEnvironment.parse(
            Data(
                """
                CLAUDECODE
                CLAUDE_CONFIG_DIR
                PATH
                TMUX
                """.utf8))
        let session = TmuxEnvironment.parse(
            Data(
                """
                CODEX_HOME
                -CLAUDE_CONFIG_DIR
                TMUX
                """.utf8))

        #expect(
            TmuxEnvironment.inherited(global: global, session: session)
                == ["CLAUDECODE", "PATH", "CODEX_HOME", "TMUX"])
    }

    @Test func leakedNamesAreTheCoreCheckAndTheHerdrPrefix() {
        let names: Set<String> = [
            "CLAUDECODE", "TMUX", "HERDR_SESSION", "PATH", "CODEX_THREAD_ID", "HOME",
        ]
        #expect(TmuxEnvironment.leaked(in: names) == ["CLAUDECODE", "TMUX", "HERDR_SESSION", "CODEX_THREAD_ID"])
    }

    @Test func aHostNoticeKeepsAGlobalLeakAndASessionsOwn() {
        let global = TmuxEnvironment.parse(
            Data(
                """
                CLAUDECODE
                CLAUDE_CONFIG_DIR
                XDG_CONFIG_HOME
                PATH
                """.utf8))
        let removed = TmuxEnvironment.parse(
            Data(
                """
                CODEX_THREAD_ID
                CODEX_HOME
                -CLAUDE_CONFIG_DIR
                -CLAUDECODE
                """.utf8))
        let plain = TmuxEnvironment.Scope(assigned: [], removed: [])

        let reading = TmuxEnvironment.reading(global: global, sessions: ["$0": removed, "$2": plain])

        #expect(reading == ["CLAUDECODE", "CODEX_THREAD_ID"])
    }
}
