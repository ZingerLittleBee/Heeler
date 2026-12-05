import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@Suite("Claude transcript locator")
struct ClaudeTranscriptLocatorTests {
    private static let sessionID = "e951205e-24af-4a5e-baa7-3ccbebd2de2c"
    private static let cwd = "/private/tmp/heeler-tmp-chat2/probe-claude"
    private static let projects = "/home/dev/.claude/projects"

    private static func transcriptPath(key: String) -> String {
        "\(projects)/\(key)/\(sessionID).jsonl"
    }

    private static func locate(
        _ files: VirtualHostFiles, directories: [String] = [cwd], statBudget: Int = 200
    ) async throws -> Result<ClaudeTranscriptLocation, ClaudeTranscriptUnavailable> {
        var locator = ClaudeTranscriptLocator(files: files.hostFiles())
        locator.statBudget = statBudget
        return try await locator.locate(sessionID: sessionID, directories: directories)
    }

    // MARK: The Agent's own config dir

    @Test func aGivenConfigRootIsWhereItLooksAndNotTheHome() async throws {
        let files = VirtualHostFiles()
        let key = "-private-tmp-heeler-tmp-chat2-probe-claude"
        let root = "/srv/work account"
        let path = "\(root)/projects/\(key)/\(Self.sessionID).jsonl"
        await files.write(try ChatFixture.data("claude/probe2-transcript.jsonl"), at: path)
        // The Host's Default Account holds the same id, as a copied folder would.
        await files.write(try ChatFixture.data("claude/probe2-transcript.jsonl"), at: Self.transcriptPath(key: key))

        let result = try await ClaudeTranscriptLocator(files: files.hostFiles())
            .locate(sessionID: Self.sessionID, directories: [Self.cwd], configRoot: root)

        #expect(
            result == .success(
                ClaudeTranscriptLocation(
                    projectDirectory: "\(root)/projects/\(key)", transcriptPath: path, sessionID: Self.sessionID)))
        #expect(await files.statuses == [path])
    }

    @Test func aGivenConfigRootNeverFallsBackToTheHome() async throws {
        let files = VirtualHostFiles()
        let key = "-private-tmp-heeler-tmp-chat2-probe-claude"
        await files.write(try ChatFixture.data("claude/probe2-transcript.jsonl"), at: Self.transcriptPath(key: key))

        let result = try await ClaudeTranscriptLocator(files: files.hostFiles())
            .locate(sessionID: Self.sessionID, directories: [Self.cwd], configRoot: "/srv/other")

        // The check found the session running, so its file is still to come.
        #expect(result == .failure(.notWritten))
        #expect(await files.statuses.allSatisfy { $0.hasPrefix("/srv/other/") })
    }

    @Test func noConfigRootLooksUnderTheHomeAsAlways() async throws {
        let files = VirtualHostFiles()

        let result = try await ClaudeTranscriptLocator(files: files.hostFiles())
            .locate(sessionID: Self.sessionID, directories: [Self.cwd])

        #expect(result == .failure(.notFound(searchedAll: true)))
        #expect(await files.statuses.allSatisfy { $0.hasPrefix("/home/dev/.claude/") })
    }

    @Test func findsTheTranscriptUnderTheWorkingDirectoryKey() async throws {
        let files = VirtualHostFiles()
        let path = Self.transcriptPath(key: "-private-tmp-heeler-tmp-chat2-probe-claude")
        await files.write(try ChatFixture.data("claude/probe2-transcript.jsonl"), at: path)

        let result = try await Self.locate(files)

        #expect(
            result == .success(
                ClaudeTranscriptLocation(
                    projectDirectory: "\(Self.projects)/-private-tmp-heeler-tmp-chat2-probe-claude",
                    transcriptPath: path, sessionID: Self.sessionID)))
        // One stat, one head read; no listing.
        #expect(await files.listings.isEmpty)
        #expect(await files.statuses == [path])
    }

    @Test func triesTheLaunchDirectoryAfterTheCurrentOne() async throws {
        let files = VirtualHostFiles()
        let path = Self.transcriptPath(key: "-private-tmp-heeler-tmp-chat2-probe-claude")
        await files.write(try ChatFixture.data("claude/probe2-transcript.jsonl"), at: path)

        let result = try await Self.locate(files, directories: ["/home/dev/elsewhere", Self.cwd])

        #expect(try result.get().transcriptPath == path)
        #expect(await files.listings.isEmpty)
    }

    @Test func aRelocatedSessionIsFoundByScanningProjectsClosestNameFirst() async throws {
        let files = VirtualHostFiles()
        for name in ["-home-dev-a", "-private-tmp-heeler-tmp-chat2-zzz", "-var-x"] {
            await files.makeDirectory("\(Self.projects)/\(name)")
        }
        let moved = Self.transcriptPath(key: "-var-x")
        await files.write(try ChatFixture.data("claude/probe2-transcript.jsonl"), at: moved)

        let result = try await Self.locate(files)

        #expect(try result.get().transcriptPath == moved)
        let statuses = await files.statuses
        // The exact key first, then listed names by shared prefix.
        #expect(statuses.first == Self.transcriptPath(key: "-private-tmp-heeler-tmp-chat2-probe-claude"))
        #expect(statuses.dropFirst().first == Self.transcriptPath(key: "-private-tmp-heeler-tmp-chat2-zzz"))
    }

    @Test func emptyFilesAreNotTranscriptsYet() async throws {
        let files = VirtualHostFiles()
        await files.write(Data(), at: Self.transcriptPath(key: "-private-tmp-heeler-tmp-chat2-probe-claude"))

        #expect(try await Self.locate(files) == .failure(.notFound(searchedAll: true)))
    }

    @Test func aSubagentTranscriptUnderTheSessionNameIsRejected() async throws {
        let files = VirtualHostFiles()
        await files.write(
            try ChatFixture.data("claude/probe2-subagent.jsonl"),
            at: Self.transcriptPath(key: "-private-tmp-heeler-tmp-chat2-probe-claude"))

        #expect(try await Self.locate(files) == .failure(.mismatched))
    }

    @Test func aFileNamingAnotherSessionIsRejected() async throws {
        let files = VirtualHostFiles()
        await files.write(
            try ChatFixture.data("claude/probe1-transcript.jsonl"),
            at: Self.transcriptPath(key: "-private-tmp-heeler-tmp-chat2-probe-claude"))

        #expect(try await Self.locate(files) == .failure(.mismatched))
    }

    @Test func aLongKeyIsFoundByItsPrefixWhateverItsHash() async throws {
        let directory = "/home/dev/" + String(repeating: "a", count: 250)
        let prefix = try #require(ClaudeProjectKey.longKeyPrefix(forDirectory: directory))
        let files = VirtualHostFiles()
        let path = Self.transcriptPath(key: prefix + "bunhash1")
        await files.write(try ChatFixture.data("claude/probe2-transcript.jsonl"), at: path)

        let result = try await Self.locate(files, directories: [directory])

        #expect(try result.get().transcriptPath == path)
        #expect(await files.listings.first?.namePrefix == prefix)
    }

    @Test func theStatBudgetEndsTheScanWithoutClaimingAbsence() async throws {
        let files = VirtualHostFiles()
        for index in 0..<6 {
            await files.makeDirectory("\(Self.projects)/-p\(index)")
        }
        await files.write(
            try ChatFixture.data("claude/probe2-transcript.jsonl"), at: Self.transcriptPath(key: "-p5"))

        #expect(try await Self.locate(files, statBudget: 3) == .failure(.notFound(searchedAll: false)))
        #expect(try await Self.locate(files, statBudget: 20).get().transcriptPath == Self.transcriptPath(key: "-p5"))
    }

    @Test func noProjectsDirectoryMeansNothingWasWritten() async throws {
        #expect(try await Self.locate(VirtualHostFiles()) == .failure(.notFound(searchedAll: true)))
    }

    // MARK: A new session

    private static let sessionEnvironment = "/home/dev/.claude/session-env/\(sessionID)"

    /// Claude Code makes the session's `session-env` directory at its start
    /// and writes the transcript with the first message. It is looked at
    /// only once the search has found nothing.
    @Test(arguments: [false, true])
    func aStartedSessionWithNoFileIsNotWrittenYet(hasProjects: Bool) async throws {
        let files = VirtualHostFiles()
        await files.makeDirectory(Self.sessionEnvironment)
        if hasProjects {
            await files.makeDirectory("\(Self.projects)/-home-dev-a")
        }

        #expect(try await Self.locate(files) == .failure(.notWritten))
        #expect(await files.statuses.last == Self.sessionEnvironment)
    }

    /// Too many project directories to search all of: the session started
    /// here, so its file is still to come rather than somewhere unsearched.
    @Test func aStartedSessionIsNotWrittenYetWhenTheBudgetEndsTheScan() async throws {
        let files = VirtualHostFiles()
        await files.makeDirectory(Self.sessionEnvironment)
        for index in 0..<6 {
            await files.makeDirectory("\(Self.projects)/-p\(index)")
        }

        #expect(try await Self.locate(files, statBudget: 3) == .failure(.notWritten))
    }

    @Test func aFileNamingAnotherSessionOutranksAStartedSession() async throws {
        let files = VirtualHostFiles()
        await files.makeDirectory(Self.sessionEnvironment)
        await files.write(
            try ChatFixture.data("claude/probe1-transcript.jsonl"),
            at: Self.transcriptPath(key: "-private-tmp-heeler-tmp-chat2-probe-claude"))

        #expect(try await Self.locate(files) == .failure(.mismatched))
    }

    @Test func aSessionEnvironmentHeelerCannotReadIsNoSign() async throws {
        let files = VirtualHostFiles()
        await files.makeDirectory(Self.sessionEnvironment)
        await files.failNext(.status, path: Self.sessionEnvironment, with: TransportError.hostFileUnreadable(status: 3))

        #expect(try await Self.locate(files) == .failure(.notFound(searchedAll: true)))
    }

    /// A new session's file comes under a directory the Agent reports: while
    /// waiting for it, Chat stats those alone.
    @Test func searchingTheAgentsDirectoriesAloneListsNothing() async throws {
        let files = VirtualHostFiles()
        await files.makeDirectory(Self.sessionEnvironment)
        await files.makeDirectory("\(Self.projects)/-home-dev-a")
        let path = Self.transcriptPath(key: "-private-tmp-heeler-tmp-chat2-probe-claude")
        let locator = ClaudeTranscriptLocator(files: files.hostFiles())

        let missing = try await locator.locate(
            sessionID: Self.sessionID, directories: [Self.cwd], searchesEveryProject: false)

        #expect(missing == .failure(.notFound(searchedAll: false)))
        #expect(await files.statuses == [path])
        #expect(await files.listings.isEmpty)

        await files.write(try ChatFixture.data("claude/probe2-transcript.jsonl"), at: path)
        let found = try await locator.locate(
            sessionID: Self.sessionID, directories: [Self.cwd], searchesEveryProject: false)

        #expect(try found.get().transcriptPath == path)
    }

    // MARK: Claude Code Accounts

    private static let workProjects = "/home/dev/.claude-work/projects"
    private static let cwdKey = "-private-tmp-heeler-tmp-chat2-probe-claude"

    /// An Agent started with `CLAUDE_CONFIG_DIR` set to an added Account's
    /// directory files its session there (#621).
    @Test func findsTheTranscriptUnderAnAddedAccountsDirectory() async throws {
        let files = VirtualHostFiles()
        await files.setAccountDirectories(["/home/dev/.claude-work"], for: .claude)
        let path = "\(Self.workProjects)/\(Self.cwdKey)/\(Self.sessionID).jsonl"
        await files.write(try ChatFixture.data("claude/probe2-transcript.jsonl"), at: path)

        let result = try await Self.locate(files)

        #expect(
            result == .success(
                ClaudeTranscriptLocation(
                    projectDirectory: "\(Self.workProjects)/\(Self.cwdKey)", transcriptPath: path,
                    sessionID: Self.sessionID)))
        // ~/.claude's own key is tried first, then the Account's.
        #expect(await files.statuses == [Self.transcriptPath(key: Self.cwdKey), path])
    }

    @Test func aSessionStartedUnderAnAccountIsNotWrittenYet() async throws {
        let files = VirtualHostFiles()
        await files.setAccountDirectories(["/home/dev/.claude-work/"], for: .claude)
        await files.makeDirectory("/home/dev/.claude-work/session-env/\(Self.sessionID)")

        #expect(try await Self.locate(files) == .failure(.notWritten))
    }

    /// The Account file sits in the plugin's config directory; a Host
    /// without the plugin, or one whose file cannot be read, still has
    /// `~/.claude` searched.
    @Test func anUnreadableAccountFileStillSearchesTheDefaultAccount() async throws {
        let files = VirtualHostFiles()
        await files.failNext(.accounts, with: TransportError.hostFeatureUnavailable(feature: "Accounts"))
        let path = Self.transcriptPath(key: Self.cwdKey)
        await files.write(try ChatFixture.data("claude/probe2-transcript.jsonl"), at: path)

        #expect(try await Self.locate(files).get().transcriptPath == path)
    }

    @Test func eachAccountsProjectsAreScannedForARelocatedSession() async throws {
        let files = VirtualHostFiles()
        await files.setAccountDirectories(["/home/dev/.claude-work"], for: .claude)
        await files.makeDirectory("\(Self.projects)/-home-dev-a")
        let moved = "\(Self.workProjects)/-var-x/\(Self.sessionID).jsonl"
        await files.write(try ChatFixture.data("claude/probe2-transcript.jsonl"), at: moved)

        #expect(try await Self.locate(files).get().transcriptPath == moved)
    }

    @Test func anUnreadableEarlierAccountDoesNotHideALaterOne() async throws {
        let files = VirtualHostFiles()
        await files.setAccountDirectories(["/home/dev/.claude-a", "/home/dev/.claude-work"], for: .claude)
        await files.failNext(
            .status, path: "/home/dev/.claude-a/projects/\(Self.cwdKey)/\(Self.sessionID).jsonl",
            with: TransportError.hostFileUnreadable(status: 3))
        let path = "\(Self.workProjects)/\(Self.cwdKey)/\(Self.sessionID).jsonl"
        await files.write(try ChatFixture.data("claude/probe2-transcript.jsonl"), at: path)

        #expect(try await Self.locate(files).get().transcriptPath == path)
    }

    @Test func subagentPathsStayInsideTheSessionDirectory() {
        let location = ClaudeTranscriptLocation(
            projectDirectory: "\(Self.projects)/-k", transcriptPath: "\(Self.projects)/-k/s.jsonl",
            sessionID: Self.sessionID)
        #expect(
            location.subagentTranscriptPath(agentID: "a9985bf0a8b4ebbe3")
                == "\(Self.projects)/-k/\(Self.sessionID)/subagents/agent-a9985bf0a8b4ebbe3.jsonl")
        #expect(location.subagentTranscriptPath(agentID: "../x") == nil)
        #expect(location.subagentTranscriptPath(agentID: "") == nil)
    }

    @Test func workflowJournalsSitInsideTheSessionDirectory() {
        let transcript = "\(Self.projects)/-k/\(Self.sessionID).jsonl"
        let journal = ClaudeTranscriptLocation.workflowJournalPath(transcriptPath: transcript, runID: "wf_2d6c7df2-dc3")
        #expect(
            journal == "\(Self.projects)/-k/\(Self.sessionID)/subagents/workflows/wf_2d6c7df2-dc3/journal.jsonl")
        #expect(
            journal.flatMap(ClaudeTranscriptLocation.workflowRunFile(forJournalPath:))
                == "\(Self.projects)/-k/\(Self.sessionID)/workflows/wf_2d6c7df2-dc3.json")
        #expect(ClaudeTranscriptLocation.workflowJournalPath(transcriptPath: transcript, runID: "wf_../x") == nil)
        #expect(ClaudeTranscriptLocation.workflowJournalPath(transcriptPath: transcript, runID: "wf_a\u{0}b") == nil)
        #expect(ClaudeTranscriptLocation.workflowJournalPath(transcriptPath: "relative/s.jsonl", runID: "wf_1") == nil)
        #expect(ClaudeTranscriptLocation.workflowJournalPath(transcriptPath: "/x/s.json", runID: "wf_1") == nil)
        #expect(
            ClaudeTranscriptLocation.workflowRunFile(
                forJournalPath: "\(Self.projects)/-k/\(Self.sessionID)/subagents/workflows/../x/journal.jsonl") == nil)
        #expect(ClaudeTranscriptLocation.workflowRunFile(forJournalPath: "relative/subagents/workflows/wf_1/journal.jsonl") == nil)
    }
}
