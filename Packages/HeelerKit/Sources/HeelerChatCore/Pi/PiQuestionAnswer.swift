import Foundation
import HeelerCore

package enum PiQuestionAnswer {
    package static let toolName = "ask_user_question"

    package enum Outcome: Equatable, Sendable {
        case delivered
        case absent
        case refused(code: String, reason: String?)
        case unknown
    }

    package static func dialog(for request: ChatPendingRequest) -> BlockedDialog? {
        guard request.toolName == toolName, request.callID != nil, !request.questions.isEmpty,
            request.questions.allSatisfy({ !$0.options.isEmpty })
        else { return nil }
        let first = request.questions[0]
        let options = first.options.enumerated().map { index, option in
            DialogOption(
                ordinal: index + 1, number: index + 1, label: option.label, detail: option.detail, role: .answer,
                isChecked: first.isMultiSelect ? false : nil)
        }
        let body = request.questions.map(\.text)
        let title = first.text
        return BlockedDialog(
            kind: .piQuestion, title: title, sourceSuffix: nil, positionLabel: nil, body: body, progress: nil,
            options: options, rows: 0..<0,
            fingerprint: DialogFingerprint(
                program: .pi, kind: .piQuestion, title: title, sourceSuffix: request.callID, body: body,
                progress: nil, options: options),
            focus: DialogFocusState(), subject: DialogSubject(question: title, questionHeaders: request.questions.map { $0.header ?? "" }))
    }

    package static func payload(for answers: [QuestionFormAnswer]) -> Data? {
        var entries: [[String: Any]] = []
        for (index, answer) in answers.enumerated() {
            switch answer {
            case .option(let option):
                entries.append(["questionIndex": index, "optionIndexes": [option]])
            case .options(let options, let text):
                var entry: [String: Any] = ["questionIndex": index, "optionIndexes": options.sorted()]
                if let text, !text.isEmpty { entry["text"] = text }
                entries.append(entry)
            case .text(let text):
                entries.append(["questionIndex": index, "text": text])
            case .skipped:
                return nil
            }
        }
        return try? JSONSerialization.data(withJSONObject: ["answers": entries], options: [.sortedKeys])
    }

    package static func formPayload(for request: ChatPendingRequest, _ answers: [QuestionFormAnswer]) -> Data? {
        guard !answers.isEmpty, answers.count == request.questions.count else { return nil }
        var data: [String: Any] = [:]
        for (question, answer) in zip(request.questions, answers) {
            guard let name = question.id, data[name] == nil, let kind = question.fieldKind, kind != .boolDeck else { return nil }
            func value(_ index: Int) -> String? {
                question.options.indices.contains(index) ? question.options[index].value : nil
            }
            let takesSeveral = kind == .checkbox || kind == .selectMultiple
            switch answer {
            case .option(let index) where !takesSeveral:
                guard let chosen = value(index) else { return nil }
                data[name] = chosen
            case .options(let indexes, let text) where takesSeveral:
                let chosen = indexes.sorted().compactMap(value)
                guard chosen.count == indexes.count else { return nil }
                data[name] = chosen + (text.map { [$0] } ?? []).filter { !$0.isEmpty }
            case .text(let text) where !takesSeveral && kind != .select:
                data[name] = text
            default:
                return nil
            }
        }
        return try? JSONSerialization.data(withJSONObject: ["data": data], options: [.sortedKeys])
    }

    package static func waitingScript(callID: String) -> Data {
        let script = """
            d="${HEELER_PI_ANSWERS_DIR:-$HOME/.heeler/pi-answers}"
            [ -e "$d/\(stem(for: callID)).open" ] && echo HEELER_PI_OPEN || echo HEELER_PI_ABSENT

            """
        return Data(script.utf8)
    }

    package static func isWaiting(stdout: String) -> Bool {
        stdout.split(separator: "\n").contains("HEELER_PI_OPEN")
    }

    package static func stem(for callID: String) -> String {
        String(String.UnicodeScalarView(callID.unicodeScalars.map { scalar in
            switch scalar.value {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F, 0x2D: scalar
            default: "_"
            }
        }).prefix(120))
    }

    package static func deliveryScript(callID: String, payload: Data) -> Data {
        let json = (String(data: payload, encoding: .utf8) ?? "{}").replacingOccurrences(of: "'", with: "'\\''")
        let script = """
            d="${HEELER_PI_ANSWERS_DIR:-$HOME/.heeler/pi-answers}"
            s='\(stem(for: callID))'
            [ -e "$d/$s.open" ] || { echo HEELER_PI_ABSENT; exit 0; }
            rm -f "$d/$s.result.json"
            printf '%s' '\(json)' > "$d/$s.tmp" && mv "$d/$s.tmp" "$d/$s.json" || { echo HEELER_PI_ABSENT; exit 0; }
            i=0
            while [ "$i" -lt 40 ]; do
              if [ -e "$d/$s.result.json" ]; then echo HEELER_PI_RESULT; cat "$d/$s.result.json"; echo; exit 0; fi
              sleep 0.1
              i=$((i + 1))
            done
            echo HEELER_PI_PENDING

            """
        return Data(script.utf8)
    }

    package static func outcome(stdout: String) -> Outcome {
        let lines = stdout.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        if lines.contains("HEELER_PI_ABSENT") { return .absent }
        guard let marker = lines.firstIndex(of: "HEELER_PI_RESULT"), lines.indices.contains(marker + 1),
            let object = try? JSONSerialization.jsonObject(with: Data(lines[marker + 1].utf8)) as? [String: Any]
        else { return .unknown }
        if object["ok"] as? Bool == true { return .delivered }
        let code = object["code"] as? String ?? "refused"
        return code == "not_found" ? .absent : .refused(code: code, reason: object["reason"] as? String)
    }
}
