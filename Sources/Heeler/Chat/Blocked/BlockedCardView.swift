import SwiftUI
import HeelerCore
import HeelerChatCore
import HeelerDomain

/// A Blocked Agent's dialog in the Composer's place (ADR 0024): the
/// program's own choices as native buttons, answered with keys. Labels are
/// the program's text. The first plain way to go on is the card's one
/// filled button, with the decline beside it in the destructive color. The
/// options that also save a rule or switch the permission mode fold under
/// one row below, and say what they keep when shown. Nothing asks for
/// confirmation and nothing can be undone, as in the terminal.
struct BlockedCardView: View {
    let store: BlockedCardStore
    /// The tallest the card's content grows before it scrolls.
    let maxHeight: CGFloat
    let openTerminal: () -> Void

    var body: some View {
        Group {
            if store.isCollapsed {
                BlockedCollapsedBar(store: store)
            } else {
                switch store.content {
                case .card(let card):
                    Group {
                        if let form = QuestionForm(card: card) {
                            QuestionFormCard(card: card, form: form, store: store, maxHeight: maxHeight)
                        } else {
                            BlockedDialogCard(card: card, store: store, maxHeight: maxHeight, openTerminal: openTerminal)
                        }
                    }
                    .id(store.dialogGeneration)
                case .generic(let excerpt):
                    GenericDialogCard(excerpt: excerpt, store: store, maxHeight: maxHeight, openTerminal: openTerminal)
                case .unreadable:
                    UnreadableDialogCard(store: store, openTerminal: openTerminal)
                case .none:
                    BlockedReadingCard()
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.blocked-card")
    }
}

/// herdr reports the Agent Blocked and no read has shown its dialog yet
/// (`BlockedCardStore.replacesComposer`). The status chip already says
/// Blocked, so the place only shows that Chat is reading.
private struct BlockedReadingCard: View {
    var body: some View {
        ProgressView()
            .frame(maxWidth: .infinity, minHeight: 44)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Reading the Agent's screen")
            .accessibilityIdentifier("chat.blocked-reading")
    }
}

// MARK: - Known dialogs

private struct BlockedDialogCard: View {
    let card: BlockedCard
    let store: BlockedCardStore
    let maxHeight: CGFloat
    let openTerminal: () -> Void
    @State private var text = ""
    @State private var isAddingNote = false
    /// Whether the answers past the decision show (`moreAnswers`).
    @State private var showsMoreAnswers = false
    @State private var selection: Set<Int>
    /// The answer tapped beside the previews, by ordinal, until the
    /// terminal's focus has followed it (`showPreview`).
    @State private var previewChoice: Int?
    @State private var pinnedChoicesHeight: CGFloat = 0
    @FocusState private var isTextFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    init(card: BlockedCard, store: BlockedCardStore, maxHeight: CGFloat, openTerminal: @escaping () -> Void) {
        self.card = card
        self.store = store
        self.maxHeight = maxHeight
        self.openTerminal = openTerminal
        _selection = State(initialValue: store.checkedSelection() ?? card.dialog.focus.checked)
        let typed = store.typedAnswer(field: 0, on: card)
        _text = State(initialValue: typed)
        _isAddingNote = State(initialValue: !typed.isEmpty && Self.noteKinds.contains(card.dialog.kind))
    }

    private static let noteKinds: Set<BlockedDialogKind> = [
        .claudeBash, .claudeFileEdit, .claudeFileCreate, .claudeFileRead, .agyCommand,
    ]

    private var dialog: BlockedDialog { card.dialog }
    private var isReady: Bool {
        store.progress == .ready && (!dialog.program.pinsComposerToSession || (card.target != nil
            && ([.devinWorkspaceTrust, .droidWorkspaceTrust].contains(dialog.kind) || card.request?.callID != nil)))
    }
    private var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var headerDetail: String? {
        if dialog.kind == .devinQuestion, let questions = card.request?.questions, questions.count > 1,
           let index = questions.firstIndex(where: { $0.text == dialog.subject.question }) {
            return String(localized: "\(index + 1) of \(questions.count)")
        }
        return dialog.positionLabel ?? dialog.pageLabel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            BlockedCardHeader(
                symbol: dialog.symbol, title: dialog.cardTitle, detail: headerDetail,
                isActing: store.progress == .acting,
                lineLimit: dialog.asksInTitle ? nil : 2, collapse: { store.isCollapsed = true })
            BlockedScrollingContent(maxHeight: scrollingMaxHeight) {
                VStack(alignment: .leading, spacing: 10) {
                    if let source {
                        Label {
                            Text(verbatim: source)
                        } icon: {
                            Image(systemName: "arrow.triangle.branch")
                        }
                        .labelStyle(BlockedCardLabelStyle())
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                    }
                    content
                    ForEach(Array(dialog.subject.permissionReasons.enumerated()), id: \.offset) { @Sendable _, reason in
                        MainActorContent {
                            BlockedCardNotice(text: reason)
                        }
                    }
                    // A note takes the answers' place: its buttons send
                    // the same answers with it.
                    if !isAddingNote, !pinsAnswers {
                        choices
                    }
                }
                .disabled(!isReady)
            }
            if pinsChoices {
                trustChoices
                    .disabled(!isReady)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pinnedChoicesHeight = $0 }
            }
            if let autoBlock = store.autoBlock {
                BlockedCountdownRow(deadline: autoBlock)
            }
            if pinsAnswers {
                choices
                    .disabled(!isReady)
            }
            // Below the scrolling part, so a field stays in view over the
            // keyboard it raises.
            textEntry
                .disabled(!isReady || dialog.answersHeld)
            // Above Stop, under any field: what Stop does.
            if [.ompQuestion, .ompQuestionReview].contains(dialog.kind) {
                Text("Stop cancels the question and ends Oh My Pi's turn.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            BlockedCardFooter(
                notice: store.notice, stopTitle: stopTitle, isReady: isReady, canStop: store.canStop,
                stop: { perform(.dismiss) },
                asideTitle: chat?.label,
                canAside: isReady && !dialog.answersHeld,
                aside: {
                    if let chat { perform(.choose(ordinal: chat.ordinal)) }
                },
                openTerminal: dialog.answersHeldByDraft && dialog.program == .claude ? openTerminal : nil)
        }
        .onChange(of: text) { _, text in store.keepTypedAnswer(text, field: 0, on: card) }
        .onChange(of: selection) { _, selection in store.keepCheckedSelection(selection) }
    }

    /// Claude's `Chat about this`: no answer, a conversation instead. It
    /// stands apart from the answers, as on a question form.
    private var chat: DialogOption? {
        dialog.options.first { $0.role == .chat }
    }

    /// A trust screen's answers stay below its scrolling text, in view on
    /// a phone, where the folder and the program's warning fill the card's
    /// share. The text gives up their room, so the card stays as tall.
    private var pinsChoices: Bool {
        [.claudeWorkspaceTrust, .codexWorkspaceTrust, .agyWorkspaceTrust, .devinWorkspaceTrust, .droidWorkspaceTrust].contains(dialog.kind)
    }

    private var scrollingMaxHeight: CGFloat {
        pinsChoices ? max(maxHeight - pinnedChoicesHeight - 10, 96) : maxHeight
    }

    private var pinsAnswers: Bool {
        dialog.kind.isClaudePermission && dialog.kind != .claudePlan && verticalSizeClass != .compact
            && !dynamicTypeSize.isAccessibilitySize && !isAddingNote
    }

    /// Esc, named for what it does when no option sends it. While an answer
    /// is unconfirmed the options wait, decline too, so Esc shows as the
    /// way out; it says Stop then, rather than repeat the declining option.
    private var stopTitle: String? {
        if dialog.stopsFromCard { return dialog.stopTitle }
        return dialog.canStop && store.progress == .unconfirmed ? String(localized: "Stop") : nil
    }

    /// Who asked, when a subagent did.
    private var source: String? {
        guard let suffix = dialog.sourceSuffix, !suffix.isEmpty else { return nil }
        return suffix.prefix(1).uppercased() + suffix.dropFirst()
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        let subject = dialog.subject
        switch dialog.kind {
        case .devinPermission, .droidPermission:
            BlockedCodeBox(text: card.request?.summary ?? subject.command ?? subject.filePath ?? "",
                           isCommand: subject.command != nil)
            if let patch = card.patch {
                BlockedChangeBox(lines: patch.components(separatedBy: "\n"), marksChanges: true)
            }
            if let change = card.request?.fileChanges?.files.first {
                BlockedChangeBox(lines: change.hunks.flatMap(\.lines), marksChanges: true)
                if !change.isComplete { Text("Diff excerpt").font(.caption).foregroundStyle(.secondary) }
            } else if !subject.changeLines.isEmpty {
                BlockedChangeBox(lines: subject.changeLines, marksChanges: true)
            }
        case .devinQuestion, .droidQuestion, .droidQuestionReview, .piQuestion:
            BlockedCardText(dialog.body.joined(separator: "\n"))
        case .devinPlan, .droidSpec, .droidSpecAutonomy, .droidSpecFeedback:
            BlockedPlanBox(text: card.request?.summary ?? dialog.body.joined(separator: "\n"))
        case .claudeBash:
            if let description = card.request?.detail ?? subject.commandDescription {
                BlockedCardText(description)
            }
            let shown = subject.commandRows.isEmpty ? subject.command ?? "" : subject.commandRows.joined(separator: "\n")
            BlockedCodeBox(text: card.request?.summary ?? shown, isCommand: true)
        case .codexExec:
            if let reason = subject.reason {
                BlockedCardText(reason)
            }
            BlockedCodeBox(text: subject.command ?? card.request?.summary ?? "", isCommand: true)
        case .claudeFileEdit, .claudeFileCreate:
            BlockedCodeBox(text: card.request?.summary ?? subject.filePath ?? "")
            if !subject.changeLines.isEmpty {
                BlockedChangeBox(lines: subject.changeLines, marksChanges: dialog.kind == .claudeFileEdit)
            }
        case .claudeFileRead:
            BlockedCodeBox(text: card.request?.summary ?? subject.filePath ?? "")
        case .codexPatch:
            if let description = dialog.body.first(where: { $0.hasPrefix("Description:") }) {
                BlockedCardText(
                    description.dropFirst("Description:".count).trimmingCharacters(in: .whitespaces))
            }
            BlockedCodeBox(text: subject.destinations.joined(separator: "\n"))
        case .claudeFetch:
            BlockedCodeBox(text: card.request?.summary ?? subject.url ?? "")
            if let prompt = card.request?.detail ?? subject.prompt {
                BlockedCardText(prompt)
            }
        case .claudePlan:
            // The call's Markdown unless the screen shows another plan; the
            // screen's rows leave out the question the options answer.
            let shown = dialog.body.filter {
                !$0.hasPrefix("Claude has written up a plan") && $0 != "Would you like to proceed?"
            }
            BlockedPlanBox(text: BlockedRequestMatch.claudePlanText(call: card.request?.summary, shownRows: shown))
        case .claudeQuestion, .codexQuestion, .codexAsyncQuestion, .ompQuestion, .grokQuestion, .openCodeQuestion,
            .agyQuestion:
            VStack(alignment: .leading, spacing: 4) {
                // Codex's asynchronous questions name their page by the
                // question itself, and `Question i/n` shows in the header
                // as `i of n`, so neither repeats here.
                if let progress = dialog.progress, dialog.kind != .codexAsyncQuestion, dialog.questionPage == nil {
                    Text(verbatim: progress)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                BlockedQuestionText(card.questionText)
                if case .text(_, _, _, let rangeHint?, _) = subject.ompFieldKind {
                    Text(verbatim: rangeHint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let fieldError = ompFieldError {
                    Label {
                        Text(verbatim: fieldError)
                            .foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "exclamationmark.circle")
                            .foregroundStyle(BlockedCardStyle.caution)
                    }
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .claudeQuestionReview, .ompQuestionReview:
            // Not on the answers' fill: these rows answer nothing.
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(subject.reviewAnswers.enumerated()), id: \.offset) { @Sendable index, pair in
                    MainActorContent {
                        if index > 0 {
                            Divider()
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            BlockedSelectable(
                                copied: pair.question,
                                source: .card(AttributedString(pair.question), style: .footnote)
                            ) {
                                Text(verbatim: pair.question)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            if pair.answer.isEmpty {
                                Text("Not answered")
                                    .foregroundStyle(.secondary)
                            } else {
                                BlockedSelectable(
                                    copied: pair.answer,
                                    source: .card(AttributedString(pair.answer), style: .answer)
                                ) {
                                    Text(verbatim: pair.answer)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 2)
        case .claudeWorkspaceTrust, .codexWorkspaceTrust, .agyWorkspaceTrust, .devinWorkspaceTrust, .droidWorkspaceTrust,
            .piWorkspaceTrust:
            if [.devinWorkspaceTrust, .droidWorkspaceTrust].contains(dialog.kind), let host = store.hostName { BlockedCardText(host) }
            BlockedCodeBox(text: subject.workspacePath ?? "")
            // Codex's note on a folder below a repository's root, then the
            // root.
            ForEach(Array(dialog.body.filter { $0 != subject.workspacePath }.enumerated()), id: \.offset) { @Sendable item in
                MainActorContent {
                    if item.element == subject.workspaceRoot {
                        BlockedCodeBox(text: item.element)
                    } else {
                        BlockedCardText(item.element)
                    }
                }
            }
        case .codexAsyncCollapsed:
            BlockedCardText(dialog.collapsedQuestionsNote)
        case .ompApproval:
            if let reason = subject.reason {
                BlockedCardText(reason)
            }
            if let command = subject.command {
                BlockedCodeBox(text: card.request?.summary ?? command, isCommand: true)
            }
            // The other rows OMP gives the tool, such as `Origin:`.
            let details = dialog.body.filter { !$0.hasPrefix("Command:") && !$0.hasPrefix("Reason:") }
            ForEach(Array(details.enumerated()), id: \.offset) { @Sendable item in
                MainActorContent {
                    BlockedCardText(item.element)
                }
            }
        case .grokPermission:
            grokPermission
        case .grokCancelTurn:
            BlockedCardText(String(localized: "Subagents are still running."))
            if let count = dialog.body.first {
                BlockedCardText(count)
            }
        case .grokFork:
            BlockedCardText(
                String(localized: "Either answer forks this conversation and moves Grok Build to the fork. Chat stays here and holds messages until you switch back with /resume in the terminal."))
        case .openCodePermission:
            // The action and its target, then OpenCode's lines about it; a
            // command has only its `$` line, shown as the target instead.
            if let target = dialog.body.first ?? card.request?.summary ?? subject.command {
                BlockedCodeBox(text: target, isCommand: dialog.body.isEmpty && subject.command != nil)
            }
            let notes = subject.notes.filter { !dialog.body.isEmpty || !$0.hasPrefix("$ ") }
            ForEach(Array(notes.enumerated()), id: \.offset) { @Sendable item in
                MainActorContent {
                    BlockedCardText(item.element)
                }
            }
            if let focused = dialog.focus.focusedOrdinal, focused != 1, let option = dialog.option(focused) {
                BlockedCardText(String(localized: "Selected in the terminal: \(option.label)"))
            }
        case .agyCommand:
            if let summary = card.request?.detail {
                BlockedCardText(summary)
            }
            // What the screen shows; the call fills in only what it cut.
            BlockedCodeBox(text: BlockedRequestMatch.agyRequest(on: dialog, call: card.request), isCommand: true)
        case .agyFileEdit, .agyFileCreate:
            BlockedCodeBox(text: BlockedRequestMatch.agyRequest(on: dialog, call: card.request))
            let lines = BlockedRequestMatch.agyChanges(on: dialog, call: card.request)
            if !lines.isEmpty {
                BlockedChangeBox(lines: lines, marksChanges: true)
            }
        case .codexNetwork:
            EmptyView()
        }
    }

    /// A command under its description; a file by itself, since the title
    /// names the tool; else the card's own words, unless the title already
    /// asks them, as before a subagent starts.
    @ViewBuilder
    private var grokPermission: some View {
        let subject = dialog.subject
        if let command = subject.command {
            if let description = subject.commandDescription {
                BlockedCardText(description)
            }
            BlockedCodeBox(text: card.request?.summary ?? command, isCommand: true)
        } else if let path = subject.filePath {
            BlockedCodeBox(text: card.request?.summary ?? path)
        } else if let description = dialog.body.first, !dialog.asksInTitle {
            BlockedCardText(description)
        }
    }

    // MARK: Choices

    /// What sends a multi-select page's answers: Claude's button, or
    /// Antigravity CLI's Enter, which turns to the next question until the
    /// last. Also what sends the answer chosen beside its preview: Claude's
    /// Enter, and an Oh My Pi HTML form's text or dropdown field.
    private var selectionTitle: String {
        if let button = dialog.options.first(where: { $0.role == .next }) { return button.label }
        // A page of Claude's or Oh My Pi's multi-question form turns to the
        // next question, or to the review page, which submits.
        if [.claudeQuestion, .ompQuestion].contains(dialog.kind), dialog.subject.questionHeaders.count > 1 {
            return String(localized: "Next")
        }
        return dialog.questionPage.map { $0.index < $0.count } == true
            ? String(localized: "Next")
            : String(localized: "Submit", comment: "Sends the chosen answers on a question's last page")
    }

    private var writeInWithSelection: DialogOption? {
        guard [.claudeQuestion, .agyQuestion, .ompQuestion].contains(dialog.kind), dialog.isMultiSelect else { return nil }
        return dialog.options.first { $0.role == .otherText && $0.input != nil }
    }

    /// Sends the checked answers, with `text` written in where given.
    private func selectionButton(writing text: String?) -> some View {
        BlockedPrimaryButton(title: selectionTitle) {
            perform(.submitSelection(selection, text: text))
        }
        .disabled((selection.isEmpty && text == nil) || dialog.answersHeld)
    }

    /// The question this page asks as the call spells it out, where the
    /// transcript has the call while its dialog is open (Claude Code
    /// 2.1.330 writes it only once answered): beside a preview the screen
    /// leaves out each option's description, and cuts a long preview short.
    private var askedQuestion: ChatQuestion? {
        let shown = DialogRowScanner.comparable(dialog.subject.question ?? dialog.title)
        return card.request?.questions.first { DialogRowScanner.comparable($0.text) == shown }
    }

    private func askedIndex(_ option: DialogOption) -> Int? {
        let label = DialogRowScanner.comparable(option.label)
        return askedQuestion?.options.firstIndex { DialogRowScanner.comparable($0.label) == label }
    }

    private func asked(_ option: DialogOption) -> ChatQuestion.Option? {
        askedIndex(option).flatMap { askedQuestion?.options[$0] }
    }

    private func askedDetail(_ option: DialogOption) -> String? {
        askedIndex(option).flatMap { askedQuestion?.optionDetail(at: $0) }
    }

    /// The answer the terminal has the focus on, which Enter gives. None
    /// while `Chat about this` has it.
    private var focusedAnswer: Int? {
        dialog.options.first { $0.isFocused && $0.role == .answer }?.ordinal
    }

    /// The answer the card marks: the one just tapped, else the terminal's.
    private var chosenAnswer: Int? { previewChoice ?? focusedAnswer }

    /// The preview under the answers: the call's for the chosen answer, or
    /// without a matching call the lines the box shows, which are those of
    /// the answer the terminal is on.
    private var shownPreview: String? {
        if askedQuestion != nil { return chosenAnswer.flatMap(dialog.option).flatMap(asked)?.preview }
        let lines = dialog.subject.previewLines
        guard focusedAnswer != nil, !lines.isEmpty else { return nil }
        return lines.joined(separator: "\n")
    }

    /// What the box says it left out of the preview shown from the screen.
    private var previewCutNote: String? {
        askedQuestion == nil ? dialog.subject.previewCutNote : nil
    }

    /// A question with previews: its answers as one list where one is
    /// chosen, with that one's preview under them. Choosing gives no
    /// answer, as in the terminal, where Enter does (`previewAnswer`): it
    /// moves the terminal's focus, and the box draws that answer's preview.
    @ViewBuilder
    private var previewChoices: some View {
        optionRows(dialog.options.filter { $0.role == .answer }) { option in
            let asked = asked(option)
            return BlockedOptionRow(
                label: asked?.label ?? option.label, detail: askedDetail(option) ?? option.detail,
                mark: .choice(option.ordinal == chosenAnswer)
            ) {
                showPreview(of: option.ordinal)
            }
        }
        if let shownPreview {
            BlockedOptionPreview(text: shownPreview)
                // The box still shows the last answer's until the focus moves.
                .opacity(previewChoice == nil || askedQuestion != nil ? 1 : 0.4)
            if let previewCutNote {
                Text("Claude Code's terminal cuts this preview: \(previewCutNote)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func showPreview(of ordinal: Int) {
        guard ordinal != focusedAnswer, previewChoice == nil else { return }
        previewChoice = ordinal
        Task {
            await store.perform(.focus(ordinal: ordinal), shownCard: card)
            previewChoice = nil
        }
    }

    @ViewBuilder
    private var choices: some View {
        if dialog.subject.showsPreviews {
            previewChoices
                .disabled(dialog.answersHeld)
        } else if dialog.kind == .ompQuestion, dialog.focus.notesText != nil {
            EmptyView()
        } else if dialog.kind == .ompQuestion,
            case .select(let currentLabel, let total, _, _) = dialog.subject.ompFieldKind
        {
            ompSelectChoices(currentLabel: currentLabel, total: total)
                .disabled(dialog.answersHeld)
        } else if dialog.kind == .ompQuestion, case .text = dialog.subject.ompFieldKind {
            EmptyView()
        } else if dialog.isMultiSelect {
            optionRows(dialog.options.filter { $0.role == .answer }) { option in
                BlockedOptionRow(
                    label: option.label, detail: option.detail ?? askedDetail(option),
                    mark: .check(selection.contains(option.ordinal)),
                    accessory: noteAccessory(option)
                ) {
                    selection.formSymmetricDifference([option.ordinal])
                }
            }
            .disabled(dialog.answersHeld)
            // With a field, Submit goes under it (`textEntry`).
            if writeInWithSelection == nil {
                selectionButton(writing: nil)
            }
        } else if !pinsChoices {
            let buttons = dialog.options.filter { ![.otherText, .next, .chat].contains($0.role) }
            // The first plain way to allow or go on leads, wherever the
            // program lists it, and the first decline stands beside it:
            // the two make the card's decision. A question's answers stand
            // level, and a choice that saves a rule or switches the mode
            // never leads.
            let lead = buttons.first { [.approve, .trust, .submit].contains($0.role) }
            let decline = lead == nil ? nil : buttons.first { $0.role == .decline }
            let rest = buttons.filter { $0.ordinal != lead?.ordinal && $0.ordinal != decline?.ordinal }
            VStack(spacing: 10) {
                if let lead {
                    decision(going: [lead], leaving: decline.map { [$0] } ?? [])
                    moreAnswers(rest)
                } else {
                    optionRows(rest, row: answerRow)
                }
            }
            .disabled(dialog.answersHeld)
        }
        if let note = dialog.note {
            Text(verbatim: note)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        switch dialog.kind {
        case .codexAsyncCollapsed:
            BlockedPrimaryButton(title: String(localized: "Answer Questions")) {
                perform(.expandQuestions)
            }
        case .codexAsyncQuestion:
            Button {
                perform(.skipQuestion)
            } label: {
                Text("Skip Question")
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .font(.subheadline)
            .buttonStyle(.borderless)
        case .grokQuestion where dialog.options.contains(where: { $0.role == .otherText }):
            Text("Type your own answer in the terminal.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .ompQuestion, .ompQuestionReview:
            let typesInTerminal = dialog.options.contains(where: { $0.role == .otherText && $0.input == nil })
            if dialog.focus.composerDraftGuard || dialog.focus.keysMissOptions || typesInTerminal {
                VStack(alignment: .leading, spacing: 4) {
                    if dialog.focus.composerDraftGuard {
                        Text(verbatim: DialogPlanError.composerDraft.message)
                    } else if dialog.focus.keysMissOptions {
                        Text("Oh My Pi's question doesn't have focus. Press ↑ in the terminal to return to it, or Stop to cancel.")
                    }
                    if typesInTerminal {
                        Text("Type your own answer in the terminal.")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        case .openCodeQuestion:
            Text("Type your own answer in the terminal.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }

    private var ompFieldError: String? {
        switch dialog.subject.ompFieldKind {
        case .choice(let error), .select(_, _, _, let error), .text(_, _, _, _, let error):
            error
        case nil:
            nil
        }
    }

    private func ompSelectCurrentIndex(total: Int) -> Int {
        if let focused = dialog.focus.focusedOrdinal, (1...total).contains(focused) { return focused }
        if let known = dialog.options.first(where: { !$0.label.isEmpty })?.ordinal, (1...total).contains(known) {
            return known
        }
        return 1
    }

    private static func selectOptionMatches(_ candidate: String, shown: String) -> Bool {
        let cand = DialogRowScanner.comparable(candidate)
        let cur = DialogRowScanner.comparable(shown)
        if cand == cur { return true }
        if shown.hasSuffix("…") {
            let prefix = DialogRowScanner.comparable(String(shown.dropLast()))
            return !prefix.isEmpty && cand.hasPrefix(prefix)
        }
        return false
    }

    /// An Oh My Pi 19.2.1 `<select>` dropdown: lists every option from the
    /// matched transcript `ask` call when available, falling back to a stepper
    /// over the screen's `‹ Label ›  i/N` indicator when no transcript call is
    /// matched.
    @ViewBuilder
    private func ompSelectChoices(currentLabel: String, total: Int) -> some View {
        let currentIndex = ompSelectCurrentIndex(total: total)
        if let asked = askedQuestion, asked.options.count == total,
            Self.selectOptionMatches(asked.options[currentIndex - 1].label, shown: currentLabel)
        {
            BlockedOptionGroup {
                ForEach(Array(asked.options.enumerated()), id: \.offset) { @Sendable index, option in
                    MainActorContent {
                        let ordinal = index + 1
                        BlockedOptionRow(
                            label: option.label, detail: asked.optionDetail(at: index),
                            mark: .choice(ordinal == currentIndex)
                        ) {
                            perform(.choose(ordinal: ordinal))
                        }
                        .divided(index > 0)
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        perform(.focus(ordinal: currentIndex - 1))
                    } label: {
                        Image(systemName: "chevron.left")
                            .frame(minWidth: 32, minHeight: 32)
                    }
                    .buttonStyle(BlockedButtonStyle(isCompact: true))
                    .disabled(currentIndex <= 1)
                    .accessibilityLabel("Previous Option")

                    VStack(spacing: 2) {
                        Text(verbatim: currentLabel)
                            .font(.callout.weight(.semibold))
                            .multilineTextAlignment(.center)
                        Text(String(localized: "\(currentIndex) of \(total)"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)

                    Button {
                        perform(.focus(ordinal: currentIndex + 1))
                    } label: {
                        Image(systemName: "chevron.right")
                            .frame(minWidth: 32, minHeight: 32)
                    }
                    .buttonStyle(BlockedButtonStyle(isCompact: true))
                    .disabled(currentIndex >= total)
                    .accessibilityLabel("Next Option")
                }
                BlockedPrimaryButton(title: selectionTitle) {
                    perform(.choose(ordinal: currentIndex))
                }
            }
        }
    }

    /// A trust screen's answers, pinned below its text by `pinsChoices`.
    private var trustChoices: some View {
        decision(
            going: dialog.options.filter { $0.role == .trust }, leaving: dialog.options.filter { $0.role != .trust }
        )
        .disabled(dialog.answersHeldByDraft)
    }

    /// The answers that make a card's one decision share a row whatever
    /// order the program lists them in: leaving on the left at its label's
    /// width, going on filled on the right and taking the rest. Labels too
    /// long for one row stack, going on first. Keys follow ordinals, not
    /// this order.
    private func decision(going: [DialogOption], leaving: [DialogOption]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                decisionButtons(leaving + going, going: going, stacked: false)
            }
            // As tall as each other where one has a second line.
            .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                decisionButtons(going + leaving, going: going, stacked: true)
            }
        }
    }

    private func decisionButtons(_ options: [DialogOption], going: [DialogOption], stacked: Bool) -> some View {
        ForEach(options, id: \.ordinal) { @Sendable option in
            MainActorContent {
                let goes = going.contains { $0.ordinal == option.ordinal }
                Button {
                    perform(.choose(ordinal: option.ordinal))
                } label: {
                    VStack(spacing: 1) {
                        Text(verbatim: option.label)
                        if let detail = option.detail, !detail.isEmpty, detail != option.label {
                            Text(verbatim: detail)
                                .font(.caption)
                                .opacity(0.8)
                        }
                    }
                    .frame(maxWidth: stacked || goes ? .infinity : nil, maxHeight: stacked ? nil : .infinity)
                    .padding(.horizontal, stacked || goes ? 0 : 4)
                }
                .buttonStyle(BlockedButtonStyle(tone: goes ? .filled : .destructive))
            }
        }
    }

    /// The answers past the decision, which allow and also save a rule or
    /// switch the mode. They fold under one row until asked for: a card
    /// opens on its decision, and each of these takes lines to say what it
    /// keeps. Open, every one shows whole.
    @ViewBuilder
    private func moreAnswers(_ options: [DialogOption]) -> some View {
        if !options.isEmpty {
            BlockedOptionGroup {
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                        showsMoreAnswers.toggle()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text(
                            String(
                                localized: "Dialog More Options", defaultValue: "More Options",
                                comment: "Row on a Blocked card that shows the dialog's other answers, not more settings")
                        )
                        .font(.callout)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.down")
                            .font(.footnote.weight(.semibold))
                            .rotationEffect(.degrees(showsMoreAnswers ? 180 : 0))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: showsMoreAnswers)
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, BlockedCardStyle.rowInset)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(BlockedRowStyle())
                .accessibilityValue(showsMoreAnswers ? String(localized: "Expanded") : String(localized: "Collapsed"))
                if showsMoreAnswers {
                    ForEach(options, id: \.ordinal) { @Sendable option in
                        MainActorContent {
                            answerRow(option)
                                .divided(true)
                        }
                    }
                }
            }
        }
    }

    private func answerRow(_ option: DialogOption) -> BlockedOptionRow {
        let detail = option.detail ?? (option.role == .answer ? askedDetail(option) : nil)
        return BlockedOptionRow(
            label: option.label, detail: detail, emphasis: emphasis(of: option),
            accessory: noteAccessory(option)
        ) {
            perform(.choose(ordinal: option.ordinal))
        }
    }

    /// Oh My Pi 19.2.1's HTML form: a radio or checkbox option opens its
    /// note editor in the terminal, which the card then shows
    /// (`ompTextEntry`). The option's choice stays as it was.
    private func noteAccessory(_ option: DialogOption) -> BlockedOptionRow.Accessory? {
        guard dialog.kind == .ompQuestion, case .choice = dialog.subject.ompFieldKind, option.role == .answer
        else { return nil }
        let label = option.label
        let ordinal = option.ordinal
        return if dialog.focus.notedOrdinals.contains(ordinal) {
            BlockedOptionRow.Accessory(
                title: String(localized: "Edit Note"), systemImage: "square.and.pencil",
                accessibilityLabel: String(localized: "Edit Note for \(label)")
            ) { perform(.openNote(ordinal: ordinal)) }
        } else {
            BlockedOptionRow.Accessory(
                title: String(localized: "Add Note"), systemImage: "plus.bubble",
                accessibilityLabel: String(localized: "Add Note for \(label)")
            ) { perform(.openNote(ordinal: ordinal)) }
        }
    }

    /// `options` as one list, or nothing for none.
    @ViewBuilder
    private func optionRows(
        _ options: [DialogOption], row: @escaping @MainActor (DialogOption) -> BlockedOptionRow
    ) -> some View {
        if !options.isEmpty {
            BlockedOptionGroup {
                ForEach(Array(options.enumerated()), id: \.element.ordinal) { @Sendable index, option in
                    MainActorContent {
                        row(option)
                            .divided(index > 0)
                    }
                }
            }
        }
    }

    private func emphasis(of option: DialogOption) -> BlockedOptionEmphasis {
        switch option.role {
        case .decline, .exitProgram: .destructive
        case .approvePersistent: .caution(option.persistenceNote(program: dialog.program))
        case .approveModeSwitch: .caution(String(localized: "Switches the permission mode."))
        default: .plain
        }
    }

    // MARK: Typed answers

    @ViewBuilder
    private var textEntry: some View {
        switch dialog.kind {
        case let kind where Self.noteKinds.contains(kind):
            noteEntry
        case .claudePlan:
            if let field = dialog.options.last(where: { $0.role == .otherText && $0.input != nil }) {
                planFeedback(field)
            }
        case .claudeQuestion where dialog.subject.showsPreviews:
            previewAnswer
        case .claudeQuestion, .agyQuestion, .devinQuestion, .droidQuestion, .droidSpecFeedback:
            if writeInWithSelection != nil {
                VStack(alignment: .leading, spacing: 10) {
                    BlockedTextField(
                        placeholder: String(localized: "Type your own answer"), text: $text, isFocused: $isTextFocused)
                    selectionButton(writing: hasText ? text : nil)
                }
            } else if !dialog.isMultiSelect,
                let field = dialog.options.first(where: { $0.role == .otherText && $0.input != nil })
            {
                HStack(spacing: 8) {
                    BlockedTextField(
                        placeholder: [.agyQuestion, .devinQuestion].contains(dialog.kind)
                            ? String(localized: "Type your own answer") : field.label,
                        text: $text, isFocused: $isTextFocused)
                    Button("Send") { perform(.respond(ordinal: field.ordinal, text: text)) }
                        .buttonStyle(BlockedButtonStyle())
                        .disabled(!hasText)
                }
            }
        case .ompQuestion:
            // An opened note brings its saved text to edit, in focus.
            ompTextEntry
                .onChange(of: dialog.focus.notesText == nil, initial: true) { wasClosed, closed in
                    guard wasClosed != closed || !closed else { return }
                    text = closed ? "" : dialog.focus.notesText ?? ""
                    // After the update that adds the field, which can't
                    // take focus before it exists.
                    if wasClosed, !closed { Task { isTextFocused = true } }
                }
        case .codexQuestion:
            // `None of the above` answers as it is, or with notes.
            if let field = dialog.options.first(where: { $0.role == .otherText }) {
                VStack(alignment: .leading, spacing: 10) {
                    BlockedTextField(placeholder: String(localized: "Add details"), text: $text, isFocused: $isTextFocused)
                    Button {
                        perform(hasText ? .respond(ordinal: field.ordinal, text: text) : .choose(ordinal: field.ordinal))
                    } label: {
                        Text(verbatim: field.label)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(BlockedButtonStyle())
                }
            }
        default:
            EmptyView()
        }
    }

    /// Oh My Pi 19.2.1 HTML form typed input: `<input>`, `<textarea>`, radio
    /// or checkbox `Other:`, and an open inline option note editor.
    @ViewBuilder
    private var ompTextEntry: some View {
        if let openNote = dialog.focus.notesText {
            let target = dialog.subject.ompNoteTarget ?? String(localized: "Option")
            let ordinal = dialog.focus.focusedOrdinal ?? 1
            VStack(alignment: .leading, spacing: 10) {
                Text(String(localized: "Note for \(target)"))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                BlockedTextField(
                    placeholder: String(localized: "Add a note"), text: $text, isFocused: $isTextFocused)
                Text("Oh My Pi sends a note only with a chosen option.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                // Blank text removes a saved note, as Enter does in the
                // terminal; the same text saves it unchanged.
                let removes = !openNote.isEmpty && !hasText
                let unchanged =
                    !openNote.isEmpty
                    && text.trimmingCharacters(in: .whitespaces) == openNote.trimmingCharacters(in: .whitespaces)
                HStack(spacing: 8) {
                    Button("Keep") { perform(.focus(ordinal: ordinal)) }
                        .buttonStyle(BlockedButtonStyle())
                    Button {
                        perform(unchanged ? .choose(ordinal: ordinal) : .amend(ordinal: ordinal, note: text))
                    } label: {
                        Text(removes ? "Remove Note" : "Save Note")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(BlockedButtonStyle(tone: .filled))
                    .disabled(openNote.isEmpty && !hasText)
                }
            }
            .disabled(dialog.answersHeld)
        } else if case .text(let isMultiline, let isNumber, let isRequired, _, _) = dialog.subject.ompFieldKind {
            VStack(alignment: .leading, spacing: 10) {
                if let existing = dialog.focus.inputText {
                    BlockedCardText(existing)
                    BlockedPrimaryButton(title: selectionTitle) {
                        perform(.choose(ordinal: 1))
                    }
                    Text("Edit or clear this value in the terminal.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    let placeholder = ompFieldPlaceholder(isMultiline: isMultiline, isNumber: isNumber)
                    BlockedTextField(
                        placeholder: placeholder, text: $text, isFocused: $isTextFocused,
                        isMultiline: isMultiline,
                        keyboardType: isNumber ? .numbersAndPunctuation : .default)
                    BlockedPrimaryButton(
                        title: !isRequired && !hasText ? String(localized: "Skip") : selectionTitle
                    ) {
                        perform(hasText ? .respond(ordinal: 1, text: text) : .choose(ordinal: 1))
                    }
                    .disabled(isRequired && !hasText)
                }
            }
            .disabled(dialog.answersHeld)
        } else if writeInWithSelection != nil {
            VStack(alignment: .leading, spacing: 10) {
                BlockedTextField(
                    placeholder: String(localized: "Type your own answer"), text: $text, isFocused: $isTextFocused)
                selectionButton(writing: hasText ? text : nil)
            }
            .disabled(dialog.answersHeld)
        } else if !dialog.isMultiSelect,
            let field = dialog.options.first(where: { $0.role == .otherText && $0.input != nil })
        {
            HStack(spacing: 8) {
                BlockedTextField(
                    placeholder: String(localized: "Type your own answer"), text: $text, isFocused: $isTextFocused)
                Button("Send") { perform(.respond(ordinal: field.ordinal, text: text)) }
                    .buttonStyle(BlockedButtonStyle())
                    .disabled(!hasText)
            }
            .disabled(dialog.answersHeld)
        }
    }

    private func ompFieldPlaceholder(isMultiline: Bool, isNumber: Bool) -> String {
        if let option = dialog.options.first, case .placeholder(let shown) = option.input, !shown.isEmpty {
            return shown
        }
        if isMultiline { return String(localized: "Type your notes") }
        if isNumber { return String(localized: "Enter a number") }
        return String(localized: "Type your answer")
    }

    /// Notes the terminal already holds for a question with previews, in
    /// its open field or kept by the closed one. They go with the answer,
    /// and Heeler adds none to them.
    private var terminalNotes: String? {
        if let saved = dialog.focus.savedNotes { return saved }
        guard let open = dialog.focus.notesText, !open.isEmpty else { return nil }
        return open
    }

    /// Sends the answer chosen beside its preview, with the question's
    /// notes when the field has any: Claude's `n`.
    private var previewAnswer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let terminalNotes {
                BlockedCardText(String(localized: "Notes from the terminal: \(terminalNotes)"))
            } else {
                BlockedTextField(placeholder: notePlaceholder, text: $text, isFocused: $isTextFocused)
                if let chat {
                    Text("To answer in your own words, tap \(chat.label).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            BlockedPrimaryButton(title: previewAnswerTitle) {
                guard let chosenAnswer else { return }
                perform(
                    hasText && terminalNotes == nil
                        ? .amend(ordinal: chosenAnswer, note: text) : .choose(ordinal: chosenAnswer))
            }
            .disabled(chosenAnswer == nil)
        }
    }

    private var notePlaceholder: String {
        guard let option = chosenAnswer.flatMap(dialog.option) else { return String(localized: "Add notes") }
        return String(localized: "Note on \(asked(option)?.label ?? option.label)")
    }

    private var previewAnswerTitle: String {
        guard terminalNotes != nil || hasText else { return selectionTitle }
        return dialog.subject.questionHeaders.count > 1
            ? String(localized: "Next with Note") : String(localized: "Submit with Note")
    }

    /// Claude's Tab on `Yes` or `No`: the answer with a note. While the
    /// field is open its two buttons stand in for the answers, declining on
    /// the left as on a trust screen.
    @ViewBuilder
    private var noteEntry: some View {
        if isAddingNote {
            VStack(spacing: 10) {
                BlockedTextField(
                    placeholder: String(
                        localized: "Tell \(dialog.program.chatName) what to do",
                        comment: "Placeholder of the note field on a permission card: the program's name"),
                    text: $text, isFocused: $isTextFocused)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        noteEntryButtons(stacked: false)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 8) {
                        noteEntryButtons(stacked: true)
                    }
                }
                .disabled(!hasText)
                Button {
                    isAddingNote = false
                    text = ""
                } label: {
                    Text("Cancel")
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .font(.subheadline)
                .buttonStyle(.borderless)
            }
        } else {
            Button {
                isAddingNote = true
                isTextFocused = true
            } label: {
                Label("Add a Note", systemImage: "text.bubble")
                    .labelStyle(BlockedCardLabelStyle())
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .font(.subheadline)
            .buttonStyle(.borderless)
        }
    }

    @ViewBuilder
    private func noteEntryButtons(stacked: Bool) -> some View {
        let decline = dialog.options.first(where: { $0.role == .decline })
        let allow = dialog.options.first(where: { $0.role == .approve })
        if stacked {
            if let allow, !card.takesRequest {
                allowWithNoteButton(allow, stacked: true)
            }
            if let decline {
                declineWithNoteButton(decline, stacked: true)
            }
        } else {
            if let decline {
                declineWithNoteButton(decline, stacked: false)
            }
            if let allow, !card.takesRequest {
                allowWithNoteButton(allow, stacked: false)
            }
        }
    }

    private func declineWithNoteButton(_ decline: DialogOption, stacked: Bool) -> some View {
        Button {
            perform(.amend(ordinal: decline.ordinal, note: text))
        } label: {
            Text("Decline with Note")
                .frame(maxWidth: .infinity, maxHeight: stacked ? nil : .infinity)
        }
        .buttonStyle(BlockedButtonStyle(tone: .destructive))
    }

    private func allowWithNoteButton(_ allow: DialogOption, stacked: Bool) -> some View {
        Button {
            perform(.amend(ordinal: allow.ordinal, note: text))
        } label: {
            Text("Allow with Note")
                .frame(maxWidth: .infinity, maxHeight: stacked ? nil : .infinity)
        }
        .buttonStyle(BlockedButtonStyle(tone: .filled))
    }

    /// The plan's feedback row: sent back, or approved with the note, which
    /// takes the first approval option and its mode.
    private func planFeedback(_ field: DialogOption) -> some View {
        let approvesWithNote = field.detail?.hasPrefix("shift+tab to approve") == true
        let approval = dialog.options.first { $0.role != .otherText }
        return VStack(alignment: .leading, spacing: 10) {
            BlockedTextField(placeholder: field.label, text: $text, isFocused: $isTextFocused)
            HStack(spacing: 8) {
                Button("Send Back") { perform(.respond(ordinal: field.ordinal, text: text)) }
                if approvesWithNote {
                    Button("Approve with Note") { perform(.approvePlan(note: text)) }
                }
            }
            .buttonStyle(BlockedButtonStyle(isCompact: true))
            .disabled(!hasText)
            if approvesWithNote, let approval {
                Text("Approve with Note picks “\(approval.label)”.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func perform(_ action: DialogAction) {
        isTextFocused = false
        Task { await store.perform(action, shownCard: card) }
    }
}

/// The card folded away, with Stop still at hand.
private struct BlockedCollapsedBar: View {
    let store: BlockedCardStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var dialog: BlockedDialog? {
        if case .card(let card) = store.content { return card.dialog }
        return nil
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // One line can't hold the buttons at these sizes: the title
                // goes above them, and a long button wraps.
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        icon
                        title
                    }
                    countdown
                    HStack(spacing: 10) {
                        buttons
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 10) {
                    icon
                    HStack(spacing: 6) {
                        title
                            .lineLimit(1)
                        countdown
                            .lineLimit(1)
                            .fixedSize()
                    }
                    Spacer(minLength: 0)
                    // Only the title gives way on a narrow screen.
                    buttons
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .font(.subheadline)
    }

    private var icon: some View {
        BlockedCardSymbol(name: dialog?.symbol ?? BlockedCardStyle.unknownSymbol)
    }

    private var title: some View {
        Text(verbatim: dialog?.cardTitle ?? String(localized: "Waiting for Input"))
            .font(.subheadline.weight(.semibold))
    }

    @ViewBuilder
    private var countdown: some View {
        if let autoBlock = store.autoBlock {
            BlockedCollapsedCountdown(deadline: autoBlock)
        }
    }

    @ViewBuilder
    private var buttons: some View {
        if case .card(let shown) = store.content, shown.dialog.canStop {
            Button(shown.dialog.stopTitle, role: .destructive) {
                Task { await store.perform(.dismiss, shownCard: shown) }
            }
            .buttonStyle(.borderless)
            .disabled(!store.canStop)
        }
        BlockedShowButton { store.isCollapsed = false }
    }
}

struct BlockedShowButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Show", systemImage: "chevron.up")
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(ThemeVeil.control, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private extension BlockedDialog {
    /// Codex's and Antigravity CLI's `Question i/n` as the header's page
    /// indicator, `i of n` as a question form shows it; a single question
    /// has no pages.
    var pageLabel: String? {
        guard let page = questionPage, page.count > 1 else { return nil }
        return String(localized: "\(page.index) of \(page.count)")
    }

    var cardTitle: String {
        switch kind {
        case .claudeQuestion, .codexQuestion, .codexAsyncQuestion, .ompQuestion, .grokQuestion, .openCodeQuestion,
            .agyQuestion, .devinQuestion:
            String(localized: "Question")
        case .codexAsyncCollapsed: String(localized: "Questions")
        case .ompApproval: subject.toolName.map { String(localized: "Allow \($0)") } ?? String(localized: "Allow Tool")
        case .grokCancelTurn: String(localized: "Subagents Still Running")
        // The program's own title stays the page's progress, which the
        // planner matches; the card says it in the user's language.
        case .claudeQuestionReview: String(localized: "Review your answers")
        case .ompQuestionReview: String(localized: "Review answers")
        default: title.hasSuffix(":") ? String(title.dropLast()) : title
        }
    }

    /// The note on Codex's folded questions, whose title is its own
    /// `2 questions`: the count, in the user's words.
    var collapsedQuestionsNote: String {
        guard let count = Int(title.prefix { $0.isNumber }) else {
            return String(localized: "Codex asked questions. Its turn goes on, and the answers go with its next step.")
        }
        return count == 1
            ? String(localized: "Codex asked \(count) question. Its turn goes on, and the answers go with its next step.")
            : String(localized: "Codex asked \(count) questions. Its turn goes on, and the answers go with its next step.")
    }

    /// Whether Stop does something a card can name: the planner refuses it
    /// on Codex's asynchronous question, on Grok Build's questions and
    /// subagent panel, where Esc only parks the keyboard or keeps the turn
    /// running, and on Antigravity CLI's trust prompt, where what Esc does
    /// isn't known.
    var canStop: Bool {
        ![.codexAsyncQuestion, .grokQuestion, .grokCancelTurn, .grokFork, .agyWorkspaceTrust].contains(kind)
    }

    /// Whether the open card offers Esc itself: only when no option
    /// already sends it.
    var stopsFromCard: Bool {
        canStop && !options.contains { [.decline, .exitProgram, .cancel].contains($0.role) }
    }
}

extension BlockedDialog {
    /// What the dialog asks about, as the symbol beside its title. A
    /// program's one dialog for every tool goes by what it shows.
    var symbol: String {
        switch kind {
        case .claudeBash, .codexExec, .agyCommand: "terminal"
        case .claudeFileEdit, .claudeFileCreate, .codexPatch, .agyFileEdit, .agyFileCreate: "pencil"
        case .claudeFileRead: "doc.text"
        case .claudeFetch, .codexNetwork: "globe"
        case .claudePlan, .devinPlan, .droidSpec, .droidSpecAutonomy, .droidSpecFeedback: "list.bullet"
        case .claudeQuestion, .claudeQuestionReview, .codexQuestion, .codexAsyncCollapsed, .codexAsyncQuestion,
            .ompQuestion, .ompQuestionReview, .grokQuestion, .openCodeQuestion, .agyQuestion, .devinQuestion, .droidQuestion, .droidQuestionReview, .piQuestion:
            "questionmark.circle"
        case .claudeWorkspaceTrust, .codexWorkspaceTrust, .agyWorkspaceTrust, .devinWorkspaceTrust, .droidWorkspaceTrust,
            .piWorkspaceTrust: "folder"
        case .grokCancelTurn, .grokFork: "arrow.triangle.branch"
        case .ompApproval, .grokPermission, .openCodePermission, .devinPermission, .droidPermission:
            subject.command != nil ? "terminal" : subject.filePath != nil ? "doc.text" : "hand.raised"
        }
    }

    /// What Stop does, for the folded card, a question form and an open
    /// card whose options don't send it: it quits Claude Code or Codex on
    /// the trust dialog (Codex without `--no-daemon` goes back to its Agent
    /// Command Center instead), only denies an Oh My Pi approval, presses a
    /// Grok Build permission's reject row, rejects an OpenCode permission,
    /// dismisses an OpenCode question, as OpenCode's `esc dismiss` says,
    /// and skips an Antigravity CLI question, as its `esc Skip` says: on a
    /// card the question on screen, on a form the page it shows, sent with
    /// the answers (`QuestionFormDraft.skip`); the turn goes on.
    var stopTitle: String {
        switch kind {
        case .claudeWorkspaceTrust: String(localized: "Exit Claude Code")
        case .codexWorkspaceTrust: options.first { $0.role == .decline }?.label ?? String(localized: "Quit Codex")
        case .ompApproval, .grokPermission: String(localized: "Deny")
        case .openCodePermission: String(localized: "Reject")
        case .openCodeQuestion: String(localized: "Dismiss")
        case .devinQuestion: String(localized: "Cancel Question")
        case .agyQuestion:
            String(localized: "Skip", comment: "On an Antigravity CLI question card: skips the question shown")
        default: String(localized: "Stop")
        }
    }
}

// MARK: - Parts

enum BlockedCardStyle {
    /// Buttons, fields and the answers' list.
    static let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    /// A list row's inset, and a field's.
    static let rowInset: CGFloat = 14
    /// For a dialog Heeler can't name.
    static let unknownSymbol = "ellipsis.rectangle"
    /// A row's line about what else choosing it does.
    static let caution = Color(uiColor: AgentStatusPalette.yellowInk)
}

/// What a dialog asks about, in a column as wide for every glyph so titles
/// line up. The column grows with the text, or a large glyph would reach
/// the title beside it.
struct BlockedCardSymbol: View {
    let name: String

    var body: some View {
        BlockedCardSymbolColumn {
            Image(systemName: name)
                .font(.body.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .accessibilityHidden(true)
    }
}

struct BlockedCardSymbolColumn<Symbol: View>: View {
    @ViewBuilder let symbol: Symbol
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 22

    var body: some View {
        symbol.frame(width: width)
    }
}

struct BlockedCardLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            BlockedCardSymbolColumn { configuration.icon }
            configuration.title
        }
    }
}

private struct BlockedCardNotice: View {
    let text: String

    var body: some View {
        Label {
            BlockedSelectable(copied: text, source: .card(AttributedString(text), style: .footnote)) {
                Text(verbatim: text)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(BlockedCardStyle.caution)
        }
        .labelStyle(BlockedCardLabelStyle())
        .font(.footnote)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct BlockedCardHeader: View {
    /// What the dialog asks about (`BlockedDialog.symbol`).
    var symbol = BlockedCardStyle.unknownSymbol
    let title: String
    let detail: String?
    let isActing: Bool
    /// Nil for a title the Agent wrote, which shows every line.
    var lineLimit: Int? = 2
    let collapse: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            BlockedCardSymbol(name: symbol)
            Group {
                if lineLimit == nil {
                    BlockedSelectable(
                        copied: title, source: .card(AttributedString(title), style: .title), hugs: true
                    ) {
                        Text(verbatim: title)
                            .font(.headline)
                    }
                } else {
                    Text(verbatim: title)
                        .font(.headline)
                        .lineLimit(lineLimit)
                }
            }
            .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(verbatim: detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if isActing {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Answering")
            }
            Spacer(minLength: 8)
            Button(action: collapse) {
                Image(systemName: "chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            // Plain, so the chevron stays gray rather than take the tint.
            .buttonStyle(.plain)
            .accessibilityLabel("Minimize")
            // A full touch target in a header one line tall, its chevron
            // near the card's edge.
            .padding(.vertical, -8)
            .padding(.trailing, -12)
        }
    }
}

struct BlockedCardFooter: View {
    let notice: String?
    var stopTitle: String? = nil
    let isReady: Bool
    /// Whether Stop acts, when it may while the rest waits.
    var canStop: Bool? = nil
    var stop: () -> Void = {}
    /// A quieter way out than Stop, at the trailing edge: Claude's `Chat
    /// about this` on a question form.
    var asideTitle: String? = nil
    var canAside: Bool? = nil
    var aside: () -> Void = {}
    /// Shows or hides the key pad, where options cover most answers.
    var keys: Binding<Bool>? = nil
    var openTerminal: (() -> Void)? = nil

    private var hasControls: Bool {
        stopTitle != nil || asideTitle != nil || keys != nil || openTerminal != nil
    }

    var body: some View {
        if notice != nil || hasControls {
            VStack(alignment: .leading, spacing: 8) {
                if let notice {
                    BlockedCardNotice(text: notice)
                        .accessibilityIdentifier("chat.blocked-card.notice")
                }
                if hasControls {
                    HStack(spacing: 16) {
                        if let stopTitle {
                            Button(stopTitle, role: .destructive, action: stop)
                                .disabled(!(canStop ?? isReady))
                        }
                        if let keys {
                            Button {
                                keys.wrappedValue.toggle()
                            } label: {
                                Label(keys.wrappedValue ? "Hide Keys" : "Keys", systemImage: "keyboard")
                            }
                        }
                        Spacer(minLength: 0)
                        if let asideTitle {
                            Button(asideTitle, action: aside)
                                .disabled(!(canAside ?? isReady))
                        }
                        if let openTerminal {
                            Button(action: openTerminal) {
                                Label("Open in Terminal", systemImage: "terminal")
                            }
                        }
                    }
                    .font(.subheadline)
                    .buttonStyle(.borderless)
                }
            }
        }
    }
}

/// The filled button that sends what a card holds. A card's lead answer is
/// filled the same way, beside its decline, so a card fills one or the
/// other.
struct BlockedPrimaryButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(BlockedButtonStyle(tone: .filled))
    }
}

/// A card's buttons that stand by themselves: the filled one, and quiet
/// ones on the fill the answers' list has.
struct BlockedButtonStyle: ButtonStyle {
    enum Tone {
        case filled
        case quiet
        case destructive
    }

    var tone: Tone = .quiet
    /// A smaller button, for a step beside a field rather than an answer.
    var isCompact = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(isCompact ? .subheadline : tone == .filled ? .body.weight(.semibold) : .body)
            .multilineTextAlignment(.center)
            .foregroundStyle(foreground)
            .padding(.horizontal, BlockedCardStyle.rowInset)
            .padding(.vertical, isCompact ? 6 : 10)
            .frame(minHeight: isCompact ? 40 : 46)
            .background(fill, in: BlockedCardStyle.shape)
            .contentShape(BlockedCardStyle.shape)
            .opacity(configuration.isPressed ? 0.6 : isEnabled ? 1 : 0.45)
    }

    private var foreground: Color {
        switch tone {
        case .filled: .white
        case .quiet: .primary
        case .destructive: .red
        }
    }

    private var fill: Color {
        tone == .filled ? .accentColor : ThemeVeil.control
    }
}

enum BlockedOptionEmphasis: Equatable {
    case plain
    case destructive
    /// Plain, with a line saying what else choosing it does.
    case caution(String)
}

/// A card's answers as the rows of one list: a question's, or the ones past
/// a card's decision.
struct BlockedOptionGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .background(ThemeVeil.control, in: BlockedCardStyle.shape)
        .clipShape(BlockedCardStyle.shape)
    }
}

/// One answer in a `BlockedOptionGroup`.
struct BlockedOptionRow: View {
    /// What a row that holds a choice shows before its label.
    enum Mark: Equatable {
        case none
        /// One of several, where one answers.
        case choice(Bool)
        /// One of several, where any number answer.
        case check(Bool)
    }

    /// A second button at the row's end, which acts on the option without
    /// choosing it.
    struct Accessory {
        let title: String
        let systemImage: String
        let accessibilityLabel: String
        let action: () -> Void
    }

    let label: String
    var detail: String? = nil
    var emphasis: BlockedOptionEmphasis = .plain
    var mark: Mark = .none
    var accessory: Accessory? = nil
    let action: () -> Void

    var body: some View {
        if let accessory {
            HStack(spacing: 0) {
                choice
                Button(action: accessory.action) {
                    Label(accessory.title, systemImage: accessory.systemImage)
                        .font(.footnote.weight(.medium))
                        .padding(.trailing, BlockedCardStyle.rowInset)
                        .padding(.leading, 8)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .fixedSize()
                .accessibilityLabel(accessory.accessibilityLabel)
            }
        } else {
            choice
        }
    }

    private var choice: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: Self.markSpacing) {
                markSymbol
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: label)
                        .font(.callout.weight(isOn ? .semibold : .regular))
                        .foregroundStyle(emphasis == .destructive ? Color.red : .primary)
                    if let detail, !detail.isEmpty, detail != label {
                        Text(verbatim: detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if case .caution(let warning) = emphasis {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(BlockedCardStyle.caution)
                            .padding(.top, 1)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, BlockedCardStyle.rowInset)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(BlockedRowStyle())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// The row under a line that starts where its label does; a list's
    /// first row has none.
    func divided(_ shows: Bool) -> some View {
        overlay(alignment: .top) {
            if shows {
                Divider()
                    .padding(.leading, BlockedCardStyle.rowInset + (mark == .none ? 0 : Self.markWidth + Self.markSpacing))
            }
        }
    }

    private static let markWidth: CGFloat = 22
    private static let markSpacing: CGFloat = 12

    private var isOn: Bool {
        mark == .choice(true) || mark == .check(true)
    }

    @ViewBuilder
    private var markSymbol: some View {
        let name: String? = switch mark {
        case .none: nil
        case .choice(let isOn): isOn ? "checkmark.circle.fill" : "circle"
        case .check(let isOn): isOn ? "checkmark.square.fill" : "square"
        }
        if let name {
            Image(systemName: name)
                .font(.title3)
                .foregroundStyle(isOn ? Color.accentColor : Color(uiColor: .tertiaryLabel))
                .frame(width: Self.markWidth)
                .accessibilityHidden(true)
        }
    }
}

private struct BlockedRowStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // A shape, as a diff's tints are (`BlockedChangeBox`).
            .background { Rectangle().fill(configuration.isPressed ? ThemeVeil.control : .clear) }
            .opacity(isEnabled ? 1 : 0.45)
    }
}

struct BlockedTextField: View {
    let placeholder: String
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    var isMultiline = false
    var keyboardType: UIKeyboardType = .default
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(alignment: isMultiline ? .top : .center, spacing: 10) {
            Image(systemName: "pencil")
                .foregroundStyle(.secondary)
                .padding(.top, isMultiline ? 4 : 0)
                .accessibilityHidden(true)
            Group {
                if isMultiline {
                    TextField(placeholder, text: $text, axis: .vertical)
                        .lineLimit(3...6)
                } else {
                    TextField(placeholder, text: $text)
                        .submitLabel(.done)
                }
            }
            .focused(isFocused)
            .keyboardType(keyboardType)
        }
        .padding(.horizontal, BlockedCardStyle.rowInset)
        .padding(.vertical, isMultiline ? 10 : 0)
        .frame(minHeight: 46)
        // A card short of room squeezes the row, and the lines it holds
        // would spill out over the card.
        .fixedSize(horizontal: false, vertical: isMultiline)
        .background(ThemeVeil.control, in: BlockedCardStyle.shape)
        .overlay {
            if isFocused.wrappedValue {
                BlockedCardStyle.shape.strokeBorder(Color.accentColor, lineWidth: 1.5)
            }
        }
        // The whole row takes the tap, not only the text's line.
        .contentShape(BlockedCardStyle.shape)
        .onTapGesture { isFocused.wrappedValue = true }
        .opacity(isEnabled ? 1 : 0.45)
    }
}

struct BlockedCardText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        BlockedSelectable(copied: text, source: .card(AttributedString(text), style: .detail)) {
            Text(verbatim: text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

/// A question's text, with the Host paths it names opening as they do in a
/// Chat message. Option rows stay plain: a tap there answers.
struct BlockedPathText: View {
    let text: String
    @Environment(\.chatImageOpener) private var imageOpener
    @Environment(\.chatFileOpener) private var fileOpener

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(Self.linked(text, offersImages: imageOpener != nil, offersFiles: fileOpener != nil))
            .chatMessageLinks(opener: imageOpener)
    }

    static func linked(_ text: String, offersImages: Bool, offersFiles: Bool) -> AttributedString {
        var marked = AttributedString()
        ChatImageLink.append(text, attributes: AttributeContainer(), to: &marked)
        var result = marked
        if offersImages {
            for run in marked.runs {
                guard let path = run[ChatImageLink.PathAttribute.self] else { continue }
                result[run.range].link = ChatImageLink.url(for: path)
            }
        }
        return ChatFileLink.enabling(in: result, enabled: offersFiles)
    }
}

struct BlockedSelectable<Plain: View>: View {
    let copied: String
    let source: ChatSelectableText.Source
    var hugs = false
    @ViewBuilder let plain: Plain
    @State private var selection: ChatTextSelection?
    @Environment(\.chatImageOpener) private var imageOpener

    var body: some View {
        Group {
            if let selection {
                ChatSelectableText(source: source, hugs: hugs, selection: selection)
                    .chatMessageLinks(opener: imageOpener)
            } else {
                plain
                    .contentShape(.rect)
                    .gesture(BlockedTextPress(began: select))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityAction(named: Text("Copy Message")) { UIPasteboard.general.string = copied }
        .onChange(of: copied) { end() }
        .onDisappear(perform: end)
    }

    private func select(at point: CGPoint) {
        let next = ChatTextSelection(rowID: .pending(UUID()), pressPoint: point)
        let message = copied
        next.messageMenuItems = {
            [
                UIAction(title: String(localized: "Copy Message"), image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = message
                }
            ]
        }
        next.endsOnOutsideTap = true
        next.ended = { Task { @MainActor in end() } }
        selection = next
    }

    private func end() {
        selection?.finish()
        selection = nil
    }
}

struct BlockedQuestionText: View {
    let text: String
    @Environment(\.chatImageOpener) private var imageOpener
    @Environment(\.chatFileOpener) private var fileOpener

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        BlockedSelectable(
            copied: text,
            source: .card(
                BlockedPathText.linked(text, offersImages: imageOpener != nil, offersFiles: fileOpener != nil),
                style: .question)
        ) {
            BlockedPathText(text)
                .font(.body.weight(.semibold))
        }
    }
}

private struct BlockedTextPress: UIGestureRecognizerRepresentable {
    let began: (CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        UILongPressGestureRecognizer()
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        guard recognizer.state == .began else { return }
        began(context.converter.localLocation)
    }
}

/// What a card quotes from the terminal: a command behind the shell's `$`,
/// or a path, an address or a folder as it is.
struct BlockedCodeBox: View {
    let text: String
    var isCommand = false

    var body: some View {
        ChatTerminalText(text: text, isCommand: isCommand, foldedLines: 6)
    }
}

/// What choosing a question's option gives, as the Agent wrote it for the
/// box Claude Code draws beside the options: a mockup, a snippet, a
/// diagram. Monospaced on the terminal's black, as that box is, and without
/// the fences of a code block, which the box leaves out too. A line wider
/// than the card scrolls sideways rather than wraps, so columns stay
/// aligned.
struct BlockedOptionPreview: View {
    let text: String

    var body: some View {
        ChatTerminalBlock {
            ScrollView(.horizontal) {
                Text(verbatim: Self.shown(text))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
        .accessibilityIdentifier("chat.blocked-card.preview")
    }

    nonisolated static func shown(_ preview: String) -> String {
        preview.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .newlines)
    }
}

/// A file dialog's content: an edit's lines tinted by their `+` or `-`
/// mark, which follows the line number.
struct BlockedChangeBox: View {
    let lines: [String]
    let marksChanges: Bool

    var body: some View {
        ChatTerminalChangeLines(lines: lines, marks: marksChanges ? .numbered : .none)
    }
}

private struct BlockedPlanBox: View {
    let text: String
    @State private var blocks: [ChatMarkdownBlock] = []
    @State private var parsedText: String?

    var body: some View {
        Group {
            if parsedText == text {
                BlockedSelectable(copied: text, source: .markdown(blocks, isMuted: false)) {
                    ChatMarkdownView(blocks: blocks)
                }
            } else {
                Text(verbatim: text)
                    .font(.body)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, BlockedCardStyle.rowInset)
        .padding(.vertical, 12)
        .background(ThemeVeil.control, in: BlockedCardStyle.shape)
        .task(id: text) {
            let source = text
            let parsed = await Task.detached(priority: .userInitiated) {
                ChatMarkdown.blocks(from: source)
            }.value
            guard !Task.isCancelled else { return }
            blocks = parsed
            parsedText = source
        }
    }
}

/// Grows with its content up to `maxHeight`, then scrolls. A smaller parent
/// proposal, such as the room above a keyboard, also limits the viewport.
/// A flat cut reads as the card's end, so an option cut there would hide
/// the answers past it, a decline too. An edge fades instead while more
/// waits past it, and the scroll indicator flashes once the content
/// overflows, as the card shows or later. Content that fits draws as it is.
struct BlockedScrollingContent<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: Content
    @State private var contentHeight: CGFloat = 0
    @State private var hidden = BlockedEdgeFade.Hidden()
    @State private var flashes = 0

    var body: some View {
        let height = min(max(contentHeight, 1), maxHeight)
        ScrollView {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .frame(minHeight: 0, idealHeight: height, maxHeight: height)
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicatorsFlash(trigger: flashes)
        .modifier(BlockedEdgeFade(hidden: $hidden))
        // On appearing as well as on a change, and a beat later: an overflow
        // read in the commit that inserts the card bumps the trigger before
        // its scroll view can show the bar (live 2026-11-09). A passing
        // overflow, such as the 1 pt first layout's, cancels before it.
        .task(id: hidden.overflows) {
            guard hidden.overflows, (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            flashes += 1
        }
    }
}

private struct BlockedEdgeFade: ViewModifier {
    struct Hidden: Equatable {
        var above = false
        var below = false

        var overflows: Bool { above || below }
    }

    @Binding var hidden: Hidden

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Hidden.self) { geometry in
                let offset = geometry.contentOffset.y + geometry.contentInsets.top
                return Hidden(
                    above: offset > 1,
                    below: offset + geometry.containerSize.height < geometry.contentSize.height - 1)
            } action: { _, next in
                hidden = next
            }
            .mask {
                VStack(spacing: 0) {
                    edge(hides: hidden.above, from: .bottom, to: .top)
                    Rectangle()
                    edge(hides: hidden.below, from: .top, to: .bottom)
                }
            }
    }

    private func edge(hides: Bool, from start: UnitPoint, to end: UnitPoint) -> some View {
        LinearGradient(colors: [.black, .black.opacity(hides ? 0 : 1)], startPoint: start, endPoint: end)
            .frame(height: 24)
    }
}
