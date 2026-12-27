import Foundation
import HeelerCore

package enum ClaudeAnswerHooks: CommandHookSettings {
    package static let addEditID = "claude-code.answers"
    package static let removeEditID = "claude-code.answers.remove"
    package static let marker = "/.heeler/claude-answers/hook.sh"

    package static let entries: [CommandHookEntry] = [
        Entry(event: "PermissionRequest", matcher: nil, timeout: 86_400),
        Entry(event: "PostToolUse", matcher: nil),
        Entry(event: "PostToolUseFailure", matcher: nil),
        Entry(event: "Stop", matcher: nil),
    ]

    package struct ScriptMissing: Error { package init() {} }

    package static func scriptPath(home: String) -> String {
        RemoteFilePath.join(home, ClaudeAnswer.folder, "hook.sh")
    }

    package static var mixedFormReason: String { ClaudeCodeHooks.mixedFormReason }
    package static func command(script: String) -> String { ClaudeCodeHooks.command(script: script) }

    package static func addition(root: String, script: String) -> HarnessConfigEdit {
        HarnessConfigEdit(
            id: addEditID, harness: ClaudeCodeHooks.harness, path: ClaudeCodeHooks.settingsPath(root: root),
            transform: adding(script: script))
    }

    package static func removal(root: String) -> HarnessConfigEdit {
        HarnessConfigEdit(
            id: removeEditID, harness: ClaudeCodeHooks.harness, path: ClaudeCodeHooks.settingsPath(root: root),
            transform: removing)
    }
}
