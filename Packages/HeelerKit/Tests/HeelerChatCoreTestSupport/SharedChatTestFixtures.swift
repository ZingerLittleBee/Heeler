import Foundation
import Testing
import HeelerCore
import HeelerChatCore
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif

extension ChatTranscriptCache {
    package func saveAgentDirectory(_ agents: [ChatCachedAgent], for host: HeelerCore.Host) async {
        await saveAgentDirectory(ChatAgentDirectory.Contents(agents: agents), for: host)
    }
}

package enum WindowsPowerShellTestSupport {
    package static func decoded(_ command: String) throws -> String {
        let prefix = "powershell.exe -NoLogo -NoProfile -NonInteractive -EncodedCommand "
        #expect(command.utf8.count <= PowerShellCommand.windowsCommandLimit)
        #expect(command.hasPrefix(prefix))
        let bytes = try #require(Data(base64Encoded: String(command.dropFirst(prefix.count))))
        return try #require(String(data: bytes, encoding: .utf16LittleEndian))
    }
}

package enum RexTerminalQueryAnswerFixtures {
    package static let labAnswers = [
        "\u{1B}[?62;22c",
        "\u{1B}[>1;0;0c",
        "\u{1B}[2;1R",
        "\u{1B}[0n",
        "\u{1B}P>|lab 1.0\u{1B}\\",
        "\u{1B}]4;1;rgb:cccc/6666/6666\u{1B}\\",
        "\u{1B}[?2004;2$y",
        "\u{1B}[?0u",
    ]

    package static let otherAnswers = [
        "\u{1B}[?62;22;52c",
        "\u{1B}[>1;10;0c",
        "\u{1B}P!|00000000\u{1B}\\",
        "\u{1B}[24;80R",
        "\u{1B}[?24;80;1R",
        "\u{1B}[4;2$y",
        "\u{1B}[?997;1n",
        "\u{1B}[8;24;80t",
        "\u{1B}[4;480;640t",
        "\u{1B}[6;20;10t",
        "\u{1B}[48;24;80;432;720t",
        "\u{1B}[2;1;1;112;112;1;0x",
        "\u{1B}[?5u",
        "\u{1B}]10;rgb:ffff/ffff/ffff\u{1B}\\",
        "\u{1B}]11;rgb:1010/1010/1010\u{1B}\\",
        "\u{1B}]12;rgb:ffff/ffff/ffff\u{07}",
        "\u{1B}]4;1;rgb:aaaa/2020/2020\u{07}",
        "\u{1B}]52;c;aGk=\u{1B}\\",
        "\u{1B}P>|ghostty 1.2\u{1B}\\",
        "\u{1B}P1$r0m\u{1B}\\",
        "\u{1B}P1+r544e=787465726d\u{1B}\\",
        "\u{1B}_Gi=1;OK\u{1B}\\",
    ]
}

package enum ClaudeDialogRows {
    package static func screen(
        title: String, body: [String] = [], options: [String], focused: Int = 1, firstNumber: Int = 1,
        footer: String = "Esc to cancel · Tab to amend", width: Int = 60
    ) -> ANSIScreen {
        var rows = [
            SGR.reset + SGR.claudeAccent + String(repeating: "─", count: width) + SGR.reset,
            SGR.reset + " " + SGR.bold + SGR.claudeAccent + title + SGR.reset,
        ]
        rows += body.map { " " + $0 }
        rows.append(" Do you want to proceed?")
        for (index, label) in options.enumerated() {
            let number = "\(firstNumber + index). "
            if index + 1 == focused {
                rows.append(
                    SGR.reset + " " + SGR.claudeAccent + "❯ " + SGR.claudeInactive + number + SGR.claudeAccent + label
                        + SGR.reset)
            } else {
                rows.append(SGR.reset + "   " + SGR.claudeInactive + number + SGR.reset + label)
            }
        }
        rows += ["", SGR.reset + " " + SGR.claudeInactive + footer + SGR.reset]
        return ScreenFixture.synthetic(rows)
    }

    package static func quotedBashScreen(
        countdown: String, focused: Int = 1, feedbackOrdinal: Int? = nil, feedbackText: String? = nil
    ) -> ANSIScreen {
        let width = 58
        let bar = SGR.reset + " " + SGR.dim + "│" + SGR.reset + " "
        let dashed = SGR.reset + SGR.fg(80, 80, 80) + String(repeating: "╌", count: width) + SGR.reset
        let warning = SGR.fg(229, 192, 123)
        let banner = "⚠ Claude Code will automatically block this request in \(countdown), to avoid holding up an unattended session"
        var bannerLines: [String] = []
        for word in banner.split(separator: " ") {
            if let last = bannerLines.last, last.count + 1 + word.count <= width - 2 {
                bannerLines[bannerLines.count - 1] = "\(last) \(word)"
            } else {
                bannerLines.append(String(word))
            }
        }
        var rows = [
            SGR.reset + SGR.claudeAccent + String(repeating: "─", count: width) + SGR.reset,
            SGR.reset + " " + SGR.bold + SGR.claudeAccent + "Bash command" + SGR.reset,
            bar + SGR.claudeInactive + "Run the workflow self-test and exercise the" + SGR.reset,
            bar + SGR.claudeInactive + "build-finished gate on sample phase files" + SGR.reset,
            dashed,
            bar + "cd /Users/developer/worktree/Heeler/704 &&",
            bar + "make test-ci-diagnostic-controls 2>&1 | tail -6; echo",
            bar + "\"make status=$?\"; T=$(mktemp -d /private/tmp/claude-501",
            bar + "/-Users-developer-Documents-Heeler/89ec3b9a-6cd9-457b-8",
            bar + "13e-7916029e55da/scratchpad/gate.XXXX); rm -rf $T",
            dashed,
            " This shell -c script runs rm and could not be checked",
        ]
        rows += bannerLines.map { " " + warning + $0 + SGR.reset }
        rows += [
            "",
            " Do you want to proceed?",
        ]
        for (index, label) in ["Yes", "No"].enumerated() {
            let ordinal = index + 1
            let number = "\(ordinal). "
            if ordinal == focused, feedbackOrdinal == ordinal {
                let placeholder = ordinal == 1 ? "and tell Claude what to do next" : "and tell Claude what to do differently"
                let field: String
                if let feedbackText {
                    field = feedbackText + SGR.reverse + " " + SGR.reset
                } else {
                    field = SGR.reverse + String(placeholder.prefix(1)) + SGR.reset + SGR.dim + String(placeholder.dropFirst()) + SGR.reset
                }
                rows.append(
                    SGR.reset + " " + SGR.claudeAccent + "❯ " + SGR.claudeInactive + number + SGR.claudeAccent
                        + "\(label), " + SGR.reset + field)
            } else if ordinal == focused {
                rows.append(
                    SGR.reset + " " + SGR.claudeAccent + "❯ " + SGR.claudeInactive + number + SGR.claudeAccent + label
                        + SGR.reset)
            } else {
                rows.append(SGR.reset + "   " + SGR.claudeInactive + number + SGR.reset + label)
            }
        }
        rows += ["", SGR.reset + " " + SGR.claudeInactive + "Esc to cancel · Tab to amend" + SGR.reset]
        return ScreenFixture.synthetic(rows)
    }
}
