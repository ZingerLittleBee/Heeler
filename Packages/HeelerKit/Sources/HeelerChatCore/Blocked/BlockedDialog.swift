import Foundation
import HeelerCore

/// Which prompt a parsed dialog is. The kind fixes the anchors the parser
/// matched and the actions a card may plan; a prompt the parsers do not
/// know never gets a kind and falls back to the generic card.
package enum BlockedDialogKind: String, Sendable, Hashable, CaseIterable {
    case claudeBash
    case claudeFileEdit
    case claudeFileCreate
    /// Claude's `Read file`: a read outside the project, such as a staged
    /// upload.
    case claudeFileRead
    case claudeFetch
    case claudePlan
    case claudeQuestion
    case claudeQuestionReview
    case claudeWorkspaceTrust
    case codexExec
    case codexPatch
    case codexNetwork
    case codexQuestion
    /// Codex's asynchronous questions folded into `? N questions` above the
    /// composer. Their text is only in the transcript until expanded.
    case codexAsyncCollapsed
    case codexAsyncQuestion
    /// Codex's `Folder access` screen at startup, before its first prompt:
    /// `Trust and continue`, or `Quit`.
    case codexWorkspaceTrust
    /// Oh My Pi's `Allow tool:` panel, answered by ctrl+q or Esc.
    case ompApproval
    /// One page of Oh My Pi's `Ask` panel: a single-select question,
    /// answered with arrow keys and Enter.
    case ompQuestion
    /// The `Review answers` page after several Oh My Pi questions.
    case ompQuestionReview
    /// Grok Build's permission card, answered by a row's digit.
    case grokPermission
    /// A single question Grok Build's agent asks during its turn, with
    /// single-select answers, answered by a row's key.
    case grokQuestion
    /// The panel Ctrl+C opens while Grok Build's subagents run.
    case grokCancelTurn
    /// The worktree question Grok Build's `/fork` asks, answered by a row's
    /// key. Every answer forks.
    case grokFork
    /// OpenCode's `Permission required`, answered in a row of options:
    /// `Allow once`, `Always allow`, `Reject`.
    case openCodePermission
    /// OpenCode's form with a single single-select question, answered by
    /// digit.
    case openCodeQuestion
    /// Antigravity CLI's `Run this command?`, answered by a row's digit.
    case agyCommand
    /// Antigravity CLI's `Accept this file edit?`, which herdr 0.9.5
    /// reports idle.
    case agyFileEdit
    /// Antigravity CLI's `Allow creation of this file?`, which herdr 0.9.5
    /// reports idle.
    case agyFileCreate
    /// One page of Antigravity CLI's questions, single-select or
    /// multi-select, with its `Write-in...` row.
    case agyQuestion
    /// Antigravity CLI's `Accessing workspace:` at start, before its first
    /// prompt: `Yes, I trust this folder`, or `No, exit`.
    case agyWorkspaceTrust

    case piQuestion
    case piWorkspaceTrust

    case devinWorkspaceTrust, devinPermission, devinQuestion, devinPlan
    case droidWorkspaceTrust, droidPermission, droidQuestion, droidQuestionReview
    case droidSpec, droidSpecAutonomy, droidSpecFeedback

    package var program: ChatProgram {
        switch self {
        case .claudeBash, .claudeFileEdit, .claudeFileCreate, .claudeFileRead, .claudeFetch, .claudePlan,
            .claudeQuestion, .claudeQuestionReview, .claudeWorkspaceTrust:
            .claude
        case .codexExec, .codexPatch, .codexNetwork, .codexQuestion, .codexAsyncCollapsed,
            .codexAsyncQuestion, .codexWorkspaceTrust:
            .codex
        case .devinWorkspaceTrust, .devinPermission, .devinQuestion, .devinPlan: .devin
        case .droidWorkspaceTrust, .droidPermission, .droidQuestion, .droidQuestionReview, .droidSpec, .droidSpecAutonomy, .droidSpecFeedback:
            .droid
        case .ompApproval, .ompQuestion, .ompQuestionReview:
            .omp
        case .piQuestion, .piWorkspaceTrust:
            .pi
        case .grokPermission, .grokQuestion, .grokCancelTurn, .grokFork:
            .grok
        case .openCodePermission, .openCodeQuestion:
            .opencode
        case .agyCommand, .agyFileEdit, .agyFileCreate, .agyQuestion, .agyWorkspaceTrust:
            .agy
        }
    }

    package var isClaudePermission: Bool {
        switch self {
        case .claudeBash, .claudeFileEdit, .claudeFileCreate, .claudeFileRead, .claudeFetch, .claudePlan: true
        default: false
        }
    }
}

/// What choosing an option does, which sets its button style: the first
/// option is primary, a decline uses the danger color, and an option that
/// writes a rule or switches the permission mode is secondary with a
/// warning line.
package enum DialogOptionRole: String, Sendable, Hashable {
    /// Allows this one request.
    case approve
    /// Allows it and stores a rule: `don't ask again`, `always allow`,
    /// `for this session`, Codex `(a)` and `(p)`.
    case approvePersistent
    /// Allows it and switches the permission mode, such as auto mode.
    case approveModeSwitch
    /// Declines: Claude's `No…`, Codex's `(esc)` option, and on Codex's
    /// trust screen `Back to Agent Command Center`, which leaves Codex
    /// running.
    case decline
    /// A question's answer.
    case answer
    /// An answer the user types: Claude's `Type something.` and plan
    /// feedback row, Codex's `None of the above` notes and `Other`.
    case otherText
    /// Claude's `Chat about this`, which declines to clarify the questions.
    case chat
    /// The unnumbered `Next` or `Submit` button under a multi-select page.
    case next
    /// `Submit answers` on the review page.
    case submit
    /// `Cancel` on the review page.
    case cancel
    /// Claude's `Yes, I trust this folder`, Codex's `Trust and continue`.
    case trust
    /// Claude's `No, exit` and Codex's `Quit`: the program quits.
    case exitProgram
}

/// An option row that is a text field.
package enum InputRowState: Sendable, Hashable {
    /// Empty, showing its hint.
    case placeholder(String)
    /// Holding typed or pasted text.
    case text(String)
}

/// One choice the dialog offers, as the screen shows it.
package struct DialogOption: Sendable, Hashable {
    /// The option's 1-based position in `BlockedDialog.options`, unnumbered
    /// rows included. It differs from `number` once an unnumbered row such
    /// as `Next` comes first.
    package let ordinal: Int
    /// The digit the program draws, nil for an unnumbered row.
    package let number: Int?
    /// The label as printed, wrapped rows joined and residue dropped. A key
    /// hint such as `(y)` or `(shift+tab)` moves to `shortcut`. An input row
    /// keeps the label it shows when empty, so typing does not change it.
    package let label: String
    /// The description: inline after ` · `, on the following row, or in
    /// Codex's second column. Narrow screens can cut it short.
    package let detail: String?
    /// The key the label names in parentheses, without them: `y`, `esc`.
    package let shortcut: String?
    package let role: DialogOptionRole
    package let isFocused: Bool
    /// For a multi-select option, whether it is checked; nil otherwise.
    package let isChecked: Bool?
    /// Set when the row is a text field.
    package let input: InputRowState?

    package init(
        ordinal: Int, number: Int?, label: String, detail: String? = nil, shortcut: String? = nil,
        role: DialogOptionRole, isFocused: Bool = false, isChecked: Bool? = nil,
        input: InputRowState? = nil
    ) {
        self.ordinal = ordinal
        self.number = number
        self.label = label
        self.detail = detail
        self.shortcut = shortcut
        self.role = role
        self.isFocused = isFocused
        self.isChecked = isChecked
        self.input = input
    }
}

/// The parts of a dialog that move while the user acts on it, kept out of
/// the fingerprint and checked step by step instead.
package struct DialogFocusState: Sendable, Hashable {
    /// The focused option's ordinal, nil when no row shows focus.
    package var focusedOrdinal: Int?
    /// Ordinals of checked multi-select options.
    package var checked: Set<Int>
    /// The text in the focused input row; nil while it shows its
    /// placeholder or when no input row has focus.
    package var inputText: String?
    /// Codex: the notes typed for the highlighted answer. Claude: the
    /// notes of a question with previews. Empty while the notes field is
    /// open but blank, nil while it is closed: keys then go to the field
    /// rather than to the options.
    package var notesText: String?
    /// Claude: the notes a question with previews keeps while their field
    /// is closed, which go with its answer.
    package var savedNotes: String?
    /// Claude: the option whose row Tab turned into a note field.
    package var feedbackOrdinal: Int?
    /// Oh My Pi: the prompt below the question holds a draft, so keys go
    /// into the draft rather than to the question.
    package var composerDraftGuard: Bool
    /// Grok Build: the footer shows none of the card's hints, so the
    /// scrollback or one of the card's fields has the keyboard, and keys
    /// would miss the options.
    package var keysMissOptions: Bool
    /// Oh My Pi 19.2.1's `HtmlFormDialog`: a `<select>` dropdown overlay is
    /// currently expanded below its value row.
    package var dropdownOpen: Bool
    /// Oh My Pi 19.2.1's `HtmlFormDialog`: ordinals of the options whose row
    /// marks a saved note, `✎ note` on a chosen option or `✎ draft` on one
    /// that is not. The screen never shows a closed note's text.
    package var notedOrdinals: Set<Int>

    package init(
        focusedOrdinal: Int? = nil, checked: Set<Int> = [], inputText: String? = nil,
        notesText: String? = nil, savedNotes: String? = nil, feedbackOrdinal: Int? = nil,
        composerDraftGuard: Bool = false, keysMissOptions: Bool = false, dropdownOpen: Bool = false,
        notedOrdinals: Set<Int> = []
    ) {
        self.focusedOrdinal = focusedOrdinal
        self.checked = checked
        self.inputText = inputText
        self.notesText = notesText
        self.savedNotes = savedNotes
        self.feedbackOrdinal = feedbackOrdinal
        self.composerDraftGuard = composerDraftGuard
        self.keysMissOptions = keysMissOptions
        self.dropdownOpen = dropdownOpen
        self.notedOrdinals = notedOrdinals
    }
}

/// What a dialog asks about, as far as the screen shows it: the fields a
/// transcript matcher compares with pending requests. Narrow screens and
/// tall dialogs can cut any of them short; the transcript has the full text.
package struct DialogSubject: Sendable, Hashable {
    /// Body rows whose final inline-code cell reaches the reported grid edge
    /// and continues in the same style after the next row's plan margin.
    /// Nil when the screen shows such a continuation without a confirmed edge.
    package var devinPlanCodeWraps: Set<Int>? = []
    /// Oh My Pi approval: the tool its title names, `bash`. OpenCode
    /// permission: the action its title starts with, `Read`, or `Shell` for
    /// a command.
    package var toolName: String?
    /// Claude Bash and Codex exec: the command, rows joined with spaces.
    /// Oh My Pi approval: the `Command:` row, its cut-off mark dropped.
    package var command: String?
    package var commandRows: [String] = []
    /// The scope currently selected on Devin’s horizontal Allow row.
    package var devinScope: Int?
    /// Claude Bash: the description row above the command.
    package var commandDescription: String?
    /// Claude Edit/Write: the file as the dialog names it. Codex patch: the
    /// first `Destination:`.
    package var filePath: String?
    /// Claude Edit/Create: the diff or file lines between the dashed rules.
    package var changeLines: [String] = []
    /// Codex patch: every `Destination:`.
    package var destinations: [String] = []
    /// Claude WebFetch: the URL.
    package var url: String?
    /// Claude WebFetch and Codex network access: the host.
    package var host: String?
    /// Claude WebFetch: the prompt.
    package var prompt: String?
    /// Codex and Oh My Pi: the `Reason:` text.
    package var reason: String?
    package var permissionReasons: [String] = []
    /// Codex: the `Environment:` value.
    package var environment: String?
    /// Questions: the question text shown on this page.
    package var question: String?
    /// Oh My Pi 19.2.1's `HtmlFormDialog`: Esc releases keyboard focus to
    /// the composer first, and a second Esc there cancels the ask and ends
    /// the turn.
    package var escReleasesFocus = false
    /// Oh My Pi 19.2.1's `HtmlFormDialog`: the active control kind and its
    /// screen metadata (dropdown selection, single-line/numeric input, or
    /// multiline textarea).
    package var ompFieldKind: OMPFieldKind?
    /// Oh My Pi 19.2.1's `HtmlFormDialog`: the option label named by an open
    /// inline `Note for <label>` editor.
    package var ompNoteTarget: String?

    package enum OMPFieldKind: Sendable, Hashable {
        case choice(error: String? = nil)
        case select(currentLabel: String, total: Int, isRequired: Bool, error: String? = nil)
        case text(isMultiline: Bool, isNumber: Bool, isRequired: Bool, rangeHint: String? = nil, error: String? = nil)
    }
    /// Claude's question headers in tab order (`Colors`, `Size`), without
    /// the Submit tab. A single question shows its one header chip. Oh My
    /// Pi's tabs likewise, shown only for several questions.
    package var questionHeaders: [String] = []
    /// Claude's question review page: question and answer pairs. Oh My
    /// Pi's names each question by its tab.
    package var reviewAnswers: [ReviewAnswer] = []
    package var reviewAnswerItems: [[String]?] = []
    /// Claude question: its options have previews, drawn in a box beside
    /// them. A digit only moves the focus there, Enter answers, `n` opens
    /// the question's notes, and no row takes a typed answer.
    package var showsPreviews = false
    /// Claude question with previews: the focused option's preview as the
    /// box shows it, wrapped at the box's width. The call has it as
    /// written, but Claude Code 2.1.330 writes the call only once answered.
    package var previewLines: [String] = []
    /// What the box says of the preview's last lines when it leaves them
    /// out to fit the screen (`60 lines hidden`). No key shows them.
    package var previewCutNote: String?
    /// Claude plan: the plan file from the footer (`~/.claude/plans/…`).
    package var planFilePath: String?
    /// Workspace trust: the folder.
    package var workspacePath: String?
    /// Codex workspace trust: the Git repository root that trusting
    /// applies to, for a folder below it.
    package var workspaceRoot: String?
    /// OpenCode permission: the lines under the action, wrapped rows
    /// joined (`Path: .env`, `$ ls -la`). OpenCode swaps them for what the
    /// rule would allow while `Always allow` has focus, so the fingerprint
    /// carries them apart from the body (`DialogFingerprint.matches`).
    package var notes: [String] = []
    /// Antigravity CLI permission: the screen cut the command (it ends in
    /// `…`) or the file's path (it reaches the dialog's right edge), so the
    /// call it asks about only starts with it.
    package var isRequestCut = false
    /// Antigravity CLI file permission: the changed lines, by their place
    /// among them, that reach the dialog's right edge, where agy cuts a
    /// line without a mark.
    package var cutChanges: Set<Int> = []
    /// Antigravity CLI file permission: the screen cut a changed line.
    package var changesAreCut: Bool { !cutChanges.isEmpty }

    package struct ReviewAnswer: Sendable, Hashable {
        package var question: String
        package var answer: String

        package init(question: String, answer: String) {
            self.question = question
            self.answer = answer
        }
    }

    package init(
        devinPlanCodeWraps: Set<Int>? = [],
        toolName: String? = nil,
        command: String? = nil,
        commandRows: [String] = [],
        devinScope: Int? = nil,
        commandDescription: String? = nil,
        filePath: String? = nil,
        changeLines: [String] = [],
        destinations: [String] = [],
        url: String? = nil,
        host: String? = nil,
        prompt: String? = nil,
        reason: String? = nil,
        permissionReasons: [String] = [],
        environment: String? = nil,
        question: String? = nil,
        escReleasesFocus: Bool = false,
        ompFieldKind: OMPFieldKind? = nil,
        ompNoteTarget: String? = nil,
        questionHeaders: [String] = [],
        reviewAnswers: [ReviewAnswer] = [],
        reviewAnswerItems: [[String]?] = [],
        showsPreviews: Bool = false,
        previewLines: [String] = [],
        previewCutNote: String? = nil,
        planFilePath: String? = nil,
        workspacePath: String? = nil,
        workspaceRoot: String? = nil,
        notes: [String] = [],
        isRequestCut: Bool = false,
        cutChanges: Set<Int> = []
    ) {
        self.devinPlanCodeWraps = devinPlanCodeWraps
        self.toolName = toolName
        self.command = command
        self.commandRows = commandRows
        self.devinScope = devinScope
        self.commandDescription = commandDescription
        self.filePath = filePath
        self.changeLines = changeLines
        self.destinations = destinations
        self.url = url
        self.host = host
        self.prompt = prompt
        self.reason = reason
        self.permissionReasons = permissionReasons
        self.environment = environment
        self.question = question
        self.escReleasesFocus = escReleasesFocus
        self.ompFieldKind = ompFieldKind
        self.ompNoteTarget = ompNoteTarget
        self.questionHeaders = questionHeaders
        self.reviewAnswers = reviewAnswers
        self.reviewAnswerItems = reviewAnswerItems
        self.showsPreviews = showsPreviews
        self.previewLines = previewLines
        self.previewCutNote = previewCutNote
        self.planFilePath = planFilePath
        self.workspacePath = workspacePath
        self.workspaceRoot = workspaceRoot
        self.notes = notes
        self.isRequestCut = isRequestCut
        self.cutChanges = cutChanges
    }
}

/// A dialog the parsers recognized, ready for a native card.
package struct BlockedDialog: Sendable, Hashable {

    package var program: ChatProgram { kind.program }
    package let kind: BlockedDialogKind
    /// The heading as printed: `Bash command`, `Ready to code?`, a
    /// question's text, `Would you like to run the following command?`.
    package let title: String
    /// Who asked, from Claude's title suffix: `from the general-purpose
    /// agent`.
    package let sourceSuffix: String?
    /// The queue position when several dialogs wait: Claude's `1 of N`,
    /// Codex's `1 of 2` over async questions.
    package let positionLabel: String?
    /// Rows between the heading and the options, wrapped rows joined: the
    /// command, file, URL, plan, reason and question rows. Tips are left
    /// out.
    package let body: [String]
    /// Where a multi-page dialog stands: Claude's active question tab or
    /// `Review your answers`, Codex's `Question 2/2` or async question title,
    /// Oh My Pi's active question tab or `Review answers`.
    package let progress: String?
    package let options: [DialogOption]
    /// The zero-based screen rows the dialog covers.
    package let rows: Range<Int>
    package let fingerprint: DialogFingerprint
    package let focus: DialogFocusState
    package let subject: DialogSubject
    /// Heeler's own line under the options, about a choice the card leaves
    /// to the terminal: Grok Build's lasting rule cut short to fit.
    package var note: String? = nil

    /// The option at a 1-based ordinal.
    package func option(_ ordinal: Int) -> DialogOption? {
        options.indices.contains(ordinal - 1) ? options[ordinal - 1] : nil
    }

    /// An Oh My Pi question whose composer holds focus (draft guard or
    /// focus released to the composer) takes no answer, only Stop.
    package var answersHeldByDraft: Bool {
        [.ompQuestion, .ompQuestionReview, .claudeQuestion, .claudeQuestionReview].contains(kind)
            && focus.composerDraftGuard
    }

    package func holdingDraft() -> BlockedDialog {
        var focus = focus
        focus.composerDraftGuard = true
        return BlockedDialog(
            kind: kind, title: title, sourceSuffix: sourceSuffix, positionLabel: positionLabel, body: body,
            progress: progress, options: options, rows: rows, fingerprint: fingerprint, focus: focus,
            subject: subject, note: DialogPlanError.inputBoxTextNotice)
    }

    package func scrolledUp(by count: Int) -> BlockedDialog {
        BlockedDialog(
            kind: kind, title: title, sourceSuffix: sourceSuffix, positionLabel: positionLabel, body: body,
            progress: progress, options: options,
            rows: max(rows.lowerBound - count, 0)..<max(rows.upperBound - count, 0), fingerprint: fingerprint,
            focus: focus, subject: subject, note: note)
    }

    /// Whether the card should disable answer controls while keeping Stop
    /// enabled (a draft guard, or an Oh My Pi HTML form whose keyboard focus
    /// moved to the composer).
    package var answersHeld: Bool {
        answersHeldByDraft || ([.ompQuestion, .ompQuestionReview].contains(kind) && focus.keysMissOptions)
    }

    /// A multi-select question's page: Claude's, with a `Next` or `Submit`
    /// button under its answers, and Antigravity CLI's or Oh My Pi 19.2.1's
    /// HTML form, whose answers have check boxes.
    package var isMultiSelect: Bool {
        switch kind {
        case .claudeQuestion: options.contains { $0.role == .next }
        case .agyQuestion, .ompQuestion: options.contains { $0.isChecked != nil }
        default: false
        }
    }

    /// Codex's and Antigravity CLI's `Question i/n`, as numbers.
    package var questionPage: (index: Int, count: Int)? {
        guard let progress, let match = progress.wholeMatch(of: /Question (\d+)\/(\d+)/),
            let index = Int(match.1), let count = Int(match.2)
        else { return nil }
        return (index, count)
    }

    /// A Grok Build permission titled with the card's own question, as
    /// before a subagent starts, whether Grok showed it whole or cut it
    /// at the card's edge with `…`. The Agent wrote the words, so the
    /// card's header shows all of them Grok drew, with no line limit, and
    /// its content doesn't repeat them.
    package var asksInTitle: Bool {
        guard kind == .grokPermission, let description = body.first else { return false }
        return description == title || description == "\(title)?"
    }

    package init(
        kind: BlockedDialogKind,
        title: String,
        sourceSuffix: String?,
        positionLabel: String?,
        body: [String],
        progress: String?,
        options: [DialogOption],
        rows: Range<Int>,
        fingerprint: DialogFingerprint,
        focus: DialogFocusState,
        subject: DialogSubject,
        note: String? = nil
    ) {
        self.kind = kind
        self.title = title
        self.sourceSuffix = sourceSuffix
        self.positionLabel = positionLabel
        self.body = body
        self.progress = progress
        self.options = options
        self.rows = rows
        self.fingerprint = fingerprint
        self.focus = focus
        self.subject = subject
        self.note = note
    }
}

/// A screen with something dialog-like the parsers could not name or trust.
/// The generic card shows these rows verbatim with a button per numbered
/// option.
package struct GenericDialogExcerpt: Sendable, Hashable {
    package let rows: [ScreenRow]
    /// Numbered options, number to label: rows drawn like options (Claude's
    /// colored numbers, the block above Codex's footer), so a numbered line
    /// in a plan or reply never gets a button.
    package let numbered: [Int: String]
    /// Why the screen did not parse as a known dialog.
    package let reason: String
    /// Covers the excerpt's text without focus markers, for the same
    /// "screen unchanged" check a parsed dialog gets.
    package let fingerprint: DialogFingerprint
    /// What the card shows in place of `rows`, when the parser can read
    /// the dialog's frame better than the phone can draw it: Oh My Pi's
    /// panel without its borders, which wrap at a phone's width, and with
    /// its nerd-font glyphs mapped or dropped. `ruleLine` marks a rule.
    package var displayLines: [String]? = nil
    package var isQuestion = false

    package static let ruleLine = "───"

    package init(
        rows: [ScreenRow],
        numbered: [Int: String],
        reason: String,
        fingerprint: DialogFingerprint,
        displayLines: [String]? = nil,
        isQuestion: Bool = false
    ) {
        self.rows = rows
        self.numbered = numbered
        self.reason = reason
        self.fingerprint = fingerprint
        self.displayLines = displayLines
        self.isQuestion = isQuestion
    }
}

package enum DialogParseResult: Sendable, Hashable {
    case dialog(BlockedDialog)
    case unrecognized(GenericDialogExcerpt)
    /// Nothing on screen looks like a dialog.
    case none

    package var dialog: BlockedDialog? {
        if case .dialog(let dialog) = self { return dialog }
        return nil
    }

    package var excerpt: GenericDialogExcerpt? {
        if case .unrecognized(let excerpt) = self { return excerpt }
        return nil
    }

    /// The fingerprint of whatever the screen shows, nil when nothing
    /// looks like a dialog.
    package var fingerprint: DialogFingerprint? {
        switch self {
        case .dialog(let dialog): dialog.fingerprint
        case .unrecognized(let excerpt): excerpt.fingerprint
        case .none: nil
        }
    }
}

/// The parser for an Agent's program.
package enum BlockedDialogParser {
    package static func parse(_ screen: ANSIScreen, program: ChatProgram) -> DialogParseResult {
        switch program {
        case .claude: ClaudeDialogParser.parse(screen)
        case .codex: CodexDialogParser.parse(screen)
        case .omp: OMPDialogParser.parse(screen)
        case .grok: GrokDialogParser.parse(screen)
        case .opencode: OpenCodeDialogParser.parse(screen)
        case .agy: AgyDialogParser.parse(screen)
        case .droid: DroidDialog.parse(screen)
        case .devin: DevinDialog.parse(screen)
        case .pi: PiDialogParser.parse(screen)
        case .amp: .none
        }
    }
}

package extension DialogOption {
    func persistenceNote(program: ChatProgram) -> String {
        let folded = DialogRowScanner.comparable(label.lowercased())
        switch program {
        case .omp:
            let prefix = "Approve ", suffix = " for this session"
            guard label.hasPrefix(prefix) && label.hasSuffix(suffix) && label.count > prefix.count + suffix.count
            else { return String(localized: "Oh My Pi won't ask again for this tool in this session.") }
            let subject = String(label.dropFirst(prefix.count).dropLast(suffix.count))
            return String(localized: "Oh My Pi won't ask again for \(subject) in this session.")
        case .claude where folded.contains(DialogRowScanner.comparable("always allow access to")):
            return String(localized: "Lets Claude work in this folder for the session.")
        case .grok where folded.contains(DialogRowScanner.comparable("all edits during this session")):
            return String(localized: "Grok Build won't ask about edits again in this session.")
        case .grok:
            return String(localized: "Grok Build saves this rule for the project and won't ask again.")
        case .agy where folded.contains(DialogRowScanner.comparable("persist to settings.json")):
            return String(
                localized: "Saves a rule in Antigravity CLI's settings, so commands that start this way aren't asked about again.")
        case .agy where folded.contains(DialogRowScanner.comparable("in this conversation")):
            return String(
                localized: "Antigravity CLI won't ask again in this conversation for commands that start this way.")
        case .devin:
            if label.hasSuffix("Session") { return String(localized: "Allows this rule for the current Devin session.") }
            if label.hasSuffix("Project") { return String(localized: "Saves this permission for the project.") }
            return String(localized: "Saves this permission for future Devin sessions.")
        case .claude, .codex, .pi, .agy, .droid, .amp:
            return String(localized: "Saves a rule, so this isn't asked again.")
        case .opencode:
            return String(localized: "Saves an OpenCode rule for this project that can allow more than this request.")
        }
    }
}
