import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@Suite("Antigravity CLI transcript locator")
struct AgyTranscriptLocatorTests {
    private static let id = "00000000-0000-4000-8000-000000000001"
    private static let subagentID = "00000000-0000-4000-8000-000000000002"
    private static let nestedSubagentID = "00000000-0000-4000-8000-000000000003"
    private static let root = "/home/dev/.gemini/antigravity-cli"
    private static let line = #"{"step_index": 0, "source": "USER_EXPLICIT", "type": "USER_INPUT", "status": "DONE"}"# + "\n"

    private static func subagentLine(stepIndex: Int = 0, sender: String, prompt: String = "task") -> String {
        #"{"step_index":\#(stepIndex),"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-11-12T18:23:33Z","content":"The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n\n<SYSTEM_MESSAGE>\n[Message] timestamp=2026-11-12T18:23:33Z sender=\#(sender) priority=MESSAGE_PRIORITY_HIGH content=\#(prompt)"}"#
            + "\n"
    }

    private static let sdkReminderLine =
        #"{"step_index":0,"source":"SYSTEM_SDK","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-11-12T17:27:05Z","content":"The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n\n<SYSTEM_MESSAGE>\nThis is a periodic system reminder."}"#
        + "\n"

    private static func transcriptPath(root: String = root, id: String = id) -> String {
        "\(root)/brain/\(id)/.system_generated/logs/transcript_full.jsonl"
    }

    private static func locate(
        _ files: VirtualHostFiles, sessionID: String = id, configRoot: String? = nil
    ) async throws -> Result<String, AgyTranscriptLocator.Failure> {
        try await AgyTranscriptLocator(files: files.hostFiles()).locate(sessionID: sessionID, configRoot: configRoot)
    }

    /// The folder is named for the id, so the lookup is two stats and no
    /// listing.
    @Test func findsTheFullTranscriptDirectly() async throws {
        let files = VirtualHostFiles()
        let path = Self.transcriptPath()
        await files.write(Self.line, at: path)
        await files.write(Self.line, at: "\(Self.root)/brain/\(Self.id)/.system_generated/logs/transcript.jsonl")

        #expect(try await Self.locate(files) == .success(path))
        #expect(await files.statuses == ["\(Self.root)/brain/\(Self.id)", path])
    }

    /// The id as herdr may report it, in uppercase, names the folder agy
    /// wrote in lowercase.
    @Test func anUppercaseIDFindsTheFolder() async throws {
        let files = VirtualHostFiles()
        let path = Self.transcriptPath()
        await files.write(Self.line, at: path)

        #expect(try await Self.locate(files, sessionID: Self.id.uppercased()) == .success(path))
    }

    /// The folder can be there before the first message brings the file.
    @Test func aFolderWithoutItsTranscriptIsNotWrittenYet() async throws {
        let files = VirtualHostFiles()
        await files.makeDirectory("\(Self.root)/brain/\(Self.id)/scratch")
        #expect(try await Self.locate(files) == .failure(.notWritten))

        await files.write("", at: Self.transcriptPath())
        #expect(try await Self.locate(files) == .failure(.notWritten))
    }

    @Test func nothingUnderTheRootIsNotFound() async throws {
        #expect(try await Self.locate(VirtualHostFiles()) == .failure(.notFound))
    }

    /// Only a UUID becomes a path.
    @Test(arguments: ["../x", "not-an-id", "", "00000000-0000-4000-8000-000000000001/../.."])
    func aValueThatIsNotAnIDIsNotLookedFor(value: String) async throws {
        let files = VirtualHostFiles()
        #expect(try await Self.locate(files, sessionID: value) == .failure(.notFound))
        #expect(await files.statuses.isEmpty)
    }

    // MARK: Accounts

    @Test func findsTheConversationUnderAnAddedAccount() async throws {
        let files = VirtualHostFiles()
        await files.setAccountDirectories(["/home/dev/agy-work/"], for: .antigravity)
        let path = Self.transcriptPath(root: "/home/dev/agy-work")
        await files.write(Self.line, at: path)

        #expect(try await Self.locate(files) == .success(path))
    }

    @Test func anUnreadableDefaultRootDoesNotHideAnAccount() async throws {
        let files = VirtualHostFiles()
        await files.setAccountDirectories(["/home/dev/agy-work"], for: .antigravity)
        await files.failNext(
            .status, path: "\(Self.root)/brain/\(Self.id)", with: TransportError.hostFileUnreadable(status: 3))
        let path = Self.transcriptPath(root: "/home/dev/agy-work")
        await files.write(Self.line, at: path)

        #expect(try await Self.locate(files) == .success(path))
    }

    @Test func aGivenRootLeavesTheOthersUnsearched() async throws {
        let files = VirtualHostFiles()
        await files.setAccountDirectories(["/home/dev/agy-work"], for: .antigravity)
        await files.write(Self.line, at: Self.transcriptPath())
        await files.write(Self.line, at: Self.transcriptPath(root: "/home/dev/agy-work"))

        #expect(try await Self.locate(files, configRoot: "/srv/agy") == .failure(.notFound))
        let given = Self.transcriptPath(root: "/srv/agy")
        await files.write(Self.line, at: given)
        #expect(try await Self.locate(files, configRoot: "/srv/agy") == .success(given))
    }

    /// An Account's directory holds agy's `brain` folder.
    @Test func anAccountIsADirectoryWithABrainFolder() {
        #expect(SupportedAgentKind.antigravity.accountMarkers.map(\.label) == ["a brain folder"])
        #expect(SupportedAgentKind.antigravity.configDirectoryVariable == nil)
    }

    // MARK: Subagents

    /// herdr's `PreInvocation` hook reports a subagent's own `conversationId`
    /// while the terminal stays in the top-level conversation. Locating walks
    /// `sender=<id>` in the opening `SYSTEM_MESSAGE` steps up to the root.
    @Test func aSubagentSessionFollowsTheParentChainToTheRootConversation() async throws {
        let files = VirtualHostFiles()
        let rootPath = Self.transcriptPath(id: Self.id)
        await files.write(Self.line, at: rootPath)
        await files.write(
            Self.sdkReminderLine + Self.subagentLine(stepIndex: 1, sender: Self.id),
            at: Self.transcriptPath(id: Self.subagentID))
        let longPrompt = String(repeating: "x", count: 8_192)
        await files.write(
            Self.subagentLine(sender: Self.subagentID, prompt: longPrompt),
            at: Self.transcriptPath(id: Self.nestedSubagentID))

        #expect(try await Self.locate(files, sessionID: Self.subagentID) == .success(rootPath))
        #expect(try await Self.locate(files, sessionID: Self.nestedSubagentID) == .success(rootPath))
        #expect(AgyTranscriptLocator.sessionID(ofTranscript: rootPath) == Self.id)
    }

    /// A top-level conversation starts with `USER_INPUT`, so a subagent reply
    /// recorded later in its first 4 KiB does not make the root look like a
    /// subagent of its own child.
    @Test func aRootConversationThatReceivesASubagentReplyStaysAtTheRoot() async throws {
        let files = VirtualHostFiles()
        let rootPath = Self.transcriptPath(id: Self.id)
        await files.write(
            Self.line + Self.subagentLine(stepIndex: 1, sender: Self.subagentID, prompt: "done"),
            at: rootPath)
        await files.write(
            Self.subagentLine(sender: Self.id),
            at: Self.transcriptPath(id: Self.subagentID))

        #expect(try await Self.locate(files, sessionID: Self.id) == .success(rootPath))
        #expect(try await Self.locate(files, sessionID: Self.subagentID) == .success(rootPath))
    }

    /// A subagent whose parent transcript is missing or cyclic never falls
    /// back to showing the subagent's own transcript as the conversation.
    @Test func aSubagentWithoutAReachableRootIsNotFound() async throws {
        let files = VirtualHostFiles()
        await files.write(
            Self.subagentLine(sender: Self.id),
            at: Self.transcriptPath(id: Self.subagentID))
        #expect(try await Self.locate(files, sessionID: Self.subagentID) == .failure(.notFound))

        await files.write(
            Self.subagentLine(sender: Self.subagentID),
            at: Self.transcriptPath(id: Self.id))
        #expect(try await Self.locate(files, sessionID: Self.subagentID) == .failure(.notFound))
    }

    @Test func parentDetectionToleratesReorderedKeysEscapedTagsAndLongHeadTruncation() throws {
        // Alphabetically sorted keys where "content" precedes "type":"SYSTEM_MESSAGE".
        let reordered =
            #"{"content":"The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n\n<SYSTEM_MESSAGE>\n[Message] timestamp=2026-11-12T18:23:33Z sender=\#(Self.id) priority=MESSAGE_PRIORITY_HIGH content=You have just started. Your assignment","created_at":"2026-11-12T18:23:33Z","source":"SYSTEM","status":"DONE","step_index":0,"type":"SYSTEM_MESSAGE"}"#
            + "\n"
        #expect(AgyTranscriptLocator.parentSessionID(inHead: Data(reordered.utf8)) == Self.id)

        // Go-style \u003c / \u003e JSON escaping with "content" before "type".
        let escaped =
            #"{"content": "The following is a \u003cSYSTEM_MESSAGE\u003e not actually sent by the user.\n\n\u003cSYSTEM_MESSAGE\u003e\n[Message] timestamp=2026-11-12T18:23:33Z sender=\#(Self.id) priority=MESSAGE_PRIORITY_HIGH content=task", "type": "SYSTEM_MESSAGE"}"#
            + "\n"
        #expect(AgyTranscriptLocator.parentSessionID(inHead: Data(escaped.utf8)) == Self.id)

        // Head-truncated >16 KiB line where "content" precedes "type" so "type" was cut off past the 16 KiB boundary.
        let hugePrompt = String(repeating: "x", count: 20_000)
        let hugeReordered =
            #"{"content":"The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n\n<SYSTEM_MESSAGE>\n[Message] timestamp=2026-11-12T18:23:33Z sender=\#(Self.id) priority=MESSAGE_PRIORITY_HIGH content=\#(hugePrompt)","type":"SYSTEM_MESSAGE"}"#
            + "\n"
        let truncatedHead = Data(hugeReordered.utf8.prefix(16 << 10))
        #expect(AgyTranscriptLocator.parentSessionID(inHead: truncatedHead) == Self.id)

        // A USER_INPUT whose prompt quotes a SYSTEM_MESSAGE envelope and "type":"SYSTEM_MESSAGE" is never treated as a subagent.
        let quotedUserInput =
            #"{"content":"<USER_REQUEST>\nWhy did \"type\":\"SYSTEM_MESSAGE\" fail on:\n<SYSTEM_MESSAGE>\n[Message] timestamp=2026-11-12T18:23:33Z sender=\#(Self.id) content=hi\n</USER_REQUEST>","step_index":0,"type":"USER_INPUT"}"#
            + "\n"
        #expect(AgyTranscriptLocator.parentSessionID(inHead: Data(quotedUserInput.utf8)) == nil)
    }

    // MARK: Engine

    private static func open(
        _ files: VirtualHostFiles, sessionMayPrecedeItsStore: Bool = false
    ) async -> ChatConversationSnapshot {
        let engine = ChatConversationEngine(
            reference: ConversationReference(program: .agy, sessionID: id),
            cacheKey: ChatCacheKey(hostID: UUID(), herdrSession: "", program: .agy, conversationID: id),
            files: files.hostFiles(), cache: VolatileChatTranscriptCache(), adapter: NumberedChatReducer.adapter(),
            sessionMayPrecedeItsStore: sessionMayPrecedeItsStore)
        return await engine.open(directories: ["/home/dev/proj"], context: ChatProjectionContext(activity: .idle))
    }

    @Test func theEngineFollowsTheTranscriptTheLocatorFinds() async throws {
        let files = VirtualHostFiles()
        let path = Self.transcriptPath()
        await files.write(NumberedChatReducer.lines(0..<2), at: path)

        let found = await Self.open(files)

        #expect(found.phase == .following(path: path))
        #expect(found.transcript.entries.map(\.id.rawValue) == ["n-0", "n-1"])
    }

    /// A folder without its file is a conversation still to start; no
    /// folder at all is one the Host does not have, unless the Agent's own
    /// evidence named the id before its first message.
    @Test func theEngineWaitsForAFirstMessage() async throws {
        let files = VirtualHostFiles()
        #expect(await Self.open(files).phase == .unavailable(.notFound(searchedAll: true)))
        #expect(
            await Self.open(files, sessionMayPrecedeItsStore: true).phase
                == .unavailable(.awaitingFirstMessage(.agy)))

        await files.makeDirectory("\(Self.root)/brain/\(Self.id)")
        #expect(await Self.open(files).phase == .unavailable(.awaitingFirstMessage(.agy)))
    }
}
