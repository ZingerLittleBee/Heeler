import Foundation
import HeelerCore

package enum OmpRequest {
    private static let otherLabel = "Other (type your own)"

    private struct Marker: Decodable {
        let v: Int?
        let toolCallId: String?
        let kind: String?
        let tooLarge: Bool?
        let html: String?
    }

    package static func card(from open: AgentRequest.Open) -> AgentRequest.Built? {
        guard let marker = try? JSONDecoder().decode(Marker.self, from: open.input),
            marker.v == 1, marker.kind == "form", marker.tooLarge != true,
            let callID = marker.toolCallId, !callID.isEmpty,
            let html = marker.html, !html.isEmpty
        else { return nil }
        let questions = PiTranscriptReducer.formQuestions(in: html)
        guard let first = questions.first, answerable(questions) else { return nil }
        let request = ChatPendingRequest(
            entryID: ChatEntryID("\(AgentRequest.entryPrefix)\(open.name)"), callID: callID, kind: .question,
            toolName: "ask", summary: first.text, questions: questions)
        return AgentRequest.Built(name: open.name, dialog: dialog(for: first, callID: callID, of: questions), request: request)
    }

    private static func answerable(_ questions: [ChatQuestion]) -> Bool {
        guard Set(questions.compactMap(\.id)).count == questions.count else { return false }
        let supported = questions.allSatisfy { question in
            switch question.fieldKind {
            case .radio, .checkbox, .select, .selectMultiple: !question.options.isEmpty
            case .text: true
            case .boolDeck, nil: false
            }
        }
        guard supported, !questions.contains(where: { $0.text.isEmpty }) else { return false }
        guard questions.count == 1, let only = questions.first else { return true }
        return !only.isMultiSelect && only.fieldKind != .checkbox && only.fieldKind != .selectMultiple
    }

    private static func dialog(for first: ChatQuestion, callID: String, of questions: [ChatQuestion]) -> BlockedDialog {
        var options: [DialogOption]
        if first.fieldKind == .text {
            options = [
                DialogOption(
                    ordinal: 1, number: nil, label: first.text, role: .otherText, input: .placeholder(first.text))
            ]
        } else {
            options = first.options.enumerated().map { index, option in
                DialogOption(
                    ordinal: index + 1, number: index + 1, label: option.label, detail: option.detail, role: .answer,
                    isFocused: index == 0, isChecked: first.isMultiSelect ? false : nil)
            }
            if first.fieldKind == .radio, first.options.count >= 2 {
                options.append(
                    DialogOption(
                        ordinal: options.count + 1, number: options.count + 1, label: otherLabel, role: .otherText,
                        input: .placeholder(otherLabel)))
            }
        }
        var subject = DialogSubject(question: first.text)
        subject.questionHeaders = questions.map { $0.header ?? "" }
        return BlockedDialog(
            kind: .ompQuestion, title: first.text, sourceSuffix: nil, positionLabel: nil, body: [first.text],
            progress: nil, options: options, rows: 0..<0,
            fingerprint: DialogFingerprint(
                program: .omp, kind: .ompQuestion, title: first.text, sourceSuffix: callID, body: [first.text],
                progress: nil, options: options),
            focus: DialogFocusState(focusedOrdinal: 1), subject: subject)
    }

    package static let dialect = AgentRequest.Dialect(
        program: .omp, listOpenScript: PiRequest.listOpenScript, listScript: { PiRequest.listScript(processIDs: $0) },
        isOff: { PiRequest.isOff(stdout: $0) }, openProcessIDs: { PiRequest.openProcessIDs(stdout: $0) },
        waiting: { PiRequest.waiting(stdout: $0) }, card: { card(from: $0) })
}
