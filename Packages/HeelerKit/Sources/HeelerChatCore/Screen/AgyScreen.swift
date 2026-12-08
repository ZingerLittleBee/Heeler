import Foundation
import HeelerCore

/// The structure of an Antigravity CLI screen (1.5.3): the input box between
/// two full-width rules, the footer under it, and what agy draws under the
/// box or in its place. agy draws inline on the normal screen, so a read
/// also holds scrollback above the box, and after an earlier agy exited in
/// the same terminal its last frame above its resume line, whose box is
/// never read as the current one.
///
/// agy draws in colors or without them. Its default color scheme uses
/// 256-color indexes, which stay the same whatever the terminal's theme:
/// rules and hints in 8 (grey), the prompt's `>` in 12 (bright blue), and
/// bash mode's `!` in bold 4 (blue). Another scheme, such as `tokyo night`
/// in agy 1.5.18's `colorScheme` setting, draws the same rows in 24-bit
/// colors of its own, and draws in a color what the default dims (#863).
/// Colors are therefore never read by value: a box's two rules share one
/// color, its `>` is colored and not bold, and a mode's hint is its known
/// text in a color other than the `>`'s. Under `NO_COLOR` agy draws no
/// color but keeps its text attributes, bold, dim, italic and underline:
/// plain rules, the prompt's `>` plain in one run with the draft, a bold
/// `!`, and a mode's hint as plain as a draft. A box reads only when its
/// rules and marker share one palette. Past prompts in the scrollback are
/// bold rows under a rule at most 60 columns wide, never the full width,
/// so they never read as the box. Every reader of an agy screen goes
/// through it, so a rule changes in one place.
package struct AgyScreen: Sendable {
    /// Whether agy colors what it draws.
    package enum Palette: Equatable, Sendable {
        /// Any of agy's color schemes: its default 256-color indexes, or
        /// another scheme's 24-bit colors.
        case colored
        /// No color, bold, dim, italic and underline kept: agy 1.5.3
        /// under `NO_COLOR`, as herdr 0.9.5 reads it (2026-11-08).
        case colorless
    }

    /// The input box: a full-width rule, the row with the prompt's marker,
    /// the rows that continue it, and a second full-width rule.
    package struct Composer: Equatable, Sendable {
        package enum Mode: Equatable, Sendable {
            /// `>`: a message or a `/` command.
            case prompt
            /// `!`: bash mode runs the text as a shell command.
            case bash
        }

        package var mode: Mode
        /// The typed text, rows trimmed and joined by newlines. A soft wrap
        /// and a typed newline both continue at column 2, so the two read
        /// the same.
        package var draft: String
        /// The mode's hint in an empty box in accept-edits, auto and plan
        /// modes, which stays until a key is typed: one of `modeHints` in a
        /// color other than the `>`'s, or under `NO_COLOR` over
        /// `? for shortcuts` or a running turn's footer.
        package var placeholder: String?
        /// The index of the top rule's row.
        package var topRule: Int
        /// The index of the bottom rule's row.
        package var bottomRule: Int
        /// The palette the box's rules and marker are drawn in.
        package var palette: Palette

        package init(
            mode: Mode,
            draft: String,
            placeholder: String? = nil,
            topRule: Int,
            bottomRule: Int,
            palette: Palette
        ) {
            self.mode = mode
            self.draft = draft
            self.placeholder = placeholder
            self.topRule = topRule
            self.bottomRule = bottomRule
            self.palette = palette
        }
    }

    /// agy's `/tasks` panel, under the box in the footer's place: `Tasks`,
    /// the section `Agent Backgrounded`, then a row per task, newest first,
    /// such as `> ● [02:54:02] sleep 40` with its status at the right edge,
    /// the selected row marked `> `. A key hint row and the footer follow;
    /// nothing reads the hint, which agy cuts at 62 columns and drops at 40.
    /// The time is the Host's local time, so nothing reads it either.
    package struct TaskPanel: Equatable, Sendable {
        package struct Row: Equatable, Sendable {
            /// The task's name: the command it runs.
            package var command: String
            /// `running`, `cancelled`, `completed (exit 0)` and the like,
            /// cut at narrow widths (`completed (exit` at 40 columns).
            package var status: String

            package var isRunning: Bool { status == "running" }
            /// A status the task never leaves: `cancelled` after `k`, or
            /// `completed (exit 0)` and the like. `failed` is a guess from
            /// agy's statuses; no capture shows one.
            package var hasEnded: Bool {
                status == "cancelled" || status.hasPrefix("completed") || status.hasPrefix("failed")
            }

            package init(command: String, status: String) {
                self.command = command
                self.status = status
            }
        }

        package var rows: [Row]
        /// The row marked `> `: the top one as the panel opens.
        package var selected: Int?

        package init(rows: [Row], selected: Int? = nil) {
            self.rows = rows
            self.selected = selected
        }
    }

    /// One row of the background-task strip agy draws right under the input
    /// box (`● [16:00:42] python3 -c ' import subprocess, t... running`),
    /// or focused by Down (`> ● [03:08:03] sleep 40 running`).
    package struct RunningTaskStripRow: Equatable, Sendable {
        package var command: String
        package var isTruncated: Bool

        package init(command: String, isTruncated: Bool) {
            self.command = command
            self.isTruncated = isTruncated
        }
    }

    /// The `/` popup's selected row under a `/` draft, such as `/tasks` and
    /// `View background tasks`.
    package struct SlashSelection: Equatable, Sendable {
        package var command: String
        package var description: String

        package init(command: String, description: String) {
            self.command = command
            self.description = description
        }
    }

    /// The model and optional effort agy shows at the right edge of its footer
    /// (`[mode · ]Model[ · effort][ · N task(s) · /tasks]`).
    package struct FooterModel: Equatable, Sendable {
        package var model: String
        package var effort: String?

        package init(model: String, effort: String? = nil) {
            self.model = model
            self.effort = effort
        }
    }

    /// Local setting slash commands Chat types into agy's input box.
    package enum SettingCommand: Equatable, Sendable {
        case model
        case effort

        package var echo: String {
            switch self {
            case .model: "> /model"
            case .effort: "> /effort"
            }
        }
    }

    /// What agy prints above the input box in answer to `/model <slug>` or
    /// `/effort <level>`. agy echoes `> /model` or `> /effort` without the
    /// argument, so both echo count and the rows above the box are compared
    /// against the pre-command snapshot to stay sound on a full screen.
    package struct CommandOutcome: Equatable, Sendable {
        package var echoes = 0
        package var rowsAboveBox: [String] = []
        package var isDraftEmpty = false
        package var result: Bool?
        package var value: String?

        package init(of command: SettingCommand, on screen: ANSIScreen) {
            let agy = AgyScreen(screen)
            let rows = screen.rows
            let live = (rows.lastIndex(where: AgyScreen.isExitLine) ?? -1) + 1
            guard !agy.hasExited, let box = agy.composer, live <= box.topRule else { return }
            isDraftEmpty = box.draft.isEmpty && agy.below == nil
            let above = Array(rows[live..<box.topRule])
            rowsAboveBox = above.map(\.trimmedText)
            echoes = rowsAboveBox.filter { $0 == command.echo }.count
            guard let parsed = Self.parseLatestBlock(in: above, command: command) else { return }
            result = parsed.result
            value = parsed.value
        }

        package func answered(since before: CommandOutcome) -> Bool? {
            guard isDraftEmpty, echoes > before.echoes || rowsAboveBox != before.rowsAboveBox else {
                return nil
            }
            return result
        }

        private static func parseLatestBlock(
            in above: [ScreenRow], command: SettingCommand
        ) -> (result: Bool, value: String?)? {
            guard let end = above.lastIndex(where: { !$0.isBlank }) else { return nil }
            let trimmed = above[...end]
            let windowStart = max(0, trimmed.count - 8)
            guard let bracket = (windowStart..<trimmed.count).last(where: {
                trimmed[$0].trimmedText.hasPrefix("⎿")
            }), bracket > 0 else { return nil }
            let header = trimmed[bracket - 1].trimmedText
            guard header == command.echo || header == "⚠ Warning" else { return nil }
            var parts = [
                String(trimmed[bracket].trimmedText.dropFirst()).trimmingCharacters(in: .whitespaces)
            ]
            if bracket + 1 < trimmed.count {
                for cont in trimmed[(bracket + 1)...] {
                    guard !cont.isBlank else { continue }
                    let contText = cont.trimmedText
                    guard (cont.indent ?? 0) >= 4,
                        !contText.hasPrefix(">"), !contText.hasPrefix("●"),
                        !contText.hasPrefix("○"), !contText.hasPrefix("─"),
                        !contText.hasPrefix("⚠")
                    else { return nil }
                    parts.append(contText)
                }
            }
            let message = parts.filter { !$0.isEmpty }.joined(separator: " ")
            guard !message.isEmpty else { return nil }
            if header == "⚠ Warning" {
                return (false, nil)
            }
            switch command {
            case .model:
                for prefix in ["Model set to ", "Model already set to "] where message.hasPrefix(prefix) {
                    let confirmed = message.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                    return confirmed.isEmpty ? (false, nil) : (true, confirmed)
                }
                return (false, nil)
            case .effort:
                if message.hasPrefix("Effort set to ") {
                    let confirmed = message.dropFirst("Effort set to ".count).trimmingCharacters(in: .whitespaces)
                    return confirmed.isEmpty ? (false, nil) : (true, confirmed)
                }
                return (false, nil)
            }
        }
    }

    package struct ShellCommand: Equatable, Sendable {
        package var command: String
        package var output: String?
        package var isRunning: Bool

        package init(command: String, output: String?, isRunning: Bool) {
            self.command = command
            self.output = output
            self.isRunning = isRunning
        }
    }

    package let composer: Composer?
    /// The `/tasks` panel under the box, when it shows.
    package let taskPanel: TaskPanel?
    /// The `/` popup's selected row under a `/` draft, when it shows.
    package let slashSelection: SlashSelection?
    /// The footer's left side, right under the box or under the
    /// background-task panel: `? for shortcuts` while the box is empty,
    /// `esc to cancel` while a turn runs, `Press up to edit queued messages`
    /// while a message waits, or a pending double press. Empty when only
    /// the mode, model and effort show at the right, as with a draft. Nil
    /// when something other than the footer is drawn under the box.
    package let footerHint: String?
    /// The footer's right-aligned model and optional effort, when visible.
    package let footerModel: FooterModel?
    /// The welcome banner's model and optional effort before any reply or
    /// command output has been printed, used on narrow screens where the footer
    /// drops its right-aligned model.
    package let welcomeModel: FooterModel?
    /// The first row of what agy draws under the box in place of the
    /// footer: the `/` and `@` popups, the `?` help, the `/model` picker,
    /// the artifact review panel or the `/tasks` panel, each of which takes
    /// Enter.
    package let below: String?
    /// A footer mode that changes what Enter does, such as Vim's
    /// `-- INSERT --` / `-- VISUAL --` / `-- V-LINE --`, code search mode,
    /// or bash mode.
    package let blockingFooter: String?
    /// The footer while agy waits for a second press other than an exit's,
    /// such as `press %s again to send command to background` in its
    /// strings.
    package let pendingDoublePress: String?
    /// A permission, question or trust dialog in the box's place: no box,
    /// and a dialog's hint row or question near the bottom.
    package let showsDialog: Bool
    /// agy's full-screen `/swarm board` view (`alt+s`) in the box's place.
    package let showsSwarmBoard: Bool
    package let feedbackSurvey: SideNote?
    package let showsSigningIn: Bool
    /// agy has exited: its last frame stays above `Resume with -c (or
    /// command below):` and the shell's prompt.
    package let hasExited: Bool
    /// A turn runs: the footer reads one of `workingHints`, or agy's
    /// braille spinner leads one of the bottom rows (`⡿  Generating...`,
    /// `⣾  Running command...`). These are the two cues herdr 0.9.5's agy
    /// manifest reads as Working (`esc_cancel_footer_working` and
    /// `spinner_working`).
    package let showsRunningTurn: Bool
    /// A background task runs: agy lists it under the box, or counts it at
    /// the footer's right (`· 1 task(s) · /tasks`), which a narrow footer
    /// can cut (72) and a popup keeps (176).
    package let showsRunningTasks: Bool
    /// The running task rows listed directly under the input box, when shown.
    package let runningTaskStripRows: [RunningTaskStripRow]
    /// The running task count in the footer (`· N task(s)`), when visible.
    package let footerRunningTaskCount: Int?
    package let trailingShellCommands: [ShellCommand]

    /// Footer hints of an idle box Enter sends from. Ctrl+C or Ctrl+D on an
    /// idle box arms an exit with no timeout, and a paste disarms it before
    /// its Enter sends (agy 1.5.3 through herdr 0.9.5's `agent prompt`,
    /// live).
    package static let readyHints: Set<String> = [
        "", "? for shortcuts", "press ctrl+c again to exit", "press ctrl+d again to exit",
    ]

    /// Footer hints while a turn runs: `esc to cancel`, and `Press up to
    /// edit queued messages` while a message sent during the turn waits.
    package static let workingHints: Set<String> = ["esc to cancel", "Press up to edit queued messages"]

    package init(_ screen: ANSIScreen) {
        let rows = screen.rows
        let ruleWidth = Self.ruleWidth(columns: screen.columns)
        // An agy that exited in this terminal leaves its last frame, box
        // included, above its resume line, and one started after it draws
        // below. Its dialogs draw no box, so the old one would be the
        // bottom-most (live 2026-11-09, 200).
        let live = (rows.lastIndex(where: Self.isExitLine) ?? -1) + 1
        var composer = Self.composer(in: rows, from: live, ruleWidth: ruleWidth)
        var footerHint: String?
        var footerRow: ScreenRow?
        var below: String?
        var blockingFooter: String?
        var pendingDoublePress: String?
        var showsRunningTasks = false
        var runningTaskStripRows: [RunningTaskStripRow] = []
        var footerRunningTaskCount: Int?
        if let box = composer {
            var index = box.bottomRule + 1
            for row in rows[index...] {
                if let count = Self.runningTaskCount(in: row), count > 0 {
                    showsRunningTasks = true
                    footerRunningTaskCount = count
                }
            }
            // The active-items tray under the box: background tasks, a swarm
            // summary (`● Swarm(…)` or `● Swarm  Done · …`), running subagents,
            // or future tray items — structurally bounded by a closing
            // full-width rule drawn as the box's are, with no selection cursor.
            if let closing = Self.passiveStatusTrayEnd(in: rows, from: index, palette: box.palette, ruleWidth: ruleWidth)
            {
                for row in rows[index..<closing] where Self.isTaskRow(row) {
                    showsRunningTasks = true
                    if let stripRow = Self.runningTaskStripRow(
                        inText: row.trimmedText, requireRunningSuffix: false)
                    {
                        runningTaskStripRows.append(stripRow)
                    }
                }
                index = closing + 1
            }
            let afterTray = index < rows.count ? rows[index...].filter { !$0.isBlank } : []
            if afterTray.contains(where: Self.isOverlayRow) || afterTray.count > Self.maximumFooterRows {
                below = afterTray.first?.trimmedText
                footerRow = afterTray.last
            } else {
                blockingFooter = afterTray.compactMap(Self.blockingFooterHint).first
                let hints = afterTray.map(Self.hint)
                pendingDoublePress = hints.first {
                    $0.hasPrefix("press ") && $0.contains(" again to ") && !Self.readyHints.contains($0)
                }
                if let working = hints.first(where: Self.workingHints.contains) {
                    footerHint = working
                } else if let ready = hints.first(where: { !$0.isEmpty && Self.readyHints.contains($0) }) {
                    footerHint = ready
                } else {
                    footerHint = afterTray.last.map(Self.hint) ?? ""
                }
                footerRow = afterTray.first { Self.footerModel(of: $0) != nil } ?? afterTray.last
            }
        }
        // Without colors a mode's hint is as plain as a draft. It is one of
        // agy's hints over `? for shortcuts`, which a typed key clears (117,
        // 129), or over a running turn's footer. An armed exit's footer keeps
        // a draft too (07), so over it the same text reads as typed.
        if let box = composer, box.palette == .colorless,
            let footer = footerHint, Self.modeHintFooters.contains(footer),
            let hint = Self.modeHint(box.draft, row: rows[box.topRule + 1], ruleWidth: ruleWidth)
        {
            composer?.draft = ""
            composer?.placeholder = hint
        } else if let box = composer, box.palette == .colorless,
            let footer = footerHint, Self.modeHintFooters.contains(footer),
            !box.draft.isEmpty
        {
            // Under NO_COLOR, a task row focused by Down sits between full-width
            // rules and reads as the bottom box's draft while the empty box above
            // keeps `? for shortcuts` in the footer (180). Keep `composer` as
            // read for input checks, while still noting the running task strip.
            let draftLines = box.draft.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            let parsed = draftLines.compactMap { Self.runningTaskStripRow(inText: $0, requireRunningSuffix: true) }
            if !parsed.isEmpty, parsed.count == draftLines.count {
                showsRunningTasks = true
                runningTaskStripRows = parsed + runningTaskStripRows
            }
        }
        self.composer = composer
        self.footerHint = footerHint
        self.below = below
        self.blockingFooter = blockingFooter
        taskPanel = composer.flatMap { Self.taskPanel(in: rows, below: $0.bottomRule) }
        slashSelection = composer.flatMap { box in
            box.mode == .prompt && box.draft.hasPrefix("/") ? below.flatMap(Self.slashSelection) : nil
        }
        self.pendingDoublePress = pendingDoublePress
        let tail = rows.dropFirst((composer?.bottomRule ?? -1) + 1).filter { !$0.isBlank }.suffix(Self.exitTailRows)
        let exited = tail.contains { $0.trimmedText.hasPrefix(Self.exitLine) }
        let dialog = composer == nil && Self.showsDialog(rows)
        let swarmBoard = composer == nil && !exited && Self.showsSwarmBoard(rows, from: live)
        hasExited = exited
        showsDialog = dialog
        showsSwarmBoard = swarmBoard
        feedbackSurvey = composer == nil && !exited ? Self.feedbackSurvey(in: rows, from: live) : nil
        showsSigningIn = composer == nil && !dialog && !exited && Self.showsSigningIn(rows)
        if footerRow == nil, dialog, live < rows.count {
            footerRow = rows[live...].last { !$0.isBlank }
        }
        footerModel = exited ? nil : footerRow.flatMap(Self.footerModel)
        welcomeModel = exited ? nil : Self.welcomeModel(in: rows, from: live, upTo: composer?.topRule ?? rows.count)
        showsRunningTurn = footerHint.map(Self.workingHints.contains) == true || Self.showsSpinner(rows)
        self.showsRunningTasks = showsRunningTasks
        self.runningTaskStripRows = exited ? [] : runningTaskStripRows
        self.footerRunningTaskCount = exited ? nil : footerRunningTaskCount
        self.trailingShellCommands = exited
            ? []
            : composer.map { Self.trailingShellCommands(in: rows, from: live, upTo: $0.topRule) } ?? []
    }

    // MARK: Box

    /// The width a box's rule spans at least: the screen's, which can read
    /// a cell or two short of the pane's.
    package static func ruleWidth(columns: Int) -> Int {
        max(8, columns - 2)
    }

    /// The bottom-most box from row `start` on: a full-width rule with the
    /// prompt's marker right under it, and the next full-width rule below,
    /// drawn as the first is, all three in one palette.
    private static func composer(in rows: [ScreenRow], from start: Int, ruleWidth: Int) -> Composer? {
        for top in rows.indices.reversed() where top >= start && top + 2 < rows.count {
            guard let ink = ruleInk(rows[top], width: ruleWidth),
                let marker = promptMarker(of: rows[top + 1]), marker.palette == ink.palette
            else { continue }
            let rest = rows.indices[(top + 2)...].prefix(maximumBoxRows)
            guard let bottom = rest.first(where: { ruleInk(rows[$0], width: ruleWidth) != nil }),
                ruleInk(rows[bottom], width: ruleWidth) == ink,
                rows[(top + 2)..<bottom].allSatisfy({ $0.isBlank || ($0.indent ?? 0) >= 2 })
            else { continue }
            let runs = DialogRowScanner.runs(of: rows[top + 1], from: 2)
            let first = ScreenRow.normalizedSpaces(runs.map(\.text).joined()).trimmingCharacters(in: .whitespaces)
            let more = rows[(top + 2)..<bottom].map(\.trimmedText).filter { !$0.isEmpty }
            // In colors a mode's hint is drawn in a color of its own, grey
            // in agy's default scheme, and a draft in the terminal's own or,
            // for a known command, the `>`'s. Another scheme can draw a
            // draft's text in a third color, so only a mode's own hint in
            // such a color reads as one; any other text stays typed.
            let inked = runs.filter { !DialogRowScanner.isBlank($0) }
            let isHint =
                ink.palette == .colored && more.isEmpty && !inked.isEmpty
                && inked.allSatisfy { $0.style.foreground != nil && $0.style.foreground != marker.color }
                && modeHint(first, row: rows[top + 1], ruleWidth: ruleWidth) != nil
            let lines = isHint || first.isEmpty ? more : [first] + more
            return Composer(
                mode: marker.mode, draft: lines.joined(separator: "\n"), placeholder: isHint ? first : nil,
                topRule: top, bottomRule: bottom, palette: ink.palette)
        }
        return nil
    }

    /// The most rows a box spans, rules included: agy grows it upward as a
    /// draft grows.
    private static let maximumBoxRows = 40

    package struct RuleInk: Equatable, Sendable {
        package let palette: Palette
        package let colors: [ScreenColor]

        package init(palette: Palette, colors: [ScreenColor]) {
            self.palette = palette
            self.colors = colors
        }
    }

    package static func ruleInk(_ row: ScreenRow, width: Int) -> RuleInk? {
        guard row.indent == 0, DialogRowScanner.isRule(row, of: "─", minimumWidth: width) else { return nil }
        let styles = row.visibleRuns.map(\.style)
        if styles.allSatisfy({ $0 == .plain }) { return RuleInk(palette: .colorless, colors: []) }
        var colors: [ScreenColor] = []
        for style in styles {
            guard let color = style.foreground else { return nil }
            if colors.last != color {
                colors.append(color)
            }
        }
        guard !colors.isEmpty else { return nil }
        return RuleInk(palette: .colored, colors: colors)
    }

    /// The palette of a `─` rule from column 0 at least `width` cells wide
    /// (`ruleInk`).
    package static func rulePalette(_ row: ScreenRow, width: Int) -> Palette? {
        ruleInk(row, width: width)?.palette
    }

    /// The prompt's marker at column 0, its palette and its color. In
    /// agy's colors the marker is colored, blue in its default scheme, and
    /// the draft's blank after it uncolored, so herdr reads the marker as a
    /// run of its own. herdr-core's first paint sends no color for a blank,
    /// so there a draft agy colors as the marker, such as a known command
    /// like `/tasks`, shares its run (2026-11-09). A popup's or a dialog's
    /// selected row draws `> ` and its label in one such run too, so, as
    /// without colors, where the prompt's `>` and the draft share one plain
    /// run, only the rules around it make it the box's. A past prompt's `>`
    /// is bold in both, and bash mode's `!` is.
    private static func promptMarker(of row: ScreenRow)
        -> (mode: Composer.Mode, palette: Palette, color: ScreenColor?)?
    {
        guard let first = row.runs.first, first.column == 0 else { return nil }
        let marker = first.text.trimmingCharacters(in: .whitespaces)
        let style = first.style
        if marker == ">" || first.text.hasPrefix("> "), let color = style.foreground, !style.isBold {
            return (.prompt, .colored, color)
        }
        if marker == "!", let color = style.foreground, style.isBold { return (.bash, .colored, color) }
        if marker == "!", style == ScreenStyle(isBold: true) { return (.bash, .colorless, nil) }
        if style == .plain, first.text == ">" || first.text.hasPrefix("> ") { return (.prompt, .colorless, nil) }
        return nil
    }

    /// The hints accept-edits, auto and plan modes set in an empty box.
    package static let modeHints = [
        "Accept-edits mode: file edits auto-approved (shift+tab to cycle)",
        "Auto mode: edits & safe commands auto-approved (shift+tab to cycle)",
        "Plan mode: research & plan only (shift+tab to cycle)",
    ]

    /// The footers a colorless box's text can be a mode's hint over.
    private static let modeHintFooters = workingHints.union(["? for shortcuts"])

    /// `text` when it is one of `modeHints`, or the start of one that agy
    /// cut with `...` at the screen's edge (40 and 45 columns).
    private static func modeHint(_ text: String, row: ScreenRow, ruleWidth: Int) -> String? {
        if modeHints.contains(text) { return text }
        guard text.hasSuffix(cutMark), row.contentWidth >= ruleWidth else { return nil }
        let start = text.dropLast(cutMark.count)
        guard !start.isEmpty, modeHints.contains(where: { $0.hasPrefix(start) }) else { return nil }
        return text
    }

    private static let cutMark = "..."

    // MARK: Under the box

    /// The most rows a passive active-items tray between full-width rules spans.
    private static let maximumStatusTrayRows = 12
    /// The most non-blank footer rows allowed without overlay markers (covers
    /// default footer, multi-line custom `/statusline`, and `stack_with_default`).
    private static let maximumFooterRows = 4

    /// A row of the background-task strip, such as `● [00:10:32]  sleep 30;
    /// echo probe-two  running`, or focused by Down (`> ● [03:08:03] ...`).
    private static func isTaskRow(_ row: ScreenRow) -> Bool {
        row.trimmedText.range(of: #"^(?:> )?\S \[\d{1,2}:\d{2}:\d{2}\] "#, options: .regularExpression) != nil
    }

    private static func passiveStatusTrayEnd(
        in rows: [ScreenRow], from start: Int, palette: Palette, ruleWidth: Int
    ) -> Int? {
        guard start < rows.count else { return nil }
        let limit = min(rows.count, start + maximumStatusTrayRows + 1)
        guard let closing = (start..<limit).first(where: { rulePalette(rows[$0], width: ruleWidth) == palette }),
            closing > start
        else { return nil }
        let slice = rows[start..<closing]
        guard !slice.allSatisfy(\.isBlank), !slice.contains(where: isOverlayRow) else { return nil }
        return closing
    }

    /// Positive structural markers of an interactive popup, picker, help view,
    /// artifact review panel, or `/tasks` panel drawn below the input box.
    private static func isOverlayRow(_ row: ScreenRow) -> Bool {
        let text = row.trimmedText
        guard !text.isEmpty else { return false }
        if text.hasPrefix("> ") || text == ">" || text.hasPrefix("› ") { return true }
        if text.hasPrefix("Keyboard:")
            || text.contains("↑/↓ Navigate")
            || text.contains("enter Select")
            || text.contains("enter Submit")
            || text.contains("esc Close")
            || text.contains("esc Go Back")
        {
            return true
        }
        if text == "No matches" || text == "Tasks" || text == "Switch Model"
            || text.hasPrefix("Action required (")
            || (text.hasPrefix("Antigravity CLI ") && text.contains("shortcuts"))
        {
            return true
        }
        return false
    }

    /// Footer badges/modes that change what Enter does (Vim Insert/Visual,
    /// code search, or bash mode), unlike arbitrary user `/statusline` output.
    private static func blockingFooterHint(of row: ScreenRow) -> String? {
        let text = row.trimmedText
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("-- INSERT --") || text.hasPrefix("-- VISUAL --") || text.hasPrefix("-- V-LINE --")
            || text.hasPrefix("activated code search mode")
            || text.hasPrefix("activated bash mode")
        {
            return text.components(separatedBy: "  ").first?.trimmingCharacters(in: .whitespaces) ?? text
        }
        return nil
    }

    /// The footer's count of running background tasks (`· N task(s)`).
    private static func runningTaskCount(in row: ScreenRow) -> Int? {
        let text = ScreenRow.normalizedSpaces(row.text)
        guard let match = text.firstMatch(of: #/(\d+)\s+task\(s\)/#) else { return nil }
        return Int(match.1)
    }

    /// Parses one running task row from the strip under the input box.
    private static func runningTaskStripRow(inText rawText: String, requireRunningSuffix: Bool) -> RunningTaskStripRow? {
        let text = ScreenRow.normalizedSpaces(rawText).trimmingCharacters(in: .whitespaces)
        let body = text.hasPrefix("> ") ? String(text.dropFirst(2)) : text
        guard let match = body.wholeMatch(of: #/\S \[\d{1,2}:\d{2}:\d{2}\]\s+(.*\S)/#) else { return nil }
        let rest = String(match.1)
        if let runningMatch = rest.wholeMatch(of: #/(.*\S)\s+running/#) {
            let command = normalizedTaskText(String(runningMatch.1))
            return command.isEmpty ? nil : RunningTaskStripRow(command: command, isTruncated: command.hasSuffix(cutMark))
        }
        if !requireRunningSuffix, rest.hasSuffix(cutMark) {
            let command = normalizedTaskText(rest)
            return command.isEmpty ? nil : RunningTaskStripRow(command: command, isTruncated: true)
        }
        return nil
    }

    private static func normalizedTaskText(_ text: String) -> String {
        ScreenRow.normalizedSpaces(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The `/tasks` panel right under the box's bottom rule: `Tasks`, then
    /// `Agent Backgrounded` and its rows. Any other section first, which no
    /// capture shows, reads as no panel.
    private static func taskPanel(in rows: [ScreenRow], below bottomRule: Int) -> TaskPanel? {
        let drawn = rows.indices.dropFirst(bottomRule + 1).filter { !rows[$0].isBlank }
        guard drawn.count >= 2, rows[drawn[0]].trimmedText == "Tasks",
            rows[drawn[1]].trimmedText == "Agent Backgrounded"
        else { return nil }
        var taskRows: [TaskPanel.Row] = []
        var marked: [Int] = []
        for index in rows.indices.dropFirst(drawn[1] + 1) {
            // `> ` or two blanks, a dot, the start time, the command, and the
            // status after the last gap of two or more blanks, which agy sets
            // at the right edge.
            let text = ScreenRow.normalizedSpaces(rows[index].text)
            guard let match = text.wholeMatch(of: #/(> |  )\S \[\d{1,2}:\d{2}:\d{2}\] (.*\S)\s{2,}(\S.*?)\s*/#)
            else { break }
            if match.1 == "> " { marked.append(taskRows.count) }
            taskRows.append(TaskPanel.Row(command: String(match.2), status: String(match.3)))
        }
        guard !taskRows.isEmpty else { return nil }
        return TaskPanel(rows: taskRows, selected: marked.count == 1 ? marked[0] : nil)
    }

    /// `> /tasks  View background tasks`: the selected row of the `/`
    /// popup, the command and its description.
    private static func slashSelection(_ row: String) -> SlashSelection? {
        guard let match = row.wholeMatch(of: #/> (/\S+)\s{2,}(\S.*)/#) else { return nil }
        return SlashSelection(command: String(match.1), description: String(match.2))
    }

    /// The footer's left side: the text up to the gap before the mode,
    /// model and effort agy sets at the right edge, or nothing when the row
    /// starts with those. The model and effort are dim; the mode is colored,
    /// or under `NO_COLOR` plain in one run with the blanks before it.
    private static func hint(of row: ScreenRow) -> String {
        guard let indent = row.indent, indent <= 2, row.run(at: indent)?.style.isDim == false else { return "" }
        let text = row.trimmedText
        let left = text.components(separatedBy: "  ").first ?? text
        return left.trimmingCharacters(in: .whitespaces)
    }

    private static let footerModePrefixes = ["accept-edits · ", "auto · ", "plan · "]
    private static let footerNonModelPrefixes = [
        "↑/↓ ", "Keyboard:", "enter ", "? for ", "esc to ", "press ", "Press ", "activated bash mode",
    ]

    /// The footer's right side (`[mode · ]Model[ · effort][ · N task(s) · /tasks]`),
    /// ignoring narrow footers where only the left hint fits.
    private static func footerModel(of row: ScreenRow) -> FooterModel? {
        guard let indent = row.indent else { return nil }
        let trimmed = ScreenRow.normalizedSpaces(row.text).trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        var right: String
        if indent <= 2 {
            if let gap = trimmed.firstRange(of: /\s{2,}/) {
                right = String(trimmed[gap.upperBound...])
            } else if row.run(at: indent)?.style.isDim == true
                || footerModePrefixes.contains(where: { trimmed.hasPrefix($0) })
            {
                right = trimmed
            } else {
                return nil
            }
        } else {
            right = trimmed
        }
        right = right.trimmingCharacters(in: .whitespaces)
        guard !right.isEmpty, !right.hasSuffix(cutMark), !right.contains(" | "),
            !footerNonModelPrefixes.contains(where: { right.hasPrefix($0) })
        else { return nil }
        right = right.replacing(/(?:\s*·\s*\d+\s+(?:task|subagent)\(s\)(?:\s*·\s*\/\S+)?)+$/, with: "")
        for prefix in footerModePrefixes where right.hasPrefix(prefix) {
            right = String(right.dropFirst(prefix.count))
            break
        }
        if let sep = right.range(of: " · ", options: .backwards) {
            let head = right[..<sep.lowerBound].trimmingCharacters(in: .whitespaces)
            let tail = right[sep.upperBound...].trimmingCharacters(in: .whitespaces)
            if !head.isEmpty, AgyModelCatalog.effortOrder.contains(tail) {
                return FooterModel(model: head, effort: tail)
            }
        }
        let model = right.trimmingCharacters(in: .whitespaces)
        return model.isEmpty ? nil : FooterModel(model: model, effort: nil)
    }

    /// Antigravity CLI's startup banner (`Antigravity CLI <version>`, account,
    /// `<Model>`, `<cwd>`) when no conversation output or slash command sits
    /// between it and the input box.
    private static func welcomeModel(in rows: [ScreenRow], from start: Int, upTo end: Int) -> FooterModel? {
        guard start < end else { return nil }
        let slice = rows[start..<end]
        guard let header = slice.indices.last(where: {
            rows[$0].trimmedText.wholeMatch(of: /^Antigravity CLI [0-9]+\.[0-9]+\S*$/) != nil
        }), header + 3 < end else { return nil }
        let modelRow = rows[header + 2].trimmedText
        let pathRow = rows[header + 3].trimmedText
        guard !modelRow.isEmpty, !modelRow.hasSuffix(cutMark),
            pathRow.hasPrefix("/") || pathRow.hasPrefix("~")
                || pathRow.wholeMatch(of: /^[A-Za-z]:[\\\/].*/) != nil,
            rows[(header + 4)..<end].allSatisfy(\.isBlank)
        else { return nil }
        let resolved = AgyModelCatalog.resolveDisplayLabel(modelRow, in: AgyModelCatalog.defaultChoices)
        return FooterModel(model: resolved.model, effort: resolved.effort)
    }

    private static let exitLine = "Resume with -c"
    /// The exit message's two rows and the shell's prompt.
    private static let exitTailRows = 4

    /// The first row of agy's exit message, at column 0, where neither a
    /// reply (column 2) nor a past prompt (`> `) starts.
    private static func isExitLine(_ row: ScreenRow) -> Bool {
        row.indent == 0 && row.trimmedText.hasPrefix(exitLine)
    }

    // MARK: A running turn

    /// A braille spinner (U+2801 to U+28FF), a blank and more text leading
    /// one of the bottom non-blank rows, as herdr's `spinner_working` rule
    /// reads it. agy replaces the spinner's row once the turn ends.
    private static func isSpinnerRow(_ row: ScreenRow) -> Bool {
        row.trimmedText.range(of: #"^[\x{2801}-\x{28FF}]+\s+\S"#, options: .regularExpression) != nil
    }

    private static func showsSpinner(_ rows: [ScreenRow]) -> Bool {
        rows.filter { !$0.isBlank }.suffix(spinnerRows).contains(where: isSpinnerRow)
    }

    private static func showsSigningIn(_ rows: [ScreenRow]) -> Bool {
        rows.filter { !$0.isBlank }.suffix(spinnerRows).contains {
            $0.trimmedText.range(of: #"^[\x{2801}-\x{28FF}]+\s+Signing in"#, options: .regularExpression) != nil
        }
    }

    private static func trailingShellCommands(
        in rows: [ScreenRow], from start: Int, upTo end: Int
    ) -> [ShellCommand] {
        guard start < end, end <= rows.count else { return [] }
        let above = Array(rows[start..<end])
        var cursor = above.count - 1
        while cursor >= 0 {
            if above[cursor].isBlank || isSpinnerRow(above[cursor]) {
                cursor -= 1
            } else {
                break
            }
        }
        guard cursor >= 0 else { return [] }
        var reversed: [ShellCommand] = []
        while cursor >= 0 {
            while cursor >= 0, above[cursor].isBlank {
                cursor -= 1
            }
            guard cursor >= 0 else { break }
            var header = cursor
            while header >= 0 {
                let row = above[header]
                if row.indent == 0, row.trimmedText.hasPrefix("● ! ") {
                    break
                }
                if !row.isBlank, (row.indent ?? 0) < 2 {
                    header = -1
                    break
                }
                if !row.isBlank, isNonShellBlockBoundary(row) {
                    header = -1
                    break
                }
                header -= 1
            }
            guard header >= 0,
                let parsed = parseShellCommandBlock(in: above, header: header, end: cursor)
            else {
                break
            }
            reversed.append(parsed)
            cursor = header - 1
        }
        return reversed.reversed()
    }

    private static func isNonShellBlockBoundary(_ row: ScreenRow) -> Bool {
        let text = row.trimmedText
        if text.hasPrefix("● ! ") { return false }
        return text.hasPrefix("●") || text.hasPrefix("○") || text.hasPrefix(">")
            || text.hasPrefix("─") || text.hasPrefix("⚠") || text.hasPrefix("▸")
            || isSpinnerRow(row)
    }

    private static func parseShellCommandBlock(
        in rows: [ScreenRow], header: Int, end: Int
    ) -> ShellCommand? {
        let headerRow = rows[header]
        guard headerRow.indent == 0, headerRow.trimmedText.hasPrefix("● ! ") else { return nil }
        let firstCommand = String(headerRow.trimmedText.dropFirst("● ! ".count))
            .trimmingCharacters(in: .whitespaces)
        var commandParts = [firstCommand]
        var index = header + 1
        var outputLines: [String] = []
        var sawOutputMarker = false

        while index <= end {
            let row = rows[index]
            if row.isBlank {
                if sawOutputMarker {
                    outputLines.append("")
                }
                index += 1
                continue
            }
            let text = row.trimmedText
            if !sawOutputMarker {
                if text.hasPrefix("⎿") {
                    sawOutputMarker = true
                    let firstOutput = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
                    if !firstOutput.isEmpty {
                        outputLines.append(firstOutput)
                    }
                } else if (row.indent ?? 0) >= 2, !isNonShellBlockBoundary(row) {
                    commandParts.append(text)
                } else {
                    return nil
                }
            } else {
                guard (row.indent ?? 0) >= 4, !text.hasPrefix("⎿"), !isNonShellBlockBoundary(row) else {
                    return nil
                }
                outputLines.append(text)
            }
            index += 1
        }

        while outputLines.last?.isEmpty == true {
            outputLines.removeLast()
        }
        let command = commandParts.filter { !$0.isEmpty }.joined(separator: " ")
        guard !command.isEmpty else { return nil }

        let bulletColor = headerRow.visibleRuns.first?.style.foreground
        let bulletRunning = bulletColor == .indexed(3) || bulletColor == .indexed(11)
        let rawOutput = outputLines.joined(separator: "\n")
        let trimmedOutput = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let outputSaysRunning = trimmedOutput == "Running…" || trimmedOutput == "Running..."
        let isRunning = bulletRunning || outputSaysRunning

        let output: String?
        if trimmedOutput.isEmpty || trimmedOutput == "(no output)" || outputSaysRunning {
            output = nil
        } else {
            let capped = ChatToolPreview(capping: rawOutput, limits: ChatToolPreview.expandedLimits).text
            output = capped.isEmpty ? nil : capped
        }
        return ShellCommand(command: command, output: output, isRunning: isRunning)
    }

    /// How many of the bottom non-blank rows herdr's rule looks in.
    private static let spinnerRows = 12

    // MARK: Dialogs

    /// The questions agy's dialogs ask (`Do you trust the contents of this`
    /// wraps at 40 columns), read near the bottom.
    private static let dialogQuestions = [
        "Accept this file edit?", "Run this command?", "Allow creation of this file?",
        "Do you trust the contents of this",
    ]

    /// A dialog's hint row, second from the bottom: `↑/↓ Navigate · …`, or
    /// `enter Submit` in a command's Amend field. The `/` and `@` popups
    /// draw the same hint row, under the box rather than in its place.
    private static func showsDialog(_ rows: [ScreenRow]) -> Bool {
        let bottom = rows.filter { !$0.isBlank }.suffix(dialogRows).map(\.trimmedText)
        if bottom.suffix(3).contains(where: { $0.hasPrefix("↑/↓ Navigate") || $0.hasPrefix("enter Submit") }) {
            return true
        }
        return bottom.contains { text in
            dialogQuestions.contains { text.hasPrefix($0) }
                || text.range(of: #"^Question \d+/\d+: "#, options: .regularExpression) != nil
        }
    }

    /// How many of the bottom rows a dialog's question is looked for in:
    /// the options, a wrapped option's rows, the hint row and the footer.
    private static let dialogRows = 16

    private static let surveyRows = 4

    private static func feedbackSurvey(in rows: [ScreenRow], from start: Int) -> SideNote? {
        guard start < rows.count else { return nil }
        let shown = rows[start...].indices.filter { !rows[$0].isBlank }.suffix(surveyRows)
        guard let row = shown.last(where: { surveyChoices(rows[$0].trimmedText).count > 1 }) else { return nil }
        var top = row
        while top > start, row - top < 3, !rows[top - 1].isBlank { top -= 1 }
        guard top < row else { return nil }
        let question = rows[top..<row].map(\.trimmedText).joined(separator: " ")
        var title = question
        var text = ""
        if let mark = question.range(of: "? ") {
            title = String(question[..<mark.lowerBound]) + "?"
            text = String(question[mark.upperBound...])
        }
        if title.hasSuffix(":") { title.removeLast() }
        if text.hasSuffix(":") { text.removeLast() }
        return SideNote(title: title, text: text, choices: surveyChoices(rows[row].trimmedText))
    }

    private static func surveyChoices(_ text: String) -> [SideNote.Choice] {
        var choices: [SideNote.Choice] = []
        for item in text.components(separatedBy: "  ") where !item.trimmingCharacters(in: .whitespaces).isEmpty {
            let characters = Array(item.trimmingCharacters(in: .whitespaces))
            guard characters.count > 4, characters[0] == "[", characters[1].isASCII, characters[1].isNumber,
                characters[2] == "]", characters[3] == " "
            else { return [] }
            choices.append(
                SideNote.Choice(
                    key: characters[1],
                    label: String(characters[4...]).trimmingCharacters(in: .whitespaces)))
        }
        return Set(choices.map(\.key)).count == choices.count ? choices : []
    }

    /// Whether the full-screen `/swarm board` TUI view (`alt+s`) is open.
    private static func showsSwarmBoard(_ rows: [ScreenRow], from start: Int) -> Bool {
        guard start < rows.count else { return false }
        let nonBlank = rows[start...].filter { !$0.isBlank }.map(\.trimmedText)
        if nonBlank.prefix(4).contains(where: { $0.hasPrefix("Swarm board \"") }) {
            return true
        }
        return nonBlank.suffix(3).contains {
            $0.contains("tab switch pane") && $0.contains("esc back")
        }
    }

    // MARK: Background work evidence

    /// What this screen proves about the conversation's running Antigravity CLI
    /// Background Work (`agy:task:*` and `agy:subagent:*`).
    ///
    /// - `hasExited` stops both tasks and subagents, since subagents run in the
    ///   same `agy` process.
    /// - `taskPanel` (`/tasks`) lists every background task of the conversation,
    ///   newest first, with its live status (`running`, `cancelled`, `completed`).
    /// - An unobstructed composer box (`composer != nil && below == nil`) always
    ///   lists running tasks directly under `bottomRule`, regardless of terminal
    ///   width; when neither tasks nor a foreground turn run there, any task the
    ///   transcript still lists as running has already ended (for instance after
    ///   `k` in `/tasks` or after an interrupted turn held its completion notice).
    ///   Subagents never list under the box or in `/tasks`, so `!showsRunningTasks`
    ///   never ends `agy:subagent:*`.
    /// - Under a popup (`below != nil` without `taskPanel`) or dialog, a visible
    ///   footer task count still confirms running tasks, while its absence is
    ///   inconclusive.
    package func backgroundWorkEvidence(
        for items: [ChatBackgroundWorkItem], at now: Date
    ) -> [String: ChatBackgroundWorkEvidence] {
        let runningItems = items.filter {
            $0.state == .running && ($0.id.hasPrefix("agy:task:") || $0.id.hasPrefix("agy:subagent:"))
        }
        guard !runningItems.isEmpty else { return [:] }

        if hasExited {
            var evidence: [String: ChatBackgroundWorkEvidence] = [:]
            for item in runningItems {
                evidence[item.id] = ChatBackgroundWorkEvidence(endedState: .stopped, endedAt: now)
            }
            return evidence
        }

        let taskItems = runningItems.filter { $0.id.hasPrefix("agy:task:") }
        guard !taskItems.isEmpty else { return [:] }

        if let panel = taskPanel {
            var evidence: [String: ChatBackgroundWorkEvidence] = [:]
            let anyRunning = panel.rows.contains(where: \.isRunning)
            for item in taskItems {
                let matches = panel.rows.filter {
                    Self.matchesTaskItem(
                        screenCommand: $0.command, isTruncated: $0.command.hasSuffix(Self.cutMark), item: item)
                }
                if matches.contains(where: \.isRunning) {
                    evidence[item.id] = ChatBackgroundWorkEvidence(lastSeenAt: now)
                } else if !anyRunning {
                    if !showsRunningTurn {
                        let ended = matches.first.map { Self.endedState(forPanelStatus: $0.status) } ?? .stopped
                        evidence[item.id] = ChatBackgroundWorkEvidence(endedState: ended, endedAt: now)
                    }
                } else if item.kind == .command, Self.hasDistinctCommandTitle(item) {
                    if !showsRunningTurn {
                        if let newest = matches.first, newest.hasEnded {
                            evidence[item.id] = ChatBackgroundWorkEvidence(
                                endedState: Self.endedState(forPanelStatus: newest.status), endedAt: now)
                        } else if matches.isEmpty {
                            evidence[item.id] = ChatBackgroundWorkEvidence(endedState: .stopped, endedAt: now)
                        }
                    }
                } else if item.kind == .timer, !showsRunningTurn, let newest = matches.first, newest.hasEnded {
                    evidence[item.id] = ChatBackgroundWorkEvidence(
                        endedState: Self.endedState(forPanelStatus: newest.status), endedAt: now)
                } else {
                    evidence[item.id] = ChatBackgroundWorkEvidence(lastSeenAt: now)
                }
            }
            return evidence
        }

        if composer != nil, below == nil {
            var evidence: [String: ChatBackgroundWorkEvidence] = [:]
            if !showsRunningTasks {
                guard !showsRunningTurn else { return [:] }
                for item in taskItems {
                    evidence[item.id] = ChatBackgroundWorkEvidence(endedState: .stopped, endedAt: now)
                }
                return evidence
            }
            let stripCoversAllRunning =
                !runningTaskStripRows.isEmpty && footerRunningTaskCount == runningTaskStripRows.count
            for item in taskItems {
                let matchedInStrip = runningTaskStripRows.contains {
                    Self.matchesTaskItem(screenCommand: $0.command, isTruncated: $0.isTruncated, item: item)
                }
                if matchedInStrip {
                    evidence[item.id] = ChatBackgroundWorkEvidence(lastSeenAt: now)
                } else if !showsRunningTurn, stripCoversAllRunning,
                    item.kind == .command, Self.hasDistinctCommandTitle(item)
                {
                    evidence[item.id] = ChatBackgroundWorkEvidence(endedState: .stopped, endedAt: now)
                } else {
                    evidence[item.id] = ChatBackgroundWorkEvidence(lastSeenAt: now)
                }
            }
            return evidence
        }

        if showsRunningTasks {
            var evidence: [String: ChatBackgroundWorkEvidence] = [:]
            for item in taskItems {
                evidence[item.id] = ChatBackgroundWorkEvidence(lastSeenAt: now)
            }
            return evidence
        }

        return [:]
    }

    private static func hasDistinctCommandTitle(_ item: ChatBackgroundWorkItem) -> Bool {
        let trimmed = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != "Command" && trimmed != String(localized: "Command")
    }

    private static func matchesTaskItem(
        screenCommand: String, isTruncated: Bool, item: ChatBackgroundWorkItem
    ) -> Bool {
        var candidates = [item.title, item.subtitle].compactMap(\.self)
        if item.kind == .timer, let subtitle = item.subtitle, !subtitle.isEmpty {
            candidates.append("\(subtitle) timer")
        }
        return candidates.contains {
            taskTextMatches(screenCommand: screenCommand, isTruncated: isTruncated, candidate: $0)
        }
    }

    private static func taskTextMatches(screenCommand: String, isTruncated: Bool, candidate: String) -> Bool {
        let screen = normalizedTaskText(screenCommand)
        let target = normalizedTaskText(candidate)
        guard !screen.isEmpty, !target.isEmpty else { return false }
        if screen == target { return true }
        if isTruncated || screen.hasSuffix(cutMark) {
            let rawPrefix = screen.hasSuffix(cutMark) ? String(screen.dropLast(cutMark.count)) : screen
            let prefix = rawPrefix.trimmingCharacters(in: .whitespaces)
            if !prefix.isEmpty, target.hasPrefix(prefix) { return true }
        }
        return false
    }

    private static func endedState(forPanelStatus status: String) -> ChatBackgroundWorkItem.State {
        if status == "cancelled" { return .stopped }
        if status.hasPrefix("failed") { return .failed }
        if status.hasPrefix("completed") {
            if let match = status.firstMatch(of: #/completed \(exit (-?\d+)\)/#), let code = Int(match.1) {
                return code == 0 ? .completed : .failed
            }
            return .completed
        }
        return .stopped
    }
}
