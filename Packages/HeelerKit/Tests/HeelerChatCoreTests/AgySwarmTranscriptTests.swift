import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@Suite("Agy swarm transcript")
struct AgySwarmTranscriptTests {
    private static let root = "/home/dev/.gemini/antigravity-cli"
    private static let coordinatorID = "11111111-1111-4111-8111-111111111111"
    private static let workerID = "22222222-2222-4222-8222-222222222222"

    private static var coordinatorTranscriptPath: String {
        "\(root)/brain/\(coordinatorID)/.system_generated/logs/transcript_full.jsonl"
    }

    private static var swarmMembersPath: String {
        "\(root)/brain/\(coordinatorID)/.system_generated/swarm/members.json"
    }

    private static var workerCompactPath: String {
        "\(root)/brain/\(workerID)/.system_generated/logs/transcript.jsonl"
    }

    private static var workerFullPath: String {
        "\(root)/brain/\(workerID)/.system_generated/logs/transcript_full.jsonl"
    }

    private static func json(_ text: String) -> String {
        String(decoding: (try? JSONEncoder().encode(text)) ?? Data(), as: UTF8.self)
    }

    private static func numbered(_ count: Int) -> String {
        (1...count).map { "line \($0)" }.joined(separator: "\n")
    }

    private static var rosterJSON: String {
        #"""
        {
          "title": "Demo Swarm",
          "members": {
            "worker-1": {
              "conversation_id": "\#(workerID)",
              "role": "worker",
              "model": "gemini"
            }
          }
        }
        """#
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

    private static func openCoordinatorEngine(
        files: VirtualHostFiles,
        tailWindow: Int? = nil
    ) async throws -> ChatConversationEngine {
        await files.write(userStep(index: 0, text: "Start swarm") + "\n", at: coordinatorTranscriptPath)
        var adapter = try #require(ChatTranscriptAdapter.standard(for: .agy))
        if let tailWindow {
            adapter.limits.tailWindow = tailWindow
        }
        let engine = ChatConversationEngine(
            reference: ConversationReference(program: .agy, sessionID: coordinatorID),
            cacheKey: ChatCacheKey(hostID: UUID(), herdrSession: "", program: .agy, conversationID: coordinatorID),
            files: files.hostFiles(),
            cache: VolatileChatTranscriptCache(),
            adapter: adapter,
            now: { Date(timeIntervalSince1970: 1_765_880_000) })
        let snapshot = await engine.open(directories: ["/home/dev/proj"], context: ChatProjectionContext(activity: .idle))
        #expect(snapshot.phase == .following(path: coordinatorTranscriptPath))
        return engine
    }

    @Test func followerFallsBackToFullTranscriptWhenCompactIsMissingAndStaysIncremental() async throws {
        let files = VirtualHostFiles()
        let baseDate = Date(timeIntervalSince1970: 1_765_880_000)
        await files.write(Self.rosterJSON, at: Self.swarmMembersPath)
        let firstSteps = [
            Self.userStep(index: 0, text: "Inspect worker"),
            Self.plannerToolStep(index: 1, toolName: "run_command", summary: "Run unit tests"),
        ].joined(separator: "\n") + "\n"
        await files.write(firstSteps, at: Self.workerFullPath)

        var follower = AgySwarmFollower()
        let first = try #require(
            await follower.poll(
                root: Self.root, coordinatorID: Self.coordinatorID, hasSwarmHint: true,
                files: files.hostFiles(), at: baseDate, isCancellation: { _ in false }))
        let worker1 = try #require(first.members.first { $0.name == "worker-1" })
        #expect(worker1.steps == 2)
        #expect(worker1.activity == "Run unit tests")

        let moreSteps = firstSteps + Self.toolResultStep(index: 2, output: "ok") + "\n"
            + Self.assistantStep(index: 3, text: "Finished tests") + "\n"
        await files.write(moreSteps, at: Self.workerFullPath)

        let second = try #require(
            await follower.poll(
                root: Self.root, coordinatorID: Self.coordinatorID, hasSwarmHint: true,
                files: files.hostFiles(), at: baseDate.addingTimeInterval(5), isCancellation: { _ in false }))
        let updated = try #require(second.members.first { $0.name == "worker-1" })
        #expect(updated.steps == 4)
        #expect(updated.activity == nil)
    }

    @Test func followerPrefersCompactTranscriptWhenBothExist() async throws {
        let files = VirtualHostFiles()
        let baseDate = Date(timeIntervalSince1970: 1_765_880_000)
        await files.write(Self.rosterJSON, at: Self.swarmMembersPath)
        await files.write(
            Self.plannerToolStep(index: 0, toolName: "run_command", summary: "Compact summary") + "\n",
            at: Self.workerCompactPath)
        await files.write(
            Self.plannerToolStep(index: 0, toolName: "run_command", summary: "Full summary") + "\n",
            at: Self.workerFullPath)

        var follower = AgySwarmFollower()
        let snap = try #require(
            await follower.poll(
                root: Self.root, coordinatorID: Self.coordinatorID, hasSwarmHint: true,
                files: files.hostFiles(), at: baseDate, isCancellation: { _ in false }))
        let worker = try #require(snap.members.first { $0.name == "worker-1" })
        #expect(worker.activity == "Compact summary")
    }

    @Test func followerPicksUpFullTranscriptAfterInitialMissingBackoff() async throws {
        let files = VirtualHostFiles()
        let baseDate = Date(timeIntervalSince1970: 1_765_880_000)
        await files.write(Self.rosterJSON, at: Self.swarmMembersPath)

        var follower = AgySwarmFollower()
        let initial = try #require(
            await follower.poll(
                root: Self.root, coordinatorID: Self.coordinatorID, hasSwarmHint: true,
                files: files.hostFiles(), at: baseDate, isCancellation: { _ in false }))
        #expect(initial.members.first { $0.name == "worker-1" }?.steps == 0)

        await files.write(
            Self.plannerToolStep(index: 0, toolName: "run_command", summary: "Late full log") + "\n",
            at: Self.workerFullPath)
        let recovered = try #require(
            await follower.poll(
                root: Self.root, coordinatorID: Self.coordinatorID, hasSwarmHint: true,
                files: files.hostFiles(), at: baseDate.addingTimeInterval(10), isCancellation: { _ in false }))
        let worker = try #require(recovered.members.first { $0.name == "worker-1" })
        #expect(worker.steps == 1)
        #expect(worker.activity == "Late full log")
    }

    @Test func followerFallsBackToFullTranscriptOverSixteenMegabytesViaTailWindow() async throws {
        let files = VirtualHostFiles()
        let baseDate = Date(timeIntervalSince1970: 1_765_880_000)
        await files.write(Self.rosterJSON, at: Self.swarmMembersPath)

        let pad = String(repeating: "a", count: 64_000)
        var lines: [String] = []
        lines.reserveCapacity(300)
        for index in 0..<299 {
            lines.append(Self.assistantStep(index: index, text: "Step \(index) \(pad)"))
        }
        lines.append(Self.plannerToolStep(index: 299, toolName: "run_command", summary: "Tail step activity"))
        let content = lines.joined(separator: "\n") + "\n"
        #expect(content.utf8.count > (16 << 20))
        await files.write(content, at: Self.workerFullPath)

        var follower = AgySwarmFollower()
        let first = try #require(
            await follower.poll(
                root: Self.root, coordinatorID: Self.coordinatorID, hasSwarmHint: true,
                files: files.hostFiles(), at: baseDate, isCancellation: { _ in false }))
        let worker = try #require(first.members.first { $0.name == "worker-1" })
        #expect(worker.steps == 300)
        #expect(worker.activity == "Tail step activity")

        let appended = content
            + Self.toolResultStep(index: 300, output: "done") + "\n"
            + Self.assistantStep(index: 301, text: "All done") + "\n"
        await files.write(appended, at: Self.workerFullPath)
        let second = try #require(
            await follower.poll(
                root: Self.root, coordinatorID: Self.coordinatorID, hasSwarmHint: true,
                files: files.hostFiles(), at: baseDate.addingTimeInterval(5), isCancellation: { _ in false }))
        let updated = try #require(second.members.first { $0.name == "worker-1" })
        #expect(updated.steps == 302)
        #expect(updated.activity == nil)
    }

    @Test func followerFallbackUnreadableErrorDoesNotPreventReadingLaterCompactTranscript() async throws {
        let files = VirtualHostFiles()
        let baseDate = Date(timeIntervalSince1970: 1_765_880_000)
        await files.write(Self.rosterJSON, at: Self.swarmMembersPath)
        await files.write(
            Self.plannerToolStep(index: 0, toolName: "run_command", summary: "Unreadable full") + "\n",
            at: Self.workerFullPath)

        let baseFiles = files.hostFiles()
        let unreadableFullFiles = ChatHostFiles(
            status: baseFiles.status,
            list: baseFiles.list,
            read: { range in
                if range.path == Self.workerFullPath {
                    throw TransportError.hostFileUnreadable(status: 3)
                }
                return try await baseFiles.read(range)
            },
            home: baseFiles.home)

        var follower = AgySwarmFollower()
        let first = try #require(
            await follower.poll(
                root: Self.root, coordinatorID: Self.coordinatorID, hasSwarmHint: true,
                files: unreadableFullFiles, at: baseDate, isCancellation: { _ in false }))
        #expect(first.members.first { $0.name == "worker-1" }?.steps == 0)

        await files.write(
            Self.plannerToolStep(index: 0, toolName: "run_command", summary: "Recovered compact") + "\n",
            at: Self.workerCompactPath)
        let recovered = try #require(
            await follower.poll(
                root: Self.root, coordinatorID: Self.coordinatorID, hasSwarmHint: true,
                files: unreadableFullFiles, at: baseDate.addingTimeInterval(10), isCancellation: { _ in false }))
        let worker = try #require(recovered.members.first { $0.name == "worker-1" })
        #expect(worker.steps == 1)
        #expect(worker.activity == "Recovered compact")
    }

    @Test func followerSwitchesBackToCompactTranscriptWhenItAppears() async throws {
        let files = VirtualHostFiles()
        let baseDate = Date(timeIntervalSince1970: 1_765_880_000)
        await files.write(Self.rosterJSON, at: Self.swarmMembersPath)
        await files.write(
            Self.plannerToolStep(index: 0, toolName: "run_command", summary: "Full summary") + "\n",
            at: Self.workerFullPath)

        var follower = AgySwarmFollower()
        let first = try #require(
            await follower.poll(
                root: Self.root, coordinatorID: Self.coordinatorID, hasSwarmHint: true,
                files: files.hostFiles(), at: baseDate, isCancellation: { _ in false }))
        let onFull = try #require(first.members.first { $0.name == "worker-1" })
        #expect(onFull.steps == 1)
        #expect(onFull.activity == "Full summary")

        let compactLines = [
            Self.userStep(index: 0, text: "Start compact"),
            Self.plannerToolStep(index: 1, toolName: "run_command", summary: "Compact summary"),
        ].joined(separator: "\n") + "\n"
        await files.write(compactLines, at: Self.workerCompactPath)

        let switched = try #require(
            await follower.poll(
                root: Self.root, coordinatorID: Self.coordinatorID, hasSwarmHint: true,
                files: files.hostFiles(), at: baseDate.addingTimeInterval(5), isCancellation: { _ in false }))
        let onCompact = try #require(switched.members.first { $0.name == "worker-1" })
        #expect(onCompact.steps == 2)
        #expect(onCompact.activity == "Compact summary")
    }

    @Test func engineLoadsEarlierPagesForSwarmWorkerTranscript() async throws {
        let files = VirtualHostFiles()
        let lines = (0..<12).map { index in
            let body = "Step \(index): " + String(repeating: "x", count: 80)
            return index.isMultiple(of: 2)
                ? Self.userStep(index: index, text: body)
                : Self.assistantStep(index: index, text: body)
        }.joined(separator: "\n") + "\n"
        await files.write(lines, at: Self.workerFullPath)

        let engine = try await Self.openCoordinatorEngine(files: files, tailWindow: 420)
        var transcript = try await engine.agySwarmTranscript(of: Self.workerID, isWorking: false).get()
        #expect(transcript.needsOlderHistory)
        let initialCount = transcript.entries.count
        #expect(initialCount > 0)
        #expect(!transcript.entries.contains { entry in
            if case .user(let msg) = entry.content { return msg.displayText.contains("Step 0:") }
            return false
        })

        var pages = 0
        while transcript.needsOlderHistory && pages < 10 {
            transcript = try await engine.agySwarmTranscript(
                of: Self.workerID, isWorking: false, loadsEarlier: true
            ).get()
            pages += 1
        }
        #expect(!transcript.needsOlderHistory)
        #expect(transcript.entries.count > initialCount)
        #expect(transcript.entries.contains { entry in
            if case .user(let msg) = entry.content { return msg.displayText.contains("Step 0:") }
            return false
        })
    }

    @Test func engineLoadsExpandedOutputForSwarmWorkerTool() async throws {
        let files = VirtualHostFiles()
        let fullOutput = Self.numbered(100)
        let workerLines = [
            Self.userStep(index: 0, text: "Count to 100"),
            Self.plannerToolStep(index: 1, toolName: "run_command", summary: "Count"),
            Self.toolResultStep(index: 2, output: fullOutput),
        ].joined(separator: "\n") + "\n"
        await files.write(workerLines, at: Self.workerFullPath)

        let engine = try await Self.openCoordinatorEngine(files: files)
        let transcript = try await engine.agySwarmTranscript(of: Self.workerID, isWorking: false).get()
        let tool = try #require(
            transcript.entries.compactMap { entry -> ChatToolActivity? in
                guard case .tool(let activity) = entry.content else { return nil }
                return activity
            }.first)
        #expect(tool.preview?.isTruncated == true)
        #expect(tool.output != nil)

        let expanded = try await engine.agySwarmOutput(of: Self.workerID, tool: tool).get()
        #expect(expanded.preview?.isTruncated == false)
        #expect(expanded.preview?.text.contains("line 100") == true)
    }
}
