import Foundation
import HeelerCore
import HeelerExtensionCore

package enum AgyRequestCard {
    package static func built(from open: AgentRequest.Open) -> AgentRequest.Built? {
        guard let line = AgyRequestRead.line(of: open), !line.isCut, !line.mark.isEmpty else { return nil }
        let id = ChatEntryID("\(AgentRequest.entryPrefix)\(open.name)")
        let agyTarget = AgyAnswer.Target(
            cascade: line.cascade, trajectory: line.trajectory, step: line.step, mark: line.mark)
        switch (line.kind, line.action) {
        case ("permission", "command") where !line.target.isEmpty:
            let shown = AgyMemberApproval.shown(line.target)
            let dialog = permission(
                .agyCommand, title: "Run this command?", body: [shown], command: shown, path: nil,
                rawTarget: line.target)
            let request = ChatPendingRequest(
                entryID: id, callID: nil, kind: .command, toolName: tool(line, "run_command"), summary: shown)
            return AgentRequest.Built(name: open.name, dialog: dialog, request: request, agyTarget: agyTarget)
        case ("permission", "write_file") where !line.target.isEmpty:
            return file(line, id: id, name: open.name, agyTarget: agyTarget)
        case ("question", _):
            return question(line, id: id, name: open.name, agyTarget: agyTarget)
        default:
            return nil
        }
    }

    private static func tool(_ line: AgyRequestRead.Line, _ fallback: String) -> String {
        line.tool.isEmpty ? fallback : line.tool
    }

    private static func file(
        _ line: AgyRequestRead.Line, id: ChatEntryID, name: String, agyTarget: AgyAnswer.Target
    ) -> AgentRequest.Built? {
        let call = AgyToolCall(
            entryID: ChatEntryID("agy-request"), call: AgyStep.Call(name: line.tool, args: line.arguments))
        guard !line.argumentsAreCut, let changes = call.fileChanges(isDone: false) else { return nil }
        let rows = BlockedRequestMatch.agyChangeRows(changes)
        guard !rows.isEmpty else { return nil }
        let shownPath = AgyMemberApproval.shown(line.target)
        let shownRows = rows.map(AgyMemberApproval.shown)
        let edits = AgyToolCall.editTools.contains(line.tool) || line.exists == true
        let kind: BlockedDialogKind = edits ? .agyFileEdit : .agyFileCreate
        let dialog = permission(
            kind, title: edits ? "Accept this file edit?" : "Allow creation of this file?",
            body: [shownPath] + shownRows, command: nil, path: shownPath, rawTarget: line.target)
        let request = ChatPendingRequest(
            entryID: id, callID: nil, kind: edits ? .fileEdit : .fileWrite, toolName: tool(line, "write_file"),
            summary: shownPath, fileChanges: changes)
        return AgentRequest.Built(name: name, dialog: dialog, request: request, agyTarget: agyTarget)
    }

    private static func permission(
        _ kind: BlockedDialogKind, title: String, body: [String], command: String?, path: String?,
        rawTarget: String?
    ) -> BlockedDialog {
        let options = [
            DialogOption(ordinal: 1, number: 1, label: "Yes", role: .approve, isFocused: true),
            DialogOption(
                ordinal: 2, number: 2, label: "No", detail: String(localized: "Ends the turn"), role: .decline),
        ]
        var subject = DialogSubject()
        subject.command = command
        subject.filePath = path
        subject.rawTarget = rawTarget
        return make(kind, title: title, body: body, progress: nil, options: options, subject: subject)
    }

    private static func question(
        _ line: AgyRequestRead.Line, id: ChatEntryID, name: String, agyTarget: AgyAnswer.Target
    ) -> AgentRequest.Built? {
        guard let asked = line.questions, let first = asked.first, !first.question.isEmpty,
            asked.allSatisfy({ !$0.question.isEmpty && !$0.options.isEmpty })
        else { return nil }
        let recommended = "(Recommended) "
        var options: [DialogOption] = []
        for (index, label) in first.options.enumerated() {
            let isRecommended = label.hasPrefix(recommended)
            options.append(
                DialogOption(
                    ordinal: index + 1, number: index + 1, label: isRecommended ? String(label.dropFirst(recommended.count)) : label,
                    detail: isRecommended
                        ? String(localized: "Recommended", comment: "Under the answer the agent recommends on a question card")
                        : nil,
                    role: .answer, isFocused: index == 0, isChecked: first.multi ? false : nil))
        }
        let writeIn = "Write-in..."
        options.append(
            DialogOption(
                ordinal: options.count + 1, number: options.count + 1, label: writeIn, role: .otherText,
                input: .placeholder(writeIn)))
        var subject = DialogSubject()
        subject.question = first.question
        let dialog = make(
            .agyQuestion, title: first.question, body: [first.question], progress: "Question 1/\(asked.count)",
            options: options, subject: subject)
        let questions = asked.map { question -> ChatQuestion in
            var recommendedIndex: Int?
            let options = question.options.enumerated().map { index, label -> ChatQuestion.Option in
                guard label.hasPrefix(recommended) else { return ChatQuestion.Option(label: label) }
                recommendedIndex = recommendedIndex ?? index
                return ChatQuestion.Option(label: String(label.dropFirst(recommended.count)))
            }
            return ChatQuestion(
                text: question.question, options: options, isMultiSelect: question.multi, recommendedIndex: recommendedIndex)
        }
        let request = ChatPendingRequest(
            entryID: id, callID: nil, kind: .question, toolName: tool(line, "ask_question"),
            summary: first.question, questions: questions)
        return AgentRequest.Built(name: name, dialog: dialog, request: request, agyTarget: agyTarget)
    }

    private static func make(
        _ kind: BlockedDialogKind, title: String, body: [String], progress: String?, options: [DialogOption],
        subject: DialogSubject
    ) -> BlockedDialog {
        BlockedDialog(
            kind: kind, title: title, sourceSuffix: nil, positionLabel: nil, body: body, progress: progress,
            options: options, rows: 0..<0,
            fingerprint: DialogFingerprint(
                program: .agy, kind: kind, title: title, sourceSuffix: nil, body: body, progress: progress,
                options: options),
            focus: DialogFocusState(focusedOrdinal: 1), subject: subject)
    }
}
