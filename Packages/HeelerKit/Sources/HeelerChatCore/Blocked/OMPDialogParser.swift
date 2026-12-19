import Foundation
import HeelerCore

/// Reads Oh My Pi's dialog panels from a visible-screen read.
///
/// OMP draws a dialog as a rounded panel titled in its top border,
/// `╭─ Allow tool: bash ─…╮`, with `├─…┤` rules between its sections in
/// 18.x and one borderless-section column for 19.2.1's `HtmlFormDialog`.
/// The panel is either the screen's last row, rests directly on the status
/// band, or (in 19.2.1) sits just above the working-status row above the
/// status band. Tool renderings in the history are panels too, but untitled
/// (`╭───╮`) or with a rule before the title (`╭─── Ask 1 questions`), and
/// never carry `╭─ Title ─╮`. A tool approval, legacy single-select `Ask`,
/// and 19.2.1 `HtmlFormDialog` radio/checkbox/review pages are known
/// dialogs; any other titled panel holds sending as an excerpt for the
/// generic card. OMP binds no digits, so the excerpt offers none.
package enum OMPDialogParser {
    package static func parse(_ screen: ANSIScreen) -> DialogParseResult {
        guard let panel = OMPPanel.bottom(of: screen) else { return .none }
        if panel.title?.hasPrefix(ChatSideQuestionRules.command + " ") == true { return .none }
        guard let title = panel.title else {
            return unrecognized(panel, on: screen, String(localized: "The top of Oh My Pi's panel is off screen."))
        }
        if title.hasPrefix(approvalPrefix) {
            return approval(panel, title: title, on: screen)
        }
        if title == "Ask" {
            if panel.sections.count == 1 {
                return htmlForm(panel, progress: nil, on: screen)
            }
            return ask(panel, on: screen)
        }
        if let progress = htmlFormProgress(from: title), panel.sections.count == 1 {
            return htmlForm(panel, progress: progress, on: screen)
        }
        return unrecognized(panel, on: screen, String(localized: "Heeler does not know Oh My Pi's \u{201C}\(title)\u{201D} panel."))
    }

    private static let approvalPrefix = "Allow tool:"

    /// `Allow tool: <name>`, its details (`Command:`, `Reason:`, `Origin:`
    /// and per-tool rows), then `ctrl+q approve · esc deny · …`. Typing goes
    /// to the prompt below, which turns the footer's tail into `deny and
    /// send`, so the footer stays out of the fingerprint. Before 18.12 plain
    /// Enter does nothing; 18.12 lists the choices under the details, which
    /// arrow keys and Enter answer (see `approvalChoices`).
    private static func approval(_ panel: OMPPanel, title: String, on screen: ANSIScreen) -> DialogParseResult {
        guard panel.sections.count > 1, let footer = panel.sections.last else {
            return unrecognized(panel, on: screen, String(localized: "The approval's keys are not on screen."))
        }
        let keys = footer.map(\.text).joined(separator: " ")
        guard keys.contains(" approve"), keys.contains(" deny") else {
            return unrecognized(panel, on: screen, String(localized: "The approval's keys are not on screen."))
        }
        let details = panel.sections.dropLast().flatMap { $0 }
        let choices = approvalChoices(details)
        let body = details.dropLast(choices?.rows ?? 0).map(\.text)
        var subject = DialogSubject()
        subject.toolName = String(title.dropFirst(approvalPrefix.count)).trimmingCharacters(in: .whitespaces)
        subject.command = value(of: "Command:", in: body).map { command in
            // A command too long for its row ends in `…`.
            command.hasSuffix("…") ? String(command.dropLast()).trimmingCharacters(in: .whitespaces) : command
        }
        subject.reason = value(of: "Reason:", in: body)
        // OMP ignores ctrl+q and Enter for 500 ms after drawing the panel;
        // the store waits that out. ctrl+enter reads as Enter without kitty
        // keys. The options follow the list's order, so an ordinal is its
        // row; a draft hides the list's focus behind its Deny row.
        let isGuarded = keys.contains("deny and send")
        let focused = isGuarded ? nil : choices?.focused
        var options = [
            DialogOption(
                ordinal: 1, number: nil, label: String(localized: "Approve"), shortcut: "ctrl+q", role: .approve, isFocused: focused == 1)
        ]
        if let session = choices?.sessionLabel {
            options.append(
                DialogOption(
                    ordinal: 2, number: nil, label: session, role: .approvePersistent, isFocused: focused == 2))
        }
        options.append(
            DialogOption(
                ordinal: options.count + 1, number: nil, label: String(localized: "Deny"), shortcut: "esc", role: .decline,
                isFocused: focused == options.count + 1))
        return .dialog(
            BlockedDialog(
                kind: .ompApproval, title: title, sourceSuffix: nil, positionLabel: nil, body: body, progress: nil,
                options: options, rows: panel.rows,
                fingerprint: DialogFingerprint(
                    program: .omp, kind: .ompApproval, title: title, sourceSuffix: nil, body: body, progress: nil,
                    options: options),
                focus: DialogFocusState(focusedOrdinal: focused, composerDraftGuard: isGuarded), subject: subject))
    }

    /// Oh My Pi 18.12's choices, the details' last rows: `Approve`, then
    /// `Approve <subject> for this session` when the approval policy offers
    /// it, then `Deny`, which reads `Deny and send message` while the prompt
    /// holds a draft. The pointer leads the focused row, the others are
    /// indented to its label, and ↑/↓ wrap around. While a draft is typed
    /// the pointer stays on Deny and arrow keys edit the draft.
    private static func approvalChoices(_ lines: [OMPPanel.Line]) -> ApprovalChoices? {
        for count in [3, 2] where lines.count >= count {
            let rows = Array(lines.suffix(count))
            let read = rows.compactMap { pointed($0.text) }
            guard read.count == count, let focused = read.firstIndex(where: \.isFocused),
                read.filter(\.isFocused).count == 1,
                rows.indices.allSatisfy({ $0 == focused || rows[$0].indent == rows[focused].indent + 2 }),
                read.first?.rest == "Approve", let deny = read.last?.rest, deny == "Deny" || deny == denyAndSend
            else { continue }
            guard count == 3 else { return ApprovalChoices(rows: 2, sessionLabel: nil, focused: focused + 1) }
            let session = read[1].rest
            guard session.hasPrefix("Approve "), session.hasSuffix(" for this session") else { continue }
            return ApprovalChoices(rows: 3, sessionLabel: session, focused: focused + 1)
        }
        return nil
    }

    private struct ApprovalChoices {
        /// How many of the details' last rows the list takes.
        let rows: Int
        /// The session row's label as printed.
        let sessionLabel: String?
        /// The pointer's row, 1-based.
        let focused: Int
    }

    private static let denyAndSend = "Deny and send message"

    /// `Ask`, one page per question. Several questions add a tab row above
    /// the question (`fruit    size    Submit`, the active tab bold on a
    /// fill). Below a rule, one row per option, `<pointer> <radio> label`,
    /// the pointer on the focused one and the typed `Other` last; then the
    /// key hints. Digits do nothing; arrows move and Enter answers, turning
    /// to the next tab. The Submit tab reviews the answers above a lone
    /// `Submit`. While the prompt below holds a draft, the hints ask to
    /// finish it first and keys go to the draft.
    ///
    /// Only the radio glyph seen live is read. Any other row, such as a
    /// multi-select question's or an option's description, leaves the
    /// question to the terminal.
    private static func ask(_ panel: OMPPanel, on screen: ANSIScreen) -> DialogParseResult {
        let layout = String(localized: "Heeler doesn't know this question's layout. Answer it with these keys or in the terminal.")
        guard panel.sections.count == 3, let footer = panel.sections[2].first?.text else {
            return unrecognized(panel, on: screen, layout)
        }
        var header = panel.sections[0]
        var tabs: [String] = []
        var activeTab: String?
        if let first = header.first, first.indent >= 2 {
            tabs = first.text.replacingOccurrences(of: #"\s{2,}"#, with: "\u{1F}", options: .regularExpression)
                .split(separator: "\u{1F}").map(String.init)
            activeTab = first.row.runs.first { $0.style.isBold && $0.style.background != nil }
                .map { $0.text.trimmingCharacters(in: .whitespaces) }
            guard let activeTab, tabs.contains(activeTab) else { return unrecognized(panel, on: screen, layout) }
            header.removeFirst()
        }
        let question = header.map(\.text).joined(separator: " ")
        guard !question.isEmpty else { return unrecognized(panel, on: screen, layout) }
        let isGuarded = footer.hasPrefix(draftGuardFooter)
        let headers = tabs.last == submitTab ? Array(tabs.dropLast()) : tabs
        if activeTab == submitTab, question == reviewTitle {
            guard isGuarded || footer.contains("submit") else { return unrecognized(panel, on: screen, layout) }
            return review(panel, headers: headers, isGuarded: isGuarded)
                ?? unrecognized(panel, on: screen, layout)
        }
        // Rows come first: a multi-select page's footer reads `toggle ·
        // submit`, never `select`, and is still a question Heeler leaves
        // to the terminal.
        var options: [DialogOption] = []
        for line in panel.sections[1] {
            guard let (label, isFocused) = choice(line.text) else {
                return unrecognized(
                    panel, on: screen,
                    String(localized: "Heeler answers only Oh My Pi's single-select questions. Answer this one in the terminal."))
            }
            options.append(
                DialogOption(
                    ordinal: options.count + 1, number: nil, label: label,
                    role: label == otherLabel ? .otherText : .answer, isFocused: isFocused))
        }
        guard isGuarded || footer.contains("select"), options.contains(where: { $0.role == .answer }) else {
            return unrecognized(panel, on: screen, layout)
        }
        let focused = options.filter(\.isFocused)
        var subject = DialogSubject()
        subject.question = question
        subject.questionHeaders = headers
        return .dialog(
            BlockedDialog(
                kind: .ompQuestion, title: question, sourceSuffix: nil, positionLabel: nil, body: [question],
                progress: activeTab, options: options, rows: panel.rows,
                fingerprint: DialogFingerprint(
                    program: .omp, kind: .ompQuestion, title: question, sourceSuffix: nil, body: [question],
                    progress: activeTab, options: options),
                focus: DialogFocusState(
                    focusedOrdinal: focused.count == 1 ? focused.first?.ordinal : nil, composerDraftGuard: isGuarded),
                subject: subject))
    }

    /// `Review answers`: `1. fruit: apple` per question, then `Submit`.
    private static func review(_ panel: OMPPanel, headers: [String], isGuarded: Bool) -> DialogParseResult? {
        var answers: [DialogSubject.ReviewAnswer] = []
        var body: [String] = []
        var submit: DialogOption?
        for line in panel.sections[1] {
            guard submit == nil else { return nil }
            if let (label, isFocused) = pointed(line.text), label == submitTab {
                submit = DialogOption(ordinal: 1, number: nil, label: label, role: .submit, isFocused: isFocused)
            } else if line.text.range(of: #"^\d+\. "#, options: .regularExpression) != nil,
                let colon = line.text.range(of: ": ")
            {
                let name = line.text[..<colon.lowerBound].drop { $0 != " " }.trimmingCharacters(in: .whitespaces)
                answers.append(
                    DialogSubject.ReviewAnswer(
                        question: name, answer: String(line.text[colon.upperBound...])))
                body.append(line.text)
            } else {
                return nil
            }
        }
        guard let submit, !answers.isEmpty, answers.count == headers.count else { return nil }
        var subject = DialogSubject()
        subject.questionHeaders = headers
        subject.reviewAnswers = answers
        return .dialog(
            BlockedDialog(
                kind: .ompQuestionReview, title: reviewTitle, sourceSuffix: nil, positionLabel: nil, body: body,
                progress: reviewTitle, options: [submit], rows: panel.rows,
                fingerprint: DialogFingerprint(
                    program: .omp, kind: .ompQuestionReview, title: reviewTitle, sourceSuffix: nil, body: body,
                    progress: reviewTitle, options: [submit]),
                focus: DialogFocusState(
                    focusedOrdinal: submit.isFocused ? submit.ordinal : nil, composerDraftGuard: isGuarded),
                subject: subject))
    }

    // MARK: HTML form dialog (OMP 19.2.1+)

    private struct HTMLFormProgress {
        let answered: Int
        let total: Int
    }

    /// `Ask · 1 of 2 answered` -> `(1, 2)`.
    private static func htmlFormProgress(from title: String) -> HTMLFormProgress? {
        guard let match = title.wholeMatch(of: /Ask · (\d+) of (\d+) answered/),
            let answered = Int(match.1), let total = Int(match.2), total > 0
        else { return nil }
        return HTMLFormProgress(answered: answered, total: total)
    }

    /// Oh My Pi 19.2.1's `HtmlFormDialog`: one section without `├─…┤` rules,
    /// showing the open field's group (legend, optional caption, choice rows
    /// with Unicode `◉`/`○` or `☑`/`☐`, `<select>` dropdown `│ ‹ … ›  i/n`,
    /// single-line `<input>` `│ …`, or multi-line `<textarea>` with 4+ `│`
    /// rows), neighboring questions folded to `✓`/`○`/`!` + summary, and a
    /// trailing `Submit` row (or a `⚠ Sending your message skips…` warning
    /// when the composer below holds a draft).
    private static func htmlForm(
        _ panel: OMPPanel, progress: HTMLFormProgress?, on screen: ANSIScreen
    ) -> DialogParseResult {
        let unsupported = String(
            localized: "Heeler doesn't know this question's layout. Answer it in the terminal.")
        guard let rawSection = panel.rawSections.first, !rawSection.isEmpty else {
            return unrecognized(panel, on: screen, unsupported)
        }

        // Strip trailing skip-notice rows (`⚠ Sending your message skips…`)
        // drawn below the scrollable body when the composer holds a draft.
        var bodyRows = rawSection
        var isGuarded = false
        if let warningIndex = bodyRows.lastIndex(where: { $0?.text.hasPrefix(htmlSkipNoticePrefix) == true }) {
            isGuarded = true
            bodyRows = Array(bodyRows[..<warningIndex])
        }

        // Strip a right-edge scrollbar column (`█`/`│`) drawn when the column
        // overflows its viewport, so scrolled options keep their clean labels
        // and blank rows stay blank block separators.
        let (cleanedRows, hadScrollbar) = strippingScrollbar(from: bodyRows)

        var blocks = splitBlocks(cleanedRows)
        guard !blocks.isEmpty else { return unrecognized(panel, on: screen, unsupported) }

        // Trailing `Submit` block (`  Submit` or `❯ Submit`, optionally with `N flagged`).
        var hasSubmitRow = false
        var submitFocused = false
        if let last = blocks.last, last.count == 1, let submit = parseHTMLSubmit(last[0]) {
            hasSubmitRow = true
            submitFocused = submit.isFocused
            blocks.removeLast()
        }

        // Locate the single open field block (choice, select dropdown, or
        // text/number/textarea).
        let openBlockIndices = blocks.indices.filter { index in
            isHTMLOpenFieldBlock(blocks[index])
        }
        guard openBlockIndices.count <= 1 else { return unrecognized(panel, on: screen, unsupported) }

        if let openIndex = openBlockIndices.first {
            let openBlock = blocks[openIndex]
            guard let parsed = parseHTMLOpenBlock(openBlock, hadScrollbar: hadScrollbar) else {
                return unrecognized(panel, on: screen, unsupported)
            }
            var foldedBefore: [String] = []
            for block in blocks[..<openIndex] {
                if let folded = parseHTMLFoldedBlock(block) {
                    foldedBefore.append(folded.question)
                }
            }
            var foldedAfter: [String] = []
            for block in blocks[(openIndex + 1)...] {
                if let folded = parseHTMLFoldedBlock(block) {
                    foldedAfter.append(folded.question)
                }
            }
            let allQuestions = foldedBefore + [parsed.question] + foldedAfter
            let questionHeaders: [String]
            let pageProgress: String?
            if let progress, progress.total > 1 {
                if allQuestions.count == progress.total {
                    questionHeaders = allQuestions
                    pageProgress = "Question \(foldedBefore.count + 1)/\(progress.total)"
                } else {
                    questionHeaders = allQuestions.count > 1 ? allQuestions : []
                    pageProgress = nil
                }
            } else {
                questionHeaders = []
                pageProgress = nil
            }
            var subject = DialogSubject()
            subject.question = parsed.question
            subject.questionHeaders = questionHeaders
            subject.escReleasesFocus = true
            subject.ompFieldKind = parsed.fieldKind
            subject.ompNoteTarget = parsed.noteTarget
            return .dialog(
                BlockedDialog(
                    kind: .ompQuestion, title: parsed.question, sourceSuffix: nil, positionLabel: nil,
                    body: parsed.body, progress: pageProgress, options: parsed.options, rows: panel.rows,
                    fingerprint: DialogFingerprint(
                        program: .omp, kind: .ompQuestion, title: parsed.question, sourceSuffix: nil,
                        body: parsed.body, progress: pageProgress, options: parsed.fingerprintOptions),
                    focus: DialogFocusState(
                        focusedOrdinal: parsed.focusedOrdinal, checked: parsed.checked, inputText: parsed.inputText,
                        notesText: parsed.notesText, composerDraftGuard: isGuarded,
                        keysMissOptions: parsed.focusedOrdinal == nil, dropdownOpen: parsed.dropdownOpen,
                        notedOrdinals: parsed.notedOrdinals),
                    subject: subject))
        }

        // No open field block: if every block from the first folded question
        // on is a folded question above a Submit row, this is the Submit /
        // review view.
        guard hasSubmitRow, !blocks.isEmpty else { return unrecognized(panel, on: screen, unsupported) }
        var reviewAnswers: [DialogSubject.ReviewAnswer] = []
        var reviewAnswerItems: [[String]?] = []
        var headers: [String] = []
        var body: [String] = []
        for block in blocks {
            guard let folded = parseHTMLFoldedBlock(block) else {
                if reviewAnswers.isEmpty { continue }
                return unrecognized(panel, on: screen, unsupported)
            }
            headers.append(folded.question)
            reviewAnswers.append(DialogSubject.ReviewAnswer(question: folded.question, answer: folded.answer))
            reviewAnswerItems.append(folded.items)
            body.append(folded.answer.isEmpty ? folded.question : "\(folded.question): \(folded.answer)")
        }
        guard !reviewAnswers.isEmpty else { return unrecognized(panel, on: screen, unsupported) }
        let submit = DialogOption(ordinal: 1, number: nil, label: submitTab, role: .submit, isFocused: submitFocused)
        var subject = DialogSubject()
        subject.questionHeaders = headers
        subject.reviewAnswers = reviewAnswers
        subject.reviewAnswerItems = reviewAnswerItems
        subject.escReleasesFocus = true
        return .dialog(
            BlockedDialog(
                kind: .ompQuestionReview, title: reviewTitle, sourceSuffix: nil, positionLabel: nil, body: body,
                progress: reviewTitle, options: [submit], rows: panel.rows,
                fingerprint: DialogFingerprint(
                    program: .omp, kind: .ompQuestionReview, title: reviewTitle, sourceSuffix: nil, body: body,
                    progress: reviewTitle, options: [submit]),
                focus: DialogFocusState(
                    focusedOrdinal: submitFocused ? submit.ordinal : nil, composerDraftGuard: isGuarded,
                    keysMissOptions: !submitFocused),
                subject: subject))
    }

    private static let htmlSkipNoticePrefix = "⚠ "

    private static func strippingScrollbar(from rows: [OMPPanel.Line?]) -> (rows: [OMPPanel.Line?], stripped: Bool) {
        let nonNil = rows.compactMap { $0 }
        guard nonNil.count >= 2,
            nonNil.allSatisfy({ line in
                let inner = line.rawInner
                return inner.hasSuffix("█ ") || inner.hasSuffix("│ ")
            })
        else { return (rows, false) }
        let stripped: [OMPPanel.Line?] = rows.map { line in
            guard let line else { return nil }
            let withoutBar = line.rawInner.dropLast(2)
            let trimmed = withoutBar.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            let indent = withoutBar.prefix { ScreenRow.isBlank($0) }.count
            return OMPPanel.Line(text: trimmed, indent: indent, row: line.row, rawInner: String(withoutBar))
        }
        return (stripped, true)
    }

    private static func splitBlocks(_ rows: [OMPPanel.Line?]) -> [[OMPPanel.Line]] {
        var blocks: [[OMPPanel.Line]] = []
        var current: [OMPPanel.Line] = []
        for row in rows {
            if let row {
                current.append(row)
            } else if !current.isEmpty {
                blocks.append(current)
                current = []
            }
        }
        if !current.isEmpty { blocks.append(current) }
        return blocks
    }

    private static func parseHTMLSubmit(_ line: OMPPanel.Line) -> (isFocused: Bool, Void)? {
        guard let (rest, isFocused) = pointed(line.text) else { return nil }
        guard rest == submitTab || rest.range(of: #"^Submit\s+\d+ flagged$"#, options: .regularExpression) != nil else {
            return nil
        }
        // Focused `❯ Submit` sits at indent 1; unfocused `  Submit` sits at indent 3.
        guard isFocused ? line.indent == 1 : line.indent >= 2 else { return nil }
        return (isFocused, ())
    }

    /// Whether `block` is an open HTML form field (choice list, select
    /// dropdown, or single-/multi-line text bar).
    private static func isHTMLOpenFieldBlock(_ block: [OMPPanel.Line]) -> Bool {
        block.contains(where: isHTMLChoiceStart) || block.contains(where: isHTMLBarLine)
    }

    /// An open `<select>`, `<input>`, or `<textarea>` bar row: `  │ ...`
    /// (indent 3 inside the box's 1-space padding).
    private static func isHTMLBarLine(_ line: OMPPanel.Line) -> Bool {
        guard line.indent == 3, line.text.hasPrefix("│") else { return false }
        guard let first = line.text.dropFirst().first else { return true }
        return ScreenRow.isBlank(first)
    }

    /// Whether `line` starts an open HTML form radio/checkbox option row.
    /// Open options have `❯ ` at indent 1 or unfocused `◉`/`○`/`☑`/`☐` at
    /// indent >= 3, which distinguishes them from folded unanswered questions
    /// (`○ Question…` at indent 1).
    private static func isHTMLChoiceStart(_ line: OMPPanel.Line) -> Bool {
        parseHTMLChoiceLine(line) != nil
    }

    private struct ParsedHTMLOpenBlock {
        let question: String
        let body: [String]
        let options: [DialogOption]
        let fingerprintOptions: [DialogOption]
        let focusedOrdinal: Int?
        let checked: Set<Int>
        let inputText: String?
        let notesText: String?
        let noteTarget: String?
        let dropdownOpen: Bool
        let fieldKind: DialogSubject.OMPFieldKind
        var notedOrdinals: Set<Int> = []
    }

    private static func parseHTMLOpenBlock(
        _ block: [OMPPanel.Line], hadScrollbar: Bool
    ) -> ParsedHTMLOpenBlock? {
        if block.contains(where: isHTMLChoiceStart) {
            return parseHTMLChoiceBlock(block)
        }
        if let firstBar = block.firstIndex(where: isHTMLBarLine), firstBar > 0 {
            if parseHTMLSelectValue(block[firstBar]) != nil {
                return parseHTMLSelectBlock(block, firstBar: firstBar)
            }
            return parseHTMLTextBlock(block, firstBar: firstBar, hadScrollbar: hadScrollbar)
        }
        return nil
    }

    private struct HTMLFieldLabel {
        let text: String
        let isFocused: Bool
        let isRequired: Bool
        let rangeHint: String?
    }

    /// Parses an OMP `labelLine`: `❯ Label *  1–10` (focused at indent 1) or
    /// `  Label *  1–10` (unfocused at indent 3).
    private static func parseHTMLFieldLabel(_ line: OMPPanel.Line) -> HTMLFieldLabel? {
        guard let (rest, isFocused) = pointed(line.text) else { return nil }
        guard isFocused ? line.indent == 1 : line.indent >= 2 else { return nil }
        var text = rest
        var rangeHint: String?
        if let match = text.firstMatch(
            of: #/\s{2}(-?\d+(?:\.\d+)?–-?\d+(?:\.\d+)?|≥ -?\d+(?:\.\d+)?|≤ -?\d+(?:\.\d+)?)$/#)
        {
            rangeHint = String(match.1)
            text = String(text[..<match.range.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        var isRequired = false
        if text.hasSuffix(" *") {
            isRequired = true
            text = String(text.dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        guard !text.isEmpty else { return nil }
        return HTMLFieldLabel(text: text, isFocused: isFocused, isRequired: isRequired, rangeHint: rangeHint)
    }

    private static func parseHTMLBarLabel(
        _ block: [OMPPanel.Line], firstBar: Int
    ) -> (label: HTMLFieldLabel, prefix: [OMPPanel.Line])? {
        let line = block[firstBar - 1]
        if let label = parseHTMLFieldLabel(line) {
            return (label, Array(block[..<(firstBar - 1)]))
        }
        guard firstBar > 1, line.indent == 1, line.text.count == 1, line.text.first.map(pointers.contains) == true
        else { return nil }
        let legend = block[..<(firstBar - 1)].map(\.text).joined(separator: " ")
        return (HTMLFieldLabel(text: legend, isFocused: true, isRequired: false, rangeHint: nil), [])
    }

    /// Parses an inline option note pair (`Note for <label> · enter save…` +
    /// `<text>▏`) starting at `index` in `lines`.
    private static func parseHTMLInlineNote(
        in lines: [OMPPanel.Line], at index: Int
    ) -> (target: String, text: String, rows: Int)? {
        guard lines.indices.contains(index + 1) else { return nil }
        let header = lines[index]
        let value = lines[index + 1]
        guard header.indent >= 4, value.indent >= 4,
            header.text.hasPrefix("Note for "),
            let sep = header.text.range(of: " · enter save")
        else { return nil }
        let target = String(header.text[header.text.index(header.text.startIndex, offsetBy: "Note for ".count)..<sep.lowerBound])
            .trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty else { return nil }
        var end = index + 2
        while lines.indices.contains(end), lines[end].indent == value.indent,
            !htmlChoiceErrors.contains(lines[end].text)
        {
            end += 1
        }
        let text = lines[(index + 1)..<end].map(\.text).joined(separator: " ")
            .replacingOccurrences(of: "▏", with: "").trimmingCharacters(in: .whitespaces)
        return (target, text, end - index)
    }

    /// Parses a `<select>` value row: `│ ‹ US East ›  1/4`.
    private static func parseHTMLSelectValue(
        _ line: OMPPanel.Line
    ) -> (label: String, currentIndex: Int, total: Int)? {
        guard isHTMLBarLine(line) else { return nil }
        let afterBar = line.text.dropFirst().trimmingCharacters(in: .whitespaces)
        guard let match = afterBar.wholeMatch(of: #/‹\s+(.+?)\s+›\s+(\d+)\/(\d+)/#),
            let current = Int(match.2), let total = Int(match.3),
            total > 0, (1...total).contains(current)
        else { return nil }
        let label = String(match.1).trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty else { return nil }
        return (label, current, total)
    }

    /// Parses an open `<select>` single dropdown block (closed or with an open
    /// dropdown overlay or inline note overlay).
    private static func parseHTMLSelectBlock(
        _ block: [OMPPanel.Line], firstBar: Int
    ) -> ParsedHTMLOpenBlock? {
        guard let value = parseHTMLSelectValue(block[firstBar]),
            let (label, prefixLines) = parseHTMLBarLabel(block, firstBar: firstBar)
        else { return nil }
        let body: [String]
        if prefixLines.isEmpty {
            body = [label.text]
        } else {
            body = [prefixLines.map(\.text).joined(separator: " "), label.text]
        }

        var dropdownOpen = false
        var notesText: String?
        var noteTarget: String?
        var errorLines: [String] = []

        var i = firstBar + 1
        while i < block.count {
            let line = block[i]
            if notesText == nil, let note = parseHTMLInlineNote(in: block, at: i) {
                noteTarget = note.target
                notesText = note.text
                i += note.rows
                continue
            }
            if line.indent == 3,
                line.text.hasPrefix("╭") || line.text.hasPrefix("╰")
                    || (line.text.hasPrefix("│") && line.text.hasSuffix("│"))
            {
                dropdownOpen = true
                i += 1
                continue
            }
            if line.indent >= 4 {
                errorLines.append(line.text)
                i += 1
                continue
            }
            return nil
        }

        let options = (1...value.total).map { ordinal in
            DialogOption(
                ordinal: ordinal, number: nil,
                label: ordinal == value.currentIndex ? value.label : "",
                role: .answer, isFocused: label.isFocused && ordinal == value.currentIndex)
        }
        // Stable synthetic option for fingerprinting so cycling left/right
        // through `1/N … N/N` keeps the same dialog fingerprint.
        let fingerprintOptions = [
            DialogOption(ordinal: 1, number: nil, label: "\u{1A}select:\(value.total)", role: .answer)
        ]
        let error = errorLines.isEmpty ? nil : errorLines.joined(separator: " ")
        return ParsedHTMLOpenBlock(
            question: label.text, body: body, options: options, fingerprintOptions: fingerprintOptions,
            focusedOrdinal: label.isFocused ? value.currentIndex : nil, checked: [], inputText: nil,
            notesText: notesText, noteTarget: noteTarget, dropdownOpen: dropdownOpen,
            fieldKind: .select(
                currentLabel: value.label, total: value.total, isRequired: label.isRequired, error: error))
    }

    /// Parses an open `<input type="text|number|...">` (1 `│` row) or
    /// `<textarea>` (4+ `│` rows).
    private static func parseHTMLTextBlock(
        _ block: [OMPPanel.Line], firstBar: Int, hadScrollbar: Bool
    ) -> ParsedHTMLOpenBlock? {
        guard let (label, prefixLines) = parseHTMLBarLabel(block, firstBar: firstBar) else { return nil }
        let body: [String]
        if prefixLines.isEmpty {
            body = [label.text]
        } else {
            body = [prefixLines.map(\.text).joined(separator: " "), label.text]
        }

        var barLines: [OMPPanel.Line] = []
        var i = firstBar
        while i < block.count, isHTMLBarLine(block[i]) {
            barLines.append(block[i])
            i += 1
        }
        guard !barLines.isEmpty else { return nil }

        var errorLines: [String] = []
        while i < block.count {
            guard block[i].indent >= 4 else { return nil }
            errorLines.append(block[i].text)
            i += 1
        }

        let isMultiline = barLines.count >= 4
        let typed: String?
        let placeholder: String?
        if isMultiline {
            (typed, placeholder) = parseHTMLTextareaBars(barLines)
        } else {
            let (first, firstPlaceholder) = parseHTMLSingleLineBar(barLines[0], hadScrollbar: hadScrollbar)
            let wrapped = barLines.dropFirst().map { $0.text.dropFirst().trimmingCharacters(in: .whitespaces) }
            if wrapped.isEmpty {
                (typed, placeholder) = (first, firstPlaceholder)
            } else {
                let joined = ([first ?? ""] + wrapped).filter { !$0.isEmpty }.joined(separator: " ")
                typed = joined.isEmpty ? nil : joined
                placeholder = nil
            }
        }

        let inputState: InputRowState = typed.map { .text($0) } ?? .placeholder(placeholder ?? "")
        let option = DialogOption(
            ordinal: 1, number: nil, label: placeholder ?? "", role: .otherText,
            isFocused: label.isFocused, input: inputState)
        let error = errorLines.isEmpty ? nil : errorLines.joined(separator: " ")
        return ParsedHTMLOpenBlock(
            question: label.text, body: body, options: [option], fingerprintOptions: [option],
            focusedOrdinal: label.isFocused ? 1 : nil, checked: [], inputText: typed,
            notesText: nil, noteTarget: nil, dropdownOpen: false,
            fieldKind: .text(
                isMultiline: isMultiline, isNumber: label.rangeHint != nil, isRequired: label.isRequired,
                rangeHint: label.rangeHint, error: error))
    }

    /// Reads typed text or placeholder from a single-line `<input>` bar row
    /// (`  │ <caretLine>`). When empty, OMP draws a reverse-video space caret
    /// first followed by an optional dim placeholder.
    private static func parseHTMLSingleLineBar(
        _ line: OMPPanel.Line, hadScrollbar: Bool
    ) -> (typed: String?, placeholder: String?) {
        // Walk the row's runs past the outer left `│` border and the inner `│`
        // field bar, stopping before the right border (and scrollbar if any).
        var barCount = 0
        var droppedSeparator = false
        var beforeCaret = ""
        var afterEmptyCaret = ""
        var sawLeadingEmptyCaret = false
        var sawPlaceholderContent = false
        var sawTypedContent = false

        let runs = line.row.runs
        for (runIndex, run) in runs.enumerated() {
            // Stop at trailing outer border or scrollbar before the border.
            if barCount >= 2 {
                let remaining = runs[runIndex...].map(\.text).joined()
                let trimmedRemaining = remaining.trimmingCharacters(in: .whitespaces)
                if trimmedRemaining == "│" || (hadScrollbar && (trimmedRemaining == "█ │" || trimmedRemaining == "│ │")) {
                    break
                }
            }
            var segment = run.text
            if barCount < 2 {
                while barCount < 2, let bar = segment.firstIndex(of: "│") {
                    barCount += 1
                    segment = String(segment[segment.index(after: bar)...])
                }
                guard barCount == 2 else { continue }
            }
            if !droppedSeparator {
                if segment.hasPrefix(" ") {
                    segment = String(segment.dropFirst())
                    droppedSeparator = true
                } else if segment.isEmpty {
                    continue
                } else {
                    droppedSeparator = true
                }
            }
            if segment.isEmpty { continue }
            // Strip a trailing border attached to the same run (e.g. NO_COLOR).
            if runIndex == runs.count - 1 {
                if hadScrollbar {
                    if segment.hasSuffix("█ │") || segment.hasSuffix("│ │") {
                        segment = String(segment.dropLast(3))
                    } else if segment.hasSuffix("│") {
                        segment = String(segment.dropLast())
                    }
                } else if segment.hasSuffix("│") {
                    segment = String(segment.dropLast())
                }
            }
            if run.style.isReverse, segment.allSatisfy(ScreenRow.isBlank) {
                if beforeCaret.trimmingCharacters(in: .whitespaces).isEmpty {
                    sawLeadingEmptyCaret = true
                }
                continue
            }
            if sawLeadingEmptyCaret {
                afterEmptyCaret += segment
            } else {
                beforeCaret += segment
                if !segment.trimmingCharacters(in: .whitespaces).isEmpty {
                    let isPlaceholderStyle =
                        (run.style.foreground != nil || run.style.isDim)
                        && !run.style.isBold
                        && !run.style.isItalic
                        && !run.style.isReverse
                        && run.style.background == nil
                    if isPlaceholderStyle {
                        sawPlaceholderContent = true
                    } else {
                        sawTypedContent = true
                    }
                }
            }
        }

        if sawLeadingEmptyCaret {
            let ph = afterEmptyCaret.trimmingCharacters(in: .whitespaces)
            return (nil, ph.isEmpty ? nil : ph)
        }
        let typed = beforeCaret.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty, sawPlaceholderContent, !sawTypedContent {
            return (nil, typed)
        }
        return (typed.isEmpty ? nil : typed, nil)
    }

    /// Reads typed lines or right-aligned placeholder from `<textarea>` bar
    /// rows (4+ consecutive `  │ ...` rows).
    private static func parseHTMLTextareaBars(
        _ barLines: [OMPPanel.Line]
    ) -> (typed: String?, placeholder: String?) {
        let contents: [String] = barLines.map { line in
            // `rawInner` starts with `"   │"` (3 spaces + inner bar).
            let afterBar = line.rawInner.dropFirst(4)
            let body = afterBar.hasPrefix(" ") ? afterBar.dropFirst() : afterBar
            return String(body).replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        }
        // Empty textarea: row 0 starts with `▏` (caret at col 0), optional
        // right-aligned placeholder on row 0, and every remaining row blank.
        if let first = contents.first, first.hasPrefix("▏"),
            contents.dropFirst().allSatisfy(\.isEmpty)
        {
            let ph = first.dropFirst().trimmingCharacters(in: .whitespaces)
            return (nil, ph.isEmpty ? nil : ph)
        }
        var lines = contents.map { row in
            row.replacingOccurrences(of: "▏", with: "")
                .replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        }
        while lines.last?.isEmpty == true {
            lines.removeLast()
        }
        let joined = lines.joined(separator: "\n")
        return (joined.isEmpty ? nil : joined, nil)
    }

    private struct HTMLChoiceRow {
        let label: String
        let isFocused: Bool
        let isCheckbox: Bool
        let isChecked: Bool
        let isOther: Bool
        let typedOther: String?
        var hasNote = false
    }

    private static let htmlChoiceErrors: Set<String> = ["Required", "Select at least one"]
    private static let htmlRadioGlyphs: Set<Character> = ["◉", "○"]
    private static let htmlCheckboxGlyphs: Set<Character> = ["☑", "☐"]

    private static func parseHTMLChoiceLine(_ line: OMPPanel.Line) -> HTMLChoiceRow? {
        guard let (rest, isFocused) = pointed(line.text) else { return nil }
        guard isFocused || line.indent >= 3 else { return nil }
        guard let glyph = rest.first else { return nil }
        let isRadio = htmlRadioGlyphs.contains(glyph)
        let isCheckbox = htmlCheckboxGlyphs.contains(glyph)
        guard isRadio || isCheckbox else { return nil }
        let afterGlyph = rest.dropFirst()
        guard let space = afterGlyph.first, ScreenRow.isBlank(space) else { return nil }
        let isChecked = glyph == "◉" || glyph == "☑"
        let rawLabel = afterGlyph.trimmingCharacters(in: .whitespaces)
        if rawLabel.hasPrefix("Other:") {
            let typed = typedOtherText(in: line, rawLabel: rawLabel)
            let label = typed.map { "Other: \($0)" } ?? otherLabel
            return HTMLChoiceRow(
                label: label, isFocused: isFocused, isCheckbox: isCheckbox, isChecked: isChecked, isOther: true,
                typedOther: typed)
        }
        var (cleaned, hasNote) = stripHTMLOptionNoteMarker(rawLabel)
        if cleaned.hasSuffix(recommendedSuffix) {
            cleaned = String(cleaned.dropLast(recommendedSuffix.count))
        }
        guard !cleaned.isEmpty else { return nil }
        return HTMLChoiceRow(
            label: cleaned, isFocused: isFocused, isCheckbox: isCheckbox, isChecked: isChecked, isOther: false,
            typedOther: nil, hasNote: hasNote)
    }

    /// Reads any user-typed text from an `Other:` row, ignoring the reverse-video
    /// caret space and the dim `type your own` placeholder.
    private static func typedOtherText(in line: OMPPanel.Line, rawLabel: String) -> String? {
        // Inspect the row's runs after `Other:` so an inverted caret space and
        // dim placeholder never read as typed text.
        var seenOther = false
        var buffer = ""
        var nonPlaceholder = ""
        var hasPlaceholderOnly = false
        for run in line.row.runs {
            if !seenOther {
                buffer += run.text
                if let range = buffer.range(of: "Other:") {
                    seenOther = true
                    let tail = String(buffer[range.upperBound...])
                    if !tail.trimmingCharacters(in: .whitespaces).isEmpty {
                        nonPlaceholder += tail
                    }
                }
                continue
            }
            if run.text == "│" || run.text == "█" { break }
            if run.style.isReverse, run.text.allSatisfy(ScreenRow.isBlank) { continue }
            let trimmed = run.text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            // Stop at the panel's right border (or scrollbar + border).
            let stripped = trimmed.hasSuffix("│") ? String(trimmed.dropLast()).trimmingCharacters(in: .whitespaces) : trimmed
            if stripped.isEmpty { continue }
            if stripped == "type your own", run.style.foreground != nil || run.style.isDim {
                hasPlaceholderOnly = true
                continue
            }
            nonPlaceholder += stripped
        }
        let typed = nonPlaceholder.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty { return typed }
        if hasPlaceholderOnly { return nil }
        let fallback = rawLabel.dropFirst("Other:".count).trimmingCharacters(in: .whitespaces)
        return (fallback.isEmpty || fallback == "type your own") ? nil : fallback
    }

    /// The label without the `✎ note` (chosen) or `✎ draft` (not chosen)
    /// mark of a saved note, and whether the row has it.
    private static func stripHTMLOptionNoteMarker(_ text: String) -> (label: String, hasNote: Bool) {
        for suffix in ["  ✎ note", "  ✎ draft"] where text.hasSuffix(suffix) {
            return (String(text.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces), true)
        }
        return (text, false)
    }

    private static func parseHTMLChoiceBlock(_ block: [OMPPanel.Line]) -> ParsedHTMLOpenBlock? {
        guard let firstOptionIndex = block.firstIndex(where: isHTMLChoiceStart), firstOptionIndex > 0 else {
            return nil
        }
        let headerLines = Array(block[..<firstOptionIndex])
        let optionLines = Array(block[firstOptionIndex...])

        var rows: [HTMLChoiceRow] = []
        var expectedCheckbox: Bool?
        var notesText: String?
        var noteTarget: String?
        var errorLines: [String] = []
        var i = 0
        while i < optionLines.count {
            let line = optionLines[i]
            if notesText == nil, !rows.isEmpty, let note = parseHTMLInlineNote(in: optionLines, at: i) {
                noteTarget = note.target
                notesText = note.text
                i += note.rows
                continue
            }
            if let choice = parseHTMLChoiceLine(line) {
                if !errorLines.isEmpty { return nil }
                if let expected = expectedCheckbox, expected != choice.isCheckbox { return nil }
                expectedCheckbox = choice.isCheckbox
                rows.append(choice)
                i += 1
            } else if line.indent >= 5, let last = rows.last, last.isOther, errorLines.isEmpty,
                !htmlChoiceErrors.contains(line.text)
            {
                let typed = [last.typedOther, line.text].compactMap { $0 }.joined(separator: " ")
                rows[rows.count - 1] = HTMLChoiceRow(
                    label: "Other: \(typed)", isFocused: last.isFocused, isCheckbox: last.isCheckbox,
                    isChecked: last.isChecked, isOther: true, typedOther: typed)
                i += 1
            } else if line.indent >= 5, !rows.isEmpty, !rows[rows.count - 1].isOther, errorLines.isEmpty {
                // Wrapped continuation of the preceding option label, unless it
                // is a trailing validation error below the last option.
                if htmlChoiceErrors.contains(line.text) {
                    errorLines.append(line.text)
                } else {
                    let last = rows[rows.count - 1]
                    let joined = stripHTMLOptionNoteMarker("\(last.label) \(line.text)")
                    rows[rows.count - 1] = HTMLChoiceRow(
                        label: joined.label, isFocused: last.isFocused, isCheckbox: last.isCheckbox,
                        isChecked: last.isChecked, isOther: false, typedOther: nil,
                        hasNote: last.hasNote || joined.hasNote)
                }
                i += 1
            } else if line.indent >= 4, !rows.isEmpty {
                errorLines.append(line.text)
                i += 1
            } else {
                return nil
            }
        }

        let isCheckbox = expectedCheckbox ?? false
        var options: [DialogOption] = []
        var checked: Set<Int> = []
        var noted: Set<Int> = []
        for row in rows {
            let ordinal = options.count + 1
            if row.hasNote { noted.insert(ordinal) }
            if row.isOther {
                let input: InputRowState = row.typedOther.map { .text($0) } ?? .placeholder("type your own")
                options.append(
                    DialogOption(
                        ordinal: ordinal, number: nil, label: row.label, role: .otherText,
                        isFocused: row.isFocused, isChecked: isCheckbox ? row.isChecked : nil, input: input))
            } else {
                options.append(
                    DialogOption(
                        ordinal: ordinal, number: nil, label: row.label, role: .answer,
                        isFocused: row.isFocused, isChecked: isCheckbox ? row.isChecked : nil))
                if isCheckbox, row.isChecked { checked.insert(ordinal) }
            }
        }
        guard options.contains(where: { $0.role == .answer }) else { return nil }

        // Separate bold legend line(s) from an optional caption or field label
        // (`❯ Build targets *` on `<select multiple>`).
        let boldCount = headerLines.prefix(while: isBoldContentLine).count
        let question: String
        let body: [String]
        if boldCount > 0, boldCount < headerLines.count {
            let heading = headerLines[..<boldCount].map(\.text).joined(separator: " ")
            let tail = Array(headerLines[boldCount...])
            let caption: String =
                if tail.count == 1, let parsedLabel = parseHTMLFieldLabel(tail[0]) {
                    parsedLabel.text
                } else {
                    tail.map(\.text).joined(separator: " ")
                }
            question = caption
            body = [heading, caption]
        } else if headerLines.count == 1, let parsedLabel = parseHTMLFieldLabel(headerLines[0]) {
            question = parsedLabel.text
            body = [question]
        } else {
            question = headerLines.map(\.text).joined(separator: " ")
            body = [question]
        }
        guard !question.isEmpty else { return nil }
        let focusedOptions = options.filter(\.isFocused)
        guard focusedOptions.count <= 1 else { return nil }
        let focusedOrdinal = focusedOptions.first?.ordinal
        let focusedInputText: String? =
            if let focused = focusedOptions.first, case .text(let text) = focused.input { text } else { nil }
        let error = errorLines.isEmpty ? nil : errorLines.joined(separator: " ")
        return ParsedHTMLOpenBlock(
            question: question, body: body, options: options, fingerprintOptions: options,
            focusedOrdinal: focusedOrdinal, checked: checked, inputText: focusedInputText,
            notesText: notesText, noteTarget: noteTarget, dropdownOpen: false,
            fieldKind: .choice(error: error), notedOrdinals: noted)
    }

    private static func isBoldContentLine(_ line: OMPPanel.Line) -> Bool {
        // First non-border, non-blank run inside the panel carries the heading style.
        for run in line.row.runs {
            let trimmed = run.text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed == "│" { continue }
            return run.style.isBold
        }
        return false
    }

    private static func foldedQuestionTextStyle(in line: OMPPanel.Line) -> ScreenStyle? {
        guard let mark = line.text.first else { return nil }
        var sawMark = false
        for run in line.row.runs {
            if !sawMark {
                guard let markIndex = run.text.firstIndex(of: mark) else { continue }
                sawMark = true
                let tail = run.text[run.text.index(after: markIndex)...]
                    .trimmingCharacters(in: .whitespaces)
                if !tail.isEmpty, tail != "│" {
                    return run.style
                }
            } else {
                let trimmed = run.text.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed == "│" { continue }
                return run.style
            }
        }
        return nil
    }

    private static func isFoldedQuestionContinuationLine(
        _ line: OMPPanel.Line, foreground: ScreenColor?
    ) -> Bool {
        var sawContent = false
        for run in line.row.runs {
            let trimmed = run.text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed == "│" { continue }
            sawContent = true
            if run.style.foreground != foreground || run.style.background != nil || run.style.isDim {
                return false
            }
        }
        return sawContent
    }

    private struct FoldedHTMLQuestion {
        let question: String
        let answer: String
        let items: [String]?
    }

    /// A folded question block: optional bold `<legend>` line(s), then
    /// `✓ Question…` / `○ Question…` / `! Question…` at indent 1, followed by
    /// option pills or answer text at indent >= 3 (and optional error rows).
    private static func parseHTMLFoldedBlock(_ block: [OMPPanel.Line]) -> FoldedHTMLQuestion? {
        guard let markIndex = block.firstIndex(where: { line in
            guard line.indent <= 2, let mark = line.text.first,
                mark == "✓" || mark == "○" || mark == "!"
            else { return false }
            let rest = line.text.dropFirst()
            return rest.first.map(ScreenRow.isBlank) == true
        }) else { return nil }
        // Only bold section-title lines may precede the folded question mark.
        guard block[..<markIndex].allSatisfy(isBoldContentLine) else { return nil }

        let questionLine = block[markIndex]
        let isError = questionLine.text.first == "!"
        // `○` marks an empty answer, so a text field's summary row is its
        // placeholder, drawn in a muted color like a typed answer's.
        let isUnanswered = questionLine.text.first == "○"
        var questionParts = [questionLine.text.dropFirst().trimmingCharacters(in: .whitespaces)]
        var summaryStart = markIndex + 1
        if let questionStyle = foldedQuestionTextStyle(in: questionLine),
            questionStyle.background == nil, !questionStyle.isDim
        {
            while summaryStart + 1 < block.count,
                block[summaryStart].indent == questionLine.indent + 2,
                isFoldedQuestionContinuationLine(block[summaryStart], foreground: questionStyle.foreground)
            {
                questionParts.append(block[summaryStart].text)
                summaryStart += 1
            }
        }
        let question = questionParts.filter { !$0.isEmpty }.joined(separator: " ")
        guard !question.isEmpty else { return nil }

        // Answer summary rows follow the question (pills with background fill,
        // or plain answer text; an error-flagged field puts its error line
        // after the answer line).
        let summaryLines = Array(block[summaryStart...])
        var chosenPills: [String] = []
        var sawPills = false
        for line in summaryLines {
            for run in line.row.runs where run.style.background != nil {
                let text = run.text.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { continue }
                sawPills = true
                if text.hasPrefix("✓ ") {
                    let label = String(text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    if !label.isEmpty { chosenPills.append(label) }
                }
            }
        }
        let answer: String
        if sawPills {
            answer = chosenPills.joined(separator: ", ")
        } else if isUnanswered {
            answer = ""
        } else if isError, let firstSummary = summaryLines.first {
            answer = firstSummary.text == "type your answer" ? "" : firstSummary.text
        } else {
            let text = summaryLines.map(\.text).joined(separator: " ")
            answer = text == "type your answer" ? "" : text
        }
        return FoldedHTMLQuestion(question: question, answer: answer, items: sawPills ? chosenPills : nil)
    }

    /// `<pointer> <radio> label`, or the radio alone off focus.
    private static func choice(_ text: String) -> (label: String, isFocused: Bool)? {
        guard let (rest, isFocused) = pointed(text), rest.first == radio else { return nil }
        let label = rest.dropFirst()
        guard let space = label.first, ScreenRow.isBlank(space) else { return nil }
        var trimmed = label.trimmingCharacters(in: .whitespaces)
        if trimmed.hasSuffix(recommendedSuffix) { trimmed = String(trimmed.dropLast(recommendedSuffix.count)) }
        return trimmed.isEmpty ? nil : (trimmed, isFocused)
    }

    /// The row without its focus pointer, and whether it had one.
    private static func pointed(_ text: String) -> (rest: String, isFocused: Bool)? {
        guard let first = text.first else { return nil }
        guard pointers.contains(first) else { return (text, false) }
        let rest = text.dropFirst()
        guard let space = rest.first, ScreenRow.isBlank(space) else { return nil }
        return (rest.trimmingCharacters(in: .whitespaces), true)
    }

    private static let pointers: Set<Character> = ["\u{F054}", "❯", ">"]
    /// The unchecked radio of OMP's nerd-font symbols.
    private static let radio: Character = "\u{F10C}"
    private static let otherLabel = "Other (type your own)"
    private static let recommendedSuffix = " (Recommended)"
    private static let submitTab = "Submit"
    /// Oh My Pi's review page as it draws it: the page's title and progress,
    /// which the planner expects after the last question.
    package static let reviewTitle = "Review answers"
    private static let draftGuardFooter = "Finish or clear the current prompt to answer"

    private static func value(of label: String, in body: [String]) -> String? {
        body.first { $0.hasPrefix(label) }.map {
            String($0.dropFirst(label.count)).trimmingCharacters(in: .whitespaces)
        }
    }

    /// The panel's rows verbatim. The fingerprint leaves out the key hints,
    /// which change with the prompt's draft, and the focus pointer.
    private static func unrecognized(_ panel: OMPPanel, on screen: ANSIScreen, _ reason: String) -> DialogParseResult {
        let sections = panel.sections.count > 1 ? Array(panel.sections.dropLast()) : panel.sections
        let content = sections.flatMap { $0 }.map(\.text)
        let unpointed = content.map { row in
            String(row.drop { $0 == "\u{F054}" || $0 == "❯" || ScreenRow.isBlank($0) })
        }
        return .unrecognized(
            GenericDialogExcerpt(
                rows: Array(screen.rows[panel.rows]), numbered: [:], reason: reason,
                fingerprint: DialogFingerprint(program: .omp, excerptRows: [panel.title ?? ""] + unpointed),
                displayLines: displayLines(of: panel)))
    }

    /// The panel as the card shows it: the title, then each section's rows
    /// between the side borders, a rule between sections. Rows keep their
    /// indent inside the panel, so options line up under the pointer.
    private static func displayLines(of panel: OMPPanel) -> [String] {
        var lines = panel.title.map { [displayText($0)] } ?? []
        var hasSection = false
        for section in panel.sections where !section.isEmpty {
            if hasSection { lines.append(GenericDialogExcerpt.ruleLine) }
            lines += section.map { String(repeating: " ", count: max(0, $0.indent - 1)) + displayText($0.text) }
            hasSection = true
        }
        return lines
    }

    /// `text` with OMP's nerd-font symbols as the system font draws them:
    /// the pointer, check boxes and radios mapped, any other Private Use
    /// Area glyph, such as a key icon in the hints, dropped with its space.
    private static func displayText(_ text: String) -> String {
        var result = ""
        var skipsBlank = false
        for character in text {
            if skipsBlank, ScreenRow.isBlank(character) {
                skipsBlank = false
                continue
            }
            skipsBlank = false
            if let mapped = displayGlyphs[character] {
                result.append(mapped)
            } else if character.unicodeScalars.contains(where: isPrivateUse) {
                skipsBlank = true
            } else {
                result.append(character)
            }
        }
        return result
    }

    /// From OMP's nerd-font symbol table, with the Unicode symbols of its
    /// plain table.
    private static let displayGlyphs: [Character: Character] = [
        "\u{F054}": "❯", "\u{F096}": "☐", "\u{F14A}": "☑", radio: "○", "\u{F192}": "◉",
    ]

    /// The Private Use Areas, where nerd fonts put their icons.
    private static func isPrivateUse(_ scalar: Unicode.Scalar) -> Bool {
        (0xE000...0xF8FF).contains(scalar.value) || scalar.value >= 0xF0000
    }
}

/// An OMP panel as `OMPDialogParser` finds it.
private struct OMPPanel {
    /// The zero-based screen rows from the top border, or the screen's top
    /// when the border is off screen, through the bottom border.
    let rows: Range<Int>
    /// The title from the top border, without a countdown such as `(30s)`;
    /// nil when the top border is off screen.
    let title: String?
    /// The rows between the side borders, blank ones dropped, split at each
    /// `├─…┤` rule.
    let sections: [[Line]]
    /// The same sections with `nil` entries preserving blank rows inside the
    /// box (used by OMP 19.2.1's `HtmlFormDialog` to separate folded groups).
    let rawSections: [[Line?]]

    struct Line {
        /// The text between the side borders, trimmed.
        let text: String
        /// Blank cells between the left border and the text.
        let indent: Int
        let row: ScreenRow
        /// The raw slice between the left and right `│` borders.
        let rawInner: String
    }

    /// The lowest panel, when it ends the screen, rests on the status band,
    /// or (OMP 19.2.1) sits just above the working-status row above the
    /// status band. An untitled panel is a tool's rendering, not a dialog.
    static func bottom(of screen: ANSIScreen) -> OMPPanel? {
        let rows = screen.rows
        guard let last = rows.lastIndex(where: { !$0.isBlank }) else { return nil }
        let bottom: Int
        let requiresTitle: Bool
        if isBottomBorder(rows[last]) {
            bottom = last
            requiresTitle = false
        } else if let prompt = rows.indices.last(where: { PiInputBoxDetector.isOMPPrompt(rows[$0]) }), prompt >= 2,
            PiInputBoxDetector.isOMPStatusBand(rows[prompt - 1])
        {
            if isBottomBorder(rows[prompt - 2]) {
                bottom = prompt - 2
                requiresTitle = false
            } else if let docked = dockedBottom(above: prompt - 1, in: rows) {
                bottom = docked
                requiresTitle = true
            } else {
                return nil
            }
        } else {
            return nil
        }
        var rawSections: [[Line?]] = [[]]
        var index = bottom - 1
        while index >= 0 {
            let text = rows[index].trimmedText
            if text.hasPrefix("╭"), text.hasSuffix("╮") { break }
            if text.hasPrefix("├"), text.hasSuffix("┤") {
                rawSections.insert([], at: 0)
            } else if text.hasPrefix("│"), text.hasSuffix("│"), text.count >= 2 {
                let inner = text.dropFirst().dropLast()
                let trimmed = inner.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    rawSections[0].insert(nil, at: 0)
                } else {
                    let indent = inner.prefix { ScreenRow.isBlank($0) }.count
                    rawSections[0].insert(
                        Line(text: trimmed, indent: indent, row: rows[index], rawInner: String(inner)), at: 0)
                }
            } else {
                return nil
            }
            index -= 1
        }
        let sections = rawSections.map { $0.compactMap { $0 } }
        guard index >= 0 else {
            guard !requiresTitle else { return nil }
            return OMPPanel(rows: 0..<(bottom + 1), title: nil, sections: sections, rawSections: rawSections)
        }
        guard let title = title(of: rows[index].trimmedText) else { return nil }
        return OMPPanel(rows: index..<(bottom + 1), title: title, sections: sections, rawSections: rawSections)
    }

    /// Finds an OMP 19.2.1 ask panel docked above the working-status row
    /// above the status band (skipping at most 4 blank or status rows).
    private static func dockedBottom(above bandIndex: Int, in rows: [ScreenRow]) -> Int? {
        let lower = max(0, bandIndex - 4)
        for candidate in stride(from: bandIndex - 1, through: lower, by: -1) {
            if isBottomBorder(rows[candidate]) { return candidate }
            let trimmed = rows[candidate].trimmedText
            if trimmed.isEmpty { continue }
            // Stop before crossing another box or prompt.
            if trimmed.hasPrefix("╭") || trimmed.hasPrefix("│") || trimmed.hasPrefix("├")
                || trimmed.hasPrefix("╰─")
            {
                return nil
            }
        }
        return nil
    }

    private static func isBottomBorder(_ row: ScreenRow) -> Bool {
        let text = row.trimmedText
        return text.hasPrefix("╰") && text.hasSuffix("╯")
    }

    /// `╭─ Title ─…╮`: exactly one rule cell, a space, then the title.
    private static func title(of border: String) -> String? {
        guard border.hasPrefix("╭─ ") else { return nil }
        let rest = border.dropFirst(3)
        guard let first = rest.first, first != "─", !ScreenRow.isBlank(first) else { return nil }
        let end = rest.range(of: " ─")?.lowerBound ?? rest.index(before: rest.endIndex)
        let title = rest[..<end].replacingOccurrences(
            of: #"\s*\(\d+s\)$"#, with: "", options: .regularExpression)
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
}
