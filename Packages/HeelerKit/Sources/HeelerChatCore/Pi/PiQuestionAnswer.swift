import Foundation
import HeelerCore

/// Pi's question add-on (`@juicesharp/rpiv-ask-user-question`) as Chat answers
/// it: the card comes from the transcript's open `ask_user_question` call, and
/// the answers go to Heeler's extension on the Host as one file, which hands
/// them to the add-on as data (`rpiv:ask-user:answer`). No key is sent.
package enum PiQuestionAnswer {
    package static let toolName = "ask_user_question"

    /// What the extension did with an answer.
    package enum Outcome: Equatable, Sendable {
        /// The add-on took it and the questionnaire is closed.
        case delivered
        /// The extension has no such questionnaire open: it is not loaded,
        /// the add-on is not there, or the terminal answered first.
        case absent
        /// The add-on refused it (`invalid_answer`, `not_found`, ...).
        case refused(code: String, reason: String?)
        /// The extension said nothing in time. The answer may still land.
        case unknown
    }

    /// The card's dialog, built from the transcript. It stands for the whole
    /// questionnaire, not a page of the screen.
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

    /// The answer file's content: one entry per question, in the add-on's
    /// shape (`questionIndex`, `optionIndexes`, `text`).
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
                // The add-on needs every question answered.
                return nil
            }
        }
        return try? JSONSerialization.data(withJSONObject: ["answers": entries], options: [.sortedKeys])
    }

    /// The extension's file stem for a call id (`answerStem` in `heeler-session.js`).
    package static func stem(for callID: String) -> String {
        String(String.UnicodeScalarView(callID.unicodeScalars.map { scalar in
            switch scalar.value {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F, 0x2D: scalar
            default: "_"
            }
        }).prefix(120))
    }

    /// One exec: leave the answer for the extension, and report its verdict
    /// within about four seconds. `absent` when no questionnaire is open.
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

    /// The outcome the script's standard output says.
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
