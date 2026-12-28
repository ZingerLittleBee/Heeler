import Foundation
import HeelerCore

package enum PiRequest {
    private static let openMarker = "HEELER_PI_OPEN"
    private static let offMarker = "HEELER_PI_OFF"

    package static let readPid = #"""
        p=$(sed -n -e 's/^{"v":[0-9]*,"pid":\([0-9][0-9]*\),.*/\1/p' -e 's/^{"toolCallId":"[^"]*","pid":\([0-9][0-9]*\)}$/\1/p' "$f" | head -n 1)
        """#

    package static let isFresh = #"[ -n "$(find "$f" -mmin -1 2>/dev/null)" ]"#

    package static let listOpenScript = Data(
        #"""
        d="${HEELER_PI_ANSWERS_DIR:-$HOME/.heeler/pi-answers}"
        [ -d "$d" ] || { echo \#(offMarker); exit 0; }
        for f in "$d"/*.open; do
          [ -e "$f" ] || continue
          n=${f#"$d/"}
          n=${n%.open}
          \#(readPid)
          [ -n "$p" ] || continue
          kill -0 "$p" 2>/dev/null || continue
          \#(isFresh) || continue
          echo "\#(openMarker) $n $p"
        done

        """#.utf8)

    package static func listScript(processIDs: [Int]) -> Data {
        let script = #"""
            d="${HEELER_PI_ANSWERS_DIR:-$HOME/.heeler/pi-answers}"
            [ -d "$d" ] || { echo \#(offMarker); exit 0; }
            for f in "$d"/*.open; do
              [ -e "$f" ] || continue
              n=${f#"$d/"}
              n=${n%.open}
              \#(readPid)
              [ -n "$p" ] || continue
              case " \#(processIDs.map(String.init).joined(separator: " ")) " in *" $p "*) ;; *) continue ;; esac
              kill -0 "$p" 2>/dev/null || continue
              \#(isFresh) || continue
              echo "\#(openMarker) $n $p"
              cat "$f"
              echo
            done

            """#
        return Data(script.utf8)
    }

    package static func isOff(stdout: String) -> Bool {
        stdout.split(separator: "\n").contains(Substring(offMarker))
    }

    private static func header(_ line: Substring) -> (stem: String, pid: Int)? {
        let words = line.split(separator: " ")
        guard words.count == 3, words[0] == openMarker, let pid = Int(words[2]),
            words[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })
        else { return nil }
        return (String(words[1]), pid)
    }

    package static func openProcessIDs(stdout: String) -> Set<Int> {
        Set(stdout.split(separator: "\n").compactMap { header($0)?.pid })
    }

    package static func waiting(stdout: String) -> [AgentRequest.Open] {
        let lines = stdout.split(separator: "\n", omittingEmptySubsequences: true)
        return lines.indices.compactMap { index in
            guard let stem = header(lines[index])?.stem, lines.index(after: index) < lines.endIndex else { return nil }
            return AgentRequest.Open(name: stem, input: Data(lines[lines.index(after: index)].utf8))
        }
    }

    private struct Marker: Decodable {
        struct Question: Decodable {
            struct Option: Decodable {
                let label: String
                let description: String?
                let hasPreview: Bool?
            }

            let header: String?
            let question: String
            let multiSelect: Bool?
            let options: [Option]
        }

        let v: Int?
        let toolCallId: String?
        let kind: String?
        let tooLarge: Bool?
        let questions: [Question]?
    }

    package static func card(from open: AgentRequest.Open) -> AgentRequest.Built? {
        guard let marker = try? JSONDecoder().decode(Marker.self, from: open.input),
            marker.v == 1, marker.kind == "question", marker.tooLarge != true,
            let callID = marker.toolCallId, !callID.isEmpty,
            let source = marker.questions, !source.isEmpty,
            source.allSatisfy({ !$0.question.isEmpty && !$0.options.isEmpty }),
            !source.contains(where: { $0.options.contains { $0.hasPreview == true } })
        else { return nil }
        let questions = source.map { entry in
            ChatQuestion(
                header: entry.header.flatMap { $0.isEmpty ? nil : $0 }, text: entry.question,
                options: entry.options.map { option in
                    ChatQuestion.Option(label: option.label, detail: option.description.flatMap { $0.isEmpty ? nil : $0 })
                },
                isMultiSelect: entry.multiSelect == true)
        }
        let request = ChatPendingRequest(
            entryID: ChatEntryID("\(AgentRequest.entryPrefix)\(open.name)"), callID: callID, kind: .question,
            toolName: PiQuestionAnswer.toolName, summary: questions[0].text, questions: questions)
        return PiQuestionAnswer.dialog(for: request).map { AgentRequest.Built(name: open.name, dialog: $0, request: request) }
    }

    package static let dialect = AgentRequest.Dialect(
        program: .pi, listOpenScript: listOpenScript, listScript: { listScript(processIDs: $0) },
        isOff: { isOff(stdout: $0) }, openProcessIDs: { openProcessIDs(stdout: $0) },
        waiting: { waiting(stdout: $0) }, card: { card(from: $0) })
}
