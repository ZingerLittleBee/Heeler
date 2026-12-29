import Foundation
import HeelerCore

package enum PiQuestionAnswer {
    package static let toolName = "ask_user_question"
    private static let folderUnderHome = ".heeler/pi-answers"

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

    package static func parseNumber(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            trimmed.wholeMatch(of: #/^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$/#) != nil,
            let value = Double(trimmed), value.isFinite
        else { return nil }
        return value
    }

    package static func formattedBound(_ value: Double) -> String {
        if value.rounded(.towardZero) == value, value >= Double(Int64.min), value <= Double(Int64.max) {
            return String(Int64(value))
        }
        return String(value)
    }

    package static func rangeHint(for question: ChatQuestion) -> String? {
        guard question.fieldKind == .text, question.isNumeric else { return nil }
        switch (question.minValue, question.maxValue) {
        case (let min?, let max?): return "\(formattedBound(min))–\(formattedBound(max))"
        case (let min?, nil): return "≥ \(formattedBound(min))"
        case (nil, let max?): return "≤ \(formattedBound(max))"
        case (nil, nil): return nil
        }
    }

    package static func validationError(for question: ChatQuestion, text: String) -> String? {
        guard question.fieldKind == .text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if question.isNumeric {
            guard let number = parseNumber(trimmed) else {
                return String(localized: "Enter a valid number.")
            }
            if let min = question.minValue, let max = question.maxValue, number < min || number > max {
                return String(localized: "Enter a number between \(formattedBound(min)) and \(formattedBound(max)).")
            }
            if let min = question.minValue, number < min {
                return String(localized: "Enter a number at least \(formattedBound(min)).")
            }
            if let max = question.maxValue, number > max {
                return String(localized: "Enter a number at most \(formattedBound(max)).")
            }
        } else if let pattern = question.pattern, !pattern.isEmpty,
            let regex = try? NSRegularExpression(pattern: "^(?:\(pattern))$")
        {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if regex.firstMatch(in: text, range: range) == nil {
                return String(localized: "Answer does not match the required format.")
            }
        }
        return nil
    }

    package static func formPayload(for request: ChatPendingRequest, _ answers: [QuestionFormAnswer]) -> Data? {
        guard !answers.isEmpty, answers.count == request.questions.count else { return nil }
        var data: [String: Any] = [:]
        var seen: Set<String> = []
        for (question, answer) in zip(request.questions, answers) {
            guard let name = question.id, seen.insert(name).inserted,
                let kind = question.fieldKind, kind != .boolDeck
            else { return nil }
            func value(_ index: Int) -> String? {
                question.options.indices.contains(index) ? question.options[index].value : nil
            }
            let takesSeveral = kind == .checkbox || kind == .selectMultiple
            let allowsOther = (kind == .radio || kind == .checkbox) && question.options.count >= 2
            switch answer {
            case .option(let index) where !takesSeveral && kind != .text:
                guard let chosen = value(index) else { return nil }
                data[name] = chosen
            case .options(let indexes, let text) where takesSeveral:
                let trimmedText = text?.trimmingCharacters(in: .whitespacesAndNewlines)
                let extra = trimmedText?.isEmpty == false ? trimmedText : nil
                if extra != nil && !allowsOther { return nil }
                let chosen = indexes.sorted().compactMap(value)
                guard chosen.count == indexes.count else { return nil }
                if kind == .checkbox && question.options.count == 1 {
                    if let only = chosen.first {
                        data[name] = only
                    } else if question.isRequired {
                        return nil
                    }
                } else {
                    let values = chosen + (extra.map { [$0] } ?? [])
                    if question.isRequired && values.isEmpty { return nil }
                    data[name] = values
                }
            case .text(let text) where kind == .text:
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    if question.isRequired { return nil }
                    if !question.isNumeric { data[name] = "" }
                } else if question.isNumeric {
                    guard validationError(for: question, text: trimmed) == nil,
                        let number = parseNumber(trimmed)
                    else { return nil }
                    if number.rounded(.towardZero) == number,
                        number >= Double(Int64.min), number <= Double(Int64.max)
                    {
                        data[name] = Int64(number)
                    } else {
                        data[name] = number
                    }
                } else {
                    guard validationError(for: question, text: text) == nil else { return nil }
                    data[name] = text
                }
            case .text(let text) where kind == .radio:
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard allowsOther, !trimmed.isEmpty else { return nil }
                data[name] = text
            default:
                return nil
            }
        }
        return try? JSONSerialization.data(withJSONObject: ["data": data], options: [.sortedKeys])
    }

    private static let checkFresh = #"if grep -q '^{"v":[0-9]' "$f" 2>/dev/null; then \#(PiRequest.isFresh) || { echo HEELER_PI_ABSENT; exit 0; }; fi"#

    package static func waitingScript(callID: String) -> Data {
        let script = """
            d="${HEELER_PI_ANSWERS_DIR:-$HOME/.heeler/pi-answers}"
            f="$d/\(stem(for: callID)).open"
            [ -e "$f" ] || { echo HEELER_PI_ABSENT; exit 0; }
            \(checkFresh)
            \(PiRequest.readPid)
            if [ -n "$p" ] && ! kill -0 "$p" 2>/dev/null; then echo HEELER_PI_ABSENT; exit 0; fi
            echo HEELER_PI_OPEN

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
            f="$d/$s.open"
            [ -e "$f" ] || { echo HEELER_PI_ABSENT; exit 0; }
            \(checkFresh)
            \(PiRequest.readPid)
            if [ -n "$p" ] && ! kill -0 "$p" 2>/dev/null; then echo HEELER_PI_ABSENT; exit 0; fi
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

    package static func isWaiting(callID: String, over services: any HostServices) async throws -> Bool {
        let home = try await services.hostHomeDirectory()
        let marker = RemoteFilePath.join(home, folderUnderHome, "\(stem(for: callID)).open")
        return try await services.fileStatus(atPath: marker) != nil
    }

    package static func handOff(
        callID: String, payload: Data, over services: any HostServices
    ) async throws -> Outcome {
        let stem = stem(for: callID)
        let handedOff = try await services.handOffFile(
            HostFileHandoff(
                folderUnderHome: folderUnderHome, marker: "\(stem).open", request: "\(stem).json",
                result: "\(stem).result.json", contents: payload, patience: .seconds(4)))
        return switch handedOff {
        case .absent: .absent
        case .answered(let result): outcome(result: result)
        case .pending: .unknown
        }
    }

    package static func outcome(stdout: String) -> Outcome {
        let lines = stdout.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        if lines.contains("HEELER_PI_ABSENT") { return .absent }
        guard let marker = lines.firstIndex(of: "HEELER_PI_RESULT"), lines.indices.contains(marker + 1)
        else { return .unknown }
        return outcome(result: Data(lines[marker + 1].utf8))
    }

    private static func outcome(result: Data) -> Outcome {
        guard let object = try? JSONSerialization.jsonObject(with: result) as? [String: Any] else { return .unknown }
        if object["ok"] as? Bool == true { return .delivered }
        let code = object["code"] as? String ?? "refused"
        return code == "not_found" ? .absent : .refused(code: code, reason: object["reason"] as? String)
    }
}
