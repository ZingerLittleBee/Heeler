import Foundation

package enum GitProbeHostileNames {
    package static let all = [
        "--", "-dash.txt", "sp ace.txt", "quo\"te.txt", "sq'uote.txt",
        #"two\\bs.txt"#, #"trail\"#, "bang!.txt", "$HOME.txt", "*.txt",
        "[ab].txt", "ünï.txt", "中文.txt", "line\nbreak.txt", "tab\tname.txt",
        "''", "$(touch pwned)", "`id`", "; rm -rf ~ #", "a'\\''b",
    ]
}

package struct ShellWord {
    package let value: String
    package let isQuotedOnly: Bool
    package let end: String.Index

    package init(value: String, isQuotedOnly: Bool, end: String.Index) {
        self.value = value
        self.isQuotedOnly = isQuotedOnly
        self.end = end
    }

    package static func parse(_ text: Substring) -> ShellWord? {
        var value = ""
        var quotedOnly = true
        var index = text.startIndex
        var inQuotes = false
        while index < text.endIndex {
            let character = text[index]
            if inQuotes {
                if character == "'" { inQuotes = false } else { value.append(character) }
            } else if character == "'" {
                inQuotes = true
            } else if character == "\\" {
                let next = text.index(after: index)
                guard next < text.endIndex else { return nil }
                if text[next] != "'" { quotedOnly = false }
                value.append(text[next])
                index = next
            } else if character == " " || character == "\n" || character == "\t"
                || character == ";"
            {
                break
            } else {
                quotedOnly = false
                value.append(character)
            }
            index = text.index(after: index)
        }
        guard !inQuotes, !value.isEmpty else { return nil }
        return ShellWord(value: value, isQuotedOnly: quotedOnly, end: index)
    }
}
