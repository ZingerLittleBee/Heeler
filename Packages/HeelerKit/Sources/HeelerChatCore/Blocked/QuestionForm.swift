import Foundation
import HeelerCore

/// One question's answer in a question form, held until every question has
/// one.
package enum QuestionFormAnswer: Hashable, Sendable {
    /// One of the question's options, by its index in the call.
    case option(Int)
    /// A multi-select question's options, by index, and what was written
    /// with them where the form takes that (`QuestionForm.writesInWithSelection`).
    case options(Set<Int>, text: String? = nil)
    /// An answer the user typed: Claude's `Type something.` row, Codex's
    /// `None of the above` with notes, Antigravity CLI's `Write-in...`.
    case text(String)
    /// No answer: Antigravity CLI's Esc skips the question on screen and
    /// turns the page, so a skip goes out in its page's turn, as an answer
    /// does (`QuestionForm.skipsPageByPage`).
    case skipped

    /// What the user typed, which goes into one of the program's fields.
    package var typedText: String? {
        switch self {
        case .options(_, let text): text
        case .text(let text): text
        case .option, .skipped: nil
        }
    }
}

/// A dialog asking several questions at once, filled in on the card before
/// any key goes out (ADR 0024). The transcript spells out every question
/// while the screen shows one page at a time, so each page is checked
/// against its question before it is answered, and Claude's review page
/// against the answers before they are submitted.
package struct QuestionForm: Equatable, Sendable {
    package let program: ChatProgram
    package let questions: [ChatQuestion]
    package let takesData: Bool

    /// The form for a card on the first page of an ask the transcript shows
    /// in full. A single question, or any later page, is answered as the
    /// card shows it.
    package init?(card: BlockedCard) {
        if card.takesData {
            guard let request = card.request, request.questions.count > 1,
                Set(request.questions.compactMap(\.id)).count == request.questions.count,
                request.questions.allSatisfy(Self.takesData)
            else { return nil }
            self.init(program: card.dialog.program, questions: request.questions, takesData: true)
            return
        }
        guard !card.dialog.answersHeldByDraft else { return nil }
        guard let request = card.request, request.questions.count > (card.dialog.kind == .piQuestion ? 0 : 1),
            request.questions.allSatisfy({ !$0.options.isEmpty })
        else { return nil }
        self.init(program: card.dialog.program, questions: request.questions)
        guard page(card.dialog, shows: 0) else { return nil }
        if sendsAllKeysAtOnce {
            guard Self.canBatchStart(on: card.dialog),
                request.questions.allSatisfy(Self.supportsOmpBatch)
            else { return nil }
        }
    }

    package init(program: ChatProgram, questions: [ChatQuestion], takesData: Bool = false) {
        self.program = program
        self.questions = questions
        self.takesData = takesData
    }

    package func allowsFreeText(for question: ChatQuestion) -> Bool {
        if question.hasPreviews { return false }
        if question.fieldKind == .select || question.fieldKind == .selectMultiple { return false }
        if takesData, question.fieldKind == .radio || question.fieldKind == .checkbox, question.options.count < 2 {
            return false
        }
        if question.fieldKind == .text { return true }
        return !question.isMultiSelect || writesInWithSelection
    }

    /// Whether a page can be skipped on its own. Antigravity CLI's Esc
    /// skips only the question on screen, which is the form's first until
    /// the answers go out, so a skip is held with the answers and sent on
    /// its own page. Claude Code's and Codex's Esc ends the whole ask, so
    /// their form's Stop acts at once.
    package var skipsPageByPage: Bool { program == .agy }

    package var writesInWithSelection: Bool {
        program == .claude || program == .agy || program == .pi || program == .omp
    }

    package var sendsAllKeysAtOnce: Bool { program == .omp }

    package static func canBatchStart(on dialog: BlockedDialog) -> Bool {
        dialog.focus.focusedOrdinal == 1
            && dialog.focus.checked.isEmpty
            && !dialog.options.contains { $0.isChecked == true }
            && dialog.focus.notesText == nil
            && !dialog.hasTypedText
            && !dialog.answersHeld
    }

    private static func takesData(_ question: ChatQuestion) -> Bool {
        switch question.fieldKind {
        case .radio, .checkbox, .select, .selectMultiple: !question.options.isEmpty
        case .text: true
        case .boolDeck, nil: false
        }
    }

    private static func supportsOmpBatch(_ question: ChatQuestion) -> Bool {
        switch question.fieldKind {
        case .radio: !question.isMultiSelect
        case .checkbox: question.isMultiSelect
        case .select, .selectMultiple, .boolDeck, .text, nil: false
        }
    }

    package func batchSteps(for answers: [QuestionFormAnswer]) -> [DialogStep]? {
        guard answers.count == questions.count else { return nil }
        return batchSteps(for: answers, in: questions.indices)
    }

    package func batchSteps(for answers: [QuestionFormAnswer], in range: Range<Int>) -> [DialogStep]? {
        guard answers.count == questions.count,
            range.lowerBound >= 0, range.upperBound <= questions.count
        else { return nil }
        var steps: [DialogStep] = []
        var keys: [String] = []
        func flush() {
            if !keys.isEmpty { steps.append(.keys(keys)) }
            keys = []
        }
        for index in range {
            let question = questions[index]
            let answer = answers[index]
            switch answer {
            case .option(let option) where !question.isMultiSelect && question.options.indices.contains(option):
                keys += Array(repeating: "down", count: option)
                keys.append("enter")
            case .text(let text) where !question.isMultiSelect && !question.options.isEmpty:
                keys += Array(repeating: "down", count: question.options.count)
                flush()
                steps.append(.paste(text))
                keys.append("enter")
            case .options(let options, let text)
            where question.isMultiSelect && (!options.isEmpty || text != nil)
                && options.allSatisfy(question.options.indices.contains):
                var row = 0
                for option in options.sorted() {
                    keys += Array(repeating: "down", count: option - row)
                    keys.append("space")
                    row = option
                }
                if let text {
                    keys += Array(repeating: "down", count: question.options.count - row)
                    flush()
                    steps.append(.paste(text))
                }
                keys.append("enter")
            default:
                return nil
            }
        }
        flush()
        return steps
    }

    package func batchKeys(for answers: [QuestionFormAnswer]) -> [String]? {
        guard let steps = batchSteps(for: answers) else { return nil }
        var keys: [String] = []
        for step in steps {
            guard case .keys(let more) = step else { return nil }
            keys += more
        }
        return keys
    }

    /// Whether `dialog` is the page asking question `index`, with the
    /// options the call lists.
    package func page(_ dialog: BlockedDialog, shows index: Int) -> Bool {
        guard questions.indices.contains(index) else { return false }
        let question = questions[index]
        switch dialog.kind {
        case .claudeQuestion:
            let headers = dialog.subject.questionHeaders
            guard headers.count == questions.count, dialog.progress == headers[index],
                dialog.isMultiSelect == question.isMultiSelect
            else { return false }
        case .codexQuestion:
            guard dialog.progress == "Question \(index + 1)/\(questions.count)" else { return false }
        case .agyQuestion:
            guard dialog.progress == "Question \(index + 1)/\(questions.count)",
                dialog.isMultiSelect == question.isMultiSelect
            else { return false }
        case .ompQuestion:
            guard dialog.questionPage.map({ $0.index == index + 1 && $0.count == questions.count }) == true,
                dialog.isMultiSelect == question.isMultiSelect
            else { return false }
            if let kind = dialog.subject.ompFieldKind {
                guard case .choice = kind else { return false }
            }
        case .piQuestion:
            return true
        default:
            return false
        }
        let shown = dialog.options.filter { $0.role == .answer }.map { DialogRowScanner.comparable($0.label) }
        return DialogRowScanner.comparable(dialog.subject.question ?? dialog.title)
            == DialogRowScanner.comparable(question.text)
            && shown == question.options.map { DialogRowScanner.comparable($0.label) }
    }

    /// What gives `answer` on `dialog`, the page for question `index`.
    package func action(
        _ answer: QuestionFormAnswer, forQuestion index: Int, on dialog: BlockedDialog
    ) throws(DialogPlanError) -> DialogAction {
        guard page(dialog, shows: index) else {
            throw .unsupported(String(localized: "Question \(index + 1) on screen isn't the one the card showed."))
        }
        let answers = dialog.options.filter { $0.role == .answer }
        let isMultiSelect = dialog.isMultiSelect
        switch answer {
        case .option(let choice) where !isMultiSelect && answers.indices.contains(choice):
            return .choose(ordinal: answers[choice].ordinal)
        case .options(let choices, let text) where isMultiSelect && choices.allSatisfy(answers.indices.contains):
            return .submitSelection(Set(choices.map { answers[$0].ordinal }), text: text)
        case .text(let text) where !isMultiSelect:
            if let field = dialog.options.first(where: { $0.role == .otherText }) {
                return .respond(ordinal: field.ordinal, text: text)
            }
        case .skipped where skipsPageByPage:
            return .skipQuestion
        default:
            break
        }
        throw .unsupported(String(localized: "Question \(index + 1) doesn't take that answer."))
    }

    package enum ReviewDifference: Equatable, Sendable {
        case page
        case question(Int)
    }

    package func reviewDifference(_ dialog: BlockedDialog, from answers: [QuestionFormAnswer]) -> ReviewDifference? {
        let shown = dialog.subject.reviewAnswers
        guard dialog.kind == .claudeQuestionReview || dialog.kind == .ompQuestionReview,
            shown.count == questions.count, answers.count == questions.count
        else { return .page }
        return questions.indices.first { index in
            let named = DialogRowScanner.comparable(shown[index].question)
            let question = questions[index]
            let items =
                dialog.subject.reviewAnswerItems.indices.contains(index) ? dialog.subject.reviewAnswerItems[index] : nil
            return named != DialogRowScanner.comparable(question.text)
                && named != question.header.map(DialogRowScanner.comparable)
                || !review(shown[index].answer, items: items, reads: answers[index], for: question)
        }.map(ReviewDifference.question)
    }

    package func reviewMatches(_ shown: String, _ answer: QuestionFormAnswer, for question: ChatQuestion) -> Bool {
        review(shown, items: nil, reads: answer, for: question)
    }

    private func review(
        _ shown: String, items shownItems: [String]?, reads answer: QuestionFormAnswer, for question: ChatQuestion
    ) -> Bool {
        let expected = text(of: answer, for: question)
        if program == .omp, case .text = answer {
            var read = shown.trimmingCharacters(in: .whitespaces)
            if read.hasPrefix("Other:") { read = String(read.dropFirst("Other:".count)) }
            read = read.trimmingCharacters(in: .whitespaces)
            let cut = read.hasSuffix("…")
            if cut { read = String(read.dropLast()).trimmingCharacters(in: .whitespaces) }
            let want = DialogRowScanner.comparable(expected)
            let got = DialogRowScanner.comparable(read)
            return !got.isEmpty && (cut ? want.hasPrefix(got) : want == got)
        }
        if program == .omp, case .options(let indices, let written) = answer {
            let labels = question.options.map(\.label)
            let tail = written.map { [$0.trimmingCharacters(in: .whitespaces)] } ?? []
            let expectedItems = indices.sorted().filter(labels.indices.contains).map { labels[$0] } + tail
            if let shownItems {
                var read = shownItems
                if let written = tail.first, let row = read.lastIndex(where: { $0.hasPrefix("Other:") }),
                    review(read[row], items: nil, reads: .text(written), for: question)
                {
                    read[row] = written
                }
                return read.map(DialogRowScanner.comparable).sorted()
                    == expectedItems.map(DialogRowScanner.comparable).sorted()
            }
            return DialogRowScanner.comparable(shown)
                == DialogRowScanner.comparable(expectedItems.joined(separator: ", "))
        }
        guard case .options = answer else {
            return DialogRowScanner.comparable(shown) == DialogRowScanner.comparable(expected)
        }
        guard let shownItems = Self.items(shown), let expectedItems = Self.items(expected) else { return false }
        return shownItems.map(DialogRowScanner.comparable).sorted() == expectedItems.map(DialogRowScanner.comparable).sorted()
    }

    /// The answer as the review page words it: option labels joined by
    /// commas, each quoted where it holds a comma or a quote, any written
    /// answer last, or the typed text.
    package func text(of answer: QuestionFormAnswer, for question: ChatQuestion) -> String {
        let labels = question.options.map(\.label)
        switch answer {
        case .option(let index):
            return labels.indices.contains(index) ? labels[index] : ""
        case .options(let indices, let text):
            let written = text.map { [$0.trimmingCharacters(in: .whitespaces)] } ?? []
            return (indices.sorted().filter(labels.indices.contains).map { labels[$0] } + written)
                .map(Self.listed).joined(separator: ", ")
        case .text(let text):
            return text.trimmingCharacters(in: .whitespaces)
        case .skipped:
            return ""
        }
    }

    private static func listed(_ label: String) -> String {
        guard label.contains(",") || label.contains("\"") else { return label }
        let escaped = label.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"" + escaped + "\""
    }

    private static func items(_ list: String) -> [String]? {
        var items: [String] = []
        var rest = Substring(list)
        while true {
            rest = rest.drop(while: \.isWhitespace)
            var item = ""
            if rest.first == "\"" {
                rest = rest.dropFirst()
                var closed = false
                while let character = rest.popFirst() {
                    if character == "\"" {
                        closed = true
                        break
                    }
                    item.append(character == "\\" ? rest.popFirst() ?? character : character)
                }
                rest = rest.drop(while: \.isWhitespace)
                guard closed, rest.isEmpty || rest.first == "," else { return nil }
            } else {
                item = String(rest.prefix { $0 != "," })
                rest = rest.drop(while: { $0 != "," })
            }
            items.append(item)
            guard rest.popFirst() == "," else { return items }
        }
    }
}

/// A question form's answers while the card holds them, and the page it
/// shows. Turning a page sends nothing: the screen stays on the first
/// question whichever page the card shows, so nothing here acts on the
/// screen before the answers go out together.
package struct QuestionFormDraft: Equatable {
    package let form: QuestionForm
    package private(set) var page = 0
    /// A single-select question's option, by question.
    package private(set) var choices: [Int?]
    /// A multi-select question's checked options, by question.
    package private(set) var selections: [Set<Int>]
    package private(set) var texts: [String]
    private var optionsOverText: Set<Int> = []
    /// The questions skipped, where a page can be (`QuestionForm.skipsPageByPage`).
    package private(set) var skipped: Set<Int> = []

    /// - Parameter checked: The first question's options already checked
    ///   in the terminal, which stay checked.
    package init(form: QuestionForm, checked: Set<Int> = [], typed: [String] = []) {
        self.form = form
        let count = form.questions.count
        // Claude's page for a question with previews opens on its first
        // option, whose preview shows; so does the form's.
        choices = form.questions.map { $0.hasPreviews ? 0 : nil }
        selections = [checked] + Array(repeating: [], count: max(0, count - 1))
        texts = (0..<count).map { typed.indices.contains($0) ? typed[$0] : "" }
    }

    package var question: ChatQuestion { form.questions[page] }
    package var isLastPage: Bool { page == form.questions.count - 1 }
    package var isSkipped: Bool { skipped.contains(page) }

    /// Every question's answer, nil while one has none.
    package var answers: [QuestionFormAnswer]? {
        let answers = form.questions.indices.compactMap(answer(at:))
        return answers.count == form.questions.count ? answers : nil
    }

    package func validationError(at index: Int) -> String? {
        guard form.takesData else { return nil }
        return PiQuestionAnswer.validationError(for: form.questions[index], text: texts[index])
    }

    package func answer(at index: Int) -> QuestionFormAnswer? {
        let question = form.questions[index]
        let text = texts[index].trimmingCharacters(in: .whitespaces)
        if question.isMultiSelect {
            let written = form.allowsFreeText(for: question) && !text.isEmpty ? text : nil
            if !selections[index].isEmpty || written != nil { return .options(selections[index], text: written) }
            if form.takesData && !question.isRequired { return .options([]) }
        } else if question.fieldKind == .text {
            if !text.isEmpty {
                if form.takesData && PiQuestionAnswer.validationError(for: question, text: texts[index]) != nil {
                    return nil
                }
                return .text(text)
            }
            if form.takesData && !question.isRequired { return .text("") }
        } else {
            if usesText(at: index) { return .text(text) }
            if let choice = choices[index] { return .option(choice) }
        }
        return skipped.contains(index) ? .skipped : nil
    }

    package func isChosen(_ option: Int) -> Bool {
        choices[page] == option && !usesText(at: page)
    }

    package func usesText(at index: Int) -> Bool {
        form.questions.indices.contains(index)
            && form.allowsFreeText(for: form.questions[index])
            && !optionsOverText.contains(index)
            && !texts[index].trimmingCharacters(in: .whitespaces).isEmpty
    }

    package func persistedText(at index: Int) -> String {
        guard form.questions.indices.contains(index), texts.indices.contains(index) else { return "" }
        let question = form.questions[index]
        guard form.allowsFreeText(for: question) else { return "" }
        if question.isMultiSelect || usesText(at: index) {
            return texts[index]
        }
        return ""
    }

    package func isChecked(_ option: Int) -> Bool { selections[page].contains(option) }

    package var text: String { texts[page] }

    /// An option answers a single-select question and moves on, as a digit
    /// does in the terminal; the last page waits for Submit. Beside
    /// previews a digit only shows the option's, so the page stays.
    package mutating func choose(_ option: Int) {
        choices[page] = option
        optionsOverText.insert(page)
        skipped.remove(page)
        if !isLastPage, !question.hasPreviews { page += 1 }
    }

    package mutating func toggle(_ option: Int) {
        selections[page].formSymmetricDifference([option])
        if !selections[page].isEmpty { skipped.remove(page) }
    }

    package mutating func type(_ text: String) {
        texts[page] = text
        optionsOverText.remove(page)
        if !text.trimmingCharacters(in: .whitespaces).isEmpty { skipped.remove(page) }
    }

    package mutating func selectText() {
        optionsOverText.remove(page)
        if !texts[page].trimmingCharacters(in: .whitespaces).isEmpty { skipped.remove(page) }
    }

    /// Skips the page shown, not the one on screen, and moves on as a
    /// chosen option does; the last page waits for Submit. The store sends
    /// the skip as that page's key, in its turn.
    package mutating func skip() {
        guard form.skipsPageByPage else { return }
        choices[page] = nil
        selections[page] = []
        texts[page] = ""
        optionsOverText.remove(page)
        skipped.insert(page)
        if !isLastPage { page += 1 }
    }

    package mutating func go(to target: Int) {
        guard form.questions.indices.contains(target) else { return }
        page = target
    }
}
