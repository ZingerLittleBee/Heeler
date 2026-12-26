import SwiftUI
import HeelerCore
import HeelerChatCore
import HeelerDomain

/// Several questions at once (ADR 0024), answered on the card one at a time
/// and sent together: the store then answers the dialog page by page,
/// checking each page before its keys. Back changes an answer, since
/// nothing has gone to the program yet. On Antigravity CLI, Skip skips the
/// page the card shows and goes out with the answers, since Esc in the
/// terminal would skip the question on screen, the first.
struct QuestionFormCard: View {
    let card: BlockedCard
    let form: QuestionForm
    let store: BlockedCardStore
    let maxHeight: CGFloat
    @State private var draft: QuestionFormDraft
    @State private var answerVoice = CardAnswerVoice()
    @FocusState private var isTextFocused: Bool

    init(card: BlockedCard, form: QuestionForm, store: BlockedCardStore, maxHeight: CGFloat) {
        self.card = card
        self.form = form
        self.store = store
        self.maxHeight = maxHeight
        // Options already checked in the terminal stay checked.
        let shown = card.dialog.options.filter { $0.role == .answer }
        let checked = card.takesData
            ? [] : Set(shown.indices.filter { card.dialog.focus.checked.contains(shown[$0].ordinal) })
        let typed = form.questions.indices.map { store.typedAnswer(field: $0, on: card) }
        _draft = State(
            initialValue: store.formDraft(for: form)
                ?? QuestionFormDraft(form: form, checked: checked, typed: typed))
    }

    private var question: ChatQuestion { draft.question }
    private var page: Int { draft.page }
    private var isReady: Bool { store.progress == .ready }

    private var detail: String {
        draft.isSkipped
            ? String(
                localized: "\(page + 1) of \(form.questions.count), skipped",
                comment: "Question card header: the current question of the total, which is skipped")
            : String(localized: "\(page + 1) of \(form.questions.count)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            BlockedCardHeader(
                symbol: card.dialog.symbol, title: String(localized: "Question"), detail: detail,
                isActing: store.progress == .acting, collapse: { store.isCollapsed = true })
            BlockedScrollingContent(maxHeight: maxHeight) {
                VStack(alignment: .leading, spacing: 10) {
                    prompt
                    if !question.options.isEmpty {
                        options
                    }
                    if let preview {
                        BlockedOptionPreview(text: preview)
                    }
                }
                .disabled(!isReady || answerVoice.voice.blocksSend)
            }
            // A page starts at its top.
            .id(page)
            // Below the scrolling part, so the field stays in view over the
            // keyboard it raises.
            controls
                .disabled(!isReady)
            if form.skipsPageByPage {
                BlockedCardFooter(
                    notice: store.notice, stopTitle: card.dialog.stopTitle, isReady: isReady,
                    canStop: isReady && !draft.isSkipped, stop: skip)
            } else {
                BlockedCardFooter(
                    notice: store.notice, stopTitle: card.dialog.stopTitle, isReady: isReady, canStop: store.canStop,
                    stop: stop,
                    asideTitle: chat?.label, aside: chatInstead)
            }
        }
        .onChange(of: draft) { _, draft in
            store.keepFormDraft(draft, on: card)
        }
        .onChange(of: page) { answerVoice.voice.cancel() }
    }

    private var prompt: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let header = question.header, !header.isEmpty {
                Text(verbatim: header)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            BlockedPathText(question.text)
                .font(.body.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            if let rangeHint = PiQuestionAnswer.rangeHint(for: question) {
                Text(verbatim: rangeHint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// One list either way: check boxes where any number answer, else
    /// marks that show which one does.
    private var options: some View {
        BlockedOptionGroup {
            ForEach(Array(question.options.enumerated()), id: \.offset) { @Sendable index, option in
                MainActorContent {
                    let detail = question.optionDetail(at: index)
                    if question.isMultiSelect {
                        BlockedOptionRow(
                            label: option.label, detail: detail, mark: .check(draft.isChecked(index))
                        ) {
                            draft.toggle(index)
                        }
                        .divided(index > 0)
                    } else {
                        BlockedOptionRow(
                            label: option.label, detail: detail, mark: .choice(draft.isChosen(index))
                        ) {
                            choose(index)
                        }
                        .divided(index > 0)
                    }
                }
            }
        }
    }

    /// The chosen option's preview, on a question whose options have them.
    private var preview: String? {
        guard question.hasPreviews else { return nil }
        return question.options.indices.first(where: draft.isChosen).flatMap { question.options[$0].preview }
    }

    /// Claude's `Chat about this`: no answers, a conversation instead. It
    /// stands apart from the options, which it isn't one of.
    private var chat: DialogOption? {
        card.dialog.options.first { $0.role == .chat }
    }

    private var textFieldPlaceholder: String {
        if question.isNumeric { return String(localized: "Enter a number") }
        if question.options.isEmpty { return String(localized: "Type your answer") }
        return String(localized: "Type your own answer")
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if form.allowsFreeText(for: question) {
                BlockedAnswerEntry(
                    placeholder: textFieldPlaceholder,
                    text: Binding(get: { draft.text }, set: { if $0 != draft.text { draft.type($0) } }),
                    isFocused: $isTextFocused, answerVoice: answerVoice,
                    keyboardType: question.isNumeric ? .numbersAndPunctuation : .default,
                    offersVoice: !question.isNumeric)
                    .opacity(
                        question.isMultiSelect || draft.usesText(at: page)
                            || draft.text.trimmingCharacters(in: .whitespaces).isEmpty ? 1 : 0.5)
                    .onChange(of: isTextFocused) { _, focused in
                        if focused { draft.selectText() }
                    }
                if let error = draft.validationError(at: page) {
                    Label {
                        Text(error)
                            .foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "exclamationmark.circle")
                            .foregroundStyle(BlockedCardStyle.caution)
                    }
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                if page > 0 {
                    Button {
                        go(to: page - 1)
                    } label: {
                        Label("Back", systemImage: "chevron.backward")
                    }
                    .buttonStyle(BlockedButtonStyle())
                    .disabled(answerVoice.voice.blocksSend)
                }
                BlockedPrimaryButton(
                    title: draft.isLastPage ? String(localized: "Submit Answers") : String(localized: "Next"),
                    action: advance
                )
                .disabled(
                    answerVoice.voice.blocksSend
                        || (draft.isLastPage ? draft.answers == nil : draft.answer(at: page) == nil))
            }
        }
    }

    // MARK: Answers

    /// An option answers a single-select question and moves on, as a digit
    /// does in the terminal; the last page waits for Submit. Beside
    /// previews the page stays, to compare them.
    private func choose(_ index: Int) {
        isTextFocused = false
        draft.choose(index)
    }

    private func advance() {
        if draft.isLastPage {
            guard let answers = draft.answers else { return }
            isTextFocused = false
            Task { await store.submit(answers, shownCard: card) }
        } else {
            go(to: page + 1)
        }
    }

    private func go(to target: Int) {
        isTextFocused = false
        draft.go(to: target)
    }

    /// Antigravity CLI's Skip: the page the card shows goes out skipped
    /// with the answers (`QuestionFormDraft.skip`).
    private func skip() {
        isTextFocused = false
        draft.skip()
    }

    private func stop() {
        isTextFocused = false
        Task { await store.perform(.dismiss, shownCard: card) }
    }

    private func chatInstead() {
        guard let chat else { return }
        isTextFocused = false
        Task { await store.perform(.choose(ordinal: chat.ordinal), shownCard: card) }
    }
}
