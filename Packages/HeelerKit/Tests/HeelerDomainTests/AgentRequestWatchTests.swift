import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerDomain

@MainActor
@Suite("Claude requests watched for the Agent list", .timeLimit(.minutes(1)))
struct AgentRequestWatchTests {
    private final class Time: @unchecked Sendable {
        private let lock = NSLock()
        private let start = ContinuousClock.now
        private var elapsed: Duration = .zero

        var now: ContinuousClock.Instant { lock.withLock { start + elapsed } }
        func advance(_ by: Duration) { lock.withLock { elapsed += by } }
    }

    private actor Remote {
        var open: [String] = []
        var unreadable = false
        var hookInstalled = true
        var failing = false
        var failingPanes: Set<String> = []
        var panes: [String: [Int]] = [:]
        private(set) var listReads = 0
        private(set) var processReads: [String] = []

        func set(open: [String]) { self.open = open }
        func set(unreadable: Bool) { self.unreadable = unreadable }
        func set(hookInstalled: Bool) { self.hookInstalled = hookInstalled }
        func set(failing: Bool) { self.failing = failing }
        func set(failingPanes: Set<String>) { self.failingPanes = failingPanes }
        func set(panes: [String: [Int]]) { self.panes = panes }

        func list() throws -> String {
            listReads += 1
            if failing { throw TransportError.cancelled }
            guard hookInstalled else { return "HEELER_CLAUDE_OFF\n" }
            return open.map { "HEELER_CLAUDE_OPEN \($0)\n" }.joined()
        }

        func agyList() throws -> String {
            listReads += 1
            if failing { throw TransportError.cancelled }
            guard hookInstalled else { return "HEELER_AGY_ABSENT\n" }
            var text = open.map { "HEELER_AGY_OPEN \($0)\n" }.joined()
            if unreadable { text += "HEELER_AGY_UNREAD\n" }
            return text
        }

        func processIDs(_ pane: String) throws -> [Int] {
            processReads.append(pane)
            if failingPanes.contains(pane) { throw TransportError.cancelled }
            return panes[pane] ?? []
        }
    }

    private final class Changes {
        var hosts: [Host.ID] = []
    }

    private let hostID = UUID()
    private let time = Time()
    private let changes = Changes()

    private func watch(
        _ remote: Remote, dialect: AgentRequest.Dialect = ClaudeAnswer.dialect,
        timing: AgentRequestWatch.Timing = .init(), runsLoop: Bool = false
    ) -> AgentRequestWatch {
        let hostID = hostID
        let time = time
        let isAgy = dialect.program == .agy
        let watch = AgentRequestWatch(
            dialect: dialect, timing: timing,
            io: .init(
                list: { id in
                    #expect(id == hostID)
                    return isAgy ? try await remote.agyList() : try await remote.list()
                },
                processIDs: { _, pane in try await remote.processIDs(pane) }),
            now: { time.now }, runsLoop: runsLoop)
        let changes = changes
        watch.onChange = { changes.hosts.append($0) }
        return watch
    }

    private func track(_ watch: AgentRequestWatch, _ panes: [String], asking: [String]? = nil) {
        watch.track(hostID: hostID, known: Set(panes), candidates: Set(asking ?? panes))
    }

    @Test("A request opened by one Agent blocks that Agent, whatever herdr reports for it")
    func anOpenRequestBlocksItsAgent() async {
        let remote = Remote()
        await remote.set(panes: ["w1:p1": [100], "w1:p2": [200]])
        await remote.set(open: ["200.999"])
        let watch = watch(remote)
        track(watch, ["w1:p1", "w1:p2"])

        await watch.poll(hostID: hostID)

        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p2"))
        #expect(!watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(changes.hosts == [hostID])
    }

    @Test("One read per Host serves every Claude Agent on it")
    func oneReadPerHost() async {
        let remote = Remote()
        let panes = (1...6).map { "w1:p\($0)" }
        await remote.set(panes: Dictionary(uniqueKeysWithValues: panes.enumerated().map { ($1, [100 + $0]) }))
        await remote.set(open: ["102.9", "105.9"])
        let watch = watch(remote)
        track(watch, panes)

        await watch.poll(hostID: hostID)
        await watch.poll(hostID: hostID)

        #expect(await remote.listReads == 2)
        #expect(Set(panes.filter { watch.isOpen(hostID: hostID, paneID: $0) }) == ["w1:p3", "w1:p6"])
    }

    @Test("With no request open nothing but the one list read happens")
    func quietHostCostsOneRead() async {
        let remote = Remote()
        await remote.set(panes: ["w1:p1": [100], "w1:p2": [200]])
        let watch = watch(remote)
        track(watch, ["w1:p1", "w1:p2"])

        await watch.poll(hostID: hostID)
        await watch.poll(hostID: hostID)

        #expect(await remote.listReads == 2)
        #expect(await remote.processReads.isEmpty)
        #expect(changes.hosts.isEmpty)
        #expect(watch.interval(hostID: hostID) == .seconds(3))
    }

    @Test("The mark goes when the request goes, and the next read comes within a second")
    func theMarkClearsWithTheRequest() async {
        let remote = Remote()
        await remote.set(panes: ["w1:p1": [100]])
        await remote.set(open: ["100.9"])
        let watch = watch(remote)
        track(watch, ["w1:p1"])

        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(watch.interval(hostID: hostID) == .seconds(1))

        await remote.set(open: [])
        await watch.poll(hostID: hostID)

        #expect(!watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(watch.interval(hostID: hostID) == .seconds(3))
        #expect(changes.hosts == [hostID, hostID])
    }

    @Test("Process ids are read once per Agent, not on every poll")
    func processIDsAreCached() async {
        let remote = Remote()
        await remote.set(panes: ["w1:p1": [100], "w1:p2": [200]])
        await remote.set(open: ["100.9"])
        let watch = watch(remote)
        track(watch, ["w1:p1", "w1:p2"])

        for _ in 0..<5 { await watch.poll(hostID: hostID) }

        #expect(await remote.processReads.sorted() == ["w1:p1", "w1:p2"])
    }

    @Test("A Claude that is not an Agent of this Host leaves no mark and costs no repeated reads")
    func aStrangerRequestIsLeftAlone() async {
        let remote = Remote()
        await remote.set(panes: ["w1:p1": [100], "w1:p2": [200]])
        await remote.set(open: ["777.9"])
        let watch = watch(remote)
        track(watch, ["w1:p1", "w1:p2"])

        for _ in 0..<4 { await watch.poll(hostID: hostID) }

        #expect(!watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(!watch.isOpen(hostID: hostID, paneID: "w1:p2"))
        #expect(await remote.processReads.count == 2)
        #expect(watch.interval(hostID: hostID) == .seconds(3))
        #expect(changes.hosts.isEmpty)
    }

    @Test("A Claude restarted in a pane is found without waiting for the cache to age")
    func aRestartedClaudeIsFound() async {
        let remote = Remote()
        await remote.set(panes: ["w1:p1": [100]])
        await remote.set(open: ["100.9"])
        let watch = watch(remote)
        track(watch, ["w1:p1"])
        await watch.poll(hostID: hostID)
        await remote.set(open: [])
        await watch.poll(hostID: hostID)
        #expect(!watch.isOpen(hostID: hostID, paneID: "w1:p1"))

        await remote.set(panes: ["w1:p1": [300]])
        await remote.set(open: ["300.9"])
        await watch.poll(hostID: hostID)

        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))
    }

    @Test("A Host without the hook is asked again only after a minute")
    func noHookIsNotAskedAgainForAMinute() async {
        let remote = Remote()
        await remote.set(hookInstalled: false)
        await remote.set(panes: ["w1:p1": [100]])
        let watch = watch(remote)
        track(watch, ["w1:p1"])

        await watch.poll(hostID: hostID)
        await watch.poll(hostID: hostID)
        time.advance(.seconds(30))
        await watch.poll(hostID: hostID)
        #expect(await remote.listReads == 1)

        time.advance(.seconds(31))
        await watch.poll(hostID: hostID)
        #expect(await remote.listReads == 2)
    }

    @Test("A mark stays through one failed read and goes after three")
    func failedReadsClearTheMarkOnlyAfterThree() async {
        let remote = Remote()
        await remote.set(panes: ["w1:p1": [100]])
        await remote.set(open: ["100.9"])
        let watch = watch(remote)
        track(watch, ["w1:p1"])
        await watch.poll(hostID: hostID)
        await remote.set(failing: true)

        await watch.poll(hostID: hostID)
        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))

        await watch.poll(hostID: hostID)
        #expect(!watch.isOpen(hostID: hostID, paneID: "w1:p1"))
    }

    @Test("An Agent herdr already reports Blocked is not read, and keeps its mark until it is asked again")
    func aBlockedAgentKeepsItsMarkUntilAskedAgain() async {
        let remote = Remote()
        await remote.set(panes: ["w1:p1": [100], "w1:p2": [200]])
        await remote.set(open: ["200.9"])
        let watch = watch(remote)
        track(watch, ["w1:p1", "w1:p2"])
        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p2"))

        track(watch, ["w1:p1", "w1:p2"], asking: ["w1:p1"])
        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p2"))

        track(watch, ["w1:p1", "w1:p2"])
        await remote.set(open: [])
        await watch.poll(hostID: hostID)
        #expect(!watch.isOpen(hostID: hostID, paneID: "w1:p2"))
    }

    @Test("No Claude Agent to ask about means no read at all")
    func noCandidateNoRead() async {
        let remote = Remote()
        let watch = watch(remote)
        track(watch, ["w1:p1"], asking: [])

        await watch.poll(hostID: hostID)

        #expect(await remote.listReads == 0)
    }

    @Test("A Host that is no longer tracked loses its marks and its reads")
    func anUntrackedHostIsForgotten() async {
        let remote = Remote()
        await remote.set(panes: ["w1:p1": [100]])
        await remote.set(open: ["100.9"])
        let watch = watch(remote)
        track(watch, ["w1:p1"])
        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))

        watch.retain(hosts: [])
        await watch.poll(hostID: hostID)

        #expect(!watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(await remote.listReads == 1)
    }

    @Test("The loop reads on its own, faster while a request is open")
    func theLoopPollsOnItsOwn() async throws {
        let remote = Remote()
        await remote.set(panes: ["w1:p1": [100]])
        await remote.set(open: ["100.9"])
        var timing = AgentRequestWatch.Timing()
        timing.quiet = .milliseconds(20)
        timing.open = .milliseconds(5)
        let watch = watch(remote, timing: timing, runsLoop: true)
        track(watch, ["w1:p1"])

        var waited = 0
        while !watch.isOpen(hostID: hostID, paneID: "w1:p1"), waited < 400 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))

        await remote.set(open: [])
        waited = 0
        while watch.isOpen(hostID: hostID, paneID: "w1:p1"), waited < 400 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        #expect(!watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        watch.retain(hosts: [])
    }

    @Test("The list script names each live request and nothing else")
    func listScriptOutputIsParsed() {
        let stdout = "HEELER_CLAUDE_OPEN 4098697.4099156\nnoise\nHEELER_CLAUDE_OPEN 12.34\nHEELER_CLAUDE_OPEN x.1\n"
        #expect(ClaudeAnswer.openProcessIDs(stdout: stdout) == [4_098_697, 12])
        #expect(ClaudeAnswer.openProcessIDs(stdout: "").isEmpty)
        #expect(ClaudeAnswer.isOff(stdout: "HEELER_CLAUDE_OFF\n"))
        let script = String(decoding: ClaudeAnswer.listOpenScript, as: UTF8.self)
        #expect(script.contains("kill -0"))
        #expect(!script.contains("cat "))
    }

    @Test("Pausing keeps known marks until the next poll and waits for a fresh baseline on other panes")
    func pauseKeepsMarkUntilNextPoll() async {
        let remote = Remote()
        await remote.set(panes: ["w1:p1": [100], "w1:p2": [200]])
        await remote.set(open: ["200.9"])
        let watch = watch(remote)
        var settled: [Host.ID] = []
        watch.onBaselineSettled = { settled.append($0) }
        track(watch, ["w1:p1", "w1:p2"])
        #expect(watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))
        #expect(watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p2"))

        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p2"))
        #expect(!watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))
        #expect(!watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p2"))

        watch.pause(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p2"))
        #expect(watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))
        #expect(watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p2"))

        track(watch, ["w1:p1", "w1:p2"])
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p2"))
        #expect(watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))
        #expect(watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p2"))

        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p2"))
        #expect(watch.isBaselineOpen(hostID: hostID, paneID: "w1:p2"))
        #expect(!watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))
        #expect(!watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p2"))
        #expect(settled == [hostID])

        await remote.set(open: [])
        await watch.poll(hostID: hostID)
        #expect(!watch.isOpen(hostID: hostID, paneID: "w1:p2"))
        #expect(!watch.isBaselineOpen(hostID: hostID, paneID: "w1:p2"))
    }

    @Test("A Host without the hook settles baseline immediately on poll and after pause")
    func noHookSettlesBaseline() async {
        let remote = Remote()
        await remote.set(hookInstalled: false)
        let watch = watch(remote)
        var settled: [Host.ID] = []
        watch.onBaselineSettled = { settled.append($0) }
        track(watch, ["w1:p1"])
        #expect(watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))

        await watch.poll(hostID: hostID)
        #expect(!watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))
        #expect(settled == [hostID])
        #expect(changes.hosts.isEmpty)

        watch.pause(hostID: hostID)
        track(watch, ["w1:p1"])
        #expect(!watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))
    }

    @Test("A failed or empty process read is not cached and retries on the next poll")
    func failedProcessReadRetriesImmediately() async {
        let remote = Remote()
        await remote.set(panes: ["w1:p1": [100]])
        await remote.set(open: ["100.9"])
        await remote.set(failingPanes: ["w1:p1"])
        let watch = watch(remote)
        track(watch, ["w1:p1"])

        await watch.poll(hostID: hostID)
        #expect(!watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))

        await remote.set(failingPanes: [])
        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(watch.isBaselineOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(!watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))

        time.advance(.seconds(61))
        await remote.set(failingPanes: ["w1:p1"])
        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))

        await remote.set(failingPanes: [])
        await remote.set(panes: ["w1:p1": [200]])
        await remote.set(open: ["200.11"])
        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))
    }

    @Test("Antigravity watch preserves marks on pause, settles absent folder, and retries failed process reads")
    func agyWatchBaselinePauseAndProcessRetry() async {
        let remote = Remote()
        await remote.set(panes: ["w1:p1": []])
        await remote.set(open: ["100"])
        let watch = watch(remote, dialect: AgyRequestRead.dialect)
        var settled: [Host.ID] = []
        watch.onBaselineSettled = { settled.append($0) }
        track(watch, ["w1:p1"])

        await watch.poll(hostID: hostID)
        #expect(!watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))

        await remote.set(panes: ["w1:p1": [100]])
        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(watch.isBaselineOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(!watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))

        watch.pause(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))

        track(watch, ["w1:p1"])
        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(watch.isBaselineOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(!watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))
        #expect(settled == [hostID])

        await remote.set(hookInstalled: false)
        await watch.poll(hostID: hostID)
        #expect(!watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        watch.pause(hostID: hostID)
        track(watch, ["w1:p1"])
        #expect(!watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))
    }

    @Test("Clearing a mark after three failed reads re-enters baseline so recovery does not re-alert")
    func threeListFailuresRecoverAsBaseline() async {
        let remote = Remote()
        await remote.set(panes: ["w1:p1": [100]])
        let watch = watch(remote)
        track(watch, ["w1:p1"])
        await watch.poll(hostID: hostID)
        #expect(!watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))

        await remote.set(open: ["100.9"])
        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(!watch.isBaselineOpen(hostID: hostID, paneID: "w1:p1"))

        await remote.set(failing: true)
        await watch.poll(hostID: hostID)
        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))

        await watch.poll(hostID: hostID)
        #expect(!watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))
        #expect(watch.isClearedByFailure(hostID: hostID, paneID: "w1:p1"))

        await remote.set(failing: false)
        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(watch.isBaselineOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(!watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))
        #expect(!watch.isClearedByFailure(hostID: hostID, paneID: "w1:p1"))

        await remote.set(open: [])
        await watch.poll(hostID: hostID)
        await remote.set(open: ["100.15"])
        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(!watch.isBaselineOpen(hostID: hostID, paneID: "w1:p1"))
    }

    @Test("A partial unreadable Antigravity list marks listed open panes and only counts failures for unlisted ones")
    func partialUnreadableListKeepsListedOpenAndFailsMissing() async {
        let remote = Remote()
        await remote.set(panes: ["w1:p1": [100], "w1:p2": [200]])
        let watch = watch(remote, dialect: AgyRequestRead.dialect)
        track(watch, ["w1:p1", "w1:p2"])
        await watch.poll(hostID: hostID)
        #expect(!watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p1"))
        #expect(!watch.isAwaitingBaseline(hostID: hostID, paneID: "w1:p2"))

        await remote.set(open: ["200"])
        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p2"))
        #expect(!watch.isOpen(hostID: hostID, paneID: "w1:p1"))

        await remote.set(open: ["100"])
        await remote.set(unreadable: true)
        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(!watch.isBaselineOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p2"))

        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p2"))

        await watch.poll(hostID: hostID)
        #expect(watch.isOpen(hostID: hostID, paneID: "w1:p1"))
        #expect(!watch.isOpen(hostID: hostID, paneID: "w1:p2"))
        #expect(watch.isClearedByFailure(hostID: hostID, paneID: "w1:p2"))
        #expect(!watch.isClearedByFailure(hostID: hostID, paneID: "w1:p1"))
    }
}
