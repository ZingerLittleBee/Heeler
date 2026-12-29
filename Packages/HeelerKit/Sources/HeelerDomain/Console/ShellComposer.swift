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
    package var recipient: SendToTarget?
    package let voice: ComposerVoiceInput
    package private(set) var voiceFocusRequests = 0
    package private(set) var isLockedForPassword = false
    @ObservationIgnored private var isEditorComposing = false
    @ObservationIgnored private var voiceSend: (@MainActor () -> Void)?

    package init(voice: ComposerVoiceInput = ComposerVoiceInput()) {
        self.voice = voice
        voice.onTranscript = { [weak self] in self?.insertVoiceTextIfReady() }
    }

    package func applyEditorDraft(_ text: String, selection: NSRange) {
        if self.text != text { self.text = text }
        if self.selection != selection { self.selection = selection }
    }

    package func clear() {
        text = ""
        selection = NSRange(location: 0, length: 0)
    }

    package func didSend(_ sent: String, to target: SendToTarget) {
        if recipient?.id == target.id { recipient = nil }
        let normalized = TerminalTextSafety.normalizingNewlines(text)
        let written = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        if written == sent {
            clear()
        } else if !sent.isEmpty, text.hasPrefix(sent) {
            let rest = String(text.dropFirst(sent.count))
            applyEditorDraft(rest, selection: NSRange(location: (rest as NSString).length, length: 0))
        } else if !sent.isEmpty {
            let trimmedLeading = normalized.drop(while: { $0.isWhitespace || $0.isNewline })
            if trimmedLeading.hasPrefix(sent) {
                let rest = String(trimmedLeading.dropFirst(sent.count))
                applyEditorDraft(rest, selection: NSRange(location: (rest as NSString).length, length: 0))
            }
        }
    }

    package var recipientForSend: SendToTarget? {
        guard let recipient, !isLockedForPassword, hasMessage else { return nil }
        return recipient
    }

    package var hasMessage: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    package func setPasswordLock(_ locked: Bool) {
        guard isLockedForPassword != locked else { return }
        isLockedForPassword = locked
        if locked {
            voiceSend = nil
            voice.cancel()
        }
    }

    package func setEditorComposing(_ composing: Bool) {
        guard isEditorComposing != composing else { return }
        isEditorComposing = composing
        if !composing { insertVoiceTextIfReady() }
    }

    package func sendVoice(using session: VoiceInputSession, deliver: @escaping @MainActor () -> Void) {
        voiceSend = deliver
        session.stop(voice, sending: true)
    }

    private func insertVoiceTextIfReady() {
        guard !isEditorComposing, let landed = voice.takeDraftText() else { return }
        let deliver = voiceSend
        voiceSend = nil
        guard !isLockedForPassword else { return }
        if !landed.text.isEmpty { insertVoiceText(landed.text) }
        if landed.sends, let deliver {
            deliver()
        } else if voice.streams, !landed.text.isEmpty {
            voiceFocusRequests += 1
        }
    }

    private func insertVoiceText(_ dictated: String) {
        let characters = text as NSString
        let length = characters.length
        let location = selection.location == NSNotFound ? length : min(max(selection.location, 0), length)
        let range = NSRange(location: location, length: min(max(selection.length, 0), length - location))
        let before = range.location > 0
            ? characters.substring(
                with: characters.rangeOfComposedCharacterSequence(at: range.location - 1)).last
            : nil
        let end = NSMaxRange(range)
        let after = end < length
            ? characters.substring(with: characters.rangeOfComposedCharacterSequence(at: end)).first
            : nil
        let fitted = VoiceInputSpacing.fitted(dictated, after: before, before: after)
        let next = characters.replacingCharacters(in: range, with: fitted)
        applyEditorDraft(
            next, selection: NSRange(location: range.location + (fitted as NSString).length, length: 0))
    }
}

package enum ShellLineRefusal: Error, Equatable, Sendable {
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
    package let hasRecipient: Bool
    package let voiceBlocksSend: Bool

    package init(
        passwordPromptIsOffered: Bool, takesInput: Bool, draft: String,
        returnIsPending: Bool = false, hasRecipient: Bool = false, voiceBlocksSend: Bool = false
    ) {
        isLockedForPassword = passwordPromptIsOffered
        self.takesInput = takesInput
        hasDraft = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        self.returnIsPending = returnIsPending
        self.hasRecipient = hasRecipient
        self.voiceBlocksSend = voiceBlocksSend
    }

    package var acceptsTyping: Bool { !isLockedForPassword && !returnIsPending }

    package var sendsToAgent: Bool {
        hasRecipient && hasDraft && !isLockedForPassword && !returnIsPending
    }

    package var canSend: Bool {
        guard !voiceBlocksSend else { return false }
        return sendsToAgent || (!isLockedForPassword && takesInput && (hasDraft || returnIsPending))
    }

    package var offersSendTo: Bool { !isLockedForPassword && !returnIsPending }
    package var offersVoice: Bool { !isLockedForPassword && !returnIsPending }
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
        let needsBracketedPaste = TerminalTextSafety.requiresBracketedPaste(text)
        if needsBracketedPaste, !modes.usesBracketedPaste {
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

    package static func agentMessage(from draft: String, isLockedForPassword: Bool) -> Result<String, ShellLineRefusal> {
        guard !isLockedForPassword else { return .failure(.empty) }
        let text = TerminalTextSafety.normalizingNewlines(draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(.empty) }
        guard TerminalTextSafety.containsOnlySafeScalars(text) else { return .failure(.unsafeText) }
        return .success(text)
    }

    private static func trimmingTrailingLineBreaks(_ text: String) -> String {
        var scalars = text.unicodeScalars
        while scalars.last == "\n" { scalars.removeLast() }
        return String(scalars)
    }
}
