import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

/// The adapters the app reads transcripts with, run through the engine
/// against captured files and an OpenCode store.
@Suite("Chat standard adapters")
struct ChatStandardAdapterTests {
    @Test func claudeFollowsACapturedSessionAsTheReducerProjectsIt() async throws {
        let sessionID = "faf3ddf8-b1aa-44b1-8285-b062ad473e0d"
        let cwd = "/private/tmp/heeler-tmp-chat/probe-claude"
        let fixture = "claude/probe1-transcript.jsonl"
        let adapter = try #require(ChatTranscriptAdapter.standard(for: .claude))
        let files = VirtualHostFiles(home: "/Users/developer")
        let path = "/Users/developer/.claude/projects/"
            + "\(ClaudeProjectKey.key(forDirectory: cwd))/\(sessionID).jsonl"
        await files.write(try ChatFixture.data(fixture), at: path)
        let engine = ChatConversationEngine(
            reference: ConversationReference(program: .claude, sessionID: sessionID),
            cacheKey: ChatCacheKey(
                hostID: UUID(), herdrSession: "", program: .claude, conversationID: sessionID),
            files: files.hostFiles(), cache: VolatileChatTranscriptCache(), adapter: adapter,
            now: { Date() })

        let snapshot = await engine.open(
            directories: [cwd], context: ChatProjectionContext(activity: .idle))

        var reducer = ClaudeTranscriptReducer(role: .main)
        reducer.append(try ChatFixture.lines(fixture))
        let expected = reducer.transcript(ChatProjectionContext(activity: .idle))
        #expect(snapshot.phase == .following(path: path))
        #expect(snapshot.older == .reachedStart)
        #expect(!expected.entries.isEmpty)
        #expect(snapshot.transcript.entries == expected.entries)
    }

    @Test func codexFollowsACapturedRolloutAsTheReducerProjectsIt() async throws {
        let threadID = CodexProbe.probe2ID
        let fixture = "codex/probe2-rollout.jsonl"
        let adapter = try #require(ChatTranscriptAdapter.standard(for: .codex))
        let files = VirtualHostFiles(home: "/Users/developer")
        let path = Self.codexPath(threadID: threadID)
        await files.write(try ChatFixture.data(fixture), at: path)
        let engine = Self.codexEngine(threadID: threadID, files: files, adapter: adapter)

        let snapshot = await engine.open(directories: [], context: ChatProjectionContext(activity: .idle))

        var reducer = CodexRolloutReducer(rolloutID: threadID)
        reducer.append(try ChatFixture.lines(fixture))
        let expected = reducer.transcript(ChatProjectionContext(activity: .idle))
        #expect(snapshot.phase == .following(path: path))
        #expect(snapshot.older == .reachedStart)
        #expect(!expected.entries.isEmpty)
        #expect(snapshot.transcript.entries == expected.entries)
    }

    @Test func codexExplainsARolloutInAHistoryModeItCannotRead() async throws {
        let threadID = CodexProbe.probe2ID
        let adapter = try #require(ChatTranscriptAdapter.standard(for: .codex))
        let files = VirtualHostFiles(home: "/Users/developer")
        let meta = #"{"timestamp":"2026-10-06T00:00:00.000Z","type":"session_meta","payload":{"id":""#
            + threadID + #"","cwd":"/w","history_mode":"tiered"}}"#
        await files.write(Data((meta + "\n").utf8), at: Self.codexPath(threadID: threadID))
        let engine = Self.codexEngine(threadID: threadID, files: files, adapter: adapter)

        let snapshot = await engine.open(directories: [], context: ChatProjectionContext(activity: .idle))

        guard case .unavailable(.unsupportedFormat(let format)) = snapshot.phase else {
            Issue.record("expected an unsupported format, got \(snapshot.phase)")
            return
        }
        #expect(format.contains("history mode"))
    }

    /// Claude Code's list reads at most 4 MiB of earlier history by itself:
    /// a turn that opens further above the tail window waits for Load
    /// Earlier Messages, which reads on to its prompt.
    @Test func claudeLeavesALongTurnsPromptToLoadEarlierMessages() async throws {
        let adapter = try #require(ChatTranscriptAdapter.standard(for: .claude))
        let bound = try #require(adapter.limits.automaticOlderSearch)
        let session = LongClaudeTurn()
        let cwd = "/home/dev/proj"
        let path = "/Users/developer/.claude/projects/"
            + "\(ClaudeProjectKey.key(forDirectory: cwd))/\(LongClaudeTurn.sessionID).jsonl"
        let files = VirtualHostFiles(home: "/Users/developer")
        await files.write(session.text, at: path)
        let engine = ChatConversationEngine(
            reference: ConversationReference(program: .claude, sessionID: LongClaudeTurn.sessionID),
            cacheKey: ChatCacheKey(
                hostID: UUID(), herdrSession: "", program: .claude, conversationID: LongClaudeTurn.sessionID),
            files: files.hostFiles(), cache: VolatileChatTranscriptCache(), adapter: adapter, now: { Date() })
        let context = ChatProjectionContext(activity: .idle)
        let opened = await engine.open(directories: [cwd], context: context)
        try #require(opened.transcript.turns.isEmpty)
        let windowStart = try #require(opened.transcript.entries.map(\.sourceOffset).min())
        try #require(windowStart - session.promptOffset > UInt64(bound))

        var automatic = await engine.loadOlder(context: context, automatic: true)
        while automatic.older == .loading {
            automatic = await engine.loadOlder(context: context, automatic: true)
        }

        #expect(automatic.older == .available)
        #expect(automatic.olderAwaitsUser)
        #expect(!automatic.transcript.turns.map(\.firstEntryID).contains(LongClaudeTurn.prompt))

        var user = await engine.loadOlder(context: context)
        while user.older == .loading {
            user = await engine.loadOlder(context: context)
        }

        #expect(user.transcript.turns.map(\.firstEntryID).contains(LongClaudeTurn.prompt))
        #expect(!user.olderAwaitsUser)
    }

    /// OpenCode writes no file: Chat follows the session by querying its
    /// database, and shows the rows the query prints as the reducer
    /// projects them (ADR 0025).
    @Test func openCodeFollowsACapturedStore() async throws {
        let scenario = "patch"
        let store = try OpenCodeStore(scenario: scenario)
        let sessionID = try #require(try OpenCodeStoreFixture.named(scenario).sessionID).rawValue
        let adapter = try #require(ChatTranscriptAdapter.standard(for: .opencode))
        let engine = ChatConversationEngine(
            reference: ConversationReference(program: .opencode, sessionID: sessionID),
            cacheKey: ChatCacheKey(
                hostID: UUID(), herdrSession: "", program: .opencode, conversationID: sessionID),
            files: store.files, cache: VolatileChatTranscriptCache(), adapter: adapter, now: { Date() })

        let snapshot = await engine.open(directories: [], context: ChatProjectionContext(activity: .idle))

        // The probe's lines, each row at its `seq` as the record source
        // hands them on.
        var reducer = OpenCodeTranscriptReducer()
        reducer.append(
            try ChatFixture.lines("opencode/rows-\(scenario).jsonl").map { line in
                guard case .row(let row) = OpenCodeLine(line.data) else { return line }
                return ChatLine(offset: UInt64(row.seq), data: line.data)
            })
        let expected = reducer.transcript(ChatProjectionContext(activity: .idle))
        #expect(snapshot.phase == .following(path: "opencode:\(sessionID)"))
        #expect(snapshot.older == .reachedStart)
        #expect(!expected.entries.isEmpty)
        #expect(snapshot.transcript.entries == expected.entries)
        #expect(snapshot.transcript.turns == expected.turns)
        // One query read the whole session.
        #expect(await store.queries.count == 1)
    }

    @Test func antigravityFollowsACapturedConversationAsTheReducerProjectsIt() async throws {
        let conversationID = "00000000-0000-4000-8000-000000000002"
        let fixture = "agy/approvals.jsonl"
        let adapter = try #require(ChatTranscriptAdapter.standard(for: .agy))
        let files = VirtualHostFiles(home: "/Users/developer")
        let path = "/Users/developer/.gemini/antigravity-cli/brain/\(conversationID)/.system_generated/logs/transcript_full.jsonl"
        await files.write(try ChatFixture.data(fixture), at: path)
        let engine = ChatConversationEngine(
            reference: ConversationReference(program: .agy, sessionID: conversationID),
            cacheKey: ChatCacheKey(hostID: UUID(), herdrSession: "", program: .agy, conversationID: conversationID),
            files: files.hostFiles(), cache: VolatileChatTranscriptCache(), adapter: adapter, now: { Date() })

        let snapshot = await engine.open(directories: [], context: ChatProjectionContext(activity: .idle))

        var reducer = AgyTranscriptReducer()
        reducer.append(try ChatFixture.lines(fixture))
        let expected = reducer.transcript(ChatProjectionContext(activity: .idle))
        #expect(snapshot.phase == .following(path: path))
        #expect(snapshot.older == .reachedStart)
        #expect(!expected.entries.isEmpty)
        #expect(snapshot.transcript.entries == expected.entries)
        #expect(snapshot.transcript.turns == expected.turns)
    }

    @Test func agyReducerSurfacesTruncationNoticeForShortenedProseButNotMediaOnlyStripping() throws {
        var reducer = AgyTranscriptReducer()

        // Step 0: USER_INPUT where only media base64 "data" was stripped -> complete prompt, no notice.
        let mediaUserJSON =
            #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","content":"<USER_REQUEST>\nCheck screenshot\n</USER_REQUEST>","media":[{"mime_type":"image/png","data":""}]}"#
        let mediaUserLine = ChatLine(
            offset: 0, length: mediaUserJSON.utf8.count + 4096, data: Data(mediaUserJSON.utf8), shortenedKeys: ["data"])

        // Step 1: PLANNER_RESPONSE where only media "data" was stripped -> verbatim prose, no notice.
        let mediaReplyJSON =
            #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","content":"Looks **clean**."}"#
        let mediaReplyLine = ChatLine(
            offset: 5_000, length: mediaReplyJSON.utf8.count + 4096, data: Data(mediaReplyJSON.utf8), shortenedKeys: ["data"])

        // Step 2: USER_INPUT whose "content" was shortened before </USER_REQUEST> -> ellipsis + notice, not recorded as complete prompt.
        let cutUserJSON =
            #"{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","content":"<USER_REQUEST>\nLong prompt cut mid-sen"}"#
        let cutUserLine = ChatLine(
            offset: 10_000, length: 4_000, data: Data(cutUserJSON.utf8), shortenedKeys: ["content"])

        // Step 3: PLANNER_RESPONSE whose "content" was shortened mid-code-fence -> closes fence, appends ellipsis, and emits notice.
        let cutReplyJSON =
            #"{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","content":"Here is the fix:\n```swift\nlet x = 1"}"#
        let cutReplyLine = ChatLine(
            offset: 15_000, length: 4_000, data: Data(cutReplyJSON.utf8), shortenedKeys: ["content"])

        reducer.append([mediaUserLine, mediaReplyLine, cutUserLine, cutReplyLine])
        let transcript = reducer.transcript(ChatProjectionContext(activity: .idle))

        // Step 0 & Step 1: clean, no truncation notices.
        #expect(transcript.recordedPrompts.map(\.text) == ["Check screenshot"])
        #expect(transcript.entries.contains {
            $0.id == ChatEntryID("agy:0") && $0.content == .user(ChatUserMessage(text: "Check screenshot", imageCount: 1))
        })
        #expect(!transcript.entries.contains { $0.id == ChatEntryID("agy:0:truncated") })
        #expect(transcript.entries.contains {
            $0.id == ChatEntryID("agy:1:text") && $0.content == .assistant(ChatAssistantMessage(text: "Looks **clean**."))
        })
        #expect(!transcript.entries.contains { $0.id == ChatEntryID("agy:1:truncated") })

        // Step 2: shortened USER_INPUT appends ellipsis and emits truncation notice.
        #expect(transcript.entries.contains {
            $0.id == ChatEntryID("agy:2") && $0.content == .user(ChatUserMessage(text: "Long prompt cut mid-sen…"))
        })
        #expect(transcript.entries.contains {
            if case .notice(let notice) = $0.content {
                return $0.id == ChatEntryID("agy:2:truncated") && notice.kind == .system
            }
            return false
        })

        // Step 3: shortened PLANNER_RESPONSE closes unclosed fence, appends ellipsis, and emits truncation notice.
        let cutReplyEntry = try #require(transcript.entries.first { $0.id == ChatEntryID("agy:3:text") })
        if case .assistant(let message) = cutReplyEntry.content {
            #expect(message.text == "Here is the fix:\n```swift\nlet x = 1\n```\n\n…")
        } else {
            Issue.record("expected assistant entry for shortened planner response")
        }
        #expect(transcript.entries.contains {
            if case .notice(let notice) = $0.content {
                return $0.id == ChatEntryID("agy:3:truncated") && notice.kind == .system
            }
            return false
        })
    }

    @Test func eachProgramComparesEchoesTheWayItRecordsPrompts() throws {
        let claude = try #require(ChatTranscriptAdapter.standard(for: .claude))
        let codex = try #require(ChatTranscriptAdapter.standard(for: .codex))
        let grok = try #require(ChatTranscriptAdapter.standard(for: .grok))
        let agy = try #require(ChatTranscriptAdapter.standard(for: .agy))
        // Antigravity CLI trims the space Chat adds, and in plan mode
        // records the prompt after `/plan `.
        #expect(agy.echoKey("Fix it\r\nplease ") == agy.echoKey("/plan Fix it\nplease"))
        #expect(agy.echoClockStopsWhileWorking)
        #expect(claude.echoKey("Fix it\r\nplease ") == "Fix it\nplease")
        #expect(codex.echoKey("Fix \u{1B}[31mit\u{1B}[0m\r\nplease ") == "Fix it\nplease")
        // Grok Build records the space Chat adds, and a prompt sent while it
        // works only once that prompt's turn starts.
        #expect(grok.echoKey("Fix it\r\nplease ") == "Fix it\nplease")
        #expect(grok.echoClockStopsWhileWorking)
        #expect(!claude.echoClockStopsWhileWorking && !codex.echoClockStopsWhileWorking)
    }

    /// A Claude Code session in the compact JSON it writes: one short turn,
    /// then one whose 32 Bash calls each returned 200 KB, still running.
    /// The long turn's prompt starts 6.4 MB from the end of the file.
    private struct LongClaudeTurn {
        static let sessionID = "0b7c8d2e-5f41-4a6b-9c3d-2e1f0a9b8c7d"
        static let prompt = ChatEntryID("user:p1")

        private(set) var text = ""
        /// Where the long turn's prompt line starts.
        private(set) var promptOffset: UInt64 = 0
        private var parent = "null"

        init() {
            record("user", "p0", #""message":{"role":"user","content":"Hello"},"promptSource":"typed","origin":{"kind":"human"}"#)
            record("assistant", "a0", #""message":{"id":"m0","role":"assistant","content":[{"type":"text","text":"Hi."}]},"apiBlockIndex":0"#)
            record("system", "t0", #""subtype":"turn_duration","durationMs":900"#)
            promptOffset = UInt64(text.utf8.count)
            record(
                "user", "p1",
                #""message":{"role":"user","content":"Print every log in full"},"promptSource":"typed","origin":{"kind":"human"}"#)
            let output = String(repeating: "=", count: 200_000)
            for call in 0..<32 {
                record(
                    "assistant", "c\(call)",
                    #""message":{"id":"m\#(call + 1)","role":"assistant","content":[{"type":"tool_use","id":"toolu_\#(call)","name":"Bash","input":{"command":"cat log\#(call).txt"}}]},"apiBlockIndex":0"#)
                record(
                    "user", "r\(call)",
                    #""message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_\#(call)","content":"\#(output)"}]},"toolUseResult":{"stdout":"","stderr":"","interrupted":false}"#)
            }
        }

        private mutating func record(_ type: String, _ uuid: String, _ fields: String) {
            text += #"{"type":"\#(type)","uuid":"\#(uuid)","parentUuid":\#(parent),\#(fields)}"# + "\n"
            parent = #""\#(uuid)""#
        }
    }

    /// A scratch OpenCode store built from a captured one, queried the way a
    /// Host's is. Only queries reach it: there are no files to read.
    private actor OpenCodeStore {
        private let harness: OpenCodeSQLiteHarness
        private(set) var queries: [OpenCodeQuery] = []

        init(scenario: String) throws {
            harness = try OpenCodeSQLiteHarness(scenario: scenario)
        }

        func response(_ query: OpenCodeQuery) throws -> OpenCodeQueryResponse {
            queries.append(query)
            return try harness.response(query)
        }

        nonisolated var files: ChatHostFiles {
            let none = TransportError.hostFeatureUnavailable(feature: "Files")
            return ChatHostFiles(
                status: { _ in throw none }, list: { _ in throw none }, read: { _ in throw none },
                home: { throw none }, queryOpenCode: { try await self.response($0) })
        }
    }

    private static func codexPath(threadID: String) -> String {
        "/Users/developer/.codex/sessions/2026/10/06/rollout-2026-10-06T05-55-29-\(threadID).jsonl"
    }

    private static func codexEngine(
        threadID: String, files: VirtualHostFiles, adapter: ChatTranscriptAdapter
    ) -> ChatConversationEngine {
        ChatConversationEngine(
            reference: ConversationReference(program: .codex, sessionID: threadID),
            cacheKey: ChatCacheKey(
                hostID: UUID(), herdrSession: "", program: .codex, conversationID: threadID),
            files: files.hostFiles(), cache: VolatileChatTranscriptCache(), adapter: adapter,
            now: { Date() })
    }
}
