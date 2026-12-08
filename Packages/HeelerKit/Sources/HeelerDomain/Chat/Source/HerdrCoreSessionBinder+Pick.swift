import Foundation
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore
import HeelerTransport

extension HerdrCoreSessionHint {
    /// The label a confirmed candidate writes, for the process it was confirmed on.
    /// `file` is the session's file when the program's reference is its file.
    package static func pickLabelValue(session: String, file: String?, pid: Int, start: String) -> String? {
        var fields: [String: JSONValue] = [
            "session": .string(session), "pid": .number(Double(pid)), "start": .string(start),
        ]
        if let file { fields["file"] = .string(file) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(JSONValue.object(fields)) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// A pick is the user's word on which conversation an Agent is in, stored as the
/// Terminal's `heeler.chat` label (ADR 0034). It stands only while the Host shows
/// nothing better for that very process: the label counts when its pid and process
/// start match the resolved agent and the check found no exact evidence, and it is
/// removed when anything says it no longer holds.
extension HerdrCoreSessionBinder {
    package func applyingPick(
        to evidence: ChatSessionEvidence, record: HerdrCoreTerminalRecord, tree: HerdrCoreTerminalProcesses
    ) async -> ChatSessionEvidence {
        let labels = await currentLabels() ?? record.labels
        guard let value = labels[HerdrCoreSessionHint.pickLabel] else { return evidence }
        func dropped() async -> ChatSessionEvidence {
            if !Self.leavesLabels { try? await clearLabels([HerdrCoreSessionHint.pickLabel: value]) }
            return evidence
        }
        guard let hint = HerdrCoreSessionHint(label: value), await !isDroppedPick(value) else {
            return await dropped()
        }
        switch tree.facts[String(hint.pid)]?.start {
        case .value(hint.start)?: break
        case .value?: return await dropped()
        case .unavailable?: return unconfirmed(evidence)
        case nil:
            // Past the walk's cap a process it did not list may still be under the foreground.
            guard tree.walkAnswered else { return unconfirmed(evidence) }
            return await dropped()
        }
        guard let agent = agentProcess(in: tree) else {
            // Its process is still there, and which one is the Agent cannot be said.
            return unconfirmed(evidence)
        }
        guard agent == String(hint.pid), let process = tree.facts[agent] else { return await dropped() }
        // A session label from this very process, naming another conversation, is the
        // program saying it moved. One naming the pick's own says nothing of the kind,
        // where a macOS Host that does not bind this program leaves it standing (ADR 0034).
        if let session = labels[HerdrCoreSessionHint.sessionLabel].flatMap(HerdrCoreSessionHint.init(label:)),
            session.pid == hint.pid, session.start == hint.start, session.session != hint.session
        {
            return await dropped()
        }
        // An agy that reads as having no conversation yet may have let go of one it
        // was on, as a second agy does on Linux after about 30 s: the pick says the
        // user saw it there (ADR 0034).
        guard evidence == cannotTell || evidence.leavesItToAPick || evidence == .unavailable(.noConversationYet(program))
        else { return await dropped() }
        guard let conversation = pickedConversation(hint) else { return await dropped() }
        let root = transcriptRoot(of: process)
        guard root != nil || program == .opencode else { return unconfirmed(evidence) }
        return .picked(sessionID: conversation, transcriptRoot: root)
    }

    /// What a check says with no processes to read: a pick label still there stands
    /// until a check can hold it against them, and so does a Pi's launch hint, which
    /// the send guard watches as it does a pick. On Windows the read's failure has its
    /// own reason, since the fix the usual one offers there would not help.
    package func evidenceWithoutProcesses(in record: HerdrCoreTerminalRecord) async -> ChatSessionEvidence {
        // A Rex terminal's read also finds nothing when its foreground moved
        // on, which says nothing of elevation or PowerShell.
        let evidence =
            isOnWindows && processScope == .herdrCore
            ? .unavailable(.cannotReadProcessesOnWindows(program)) : cannotTell
        let labels = await currentLabels() ?? record.labels
        if let value = labels[HerdrCoreSessionHint.pickLabel], await !isDroppedPick(value) {
            return unconfirmed(evidence)
        }
        return await launchHintStands(in: record) ? unconfirmed(evidence) : evidence
    }

    /// A pick that stands unconfirmed says a conversation was seen, so it never
    /// reads as none yet.
    private func unconfirmed(_ evidence: ChatSessionEvidence) -> ChatSessionEvidence {
        guard case .unavailable(let reason) = evidence else { return evidence }
        return .pickUnconfirmed(reason == .noConversationYet(program) ? cannotTellReason : reason)
    }

    /// The id or file the label names, in the form this program's Chat reads it.
    private func pickedConversation(_ hint: HerdrCoreSessionHint) -> String? {
        switch program {
        case .claude, .codex, .agy: ConversationReference.canonicalUUID(hint.session)
        case .grok: ConversationReference.lowercaseUUID(hint.session)
        case .droid, .devin, .amp: nil
        case .opencode: OpenCodeSessionID(hint.session)?.rawValue
        case .pi, .omp: hint.piSession(onWindows: isOnWindows)
        }
    }
}
