import Foundation

/// A tmux Pane's modes as `TmuxPanePaint.modesFormat` prints them: what a
/// terminal showing the Pane needs beside its cells (ADR 0045). Positions are
/// tmux's, from 0.
package struct TmuxPaneModes: Equatable, Sendable {
    package var paneID: String
    package var windowID: String
    package var width: Int
    package var height: Int
    /// Lines of history above the screen.
    package var historySize: Int
    package var cursorX: Int
    package var cursorY: Int
    package var cursorVisible: Bool
    package var alternateScreen: Bool
    /// The cursor the alternate screen saved for the normal one.
    package var savedCursorX: Int
    package var savedCursorY: Int
    package var scrollRegionTop: Int
    package var scrollRegionBottom: Int
    package var applicationCursorKeys: Bool
    package var applicationKeypad: Bool
    package var mouseStandard: Bool
    package var mouseButton: Bool
    package var mouseAll: Bool
    package var mouseUTF8: Bool
    package var mouseSGR: Bool
    package var insert: Bool
    package var wrap: Bool
    package var origin: Bool
    package var bracketedPaste: Bool?
    package var inMode: Bool

    /// Reads the line tmux printed. The Pane's place and size must be there;
    /// a field some version leaves empty reads as off, or as 0.
    package init?(_ line: Data) {
        let fields = String(decoding: line, as: UTF8.self).split(separator: " ", omittingEmptySubsequences: false)
            .map(String.init)
        guard fields.count == 25, fields[0].hasPrefix("%"), fields[1].hasPrefix("@") else {
            return nil
        }
        func number(_ index: Int) -> Int? { Int(fields[index]) }
        func flag(_ index: Int) -> Bool { fields[index] == "1" }
        guard let width = number(2), let height = number(3), let historySize = number(4),
            let cursorX = number(5), let cursorY = number(6)
        else { return nil }
        paneID = fields[0]
        windowID = fields[1]
        self.width = width
        self.height = height
        self.historySize = historySize
        self.cursorX = cursorX
        self.cursorY = cursorY
        cursorVisible = flag(7)
        alternateScreen = flag(8)
        savedCursorX = number(9) ?? 0
        savedCursorY = number(10) ?? 0
        scrollRegionTop = number(11) ?? 0
        scrollRegionBottom = number(12) ?? height - 1
        applicationCursorKeys = flag(13)
        applicationKeypad = flag(14)
        mouseStandard = flag(15)
        mouseButton = flag(16)
        mouseAll = flag(17)
        mouseUTF8 = flag(18)
        mouseSGR = flag(19)
        insert = flag(20)
        wrap = flag(21)
        origin = flag(22)
        inMode = Self.isInMode(fields[24])
        bracketedPaste =
            switch inMode ? "" : fields[23] {
            case "1": true
            case "0": false
            default: nil
            }
    }

    package static func isInMode(_ paneInMode: String) -> Bool {
        !paneInMode.isEmpty && paneInMode != "0"
    }
}

/// First paint of a tmux Pane (ADR 0045): the commands that read it, and the
/// bytes that put a terminal showing only that Pane where tmux has it. The
/// Pane's `%output` continues from there.
package enum TmuxPanePaint {
    /// The most history one paint carries.
    package static let historyLimit = 10_000

    package static let modesFormat = [
        "pane_id", "window_id", "pane_width", "pane_height", "history_size", "cursor_x", "cursor_y", "cursor_flag",
        "alternate_on", "alternate_saved_x", "alternate_saved_y", "scroll_region_upper", "scroll_region_lower",
        "keypad_cursor_flag", "keypad_flag", "mouse_standard_flag", "mouse_button_flag", "mouse_all_flag",
        "mouse_utf8_flag", "mouse_sgr_flag", "insert_flag", "wrap_flag", "origin_flag", "bracket_paste_flag",
        "pane_in_mode",
    ].map { "#{\($0)}" }.joined(separator: " ")

    package enum Step: Equatable, Sendable {
        case modes, history, screen, normalScreen
    }

    package static func steps(includingHistory: Bool) -> [Step] {
        includingHistory ? [.modes, .history, .screen, .normalScreen] : [.modes, .screen, .normalScreen]
    }

    package static func orderedSteps(includingHistory: Bool, historyFirst: Bool) -> [Step] {
        guard includingHistory else { return [.modes, .screen, .normalScreen] }
        return historyFirst ? [.history, .modes, .screen, .normalScreen] : [.modes, .history, .screen, .normalScreen]
    }

    package static func command(_ step: Step, pane: String) -> TmuxControlCommand {
        switch step {
        case .modes:
            TmuxControlCommand(["display-message", "-p", "-t", pane, modesFormat])
        case .history:
            TmuxControlCommand(["capture-pane", "-p", "-e", "-t", pane, "-S", "-\(historyLimit)", "-E", "-1"])
        case .screen:
            TmuxControlCommand(["capture-pane", "-p", "-e", "-t", pane])
        case .normalScreen:
            TmuxControlCommand(["capture-pane", "-p", "-e", "-a", "-q", "-t", pane])
        }
    }

    package static func commands(pane: String, includingHistory: Bool) -> [TmuxControlCommand] {
        steps(includingHistory: includingHistory).map { command($0, pane: pane) }
    }

    package static let reset =
        "\u{1B}[?1049l\u{1B}[0m\u{1B}[r\u{1B}[?6l\u{1B}[?1l\u{1B}>\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l"
        + "\u{1B}[?1005l\u{1B}[?1006l\u{1B}[?2004l\u{1B}[4l\u{1B}[?7h\u{1B}[?25h\u{1B}(B"

    private static let resetBytes = Data(reset.utf8)
    private static let homeClearBytes = Data("\u{1B}[H\u{1B}[2J".utf8)
    private static let clearScrollbackBytes = Data("\u{1B}[3J".utf8)
    private static let sgrResetBytes = Data("\u{1B}[0m".utf8)
    private static let enterAltScreenBytes = Data("\u{1B}[?1049h".utf8)
    private static let crlfBytes = Data([0x0D, 0x0A])

    package static func bytes(
        modes: TmuxPaneModes, history: [Data]?, screen: [Data], normalScreen: [Data], viewRows: Int
    ) -> Data {
        var capacity = resetBytes.count + 64
        if let history, modes.historySize > 0 {
            let count = min(modes.historySize, history.count)
            for line in history.suffix(count) { capacity += line.count + 2 }
        }
        if modes.alternateScreen {
            for line in normalScreen { capacity += line.count + 10 }
        }
        for line in screen { capacity += line.count + 10 }
        var paint = Data(capacity: capacity)
        paint.append(resetBytes)
        paint.append(homeClearBytes)
        if let history {
            paint.append(clearScrollbackBytes)
            let lines = modes.historySize > 0 ? Array(history.suffix(min(modes.historySize, history.count))) : []
            if !lines.isEmpty {
                paint.append(sgrResetBytes)
                for line in lines {
                    paint.append(line)
                    paint.append(crlfBytes)
                }
                let rows = viewRows > 0 ? viewRows : max(1, modes.height)
                paint.append(sgrResetBytes)
                appendPosition(row: rows, column: 1, to: &paint)
                paint.append(Data(repeating: 0x0A, count: min(lines.count, rows - 1)))
            }
        }
        if modes.alternateScreen {
            appendRows(normalScreen, to: &paint)
            appendPosition(row: modes.savedCursorY + 1, column: modes.savedCursorX + 1, to: &paint)
            paint.append(enterAltScreenBytes)
        }
        appendRows(screen, to: &paint)
        appendSettings(modes, viewRows: viewRows, to: &paint)
        let row = modes.origin ? modes.cursorY - modes.scrollRegionTop : modes.cursorY
        appendPosition(row: row + 1, column: modes.cursorX + 1, to: &paint)
        return paint
    }

    private static func appendRows(_ lines: [Data], to paint: inout Data) {
        paint.append(sgrResetBytes)
        for (index, line) in lines.enumerated() {
            appendPosition(row: index + 1, column: 1, to: &paint)
            paint.append(line)
        }
        paint.append(sgrResetBytes)
    }

    private static func appendSettings(_ modes: TmuxPaneModes, viewRows: Int, to bytes: inout Data) {
        let terminalRows = viewRows > 0 ? max(modes.height, viewRows) : modes.height
        if modes.scrollRegionTop != 0 || modes.scrollRegionBottom != terminalRows - 1 {
            bytes.append(contentsOf: "\u{1B}[\(modes.scrollRegionTop + 1);\(modes.scrollRegionBottom + 1)r".utf8)
        }
        if modes.origin { bytes.append(contentsOf: "\u{1B}[?6h".utf8) }
        if modes.applicationCursorKeys { bytes.append(contentsOf: "\u{1B}[?1h".utf8) }
        if modes.applicationKeypad { bytes.append(contentsOf: "\u{1B}=".utf8) }
        if modes.mouseStandard { bytes.append(contentsOf: "\u{1B}[?1000h".utf8) }
        if modes.mouseButton { bytes.append(contentsOf: "\u{1B}[?1002h".utf8) }
        if modes.mouseAll { bytes.append(contentsOf: "\u{1B}[?1003h".utf8) }
        if modes.mouseUTF8 { bytes.append(contentsOf: "\u{1B}[?1005h".utf8) }
        if modes.mouseSGR { bytes.append(contentsOf: "\u{1B}[?1006h".utf8) }
        if modes.bracketedPaste == true { bytes.append(contentsOf: "\u{1B}[?2004h".utf8) }
        if modes.insert { bytes.append(contentsOf: "\u{1B}[4h".utf8) }
        if !modes.wrap { bytes.append(contentsOf: "\u{1B}[?7l".utf8) }
        if !modes.cursorVisible { bytes.append(contentsOf: "\u{1B}[?25l".utf8) }
    }

    private static func appendPosition(row: Int, column: Int, to bytes: inout Data) {
        bytes.append(contentsOf: "\u{1B}[\(max(1, row));\(max(1, column))H".utf8)
    }
}
