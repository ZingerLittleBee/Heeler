import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@Suite("Agy side question follower")
struct AgySideQuestionFollowerTests {
    private static let root = "/home/dev/.gemini/antigravity-cli"
    private static let parentID = "11111111-1111-4111-8111-111111111111"
    private static let sideOneID = "22222222-2222-4222-8222-222222222222"
    private static let sideTwoID = "33333333-3333-4333-8333-333333333333"
    private static let baseDate = Date(timeIntervalSince1970: 1_780_000_100)

    private static var parentTranscriptPath: String {
        "\(root)/brain/\(parentID)/.system_generated/logs/transcript_full.jsonl"
    }

    private static var parentAnnotationPath: String {
        "\(root)/annotations/\(parentID).pbtxt"
    }

    private static func compactPath(_ id: String) -> String {
        "\(root)/brain/\(id)/.system_generated/logs/transcript.jsonl"
    }

    private static func fullPath(_ id: String) -> String {
        "\(root)/brain/\(id)/.system_generated/logs/transcript_full.jsonl"
    }

    private static func json(_ text: String) -> String {
        String(decoding: (try? JSONEncoder().encode(text)) ?? Data(), as: UTF8.self)
    }

    private static func userStep(index: Int, text: String) -> String {
        #"{"step_index":\#(index),"source":"USER","type":"USER_INPUT","status":"DONE","created_at":"2026-12-16T10:00:0\#(index % 10)Z","content":\#(json("<USER_REQUEST>\n\(text)\n</USER_REQUEST>"))}"#
    }

    private static func plannerToolStep(index: Int, toolName: String, summary: String, command: String = "seq 100")
        -> String
    {
        #"{"step_index":\#(index),"source":"ASSISTANT","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-16T10:00:0\#(index % 10)Z","tool_calls":[{"name":\#(json(toolName)),"args":{"CommandLine":\#(json(command)),"toolSummary":\#(json(summary))}}]}"#
    }

    private static func toolResultStep(index: Int, output: String) -> String {
        #"{"step_index":\#(index),"source":"SYSTEM","type":"GENERIC","status":"DONE","created_at":"2026-12-16T10:00:0\#(index % 10)Z","content":\#(json("Command exited with code 0.\n\nCommand output:\n\(output)"))}"#
    }

    private static func assistantStep(index: Int, text: String) -> String {
        #"{"step_index":\#(index),"source":"ASSISTANT","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-16T10:00:0\#(index % 10)Z","content":\#(json(text))}"#
    }

    @Test func statGatesAnnotationChecksAndRechecksOnParentGrowth() async throws {
        let files = VirtualHostFiles()
        var follower = AgySideQuestionFollower()

        let initial = await follower.poll(
            root: Self.root, parentID: Self.parentID, parentOffset: 10,
            files: files.hostFiles(), at: Self.baseDate, isCancellation: { _ in false })
        #expect(initial == nil)
        let firstStatuses = await files.statuses.filter { $0 == Self.parentAnnotationPath }.count
        #expect(firstStatuses == 1)

        _ = await follower.poll(
            root: Self.root, parentID: Self.parentID, parentOffset: 10,
            files: files.hostFiles(), at: Self.baseDate.addingTimeInterval(3), isCancellation: { _ in false })
        #expect(await files.statuses.filter { $0 == Self.parentAnnotationPath }.count == firstStatuses)

        await files.write(
            "side_question_cascade_ids: \"\(Self.sideOneID)\"\n",
            at: Self.parentAnnotationPath)
        await files.write(Self.userStep(index: 4, text: "Check caching behavior\nMore detail") + "\n", at: Self.compactPath(Self.sideOneID))
        let appeared = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 42,
                files: files.hostFiles(), at: Self.baseDate.addingTimeInterval(4), isCancellation: { _ in false }))
        #expect(appeared.items.count == 1)
        #expect(appeared.items[0].id == Self.sideOneID)
        #expect(appeared.items[0].title == "Check caching behavior")
        #expect(appeared.items[0].status == .working)
        #expect(appeared.holdsActivePace)

        let readsAfterAppear = await files.reads.filter { $0.path == Self.parentAnnotationPath }.count
        _ = await follower.poll(
            root: Self.root, parentID: Self.parentID, parentOffset: 42,
            files: files.hostFiles(), at: Self.baseDate.addingTimeInterval(7), isCancellation: { _ in false })
        #expect(await files.reads.filter { $0.path == Self.parentAnnotationPath }.count == readsAfterAppear)
    }

    @Test func handlesTitleUpdatesFallbackFromCompactToFullAndImmediateDismissal() async throws {
        let files = VirtualHostFiles()
        var follower = AgySideQuestionFollower()

        await files.write(
            """
            side_question_cascade_ids: "\(Self.sideOneID)"
            side_question_cascade_ids: "\(Self.sideTwoID)"
            side_question_titles: { key: "\(Self.sideOneID)" value: "Auth check" }
            """,
            at: Self.parentAnnotationPath)
        await files.write(
            [
                Self.userStep(index: 5, text: "Why does auth retry?"),
                Self.assistantStep(index: 6, text: "Because the token expires early."),
            ].joined(separator: "\n") + "\n",
            at: Self.fullPath(Self.sideOneID))
        await files.write(
            [
                Self.userStep(index: 5, text: "Inspect query plan"),
                Self.plannerToolStep(index: 6, toolName: "run_command", summary: "Explain query"),
            ].joined(separator: "\n") + "\n",
            at: Self.compactPath(Self.sideTwoID))

        let snap = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 100,
                files: files.hostFiles(), at: Self.baseDate, isCancellation: { _ in false }))
        #expect(snap.items.map(\.id) == [Self.sideOneID, Self.sideTwoID])
        #expect(snap.items[0].title == "Auth check")
        #expect(snap.items[0].status == .idle)
        #expect(snap.items[0].previewText == "Because the token expires early.")
        #expect(snap.items[1].title == "Inspect query plan")
        #expect(snap.items[1].status == .working)
        #expect(snap.holdsActivePace)

        await files.write(
            [
                Self.userStep(index: 5, text: "Why does auth retry?"),
                Self.assistantStep(index: 6, text: "Updated compact reply."),
            ].joined(separator: "\n") + "\n",
            at: Self.compactPath(Self.sideOneID))
        let refreshed = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 100,
                files: files.hostFiles(), at: Self.baseDate.addingTimeInterval(3), isCancellation: { _ in false }))
        #expect(refreshed.items[0].previewText == "Updated compact reply.")

        await files.write(
            """
            side_question_cascade_ids: "\(Self.sideTwoID)"
            side_question_titles: { key: "\(Self.sideOneID)" value: "Auth check" }
            side_question_titles: { key: "\(Self.sideTwoID)" value: "SQL plan" }
            """,
            at: Self.parentAnnotationPath)
        let afterDismiss = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 100,
                files: files.hostFiles(), at: Self.baseDate.addingTimeInterval(6), isCancellation: { _ in false }))
        #expect(afterDismiss.items.map(\.id) == [Self.sideTwoID])
        #expect(afterDismiss.items[0].title == "SQL plan")

        await files.write(
            "side_question_titles: { key: \"\(Self.sideTwoID)\" value: \"SQL plan\" }\n",
            at: Self.parentAnnotationPath)
        let empty = await follower.poll(
            root: Self.root, parentID: Self.parentID, parentOffset: 100,
            files: files.hostFiles(), at: Self.baseDate.addingTimeInterval(9), isCancellation: { _ in false })
        #expect(empty == nil)
    }

    @Test func preservesEndedStateAcrossNonTurnStepsAndHandlesPlannerError() async throws {
        let files = VirtualHostFiles()
        var follower = AgySideQuestionFollower()

        await files.write("side_question_cascade_ids: \"\(Self.sideOneID)\"\n", at: Self.parentAnnotationPath)
        await files.write(
            [
                Self.userStep(index: 0, text: "Explain retry"),
                Self.assistantStep(index: 1, text: "It backs off."),
            ].joined(separator: "\n") + "\n",
            at: Self.compactPath(Self.sideOneID))

        let ended = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: Self.baseDate, isCancellation: { _ in false }))
        #expect(ended.items[0].status == .idle)
        #expect(!ended.holdsActivePace)
        #expect(ended.items[0].question == "Explain retry")
        #expect(ended.items[0].answer == "It backs off.")
        #expect(ended.items[0].failure == nil)

        let restart = AgyTranscriptReducer.restartNotice
        await files.append(
            [
                #"{"step_index":2,"source":"SYSTEM","type":"CHECKPOINT","status":"DONE","created_at":"2026-12-16T10:00:02Z","content":"summary"}"#,
                #"{"step_index":3,"source":"SYSTEM","type":"EPHEMERAL_MESSAGE","status":"DONE","created_at":"2026-12-16T10:00:03Z","content":"note"}"#,
                #"{"step_index":4,"source":"SYSTEM","type":"FUTURE_STEP","status":"DONE","created_at":"2026-12-16T10:00:04Z","content":"ignored"}"#,
                #"{"step_index":5,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-16T10:00:05Z","content":\#(Self.json("<SYSTEM_MESSAGE>\n\(restart)\n</SYSTEM_MESSAGE>"))}"#,
            ].joined(separator: "\n") + "\n",
            to: Self.compactPath(Self.sideOneID))
        let stillEnded = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: Self.baseDate.addingTimeInterval(3), isCancellation: { _ in false }))
        #expect(stillEnded.items[0].status == .idle)
        #expect(!stillEnded.holdsActivePace)

        await files.append(Self.userStep(index: 6, text: "Try again") + "\n", to: Self.compactPath(Self.sideOneID))
        let running = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: Self.baseDate.addingTimeInterval(6), isCancellation: { _ in false }))
        #expect(running.items[0].status == .working)
        #expect(running.items[0].question == "Explain retry")
        #expect(running.items[0].answer == nil)

        let erroredToolPlanner =
            #"{"step_index":7,"source":"ASSISTANT","type":"PLANNER_RESPONSE","status":"ERROR","created_at":"2026-12-16T10:00:07Z","error":"quota exceeded","tool_calls":[{"name":"run_command","args":{"CommandLine":"ls"}}]}"#
        await files.append(erroredToolPlanner + "\n", to: Self.compactPath(Self.sideOneID))
        let failed = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: Self.baseDate.addingTimeInterval(9), isCancellation: { _ in false }))
        #expect(failed.items[0].status == .idle)
        #expect(!failed.holdsActivePace)
        #expect(failed.items[0].previewText == "quota exceeded")
        #expect(failed.items[0].answer == nil)
        #expect(failed.items[0].failure == "quota exceeded")

        let erroredWithContent =
            #"{"step_index":8,"source":"ASSISTANT","type":"PLANNER_RESPONSE","status":"ERROR","created_at":"2026-12-16T10:00:08Z","content":"Partial reply","error":"fallback error"}"#
        await files.append(erroredWithContent + "\n", to: Self.compactPath(Self.sideOneID))
        let failedContent = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: Self.baseDate.addingTimeInterval(12), isCancellation: { _ in false }))
        #expect(failedContent.items[0].status == .idle)
        #expect(failedContent.items[0].previewText == "Partial reply")
    }

    @Test func anErrorAfterAToolCallFailsInsteadOfAnsweringWithTheToolCommentary() async throws {
        let files = VirtualHostFiles()
        var follower = AgySideQuestionFollower()

        await files.write("side_question_cascade_ids: \"\(Self.sideOneID)\"\n", at: Self.parentAnnotationPath)
        await files.write(
            [
                Self.userStep(index: 0, text: "Why is it slow?"),
                #"{"step_index":1,"source":"ASSISTANT","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-16T10:00:01Z","content":"Let me check the logs.","tool_calls":[{"name":"run_command","args":{"CommandLine":"tail log"}}]}"#,
                Self.toolResultStep(index: 2, output: "ok"),
                #"{"step_index":3,"source":"SYSTEM","type":"ERROR_MESSAGE","status":"DONE","created_at":"2026-12-16T10:00:03Z","error":"Quota exceeded."}"#,
            ].joined(separator: "\n") + "\n",
            at: Self.compactPath(Self.sideOneID))

        let snapshot = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: Self.baseDate, isCancellation: { _ in false }))
        #expect(snapshot.items[0].status == .idle)
        #expect(snapshot.items[0].answer == nil)
        #expect(snapshot.items[0].failure == "Quota exceeded.")
    }

    @Test func theLastOfAReplyAndAnErrorDecidesHowASideQuestionEnds() async throws {
        let files = VirtualHostFiles()
        var follower = AgySideQuestionFollower()

        await files.write("side_question_cascade_ids: \"\(Self.sideOneID)\"\n", at: Self.parentAnnotationPath)
        await files.write(
            [
                Self.userStep(index: 0, text: "Why is it slow?"),
                Self.assistantStep(index: 1, text: "Disk."),
                #"{"step_index":2,"source":"SYSTEM","type":"ERROR_MESSAGE","status":"DONE","created_at":"2026-12-16T10:00:02Z","error":"Quota exceeded."}"#,
            ].joined(separator: "\n") + "\n",
            at: Self.compactPath(Self.sideOneID))
        let failed = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: Self.baseDate, isCancellation: { _ in false }))
        #expect(failed.items[0].answer == nil)
        #expect(failed.items[0].failure == "Quota exceeded.")

        await files.append(
            [
                Self.toolResultStep(index: 3, output: "retried"),
                #"{"step_index":4,"source":"ASSISTANT","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-16T10:00:04Z"}"#,
            ].joined(separator: "\n") + "\n",
            to: Self.compactPath(Self.sideOneID))
        let recovered = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: Self.baseDate.addingTimeInterval(3), isCancellation: { _ in false }))
        #expect(recovered.items[0].status == .idle)
        #expect(recovered.items[0].failure == nil)
    }

    @Test func aWakeWhileTheAnnotationIsBeingReadIsKept() async throws {
        let files = VirtualHostFiles()
        await files.write(Self.userStep(index: 0, text: "Main task") + "\n", at: Self.parentTranscriptPath)
        let hold = HoldOnce()
        let (entered, enter) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        let base = files.hostFiles()
        let held = ChatHostFiles(
            status: { path in
                if path == Self.parentAnnotationPath, await hold.take() {
                    enter.yield()
                    for await _ in released { break }
                }
                return try await base.status(path)
            },
            list: base.list, read: base.read, home: base.home)
        let engine = ChatConversationEngine(
            reference: ConversationReference(program: .agy, sessionID: Self.parentID),
            cacheKey: ChatCacheKey(hostID: UUID(), herdrSession: "", program: .agy, conversationID: Self.parentID),
            files: held,
            cache: VolatileChatTranscriptCache(),
            adapter: try #require(ChatTranscriptAdapter.standard(for: .agy)),
            now: { Self.baseDate })
        _ = await engine.open(directories: ["/home/dev/proj"], context: ChatProjectionContext(activity: .idle))

        let polling = Task { await engine.followAgySideQuestions() }
        for await _ in entered { break }
        await engine.wakeAgySideQuestions()
        release.yield()
        #expect(await polling.value == nil)

        await files.write("side_question_cascade_ids: \"\(Self.sideOneID)\"\n", at: Self.parentAnnotationPath)
        await files.write(Self.userStep(index: 0, text: "Why?") + "\n", at: Self.compactPath(Self.sideOneID))
        let snapshot = await engine.followAgySideQuestions()
        #expect(snapshot?.items.map(\.id) == [Self.sideOneID])
    }

    @Test func fullFallbackIgnoresPartialCompactFirstLineUntilNewlineArrives() async throws {
        let files = VirtualHostFiles()
        var follower = AgySideQuestionFollower()

        await files.write("side_question_cascade_ids: \"\(Self.sideOneID)\"\n", at: Self.parentAnnotationPath)
        await files.write(
            [
                Self.userStep(index: 5, text: "Full question"),
                Self.assistantStep(index: 6, text: "Full answer"),
            ].joined(separator: "\n") + "\n",
            at: Self.fullPath(Self.sideOneID))

        let initial = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: Self.baseDate, isCancellation: { _ in false }))
        #expect(initial.items[0].title == "Full question")
        #expect(initial.items[0].previewText == "Full answer")
        #expect(initial.items[0].status == .idle)

        await files.write(
            #"{"step_index":5,"source":"USER","type":"USER_INPUT""#,
            at: Self.compactPath(Self.sideOneID))
        let withPartial = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: Self.baseDate.addingTimeInterval(3), isCancellation: { _ in false }))
        #expect(withPartial.items[0].title == "Full question")
        #expect(withPartial.items[0].previewText == "Full answer")
        #expect(withPartial.items[0].status == .idle)

        await files.write(
            [
                Self.userStep(index: 5, text: "Compact question"),
                Self.assistantStep(index: 6, text: "Compact answer"),
            ].joined(separator: "\n") + "\n",
            at: Self.compactPath(Self.sideOneID))
        let switched = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: Self.baseDate.addingTimeInterval(6), isCancellation: { _ in false }))
        #expect(switched.items[0].title == "Compact question")
        #expect(switched.items[0].previewText == "Compact answer")
        #expect(switched.items[0].status == .idle)
    }

    @Test func emptyAndUndecodableTranscriptsSettleIdleAfterThreeUnchangedCaughtUpPolls() async throws {
        let files = VirtualHostFiles()
        var follower = AgySideQuestionFollower()

        await files.write(
            """
            side_question_cascade_ids: "\(Self.sideOneID)"
            side_question_cascade_ids: "\(Self.sideTwoID)"
            """,
            at: Self.parentAnnotationPath)
        await files.write("", at: Self.compactPath(Self.sideOneID))
        await files.write("not json\n", at: Self.compactPath(Self.sideTwoID))

        let poll1 = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: Self.baseDate, isCancellation: { _ in false }))
        #expect(poll1.items[0].status == .working)
        #expect(poll1.items[1].status == .working)

        let poll2 = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: Self.baseDate.addingTimeInterval(3), isCancellation: { _ in false }))
        #expect(poll2.items[0].status == .working)
        #expect(poll2.items[1].status == .working)

        let poll3 = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: Self.baseDate.addingTimeInterval(6), isCancellation: { _ in false }))
        #expect(poll3.items[0].status == .idle)
        #expect(poll3.items[1].status == .working)

        let poll4 = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: Self.baseDate.addingTimeInterval(9), isCancellation: { _ in false }))
        #expect(poll4.items[0].status == .idle)
        #expect(poll4.items[1].status == .idle)
        #expect(!poll4.holdsActivePace)

        await files.append(Self.userStep(index: 0, text: "Late start") + "\n", to: Self.compactPath(Self.sideOneID))
        let resumed = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: Self.baseDate.addingTimeInterval(12), isCancellation: { _ in false }))
        #expect(resumed.items[0].status == .working)
        #expect(resumed.holdsActivePace)
    }

    @Test func staleWorkingThreadsSettleIdlePastStuckIntervalAndResumeOnNewActivity() async throws {
        let files = VirtualHostFiles()
        var follower = AgySideQuestionFollower()

        await files.write(
            """
            side_question_cascade_ids: "\(Self.sideOneID)"
            side_question_cascade_ids: "\(Self.sideTwoID)"
            """,
            at: Self.parentAnnotationPath)
        await files.write(
            [
                Self.userStep(index: 0, text: "Run check"),
                Self.plannerToolStep(index: 1, toolName: "run_command", summary: "check"),
            ].joined(separator: "\n") + "\n",
            at: Self.compactPath(Self.sideOneID))
        await files.write(
            [
                Self.userStep(index: 0, text: "Read file"),
                Self.plannerToolStep(index: 1, toolName: "read_file", summary: "read"),
                Self.toolResultStep(index: 2, output: "ok"),
            ].joined(separator: "\n") + "\n",
            at: Self.compactPath(Self.sideTwoID))

        let stepOneTime = try #require(ISO8601DateFormatter().date(from: "2026-12-16T10:00:01Z"))
        let stepTwoTime = try #require(ISO8601DateFormatter().date(from: "2026-12-16T10:00:02Z"))

        let initial = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: stepTwoTime, isCancellation: { _ in false }))
        #expect(initial.items[0].status == .working)
        #expect(initial.items[1].status == .working)
        #expect(initial.activeCount == 2)
        #expect(initial.holdsActivePace)

        let atBoundary = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(),
                at: stepOneTime.addingTimeInterval(AgySideQuestionFollower.stuckInterval),
                isCancellation: { _ in false }))
        #expect(atBoundary.items[0].status == .working)
        #expect(atBoundary.items[1].status == .working)
        #expect(atBoundary.holdsActivePace)

        let onePastFirst = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(),
                at: stepOneTime.addingTimeInterval(AgySideQuestionFollower.stuckInterval + 0.5),
                isCancellation: { _ in false }))
        #expect(onePastFirst.items[0].status == .idle)
        #expect(onePastFirst.items[1].status == .working)
        #expect(onePastFirst.activeCount == 1)
        #expect(onePastFirst.holdsActivePace)

        let twoHoursLater = stepTwoTime.addingTimeInterval(2 * 60 * 60)
        let abandoned = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: twoHoursLater, isCancellation: { _ in false }))
        #expect(abandoned.items[0].status == .idle)
        #expect(abandoned.items[1].status == .idle)
        #expect(abandoned.activeCount == 0)
        #expect(!abandoned.holdsActivePace)

        let resumedStep = #"{"step_index":2,"source":"SYSTEM","type":"GENERIC","status":"DONE","created_at":"2026-12-16T12:00:05Z","content":"Command exited with code 0.\n\nCommand output:\ndone"}"#
        await files.append(resumedStep + "\n", to: Self.compactPath(Self.sideOneID))
        let resumedAt = try #require(ISO8601DateFormatter().date(from: "2026-12-16T12:00:06Z"))
        let resumed = try #require(
            await follower.poll(
                root: Self.root, parentID: Self.parentID, parentOffset: 10,
                files: files.hostFiles(), at: resumedAt, isCancellation: { _ in false }))
        #expect(resumed.items[0].status == .working)
        #expect(resumed.items[1].status == .idle)
        #expect(resumed.activeCount == 1)
        #expect(resumed.holdsActivePace)
    }
}

private actor HoldOnce {
    private var isArmed = true

    func take() -> Bool {
        defer { isArmed = false }
        return isArmed
    }
}
