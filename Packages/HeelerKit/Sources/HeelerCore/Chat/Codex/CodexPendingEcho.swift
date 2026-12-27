import Foundation

/// The key a sent prompt and a recorded prompt are compared on
/// (docs/research/codex-rollout-format.md, "Prompt recording and echo
/// matching").
///
/// The Codex TUI changes a paste before recording it: CRLF and CR become
/// LF, control characters other than newline and tab and whole CSI
/// sequences are dropped (`sanitize_user_text`), and submission trims.
/// Heeler strips invisible characters and appends a space when it sends.
/// Applying all of that to both sides lets an echo compare equal exactly,
/// so matching never needs a fuzzy rule. Pass the text as sent to herdr,
/// after the `/name` → `$name` conversion.
package func codexEchoKey(_ text: String) -> String {
    let input = Array(text.unicodeScalars)
    var output = String.UnicodeScalarView()
    var index = 0
    while index < input.count {
        let scalar = input[index]
        index += 1
        switch scalar.value {
        case 0x1B:
            // `ESC [` starts a CSI sequence that runs through its final byte;
            // an unterminated one swallows the rest, as in the TUI.
            if index < input.count, input[index] == "[" {
                index += 1
                while index < input.count, !(0x40...0x7E).contains(input[index].value) {
                    index += 1
                }
                index += 1
            }
        case 0x0D:
            output.append("\n")
            if index < input.count, input[index] == "\n" {
                index += 1
            }
        case 0x0A, 0x09:
            output.append(scalar)
        case 0x00...0x1F, 0x7F...0x9F:
            break
        default:
            if !CodexPendingEcho.isInvisible(scalar) {
                output.append(scalar)
            }
        }
    }
    return String(output).trimmingCharacters(in: .whitespacesAndNewlines)
}

package enum CodexPendingEcho {
    /// Characters Heeler strips before sending: zero-width and bidi
    /// controls, word joiners, the byte order mark, variation selectors and
    /// tags.
    package static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x2069, 0xFEFF,
            0xFE00...0xFE0F, 0xE0000...0xE007F, 0xE0100...0xE01EF:
            return true
        default:
            return false
        }
    }
}
