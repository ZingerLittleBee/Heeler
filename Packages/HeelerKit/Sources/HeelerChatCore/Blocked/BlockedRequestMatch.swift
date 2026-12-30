import CryptoKit
import Foundation
import HeelerCore

/// Finds the transcript's request behind a dialog on screen. The screen
/// decides what a card offers; the request fills in what a narrow or tall
/// dialog cuts short, and gives a Claude card the call whose result
/// confirms an answer. Ties go to the oldest request, since dialogs follow
/// call order.
package enum BlockedRequestMatch {
    package static func request(for dialog: BlockedDialog, in requests: [ChatPendingRequest]) -> ChatPendingRequest? {
        let candidates = exactOrScripted(requests.filter { matches($0, dialog) }, dialog, in: requests)
        if dialog.program.pinsComposerToSession, candidates.count != 1 { return nil }
        guard var request = candidates.first else { return nil }
        if request.toolName == droidScript, let asked = dialog.subject.command ?? dialog.subject.filePath {
            request.summary = asked
        }
        return request
    }

    package static let droidScript = "Script"
    package static let grokScript = "execute"

    private static func exactOrScripted(
        _ exact: [ChatPendingRequest], _ dialog: BlockedDialog, in requests: [ChatPendingRequest]
    ) -> [ChatPendingRequest] {
        guard exact.isEmpty, dialog.kind == .grokPermission,
            let asked = dialog.subject.command ?? dialog.subject.filePath
        else { return exact }
        return requests.filter { $0.toolName == grokScript }.map { script in
            var request = script
            request.summary = asked
            return request
        }
    }

    /// Every request the dialog could be asking about, oldest first: those
    /// it matches, and on a Grok Build subagent's card, which names neither
    /// a command nor a file, the spawns its title names. A start of one of
    /// these shows a Grok Build answer took (`BlockedCardStore`).
    package static func requests(answering dialog: BlockedDialog, in requests: [ChatPendingRequest]) -> [ChatPendingRequest] {
        exactOrScripted(requests.filter { matches($0, dialog) || asksToStart($0, dialog) }, dialog, in: requests)
    }

    private static func matches(_ request: ChatPendingRequest, _ dialog: BlockedDialog) -> Bool {
        let subject = dialog.subject
        switch dialog.kind {
        case .devinWorkspaceTrust, .droidWorkspaceTrust: return false
        case .devinPlan:
            return matchesDevinPlan(request, dialog)
        case .devinQuestion:
            guard request.toolName == "ask_user_question" else { return false }
            return request.questions.filter { question in
                let shown = dialog.options.filter { $0.role == .answer }
                return question.text == subject.question && question.options.count == shown.count
                    && zip(question.options, shown).allSatisfy { $0.label == $1.label && $0.detail == $1.detail }
            }.count == 1
        case .devinPermission:
            guard request.toolName == subject.toolName else { return false }
            if subject.command != nil {
                return DroidDialog.matchesCommandRows(subject.commandRows, command: request.summary)
            }
            guard let path = subject.filePath else { return false }
            return request.summary == path || (path.hasPrefix("./") && request.summary.hasSuffix(String(path.dropFirst())))
        case .droidPermission:
            if request.toolName == droidScript { return subject.command?.contains("...") != true }
            if let command = subject.command {
                guard request.toolName == "Execute" else { return false }
                return request.summary == command || DroidDialog.matchesCommandRows(subject.commandRows, command: request.summary)
                    || DroidDialog.elidedCommand(command, matches: request.summary)
            }
            guard let path = subject.filePath, ["Create", "Edit", "Update"].contains(request.toolName),
                  request.toolName == subject.toolName || subject.toolName == "Update" else { return false }
            if RemoteHostPath.hasWindowsRoot(request.summary) { return samePath(request.summary, path) }
            return request.summary == path || (!path.hasPrefix("/") && request.summary.hasSuffix("/" + path))
        case .droidQuestion:
            guard let title = subject.question else { return false }
            return request.toolName == "AskUser" && request.summary.contains(title)
        case .droidQuestionReview: return request.toolName == "AskUser"
        case .droidSpec, .droidSpecAutonomy, .droidSpecFeedback: return request.toolName == "ExitSpecMode"
        case .claudeBash:
            return ["Bash", "PowerShell"].contains(request.toolName) && begins(request.summary, with: subject.command)
        case .claudeFileEdit, .claudeFileCreate:
            return ["Edit", "MultiEdit", "Write", "NotebookEdit"].contains(request.toolName)
                && sameFile(request.summary, subject.filePath)
        case .claudeFileRead:
            return request.toolName == "Read" && samePath(request.summary, subject.filePath)
        case .claudeFetch:
            return request.toolName == "WebFetch" && sameURL(request.summary, subject.url)
        case .claudePlan:
            return request.toolName == "ExitPlanMode"
        case .claudeQuestion:
            return request.toolName == "AskUserQuestion" && asks(request, subject.question ?? dialog.title)
        case .claudeQuestionReview:
            return request.toolName == "AskUserQuestion"
        case .codexExec:
            return request.kind == .command && overlaps(request.summary, subject.command)
        case .codexPatch:
            return request.kind == .fileEdit || request.kind == .fileWrite
        case .codexQuestion:
            return request.toolName == "request_user_input" && asks(request, subject.question ?? dialog.title)
        case .codexAsyncCollapsed:
            return request.toolName == "request_user_input_async"
        case .codexAsyncQuestion:
            return request.toolName == "request_user_input_async" && asks(request, dialog.title)
        case .ompApproval:
            // A tool without a `Command:` row matches by its name alone.
            guard request.toolName == subject.toolName else { return false }
            return subject.command == nil || begins(request.summary, with: subject.command)
        case .ompQuestion:
            return request.toolName == "ask" && asks(request, subject.question ?? dialog.title)
        case .ompQuestionReview:
            return request.toolName == "ask"
        case .grokPermission:
            // A command by its start; an edit or a new file by its name.
            if let command = subject.command {
                return request.toolName == "run_terminal_command" && begins(request.summary, with: command)
            }
            return ["search_replace", "write"].contains(request.toolName) && sameFile(request.summary, subject.filePath)
        case .grokQuestion:
            return request.toolName == "ask_user_question" && asks(request, subject.question ?? dialog.title)
        case .openCodePermission:
            return openCodePermission(request, subject)
        case .openCodeQuestion:
            return request.kind == .question && asks(request, subject.question ?? dialog.title)
        case .agyCommand:
            return request.toolName == "run_command" && agyShows(request.summary, subject.command, subject)
        case .agyFileEdit:
            // A write over a file may ask as an edit.
            let tools = AgyToolCall.editTools.union(AgyToolCall.writeTools)
            return tools.contains(request.toolName) && agyShows(request.summary, subject.filePath, subject)
        case .agyFileCreate:
            return AgyToolCall.writeTools.contains(request.toolName)
                && agyShows(request.summary, subject.filePath, subject)
        case .agyQuestion:
            return request.toolName == "ask_question" && asks(request, subject.question ?? dialog.title)
        case .piQuestion:
            return request.toolName == PiQuestionAnswer.toolName && request.questions.map(\.text) == dialog.body
        case .claudeWorkspaceTrust, .codexWorkspaceTrust, .codexNetwork, .grokCancelTurn, .grokFork,
            .agyWorkspaceTrust, .piWorkspaceTrust:
            return false
        }
    }

    private static func matchesDevinPlan(_ request: ChatPendingRequest, _ dialog: BlockedDialog) -> Bool {
        guard request.toolName == "exit_plan_mode" else { return false }
        if let file = request.confirmedPlanFile {
            let digest = SHA256.hash(data: Data(request.summary.utf8)).map { String(format: "%02x", $0) }.joined()
            guard file.path == dialog.subject.planFilePath, digest == file.sha256 else { return false }
        }
        let rendered = request.summary.replacing(/`([^`\n]+)`/) { " " + $0.1 + " " }
        let words = rendered.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty, let wraps = dialog.subject.devinPlanCodeWraps else { return false }
        if wraps.isEmpty { return words == dialog.body.joined(separator: " ").split(whereSeparator: \.isWhitespace) }

        // At the right edge Devin can drop a space even inside inline code.
        // Its file creation and the visible plan ID independently identify the content.
        guard request.confirmedPlanFile != nil else { return false }
        var remaining = words.joined(separator: " ")[...]
        for (index, row) in dialog.body.enumerated() {
            if index > 0 {
                if remaining.first == " " { remaining = remaining.dropFirst() }
                else if !wraps.contains(index - 1) { return false }
            }
            let line = row.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !line.isEmpty, remaining.hasPrefix(line) else { return false }
            remaining = remaining.dropFirst(line.count)
        }
        return remaining.isEmpty
    }

    /// Before a subagent starts, Grok Build's card asks `Allow
    /// <description>?` and takes that question as its title, whole or as
    /// far as the card's edge, where Grok cut it with `…`. A cut title
    /// names every spawn whose question it starts. Runs of whitespace count
    /// as one space.
    private static func asksToStart(_ request: ChatPendingRequest, _ dialog: BlockedDialog) -> Bool {
        guard request.kind == .agent, dialog.asksInTitle, dialog.subject.command == nil,
            dialog.subject.filePath == nil
        else { return false }
        let asked = ["Allow \(request.summary)"]
            + ["Start", "Resume", "Run"].map { "\($0) subagent \"\(request.summary)\"" }
        let title = words(dialog.title)
        let shown = title.hasSuffix("…\"") ? String(title.dropLast()) : title
        guard shown.hasSuffix("…") else { return asked.contains { words($0) == title } }
        let start = words(String(shown.dropLast()))
        return asked.contains { words($0).hasPrefix(start) }
    }

    /// `text` with each run of whitespace as one space, trimmed.
    private static func words(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The action on OpenCode's permission names the call's kind, and its
    /// target is the call's file, command or URL. Other actions match no
    /// call, so the card won't reject them.
    private static func openCodePermission(_ request: ChatPendingRequest, _ subject: DialogSubject) -> Bool {
        switch subject.toolName {
        case "Read":
            request.kind == .fileRead && samePath(request.summary, subject.filePath)
        case "Edit", "Write", "Patch":
            [.fileEdit, .fileWrite].contains(request.kind) && samePath(request.summary, subject.filePath)
        case "Shell", "Bash":
            request.kind == .command && begins(request.summary, with: subject.command)
        case "WebFetch":
            request.kind == .web && begins(request.summary, with: subject.url)
        default:
            false
        }
    }

    /// The plan a Claude card shows: the call's Markdown when it agrees
    /// with the plan rows on screen, else those rows. Claude Code 2.1.301
    /// records `input.plan` from the plan file as it stood before a Write
    /// sent in the same message, so the call can hold the previous plan
    /// while the dialog asks about the new one. Rows compare by letters and
    /// digits only, so Markdown, wrapping and bullets don't count; a table
    /// row compares cell by cell, since a wrapped table puts pieces of
    /// several cells on one line, and a list item without its number, since
    /// the terminal renumbers a list.
    package static func claudePlanText(call: String?, shownRows: [String]) -> String {
        let shown = shownRows.joined(separator: "\n")
        guard let call, !call.isEmpty else { return shown }
        let recorded = lettersAndDigits(call)
        let disagrees = shownRows.contains { row in
            row.split(whereSeparator: { "│|┃".contains($0) }).contains { cell in
                let text = lettersAndDigits(String(droppingListNumber(String(cell))))
                return text.count >= 8 && !recorded.contains(text)
            }
        }
        return disagrees ? shown : call
    }

    /// The command or path an Antigravity CLI permission card shows: the
    /// screen's, or where the screen cut it, the matched call's, which
    /// starts with it.
    package static func agyRequest(on dialog: BlockedDialog, call: ChatPendingRequest?) -> String {
        let shown = dialog.subject.command ?? dialog.subject.filePath ?? ""
        guard dialog.subject.isRequestCut else { return shown }
        return call?.summary ?? dialog.body.first ?? shown
    }

    /// The changed lines an Antigravity CLI file card shows: the screen's,
    /// unless the screen cut one at its edge and the matched call records
    /// the change, whose rows then stand in (`agyChangeRows`).
    package static func agyChanges(on dialog: BlockedDialog, call: ChatPendingRequest?) -> [String] {
        let shown = Array(dialog.body.dropFirst())
        guard dialog.subject.changesAreCut, let changes = call?.fileChanges else { return shown }
        let rows = agyChangeRows(changes)
        return rows.isEmpty ? shown : rows
    }

    /// A file call's change in the row format of Antigravity CLI's dialog,
    /// for a card whose screen cut a changed line: the line's number, its
    /// mark and its text, `N  -  old` and `N  +  new`; a context line has
    /// no mark. The rows come from a line diff of the call's target and
    /// replacement, numbered from the line the call names or else 1, so
    /// they can differ from the dialog's: for `cherry` becoming `cherry`
    /// and `date`, agy draws `1  -  cherry`, `1  +  cherry`, `2  +  date`
    /// and the diff `1     cherry`, `2  +  date`.
    package static func agyChangeRows(_ changes: ChatFileChanges) -> [String] {
        var rows: [String] = []
        for hunk in changes.files.flatMap(\.hunks) {
            var old = hunk.oldStart
            var new = hunk.newStart
            for line in hunk.lines where !ChatDiffHunk.isNewlineMarker(line) {
                let text = line.dropFirst()
                switch line.first {
                case "-":
                    rows.append("\(old)  -  \(text)")
                    old += 1
                case "+":
                    rows.append("\(new)  +  \(text)")
                    new += 1
                default:
                    rows.append("\(new)     \(text)")
                    old += 1
                    new += 1
                }
            }
        }
        return rows
    }

    /// Whether two reads of Antigravity CLI permissions can show one
    /// dialog: alike fingerprints, or the same kind and rows, each row the
    /// same or, where a read cut that row at the screen's edge, the start
    /// of the other's. A pane resized between the reads cuts the path and
    /// the changed lines at another column, which changes the fingerprint;
    /// the next call's dialog differs in a row both reads show whole or
    /// cut at the same place.
    package static func agyMayShowOneDialog(_ one: BlockedDialog, _ other: BlockedDialog) -> Bool {
        if one.fingerprint.matches(other.fingerprint) { return true }
        guard one.kind == other.kind, one.title == other.title else { return false }
        let a = agyShownRows(one)
        let b = agyShownRows(other)
        return a.count == b.count && zip(a, b).allSatisfy { $0.agrees(with: $1) }
    }

    /// Whether `read`, a read of the permission `kept` showed, shows each
    /// of its rows at least as far: whole, or cut no sooner. A wider pane
    /// cuts every row later.
    package static func agyRead(_ read: BlockedDialog, showsAsMuchAs kept: BlockedDialog) -> Bool {
        let new = agyShownRows(read)
        let old = agyShownRows(kept)
        return new.count == old.count && zip(new, old).allSatisfy { $0.reaches($1) }
    }

    /// A row of an Antigravity CLI permission as one read shows it: its
    /// text without spaces, which wrapping moves, and whether the screen
    /// cut it.
    private struct AgyShownRow {
        let text: String
        let isCut: Bool

        /// Two reads of a row agree: the same text, or where a read cut
        /// it, the start of the other's.
        func agrees(with other: AgyShownRow) -> Bool {
            text == other.text || (isCut && other.text.hasPrefix(text)) || (other.isCut && text.hasPrefix(other.text))
        }

        /// This read shows the row as far as `other` does: whole, or both
        /// cut and this one no sooner.
        func reaches(_ other: AgyShownRow) -> Bool {
            !isCut || (other.isCut && text.count >= other.text.count)
        }
    }

    /// The request, then each changed line.
    private static func agyShownRows(_ dialog: BlockedDialog) -> [AgyShownRow] {
        let subject = dialog.subject
        let request = AgyShownRow(
            text: DialogRowScanner.comparable(subject.command ?? subject.filePath ?? ""), isCut: subject.isRequestCut)
        let changes = dialog.body.dropFirst().enumerated().map { index, row in
            AgyShownRow(text: DialogRowScanner.comparable(row), isCut: subject.cutChanges.contains(index))
        }
        return [request] + changes
    }

    /// `text` without a leading `12.` or `12)`.
    private static func droppingListNumber(_ text: String) -> Substring {
        let trimmed = text.drop(while: \.isWhitespace)
        let digits = trimmed.prefix(while: \.isNumber)
        guard !digits.isEmpty, let marker = trimmed.dropFirst(digits.count).first, marker == "." || marker == ")" else {
            return trimmed
        }
        return trimmed.dropFirst(digits.count + 1)
    }

    private static func lettersAndDigits(_ text: String) -> String {
        String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }

    /// An Antigravity CLI dialog shows the call's whole command or path,
    /// or its start where the screen cut it. Another call that only starts
    /// the same way, `rm -rf build/tmp` for `rm -rf build`, is another
    /// call. Wrapping moves spaces, so they do not count.
    private static func agyShows(_ full: String, _ shown: String?, _ subject: DialogSubject) -> Bool {
        guard !subject.isRequestCut else { return begins(full, with: shown) }
        let screen = DialogRowScanner.comparable(shown ?? "")
        return !screen.isEmpty && DialogRowScanner.comparable(full) == screen
    }

    /// The screen's text is the request's, or its start where the dialog
    /// was cut off. Wrapping moves spaces, so they do not count.
    private static func begins(_ full: String, with shown: String?) -> Bool {
        let start = DialogRowScanner.comparable(shown ?? "")
        return !start.isEmpty && DialogRowScanner.comparable(full).hasPrefix(start)
    }

    /// The dialog shows the URL Claude Code normalized, which ends a bare
    /// host with `/` (`https://example.com/` for `https://example.com`). A
    /// URL the dialog cut off matches the call it starts, but once the
    /// screen shows where the host ends, the call's host must be the same:
    /// `https://example.com/` never matches `https://example.com.au`.
    private static func sameURL(_ full: String, _ shown: String?) -> Bool {
        let screen = DialogRowScanner.comparable(shown ?? "")
        let call = DialogRowScanner.comparable(full)
        guard !screen.isEmpty else { return false }
        if let screenHost = host(of: screen, complete: true), host(of: call, complete: false) != screenHost {
            return false
        }
        func trimmed(_ url: String) -> String { url.hasSuffix("/") ? String(url.dropLast()) : url }
        return trimmed(call).hasPrefix(trimmed(screen))
    }

    /// The scheme and host of `url`, up to the first `/`, `?` or `#` after
    /// `://`. With `complete`, nil when the text ends before one.
    private static func host(of url: String, complete: Bool) -> Substring? {
        guard let scheme = url.range(of: "://") else { return nil }
        guard let end = url[scheme.upperBound...].firstIndex(where: { "/?#".contains($0) }) else {
            return complete ? nil : url[...]
        }
        return url[..<end]
    }

    /// Codex code mode runs a command inside a script, so either text may
    /// hold the other.
    private static func overlaps(_ full: String, _ shown: String?) -> Bool {
        let screen = DialogRowScanner.comparable(shown ?? "")
        let call = DialogRowScanner.comparable(full)
        return !screen.isEmpty && !call.isEmpty && (call.contains(screen) || screen.contains(call))
    }

    /// Dialogs name a file relative to the project; calls use full paths.
    private static func sameFile(_ path: String, _ shown: String?) -> Bool {
        guard let shown else { return false }
        let screen = slashed(shown, as: path)
        if RemoteHostPath.hasWindowsRoot(path), !screen.split(separator: "/").contains("..") {
            return samePath(path, shown)
        }
        let name = (screen as NSString).lastPathComponent
        return !name.isEmpty && name == (slashed(path, as: path) as NSString).lastPathComponent
    }

    /// A Read dialog shows the whole path (wrapped), relative to the project
    /// for a file inside it. Every staged image is `image.<ext>` in its own
    /// folder, so the folders must agree too.
    private static func samePath(_ path: String, _ shown: String?) -> Bool {
        let screen = DialogRowScanner.comparable(slashed(shown ?? "", as: path))
        let call = DialogRowScanner.comparable(slashed(path, as: path))
        guard !screen.isEmpty else { return false }
        if screen.hasPrefix("~/") { return call.hasSuffix(screen.dropFirst()) }
        return call == screen || call.hasSuffix("/" + screen)
    }

    private static func slashed(_ text: String, as path: String) -> String {
        RemoteHostPath.hasWindowsRoot(path) ? text.replacingOccurrences(of: "\\", with: "/") : text
    }

    private static func asks(_ request: ChatPendingRequest, _ question: String) -> Bool {
        let shown = DialogRowScanner.comparable(question)
        guard !shown.isEmpty else { return false }
        let asked = request.questions.map(\.text) + [request.summary]
        return asked.contains { DialogRowScanner.comparable($0) == shown }
    }
}
