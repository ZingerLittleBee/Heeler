import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@Suite("Transcript follower")
struct TranscriptFollowerTests {
    private static let path = "/home/dev/.claude/projects/-k/s.jsonl"

    /// Small limits so a few hundred bytes exercise every boundary.
    private static let limits = TranscriptFollower.Limits(
        tailWindow: 64, readChunk: 16, pollBudget: 1_024, olderPage: 32, maximumOlderPage: 128,
        lineStartSearch: 1_024, anchorLength: 8, headLength: 32, lineCap: 4_096, prefixCap: 16)

    private static func lines(_ range: Range<Int>) -> String {
        range.map { #"{"n":\#($0)}"# + "\n" }.joined()
    }

    private static func texts(_ lines: [ChatLine]) -> [String] {
        lines.map { String(decoding: $0.data, as: UTF8.self) }
    }

    private static func expected(_ range: Range<Int>) -> [String] {
        range.map { #"{"n":\#($0)}"# }
    }

    private static func makeFollower(_ text: String) async throws -> (TranscriptFollower, VirtualHostFiles, [ChatLine]) {
        let files = VirtualHostFiles()
        await files.write(text, at: path)
        var follower = TranscriptFollower(path: path, limits: limits)
        let opened = try #require(try await follower.open(files.hostFiles()))
        return (follower, files, opened)
    }

    @Test func aSmallFileOpensWhole() async throws {
        let (follower, _, opened) = try await Self.makeFollower(Self.lines(0..<4))

        #expect(Self.texts(opened) == Self.expected(0..<4))
        #expect(follower.windowStart == 0)
        #expect(!follower.hasOlder)
    }

    @Test func aLargeFileOpensAtItsTailWithoutTheCutLine() async throws {
        let text = Self.lines(0..<30)
        let (follower, _, opened) = try await Self.makeFollower(text)

        // The window starts mid-line; that fragment is dropped.
        let texts = Self.texts(opened)
        #expect(texts.last == #"{"n":29}"#)
        #expect(Self.expected(0..<30).suffix(texts.count) == ArraySlice(texts))
        #expect(texts.count < 30)
        #expect(follower.hasOlder)
        #expect(follower.windowStart == opened.first?.offset)
    }

    @Test func anUnchangedFileCostsOneStat() async throws {
        var (follower, files, _) = try await Self.makeFollower(Self.lines(0..<4))
        await files.clearRecords()

        #expect(try await follower.poll(files.hostFiles()) == .unchanged)
        #expect(await files.reads.isEmpty)
        #expect(await files.statuses == [Self.path])
    }

    @Test func appendedLinesArriveOnceComplete() async throws {
        var (follower, files, _) = try await Self.makeFollower(Self.lines(0..<4))

        await files.append(#"{"n":4}"# + "\n" + #"{"n":"#, to: Self.path)
        #expect(try await follower.poll(files.hostFiles()) == .appended([
            ChatLine(offset: 32, data: Data(#"{"n":4}"#.utf8)),
        ]))

        await files.append("5}\n", to: Self.path)
        guard case .appended(let lines) = try await follower.poll(files.hostFiles()) else {
            Issue.record("expected appended lines")
            return
        }
        #expect(Self.texts(lines) == [#"{"n":5}"#])
        #expect(lines.first?.offset == 40)
    }

    @Test func aBacklogLongerThanOnePollOpensAtTheTail() async throws {
        var (follower, files, _) = try await Self.makeFollower(Self.lines(0..<4))
        let backlogStart = UInt64(Self.lines(0..<4).utf8.count)
        await files.append(Self.lines(4..<200), to: Self.path)
        await files.clearRecords()

        guard case .skippedAhead(let lines) = try await follower.poll(files.hostFiles()) else {
            Issue.record("expected the tail of the same file")
            return
        }
        let texts = Self.texts(lines)
        #expect(texts.last == #"{"n":199}"#)
        #expect(Self.expected(0..<200).suffix(texts.count) == ArraySlice(texts))
        #expect(!follower.hasUnreadRecords)
        // The skipped records are older history; only the head and the
        // tail were read.
        #expect(follower.hasOlder)
        let size = UInt64(Self.lines(0..<200).utf8.count)
        #expect(await files.reads.allSatisfy { $0.offset < 32 || $0.offset >= size - 64 })
        #expect(try #require(follower.windowStart) > backlogStart)
    }

    @Test func shortReadsGiveTheSameLines() async throws {
        let files = VirtualHostFiles()
        await files.write(Self.lines(0..<30), at: Self.path)
        await files.setReadLimit(5)
        var follower = TranscriptFollower(path: Self.path, limits: Self.limits)
        let opened = try #require(try await follower.open(files.hostFiles()))

        let (_, _, reference) = try await Self.makeFollower(Self.lines(0..<30))
        #expect(opened == reference)

        await files.append(Self.lines(30..<33), to: Self.path)
        #expect(try await follower.poll(files.hostFiles()) == .appended(
            JSONLLineFramer.lines(in: Data(Self.lines(30..<33).utf8), startOffset: UInt64(Self.lines(0..<30).utf8.count))))
    }

    @Test func aTouchWithoutNewBytesChecksTheAnchorOnly() async throws {
        var (follower, files, _) = try await Self.makeFollower(Self.lines(0..<4))
        let original = try #require(await files.contents(of: Self.path))
        await files.write(original, at: Self.path)
        await files.clearRecords()

        #expect(try await follower.poll(files.hostFiles()) == .unchanged)
        let reads = await files.reads
        #expect(reads.map(\.offset) == [24])
        #expect(reads.map(\.maxBytes) == [8])
    }

    @Test func aChangedPollAsksForExactlyTheNewBytesWithoutTheSize() async throws {
        var (follower, files, _) = try await Self.makeFollower(Self.lines(0..<30))
        await files.clearRecords()
        await files.append(Self.lines(30..<33), to: Self.path)
        let oldEnd = UInt64(Self.lines(0..<30).utf8.count)
        let end = UInt64(Self.lines(0..<33).utf8.count)

        _ = try await follower.poll(files.hostFiles())
        let reads = await files.reads
        #expect(!reads.isEmpty)
        #expect(reads.allSatisfy { $0.maxBytes <= 16 })
        #expect(reads.first?.skipFileSize == true)
        #expect(reads.first?.offset == oldEnd - 8)
        var position = oldEnd - 8
        for read in reads {
            #expect(read.offset == position)
            position += UInt64(read.maxBytes)
        }
        #expect(position == end)
    }

    @Test func aChangedPollReportsMissingDirectlyWhenTheFileVanishesBeforeRead() async throws {
        var (follower, virtualFiles, _) = try await Self.makeFollower(Self.lines(0..<4))
        let files = virtualFiles
        await files.clearRecords()
        await files.append(Self.lines(4..<6), to: Self.path)
        let baseFiles = files.hostFiles()
        let wrapped = ChatHostFiles(
            status: baseFiles.status,
            list: baseFiles.list,
            read: { range in
                await files.remove(Self.path)
                return try await baseFiles.read(range)
            },
            home: baseFiles.home,
            accountDirectories: baseFiles.accountDirectories)

        #expect(try await follower.poll(wrapped) == .missing)
        #expect(await files.statuses.count == 1)
    }

    @Test func headsAgreeOnlyOverSharedBytes() {
        #expect(TranscriptFollower.sameStart(Data("abcd".utf8), Data("ab".utf8)))
        #expect(!TranscriptFollower.sameStart(Data("abcd".utf8), Data("abx".utf8)))
        #expect(!TranscriptFollower.sameStart(Data(), Data("ab".utf8)))
        #expect(!TranscriptFollower.sameStart(nil, Data("ab".utf8)))
    }

    @Test func anInPlaceShrinkReloadsTheTailKeepingIdentity() async throws {
        var (follower, files, _) = try await Self.makeFollower(Self.lines(0..<4))
        // Claude rewrites a transcript to drop a record: same head, shorter.
        await files.write(Self.lines(0..<2), at: Self.path)

        #expect(try await follower.poll(files.hostFiles()) == .reset(
            JSONLLineFramer.lines(in: Data(Self.lines(0..<2).utf8)), replaced: false))
    }

    @Test func aDifferentFileUnderTheSameNameIsReplaced() async throws {
        var (follower, files, _) = try await Self.makeFollower(Self.lines(0..<4))
        await files.write(Self.lines(100..<108), at: Self.path)

        guard case .reset(let lines, replaced: true) = try await follower.poll(files.hostFiles()) else {
            Issue.record("expected a replaced reset")
            return
        }
        #expect(Self.texts(lines).last == #"{"n":107}"#)
    }

    @Test func aRewriteThatGrowsTheFileFailsTheAnchor() async throws {
        var (follower, files, _) = try await Self.makeFollower(Self.lines(0..<8))
        // A dropped record shifts every later byte, the anchor included.
        await files.write(Self.lines(0..<5) + Self.lines(6..<10), at: Self.path)

        guard case .reset(let lines, replaced: false) = try await follower.poll(files.hostFiles()) else {
            Issue.record("expected an in-place reset")
            return
        }
        #expect(Self.texts(lines).last == #"{"n":9}"#)
        #expect(!Self.texts(lines).contains(#"{"n":5}"#))
    }

    @Test func aSameSizeRewriteWithANewTimeIsCaught() async throws {
        var (follower, files, _) = try await Self.makeFollower(Self.lines(0..<8))
        await files.write(Self.lines(0..<7) + #"{"n":9}"# + "\n", at: Self.path)

        guard case .reset(_, replaced: false) = try await follower.poll(files.hostFiles()) else {
            Issue.record("expected an in-place reset")
            return
        }
    }

    /// Oh My Pi's fixed-width title slot, then its session header: the
    /// shapes an atomic rewrite left behind in a live 18.11.1 session.
    private static func ompFile(session: String, titled: Bool, body: [String]) -> String {
        let slot = #"{"type":"title","v":1,"title":"Echo","source":"auto","pad":"\#(String(repeating: " ", count: 40))"}"#
        let title = titled ? #","title":"Echo","titleSource":"auto""# : ""
        let header = #"{"type":"session","version":3,"id":"\#(session)","cwd":"/tmp/proj"\#(title)}"#
        return ([slot, header] + body).map { $0 + "\n" }.joined()
    }

    @Test func ompTitleSlotRewriteIsNotReplacement() async throws {
        let session = "01a1404a-2a26-71c1-bacd-82da615e4f8c"
        let user = #"{"type":"message","id":"u1","parentId":null,"message":{"role":"user","content":"hi"}}"#
        let pruned = #"{"type":"message","id":"a1","parentId":"u1","message":{"role":"assistant","content":[]}}"#
        let answer =
            #"{"type":"message","id":"a1","parentId":"u1","message":{"role":"assistant","content":[{"type":"text","text":"a long answer"}]}}"#
        let files = VirtualHostFiles()
        let identity: TranscriptFollower.Identity = { PiTranscriptLocator.sessionID(inHead: $0) }
        let limits = TranscriptFollower.Limits(headLength: 512)
        let original = Self.ompFile(session: session, titled: false, body: [user, answer])
        await files.write(original, at: Self.path)
        var follower = TranscriptFollower(path: Self.path, limits: limits, identity: identity)
        var bytewise = TranscriptFollower(path: Self.path, limits: limits)
        _ = try await follower.open(files.hostFiles())
        _ = try await bytewise.open(files.hostFiles())

        // The rewrite fills in the header's title and prunes a reply, so
        // both the first bytes and the end of the file move.
        await files.write(Self.ompFile(session: session, titled: true, body: [user, pruned]), at: Self.path)

        guard case .reset(_, replaced: false) = try await follower.poll(files.hostFiles()) else {
            Issue.record("expected an in-place reset")
            return
        }
        guard case .reset(_, replaced: true) = try await bytewise.poll(files.hostFiles()) else {
            Issue.record("expected the bytes alone to read as another file")
            return
        }

        // Another session under the same name is still a replacement.
        let other = "01a14045-0053-7439-b93e-c7acce7b7547"
        await files.write(Self.ompFile(session: other, titled: true, body: [user]), at: Self.path)
        guard case .reset(_, replaced: true) = try await follower.poll(files.hostFiles()) else {
            Issue.record("expected a replaced reset")
            return
        }
    }

    @Test func aMissingFileKeepsStateAndResumesWhenItReturns() async throws {
        var (follower, files, _) = try await Self.makeFollower(Self.lines(0..<4))
        let original = try #require(await files.contents(of: Self.path))
        await files.remove(Self.path)

        #expect(try await follower.poll(files.hostFiles()) == .missing)

        await files.write(original + Data(Self.lines(4..<5).utf8), at: Self.path)
        #expect(try await follower.poll(files.hostFiles()) == .appended([
            ChatLine(offset: 32, data: Data(#"{"n":4}"#.utf8)),
        ]))
    }

    @Test func aFailedReadKeepsThePosition() async throws {
        var (follower, files, _) = try await Self.makeFollower(Self.lines(0..<4))
        await files.append(Self.lines(4..<6), to: Self.path)
        await files.failNext(.read, with: TransportError.hostFileTimedOut)

        await #expect(throws: TransportError.hostFileTimedOut) {
            _ = try await follower.poll(files.hostFiles())
        }
        guard case .appended(let lines) = try await follower.poll(files.hostFiles()) else {
            Issue.record("expected appended lines")
            return
        }
        #expect(Self.texts(lines) == Self.expected(4..<6))
    }

    @Test func pagingBackwardsReachesTheHeadWithEveryLineOnce() async throws {
        let text = Self.lines(0..<40)
        var (follower, files, opened) = try await Self.makeFollower(text)
        var all = opened
        var pages = 0
        while follower.hasOlder {
            guard case .lines(let older) = try await follower.loadOlder(files.hostFiles()) else {
                Issue.record("expected an older page")
                return
            }
            all = older + all
            pages += 1
        }

        #expect(pages > 1)
        #expect(all == JSONLLineFramer.lines(in: Data(text.utf8)))
        #expect(try await follower.loadOlder(files.hostFiles()) == .headReached)
    }

    @Test func aLongerPageReadsFurtherBackUpToTheLargest() async throws {
        let text = Self.lines(0..<40)
        var (follower, files, opened) = try await Self.makeFollower(text)
        let end = try #require(opened.first?.offset)

        guard case .lines(let page) = try await follower.loadOlder(files.hostFiles(), length: 96) else {
            Issue.record("expected an older page")
            return
        }
        let start = try #require(page.first?.offset)
        #expect(end - start > 64)
        #expect(end - start <= 96)

        // Never past the largest page.
        guard case .lines(let capped) = try await follower.loadOlder(files.hostFiles(), length: 1_000) else {
            Issue.record("expected an older page")
            return
        }
        #expect(start - (capped.first?.offset ?? 0) <= 128)
    }

    @Test func aLineLongerThanTheLargestPageArrivesTruncated() async throws {
        let long = #"{"blob":""# + String(repeating: "z", count: 300) + #""}"#
        let text = Self.lines(0..<2) + long + "\n" + Self.lines(2..<4)
        var (follower, files, opened) = try await Self.makeFollower(text)
        #expect(Self.texts(opened) == Self.expected(2..<4))

        guard case .lines(let page) = try await follower.loadOlder(files.hostFiles()) else {
            Issue.record("expected the long line")
            return
        }
        let line = try #require(page.first)
        #expect(page.count == 1)
        #expect(line.offset == 16)
        #expect(line.length == long.utf8.count)
        #expect(line.isTruncated)
        #expect(line.data == Data(long.utf8.prefix(16)))

        guard case .lines(let head) = try await follower.loadOlder(files.hostFiles()) else {
            Issue.record("expected the head")
            return
        }
        #expect(Self.texts(head) == Self.expected(0..<2))
        #expect(!follower.hasOlder)
    }

    @Test func aLimitedPageLeavesALongerLineUnread() async throws {
        let long = #"{"blob":""# + String(repeating: "z", count: 100) + #""}"#
        let text = Self.lines(0..<2) + long + "\n" + Self.lines(2..<4)
        var (follower, files, opened) = try await Self.makeFollower(text)
        #expect(Self.texts(opened) == Self.expected(2..<4))
        let start = follower.windowStart
        await files.clearRecords()

        #expect(try await follower.loadOlder(files.hostFiles(), length: 32, limit: 64) == .beyondLimit)
        #expect(follower.windowStart == start)
        #expect(await files.reads.reduce(0) { $0 + $1.maxBytes } <= 64)

        // Without a limit the page grows to the line's start.
        guard case .lines(let page) = try await follower.loadOlder(files.hostFiles(), length: 32) else {
            Issue.record("expected the long line")
            return
        }
        #expect(page.last?.offset == 16)
        #expect(page.last?.length == long.utf8.count)
    }

    @Test func pagingNoticesBytesChangedBeforeTheWindow() async throws {
        var (follower, files, _) = try await Self.makeFollower(Self.lines(0..<30))
        let start = try #require(follower.windowStart)
        var bytes = try #require(await files.contents(of: Self.path))
        bytes[Int(start) - 1] = UInt8(ascii: "x")
        await files.replaceKeepingTime(bytes, at: Self.path)

        #expect(try await follower.loadOlder(files.hostFiles()) == .rewritten)
    }

    @Test func aFollowerReadsAnOutputLineByOffsetAndLength() async throws {
        let (follower, files, opened) = try await Self.makeFollower(Self.lines(0..<4))
        let line = try #require(opened.dropFirst().first)
        let reference = ChatOutputReference(offset: line.offset, length: line.length)

        #expect(try await follower.line(at: reference, files: files.hostFiles()) == line)
        // The file ends before the length.
        #expect(try await follower.line(at: ChatOutputReference(offset: 24, length: 16), files: files.hostFiles()) == nil)

        // A reference may name another file.
        let other = "/home/dev/.claude/projects/-k/other.jsonl"
        await files.write(Self.lines(7..<8), at: other)
        #expect(
            try await follower.line(at: ChatOutputReference(path: other, offset: 0, length: 7), files: files.hostFiles())
                == ChatLine(offset: 0, data: Data(#"{"n":7}"#.utf8)))

        await files.remove(Self.path)
        #expect(try await follower.line(at: reference, files: files.hostFiles()) == nil)
    }

    @Test func aFollowerSearchIsSpentAfterItsLimit() async throws {
        var limits = Self.limits
        limits.olderSearch = 48
        let files = VirtualHostFiles()
        await files.write(Self.lines(0..<40), at: Self.path)
        var follower = TranscriptFollower(path: Self.path, limits: limits)
        _ = try await follower.open(files.hostFiles())
        #expect(follower.olderPageLengths.first == limits.olderPage)
        #expect(follower.olderPageLengths.maximum == limits.olderSearchPage)
        // No request has begun.
        #expect(!follower.olderSearchExhausted)

        follower.beginOlderSearch()
        let start = try #require(follower.windowStart)
        var pages = 0
        while !follower.olderSearchExhausted, follower.hasOlder {
            _ = try await follower.loadOlder(files.hostFiles(), length: 16)
            pages += 1
        }

        #expect(pages > 1)
        #expect(start - (follower.windowStart ?? 0) >= 48)

        // The next request measures from where the window is now.
        follower.beginOlderSearch()
        #expect(!follower.olderSearchExhausted)
    }

    @Test func appendPollReadsTailAnchorAndNewBytesInOneRead() async throws {
        var (follower, files, _) = try await Self.makeFollower(Self.lines(0..<4))
        await files.clearRecords()
        await files.append(Self.lines(4..<5), to: Self.path)

        let change = try await follower.poll(files.hostFiles())
        guard case .appended(let appended) = change else {
            Issue.record("expected appended lines, got \(change)")
            return
        }
        #expect(Self.texts(appended) == Self.expected(4..<5))
        #expect(await files.reads.count == 1)
    }

    @Test func defaultLimitsReadMultiMegabyteTailIn256KiBChunks() async throws {
        let defaultLimits = TranscriptFollower.Limits()
        #expect(defaultLimits.readChunk == 256 << 10)
        #expect(defaultLimits.tailWindow == 1 << 20)

        let padding = String(repeating: "x", count: 72)
        let count = 30_000
        let payload = (0..<count).map { #"{"n":\#($0),"p":"\#(padding)"}"# + "\n" }.joined()
        #expect(payload.utf8.count > 2 * (1 << 20))

        let files = VirtualHostFiles()
        await files.write(payload, at: Self.path)
        var follower = TranscriptFollower(path: Self.path, limits: defaultLimits)
        let opened = try #require(try await follower.open(files.hostFiles()))

        let reads = await files.reads
        #expect(reads.allSatisfy { $0.maxBytes <= 256 << 10 })
        // Four 256 KiB chunks for the 1 MiB tail window plus one 4 KiB head read.
        #expect(reads.count == 5)
        #expect(follower.hasOlder)
        #expect(!follower.hasUnreadRecords)
        #expect(opened.last.map { String(decoding: $0.data, as: UTF8.self) } == #"{"n":29999,"p":"\#(padding)"}"#)
    }

    @Test func multiChunkPollFailurePreservesEarlierChunksForNextPoll() async throws {
        var (follower, files, _) = try await Self.makeFollower(Self.lines(0..<4))
        await files.append(Self.lines(4..<10), to: Self.path)
        await files.clearRecords()

        let base = files.hostFiles()
        actor SecondReadFault {
            private var count = 0
            func next() throws {
                count += 1
                if count == 2 {
                    throw TransportError.hostFileTimedOut
                }
            }
        }
        let fault = SecondReadFault()
        let flaky = ChatHostFiles(
            status: base.status,
            list: base.list,
            read: { range in
                try await fault.next()
                return try await base.read(range)
            },
            home: base.home)

        await #expect(throws: TransportError.hostFileTimedOut) {
            _ = try await follower.poll(flaky)
        }

        // No lines from the first 16-byte chunk were dropped when the second chunk timed out.
        guard case .appended(let recovered) = try await follower.poll(base) else {
            Issue.record("expected all appended lines after transient multi-chunk poll timeout")
            return
        }
        #expect(Self.texts(recovered) == Self.expected(4..<10))
    }
}
