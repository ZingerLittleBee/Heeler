import Foundation

/// One tmux command as a control-mode client writes it: one line, its words
/// quoted so that tmux's parser reads each back exactly (ADR 0045).
///
/// A control client matches each reply to the line that asked by order alone.
/// Words are free text.
package struct TmuxControlCommand: Equatable, Sendable {
    package let words: [String]
    package let replies: Int

    package init(_ words: [String], replies: Int = 1) {
        self.words = words
        self.replies = max(replies, 1)
    }

    package static func leavingMode(of pane: String) -> TmuxControlCommand {
        TmuxControlCommand(
            [
                "if-shell", "-F", "-t", pane, "#{pane_in_mode}",
                TmuxControlCommand(["copy-mode", "-q", "-t", pane]).line,
                TmuxControlCommand(["display-message", "-p", ""]).line,
            ],
            replies: 2)
    }

    /// The line without its newline. It never holds one: every control
    /// character in a word is written as an escape.
    package var line: String {
        words.map(Self.quoted).joined(separator: " ")
    }

    /// A word as tmux's parser reads it back: as it is when it holds only
    /// letters, digits, `_` and `-`, and in tmux's double-quoted form
    /// (`TmuxArgument.quoted`) otherwise.
    package static func quoted(_ word: String) -> String {
        if !word.isEmpty, word.unicodeScalars.allSatisfy(isPlain) { return word }
        return TmuxArgument.quoted(word)
    }

    private static func isPlain(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9", "_", "-": true
        default: false
        }
    }
}
