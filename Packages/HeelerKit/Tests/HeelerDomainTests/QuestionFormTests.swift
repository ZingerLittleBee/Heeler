import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport

/// Several questions filled in on the card, then answered page by page:
/// which cards get a form, the action each page takes, and the drive
/// against a drawn program, which stops wherever a page isn't the one
/// expected.
@MainActor
@Suite("Question form", .timeLimit(.minutes(1)))
struct QuestionFormTests {
    // MARK: Which cards

    @Test func theFirstPageOfAnAskTheTranscriptSpellsOutGetsAForm() throws {
        let form = try #require(QuestionForm(card: try Self.card("claude-08-c4-auq-q1", Self.claudeRequest)))
        #expect(form.questions.map(\.text) == ["Which colors?", "Which size?"])
        #expect(QuestionForm(card: try Self.card("codex-04-x3-q1", Self.codexRequest)) != nil)
    }

    @Test func aFirstPageHeldByTextInClaudesInputBoxKeepsItsHeldCard() throws {
        let page = try Self.dialog("claude-08-c4-auq-q1")
        #expect(QuestionForm(card: BlockedCard(dialog: page, request: Self.claudeRequest)) != nil)
        #expect(QuestionForm(card: BlockedCard(dialog: page.holdingDraft(), request: Self.claudeRequest)) == nil)
    }

    @Test func otherPagesAndAsksKeepTheCardTheyShow() throws {
        // A later page goes on as the screen shows it.
        #expect(QuestionForm(card: try Self.card("claude-11-c4-q2", Self.claudeRequest)) == nil)
        #expect(QuestionForm(card: try Self.card("codex-05-x3-q2", Self.codexRequest)) == nil)
        let colors = try Self.dialog("claude-08-c4-auq-q1")
        #expect(QuestionForm(card: BlockedCard(dialog: colors, request: nil)) == nil)

        var single = Self.claudeRequest
        single.questions.removeLast()
        #expect(QuestionForm(card: try Self.card("claude-08-c4-auq-q1", single)) == nil)
        var otherOptions = Self.claudeRequest
        otherOptions.questions[0].options = ["Red", "Green", "Purple"]
        #expect(QuestionForm(card: try Self.card("claude-08-c4-auq-q1", otherOptions)) == nil)
        var singleSelect = Self.claudeRequest
        singleSelect.questions[0].isMultiSelect = false
        #expect(QuestionForm(card: try Self.card("claude-08-c4-auq-q1", singleSelect)) == nil)
    }

    // MARK: Actions

    @Test func eachAnswerBecomesTheActionItsPageTakes() throws {
        let form = try #require(QuestionForm(card: try Self.card("claude-08-c4-auq-q1", Self.claudeRequest)))
        let colors = try Self.dialog("claude-08-c4-auq-q1")
        #expect(try form.action(.options([0, 2]), forQuestion: 0, on: colors) == .submitSelection([1, 3]))
        #expect(throws: DialogPlanError.self) { try form.action(.option(0), forQuestion: 0, on: colors) }
        #expect(throws: DialogPlanError.self) { try form.action(.text("Teal"), forQuestion: 0, on: colors) }

        let size = try Self.dialog("claude-11-c4-q2")
        #expect(try form.action(.option(1), forQuestion: 1, on: size) == .choose(ordinal: 2))
        #expect(try form.action(.text("Medium"), forQuestion: 1, on: size) == .respond(ordinal: 3, text: "Medium"))
        // A page answers only its own question.
        #expect(throws: DialogPlanError.self) { try form.action(.option(1), forQuestion: 0, on: size) }

        let codex = try #require(QuestionForm(card: try Self.card("codex-04-x3-q1", Self.codexRequest)))
        let color = try Self.dialog("codex-04-x3-q1")
        #expect(try codex.action(.option(1), forQuestion: 0, on: color) == .choose(ordinal: 2))
        #expect(
            try codex.action(.text("Medium please"), forQuestion: 1, on: try Self.dialog("codex-05-x3-q2"))
                == .respond(ordinal: 3, text: "Medium please"))
    }

    /// Antigravity CLI's pages read `Question i/n`; a multi-select page
    /// draws check boxes and takes a set.
    @Test func agyPagesTakeTheAnswersTheirQuestionsDo() throws {
        let request = ChatPendingRequest(
            entryID: ChatEntryID("agy:9:tool:0"), callID: "agy:9:tool:0", kind: .question, toolName: "ask_question",
            summary: "Which fruits do you like?",
            questions: [
                ChatQuestion(text: "Which fruits do you like?", options: ["apple", "pear", "plum"], isMultiSelect: true),
                ChatQuestion(text: "What is your favorite season?", options: ["summer", "winter"]),
            ])
        let form = try #require(QuestionForm(card: try Self.card("agy-113-ask-question-multiselect-q1-of-2-62x41", request)))
        let fruits = try Self.dialog("agy-113-ask-question-multiselect-q1-of-2-62x41")
        #expect(try form.action(.options([0, 2]), forQuestion: 0, on: fruits) == .submitSelection([1, 3]))
        #expect(throws: DialogPlanError.self) { try form.action(.option(0), forQuestion: 0, on: fruits) }
        let season = try Self.dialog("agy-114-ask-question-multiselect-q1-after-enter-62x41")
        #expect(try form.action(.option(1), forQuestion: 1, on: season) == .choose(ordinal: 2))
        #expect(try form.action(.text("spring"), forQuestion: 1, on: season) == .respond(ordinal: 3, text: "spring"))

        var singleSelect = request
        singleSelect.questions[0].isMultiSelect = false
        #expect(QuestionForm(card: try Self.card("agy-113-ask-question-multiselect-q1-of-2-62x41", singleSelect)) == nil)
    }

    @Test func multiQuestionAgyAskQuestionSurfacesRecommendedIndicator() throws {
        let json = #"""
        {"step_index":9,"source":"ASSISTANT","type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"ask_question","args":{"questions":[{"question":"Which fruits do you like?","options":["(Recommended) apple","pear","plum"],"is_multi_select":true},{"question":"What is your favorite season?","options":["summer","(Recommended) winter"],"is_multi_select":false}]}}]}
        """#
        let step = try #require(AgyStep.decode(ChatLine(offset: 0, length: json.utf8.count, data: Data(json.utf8))))
        let call = try #require(step.calls.first)
        let questions = AgyToolCall(entryID: ChatEntryID("agy:9:tool:0"), call: call).questions
        #expect(questions.count == 2)
        #expect(questions[0].recommendedIndex == 0)
        #expect(questions[0].options.map(\.label) == ["apple", "pear", "plum"])
        #expect(questions[1].recommendedIndex == 1)
        #expect(questions[1].options.map(\.label) == ["summer", "winter"])

        let request = ChatPendingRequest(
            entryID: ChatEntryID("agy:9:tool:0"), callID: "agy:9:tool:0", kind: .question, toolName: "ask_question",
            summary: "Which fruits do you like?", questions: questions)
        let form = try #require(QuestionForm(card: try Self.card("agy-113-ask-question-multiselect-q1-of-2-62x41", request)))
        let recommended = String(
            localized: "Recommended", comment: "Under the answer the agent recommends on a question card")

        #expect(form.questions[0].isRecommendedOption(at: 0))
        #expect(!form.questions[0].isRecommendedOption(at: 1))
        #expect(form.questions[0].optionDetail(at: 0) == recommended)
        #expect(form.questions[0].optionDetail(at: 1) == nil)
        #expect(form.questions[1].optionDetail(at: 0) == nil)
        #expect(form.questions[1].optionDetail(at: 1) == recommended)
    }

    @Test func piQuestionFormCombinesRecommendedIndicatorWithDescriptions() throws {
        let recommended = String(
            localized: "Recommended", comment: "Under the answer the agent recommends on a question card")
        let request = ChatPendingRequest(
            entryID: ChatEntryID("pi:1"), callID: "call-1", kind: .question, toolName: PiQuestionAnswer.toolName,
            summary: "Pick cache mode",
            questions: [
                ChatQuestion(
                    id: "cache",
                    text: "Pick cache mode",
                    options: [
                        ChatQuestion.Option(label: "Shared", detail: "Reuse build artifacts"),
                        ChatQuestion.Option(label: "Isolated", detail: "Clean directory per run"),
                    ],
                    recommendedIndex: 0),
                ChatQuestion(
                    id: "region",
                    text: "Pick region",
                    options: [
                        ChatQuestion.Option(label: "US East"),
                        ChatQuestion.Option(label: "EU West", detail: recommended),
                    ],
                    recommendedIndex: 1),
            ])
        let dialog = try #require(PiQuestionAnswer.dialog(for: request))
        let form = try #require(QuestionForm(card: BlockedCard(dialog: dialog, request: request)))

        #expect(form.questions[0].optionDetail(at: 0) == "\(recommended) · Reuse build artifacts")
        #expect(form.questions[0].optionDetail(at: 1) == "Clean directory per run")
        #expect(form.questions[1].optionDetail(at: 0) == nil)
        #expect(form.questions[1].optionDetail(at: 1) == recommended)

        let outOfBounds = ChatQuestion(text: "Bounds", options: ["Only"], recommendedIndex: 3)
        #expect(!outOfBounds.isRecommendedOption(at: 0))
        #expect(!outOfBounds.isRecommendedOption(at: 3))
        #expect(outOfBounds.optionDetail(at: 0) == nil)
        #expect(outOfBounds.optionDetail(at: 3) == nil)
    }

    @Test func anAgyMultiSelectPageTakesAWrittenAnswer() throws {
        let stem = "agy-163-ask-question-multiselect-q1-of-2-checked-120x40"
        let form = try #require(QuestionForm(card: try Self.card(stem, Self.fruitsAndSizeRequest)))
        #expect(form.writesInWithSelection)
        let fruits = try Self.dialog(stem)
        #expect(
            try form.action(.options([0], text: "mango"), forQuestion: 0, on: fruits)
                == .submitSelection([1], text: "mango"))
        #expect(
            try form.action(.options([], text: "mango"), forQuestion: 0, on: fruits)
                == .submitSelection([], text: "mango"))
        #expect(form.text(of: .options([0], text: "mango"), for: form.questions[0]) == "apple, mango")

        var draft = QuestionFormDraft(form: form)
        #expect(draft.answer(at: 0) == nil)
        draft.type("mango ")
        #expect(draft.answer(at: 0) == .options([], text: "mango"))
        draft.toggle(0)
        #expect(draft.answer(at: 0) == .options([0], text: "mango"))
        draft.type(" ")
        #expect(draft.answer(at: 0) == .options([0]))
    }

    @Test func aClaudeMultiSelectPageTakesAWrittenAnswer() throws {
        let form = try #require(QuestionForm(card: try Self.card("claude-08-c4-auq-q1", Self.claudeRequest)))
        #expect(form.writesInWithSelection)
        let colors = try Self.dialog("claude-08-c4-auq-q1")
        #expect(
            try form.action(.options([0], text: "Teal"), forQuestion: 0, on: colors)
                == .submitSelection([1], text: "Teal"))

        var draft = QuestionFormDraft(form: form)
        draft.type("Teal")
        #expect(draft.answer(at: 0) == .options([], text: "Teal"))
        draft.toggle(0)
        #expect(draft.answer(at: 0) == .options([0], text: "Teal"))
        #expect(
            form.reviewMatches(
                #"Red, "Mango, kiwi""#, .options([0], text: "Mango, kiwi"), for: form.questions[0]))
    }

    /// Antigravity CLI's Esc skips the question on screen, which stays the
    /// first until the answers go out, so Skip on a later page is held as
    /// that page's answer and goes out only once that page shows.
    @Test func anAgySkipIsThePagesOwnAnswer() throws {
        let form = try #require(QuestionForm(card: try Self.card("agy-44-ask-question-multi-120x40", Self.agyRequest)))
        #expect(form.skipsPageByPage)
        let first = try Self.dialog("agy-44-ask-question-multi-120x40")
        let second = try Self.dialog("agy-45-ask-question-multi-q2-120x40")
        #expect(try form.action(.skipped, forQuestion: 1, on: second) == .skipQuestion)
        #expect(try form.action(.skipped, forQuestion: 0, on: first) == .skipQuestion)
        // The second page's skip never goes to the first question.
        #expect(throws: DialogPlanError.self) { try form.action(.skipped, forQuestion: 1, on: first) }

        // Claude Code's and Codex's Esc ends the whole ask: no page skips.
        let claude = try #require(QuestionForm(card: try Self.card("claude-08-c4-auq-q1", Self.claudeRequest)))
        let codex = try #require(QuestionForm(card: try Self.card("codex-04-x3-q1", Self.codexRequest)))
        #expect(!claude.skipsPageByPage && !codex.skipsPageByPage)
        #expect(throws: DialogPlanError.self) {
            try codex.action(.skipped, forQuestion: 0, on: try Self.dialog("codex-04-x3-q1"))
        }
        var draft = QuestionFormDraft(form: codex)
        draft.skip()
        #expect(draft.page == 0)
        #expect(draft.answer(at: 0) == nil)
    }

    /// Skip on the card's second page skips the second question; the
    /// first keeps its answer, and an answer given later replaces a skip.
    @Test func anAgyDraftSkipsThePageItShows() throws {
        let form = try #require(QuestionForm(card: try Self.card("agy-44-ask-question-multi-120x40", Self.agyRequest)))
        var draft = QuestionFormDraft(form: form)
        draft.choose(1)
        #expect(draft.page == 1)
        draft.skip()
        #expect(draft.page == 1)
        #expect(draft.isSkipped)
        #expect(draft.answers == [.option(1), .skipped])

        var first = QuestionFormDraft(form: form)
        first.skip()
        #expect(first.page == 1)
        #expect(first.answers == nil)
        first.go(to: 0)
        first.type("Green")
        #expect(first.answer(at: 0) == .text("Green"))
        first.type("")
        first.choose(0)
        #expect(!first.skipped.contains(0))
        #expect(first.page == 1)
        first.choose(1)
        #expect(first.answers == [.option(0), .option(1)])
    }

    @Test func picksOutliveTheFoldedCardButNotItsDialog() async throws {
        let tui = FakeQuestionTUI(.codex, Self.codexQuestions)
        let store = try await Self.store(tui, request: Self.codexRequest)
        let form = QuestionForm(program: .codex, questions: try #require(Self.codexRequest.questions))
        var draft = QuestionFormDraft(form: form)
        draft.choose(0)
        store.keepFormDraft(draft, on: try Self.card("codex-04-x3-q1", Self.codexRequest))
        store.keepCheckedSelection([2])

        store.isCollapsed = true
        store.isCollapsed = false
        await store.refresh()

        #expect(store.formDraft(for: form) == draft)
        #expect(store.checkedSelection() == [2])

        await tui.send(["1"])
        await store.refresh()

        #expect(store.formDraft(for: form) == nil)
        #expect(store.checkedSelection() == nil)
    }

    @Test func pickingAnOptionKeepsTheTypedAnswerToGoBackTo() throws {
        let form = try #require(QuestionForm(card: try Self.card("claude-08-c4-auq-q1", Self.claudeRequest)))
        var draft = QuestionFormDraft(form: form)
        draft.go(to: 1)
        draft.type("Huge")
        #expect(draft.answer(at: 1) == .text("Huge"))
        #expect(draft.persistedText(at: 1) == "Huge")
        draft.choose(0)
        #expect(draft.text == "Huge")
        #expect(draft.isChosen(0))
        #expect(draft.answer(at: 1) == .option(0))
        #expect(draft.persistedText(at: 1) == "")
        draft.selectText()
        #expect(!draft.isChosen(0))
        #expect(draft.answer(at: 1) == .text("Huge"))
        #expect(draft.persistedText(at: 1) == "Huge")
        draft.type("")
        #expect(draft.answer(at: 1) == .option(0))
        #expect(draft.persistedText(at: 1) == "")
    }

    @Test func questionFormDraftSurvivesCardRebuildWithoutResurrectingOverriddenText() async throws {
        let unsent = UnsentTextStore(file: nil)
        let agentID = ConsoleAgent.ID(hostID: UUID(), paneID: "w1:p1")
        let tui = FakeQuestionTUI(.codex, Self.codexQuestions)
        let store = try await Self.store(tui, request: Self.codexRequest)
        store.unsentAnswers = unsent.text(of: agentID)
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card")
            return
        }
        let form = try #require(QuestionForm(card: card))
        func restoredDraft(from target: BlockedCardStore) -> QuestionFormDraft {
            let typed = form.questions.indices.map { target.typedAnswer(field: $0, on: card) }
            return target.formDraft(for: form) ?? QuestionFormDraft(form: form, checked: [], typed: typed)
        }

        var draft = restoredDraft(from: store)
        draft.type("Purple")
        store.keepFormDraft(draft, on: card)
        #expect(store.typedAnswer(field: 0, on: card) == "Purple")

        draft.choose(0)
        draft.go(to: 0)
        store.keepFormDraft(draft, on: card)
        #expect(store.typedAnswer(field: 0, on: card) == "")

        let rebuilt = restoredDraft(from: store)
        #expect(rebuilt.page == 0)
        #expect(rebuilt.isChosen(0))
        #expect(!rebuilt.usesText(at: 0))
        #expect(rebuilt.text == "Purple")
        #expect(rebuilt.answer(at: 0) == .option(0))

        let relaunched = try await Self.store(tui, request: Self.codexRequest)
        relaunched.unsentAnswers = unsent.text(of: agentID)
        let afterRelaunch = restoredDraft(from: relaunched)
        #expect(afterRelaunch.answer(at: 0) == nil)
        #expect(afterRelaunch.text == "")

        var switchedBack = rebuilt
        switchedBack.selectText()
        store.keepFormDraft(switchedBack, on: card)
        #expect(store.typedAnswer(field: 0, on: card) == "Purple")

        let afterSelectTextRelaunch = restoredDraft(from: relaunched)
        #expect(afterSelectTextRelaunch.answer(at: 0) == .text("Purple"))
        #expect(afterSelectTextRelaunch.text == "Purple")

        await store.submit([.option(0), .option(0)])
        let afterSubmit = restoredDraft(from: store)
        #expect(afterSubmit.answer(at: 0) == nil)
        #expect(afterSubmit.text == "")
    }

    @Test func multiSelectDraftKeepsPersistedTextWithCheckedOptions() async throws {
        let unsent = UnsentTextStore(file: nil)
        let agentID = ConsoleAgent.ID(hostID: UUID(), paneID: "w1:p2")
        let tui = FakeQuestionTUI(.claude, Self.claudeQuestions)
        let store = try await Self.store(tui, request: Self.claudeRequest)
        store.unsentAnswers = unsent.text(of: agentID)
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card")
            return
        }
        let form = try #require(QuestionForm(card: card))
        func restoredDraft(from target: BlockedCardStore) -> QuestionFormDraft {
            let typed = form.questions.indices.map { target.typedAnswer(field: $0, on: card) }
            return target.formDraft(for: form) ?? QuestionFormDraft(form: form, checked: [], typed: typed)
        }

        var draft = restoredDraft(from: store)
        draft.type("Teal")
        draft.toggle(0)
        store.keepFormDraft(draft, on: card)
        #expect(draft.persistedText(at: 0) == "Teal")
        #expect(store.typedAnswer(field: 0, on: card) == "Teal")

        let rebuilt = restoredDraft(from: store)
        #expect(rebuilt.isChecked(0))
        #expect(rebuilt.text == "Teal")
        #expect(rebuilt.answer(at: 0) == .options([0], text: "Teal"))
    }

    @Test func theReviewMustListTheAnswersGiven() throws {
        let form = try #require(QuestionForm(card: try Self.card("claude-08-c4-auq-q1", Self.claudeRequest)))
        let review = try Self.dialog("claude-14-c4-review")
        #expect(form.reviewDifference(review, from: [.options([0, 2]), .text("Medium")]) == nil)
        #expect(form.reviewDifference(review, from: [.options([0]), .text("Medium")]) == .question(0))
        #expect(form.reviewDifference(review, from: [.options([0, 2]), .option(0)]) == .question(1))
        #expect(
            form.reviewDifference(try Self.dialog("claude-11-c4-q2"), from: [.options([0, 2]), .text("Medium")]) == .page)
    }

    @Test func aWrappedReviewWithQuotedLabelsListsTheAnswersGiven() throws {
        let long = try #require(QuestionForm(card: try Self.card("claude-44-c13-phone-long-q1", Self.longRequest)))
        let wrapped = try Self.dialog("claude-45-c13-phone-long-review-wrapped")
        #expect(long.reviewDifference(wrapped, from: [.option(0), .option(0), .option(0)]) == nil)
        #expect(long.reviewDifference(wrapped, from: [.option(0), .option(1), .option(0)]) == .question(1))

        let mixed = try #require(QuestionForm(card: try Self.card("claude-46-c13-phone-mixed-q1", Self.mixedRequest)))
        let quoted = try Self.dialog("claude-47-c13-phone-mixed-review-quoted")
        let name = QuestionFormAnswer.text("Paper Trail, for drafts (working title)")
        #expect(mixed.reviewDifference(quoted, from: [.option(1), .options([0, 1, 2]), name]) == nil)
        #expect(mixed.reviewDifference(quoted, from: [.option(1), .options([0, 1]), name]) == .question(1))
        #expect(mixed.reviewDifference(quoted, from: [.option(1), .options([0, 1, 2]), .option(1)]) == .question(2))
    }

    // MARK: The drawn program

    @Test func theDrawnProgramReadsLikeTheCaptures() async throws {
        for (stem, program, questions) in [
            ("claude-08-c4-auq-q1", ChatProgram.claude, Self.claudeQuestions),
            ("codex-04-x3-q1", .codex, Self.codexQuestions),
        ] {
            let screen = await FakeQuestionTUI(program, questions).read()
            let drawn = try #require(BlockedDialogParser.parse(screen, program: program).dialog)
            let captured = try Self.dialog(stem)
            #expect(drawn.kind == captured.kind)
            #expect(drawn.title == captured.title)
            #expect(drawn.progress == captured.progress)
            #expect(drawn.subject.questionHeaders == captured.subject.questionHeaders)
            #expect(drawn.options.map(\.label) == captured.options.map(\.label))
            #expect(drawn.options.map(\.role) == captured.options.map(\.role))
            #expect(drawn.options.map(\.number) == captured.options.map(\.number))
            #expect(drawn.focus == captured.focus)
        }
    }

    @Test func aLongAnswerWrappedOnTheReviewReadsWhole() async throws {
        let answer = "Something between the two, about the size of a paperback"
        let tui = FakeQuestionTUI(.claude, Self.claudeQuestions, reviewWidth: 30)
        for keys in [["1"], ["down"], ["down"], ["down"], ["down"], ["enter"], ["3"]] { await tui.send(keys) }
        await tui.paste(answer)
        await tui.send(["enter"])

        let screen = await tui.read()
        let review = try #require(ClaudeDialogParser.parse(screen).dialog)
        #expect(review.kind == .claudeQuestionReview)
        #expect(review.subject.reviewAnswers.map(\.answer) == ["Red", answer])
    }

    @Test func aWaitingHookTakesClaudesAnswersWithoutKeys() async throws {
        let tui = FakeQuestionTUI(.claude, Self.claudeQuestions)
        let hook = FakeClaudeHook(outcome: .delivered)
        let store = try await Self.store(tui, request: Self.claudeRequest, hook: hook)

        await store.submit([.options([0, 2]), .text("Medium\nplease")])

        #expect(await hook.choices == [.answers(["Red, Blue", "Medium\nplease"])])
        #expect(await tui.keys.isEmpty)
        #expect(store.content == .none)
    }

    @Test(arguments: [nil, ClaudeAnswer.Outcome.absent])
    func claudeGetsKeysWithoutAWaitingHook(_ outcome: ClaudeAnswer.Outcome?) async throws {
        let tui = FakeQuestionTUI(.claude, Self.claudeQuestions)
        let store = try await Self.store(tui, request: Self.claudeRequest, hook: FakeClaudeHook(outcome: outcome))

        await store.submit([.options([0, 2]), .text("Medium")])

        #expect(await !tui.keys.isEmpty)
    }

    @Test(arguments: [ClaudeAnswer.Outcome.delivered, ClaudeAnswer.Outcome.unknown])
    func claudeHookDeclineWithNoteDoesNotRecoverNoteIntoComposer(_ outcome: ClaudeAnswer.Outcome) async throws {
        let screen = try ScreenFixture.screen("claude-03-bash-touch-permission")
        let request = ChatPendingRequest(
            entryID: ChatEntryID("tool:bash"), callID: "toolu_bash", kind: .command, toolName: "Bash",
            summary: "touch heeler-probe.txt")
        let hook = FakeClaudeHook(outcome: outcome)
        let box = ScreenBox(screen: screen)
        var io = BlockedScreenIO(
            readScreen: { await box.read() },
            sendKeys: { _ in },
            paste: { _ in })
        io.prepareClaudeAnswer = { choice, _ in await hook.prepare(choice) }
        let store = BlockedCardStore(program: .claude, io: io, clock: ManualClock().clock)
        let unsent = UnsentTextStore()
        var recovered: [String] = []
        store.unsentAnswers = unsent.text(of: ConsoleAgent.ID(hostID: UUID(), paneID: "pane-1"))
        store.onRecoverUnsentAnswer = { recovered.append($0) }
        store.update(transcript: ChatTranscript(entries: [], pendingRequests: [request]))
        store.update(activity: .blocked)
        await store.refresh()

        guard case .card(let card) = store.content,
              let decline = card.dialog.options.first(where: { $0.role == .decline })
        else {
            Issue.record("Expected Claude Bash permission card with decline option, got \(store.content)")
            return
        }

        store.keepTypedAnswer("Use marker c instead", field: 0, on: card)
        await box.closeAfterRead()
        await store.perform(.amend(ordinal: decline.ordinal, note: "Use marker c instead"), shownCard: card)
        store.update(activity: .idle)
        await store.refresh()

        #expect(await hook.choices == [.denyWithNote("Use marker c instead")])
        #expect(recovered.isEmpty)
    }

    @Test func ompFormDataIsKeyedByControlName() throws {
        let request = ChatPendingRequest(
            entryID: ChatEntryID("omp:ask"), callID: "call_1", kind: .question, toolName: "ask", summary: "Size?",
            questions: [
                ChatQuestion(
                    id: "size", text: "Size?", options: [ChatQuestion.Option(label: "Large", value: "l")],
                    fieldKind: .radio),
                ChatQuestion(
                    id: "color", text: "Color?",
                    options: [ChatQuestion.Option(label: "Red", value: "r"), ChatQuestion.Option(label: "Blue", value: "b")],
                    isMultiSelect: true, fieldKind: .checkbox),
                ChatQuestion(id: "note", text: "Note?", fieldKind: .text),
            ])

        let payload = try #require(
            PiQuestionAnswer.formPayload(for: request, [.option(0), .options([0], text: "teal"), .text("hi")]))

        #expect(String(decoding: payload, as: UTF8.self) == #"{"data":{"color":["r","teal"],"note":"hi","size":"l"}}"#)
        #expect(PiQuestionAnswer.formPayload(for: request, [.skipped, .options([0]), .text("hi")]) == nil)
    }

    @Test func ompOptionalFieldsAllowBlankAndRequiredFieldsBlock() throws {
        let html = """
            <form>
              <fieldset><legend>Size</legend><select name="size"><option value="s">Small</option><option value="l">Large</option></select></fieldset>
              <fieldset><legend>Colors</legend><label><input type="checkbox" name="colors" value="r"> Red</label><label><input type="checkbox" name="colors" value="b"> Blue</label></fieldset>
              <fieldset><legend>Notes</legend><textarea name="notes"></textarea></fieldset>
            </form>
            """
        let request = try Self.ompRequestFromHTML(html)
        let form = QuestionForm(program: .omp, questions: request.questions, takesData: true)
        var draft = QuestionFormDraft(form: form)
        draft.choose(0)
        let answers = try #require(draft.answers)
        #expect(answers == [.option(0), .options([]), .text("")])
        let payload = try #require(PiQuestionAnswer.formPayload(for: request, answers))
        #expect(String(decoding: payload, as: UTF8.self) == #"{"data":{"colors":[],"notes":"","size":"s"}}"#)

        let requiredHTML = """
            <form>
              <fieldset><legend>Colors</legend><label><input type="checkbox" name="colors" value="r" required> Red</label><label><input type="checkbox" name="colors" value="b"> Blue</label></fieldset>
              <fieldset><legend>Notes</legend><textarea name="notes" required></textarea></fieldset>
            </form>
            """
        let requiredRequest = try Self.ompRequestFromHTML(requiredHTML)
        let requiredForm = QuestionForm(program: .omp, questions: requiredRequest.questions, takesData: true)
        let requiredDraft = QuestionFormDraft(form: requiredForm)
        #expect(requiredDraft.answer(at: 0) == nil)
        #expect(requiredDraft.answer(at: 1) == nil)
        #expect(requiredDraft.answers == nil)
        #expect(PiQuestionAnswer.formPayload(for: requiredRequest, [.options([]), .text("")]) == nil)
    }

    @Test func ompSelectMultipleAndSingleOptionGroupsDisallowFreeText() throws {
        let html = """
            <form>
              <label for="tags">Tags</label>
              <select id="tags" name="tags" multiple>
                <option value="api">API</option>
                <option value="cli">CLI</option>
              </select>
              <label><input type="checkbox" name="agree" value="yes"> Agree</label>
              <label><input type="radio" name="only" value="one"> Only</label>
              <textarea name="note"></textarea>
            </form>
            """
        let request = try Self.ompRequestFromHTML(html)
        let form = QuestionForm(program: .omp, questions: request.questions, takesData: true)
        #expect(!form.allowsFreeText(for: request.questions[0]))
        #expect(!form.allowsFreeText(for: request.questions[1]))
        #expect(!form.allowsFreeText(for: request.questions[2]))
        #expect(form.allowsFreeText(for: request.questions[3]))

        #expect(
            PiQuestionAnswer.formPayload(
                for: request, [.options([0], text: "made-up"), .options([]), .option(0), .text("x")]) == nil)
        #expect(
            PiQuestionAnswer.formPayload(
                for: request, [.options([0]), .options([], text: "extra"), .option(0), .text("x")]) == nil)
        #expect(
            PiQuestionAnswer.formPayload(
                for: request, [.options([0]), .options([]), .text("extra"), .text("x")]) == nil)
        let valid = try #require(
            PiQuestionAnswer.formPayload(for: request, [.options([0]), .options([]), .option(0), .text("x")]))
        #expect(String(decoding: valid, as: UTF8.self) == #"{"data":{"note":"x","only":"one","tags":["api"]}}"#)
    }

    @Test func ompNumberFieldsSerializeAsNumbersAndEnforceBounds() throws {
        let html = """
            <form>
              <label>TTL <input type="number" name="ttl_days" min="1" max="90" required></label>
              <label>Ratio <input type="number" name="ratio"></label>
            </form>
            """
        let request = try Self.ompRequestFromHTML(html)
        let form = QuestionForm(program: .omp, questions: request.questions, takesData: true)
        var draft = QuestionFormDraft(form: form)

        draft.type("abc")
        #expect(draft.validationError(at: 0) != nil)
        #expect(draft.answer(at: 0) == nil)
        #expect(PiQuestionAnswer.formPayload(for: request, [.text("abc"), .text("")]) == nil)

        draft.type("0")
        #expect(draft.validationError(at: 0) != nil)
        #expect(draft.answer(at: 0) == nil)
        #expect(PiQuestionAnswer.formPayload(for: request, [.text("0"), .text("")]) == nil)

        draft.type("91")
        #expect(draft.validationError(at: 0) != nil)
        #expect(PiQuestionAnswer.formPayload(for: request, [.text("91"), .text("")]) == nil)

        draft.type("30")
        #expect(draft.validationError(at: 0) == nil)
        let answers = try #require(draft.answers)
        let payload = try #require(PiQuestionAnswer.formPayload(for: request, answers))
        #expect(String(decoding: payload, as: UTF8.self) == #"{"data":{"ttl_days":30}}"#)

        let withDecimal = try #require(PiQuestionAnswer.formPayload(for: request, [.text("30"), .text("1.5")]))
        #expect(String(decoding: withDecimal, as: UTF8.self) == #"{"data":{"ratio":1.5,"ttl_days":30}}"#)
    }

    @Test func ompLoneCheckboxSubmitsScalarOrOmitsWhenUnchecked() throws {
        let html = """
            <form>
              <label><input type="checkbox" name="agree"> I agree</label>
              <textarea name="note"></textarea>
            </form>
            """
        let request = try Self.ompRequestFromHTML(html)
        let checked = try #require(PiQuestionAnswer.formPayload(for: request, [.options([0]), .text("ok")]))
        #expect(String(decoding: checked, as: UTF8.self) == #"{"data":{"agree":"on","note":"ok"}}"#)

        let unchecked = try #require(PiQuestionAnswer.formPayload(for: request, [.options([]), .text("ok")]))
        #expect(String(decoding: unchecked, as: UTF8.self) == #"{"data":{"note":"ok"}}"#)
    }

    private static func ompRequestFromHTML(_ html: String) throws -> ChatPendingRequest {
        let callJSON = try JSONSerialization.data(
            withJSONObject: [
                "type": "message", "id": "a", "parentId": NSNull(),
                "message": [
                    "role": "assistant",
                    "content": [["type": "toolCall", "id": "call_1", "name": "ask", "arguments": ["html": html]]],
                    "stopReason": "toolUse",
                ],
            ])
        let header = #"{"type":"session","version":3,"id":"s1","timestamp":"2026-10-15T00:00:00.000Z","cwd":"/tmp"}"#
        let raw = Data(([header, String(decoding: callJSON, as: UTF8.self)].joined(separator: "\n") + "\n").utf8)
        var reducer = PiTranscriptReducer(program: .omp)
        reducer.append(JSONLLineFramer.lines(in: raw))
        return try #require(reducer.transcript(.init(activity: .blocked)).pendingRequests.first)
    }

    // MARK: Driving

    @Test func claudeGetsEveryPageAnsweredThenItsReviewSubmitted() async throws {
        let tui = FakeQuestionTUI(.claude, Self.claudeQuestions)
        let store = try await Self.store(tui, request: Self.claudeRequest)

        await store.submit([.options([0, 2]), .text("Medium")])

        let colors = [["1"], ["3"], ["down"], ["down"], ["down"], ["down"], ["enter"]]
        #expect(await tui.keys == colors + [["3"], ["enter"], ["1"]])
        #expect(await tui.pastes == ["Medium"])
        #expect(await tui.answers == ["Red, Blue", "Medium"])
        #expect(await tui.state == .submitted)
        #expect(store.progress == .ready)
        #expect(store.notice == nil)
        #expect(store.content == .none)
    }

    @Test func codexSubmitsEveryAnswerWithTheLast() async throws {
        let tui = FakeQuestionTUI(.codex, Self.codexQuestions)
        let store = try await Self.store(tui, request: Self.codexRequest)

        await store.submit([.option(1), .text("Medium please")])

        #expect(await tui.keys == [["2"], ["down"], ["down"], ["tab"], ["enter"]])
        #expect(await tui.pastes == ["Medium please"])
        #expect(await tui.answers == ["Green", "None of the above: Medium please"])
        #expect(await tui.state == .submitted)
        #expect(store.progress == .ready)
        #expect(store.notice == nil)
    }

    @Test func aPageAskingSomethingElseStopsBeforeItsKeys() async throws {
        let tui = FakeQuestionTUI(.claude, Self.claudeQuestions)
        await tui.draw(question: 1, as: "Which shape?")
        let store = try await Self.store(tui, request: Self.claudeRequest)

        await store.submit([.options([0, 2]), .option(0)])

        #expect(await tui.keys == [["1"], ["3"], ["down"], ["down"], ["down"], ["down"], ["enter"]])
        #expect(await tui.state == .asking)
        guard case .generic(let excerpt) = store.content else {
            Issue.record("Expected the generic card, got \(store.content)")
            return
        }
        #expect(excerpt.numbered[1] == "Small")
        #expect(store.notice == "Question 2 on screen isn't the one the card showed. Finish here or in the terminal.")
        #expect(store.progress == .ready)
    }

    @Test func aKeyTheProgramIgnoresStopsTheAnswersThere() async throws {
        let tui = FakeQuestionTUI(.claude, Self.claudeQuestions)
        await tui.ignore("enter")
        let store = try await Self.store(tui, request: Self.claudeRequest)

        await store.submit([.options([0]), .option(1)])

        #expect(await tui.keys == [["1"], ["down"], ["down"], ["down"], ["down"], ["enter"]])
        guard case .generic = store.content else {
            Issue.record("Expected the generic card, got \(store.content)")
            return
        }
        #expect(store.notice?.hasPrefix("Heeler stopped at question 1:") == true)
    }

    /// The keys took, so the notice names the next page, not the answered
    /// one.
    @Test func aTurnedPageHeelerCantReadStopsTheAnswersAfterTheLastThatTook() async throws {
        let colors = [["1"], ["3"], ["down"], ["down"], ["down"], ["down"], ["enter"]]
        let tui = FakeQuestionTUI(.claude, Self.claudeQuestions)
        await tui.drawUnreadable(page: 1)
        let store = try await Self.store(tui, request: Self.claudeRequest)

        await store.submit([.options([0, 2]), .option(0)])

        #expect(await tui.keys == colors)
        #expect(await tui.answers == ["Red, Blue", nil])
        #expect(
            store.notice == "Heeler answered question 1 and can't read question 2. Finish here or in the terminal.")
        #expect(store.progress == .ready)

        let review = FakeQuestionTUI(.claude, Self.claudeQuestions)
        await review.drawUnreadable(page: 2)
        let reviewStore = try await Self.store(review, request: Self.claudeRequest)

        await reviewStore.submit([.options([0, 2]), .option(0)])

        #expect(await review.keys == colors + [["1"]])
        #expect(
            reviewStore.notice
                == "Heeler answered question 2 and can't read Claude's review. Finish here or in the terminal.")
    }

    @Test func aReviewListingOtherAnswersIsNeverSubmitted() async throws {
        let tui = FakeQuestionTUI(.claude, Self.claudeQuestions)
        await tui.review(question: 1, as: "Large")
        let store = try await Self.store(tui, request: Self.claudeRequest)

        await store.submit([.options([0, 2]), .option(0)])

        #expect(await tui.keys.last == ["1"])
        #expect(await tui.keys.count == 8)
        #expect(await tui.state == .asking)
        guard case .generic(let excerpt) = store.content else {
            Issue.record("Expected the generic card, got \(store.content)")
            return
        }
        #expect(excerpt.numbered == [1: "Submit answers", 2: "Cancel"])
        #expect(
            store.notice
                == "Claude's review doesn't match the card at question 2, so Heeler didn't submit the answers. Check them here or in the terminal.")
    }

    @Test func textTheDialogWontTakeSendsNothing() async throws {
        let tui = FakeQuestionTUI(.claude, Self.claudeQuestions)
        let store = try await Self.store(tui, request: Self.claudeRequest)

        await store.submit([.options([0]), .text("Medium\nplease")])

        #expect(await tui.keys.isEmpty)
        #expect(store.notice == DialogPlanError.multilineText.message)
        #expect(store.progress == .ready)
    }

    @Test func submittingAClosedFormSaysNothingWasSent() async throws {
        let tui = FakeQuestionTUI(.claude, Self.claudeQuestions)
        let store = try await Self.store(tui, request: Self.claudeRequest)

        await tui.send(["esc"])
        await store.submit([.options([0]), .option(1)])

        #expect(await tui.keys == [["esc"]])
        #expect(await tui.pastes.isEmpty)
        #expect(store.notice == BlockedCardStore.changedMessage)
        #expect(store.closedPromptNotice == BlockedCardStore.closedMessage)

        store.update(activity: .idle)
        await store.refresh()

        #expect(store.closedPromptNotice == BlockedCardStore.closedMessage)
    }

    @Test func submittingAChangedFormLeavesClosedNoticeClear() async throws {
        let tui = FakeQuestionTUI(.claude, Self.claudeQuestions)
        let store = try await Self.store(tui, request: Self.claudeRequest)

        await tui.draw(question: 0, as: "Which shape?")
        await store.submit([.options([0]), .option(1)])

        #expect(await tui.keys.isEmpty)
        #expect(store.notice == BlockedCardStore.changedMessage)
        #expect(store.closedPromptNotice == nil)
    }

    // MARK: Helpers

    static let claudeQuestions = [
        FakeQuestionTUI.Question(
            header: "Colors", text: "Which colors?", options: ["Red", "Green", "Blue"], isMultiSelect: true),
        FakeQuestionTUI.Question(header: "Size", text: "Which size?", options: ["Small", "Large"]),
    ]

    static let codexQuestions = [
        FakeQuestionTUI.Question(header: "Color", text: "Pick a color", options: ["Red", "Green"]),
        FakeQuestionTUI.Question(header: "Size", text: "Pick a size", options: ["Small", "Large"]),
    ]

    static let claudeRequest = ChatPendingRequest(
        entryID: ChatEntryID("tool:toolu_q"), callID: "toolu_q", kind: .question, toolName: "AskUserQuestion",
        summary: "Which colors?\nWhich size?",
        questions: claudeQuestions.map {
            ChatQuestion(
                header: $0.header, text: $0.text, options: $0.options.map { ChatQuestion.Option(label: $0) },
                isMultiSelect: $0.isMultiSelect)
        })

    private static let longRequest = ChatPendingRequest(
        entryID: ChatEntryID("tool:toolu_long"), callID: "toolu_long", kind: .question, toolName: "AskUserQuestion",
        summary: "Storage, conflicts and retries",
        questions: [
            ChatQuestion(
                header: "Storage",
                text:
                    "Which storage approach should the sync service use for offline drafts, given that the app must keep working on flaky networks and older devices?",
                options: [
                    "SQLite with a write-ahead log, synced in batches (Recommended)",
                    "Plain JSON files per draft, uploaded one by one",
                    "Core Data with CloudKit mirroring, if the account allows it",
                ].map { ChatQuestion.Option(label: $0) }),
            ChatQuestion(
                header: "Conflicts",
                text:
                    "How should conflicts be resolved when the same draft was edited on two devices before either of them reconnected to the server?",
                options: [
                    "Last writer wins, keeping the older copy in history (Recommended)",
                    "Ask the user to pick a version, showing both side by side",
                    "Merge line by line, falling back to asking on overlap",
                ].map { ChatQuestion.Option(label: $0) }),
            ChatQuestion(
                header: "Retries",
                text:
                    "When should the app retry uploads that failed, and how long should it keep trying before it gives up and tells the user about the failure?",
                options: [
                    "Exponential backoff up to an hour, then notify (Recommended)",
                    "Retry on every launch and network change, never give up",
                    "Retry three times within a minute, then show an error",
                ].map { ChatQuestion.Option(label: $0) }),
        ])

    private static let mixedRequest = ChatPendingRequest(
        entryID: ChatEntryID("tool:toolu_mixed"), callID: "toolu_mixed", kind: .question, toolName: "AskUserQuestion",
        summary: "Size, platforms and name",
        questions: [
            ChatQuestion(header: "Size", text: "Which size?", options: ["Small", "Large"].map { ChatQuestion.Option(label: $0) }),
            ChatQuestion(
                header: "Platforms",
                text:
                    "Which platforms should the first release support, given that the team has only two engineers and a fixed launch date in the spring?",
                options: [
                    "iPhone and iPad, sharing one universal build (Recommended)",
                    "Mac, through Catalyst, if it costs under a week",
                    #"Apple Watch "lite" for notifications"#,
                ].map { ChatQuestion.Option(label: $0) },
                isMultiSelect: true),
            ChatQuestion(
                header: "Name", text: "What should the app be called on the store?",
                options: ["Drafts Sync", "Paper Trail"].map { ChatQuestion.Option(label: $0) }),
        ])

    static let codexRequest = ChatPendingRequest(
        entryID: ChatEntryID("call_q"), callID: "call_q", kind: .question, toolName: "request_user_input",
        summary: "Pick a color\nPick a size",
        questions: codexQuestions.map {
            ChatQuestion(header: $0.header, text: $0.text, options: $0.options.map { ChatQuestion.Option(label: $0) })
        })

    private static func dialog(_ stem: String) throws -> BlockedDialog {
        let result = BlockedDialogParser.parse(try ScreenFixture.screen(stem), program: ScreenFixture.program(stem))
        return try #require(result.dialog, "\(stem) parsed as \(result)")
    }

    private static let agyRequest = ChatPendingRequest(
        entryID: ChatEntryID("agy:9:tool:0"), callID: "agy:9:tool:0", kind: .question, toolName: "ask_question",
        summary: "What is your favorite color?",
        questions: [
            ChatQuestion(text: "What is your favorite color?", options: ["Red", "Blue"].map { .init(label: $0) }),
            ChatQuestion(text: "What is your favorite season?", options: ["Summer", "Winter"].map { .init(label: $0) }),
        ])

    /// The two questions agy-163 to agy-168 ask.
    private static let fruitsAndSizeRequest = ChatPendingRequest(
        entryID: ChatEntryID("agy:9:tool:0"), callID: "agy:9:tool:0", kind: .question, toolName: "ask_question",
        summary: "Which fruits do you like?",
        questions: [
            ChatQuestion(
                text: "Which fruits do you like?", options: ["apple", "banana", "cherry"], isMultiSelect: true),
            ChatQuestion(text: "Which size?", options: ["small", "large"]),
        ])

    private static func card(_ stem: String, _ request: ChatPendingRequest) throws -> BlockedCard {
        BlockedCard(dialog: try dialog(stem), request: request)
    }

    /// A store showing the drawn program's first page as a form.
    private static func store(
        _ tui: FakeQuestionTUI, request: ChatPendingRequest, hook: FakeClaudeHook? = nil
    ) async throws -> BlockedCardStore {
        var io = BlockedScreenIO(
            readScreen: {
                if let hook, await hook.answered { return ANSIScreen(rows: []) }
                return await tui.read()
            },
            sendKeys: { await tui.send($0) },
            paste: { await tui.paste($0) })
        if let hook {
            io.prepareClaudeAnswer = { choice, _ in await hook.prepare(choice) }
        }
        let store = BlockedCardStore(program: await tui.program, io: io, clock: ManualClock().clock)
        store.update(transcript: ChatTranscript(entries: [], pendingRequests: [request]))
        store.update(activity: .blocked)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return store
        }
        _ = try #require(QuestionForm(card: card))
        return store
    }

    private static let ompRequest = ChatPendingRequest(
        entryID: ChatEntryID("omp:ask"), callID: "omp:ask", kind: .question, toolName: "ask",
        summary: "Pick a fruit",
        questions: [
            ChatQuestion(text: "Pick a fruit", options: ["apple", "pear"].map { .init(label: $0) }, fieldKind: .radio),
            ChatQuestion(text: "Pick a size", options: ["small", "large"].map { .init(label: $0) }, fieldKind: .radio),
        ])

    @Test func aWaitingExtensionGivesEveryOmpFieldKindAFormOnAnyPage() throws {
        var request = Self.ompRequest
        request.questions = [
            ChatQuestion(id: "size", text: "Pick a size", options: ["small", "large"], fieldKind: .select),
            ChatQuestion(id: "note", text: "Note?", fieldKind: .text),
        ]
        var card = try Self.card("omp-39-html-form-multiq-b-q2", request)
        #expect(QuestionForm(card: card) == nil)
        card.takesData = true
        #expect(QuestionForm(card: card)?.questions.count == 2)
    }

    @Test(arguments: [PiQuestionAnswer.Outcome.delivered, .absent])
    func aWaitingExtensionTakesTheWholeFormAsDataWithoutKeys(_ outcome: PiQuestionAnswer.Outcome) async throws {
        var request = Self.ompRequest
        request.questions = [
            ChatQuestion(id: "size", text: "Pick a size", options: [.init(label: "small", value: "s")], fieldKind: .select),
            ChatQuestion(id: "note", text: "Note?", fieldKind: .text),
        ]
        let screen = try ScreenFixture.screen("omp-39-html-form-multiq-b-q2")
        let sent = FakeOMPForm(outcome: outcome)
        var io = BlockedScreenIO(
            readScreen: { await sent.delivered == nil ? screen : ANSIScreen(rows: []) },
            sendKeys: { await sent.press($0) },
            paste: { _ in })
        io.piQuestionWaiting = { _ in true }
        io.answerPiQuestion = { _, payload in await sent.deliver(payload) }
        let store = BlockedCardStore(program: .omp, io: io, clock: ManualClock().clock)
        store.update(transcript: ChatTranscript(entries: [], pendingRequests: [request]))
        store.update(activity: .blocked)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        #expect(card.takesData)

        await store.submit([.option(0), .text("hi")], shownCard: card)

        #expect(await sent.keys.isEmpty)
        if outcome == .delivered {
            #expect(await sent.delivered == #"{"data":{"note":"hi","size":"s"}}"#)
        } else {
            #expect(store.notice?.contains("terminal") == true)
        }
    }

    @Test func ompFormStartsOnTheFirstFieldOfAChoiceOnlyForm() throws {
        let form = try #require(QuestionForm(card: try Self.card("omp-39-html-form-multiq-a-q1", Self.ompRequest)))
        #expect(form.sendsAllKeysAtOnce)
        #expect(form.writesInWithSelection)
        #expect(QuestionForm(card: try Self.card("omp-39-html-form-multiq-b-q2", Self.ompRequest)) == nil)
        var other = Self.ompRequest
        other.questions[0].options = ["apple", "plum"]
        #expect(QuestionForm(card: try Self.card("omp-39-html-form-multiq-a-q1", other)) == nil)
    }

    @Test func ompCheckboxPagesPasteAWrittenAnswerIntoTheOtherRow() throws {
        var checks = Self.ompRequest
        checks.questions[0].isMultiSelect = true
        checks.questions[0].fieldKind = .checkbox
        let form = QuestionForm(program: .omp, questions: checks.questions)
        #expect(
            form.batchSteps(for: [.options([0], text: "kiwi"), .option(1)])
                == [.keys(["space", "down", "down"]), .paste("kiwi"), .keys(["enter", "down", "enter"])])
        #expect(
            form.batchSteps(for: [.options([], text: "kiwi"), .option(0)])
                == [.keys(["down", "down"]), .paste("kiwi"), .keys(["enter", "enter"])])
        #expect(form.batchSteps(for: [.options([]), .option(0)]) == nil)
    }

    @Test func ompReviewShowsWrittenAnswersBesideTheChecks() throws {
        let colors = ChatQuestion(
            text: "Which colors?", options: ["Red", "Blue"].map { .init(label: $0) }, isMultiSelect: true,
            fieldKind: .checkbox)
        let sizes = ChatQuestion(
            text: "Which sizes?", options: ["Small", "Large"].map { .init(label: $0) }, isMultiSelect: true,
            fieldKind: .checkbox)
        let form = QuestionForm(program: .omp, questions: [colors, sizes])
        let review = try Self.dialog("omp-59-html-form-multiq-review-others")
        #expect(
            form.reviewDifference(
                review, from: [.options([0], text: "Mango, kiwi"), .options([1], text: "medium")]) == nil)
        #expect(
            form.reviewDifference(review, from: [.options([0], text: "Mango"), .options([1], text: "medium")])
                == .question(0))
        #expect(
            form.reviewDifference(review, from: [.options([0]), .options([1], text: "medium")]) == .question(0))
    }

    @Test func ompKeysAnswerEveryFieldInOneBatch() throws {
        let form = try #require(QuestionForm(card: try Self.card("omp-39-html-form-multiq-a-q1", Self.ompRequest)))
        #expect(form.batchSteps(for: [.option(1), .option(0)]) == [.keys(["down", "enter", "enter"])])
        var checks = Self.ompRequest
        checks.questions[1].isMultiSelect = true
        checks.questions[1].fieldKind = .checkbox
        checks.questions[1].options = ["red", "blue", "green"].map { .init(label: $0) }
        let multi = try #require(QuestionForm(card: try Self.card("omp-39-html-form-multiq-a-q1", checks)))
        #expect(
            multi.batchSteps(for: [.option(1), .options([2, 0])])
                == [.keys(["down", "enter", "space", "down", "down", "space", "enter"])])
        #expect(form.batchSteps(for: [.skipped, .option(0)]) == nil)
        #expect(multi.batchSteps(for: [.option(0), .options([])]) == nil)
        #expect(form.batchSteps(for: [.option(0)]) == nil)
    }

    @Test func ompTypedOtherAnswerGoesDownPastTheOptionsPastesThenEnters() throws {
        let form = try #require(QuestionForm(card: try Self.card("omp-39-html-form-multiq-a-q1", Self.ompRequest)))
        #expect(
            form.batchSteps(for: [.text("my own"), .option(1)])
                == [.keys(["down", "down"]), .paste("my own"), .keys(["enter", "down", "enter"])])
        #expect(
            form.batchSteps(for: [.option(0), .text("later")])
                == [.keys(["enter", "down", "down"]), .paste("later"), .keys(["enter"])])
        var checks = Self.ompRequest
        checks.questions[1].isMultiSelect = true
        checks.questions[1].fieldKind = .checkbox
        let multi = try #require(QuestionForm(card: try Self.card("omp-39-html-form-multiq-a-q1", checks)))
        #expect(multi.batchSteps(for: [.option(0), .text("x")]) == nil)
    }

    @Test func ompReviewReadsATypedOtherAnswerEvenWhenOhMyPiCutsItShort() throws {
        let form = try #require(QuestionForm(card: try Self.card("omp-39-html-form-multiq-a-q1", Self.ompRequest)))
        let typed = QuestionFormAnswer.text("there seems to be no point")
        let question = form.questions[0]
        #expect(form.reviewMatches("Other: there seems to be no point", typed, for: question))
        #expect(form.reviewMatches("Other: there seems…", typed, for: question))
        #expect(!form.reviewMatches("Other: something else…", typed, for: question))
        #expect(!form.reviewMatches("Not answered", typed, for: question))
    }

    @Test func ompReviewIsCheckedAgainstTheAnswers() throws {
        let form = try #require(QuestionForm(card: try Self.card("omp-39-html-form-multiq-a-q1", Self.ompRequest)))
        let review = try Self.dialog("omp-39-html-form-multiq-c-submit")
        #expect(form.reviewDifference(review, from: [.option(1), .option(0)]) == nil)
        #expect(form.reviewDifference(review, from: [.option(0), .option(0)]) == .question(0))
        #expect(form.reviewDifference(review, from: [.option(1), .option(1)]) == .question(1))
    }

    @Test func ompReviewMatchesMultiSelectLabelsWithCommasAndQuotes() throws {
        var request = Self.ompRequest
        request.questions[1] = ChatQuestion(
            text: "Pick a size",
            options: ["a, bc", "d \"x\"", "a", "bc"].map { .init(label: $0) },
            isMultiSelect: true,
            fieldKind: .checkbox)
        let form = try #require(QuestionForm(card: try Self.card("omp-39-html-form-multiq-a-q1", request)))
        let pillScreen = Self.ompPillReview(
            q1Pills: [("apple", false), ("pear", true)],
            q2Pills: [("a, bc", true), ("d \"x\"", true), ("a", false), ("bc", false)])
        let pillReview = try #require(BlockedDialogParser.parse(pillScreen, program: .omp).dialog)
        #expect(form.reviewDifference(pillReview, from: [.option(1), .options([0, 1])]) == nil)
        #expect(form.reviewDifference(pillReview, from: [.option(1), .options([2, 3, 1])]) == .question(1))
        #expect(form.reviewMatches("a, bc, d \"x\"", .options([0, 1]), for: form.questions[1]))

        let ambiguousScreen = Self.ompPillReview(
            q1Pills: [("apple", false), ("pear", true)],
            q2Pills: [("a, bc", false), ("d \"x\"", false), ("a", true), ("bc", true)])
        let ambiguousReview = try #require(BlockedDialogParser.parse(ambiguousScreen, program: .omp).dialog)
        #expect(form.reviewDifference(ambiguousReview, from: [.option(1), .options([0])]) == .question(1))
        #expect(form.reviewDifference(ambiguousReview, from: [.option(1), .options([2, 3])]) == nil)
    }

    private static func ompPillReview(
        q1Pills: [(String, Bool)], q2Pills: [(String, Bool)]
    ) -> ANSIScreen {
        func pillLine(_ pills: [(String, Bool)]) -> String {
            var line = "│   "
            var width = 4
            for (index, (label, checked)) in pills.enumerated() {
                if index > 0 {
                    line += " "
                    width += 1
                }
                let text = checked ? " ✓ \(label) " : " \(label) "
                line += "\u{1B}[48;5;238m\(text)\u{1B}[0m"
                width += text.count
            }
            let pad = max(1, 74 - width - 1)
            return line + String(repeating: " ", count: pad) + "│"
        }
        return ScreenFixture.synthetic([
            "╭─ Ask · 2 of 2 answered ────────────────────────────────────────────────╮",
            "│ ✓ Pick a fruit                                                         │",
            pillLine(q1Pills),
            "│                                                                        │",
            "│ ✓ Pick a size                                                          │",
            pillLine(q2Pills),
            "│                                                                        │",
            "│ ❯ Submit                                                               │",
            "╰────────────────────────────────────────────────────────────────────────╯",
        ])
    }

    @Test func ompSubmitSendsOneBatchThenChecksTheReviewBeforeSubmit() async throws {
        let host = OmpFormHost()
        let store = BlockedCardStore(
            program: .omp,
            io: BlockedScreenIO(
                readScreen: { try await host.read() }, sendKeys: { await host.send($0) }, paste: { _ in }),
            clock: ManualClock().clock)
        store.update(transcript: ChatTranscript(entries: [], pendingRequests: [Self.ompRequest]))
        store.update(activity: .blocked)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card, got \(store.content)")
            return
        }
        _ = try #require(QuestionForm(card: card))
        await store.submit([.option(1), .option(0)], shownCard: card)
        #expect(await host.sent == [["down", "enter", "enter"], ["enter"]])
        #expect(store.notice == nil)
    }

    @Test func ompSubmitStopsAtAReviewThatDoesNotShowTheAnswers() async throws {
        let host = OmpFormHost()
        let store = BlockedCardStore(
            program: .omp,
            io: BlockedScreenIO(
                readScreen: { try await host.read() }, sendKeys: { await host.send($0) }, paste: { _ in }),
            clock: ManualClock().clock)
        store.update(transcript: ChatTranscript(entries: [], pendingRequests: [Self.ompRequest]))
        store.update(activity: .blocked)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card")
            return
        }
        await store.submit([.option(0), .option(1)], shownCard: card)
        #expect(await host.sent == [["enter", "down", "enter"]])
        let notice = try #require(store.notice)
        #expect(notice.contains("Oh My Pi"))
        #expect(!notice.contains("Claude"))
    }

    @Test func ompSubmitWithTypedOtherOnSecondQuestionPassesTypeWhileShowing() async throws {
        let review = Self.ompSyntheticReview(q1: "apple", q2: "Other: later")
        let host = OmpSteppingHost(review: review, advancesToSecondOnFirstSend: true)
        let store = BlockedCardStore(
            program: .omp,
            io: BlockedScreenIO(
                readScreen: { try await host.read() },
                sendKeys: { _ in },
                paste: { _ in },
                typeWhileShowing: { try await host.type($0, whileShowing: $1) }),
            clock: ManualClock().clock)
        store.update(transcript: ChatTranscript(entries: [], pendingRequests: [Self.ompRequest]))
        store.update(activity: .blocked)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card")
            return
        }
        await store.submit([.option(0), .text("later")], shownCard: card)
        #expect(store.notice == nil)
        #expect(await host.log == ["keys:enter", "keys:down,down", "paste:later", "keys:enter", "keys:enter"])
    }

    @Test func ompSubmitWithTypedOtherOnFirstQuestionPassesTypeWhileShowing() async throws {
        let review = Self.ompSyntheticReview(q1: "Other: my own", q2: "large")
        let host = OmpSteppingHost(review: review, advancesToSecondOnFirstSend: false)
        let store = BlockedCardStore(
            program: .omp,
            io: BlockedScreenIO(
                readScreen: { try await host.read() },
                sendKeys: { _ in },
                paste: { _ in },
                typeWhileShowing: { try await host.type($0, whileShowing: $1) }),
            clock: ManualClock().clock)
        store.update(transcript: ChatTranscript(entries: [], pendingRequests: [Self.ompRequest]))
        store.update(activity: .blocked)
        await store.refresh()
        guard case .card(let card) = store.content else {
            Issue.record("Expected a card")
            return
        }
        await store.submit([.text("my own"), .option(1)], shownCard: card)
        #expect(store.notice == nil)
        #expect(await host.log == ["keys:down,down", "paste:my own", "keys:enter,down,enter", "keys:enter"])
    }

    @Test func ompFormKeepsPerQuestionCardWhenFirstQuestionIsDirty() async throws {
        var checkboxRequest = Self.ompRequest
        checkboxRequest.questions[0].isMultiSelect = true
        checkboxRequest.questions[0].fieldKind = .checkbox
        let otherPlaceholder = "\u{1B}[2mtype your own\u{1B}[0m"
        let checkedScreen = ScreenFixture.synthetic([
            "╭─ Ask · 1 of 2 answered ──────────────────────────────╮",
            "│ Pick a fruit                                         │",
            "│ ❯ ☑ apple                                            │",
            "│   ☐ pear                                             │",
            "│   ☐ Other: \(otherPlaceholder)                             │",
            "│                                                      │",
            "│ ○ Pick a size                                        │",
            "│                                                      │",
            "│   Submit                                             │",
            "╰──────────────────────────────────────────────────────╯",
        ])
        let checkedDialog = try #require(BlockedDialogParser.parse(checkedScreen, program: .omp).dialog)
        #expect(QuestionForm(card: BlockedCard(dialog: checkedDialog, request: checkboxRequest)) == nil)

        let checkedHost = OmpSingleStepHost(
            first: checkedScreen, next: try ScreenFixture.screen("omp-39-html-form-multiq-b-q2"))
        let checkedStore = BlockedCardStore(
            program: .omp,
            io: BlockedScreenIO(
                readScreen: { await checkedHost.read() },
                sendKeys: { await checkedHost.send($0) },
                paste: { _ in }),
            clock: ManualClock().clock)
        checkedStore.update(transcript: ChatTranscript(entries: [], pendingRequests: [checkboxRequest]))
        checkedStore.update(activity: .blocked)
        await checkedStore.refresh()
        guard case .card(let checkedCard) = checkedStore.content else {
            Issue.record("Expected a card")
            return
        }
        #expect(QuestionForm(card: checkedCard) == nil)
        await checkedStore.perform(.submitSelection([1, 2]), shownCard: checkedCard)
        #expect(await checkedHost.sent == [["down"], ["space"], ["enter"]])
        #expect(checkedStore.notice == nil)

        let focusedSecondScreen = ScreenFixture.synthetic([
            "╭─ Ask · 0 of 2 answered ──────────────────────────────╮",
            "│ Pick a fruit                                         │",
            "│   ○ apple                                            │",
            "│ ❯ ○ pear                                             │",
            "│   ○ Other: \(otherPlaceholder)                             │",
            "│                                                      │",
            "│ ○ Pick a size                                        │",
            "│                                                      │",
            "│   Submit                                             │",
            "╰──────────────────────────────────────────────────────╯",
        ])
        let focusedSecondDialog = try #require(BlockedDialogParser.parse(focusedSecondScreen, program: .omp).dialog)
        #expect(QuestionForm(card: BlockedCard(dialog: focusedSecondDialog, request: Self.ompRequest)) == nil)

        let focusedHost = OmpSingleStepHost(
            first: focusedSecondScreen, next: try ScreenFixture.screen("omp-39-html-form-multiq-b-q2"))
        let focusedStore = BlockedCardStore(
            program: .omp,
            io: BlockedScreenIO(
                readScreen: { await focusedHost.read() },
                sendKeys: { await focusedHost.send($0) },
                paste: { _ in }),
            clock: ManualClock().clock)
        focusedStore.update(transcript: ChatTranscript(entries: [], pendingRequests: [Self.ompRequest]))
        focusedStore.update(activity: .blocked)
        await focusedStore.refresh()
        guard case .card(let focusedCard) = focusedStore.content else {
            Issue.record("Expected a card")
            return
        }
        #expect(QuestionForm(card: focusedCard) == nil)
        await focusedStore.perform(.choose(ordinal: 1), shownCard: focusedCard)
        #expect(await focusedHost.sent == [["up"], ["enter"]])
        #expect(focusedStore.notice == nil)

        let preTypedDialog = try #require(BlockedDialogParser.parse(Self.ompPreTypedScreen, program: .omp).dialog)
        #expect(QuestionForm(card: BlockedCard(dialog: preTypedDialog, request: Self.ompRequest)) == nil)

        let draftedScreen = ScreenFixture.synthetic([
            "╭─ Ask · 0 of 2 answered ──────────────────────────────╮",
            "│ Pick a fruit                                         │",
            "│   ○ apple                                            │",
            "│   ○ pear                                             │",
            "│   ○ Other: \(otherPlaceholder)                             │",
            "│                                                      │",
            "│ ○ Pick a size                                        │",
            "│                                                      │",
            "│   Submit                                             │",
            "│ ⚠ Sending your message skips this question           │",
            "╰──────────────────────────────────────────────────────╯",
        ])
        let draftedDialog = try #require(BlockedDialogParser.parse(draftedScreen, program: .omp).dialog)
        #expect(draftedDialog.answersHeldByDraft)
        #expect(QuestionForm(card: BlockedCard(dialog: draftedDialog, request: Self.ompRequest)) == nil)

        let unfocusedScreen = ScreenFixture.synthetic([
            "╭─ Ask · 0 of 2 answered ──────────────────────────────╮",
            "│ Pick a fruit                                         │",
            "│   ○ apple                                            │",
            "│   ○ pear                                             │",
            "│   ○ Other: \(otherPlaceholder)                             │",
            "│                                                      │",
            "│ ○ Pick a size                                        │",
            "│                                                      │",
            "│   Submit                                             │",
            "╰──────────────────────────────────────────────────────╯",
        ])
        let unfocusedDialog = try #require(BlockedDialogParser.parse(unfocusedScreen, program: .omp).dialog)
        #expect(unfocusedDialog.answersHeld)
        #expect(!unfocusedDialog.answersHeldByDraft)
        #expect(QuestionForm(card: BlockedCard(dialog: unfocusedDialog, request: Self.ompRequest)) == nil)
    }

    @Test func ompSubmitRefusesWithAccurateNoticeWhenFirstQuestionChangesBeforeSubmit() async throws {
        let initial = try ScreenFixture.screen("omp-39-html-form-multiq-a-q1")
        let otherPlaceholder = "\u{1B}[2mtype your own\u{1B}[0m"
        let focusedSecond = ScreenFixture.synthetic([
            "╭─ Ask · 0 of 2 answered ──────────────────────────────╮",
            "│ Pick a fruit                                         │",
            "│   ○ apple                                            │",
            "│ ❯ ○ pear                                             │",
            "│   ○ Other: \(otherPlaceholder)                             │",
            "│                                                      │",
            "│ ○ Pick a size                                        │",
            "│                                                      │",
            "│   Submit                                             │",
            "╰──────────────────────────────────────────────────────╯",
        ])
        let drafted = ScreenFixture.synthetic([
            "╭─ Ask · 0 of 2 answered ──────────────────────────────╮",
            "│ Pick a fruit                                         │",
            "│   ○ apple                                            │",
            "│   ○ pear                                             │",
            "│   ○ Other: \(otherPlaceholder)                             │",
            "│                                                      │",
            "│ ○ Pick a size                                        │",
            "│                                                      │",
            "│   Submit                                             │",
            "│ ⚠ Sending your message skips this question           │",
            "╰──────────────────────────────────────────────────────╯",
        ])
        let unfocused = ScreenFixture.synthetic([
            "╭─ Ask · 0 of 2 answered ──────────────────────────────╮",
            "│ Pick a fruit                                         │",
            "│   ○ apple                                            │",
            "│   ○ pear                                             │",
            "│   ○ Other: \(otherPlaceholder)                             │",
            "│                                                      │",
            "│ ○ Pick a size                                        │",
            "│                                                      │",
            "│   Submit                                             │",
            "╰──────────────────────────────────────────────────────╯",
        ])
        let cases: [(ANSIScreen, [QuestionFormAnswer], String)] = [
            (Self.ompPreTypedScreen, [.text("my own"), .option(1)], DialogPlanError.textFieldNotEmpty.message),
            (focusedSecond, [.option(0), .option(1)], BlockedCardStore.changedMessage),
            (drafted, [.option(0), .option(1)], DialogPlanError.composerDraft.message),
            (unfocused, [.option(0), .option(1)], String(localized: "Oh My Pi's question doesn't have focus. Answer it in the terminal.")),
        ]
        for (changedScreen, answers, expectedNotice) in cases {
            let host = OmpChangingBeforeSubmitHost(initial: initial, onSubmit: changedScreen)
            let store = BlockedCardStore(
                program: .omp,
                io: BlockedScreenIO(
                    readScreen: { await host.read() },
                    sendKeys: { await host.send($0) },
                    paste: { _ in }),
                clock: ManualClock().clock)
            store.update(transcript: ChatTranscript(entries: [], pendingRequests: [Self.ompRequest]))
            store.update(activity: .blocked)
            await store.refresh()
            guard case .card(let card) = store.content else {
                Issue.record("Expected a card")
                return
            }
            _ = try #require(QuestionForm(card: card))
            await host.switchToChanged()
            await store.submit(answers, shownCard: card)
            #expect(await host.sent.isEmpty)
            #expect(store.notice == expectedNotice)
            if case .card(let updated) = store.content {
                #expect(QuestionForm(card: updated) == nil)
            } else {
                Issue.record("Expected updated card")
            }
        }
    }

    private static let ompPreTypedScreen = ScreenFixture.synthetic([
        "╭─ Ask · 0 of 2 answered ──────────────────────────────╮",
        "│ Pick a fruit                                         │",
        "│ ❯ ○ apple                                            │",
        "│   ○ pear                                             │",
        "│   ○ Other: draft                                     │",
        "│                                                      │",
        "│ ○ Pick a size                                        │",
        "│                                                      │",
        "│   Submit                                             │",
        "╰──────────────────────────────────────────────────────╯",
    ])

    private static func ompSyntheticReview(q1: String, q2: String) -> ANSIScreen {
        ScreenFixture.synthetic([
            "╭─ Ask · 2 of 2 answered ──────────────────────────────╮",
            "│ ✓ Pick a fruit                                       │",
            "│   \(q1.padding(toLength: 50, withPad: " ", startingAt: 0)) │",
            "│                                                      │",
            "│ ✓ Pick a size                                        │",
            "│   \(q2.padding(toLength: 50, withPad: " ", startingAt: 0)) │",
            "│                                                      │",
            "│ ❯ Submit                                             │",
            "╰──────────────────────────────────────────────────────╯",
        ])
    }

    private actor OmpFormHost {
        var sent: [[String]] = []
        private var stage = 0

        func read() throws -> ANSIScreen {
            switch stage {
            case 0: try ScreenFixture.screen("omp-39-html-form-multiq-a-q1")
            case 1: try ScreenFixture.screen("omp-39-html-form-multiq-c-submit")
            default: ScreenFixture.synthetic(["", " Done.", ""])
            }
        }

        func send(_ keys: [String]) {
            sent.append(keys)
            stage = min(stage + 1, 2)
        }
    }

    private actor OmpSteppingHost {
        var log: [String] = []
        private let review: ANSIScreen
        private let advancesToSecondOnFirstSend: Bool
        private var stage = 0

        init(review: ANSIScreen, advancesToSecondOnFirstSend: Bool) {
            self.review = review
            self.advancesToSecondOnFirstSend = advancesToSecondOnFirstSend
        }

        func read() throws -> ANSIScreen {
            switch stage {
            case 0: try ScreenFixture.screen("omp-39-html-form-multiq-a-q1")
            case 1: try ScreenFixture.screen("omp-39-html-form-multiq-b-q2")
            case 2: review
            default: ScreenFixture.synthetic(["", " Done.", ""])
            }
        }

        func type(
            _ typing: BlockedScreenIO.Typing,
            whileShowing check: @Sendable (ANSIScreen) async -> Bool
        ) async throws {
            let screen = try read()
            guard await check(screen) else {
                throw HerdrCoreChatTyping.Refusal(message: "changed")
            }
            switch typing {
            case .keys(let keys):
                log.append("keys:" + keys.joined(separator: ","))
                if stage == 0, advancesToSecondOnFirstSend {
                    stage = 1
                } else if stage == 0, keys.contains("enter") {
                    stage = 2
                } else if stage == 1, keys.contains("enter") {
                    stage = 2
                } else if stage == 2 {
                    stage = 3
                }
            case .paste(let text):
                log.append("paste:" + text)
            }
        }
    }

    private actor OmpSingleStepHost {
        var sent: [[String]] = []
        private let first: ANSIScreen
        private let next: ANSIScreen
        private var current: ANSIScreen

        init(first: ANSIScreen, next: ANSIScreen) {
            self.first = first
            self.next = next
            self.current = first
        }

        func read() -> ANSIScreen { current }

        func send(_ keys: [String]) {
            sent.append(keys)
            let otherPlaceholder = "\u{1B}[2mtype your own\u{1B}[0m"
            if keys == ["up"] {
                current = ScreenFixture.synthetic([
                    "╭─ Ask · 0 of 2 answered ──────────────────────────────╮",
                    "│ Pick a fruit                                         │",
                    "│ ❯ ○ apple                                            │",
                    "│   ○ pear                                             │",
                    "│   ○ Other: \(otherPlaceholder)                             │",
                    "│                                                      │",
                    "│ ○ Pick a size                                        │",
                    "│                                                      │",
                    "│   Submit                                             │",
                    "╰──────────────────────────────────────────────────────╯",
                ])
            } else if keys == ["down"] {
                current = ScreenFixture.synthetic([
                    "╭─ Ask · 1 of 2 answered ──────────────────────────────╮",
                    "│ Pick a fruit                                         │",
                    "│   ☑ apple                                            │",
                    "│ ❯ ☐ pear                                             │",
                    "│   ☐ Other: \(otherPlaceholder)                             │",
                    "│                                                      │",
                    "│ ○ Pick a size                                        │",
                    "│                                                      │",
                    "│   Submit                                             │",
                    "╰──────────────────────────────────────────────────────╯",
                ])
            } else if keys == ["space"] {
                current = ScreenFixture.synthetic([
                    "╭─ Ask · 1 of 2 answered ──────────────────────────────╮",
                    "│ Pick a fruit                                         │",
                    "│   ☑ apple                                            │",
                    "│ ❯ ☑ pear                                             │",
                    "│   ☐ Other: \(otherPlaceholder)                             │",
                    "│                                                      │",
                    "│ ○ Pick a size                                        │",
                    "│                                                      │",
                    "│   Submit                                             │",
                    "╰──────────────────────────────────────────────────────╯",
                ])
            } else if keys == ["enter"] {
                current = next
            }
        }
    }

    private actor OmpChangingBeforeSubmitHost {
        var sent: [[String]] = []
        private let initial: ANSIScreen
        private let onSubmit: ANSIScreen
        private var changed = false

        init(initial: ANSIScreen, onSubmit: ANSIScreen) {
            self.initial = initial
            self.onSubmit = onSubmit
        }

        func switchToChanged() { changed = true }

        func read() -> ANSIScreen { changed ? onSubmit : initial }

        func send(_ keys: [String]) {
            sent.append(keys)
        }
    }

    private static func ompHTMLRequest(_ html: String) throws -> ChatPendingRequest {
        let header = #"{"type":"session","version":3,"id":"s","timestamp":"2026-04-10T00:00:00Z","cwd":"/tmp"}"#
        let record: [String: Any] = [
            "type": "message",
            "id": "a",
            "parentId": NSNull(),
            "message": [
                "role": "assistant",
                "content": [
                    [
                        "type": "toolCall",
                        "id": "call_html",
                        "name": "ask",
                        "arguments": ["html": html],
                    ]
                ],
                "stopReason": "toolUse",
            ],
        ]
        let callData = try JSONSerialization.data(withJSONObject: record)
        let lines = [Data(header.utf8), callData].enumerated().map {
            ChatLine(offset: UInt64($0.offset), data: $0.element)
        }
        var reducer = PiTranscriptReducer(program: .omp)
        reducer.append(lines)
        return try #require(reducer.transcript(.init(activity: .blocked)).pendingRequests.first)
    }

    @Test func ompFormRejectsNonRadioCheckboxLaterFields() throws {
        let selectHTML = """
            <form>
              <fieldset>
                <legend>Pick a fruit</legend>
                <label><input type="radio" name="fruit" value="apple"> apple</label>
                <label><input type="radio" name="fruit" value="pear"> pear</label>
              </fieldset>
              <fieldset>
                <legend>Pick a size</legend>
                <select name="size">
                  <option value="small">small</option>
                  <option value="large">large</option>
                </select>
              </fieldset>
            </form>
            """
        let selectRequest = try Self.ompHTMLRequest(selectHTML)
        #expect(selectRequest.questions.map(\.fieldKind) == [.radio, .select])
        #expect(QuestionForm(card: try Self.card("omp-39-html-form-multiq-a-q1", selectRequest)) == nil)

        let selectMultiHTML = """
            <form>
              <fieldset>
                <legend>Pick a fruit</legend>
                <label><input type="radio" name="fruit" value="apple"> apple</label>
                <label><input type="radio" name="fruit" value="pear"> pear</label>
              </fieldset>
              <fieldset>
                <legend>Pick a size</legend>
                <select name="size" multiple>
                  <option value="small">small</option>
                  <option value="large">large</option>
                </select>
              </fieldset>
            </form>
            """
        let selectMultiRequest = try Self.ompHTMLRequest(selectMultiHTML)
        #expect(selectMultiRequest.questions.map(\.fieldKind) == [.radio, .selectMultiple])
        #expect(QuestionForm(card: try Self.card("omp-39-html-form-multiq-a-q1", selectMultiRequest)) == nil)

        let boolDeckHTML = """
            <form>
              <fieldset>
                <legend>Pick a fruit</legend>
                <label><input type="radio" name="fruit" value="apple"> apple</label>
                <label><input type="radio" name="fruit" value="pear"> pear</label>
              </fieldset>
              <booldeck yes="small" no="large">
                <card name="size"><p>Pick a size</p></card>
              </booldeck>
            </form>
            """
        let boolDeckRequest = try Self.ompHTMLRequest(boolDeckHTML)
        #expect(boolDeckRequest.questions.map(\.fieldKind) == [.radio, .boolDeck])
        #expect(QuestionForm(card: try Self.card("omp-39-html-form-multiq-a-q1", boolDeckRequest)) == nil)

        let radioCheckboxHTML = """
            <form>
              <fieldset>
                <legend>Pick a fruit</legend>
                <label><input type="radio" name="fruit" value="apple"> apple</label>
                <label><input type="radio" name="fruit" value="pear"> pear</label>
              </fieldset>
              <fieldset>
                <legend>Pick a size</legend>
                <label><input type="checkbox" name="size" value="small"> small</label>
                <label><input type="checkbox" name="size" value="large"> large</label>
              </fieldset>
            </form>
            """
        let radioCheckboxRequest = try Self.ompHTMLRequest(radioCheckboxHTML)
        #expect(radioCheckboxRequest.questions.map(\.fieldKind) == [.radio, .checkbox])
        #expect(QuestionForm(card: try Self.card("omp-39-html-form-multiq-a-q1", radioCheckboxRequest)) != nil)

        var unknownKind = Self.ompRequest
        unknownKind.questions[1].fieldKind = nil
        #expect(QuestionForm(card: try Self.card("omp-39-html-form-multiq-a-q1", unknownKind)) == nil)

        var mismatchedKind = Self.ompRequest
        mismatchedKind.questions[1].isMultiSelect = true
        #expect(QuestionForm(card: try Self.card("omp-39-html-form-multiq-a-q1", mismatchedKind)) == nil)
    }

    @Test func ompSubmitStopsBeforePastingWhenLaterQuestionLacksCleanOtherRow() async throws {
        let q1 = try ScreenFixture.screen("omp-39-html-form-multiq-a-q1")
        let q2NoOther = ScreenFixture.synthetic([
            "╭─ Ask · 1 of 2 answered ──────────────────────────────╮",
            "│ ✓ Pick a fruit                                       │",
            "│    ✓ apple   pear                                    │",
            "│                                                      │",
            "│ Pick a size                                          │",
            "│ ❯ ○ small                                            │",
            "│   ○ large                                            │",
            "│                                                      │",
            "│   Submit                                             │",
            "╰──────────────────────────────────────────────────────╯",
        ])
        let noOtherHost = OmpLaterTextHost(first: q1, second: q2NoOther)
        let noOtherStore = BlockedCardStore(
            program: .omp,
            io: BlockedScreenIO(
                readScreen: { await noOtherHost.read() },
                sendKeys: { await noOtherHost.send($0) },
                paste: { await noOtherHost.paste($0) }),
            clock: ManualClock().clock)
        noOtherStore.update(transcript: ChatTranscript(entries: [], pendingRequests: [Self.ompRequest]))
        noOtherStore.update(activity: .blocked)
        await noOtherStore.refresh()
        guard case .card(let card) = noOtherStore.content else {
            Issue.record("Expected a card")
            return
        }
        await noOtherStore.submit([.option(0), .text("later")], shownCard: card)
        #expect(await noOtherHost.sentKeys == [["enter"]])
        #expect(await noOtherHost.pasted.isEmpty)
        #expect(
            noOtherStore.notice
                == String(
                    localized: "Heeler doesn't type into Oh My Pi's questions. Write your own answer or a note in the terminal."))

        let q2DirtyOther = ScreenFixture.synthetic([
            "╭─ Ask · 1 of 2 answered ──────────────────────────────╮",
            "│ ✓ Pick a fruit                                       │",
            "│    ✓ apple   pear                                    │",
            "│                                                      │",
            "│ Pick a size                                          │",
            "│ ❯ ○ small                                            │",
            "│   ○ large                                            │",
            "│   ○ Other: draft                                     │",
            "│                                                      │",
            "│   Submit                                             │",
            "╰──────────────────────────────────────────────────────╯",
        ])
        let dirtyHost = OmpLaterTextHost(first: q1, second: q2DirtyOther)
        let dirtyStore = BlockedCardStore(
            program: .omp,
            io: BlockedScreenIO(
                readScreen: { await dirtyHost.read() },
                sendKeys: { await dirtyHost.send($0) },
                paste: { await dirtyHost.paste($0) }),
            clock: ManualClock().clock)
        dirtyStore.update(transcript: ChatTranscript(entries: [], pendingRequests: [Self.ompRequest]))
        dirtyStore.update(activity: .blocked)
        await dirtyStore.refresh()
        guard case .card(let dirtyCard) = dirtyStore.content else {
            Issue.record("Expected a card")
            return
        }
        await dirtyStore.submit([.option(0), .text("later")], shownCard: dirtyCard)
        #expect(await dirtyHost.sentKeys == [["enter"]])
        #expect(await dirtyHost.pasted.isEmpty)
        #expect(dirtyStore.notice == DialogPlanError.textFieldNotEmpty.message)
    }

    @Test func chatQuestionFieldKindDecodesMissingAndRoundTrips() throws {
        let legacyJSON = #"{"text":"Pick a fruit","options":[{"label":"apple"}],"isMultiSelect":false}"#
        let decodedLegacy = try JSONDecoder().decode(ChatQuestion.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.fieldKind == nil)

        let selectQuestion = ChatQuestion(
            id: "size", text: "Pick a size", options: ["small", "large"], isMultiSelect: false, fieldKind: .select)
        let data = try JSONEncoder().encode(selectQuestion)
        let roundTripped = try JSONDecoder().decode(ChatQuestion.self, from: data)
        #expect(roundTripped == selectQuestion)
    }

    private actor OmpLaterTextHost {
        var sentKeys: [[String]] = []
        var pasted: [String] = []
        private let first: ANSIScreen
        private let second: ANSIScreen
        private var advanced = false

        init(first: ANSIScreen, second: ANSIScreen) {
            self.first = first
            self.second = second
        }

        func read() -> ANSIScreen { advanced ? second : first }

        func send(_ keys: [String]) {
            sentKeys.append(keys)
            if keys.contains("enter") { advanced = true }
        }

        func paste(_ text: String) {
            pasted.append(text)
        }
    }
}

private actor ScreenBox {
    private var screen: ANSIScreen
    private var closesOnNextRead = false

    init(screen: ANSIScreen) {
        self.screen = screen
    }

    func closeAfterRead() {
        closesOnNextRead = true
    }

    func read() -> ANSIScreen {
        let current = screen
        if closesOnNextRead {
            closesOnNextRead = false
            screen = ANSIScreen(rows: [])
        }
        return current
    }
}

private actor FakeClaudeHook {
    private let outcome: ClaudeAnswer.Outcome?
    private(set) var choices: [ClaudeAnswer.Choice] = []
    private(set) var answered = false

    init(outcome: ClaudeAnswer.Outcome?) {
        self.outcome = outcome
    }

    func prepare(_ choice: ClaudeAnswer.Choice) -> ClaudeAnswer.Delivery? {
        choices.append(choice)
        guard let outcome else { return nil }
        return {
            await self.deliver(outcome)
        }
    }

    private func deliver(_ outcome: ClaudeAnswer.Outcome) -> ClaudeAnswer.Outcome {
        answered = outcome == .delivered
        return outcome
    }
}

private actor FakeOMPForm {
    private let outcome: PiQuestionAnswer.Outcome
    private(set) var delivered: String?
    private(set) var keys: [[String]] = []

    init(outcome: PiQuestionAnswer.Outcome) { self.outcome = outcome }

    func deliver(_ payload: Data) -> PiQuestionAnswer.Outcome {
        delivered = String(decoding: payload, as: UTF8.self)
        return outcome
    }

    func press(_ pressed: [String]) { keys.append(pressed) }
}
