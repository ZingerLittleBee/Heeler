import Foundation

package enum ApprovalMailbox {
    package static let folder = ".heeler/approvals"
    package static let mostRequests = 8
    private static let longestWaitInMinutes = 11
    private static let signalsMarker = "HEELER_APPROVAL_SIGNALS"
    private static let entryMarker = "HEELER_APPROVAL"
    private static let doneMarker = "HEELER_APPROVAL_DONE"
    private static let goneMarker = "HEELER_APPROVAL_GONE"
    private static let unreadMarker = "HEELER_APPROVAL_UNREAD"

    package struct Entry: Equatable, Sendable {
        package let id: String
        package let file: Data
    }

    package enum Kind: String, Sendable {
        case request
        case pair

        var reply: String { self == .request ? "answer" : "paired" }
    }

    package enum Outcome: Equatable, Sendable {
        case delivered
        case gone
        case unread
        case unknown
    }

    package static func listScript(_ kind: Kind = .request) -> Data {
        Data(
            """
            d="$HOME/\(folder)"
            [ -d "$d" ] && [ ! -L "$d" ] || exit 0
            [ -f "$d/signals" ] && [ ! -L "$d/signals" ] && echo \(signalsMarker)
            c=0
            ls -t "$d" | while IFS= read -r n; do
              case $n in *.\(kind.rawValue)) n=${n%.\(kind.rawValue)} ;; *) continue ;; esac
              case $n in *[!0-9a-f]*) continue ;; esac
              [ "${#n}" -eq 64 ] || continue
              f="$d/$n.\(kind.rawValue)"
              [ -f "$f" ] && [ ! -L "$f" ] || continue
              [ -n "$(find "$f" -mmin -\(longestWaitInMinutes))" ] || continue
              [ "$(wc -c < "$f")" -le \(ApprovalRequest.longestFile) ] || continue
              printf '%s %s ' \(entryMarker) "$n"
              head -c \(ApprovalRequest.longestFile + 1) "$f" | base64 | tr -d '\\n'
              echo
              c=$((c + 1))
              [ "$c" -lt \(mostRequests) ] || break
            done

            """.utf8)
    }

    package static func signals(stdout: String) -> Bool {
        stdout.split(separator: "\n").contains(Substring(signalsMarker))
    }

    package static func entries(stdout: String) -> [Entry] {
        stdout.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ")
            guard words.count == 3, words[0] == entryMarker, ApprovalRequest.isID(String(words[1])),
                let file = Data(base64Encoded: String(words[2])), file.count <= ApprovalRequest.longestFile
            else { return nil }
            return Entry(id: String(words[1]), file: file)
        }
    }

    package static let denial = Data(#"{"no":true}"#.utf8)

    package static func answerScript(id: String, answer: Data, kind: Kind = .request) -> Data? {
        guard ApprovalRequest.isID(id) else { return nil }
        return Data(
            """
            d="$HOME/\(folder)"
            n=\(id)
            [ -d "$d" ] && [ ! -L "$d" ] && [ -f "$d/$n.\(kind.rawValue)" ] || { echo \(goneMarker); exit 0; }
            umask 077
            t=$(mktemp "$d/$n.XXXXXX") || exit 0
            a="$d/$n.\(kind.reply)"
            printf '%s' '\(answer.base64EncodedString())' | base64 -d > "$t" && mv -f "$t" "$a" || { rm -f "$t"; exit 0; }
            for i in 1 2 3 4; do
              [ -e "$a" ] || break
              sleep 1
            done
            if mv -f "$a" "$t" 2>/dev/null; then rm -f "$t"; echo \(unreadMarker); else echo \(doneMarker); fi

            """.utf8)
    }

    package static func outcome(stdout: String) -> Outcome {
        let lines = stdout.split(separator: "\n")
        if lines.contains(Substring(doneMarker)) { return .delivered }
        if lines.contains(Substring(unreadMarker)) { return .unread }
        return lines.contains(Substring(goneMarker)) ? .gone : .unknown
    }
}
