import Foundation
import HeelerCore

package enum ClaudeRequestCard {
    package struct Built: Equatable, Sendable {
        package let name: String
        package let dialog: BlockedDialog
        package let request: ChatPendingRequest
        package let isSubagent: Bool

        package init(
            name: String, dialog: BlockedDialog, request: ChatPendingRequest, isSubagent: Bool = false
        ) {
            self.name = name
            self.dialog = dialog
            self.request = request
            self.isSubagent = isSubagent
        }
    }

    package static func first(in waiting: [ClaudeAnswer.Waiting], preferring name: String? = nil) -> Built? {
        if let name, let kept = waiting.first(where: { $0.name == name }), let built = built(from: kept) { return built }
        return waiting.lazy.compactMap(built).first
    }

    package static let entryPrefix = "request:"

    package static func name(of request: ChatPendingRequest) -> String? {
        let raw = request.entryID.rawValue
        return raw.hasPrefix(entryPrefix) ? String(raw.dropFirst(entryPrefix.count)) : nil
    }

    package static func built(from waiting: ClaudeAnswer.Waiting) -> Built? {
        guard let permission = ClaudePermissionRequest(data: waiting.input) else { return nil }
        let use = permission.toolUse
        let summary = ClaudeToolSummary(use)
        let request = ChatPendingRequest(
            entryID: ChatEntryID("\(entryPrefix)\(waiting.name)"), callID: use.id.isEmpty ? nil : use.id,
            kind: summary.kind, toolName: use.name,
            summary: ClaudeToolSummary.pendingSummary(use), detail: ClaudeToolSummary.pendingDetail(use),
            questions: use.input.questions,
            planFilePath: use.name == "ExitPlanMode" ? use.input.planFilePath : nil)
        let dialog: BlockedDialog? =
            switch use.name {
            case "AskUserQuestion": question(use.input.questions)
            case "Bash": use.input.command.flatMap { $0.isEmpty ? nil : bash(command: $0, description: use.input.description) }
            case "ExitPlanMode": use.input.plan.flatMap { $0.isEmpty ? nil : plan() }
            default: nil
            }
        return dialog.map {
            Built(name: waiting.name, dialog: $0, request: request, isSubagent: permission.isSubagent)
        }
    }

    private static func question(_ questions: [ChatQuestion]) -> BlockedDialog? {
        guard let first = questions.first, !first.text.isEmpty, questions.allSatisfy({ !$0.options.isEmpty }),
            !questions.contains(where: \.hasPreviews)
        else { return nil }
        let isMultiSelect = first.isMultiSelect
        var options = first.options.enumerated().map { index, option in
            DialogOption(
                ordinal: index + 1, number: index + 1, label: option.label, detail: option.detail, role: .answer,
                isFocused: index == 0, isChecked: isMultiSelect ? false : nil)
        }
        let typed = "Type something else"
        options.append(
            DialogOption(
                ordinal: options.count + 1, number: options.count + 1, label: typed, role: .otherText,
                isChecked: isMultiSelect ? false : nil, input: .placeholder(typed)))
        if isMultiSelect {
            options.append(
                DialogOption(
                    ordinal: options.count + 1, number: nil,
                    label: questions.count > 1 ? "Next" : "Submit", role: .next))
        }
        let headers = questions.map { $0.header ?? "" }
        let progress = questions.count > 1 ? headers[0] : headers[0].isEmpty ? nil : headers[0]
        var subject = DialogSubject(question: first.text)
        subject.questionHeaders = headers
        return BlockedDialog(
            kind: .claudeQuestion, title: first.text, sourceSuffix: nil, positionLabel: nil, body: [],
            progress: progress, options: options, rows: 0..<0,
            fingerprint: DialogFingerprint(
                program: .claude, kind: .claudeQuestion, title: first.text, sourceSuffix: nil, body: [],
                progress: progress, options: options),
            focus: DialogFocusState(focusedOrdinal: 1), subject: subject)
    }

    private static func bash(command: String, description: String?) -> BlockedDialog {
        let title = "Bash command"
        let options = [
            DialogOption(ordinal: 1, number: 1, label: "Yes", role: .approve, isFocused: true),
            DialogOption(ordinal: 2, number: 2, label: "No", role: .decline),
        ]
        var subject = DialogSubject(command: command, commandRows: [command], commandDescription: description)
        subject.toolName = "Bash"
        return BlockedDialog(
            kind: .claudeBash, title: title, sourceSuffix: nil, positionLabel: nil, body: [], progress: nil,
            options: options, rows: 0..<0,
            fingerprint: DialogFingerprint(
                program: .claude, kind: .claudeBash, title: title, sourceSuffix: nil, body: [command], progress: nil,
                options: options),
            focus: DialogFocusState(focusedOrdinal: 1), subject: subject)
    }

    private static func plan() -> BlockedDialog {
        let title = "Ready to code?"
        let feedback = String(localized: "Tell Claude what to change")
        let options = [
            DialogOption(
                ordinal: 1, number: 1, label: "Yes, auto-accept edits", role: .approveModeSwitch, isFocused: true),
            DialogOption(ordinal: 2, number: 2, label: "Yes, manually approve edits", role: .approve),
            DialogOption(
                ordinal: 3, number: 3, label: feedback, role: .otherText, input: .placeholder(feedback)),
        ]
        return BlockedDialog(
            kind: .claudePlan, title: title, sourceSuffix: nil, positionLabel: nil, body: [], progress: nil,
            options: options, rows: 0..<0,
            fingerprint: DialogFingerprint(
                program: .claude, kind: .claudePlan, title: title, sourceSuffix: nil, body: [], progress: nil,
                options: options),
            focus: DialogFocusState(focusedOrdinal: 1), subject: DialogSubject())
    }
}
