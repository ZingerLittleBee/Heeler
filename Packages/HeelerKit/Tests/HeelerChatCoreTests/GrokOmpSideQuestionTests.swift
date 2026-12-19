import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@Suite("Grok Build and Oh My Pi side questions")
struct GrokOmpSideQuestionTests {
    private static let start = Date(timeIntervalSince1970: 1_797_700_000)

    @Test(arguments: [
        ("grok-10-btw", "Quick aside what is two plus two?", ChatSideQuestionCard.Phase.answering),
        ("grok-46-btw-answering", "write two short sentences about rivers", .answering),
        ("grok-47-btw-answered", "write two short sentences about rivers", .answered),
        ("grok-48-btw-answering-working-62", "please write a detailed paragraph descri…", .answering),
        ("grok-49-btw-answered-62", "please write a detailed paragraph…", .answered),
    ])
    func grokCardsAreRead(stem: String, question: String, phase: ChatSideQuestionCard.Phase) throws {
        let card = try #require(ChatSideQuestionCard.read(try ScreenFixture.screen(stem), program: .grok))

        #expect(card.phase == phase)
        if question.hasSuffix("…") {
            #expect(card.question == question)
            #expect(card.shows("please write a detailed paragraph describing rivers"))
        } else {
            #expect(card.question == question)
        }
        #expect(ChatSideQuestionCard.read(try ScreenFixture.screen(stem), program: .omp) == nil)
    }

    @Test(arguments: [
        ("omp-61-btw-running", ChatSideQuestionCard.Phase.answering),
        ("omp-62-btw-complete", .answered),
        ("omp-63-btw-running-long", .answering),
        ("omp-64-btw-cancelled", .answered),
        ("omp-66-btw-running-62", .answering),
        ("omp-67-btw-complete-62", .answered),
    ])
    func ompCardsAreReadAndLeaveTheEditorOpen(stem: String, phase: ChatSideQuestionCard.Phase) throws {
        let screen = try ScreenFixture.screen(stem)
        let card = try #require(ChatSideQuestionCard.read(screen, program: .omp))

        #expect(card.phase == phase)
        #expect(!card.question.isEmpty)
        #expect(PreSendGate.check(InputBoxStateDetector.detect(screen, program: .omp), activity: .idle) == .send)
    }

    @Test func ompsBTWHistoryHoldsTheSend() throws {
        let screen = try ScreenFixture.screen("omp-65-btw-history")

        #expect(ChatSideQuestionCard.read(screen, program: .omp) == nil)
        #expect(PreSendGate.check(InputBoxStateDetector.detect(screen, program: .omp), activity: .idle) != .send)
    }

    @Test func grokCardsLeaveTheComposerSendable() throws {
        for stem in ["grok-10-btw", "grok-46-btw-answering", "grok-47-btw-answered"] {
            let state = InputBoxStateDetector.detect(try ScreenFixture.screen(stem), program: .grok)
            #expect(PreSendGate.check(state, activity: .idle) == .send, "\(stem)")
        }
    }

    @Test func mainStopPressesNothingWhileASideQuestionCardShows() throws {
        let grok = try ScreenFixture.screen("grok-48-btw-answering-working-62")
        #expect(
            GrokStopGuard.verdict(ChatStopContext(screen: grok, activity: .working))
                == .refuse(ChatSideQuestionControl.stopRefusal))

        let omp = try #require(ChatStopPlan.standard(for: .omp).screenGuard)
        #expect(
            omp(ChatStopContext(screen: try ScreenFixture.screen("omp-61-btw-running"), activity: .working))
                == .refuse(ChatSideQuestionControl.stopRefusal))
        #expect(omp(ChatStopContext(screen: try ScreenFixture.screen("omp-09-tool-working-3s"), activity: .working)) == .press)
    }

    @Test func grokRefusesCommandsInsideASideQuestion() {
        let refusal = ComposerRefusal.invalidText(
            "Grok Build would read /goal or /btw inside a side question as a command. Rephrase the question.")

        #expect(ChatSideQuestionRules.validate("why /goal here", program: .grok) == refusal)
        #expect(ChatSideQuestionRules.validate("and /btw", program: .grok) == refusal)
        #expect(ChatSideQuestionRules.validate("why /goal here", program: .omp) == nil)
        #expect(ChatSideQuestionRules.validate("why a/goal or /goals", program: .grok) == nil)
    }

    @Test func aGrokSideQuestionWaitsForItsRecordLongerThanOthers() {
        #expect(ChatSideQuestionRules.unconfirmedAfter(.grok) == ChatSideQuestionRules.stuckInterval)
        #expect(ChatSideQuestionRules.unconfirmedAfter(.omp) == ChatSideChat.unconfirmedAfter)
    }

    private actor Terminal {
        private var screens: [ANSIScreen]
        private(set) var keys: [[String]] = []

        init(_ screens: [ANSIScreen]) { self.screens = screens }

        func read() -> ANSIScreen {
            screens.count > 1 ? screens.removeFirst() : screens[0]
        }

        func send(_ keys: [String]) { self.keys.append(keys) }

        nonisolated var io: BlockedScreenIO {
            BlockedScreenIO(readScreen: { await self.read() }, sendKeys: { await self.send($0) }, paste: { _ in })
        }
    }

    @Test func aFinishedCardIsDismissedOnlyWhenItShowsThatQuestion() async throws {
        let question = "write two short sentences about rivers"
        let complete = Terminal([try ScreenFixture.screen("omp-62-btw-complete")])
        #expect(await ChatSideQuestionControl.dismiss(question: question, program: .omp, io: complete.io) == .sent)
        #expect(await complete.keys == [["esc"]])

        let running = Terminal([try ScreenFixture.screen("omp-61-btw-running")])
        #expect(await ChatSideQuestionControl.dismiss(question: question, program: .omp, io: running.io) == .notShowing)
        #expect(await running.keys.isEmpty)

        let other = Terminal([try ScreenFixture.screen("omp-62-btw-complete")])
        #expect(await ChatSideQuestionControl.dismiss(question: "Other?", program: .omp, io: other.io) == .notShowing)
        #expect(await other.keys.isEmpty)
    }

    @Test func stoppingAnOmpSideQuestionPressesEscOnItsRunningCard() async throws {
        let running = Terminal([try ScreenFixture.screen("omp-61-btw-running")])

        #expect(
            await ChatSideQuestionControl.stop(
                question: "write two short sentences about rivers", program: .omp, io: running.io) == .sent)
        #expect(await running.keys == [["esc"]])
    }

    private static let grokTranscript = "/home/dev/.grok/sessions/%2Fhome%2Fdev%2Fproj/s1/updates.jsonl"
    private static let grokHistory = "/home/dev/.grok/sessions/%2Fhome%2Fdev%2Fproj/s1/btw_history.jsonl"

    private static func grokRecord(_ id: String, _ question: String, _ answer: String, success: Bool = true) -> String {
        let record: [String: Any] = [
            "btwSessionId": id, "parentSessionId": "s1", "askedAt": "2026-12-20T03:00:00.000Z",
            "question": question, "answer": answer, "success": success, "attempts": 1,
        ]
        let data = try! JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    @Test func grokFollowerReadsAnsweredAndFailedSideQuestions() async {
        let files = VirtualHostFiles()
        var follower = GrokSideQuestionFollower()
        #expect(
            await follower.poll(
                transcript: Self.grokTranscript, files: files.hostFiles(), at: Self.start,
                isCancellation: { _ in false }) == nil)

        await files.write(Self.grokRecord("btw-1", "Why  slow?", "Disk."), at: Self.grokHistory)
        let first = await follower.poll(
            transcript: Self.grokTranscript, files: files.hostFiles(), expectingActivity: true,
            at: Self.start.addingTimeInterval(1), isCancellation: { _ in false })
        #expect(first?.observations == [.init(id: "btw-1", question: "Why  slow?", phase: .answered("Disk."))])
        #expect(first?.holdsActivePace == false)

        await files.append(Self.grokRecord("btw-2", "Again?", "", success: false), to: Self.grokHistory)
        let idle = await follower.poll(
            transcript: Self.grokTranscript, files: files.hostFiles(), at: Self.start.addingTimeInterval(2),
            isCancellation: { _ in false })
        #expect(idle?.observations.count == 1)

        let woken = await follower.poll(
            transcript: Self.grokTranscript, files: files.hostFiles(), expectingActivity: true,
            at: Self.start.addingTimeInterval(3), isCancellation: { _ in false })
        #expect(
            woken?.observations.map(\.phase) == [
                .answered("Disk."), .failed("Grok Build couldn't answer the side question."),
            ])
    }

    private static let ompTranscript =
        "/home/dev/.omp/agent/sessions/--home-dev-proj--/2026-12-19T17-08-09-744Z_s1.jsonl"
    private static let ompDirectory =
        "/home/dev/.omp/agent/sessions/--home-dev-proj--/2026-12-19T17-08-09-744Z_s1/btw-history"

    private static func ompRecord(
        _ id: String, _ question: String, status: String, answer: String = "", error: String? = nil,
        createdAt: Date = start, updatedAt: Date = start
    ) -> String {
        var record: [String: Any] = [
            "id": id, "question": question, "answer": answer, "status": status, "leafId": "leaf",
            "createdAt": createdAt.timeIntervalSince1970 * 1000, "updatedAt": updatedAt.timeIntervalSince1970 * 1000,
        ]
        if let error { record["error"] = error }
        let data = try! JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    @Test func ompFollowerTracksEachRecordFromRunningToItsEnd() async {
        let files = VirtualHostFiles()
        var follower = OmpSideQuestionFollower()
        let path = "\(Self.ompDirectory)/entry-a.json"
        await files.write(Self.ompRecord("a", "Why?", status: "running"), at: path)

        let running = await follower.poll(
            transcript: Self.ompTranscript, files: files.hostFiles(), at: Self.start.addingTimeInterval(1),
            isCancellation: { _ in false })
        #expect(running?.observations.map(\.phase) == [.answering])
        #expect(running?.holdsActivePace == true)

        await files.write(
            Self.ompRecord("a", "Why?", status: "complete", answer: "Because.", updatedAt: Self.start.addingTimeInterval(3)),
            at: path)
        await files.write(
            Self.ompRecord("b", "Stop?", status: "cancelled", createdAt: Self.start.addingTimeInterval(4)),
            at: "\(Self.ompDirectory)/entry-b.json")
        await files.write(
            Self.ompRecord(
                "c", "Fail?", status: "error", error: "Rate limited.", createdAt: Self.start.addingTimeInterval(5)),
            at: "\(Self.ompDirectory)/entry-c.json")
        let ended = await follower.poll(
            transcript: Self.ompTranscript, files: files.hostFiles(), at: Self.start.addingTimeInterval(3),
            isCancellation: { _ in false })
        #expect(ended?.observations.map(\.id) == ["a", "b", "c"])
        #expect(ended?.observations.map(\.phase) == [.answered("Because."), .cancelled, .failed("Rate limited.")])
        #expect(ended?.observations.first?.finishedAt == Self.start.addingTimeInterval(3))
        #expect(ended?.holdsActivePace == false)
    }

    @Test func anOmpSideQuestionRunningPastTenMinutesHasEnded() async {
        let files = VirtualHostFiles()
        var follower = OmpSideQuestionFollower()
        await files.write(Self.ompRecord("a", "Why?", status: "running"), at: "\(Self.ompDirectory)/entry-a.json")

        let stuck = await follower.poll(
            transcript: Self.ompTranscript, files: files.hostFiles(),
            at: Self.start.addingTimeInterval(OmpSideQuestionFollower.stuckInterval), isCancellation: { _ in false })

        #expect(stuck?.observations.map(\.phase) == [.ended])
    }

    @Test func aCancelledObservationCancelsTheQuestionAskedInChat() {
        var thread = ChatSideChat()
        let id = thread.ask("Why?", at: Self.start).id
        thread.sent(id, messageID: nil)

        thread.observe([.init(id: "a", question: "Why?", phase: .cancelled)], at: Self.start)

        #expect(thread.entry(id)?.state == .cancelled)
        #expect(thread.entry(id)?.sourceID == "a")
        #expect(thread.awaitingConfirmation == nil)
    }

    @Test func aGrokQuestionWithoutARecordStaysAnsweringUntilItsWindowEnds() {
        var thread = ChatSideChat()
        let id = thread.ask("Why?", at: Self.start).id
        thread.sent(id, messageID: nil)
        #expect(thread.awaitingConfirmation?.id == id)

        thread.expireUnmatched(
            at: Self.start.addingTimeInterval(ChatSideChat.unconfirmedAfter),
            after: ChatSideQuestionRules.unconfirmedAfter(.grok))
        #expect(thread.entry(id)?.state == .answering)

        thread.expireUnmatched(
            at: Self.start.addingTimeInterval(ChatSideQuestionRules.stuckInterval),
            after: ChatSideQuestionRules.unconfirmedAfter(.grok))
        #expect(thread.entry(id)?.state == .unconfirmed)
    }
}
