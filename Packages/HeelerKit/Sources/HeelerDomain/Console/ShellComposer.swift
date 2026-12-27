import Foundation
import Observation
import HeelerCore

package enum ShellInputMode: String, Sendable, CaseIterable {
    case raw
    case composer

    package static let defaultsKey = "shell-terminal.input-mode"

    package var other: ShellInputMode {
        switch self {
        case .raw: .composer
        case .composer: .raw
        }
    }
}

@MainActor
@Observable
package final class ShellComposerDraft {
    package private(set) var text = ""
    package private(set) var selection = NSRange(location: 0, length: 0)

    package init() {}

    package func applyEditorDraft(_ text: String, selection: NSRange) {
        if self.text != text { self.text = text }
        if self.selection != selection { self.selection = selection }
    }

    package func clear() {
        text = ""
        selection = NSRange(location: 0, length: 0)
    }
}

package enum ShellLineRefusal: Equatable, Sendable {
    case notReady
    case empty
    case unsafeText
    case multilineWithoutBracketedPaste
    case notDelivered
}

extension ShellLineRefusal {
    package var message: String? {
        switch self {
        case .empty:
            nil
        case .notReady:
            String(localized: "The terminal is not connected, so nothing was sent. Your text is still here.")
        case .unsafeText:
            String(localized: "The text has control characters that a terminal would run as commands. Remove them to send it.")
        case .multilineWithoutBracketedPaste:
            String(localized: "This program does not take pasted text, so several lines would run one after another. Put it on one line, or use direct input.")
        case .notDelivered:
            String(localized: "The terminal did not take the line. Your text is still here.")
        }
    }
}

package enum ShellLineSendResult: Equatable, Sendable {
    case sent
    case refused(ShellLineRefusal)

    package var wasSent: Bool { self == .sent }
}

package struct ShellComposerPresentation: Equatable, Sendable {
    package let isLockedForPassword: Bool
    package let takesInput: Bool
    package let hasDraft: Bool
    package let returnIsPending: Bool

    package init(
        passwordPromptIsOffered: Bool, takesInput: Bool, draft: String,
        returnIsPending: Bool = false
    ) {
        isLockedForPassword = passwordPromptIsOffered
        self.takesInput = takesInput
        hasDraft = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        self.returnIsPending = returnIsPending
    }

    package var acceptsTyping: Bool { !isLockedForPassword }

    package var canSend: Bool {
        !isLockedForPassword && takesInput && (hasDraft || returnIsPending)
    }
}

extension ShellTerminalStore {
    @discardableResult
    package func sendLine(_ line: String) -> ShellLineSendResult {
        guard takesInput else { return .refused(.notReady) }
        let text = Self.trimmingTrailingLineBreaks(TerminalTextSafety.normalizingNewlines(line))
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .refused(.empty)
        }
        guard TerminalTextSafety.containsOnlySafeScalars(text) else { return .refused(.unsafeText) }
        let modes = terminal.modes
        let isMultiline = TerminalTextSafety.isMultiline(text)
        if isMultiline, !modes.usesBracketedPaste {
            return .refused(.multilineWithoutBracketedPaste)
        }
        guard input.insertSnippet(text, bracketedPaste: modes.usesBracketedPaste) else {
            return .refused(.notDelivered)
        }
        let returnKey = TerminalKeyEncoder.encode("enter", modes: modes) ?? Data([0x0D])
        input.send(returnKey)
        return .sent
    }

    @discardableResult
    package func sendComposerDraft() -> ShellLineSendResult {
        let result = sendLine(composerDraft.text)
        if result.wasSent { composerDraft.clear() }
        return result
    }

    private static func trimmingTrailingLineBreaks(_ text: String) -> String {
        var scalars = text.unicodeScalars
        while scalars.last == "\n" { scalars.removeLast() }
        return String(scalars)
    }
}
