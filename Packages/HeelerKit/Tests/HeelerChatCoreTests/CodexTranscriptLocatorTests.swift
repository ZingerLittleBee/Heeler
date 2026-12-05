import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@Suite("Codex transcript locator")
struct CodexTranscriptLocatorTests {
    private static let thread = "01a10f87-e025-7fb1-8974-8dd09937767a"
    private static let revert = "01a2b3c4-0000-7000-8000-000000000001"
    private static let sessions = "/home/dev/.codex/sessions"
    /// 2026-10-06T06:00:00Z, the day the fixture thread started.
    private static let sameDay = Date(timeIntervalSince1970: 1_791_266_400)

    private static func rolloutName(_ time: String, rollout: String? = nil, suffix: String = ".jsonl") -> String {
        "rollout-\(time)-\(thread)\(rollout.map { "_\($0)" } ?? "")\(suffix)"
    }

    private static func meta(id: String, padding: Int = 0) -> String {
        #"{"timestamp":"2026-10-06T04:45:58.783Z","type":"session_meta","payload":{"id":"\#(id)","base_instructions":"\#(String(repeating: "x", count: padding))"}}"#
            + "\n"
    }

    private static func locate(
        _ files: VirtualHostFiles, now: Date = sameDay, thread: String = thread
    ) async throws -> Result<CodexTranscriptLocation, CodexTranscriptUnavailable> {
        try await CodexTranscriptLocator(files: files.hostFiles(), now: { now })
            .locate(threadID: thread)
    }

    /// On herdr-core the root is the Agent's own `CODEX_HOME` (ADR 0034).
    @Test func aGivenRootIsWhereItLooksAndNotTheHome() async throws {
        let files = VirtualHostFiles()
        let root = "/srv/work account"
        let path = "\(root)/sessions/2026/10/06/\(Self.rolloutName("2026-10-06T12-45-25"))"
        await files.write(Self.meta(id: Self.thread), at: path)
        await files.write(
            Self.meta(id: Self.thread), at: "\(Self.sessions)/2026/10/06/\(Self.rolloutName("2026-10-06T12-45-20"))")

        let location = try await CodexTranscriptLocator(files: files.hostFiles(), now: { Self.sameDay })
            .locate(threadID: Self.thread, configRoot: root).get()

        #expect(location.segments.map(\.path) == [path])
        #expect(await files.listings.allSatisfy { $0.directory.hasPrefix(root) })
    }

    @Test func aGivenRootNeverFallsBackToTheHome() async throws {
        let files = VirtualHostFiles()
        await files.write(
            Self.meta(id: Self.thread), at: "\(Self.sessions)/2026/10/06/\(Self.rolloutName("2026-10-06T12-45-25"))")

        let found = try await CodexTranscriptLocator(files: files.hostFiles(), now: { Self.sameDay })
            .locate(threadID: Self.thread, configRoot: "/srv/empty")

        #expect(found == .failure(.notFound))
    }

    @Test func findsTheRolloutUnderItsCreationDate() async throws {
        let files = VirtualHostFiles()
        let path = "\(Self.sessions)/2026/10/06/\(Self.rolloutName("2026-10-06T12-45-25"))"
        await files.write(try ChatFixture.data("codex/probe1-rollout.jsonl"), at: path)

        let location = try await Self.locate(files).get()

        #expect(location.segments.map(\.path) == [path])
        let listing = try #require(await files.listings.first)
        #expect(listing.nameContains == Self.thread)
        #expect(listing.nameSuffixes == [".jsonl", ".jsonl.zst"])
    }

    @Test func aHostAheadOfUTCFilesItUnderTheNextDay() async throws {
        let files = VirtualHostFiles()
        let path = "\(Self.sessions)/2026/10/07/\(Self.rolloutName("2026-10-07T00-45-25"))"
        await files.write(Self.meta(id: Self.thread), at: path)

        #expect(try await Self.locate(files).get().live?.path == path)
    }

    @Test func aRevertSegmentFromAnotherDayBecomesTheLiveOne() async throws {
        let files = VirtualHostFiles()
        let base = "\(Self.sessions)/2026/10/06/\(Self.rolloutName("2026-10-06T12-45-25"))"
        let child = "\(Self.sessions)/2026/10/09/\(Self.rolloutName("2026-10-09T10-00-00", rollout: Self.revert))"
        await files.write(Self.meta(id: Self.thread), at: base)
        await files.write(Self.meta(id: Self.thread), at: child)

        let location = try await Self.locate(files, now: Date(timeIntervalSince1970: 1_791_540_000)).get()

        #expect(location.segments.map(\.path) == [base, child])
        #expect(location.live?.name.rolloutID == Self.revert)
    }

    @Test func archivedRolloutsAreFoundWhenTheDatesHoldNone() async throws {
        let files = VirtualHostFiles()
        let path = "/home/dev/.codex/archived_sessions/\(Self.rolloutName("2026-10-06T12-45-25"))"
        await files.write(Self.meta(id: Self.thread), at: path)

        #expect(try await Self.locate(files).get().live?.path == path)
    }

    @Test func aCompressedNewestSegmentIsUnreadable() async throws {
        let files = VirtualHostFiles()
        await files.write(
            Data([0x28, 0xB5, 0x2F, 0xFD]),
            at: "\(Self.sessions)/2026/10/06/\(Self.rolloutName("2026-10-06T12-45-25", suffix: ".jsonl.zst"))")

        #expect(try await Self.locate(files) == .failure(.compressed))
    }

    @Test func aPlainCopyShadowsItsCompressedTwin() async throws {
        let files = VirtualHostFiles()
        let directory = "\(Self.sessions)/2026/10/06"
        await files.write(Data([0x28]), at: "\(directory)/\(Self.rolloutName("2026-10-06T12-45-25", suffix: ".jsonl.zst"))")
        let plain = "\(directory)/\(Self.rolloutName("2026-10-06T12-45-25"))"
        await files.write(Self.meta(id: Self.thread), at: plain)

        #expect(try await Self.locate(files).get().segments.map(\.path) == [plain])
    }

    @Test func aRolloutWhoseMetaNamesAnotherThreadIsRejected() async throws {
        let files = VirtualHostFiles()
        await files.write(
            Self.meta(id: Self.revert),
            at: "\(Self.sessions)/2026/10/06/\(Self.rolloutName("2026-10-06T12-45-25"))")

        #expect(try await Self.locate(files) == .failure(.mismatched))
    }

    @Test func aPreEnvelopeRolloutOfTheThreadIsLocatedForTheReducerToRefuse() async throws {
        let files = VirtualHostFiles()
        let path = "\(Self.sessions)/2026/10/06/\(Self.rolloutName("2026-10-06T12-45-25"))"
        let line = #"{"id":"\#(Self.thread.uppercased())","timestamp":"2025-08-01T00:00:00Z","instructions":null}"#
        await files.write(line + "\n", at: path)
        #expect(try await Self.locate(files).get().segments.map(\.path) == [path])
        // The reducer reads the same line as pre-envelope and refuses it.
        let chatLine = try #require(JSONLLineFramer.lines(in: Data((line + "\n").utf8)).first)
        #expect(CodexRolloutReducer.detect(chatLine).support == .unsupported(.preEnvelope))

        await files.write(#"{"id":"\#(Self.revert)","timestamp":"2025-08-01T00:00:00Z","instructions":null}"# + "\n", at: path)
        #expect(try await Self.locate(files) == .failure(.mismatched))
    }

    @Test func aLongSessionMetaLineIsReadInGrowingPieces() async throws {
        let files = VirtualHostFiles()
        let path = "\(Self.sessions)/2026/10/06/\(Self.rolloutName("2026-10-06T12-45-25"))"
        await files.write(Self.meta(id: Self.thread, padding: 300_000), at: path)

        #expect(try await Self.locate(files).get().live?.path == path)
        let headReads = await files.reads.filter { $0.path == path }
        #expect(headReads.map(\.offset).first == 0)
        #expect(headReads.reduce(0) { $0 + $1.maxBytes } >= 300_000)
    }

    @Test func aSymlinkedRolloutIsFollowed() async throws {
        let files = VirtualHostFiles()
        let target = "/home/dev/elsewhere/rollout.jsonl"
        await files.write(Self.meta(id: Self.thread), at: target)
        let link = "\(Self.sessions)/2026/10/06/\(Self.rolloutName("2026-10-06T12-45-25"))"
        await files.symlink(link, to: target)

        #expect(try await Self.locate(files).get().live?.path == link)
    }

    @Test func nothingWrittenYetIsNotFound() async throws {
        #expect(try await Self.locate(VirtualHostFiles()) == .failure(.notFound))
    }

    @Test func otherThreadsInTheSameDirectoryAreIgnored() async throws {
        let files = VirtualHostFiles()
        let directory = "\(Self.sessions)/2026/10/06"
        await files.write(Self.meta(id: Self.revert), at: "\(directory)/rollout-2026-10-06T12-00-00-\(Self.revert).jsonl")

        #expect(try await Self.locate(files) == .failure(.notFound))
    }

    /// An Agent started with `CODEX_HOME` set to an added Account's
    /// directory files its rollouts there (#621).
    @Test func findsTheRolloutUnderAnAddedAccountsHome() async throws {
        let files = VirtualHostFiles()
        await files.setAccountDirectories(["/home/dev/.codex-work"], for: .codex)
        let path = "/home/dev/.codex-work/sessions/2026/10/06/\(Self.rolloutName("2026-10-06T12-45-25"))"
        await files.write(try ChatFixture.data("codex/probe1-rollout.jsonl"), at: path)

        #expect(try await Self.locate(files).get().live?.path == path)
    }

    @Test func anAccountsArchivedRolloutIsFound() async throws {
        let files = VirtualHostFiles()
        await files.setAccountDirectories(["/home/dev/.codex-work"], for: .codex)
        let path = "/home/dev/.codex-work/archived_sessions/\(Self.rolloutName("2026-10-06T12-45-25"))"
        await files.write(Self.meta(id: Self.thread), at: path)

        #expect(try await Self.locate(files).get().live?.path == path)
    }

    /// An Account the Host will not let Heeler read is skipped; a later
    /// Account still finds the thread.
    @Test func anUnreadableEarlierAccountDoesNotHideALaterOne() async throws {
        let files = VirtualHostFiles(home: "/u")
        await files.setAccountDirectories(["/u/account-a", "/u/account-b"], for: .codex)
        let date = "2026/10/06"
        await files.failNext(
            .list, path: "/u/account-a/sessions/\(date)", with: TransportError.hostFileUnreadable(status: 3))
        let path = "/u/account-b/sessions/\(date)/\(Self.rolloutName("2026-10-06T12-45-25"))"
        await files.write(try ChatFixture.data("codex/probe1-rollout.jsonl"), at: path)

        #expect(try await Self.locate(files).get().live?.path == path)

        // Listing may succeed even though the matching file itself is unreadable.
        let earlier = "/u/account-a/sessions/\(date)/\(Self.rolloutName("2026-10-06T12-45-25"))"
        await files.write(Self.meta(id: Self.thread), at: earlier)
        await files.failNext(.read, path: earlier, with: TransportError.hostFileUnreadable(status: 3))
        #expect(try await Self.locate(files).get().live?.path == path)

        await files.setAccountDirectories(["/u/account-a"], for: .codex)
        await files.failNext(.read, path: earlier, with: TransportError.hostFileUnreadable(status: 3))
        await #expect(throws: TransportError.hostFileUnreadable(status: 3)) { try await Self.locate(files) }
    }

    /// With nothing found anywhere, the refusal is what Chat reports.
    @Test func anUnreadableAccountIsReportedWhenNoAccountHasTheThread() async throws {
        let files = VirtualHostFiles()
        await files.setAccountDirectories(["/home/dev/.codex-work"], for: .codex)
        await files.failNext(
            .list, path: "/home/dev/.codex-work/archived_sessions", with: TransportError.hostFileUnreadable(status: 3))
        await #expect(throws: TransportError.hostFileUnreadable(status: 3)) { try await Self.locate(files) }
    }
}
