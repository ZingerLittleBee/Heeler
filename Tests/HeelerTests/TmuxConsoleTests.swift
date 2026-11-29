import Foundation
import Synchronization
import Testing
import UIKit

@testable import Heeler

/// A tmux Host in the Console, through `ConsoleStore` and the real tmux
/// transport over a scripted Host: its connection states, the paths it
/// resolves, and what it offers. `TmuxInventoryConsoleTests` covers what it
/// lists, and `TmuxLaunchConsoleTests` covers starting, renaming and closing.
@MainActor
@Suite("tmux Host in the Console", .timeLimit(.minutes(1)))
struct TmuxConsoleTests {
    private let host = Host(
        address: "mac.example", username: "dev", serverKind: .tmux, tmuxPaths: ScriptedTmuxHost.paths())

    private final class Dials: Sendable {
        private let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
        func note() { count.withLock { $0 += 1 } }
    }

    private struct Console {
        let store: ConsoleStore
        let dials: Dials
        let resolved: ResolvedPaths
    }

    @MainActor
    private final class ResolvedPaths {
        var noted: [TmuxPaths] = []
    }

    /// A Console over `tmux`, asking again every few milliseconds.
    private func console(over tmux: ScriptedTmuxHost) -> Console {
        let dials = Dials()
        let store = ConsoleStore(
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions,
                    connect: { throw TransportError.sshUnreachable(detail: "not a Herdr TUI Host") },
                    keepalive: nil)
            },
            makeTmuxSession: { host in
                TmuxHostSession(
                    storedPaths: host.storedTmuxPaths,
                    connect: { paths in
                        dials.note()
                        return await tmux.transport(socketName: host.tmuxSocketName, storedPaths: paths)
                    },
                    reconnectPolicy: ReconnectPolicy(
                        initialDelay: .milliseconds(10), multiplier: 1, maxDelay: .milliseconds(10)),
                    keepalive: KeepalivePolicy(interval: .milliseconds(10)))
            })
        let resolved = ResolvedPaths()
        store.onTmuxPathsResolved = { _, paths in resolved.noted.append(paths) }
        return Console(store: store, dials: dials, resolved: resolved)
    }

    private func started(_ tmux: ScriptedTmuxHost, host: Host? = nil) async -> Console {
        let console = console(over: tmux)
        console.store.setHosts([host ?? self.host])
        await console.store.resume()
        return console
    }

    private func waitUntil(
        _ what: String, _ condition: @MainActor () -> Bool,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for \(what)", sourceLocation: sourceLocation)
    }

    private func isNotRunning(_ status: EventsSessionStatus?) -> Bool {
        if case .reconnecting(_, _, .tmuxServerNotRunning(socketName: "default")) = status { return true }
        return false
    }

    // MARK: Connected

    @Test func aTmuxHostConnectsOnItsStoredPaths() async throws {
        let tmux = ScriptedTmuxHost()
        let console = await started(tmux)
        let store = console.store

        try await waitUntil("the server's answer") { !store.hostsAwaitingSnapshot.contains(host.id) }

        #expect(store.hostStatuses[host.id] == .connected)
        #expect(store.hostLatencies[host.id] != nil)
        #expect(store.agents.isEmpty)
        #expect(store.terminals.isEmpty)
        #expect(store.workspacesByHost[host.id] == [])
        #expect(store.hostStandingFailures[host.id] == nil)
        // The stored paths answered: no login shell, and nothing for the catalog.
        #expect(await tmux.log.filter { $0.hasPrefix("probe") }.allSatisfy { $0 == "probe stored" })
        #expect(await tmux.log.contains { $0.hasPrefix("probe") })
        #expect(console.resolved.noted.isEmpty)
        store.setHosts([])
    }

    @Test func aTmuxHostOffersLaunchesRenameAndClose() async throws {
        let tmux = ScriptedTmuxHost()
        let console = await started(tmux)
        let store = console.store
        try await waitUntil("the server's answer") { store.hostStatuses[host.id] == .connected }

        let offers = store.capabilities(for: host.id)
        #expect(offers.startsAgents)
        #expect(offers.startsTerminals)
        #expect(offers.renamesWorkspaces)
        #expect(offers.closeTab)
        #expect(offers.namesCreatedWorkspaces)
        #expect(offers.namesNewWorkspaces)
        #expect(offers.tabNames)
        #expect(offers.renameAgent)
        #expect(offers.movesPanes)
        #expect(offers.renamesConversationTitles)
        #expect(!offers.takeOver)
        #expect(offers.chat)
        #expect(offers.uploads)
        #expect(offers.hostScripts)
        #expect(offers.offersChanges(directory: "/work/app"))
        #expect(offers.composerSend)
        #expect(offers.composerStop)
        #expect(offers.worktrees)
        #expect([host].offeringNewItem(listsTerminals: false, capabilities: { store.capabilities(for: $0.id) }) == [host])
        #expect([host].offeringNewItem(listsTerminals: true, capabilities: { store.capabilities(for: $0.id) }) == [host])
        await #expect(throws: TransportError.self) {
            try await store.renameAgent("%0", name: "renamed", on: host.id)
        }
        store.setHosts([])
    }

    // MARK: No server, an old tmux, no tmux

    @Test func aHostWithNoServerKeepsAskingOnOneConnectionAndConnectsOnceOneStarts() async throws {
        let tmux = ScriptedTmuxHost(sockets: [])
        let console = await started(tmux)
        let store = console.store

        try await waitUntil("no server to read") { isNotRunning(store.hostStatuses[host.id]) }
        #expect(store.hostStandingFailures[host.id] == nil)
        #expect(store.hostsAwaitingSnapshot.contains(host.id))
        // The login shell is asked once, then only the stored paths.
        try await waitUntil("a few more asks") { console.dials.value == 1 }
        for _ in 0..<5 { try await Task.sleep(for: .milliseconds(10)) }
        let log = await tmux.log
        #expect(log.filter { $0 == "probe login" }.count == 1)
        #expect(!log.contains("close"))
        #expect(console.dials.value == 1)

        await tmux.startServer()

        try await waitUntil("the started server") { store.hostStatuses[host.id] == .connected }
        #expect(console.dials.value == 1)
        store.setHosts([])
    }

    @Test func aServerThatStopsReadsNotRunningUntilItIsBack() async throws {
        let tmux = ScriptedTmuxHost()
        let console = await started(tmux)
        let store = console.store
        try await waitUntil("the server's answer") { store.hostStatuses[host.id] == .connected }

        await tmux.stopServer()
        try await waitUntil("the stopped server") { isNotRunning(store.hostStatuses[host.id]) }
        #expect(store.hostsAwaitingSnapshot.contains(host.id))

        await tmux.startServer(instance: TmuxServerInstance(pid: 9001, startTime: 1_800_000_000))
        try await waitUntil("the new server") { store.hostStatuses[host.id] == .connected }
        #expect(store.tmuxServer(on: host.id)?.instance == TmuxServerInstance(pid: 9001, startTime: 1_800_000_000))
        store.setHosts([])
    }

    @Test func aServerReplacedBetweenTwoAsksIsAnotherServer() async throws {
        let tmux = ScriptedTmuxHost()
        let console = await started(tmux)
        let store = console.store
        try await waitUntil("the server's answer") { store.tmuxServer(on: host.id) != nil }
        #expect(store.tmuxServer(on: host.id)?.instance == ScriptedTmuxHost.instance)

        let next = TmuxServerInstance(pid: 77, startTime: 1_800_000_500)
        await tmux.startServer(instance: next)

        try await waitUntil("the other server") { store.tmuxServer(on: host.id)?.instance == next }
        #expect(store.hostStatuses[host.id] == .connected)
        store.setHosts([])
    }

    @Test func anOldTmuxStopsAtUpdateRequiredWithItsVersion() async throws {
        let tmux = ScriptedTmuxHost(version: "tmux 3.2a")
        let console = await started(tmux)
        let store = console.store

        try await waitUntil("the old tmux") { store.hostStatuses[host.id] == .failed(.tmuxUpdateRequired(version: "3.2a")) }

        #expect(store.hostStandingFailures[host.id] == .tmuxUpdateRequired(version: "3.2a"))
        let row = HostRowPresentation(
            host: host, status: store.hostStatuses[host.id],
            standingFailure: store.hostStandingFailures[host.id], latency: nil)
        #expect(row.detail == "Update required")
        #expect(row.group == .cannotConnect)
        store.setHosts([])
    }

    @Test func aHostWithoutTmuxStopsAtNotInstalledAndARetryFindsOneInstalledSince() async throws {
        let tmux = ScriptedTmuxHost(executable: nil)
        let console = await started(tmux)
        let store = console.store
        try await waitUntil("no tmux") { store.hostStatuses[host.id] == .failed(.tmuxNotInstalled) }

        await tmux.moveExecutable(to: "/usr/local/bin/tmux")
        await store.retryHost(host.id)

        try await waitUntil("the installed tmux") { store.hostStatuses[host.id] == .connected }
        #expect(store.tmuxServer(on: host.id)?.paths.executable == "/usr/local/bin/tmux")
        store.setHosts([])
    }

    @Test func eachStateReadsInTheHostsList() {
        let notRunning = HostRowPresentation(
            host: host,
            status: .reconnecting(
                attempt: 3, delay: .seconds(4), failure: .tmuxServerNotRunning(socketName: "default")),
            standingFailure: nil, latency: nil)
        #expect(notRunning.detail.contains("No Tmux server running"))

        let missing = HostRowPresentation(
            host: host, status: .failed(.tmuxNotInstalled), standingFailure: .tmuxNotInstalled, latency: nil)
        #expect(missing.detail == "Tmux is not installed")

        var named = host
        named.sessionName = "work"
        let connected = HostRowPresentation(
            host: named, status: .connected, standingFailure: nil, latency: .milliseconds(12))
        #expect(connected.detail.hasSuffix("socket work"))
        let unnamed = HostRowPresentation(
            host: host, status: .connected, standingFailure: nil, latency: .milliseconds(12))
        #expect(unnamed.detail == host.connectionSummary)
    }

    // MARK: Paths

    @Test func pathsAConnectionResolvesGoToTheCatalogAndCostNoReconnect() async throws {
        let tmux = ScriptedTmuxHost()
        var bare = host
        bare.tmuxPaths = nil
        let console = await started(tmux, host: bare)
        let store = console.store

        try await waitUntil("the resolved paths") { !console.resolved.noted.isEmpty }
        #expect(console.resolved.noted == [ScriptedTmuxHost.paths()])
        try await waitUntil("the server's answer") { store.hostStatuses[host.id] == .connected }

        // The catalog stores them, and hands the Host back with them.
        store.setHosts([host])
        for _ in 0..<5 { try await Task.sleep(for: .milliseconds(10)) }

        #expect(console.dials.value == 1)
        #expect(store.hostStatuses[host.id] == .connected)
        #expect(console.resolved.noted.count == 1)
        store.setHosts([])
    }

    @Test func pathsHostDetailResolvedCostNoReconnectEither() async throws {
        let tmux = ScriptedTmuxHost()
        var bare = host
        bare.tmuxPaths = nil
        // Host detail's checks resolved and stored them before the Console's did.
        let console = console(over: tmux)
        console.store.setHosts([bare])
        console.store.setHosts([host])
        await console.store.resume()
        let store = console.store

        try await waitUntil("the server's answer") { store.hostStatuses[host.id] == .connected }

        #expect(console.dials.value == 1)
        #expect(await tmux.log.filter { $0.hasPrefix("probe") }.allSatisfy { $0 == "probe stored" })
        #expect(console.resolved.noted.isEmpty)
        store.setHosts([])
    }

    @Test func aTmuxThatMovedIsFoundAgainAndStored() async throws {
        let tmux = ScriptedTmuxHost()
        let console = await started(tmux)
        let store = console.store
        try await waitUntil("the server's answer") { store.hostStatuses[host.id] == .connected }

        await tmux.moveExecutable(to: "/usr/local/bin/tmux")

        try await waitUntil("the moved tmux") { !console.resolved.noted.isEmpty }
        let moved = try #require(TmuxPaths(executable: "/usr/local/bin/tmux", socket: ScriptedTmuxHost.socketPath()))
        #expect(console.resolved.noted == [moved])
        try await waitUntil("the server's answer") { store.tmuxServer(on: host.id)?.paths == moved }
        #expect(console.dials.value == 1)
        store.setHosts([])
    }

    @Test func anotherSocketNameIsAnotherConnection() async throws {
        let tmux = ScriptedTmuxHost(sockets: ["default", "work"])
        let console = await started(tmux)
        let store = console.store
        try await waitUntil("the server's answer") { store.hostStatuses[host.id] == .connected }

        var renamed = host
        renamed.sessionName = "work"
        store.setHosts([renamed])

        try await waitUntil("the other socket's server") {
            store.tmuxServer(on: host.id)?.paths == ScriptedTmuxHost.paths("work")
        }
        #expect(console.dials.value == 2)
        store.setHosts([])
    }

    // MARK: Lifecycle

    @Test func suspendingClosesTheConnectionAndResumingDialsAgain() async throws {
        let tmux = ScriptedTmuxHost()
        let console = await started(tmux)
        let store = console.store
        try await waitUntil("the server's answer") { store.hostStatuses[host.id] == .connected }

        await store.suspend()
        try await waitUntil("the suspension") { store.hostStatuses[host.id] == .suspended }
        #expect(await tmux.log.last == "close")
        #expect(store.tmuxServer(on: host.id) == nil)

        await store.resume()
        try await waitUntil("the server's answer") { store.hostStatuses[host.id] == .connected }
        #expect(console.dials.value == 2)
        store.setHosts([])
    }

    @Test func aConnectionThatFailsIsRetriedAndOneThatCannotWorkStops() async throws {
        let failures = Mutex<[TransportError]>([.sshUnreachable(detail: "refused"), .authenticationFailed])
        let store = ConsoleStore(
            makeTmuxSession: { _ in
                TmuxHostSession(
                    storedPaths: nil,
                    connect: { _ in
                        throw failures.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }
                    },
                    reconnectPolicy: ReconnectPolicy(
                        initialDelay: .milliseconds(10), multiplier: 1, maxDelay: .milliseconds(10)),
                    keepalive: nil)
            })
        store.setHosts([host])
        await store.resume()

        try await waitUntil("the failure that cannot be retried") {
            store.hostStatuses[host.id] == .failed(.authenticationFailed)
        }
        #expect(store.hostStandingFailures[host.id] == .authenticationFailed)
        store.setHosts([])
    }

    // MARK: Host integrations

    @Test func aTmuxHostJoinsUsageAccountsAndLiveActivities() throws {
        #expect(ServerKind.tmux.hasHostIntegrations)
        #expect(ServerKind.herdrTUI.hasHostIntegrations)
        #expect(ServerKind.herdrCore.hasHostIntegrations)
        #expect(!ServerKind.unconfirmed.hasHostIntegrations)

        let suite = "tmux-console-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let catalog = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        let tui = Host(address: "tui.example", username: "dev", serverKind: .herdrTUI)
        try catalog.add(tui)
        var added = Host(address: "mac.example", username: "dev", serverKind: .unconfirmed)
        try catalog.add(added)
        added = try catalog.confirmServerKind(.tmux, for: added.id)

        #expect(catalog.consoleHosts.map(\.id) == [tui.id, added.id])
        #expect(catalog.integratedHosts.map(\.id) == [tui.id, added.id])
        #expect(catalog.supportsLiveActivities(for: added.id))
        #expect(catalog.supportsLiveActivities(for: tui.id))
    }

    @Test func hostDetailFollowsTheConsoleReadingTheServer() {
        typealias Follow = HostOnboardingCoreFollow
        let notRunning = EventsSessionStatus.reconnecting(
            attempt: 2, delay: .seconds(2), failure: .tmuxServerNotRunning(socketName: "default"))
        #expect(Follow.reading(notRunning) == .notRunning)

        func action(_ reading: Follow.Reading, passed: Bool, waits: Bool) -> Follow.Action {
            Follow.action(
                afterConsoleReads: reading, serverKind: .tmux, phase: .finished, coreStart: .idle,
                reportPassed: passed, offersStart: waits)
        }
        // Checks that passed read a server that has since stopped.
        #expect(action(.notRunning, passed: true, waits: false) == .runChecks)
        // Checks that found no server read one that has since started.
        #expect(action(.connected, passed: false, waits: true) == .runChecks)
        #expect(action(.connected, passed: true, waits: false) == .none)
        #expect(action(.notRunning, passed: false, waits: true) == .none)

        // Checks that proved tmux is now usable or running wake a Console still
        // stuck on an earlier install check or server backoff.
        #expect(
            Follow.action(
                afterTmuxChecks: false, isWaitingForServer: true, serverKind: .tmux,
                status: .failed(.tmuxNotInstalled)) == .wakeConsole)
        #expect(
            Follow.action(
                afterTmuxChecks: false, isWaitingForServer: true, serverKind: .tmux,
                status: .failed(.tmuxUpdateRequired(version: "3.2a"))) == .wakeConsole)
        #expect(
            Follow.action(
                afterTmuxChecks: true, isWaitingForServer: false, serverKind: .tmux,
                status: notRunning) == .wakeConsole)
        #expect(
            Follow.action(
                afterTmuxChecks: false, isWaitingForServer: true, serverKind: .tmux,
                status: notRunning) == .none)
        #expect(
            Follow.action(
                afterTmuxChecks: true, isWaitingForServer: false, serverKind: .herdrCore,
                status: .failed(.tmuxNotInstalled)) == .none)
    }

    // MARK: Unknown status explanations and Grok Build's edit

    @Test func unknownAgentsExplainTheirStatusAndOfferGrokBuildsEdit() async throws {
        let tmux = ScriptedTmuxHost()
        await tmux.setPanes([
            .make(pane: 0, processID: 900, command: "codex", hasPipe: true, pipeMark: "", arguments: ["codex"]),
            .make(pane: 1, processID: 1000, command: "grok", arguments: ["grok"]),
            .make(
                pane: 2, processID: 1100, command: "claude",
                status: "state=idle:app=claude-code:turn=1:blocked=0", arguments: ["claude"]),
        ])
        await tmux.setProcessEnvironment([:], forProcess: 1000, name: "zsh")
        await tmux.setProcessEnvironment(["GROK_HOME": "/opt/grok"], forProcess: 2000, name: "grok", parent: 1000)

        let console = await started(tmux)
        let store = console.store
        defer { store.setHosts([]) }
        try await waitUntil("the server's inventory") { !store.hostsAwaitingSnapshot.contains(host.id) }

        let pipedID = ConsoleAgent.ID(hostID: host.id, paneID: "%0")
        let grokID = ConsoleAgent.ID(hostID: host.id, paneID: "%1")
        let claudeID = ConsoleAgent.ID(hostID: host.id, paneID: "%2")

        let piped = try #require(store.coreStatusExplanations[pipedID])
        #expect(
            piped.text
                == "Codex has no status because this Pane already has a pipe-pane of your own, which Heeler leaves alone.")
        #expect(!piped.offersGrokBuildEdit)
        #expect(store.grokBuildEditFlow(for: piped, on: host.id) == nil)
        #expect(store.coreStatusExplanations[claudeID] == nil)

        let grok = try #require(store.coreStatusExplanations[grokID])
        #expect(grok.offersGrokBuildEdit)
        let flow = try #require(store.grokBuildEditFlow(for: grok, on: host.id))

        await flow.review()
        guard case .review(let change) = flow.phase else {
            Issue.record("expected a review, got \(flow.phase)")
            return
        }
        #expect(change.path == "/opt/grok/config.toml")
        #expect(await tmux.hostFiles["/opt/grok/config.toml"] == nil)

        await flow.accept()
        #expect(
            await tmux.hostFiles["/opt/grok/config.toml"]
                == Data("[ui.notifications]\nprogram_status = \"on\"\n".utf8))
        let applied = try #require(store.harnessEdits.edits(on: host.id).first)
        #expect(applied.path == "/opt/grok/config.toml")

        await store.harnessEditFlow(for: applied, on: host.id).undo()
        #expect(await tmux.hostFiles["/opt/grok/config.toml"] == nil)
        #expect(store.harnessEdits.edits(on: host.id).isEmpty)

        await tmux.changePanes { panes in
            panes[1].status = "state=idle:app=grok-build:turn=0:blocked=0"
        }
        try await waitUntil("Grok Build's reported status") {
            store.coreStatusExplanations[grokID] == nil
        }
    }

    @Test func grokBuildsEditReadsDefaultHomeOrRefusesWhenEnvironmentCannotBeRead() async throws {
        let tmux = ScriptedTmuxHost()
        await tmux.setPanes([
            .make(pane: 0, processID: 1200, command: "grok", arguments: ["grok"]),
            .make(pane: 1, processID: 1300, command: "grok", arguments: ["grok"]),
        ])
        await tmux.setProcessEnvironment([:], forProcess: 1200, name: "grok")
        // In `%1`, Grok Build exited back to zsh before the user reviewed the edit.
        await tmux.setProcessEnvironment([:], forProcess: 1300, name: "zsh")

        let console = await started(tmux)
        let store = console.store
        defer { store.setHosts([]) }
        try await waitUntil("the server's inventory") { !store.hostsAwaitingSnapshot.contains(host.id) }

        let directFlow = store.grokBuildEditFlow(on: host.id, process: 1200)
        await directFlow.review()
        guard case .review(let directChange) = directFlow.phase else {
            Issue.record("expected a review, got \(directFlow.phase)")
            return
        }
        #expect(directChange.path == "\(ScriptedTmuxHost.home)/.grok/config.toml")

        let exitedFlow = store.grokBuildEditFlow(on: host.id, process: 1300)
        await exitedFlow.review()
        #expect(
            exitedFlow.phase
                == .failed(
                    "Heeler couldn't read this Agent's environment, so it can't tell which file to change. Nothing was written."))

        await tmux.makeProcessEnvironmentUnavailable(forProcess: 1200)
        let unreadableFlow = store.grokBuildEditFlow(on: host.id, process: 1200)
        await unreadableFlow.review()
        #expect(
            unreadableFlow.phase
                == .failed(
                    "Heeler couldn't read this Agent's environment, so it can't tell which file to change. Nothing was written."))
        #expect(await tmux.hostFiles.isEmpty)
    }

    @Test func resolvingMovedTmuxPathsUpdatesStoredHelperPathsOnlyWherePresent() async throws {
        let movedPaths = try #require(
            TmuxPaths(executable: "/usr/local/bin/tmux", socket: ScriptedTmuxHost.socketPath("default")))
        let pathsFile = "\(ScriptedTmuxHost.home)/Library/Application Support/heeler/host-helper/tmux/default/paths.json"

        // Without the Helper or placed hooks, resolving moved paths writes nothing.
        let cleanTmux = ScriptedTmuxHost()
        await cleanTmux.moveExecutable(to: "/usr/local/bin/tmux")
        let cleanConsole = await started(cleanTmux)
        defer { cleanConsole.store.setHosts([]) }
        try await waitUntil("the moved paths in the catalog") {
            cleanConsole.resolved.noted == [movedPaths]
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await cleanTmux.helper.files[pathsFile] == nil)

        // With the Helper installed, resolving moved paths updates `paths.json`.
        let helperTmux = ScriptedTmuxHost()
        await helperTmux.helper.installApp()
        await helperTmux.moveExecutable(to: "/usr/local/bin/tmux")
        let helperConsole = await started(helperTmux)
        defer { helperConsole.store.setHosts([]) }
        for _ in 0..<500 {
            if await helperTmux.helper.files[pathsFile]?.contents == TmuxClaudeCodeHooks.storedPaths(movedPaths) {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await helperTmux.helper.files[pathsFile]?.contents == TmuxClaudeCodeHooks.storedPaths(movedPaths))
    }

    @Test func aTmuxAgentsComposerStagesAnImageAndAFileThroughHostServices() async throws {
        let tmux = ScriptedTmuxHost()
        await tmux.setPanes([
            .make(pane: 0, processID: 1400, command: "claude", path: "/work/app", arguments: ["claude"]),
        ])
        let console = await started(tmux)
        let store = console.store
        defer { store.setHosts([]) }
        try await waitUntil("the claude Agent") { !store.agents.isEmpty }

        let agent = try #require(store.agents.first)
        let session = store.composerSession(for: agent)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24), format: format).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        try #require(session.staging.begin(.photo(DataImageSelection(data: try #require(image.pngData())))) != nil)
        try await waitUntil("the staged image") {
            if case .completed(let outcome) = session.staging.state { return outcome.medium == .image }
            return false
        }

        let contents = Data("tmux notes".utf8)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("tmux-staging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fileURL = folder.appendingPathComponent("meeting notes.txt")
        try contents.write(to: fileURL)
        try #require(session.staging.begin(.file(fileURL)) != nil)
        try await waitUntil("the staged file") {
            if case .completed(let outcome) = session.staging.state { return outcome.medium == .file }
            return false
        }

        let staged = await tmux.stagedFiles
        #expect(staged.map(\.path) == [
            "/tmp/heeler-stage/stage-0/image.jpg", "/tmp/heeler-stage/stage-1/meeting_notes.txt",
        ])
        #expect(staged.last?.contents == contents)
        #expect(session.composer.readyImagePaths == ["/tmp/heeler-stage/stage-0/image.jpg"])
        #expect(session.composer.draft == "/tmp/heeler-stage/stage-1/meeting_notes.txt ")
        #expect(
            session.composer.composedDraft
                == "/tmp/heeler-stage/stage-1/meeting_notes.txt /tmp/heeler-stage/stage-0/image.jpg ")

        await tmux.failStages(with: [.sftpUnavailable])
        let failingFile = folder.appendingPathComponent("retry.txt")
        try Data("retry".utf8).write(to: failingFile)
        try #require(session.staging.begin(.file(failingFile)) != nil)
        try await waitUntil("the SFTP refusal") {
            if case .failed = session.staging.state { return true }
            return false
        }
    }

    @Test func aTmuxHostReadsChangesAndSkillsThroughHostServices() async throws {
        let tmux = ScriptedTmuxHost()
        await tmux.setPanes([
            .make(pane: 0, processID: 1500, command: "claude", path: "/work/app", arguments: ["claude"]),
        ])
        let expectedChanges = CheckoutChangesRead(
            changes: CheckoutChanges(
                checkout: CheckoutLocation(
                    topLevel: Data("/work/app".utf8), isLinkedWorktree: false, displayPath: "/work/app"),
                head: CheckoutHead(branch: .named("main"), commit: "abc", latestCommit: nil),
                files: [
                    ChangedFile(
                        path: Data("src/app.swift".utf8), originalPath: nil, kind: .modified,
                        staging: .unstaged)
                ]),
            directoryPrefix: Data())
        let expectedPatch = FilePatch(files: [], isTruncated: false)
        let expectedUntracked = UntrackedDirectoryListing(
            directory: Data("newdir/".utf8),
            entries: [
                ChangedFile(
                    path: Data("newdir/file.swift".utf8), originalPath: nil, kind: .untracked,
                    staging: .unstaged)
            ],
            total: 1,
            isTruncated: false,
            isSeparateRepository: false,
            limitNotice: nil)
        let skillPath = "/work/app/.claude/skills/tmux-review/SKILL.md"
        let expectedSkills = [
            AgentSkill(scope: .project, name: "tmux-review", description: "Inspect diff", path: skillPath)
        ]
        await tmux.setChanges(expectedChanges)
        await tmux.setFilePatch(expectedPatch)
        await tmux.setUntrackedDirectory(expectedUntracked)
        await tmux.setSkills(expectedSkills, files: [skillPath: "# tmux-review\n"])

        let console = await started(tmux)
        let store = console.store
        defer { store.setHosts([]) }
        try await waitUntil("the connected server") { store.hostStatuses[host.id] == .connected }

        let changes = try await store.readChanges(ChangesReadRequest(directory: "/work/app"), on: host.id)
        let patch = try await store.readFilePatch(
            FilePatchRequest(topLevel: Data("/work/app".utf8), path: Data("src/app.swift".utf8), isUntracked: false),
            on: host.id)
        let untracked = try await store.listUntrackedDirectory(
            UntrackedDirectoryRequest(topLevel: Data("/work/app".utf8), directory: Data("newdir/".utf8)),
            on: host.id)
        let skills = try await store.fetchSkills(kind: .claude, projectRoot: "/work/app", on: host.id)
        let skillDocument = try await store.readSkillFile(path: skillPath, on: host.id)

        #expect(changes == expectedChanges)
        #expect(patch == expectedPatch)
        #expect(untracked == expectedUntracked)
        #expect(skills == expectedSkills)
        #expect(skillDocument == "# tmux-review\n")
        #expect(await tmux.changesReads == [ChangesReadRequest(directory: "/work/app")])
        #expect(await tmux.skillQueries == [SkillListQuery(kind: .claude, projectRoot: "/work/app")])
        #expect(await tmux.readSkillPaths == [skillPath])
    }

    @Test func networkChangeRevalidationBoundsAnInFlightTmuxProbeAndSkipsInitialBackoff() async throws {
        let paths = try #require(TmuxPaths(executable: "/usr/bin/tmux", socket: "/tmp/tmux-1000/default"))
        let server = TmuxServerStatus(
            instance: TmuxServerInstance(pid: 42, startTime: 1_700_000_000),
            version: "3.4",
            paths: paths)
        let first = HangingSecondAskTmuxTransport(server: server)
        let second = HangingSecondAskTmuxTransport(server: server, hangOnSecondAsk: false)
        let dialCount = Mutex(0)
        let session = TmuxHostSession(
            storedPaths: server.paths,
            connect: { _ in
                let index = dialCount.withLock { count -> Int in
                    count += 1
                    return count
                }
                return index == 1 ? first : second
            },
            reconnectPolicy: ReconnectPolicy(initialDelay: .seconds(10), multiplier: 2, maxDelay: .seconds(30)),
            keepalive: KeepalivePolicy(interval: .seconds(60), timeout: .seconds(15)))
        var updates = session.updates.makeAsyncIterator()

        await session.resume()
        #expect(await updates.next() == .status(.connecting))
        #expect(await updates.next() == .status(.connected))
        #expect(await updates.next() == .server(server))

        // Start an unbounded revalidation (as on foreground return) whose probe hangs.
        await session.revalidate()
        await first.waitUntilSecondAskEntered()

        // Network changes while that probe is already in flight.
        let started = ContinuousClock.now
        await session.revalidate(timeout: .milliseconds(60))

        // The in-flight probe must time out promptly, abandon the dead connection,
        // and reconnect with zero backoff instead of waiting for the 10s policy delay.
        var reconnectingStatus: EventsSessionStatus?
        while let update = await updates.next() {
            if case .status(.reconnecting(let attempt, let delay, let failure)) = update {
                reconnectingStatus = .reconnecting(attempt: attempt, delay: delay, failure: failure)
                break
            }
        }
        guard case .reconnecting(let attempt, let delay, .timedOut) = reconnectingStatus else {
            Issue.record("expected immediate timed-out reconnecting status, got \(String(describing: reconnectingStatus))")
            await first.releaseSecondAsk()
            await session.end()
            return
        }
        #expect(attempt == 1)
        #expect(delay == .zero)
        #expect(await first.abandonedCount == 1)
        #expect(started.duration(to: .now) < .seconds(2))

        // Second transport answers immediately.
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            if dialCount.withLock({ $0 }) == 2, await second.statusCallCount >= 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(dialCount.withLock { $0 } == 2)
        #expect(await second.statusCallCount >= 1)
        await first.releaseSecondAsk()
        await session.end()
    }

    @Test func onboardingStartTmuxRunsShellSessionAndRechecksOnLinuxAndShowsManualInstructionsOnMacOS() async throws {
        func makeOnboarding(_ host: Host, tmux: ScriptedTmuxHost) -> HostOnboardingStore {
            let connector = FakeTransportConnector(
                outcome: .connects(pingResult: .failure(.cancelled)),
                tmux: tmux)
            return HostOnboardingStore(
                host: host,
                connector: connector,
                knownHosts: InMemoryKnownHostsStore(),
                credentials: HostCredentialsProvider(
                    deviceKeys: DeviceKeyStore(secrets: InMemorySecretStore()),
                    rsaKeys: RSAKeyStore(secrets: InMemorySecretStore()),
                    secrets: InMemorySecretStore()))
        }

        let linuxTmux = ScriptedTmuxHost(sockets: [], kernel: "Linux", shell: "/bin/bash")
        let linuxHost = Host(
            address: "linux.example", username: "dev", serverKind: .tmux, sessionName: "work",
            tmuxPaths: ScriptedTmuxHost.paths("work"))
        let linuxStore = makeOnboarding(linuxHost, tmux: linuxTmux)

        await linuxStore.runChecks()
        #expect(linuxStore.phase == .finished)
        #expect(linuxStore.isWaitingForTmuxServer)
        #expect(linuxStore.tmuxStartOffer == .start)
        #expect(linuxStore.tmuxStart == .idle)
        #expect(await linuxTmux.commands.isEmpty)

        linuxStore.requestTmuxStart()
        #expect(linuxStore.tmuxStartConfirmation == TmuxStartConfirmation(socket: "work"))
        linuxStore.cancelTmuxStart()
        #expect(linuxStore.tmuxStartConfirmation == nil)

        linuxStore.requestTmuxStart()
        await linuxStore.confirmTmuxStart()
        #expect(linuxStore.report == .allPassed)
        #expect(linuxStore.tmuxStatus != nil)
        #expect(linuxStore.tmuxStartOffer == nil)
        #expect(linuxStore.tmuxStart == .started(socket: "work"))
        let expectedStart = try TmuxLaunch.shellSession(
            NewWorkspaceSpec(directory: ScriptedTmuxHost.home, label: nil),
            tab: nil,
            on: TmuxLaunch.Server(
                paths: ScriptedTmuxHost.paths("work"), shell: "/bin/bash", kernel: "Linux",
                running: false, openCodeVersion: nil))
        #expect(await linuxTmux.commands == [String(decoding: expectedStart.script, as: UTF8.self)])
        #expect(await linuxTmux.log.contains("command login"))

        let macTmux = ScriptedTmuxHost(sockets: [], kernel: "Darwin", shell: "/bin/zsh")
        let macDefaultHost = Host(
            address: "mac.example", username: "dev", serverKind: .tmux,
            tmuxPaths: ScriptedTmuxHost.paths())
        let macDefaultStore = makeOnboarding(macDefaultHost, tmux: macTmux)
        await macDefaultStore.runChecks()
        #expect(macDefaultStore.isWaitingForTmuxServer)
        #expect(macDefaultStore.tmuxStartOffer == .instructions(command: "tmux"))
        macDefaultStore.requestTmuxStart()
        #expect(macDefaultStore.tmuxStartConfirmation == nil)
        await macDefaultStore.confirmTmuxStart()
        #expect(macDefaultStore.tmuxStart == .idle)
        #expect(await macTmux.commands.isEmpty)

        let macNamedHost = Host(
            address: "mac.example", username: "dev", serverKind: .tmux, sessionName: "work",
            tmuxPaths: ScriptedTmuxHost.paths("work"))
        let macNamedStore = makeOnboarding(macNamedHost, tmux: macTmux)
        await macNamedStore.runChecks()
        #expect(macNamedStore.tmuxStartOffer == .instructions(command: "tmux -L work"))
        #expect(await macTmux.commands.isEmpty)
    }
}

private actor HangingSecondAskTmuxTransport: TmuxTransport {
    nonisolated let routeID: UUID? = nil
    nonisolated let hostServices: any HostServices = ScriptedTmuxHost()
    nonisolated let hostHelperHost: any HostHelperHost = ScriptedTmuxHost()

    private let server: TmuxServerStatus
    private let hangOnSecondAsk: Bool
    private(set) var statusCallCount = 0
    private(set) var abandonedCount = 0
    private var closed = false
    private var enteredSecondAsk = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseSecondAskFlag = false
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    init(server: TmuxServerStatus, hangOnSecondAsk: Bool = true) {
        self.server = server
        self.hangOnSecondAsk = hangOnSecondAsk
    }

    var isConnected: Bool { !closed }

    func status(deadline: Duration?) async throws -> TmuxServerStatus {
        statusCallCount += 1
        if hangOnSecondAsk, statusCallCount == 2 {
            enteredSecondAsk = true
            let waiters = enteredWaiters
            enteredWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
            if !releaseSecondAskFlag {
                await withCheckedContinuation { releaseWaiters.append($0) }
            }
            throw TransportError.sshUnreachable(detail: "released")
        }
        return server
    }

    func waitUntilSecondAskEntered() async {
        if enteredSecondAsk { return }
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    func releaseSecondAsk() {
        releaseSecondAskFlag = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    func resolvedPaths() -> TmuxPaths? { nil }
    func hostFacts() -> TmuxHostFacts { TmuxHostFacts(paths: server.paths, kernel: "Linux", shell: "/bin/sh") }
    func adoptStoredPaths(_ storedPaths: TmuxPaths?) {}
    func runTmuxScript(_ script: Data, throughLoginShell: Bool) async throws -> GitExecResult {
        GitExecResult(stdout: Data(), stderr: Data(), exitStatus: 0)
    }
    func inventory() async throws -> AsyncThrowingStream<TmuxInventoryLoop.Event, any Error> {
        let (stream, continuation) = AsyncThrowingStream<TmuxInventoryLoop.Event, any Error>.makeStream()
        continuation.onTermination = { _ in }
        return stream
    }
    func attachPane(_ pane: String, request: TerminalAttachRequest) async throws -> TerminalAttachSession {
        throw TransportError.tmuxPaneGone
    }
    func readPaneForeground(_ pane: String) async throws -> TmuxPaneForeground {
        throw TransportError.tmuxPaneGone
    }
    func close() async throws { closed = true }
    func abandon() async {
        abandonedCount += 1
        closed = true
    }
}
