import Foundation
import Testing

import HeelerCore
import HeelerExtensionCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport

/// New Agent opening on what a Host last reported while it asks again: the
/// form over a scripted Host that can be held mid-ask.
@MainActor
@Suite("New Agent opens on the Agents a Host last reported", .timeLimit(.minutes(1)))
struct StartAgentDetectionCacheTests {
    private let hostA = Host.fixture(address: "a.example")
    private let hostB = Host.fixture(address: "b.example")
    private let recents = RecentLaunchStore(defaults: InMemoryUserDefaults())

    /// A Host's detection, with the memory `ConsoleStore` keeps of it: an ask
    /// that succeeds is remembered, as the Console remembers it.
    @MainActor
    private final class ScriptedDetection {
        var kinds: [Host.ID: [SupportedAgentKind]] = [:]
        var templates: [Host.ID: [AgentTemplate]] = [:]
        var kindsFailure: TransportError?
        var templatesFailure: TransportError?
        var known: [Host.ID: StartAgentStore.DetectedAgents] = [:]
        var isHeld = false
        private(set) var kindAsks = 0
        private var waiters: [CheckedContinuation<Void, Never>] = []

        var heldAsks: Int { waiters.count }

        func release() {
            isHeld = false
            let resuming = waiters
            waiters.removeAll()
            for waiter in resuming { waiter.resume() }
        }

        private func hold() async {
            guard isHeld else { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func askTemplates(_ hostID: Host.ID) async throws -> [AgentTemplate] {
            await hold()
            if let templatesFailure { throw templatesFailure }
            let found = templates[hostID] ?? []
            known[hostID] = StartAgentStore.DetectedAgents(
                kinds: known[hostID]?.kinds ?? [], templates: found)
            return found
        }

        func askKinds(_ hostID: Host.ID) async throws -> [SupportedAgentKind] {
            kindAsks += 1
            await hold()
            if let kindsFailure { throw kindsFailure }
            let found = kinds[hostID] ?? []
            known[hostID] = StartAgentStore.DetectedAgents(
                kinds: found, templates: known[hostID]?.templates ?? [])
            return found
        }
    }

    private func form(_ detection: ScriptedDetection, selecting host: Host? = nil) -> StartAgentStore {
        let form = StartAgentStore(
            hosts: [hostA, hostB],
            workspaces: { _ in [] },
            existingAgentNames: { _ in [] },
            discoverAgentKinds: { try await detection.askKinds($0) },
            discoverTemplates: { try await detection.askTemplates($0) },
            knownAgents: { detection.known[$0] },
            remoteHome: { _ in "/home/dev" },
            start: { _, _, _ in throw TransportError.cancelled },
            awaitAgentVisible: { _ in },
            recents: recents)
        form.selectedHostID = (host ?? hostA).id
        return form
    }

    private func until(
        _ what: Comment, _ condition: @MainActor () -> Bool,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        var budget = PollBudget(.seconds(15))
        while budget.hasTimeLeft {
            if condition() { break }
            try await budget.nextPoll()
        }
        #expect(condition(), what, sourceLocation: sourceLocation)
    }

    private static func template(_ name: String, _ description: String = "") -> AgentTemplate {
        AgentTemplate(name: name, description: description)
    }

    @Test func theFirstOpenForAHostWaitsForItsAnswer() async throws {
        let detection = ScriptedDetection()
        detection.kinds[hostA.id] = [.claude, .codex]
        detection.isHeld = true
        let form = form(detection)

        let asking = Task { await form.discoverAgents() }
        try await until("the ask reaches the Host") { detection.heldAsks == 1 }

        #expect(form.agentDiscoveryState == .loading)
        #expect(form.availableAgentKinds.isEmpty)
        #expect(!form.isRefreshingAgents)

        detection.release()
        await asking.value
        #expect(form.agentDiscoveryState == .loaded)
        #expect(form.availableAgentKinds == [.claude, .codex])
        #expect(form.selectedAgentKind == .claude)
    }

    @Test func aSecondOpenShowsTheLastAnswerWhileTheHostIsAskedAgain() async throws {
        let detection = ScriptedDetection()
        detection.kinds[hostA.id] = [.claude, .codex]
        detection.templates[hostA.id] = [Self.template("review")]
        recents.rememberAgentKind(.codex)
        await form(detection).discoverAgents()

        detection.kinds[hostA.id] = [.codex, .gemini]
        detection.templates[hostA.id] = [Self.template("review"), Self.template("ship")]
        detection.isHeld = true
        let second = form(detection)
        let asking = Task { await second.discoverAgents() }
        try await until("the ask reaches the Host") { detection.heldAsks == 1 }

        #expect(second.agentDiscoveryState == .loaded)
        #expect(second.availableAgentKinds == [.claude, .codex])
        #expect(second.availableTemplates == [Self.template("review")])
        #expect(second.selectedAgentKind == .codex)
        #expect(second.isRefreshingAgents)

        detection.release()
        await asking.value

        #expect(second.agentDiscoveryState == .loaded)
        #expect(second.availableAgentKinds == [.codex, .gemini])
        #expect(second.availableTemplates == [Self.template("review"), Self.template("ship")])
        #expect(second.selectedAgentKind == .codex)
        #expect(!second.isRefreshingAgents)
        #expect(detection.kindAsks == 2)
    }

    @Test func aLastAnswerWithNothingToOfferIsAskedForAgainBehindTheSpinner() async throws {
        let detection = ScriptedDetection()
        detection.known[hostA.id] = StartAgentStore.DetectedAgents(kinds: [])
        detection.kinds[hostA.id] = [.claude]
        detection.isHeld = true
        let form = form(detection)

        let asking = Task { await form.discoverAgents() }
        try await until("the ask reaches the Host") { detection.heldAsks == 1 }

        #expect(form.agentDiscoveryState == .loading)
        detection.release()
        await asking.value
        #expect(form.availableAgentKinds == [.claude])
    }

    @Test func anAskThatFailsBehindTheLastAnswerLeavesItInPlace() async throws {
        let detection = ScriptedDetection()
        detection.kinds[hostA.id] = [.claude, .codex]
        detection.templates[hostA.id] = [Self.template("review")]
        await form(detection).discoverAgents()

        detection.kindsFailure = .sshUnreachable(detail: "gone")
        detection.templatesFailure = .sshUnreachable(detail: "gone")
        let second = form(detection)
        await second.discoverAgents()

        #expect(second.agentDiscoveryState == .loaded)
        #expect(second.availableAgentKinds == [.claude, .codex])
        #expect(second.availableTemplates == [Self.template("review")])
        #expect(second.selectedAgentKind == .claude)
        #expect(!second.isRefreshingAgents)
    }

    @Test func templatesAnsweredBehindTheLastAnswerShowWhenTheKindsAskFails() async throws {
        let detection = ScriptedDetection()
        detection.kinds[hostA.id] = [.claude, .codex]
        detection.templates[hostA.id] = [Self.template("review")]
        await form(detection).discoverAgents()

        detection.kindsFailure = .sshUnreachable(detail: "gone")
        detection.templates[hostA.id] = [Self.template("plan")]
        let second = form(detection)
        await second.discoverAgents()

        #expect(second.agentDiscoveryState == .loaded)
        #expect(second.availableAgentKinds == [.claude, .codex])
        #expect(second.availableTemplates == [Self.template("plan")])
    }

    @Test func anAskThatFailedBehindTheLastAnswerIsMadeAgainOnceTheHostIsBack() async throws {
        let detection = ScriptedDetection()
        detection.kinds[hostA.id] = [.claude, .codex]
        await form(detection).discoverAgents()
        detection.kindsFailure = .sshUnreachable(detail: "gone")
        let second = form(detection)
        await second.discoverAgents()
        second.selectedAgentKind = .codex

        detection.kindsFailure = nil
        detection.kinds[hostA.id] = [.claude, .codex, .gemini]
        await second.rediscoverAgentsAfterReconnect()

        #expect(second.availableAgentKinds == [.claude, .codex, .gemini])
        #expect(second.selectedAgentKind == .codex)

        let asks = detection.kindAsks
        await second.rediscoverAgentsAfterReconnect()
        #expect(detection.kindAsks == asks)
    }

    @Test func aPickMadeWhileTheHostIsAskedAgainStaysWhenTheHostStillHasIt() async throws {
        let detection = ScriptedDetection()
        detection.kinds[hostA.id] = [.claude, .codex]
        await form(detection).discoverAgents()

        detection.kinds[hostA.id] = [.gemini, .codex]
        detection.isHeld = true
        let second = form(detection)
        let asking = Task { await second.discoverAgents() }
        try await until("the ask reaches the Host") { detection.heldAsks == 1 }
        #expect(second.selectedAgentKind == .claude)
        second.selectedAgentKind = .codex

        detection.release()
        await asking.value

        #expect(second.availableAgentKinds == [.gemini, .codex])
        #expect(second.selectedAgentKind == .codex)
        #expect(second.selectedTemplate == nil)
    }

    @Test func aPickTheHostNoLongerHasFallsBackAsDetectionPicks() async throws {
        let detection = ScriptedDetection()
        detection.kinds[hostA.id] = [.claude, .codex, .gemini]
        await form(detection).discoverAgents()

        detection.kinds[hostA.id] = [.gemini, .claude]
        detection.isHeld = true
        recents.rememberAgentKind(.claude)
        let second = form(detection)
        let asking = Task { await second.discoverAgents() }
        try await until("the ask reaches the Host") { detection.heldAsks == 1 }
        second.selectedAgentKind = .codex

        detection.release()
        await asking.value

        #expect(second.availableAgentKinds == [.gemini, .claude])
        #expect(second.selectedAgentKind == .claude)
    }

    @Test func anUntouchedFormPicksAgainFromTheNewAnswerAsDetectionWould() async throws {
        let detection = ScriptedDetection()
        recents.rememberAgentKind(.codex)
        detection.known[hostA.id] = StartAgentStore.DetectedAgents(kinds: [.claude])
        detection.kinds[hostA.id] = [.claude, .codex]
        detection.isHeld = true
        let form = form(detection)
        let asking = Task { await form.discoverAgents() }
        try await until("the ask reaches the Host") { detection.heldAsks == 1 }
        #expect(form.selectedAgentKind == .claude)

        detection.release()
        await asking.value

        #expect(form.selectedAgentKind == .codex)
    }

    @Test func aPickOfTheKindTheFormOpenedOnIsStillAPick() async throws {
        let detection = ScriptedDetection()
        recents.rememberAgentKind(.codex)
        detection.known[hostA.id] = StartAgentStore.DetectedAgents(kinds: [.claude])
        detection.kinds[hostA.id] = [.claude, .codex]
        detection.isHeld = true
        let form = form(detection)
        let asking = Task { await form.discoverAgents() }
        try await until("the ask reaches the Host") { detection.heldAsks == 1 }
        form.selectedAgent = .kind(.claude)

        detection.release()
        await asking.value

        #expect(form.selectedAgentKind == .claude)
    }

    @Test func aHostWithTemplatesAndAShellThatFailsOpensOnItsTemplates() async throws {
        let detection = ScriptedDetection()
        detection.templates[hostA.id] = [Self.template("review"), Self.template("ship")]
        detection.kindsFailure = .sshUnreachable(detail: "no shell")
        let first = form(detection)
        await first.discoverAgents()
        guard case .failed = first.agentDiscoveryState else {
            Issue.record("The first open reads \(first.agentDiscoveryState)")
            return
        }
        #expect(first.selectedTemplate == Self.template("review"))

        detection.isHeld = true
        let second = form(detection)
        let asking = Task { await second.discoverAgents() }
        try await until("the ask reaches the Host") { detection.heldAsks == 1 }

        #expect(second.agentDiscoveryState == .loaded)
        #expect(second.availableAgentKinds.isEmpty)
        #expect(second.availableTemplates == first.availableTemplates)
        #expect(second.selectedTemplate == Self.template("review"))
        #expect(second.isRefreshingAgents)
        second.selectedAgent = .template(Self.template("ship"))

        detection.release()
        await asking.value

        // As the open that waited ends: the shell's failure, over the Templates.
        #expect(second.agentDiscoveryState == first.agentDiscoveryState)
        #expect(second.availableTemplates == first.availableTemplates)
        #expect(second.selectedTemplate == Self.template("ship"))
        #expect(!second.isRefreshingAgents)
    }

    @Test func aTemplatePickedWhileTheHostIsAskedAgainFollowsTheHostsTemplates() async throws {
        let detection = ScriptedDetection()
        detection.kinds[hostA.id] = [.claude]
        detection.templates[hostA.id] = [Self.template("review"), Self.template("ship")]
        await form(detection).discoverAgents()

        detection.templates[hostA.id] = [Self.template("review", "Reads a change")]
        detection.isHeld = true
        let kept = form(detection)
        var asking = Task { await kept.discoverAgents() }
        try await until("the ask reaches the Host") { detection.heldAsks == 1 }
        kept.selectedAgent = .template(Self.template("review"))
        detection.release()
        await asking.value

        #expect(kept.selectedTemplate == Self.template("review", "Reads a change"))
        #expect(kept.selectedAgentKind == nil)

        detection.templates[hostA.id] = [Self.template("ship")]
        detection.isHeld = true
        let gone = form(detection)
        asking = Task { await gone.discoverAgents() }
        try await until("the ask reaches the Host") { detection.heldAsks == 1 }
        gone.selectedAgent = .template(Self.template("review", "Reads a change"))
        detection.release()
        await asking.value

        #expect(gone.selectedTemplate == nil)
        #expect(gone.selectedAgentKind == .claude)
    }

    @Test func aTemplatePickedBeforeTheShellFailedIsKeptWhenTheHostIsAskedAgain() async throws {
        let detection = ScriptedDetection()
        detection.templates[hostA.id] = [Self.template("review"), Self.template("ship")]
        detection.kindsFailure = .sshUnreachable(detail: "no shell")
        await form(detection).discoverAgents()

        detection.isHeld = true
        let stillFailing = form(detection)
        var asking = Task { await stillFailing.discoverAgents() }
        try await until("the ask reaches the Host") { detection.heldAsks == 1 }
        stillFailing.selectedAgent = .template(Self.template("ship"))
        detection.release()
        await asking.value
        guard case .failed = stillFailing.agentDiscoveryState else {
            Issue.record("The open reads \(stillFailing.agentDiscoveryState)")
            return
        }

        await stillFailing.rediscoverAgentsAfterReconnect()

        guard case .failed = stillFailing.agentDiscoveryState else {
            Issue.record("The retry reads \(stillFailing.agentDiscoveryState)")
            return
        }
        #expect(stillFailing.selectedTemplate == Self.template("ship"))

        detection.isHeld = true
        let recovering = form(detection)
        asking = Task { await recovering.discoverAgents() }
        try await until("the ask reaches the Host") { detection.heldAsks == 1 }
        recovering.selectedAgent = .template(Self.template("ship"))
        detection.release()
        await asking.value
        detection.kindsFailure = nil
        detection.kinds[hostA.id] = [.claude]

        await recovering.rediscoverAgentsAfterReconnect()

        #expect(recovering.agentDiscoveryState == .loaded)
        #expect(recovering.availableAgentKinds == [.claude])
        #expect(recovering.selectedTemplate == Self.template("ship"))
        #expect(recovering.selectedAgentKind == nil)
    }

    @Test func aHostThatComesBackWhileItIsAskedIsAskedAgain() async throws {
        let detection = ScriptedDetection()
        detection.kinds[hostA.id] = [.claude, .codex]
        await form(detection).discoverAgents()

        detection.isHeld = true
        let second = form(detection)
        let asking = Task { await second.discoverAgents() }
        try await until("the ask reaches the Host") { detection.heldAsks == 1 }
        // The link the first ask went out on is gone; its answer, if any,
        // is the old link's.
        let again = Task { await second.rediscoverAgentsAfterReconnect() }
        try await until("the second ask reaches the Host") { detection.heldAsks == 2 }
        #expect(second.agentDiscoveryState == .loaded)
        #expect(second.availableAgentKinds == [.claude, .codex])
        #expect(second.isRefreshingAgents)

        detection.kinds[hostA.id] = [.codex]
        detection.release()
        await asking.value
        await again.value

        #expect(second.availableAgentKinds == [.codex])
        #expect(!second.isRefreshingAgents)
    }

    @Test func anotherHostNeverOpensOnThisHostsAnswer() async throws {
        let detection = ScriptedDetection()
        detection.kinds[hostA.id] = [.claude, .codex]
        detection.kinds[hostB.id] = [.gemini]
        await form(detection).discoverAgents()

        detection.isHeld = true
        let other = form(detection, selecting: hostB)
        let asking = Task { await other.discoverAgents() }
        try await until("the ask reaches the Host") { detection.heldAsks == 1 }

        #expect(other.agentDiscoveryState == .loading)
        #expect(other.availableAgentKinds.isEmpty)
        #expect(other.selectedAgentKind == nil)

        detection.release()
        await asking.value
        #expect(other.availableAgentKinds == [.gemini])
    }

    @Test func switchingHostsInTheFormOpensEachOnItsOwnAnswer() async throws {
        let detection = ScriptedDetection()
        detection.kinds[hostA.id] = [.claude, .codex]
        detection.kinds[hostB.id] = [.gemini]
        await form(detection).discoverAgents()

        detection.isHeld = true
        let form = form(detection)
        let askingA = Task { await form.discoverAgents() }
        try await until("the ask reaches the first Host") { detection.heldAsks == 1 }
        #expect(form.availableAgentKinds == [.claude, .codex])

        // The view's task for the Host restarts when the Host changes.
        form.selectedHostID = hostB.id
        askingA.cancel()
        #expect(form.agentDiscoveryState == .idle)
        #expect(form.availableAgentKinds.isEmpty)
        #expect(!form.isRefreshingAgents)
        let askingB = Task { await form.discoverAgents() }
        try await until("the ask reaches the second Host") { detection.heldAsks == 2 }
        #expect(form.agentDiscoveryState == .loading)
        #expect(form.availableAgentKinds.isEmpty)

        detection.release()
        await askingA.value
        await askingB.value
        #expect(form.availableAgentKinds == [.gemini])
        #expect(form.selectedAgentKind == .gemini)

        detection.isHeld = true
        form.selectedHostID = hostA.id
        let back = Task { await form.discoverAgents() }
        try await until("the ask reaches the first Host again") { detection.heldAsks == 1 }
        #expect(form.agentDiscoveryState == .loaded)
        #expect(form.availableAgentKinds == [.claude, .codex])
        detection.release()
        await back.value
    }

    @Test func detectAgainAsksTheHostBehindTheSpinner() async throws {
        let detection = ScriptedDetection()
        detection.kinds[hostA.id] = [.claude, .codex]
        let form = form(detection)
        await form.discoverAgents()

        detection.kinds[hostA.id] = [.codex]
        detection.isHeld = true
        let asking = Task { await form.detectAgentsAgain() }
        try await until("the ask reaches the Host") { detection.heldAsks == 1 }

        #expect(form.agentDiscoveryState == .loading)
        #expect(form.availableAgentKinds.isEmpty)

        detection.release()
        await asking.value
        #expect(form.agentDiscoveryState == .loaded)
        #expect(form.availableAgentKinds == [.codex])
    }
}

/// What the Console remembers of each Host's Agent detection, and what makes
/// it forget.
@MainActor
@Suite("The Console remembers a Host's Agent detection", .timeLimit(.minutes(1)))
struct ConsoleAgentDetectionCacheTests {
    private static nonisolated let fastPolicy = ReconnectPolicy(
        initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50))

    private actor Transports {
        private var remaining: [ScriptedTransport]

        init(_ transports: [ScriptedTransport]) { remaining = transports }

        func next() throws -> ScriptedTransport {
            guard !remaining.isEmpty else {
                throw TransportError.sshUnreachable(detail: "no transport left")
            }
            return remaining.removeFirst()
        }
    }

    private func connected(_ transports: [Host: [ScriptedTransport]]) async throws -> ConsoleStore {
        let queues = Dictionary(
            uniqueKeysWithValues: transports.map { ($0.key.id, Transports($0.value)) })
        let pins = PinnedAgentsStore(defaults: InMemoryUserDefaults())
        let store = ConsoleStore(snapshotRetryDelay: .milliseconds(10), pins: pins) { host, subscriptions in
            EventsSession(
                subscriptions: subscriptions,
                connect: {
                    guard let queue = queues[host.id] else {
                        throw TransportError.sshUnreachable(detail: "unscripted host")
                    }
                    return try await queue.next()
                },
                reconnectPolicy: Self.fastPolicy,
                keepalive: nil)
        }
        store.setHosts(Array(transports.keys))
        await store.resume()
        try await until("the Hosts connect") {
            transports.keys.allSatisfy { store.hostStatuses[$0.id] == .connected }
        }
        return store
    }

    private func until(
        _ what: Comment, _ condition: @MainActor () async -> Bool,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        var budget = PollBudget(.seconds(15))
        while budget.hasTimeLeft {
            if await condition() { break }
            try await budget.nextPoll()
        }
        #expect(await condition(), what, sourceLocation: sourceLocation)
    }

    @Test func anAnsweredAskIsRememberedForItsHostOnly() async throws {
        let hostA = Host.fixture(address: "a.example")
        let hostB = Host.fixture(address: "b.example")
        let transportA = ScriptedTransport()
        await transportA.setAvailableAgentKinds([.claude, .codex])
        let store = try await connected([hostA: [transportA], hostB: [ScriptedTransport()]])
        defer { store.setHosts([]) }

        #expect(store.detectedAgents(on: hostA.id) == nil)
        _ = try await store.availableTemplates(on: hostA.id)
        #expect(store.detectedAgents(on: hostA.id) == nil)

        #expect(try await store.availableAgentKinds(on: hostA.id) == [.claude, .codex])

        #expect(store.detectedAgents(on: hostA.id) == StartAgentStore.DetectedAgents(kinds: [.claude, .codex]))
        #expect(store.detectedAgents(on: hostB.id) == nil)
    }

    @Test func anAskThatFailsKeepsTheLastAnswer() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport()
        await transport.setAvailableAgentKinds([.claude])
        let store = try await connected([host: [transport]])
        defer { store.setHosts([]) }
        _ = try await store.availableAgentKinds(on: host.id)

        await transport.setAvailableAgentKinds([], failure: .sshUnreachable(detail: "gone"))
        await #expect(throws: TransportError.self) {
            try await store.availableAgentKinds(on: host.id)
        }

        #expect(store.detectedAgents(on: host.id) == StartAgentStore.DetectedAgents(kinds: [.claude]))
    }

    @Test func aLaterAnswerReplacesTheLastOne() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport()
        await transport.setAvailableAgentKinds([.claude])
        let store = try await connected([host: [transport]])
        defer { store.setHosts([]) }
        _ = try await store.availableAgentKinds(on: host.id)

        await transport.setAvailableAgentKinds([.codex])
        _ = try await store.availableAgentKinds(on: host.id)

        #expect(store.detectedAgents(on: host.id) == StartAgentStore.DetectedAgents(kinds: [.codex]))
    }

    @Test func anEditedHostIsForgotten() async throws {
        let host = Host.fixture()
        let first = ScriptedTransport()
        await first.setAvailableAgentKinds([.claude])
        let store = try await connected([host: [first, ScriptedTransport()]])
        defer { store.setHosts([]) }
        _ = try await store.availableAgentKinds(on: host.id)
        #expect(store.detectedAgents(on: host.id) != nil)

        var edited = host
        edited.username = "someone-else"
        store.setHosts([edited])

        #expect(store.detectedAgents(on: host.id) == nil)
        try await until("the edited Host connects") { store.hostStatuses[host.id] == .connected }
        #expect(store.detectedAgents(on: host.id) == nil)
    }

    @Test func aRemovedHostIsForgotten() async throws {
        let host = Host.fixture()
        let first = ScriptedTransport()
        await first.setAvailableAgentKinds([.claude])
        let store = try await connected([host: [first, ScriptedTransport()]])
        defer { store.setHosts([]) }
        _ = try await store.availableAgentKinds(on: host.id)
        #expect(store.detectedAgents(on: host.id) != nil)

        store.setHosts([])
        #expect(store.detectedAgents(on: host.id) == nil)
        store.setHosts([host])
        try await until("the Host connects again") { store.hostStatuses[host.id] == .connected }

        #expect(store.detectedAgents(on: host.id) == nil)
    }

    @Test func aReplacedConnectionKeepsTheLastAnswer() async throws {
        let host = Host.fixture()
        let first = ScriptedTransport()
        await first.setAvailableAgentKinds([.claude, .codex])
        let store = try await connected([host: [first, ScriptedTransport()]])
        defer { store.setHosts([]) }
        _ = try await store.availableAgentKinds(on: host.id)
        #expect(store.hostConnectionGenerations[host.id] == 0)

        try await first.close()
        try await until("the replacement connects") {
            store.hostConnectionGenerations[host.id] == 1 && store.hostStatuses[host.id] == .connected
        }

        #expect(store.detectedAgents(on: host.id) == StartAgentStore.DetectedAgents(kinds: [.claude, .codex]))
    }

    @Test func aFormOpenedAfterTheConnectionWasReplacedShowsTheLastAnswerAtOnce() async throws {
        let host = Host.fixture()
        let first = ScriptedTransport()
        await first.setAvailableAgentKinds([.claude, .codex])
        let second = ScriptedTransport()
        let gate = ScriptedTransportCallGate()
        await second.setAvailableAgentKinds([.codex, .gemini], gate: gate)
        let store = try await connected([host: [first, second]])
        defer { store.setHosts([]) }
        let recents = RecentLaunchStore(defaults: InMemoryUserDefaults())
        func form() -> StartAgentStore {
            StartAgentStore(
                hosts: [host],
                workspaces: { store.workspaces(for: $0) },
                existingAgentNames: { store.takenAgentNames(on: $0) },
                discoverAgentKinds: { try await store.availableAgentKinds(on: $0) },
                discoverTemplates: { try await store.availableTemplates(on: $0) },
                knownAgents: { store.detectedAgents(on: $0) },
                remoteHome: { try await store.remoteHomeDirectory(on: $0) },
                start: { _, _, _ in throw TransportError.cancelled },
                awaitAgentVisible: { _ in },
                recents: recents)
        }
        await form().discoverAgents()

        try await first.close()
        try await until("the replacement connects") {
            store.hostConnectionGenerations[host.id] == 1 && store.hostStatuses[host.id] == .connected
        }
        let reopened = form()
        let asking = Task { await reopened.discoverAgents() }
        await gate.waitForEntry()

        #expect(reopened.agentDiscoveryState == .loaded)
        #expect(reopened.availableAgentKinds == [.claude, .codex])
        #expect(reopened.selectedAgentKind == .claude)
        #expect(reopened.isRefreshingAgents)

        await gate.open()
        await asking.value
        #expect(reopened.availableAgentKinds == [.codex, .gemini])
        #expect(reopened.selectedAgentKind == .codex)
    }

    @Test func anAnswerAskedOnAnOlderConnectionNeverReplacesANewerOne() async throws {
        let host = Host.fixture()
        let first = ScriptedTransport()
        let gate = ScriptedTransportCallGate()
        await first.setAvailableAgentKinds([.claude], gate: gate)
        let second = ScriptedTransport()
        await second.setAvailableAgentKinds([.codex])
        let store = try await connected([host: [first, second]])
        defer { store.setHosts([]) }

        let older = Task { try? await store.availableAgentKinds(on: host.id) }
        await gate.waitForEntry()
        try await first.close()
        try await until("the replacement connects") {
            store.hostConnectionGenerations[host.id] == 1 && store.hostStatuses[host.id] == .connected
        }
        #expect(try await store.availableAgentKinds(on: host.id) == [.codex])

        await gate.open()
        #expect(await older.value == [.claude])

        #expect(store.detectedAgents(on: host.id) == StartAgentStore.DetectedAgents(kinds: [.codex]))
    }

    @Test func twoAsksOnOneConnectionKeepTheOneAskedLast() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport()
        let store = try await connected([host: [transport]])
        defer { store.setHosts([]) }

        let earlierGate = ScriptedTransportCallGate()
        await transport.setAvailableAgentKinds([.claude], gate: earlierGate)
        let earlier = Task { try? await store.availableAgentKinds(on: host.id) }
        await earlierGate.waitForEntry()
        let laterGate = ScriptedTransportCallGate()
        await transport.setAvailableAgentKinds([.codex], gate: laterGate)
        let later = Task { try? await store.availableAgentKinds(on: host.id) }
        await laterGate.waitForEntry()

        await laterGate.open()
        #expect(await later.value == [.codex])
        await earlierGate.open()
        #expect(await earlier.value == [.claude])

        #expect(store.detectedAgents(on: host.id) == StartAgentStore.DetectedAgents(kinds: [.codex]))
    }

    @Test func aMemoryWarningForgetsEveryHost() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport()
        await transport.setAvailableAgentKinds([.claude])
        let store = try await connected([host: [transport]])
        defer { store.setHosts([]) }
        _ = try await store.availableAgentKinds(on: host.id)
        #expect(store.detectedAgents(on: host.id) != nil)

        store.handleMemoryWarning()

        #expect(store.detectedAgents(on: host.id) == nil)
    }

    @Test func anAskOlderThanOneAnsweredBeforeAMemoryWarningKeepsNothing() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport()
        let store = try await connected([host: [transport]])
        defer { store.setHosts([]) }

        let earlierGate = ScriptedTransportCallGate()
        await transport.setAvailableAgentKinds([.claude], gate: earlierGate)
        let earlier = Task { try? await store.availableAgentKinds(on: host.id) }
        await earlierGate.waitForEntry()
        await transport.setAvailableAgentKinds([.codex])
        #expect(try await store.availableAgentKinds(on: host.id) == [.codex])

        store.handleMemoryWarning()
        await earlierGate.open()
        #expect(await earlier.value == [.claude])

        #expect(store.detectedAgents(on: host.id) == nil)
    }
}

/// A Rex Host drops what detection told it with its server, so a list from
/// before that is none to launch from.
@MainActor
@Suite("A Rex Host's Agent detection goes with its server", .timeLimit(.minutes(1)))
struct RexAgentDetectionCacheTests {
    /// The Host's Agent discovery, each ask answered as scripted when it
    /// arrived and held for as long as its gate is shut.
    private actor ScriptedProjects: RexHostProjects {
        private var found = HerdrCoreLaunch.InstalledAgents(kinds: [], openCodeVersion: nil)
        private var nextGate: ScriptedTransportCallGate?

        func script(_ found: HerdrCoreLaunch.InstalledAgents, gate: ScriptedTransportCallGate? = nil) {
            self.found = found
            nextGate = gate
        }

        func discoverRexAgents() async throws -> HerdrCoreLaunch.InstalledAgents {
            let found = found
            let gate = nextGate
            nextGate = nil
            await gate?.waitUntilOpen()
            return found
        }

        private var unscripted: TransportError { .hostFeatureUnavailable(feature: "unscripted") }
        func listSkills(_ query: SkillListQuery) async throws -> [AgentSkill] { throw unscripted }
        func readSkillFile(atPath path: String) async throws -> String { throw unscripted }
        func listUntrackedDirectory(_ request: UntrackedDirectoryRequest) async throws -> UntrackedDirectoryListing {
            throw unscripted
        }
        func readChanges(_ request: ChangesReadRequest) async throws -> CheckoutChangesRead { throw unscripted }
        func readFilePatch(_ request: FilePatchRequest) async throws -> FilePatch { throw unscripted }
        func readCommitLog(_ request: CommitLogRequest) async throws -> CommitLogPage { throw unscripted }
        func readCommit(_ request: CommitDetailRequest) async throws -> CommitDetail { throw unscripted }
        func hostHomeDirectory() async throws -> String { "/home/dev" }
        func checkouts(for directories: [String]) async throws -> [String: HostCheckout] { [:] }
        func runGitCommand(_ command: GitCommand) async throws -> GitCommandResult { throw unscripted }
    }

    private static let shellCreators: JSONValue = [
        "creators": [
            [
                "flavors": [
                    [
                        "flavor": .string(RexNewTerminal.shellFlavor),
                        "options_schema": [
                            "properties": [
                                "command": ["type": "array", "items": ["type": "string"]],
                                "cwd": ["type": "string"],
                                "login": ["type": "boolean"],
                                "interactive": ["type": "boolean"],
                            ]
                        ],
                    ]
                ]
            ]
        ]
    ]

    /// A Console over one SSH connection whose link can be replaced once, to
    /// the same server instance.
    private func console(
        _ projects: ScriptedProjects
    ) async throws -> (store: ConsoleStore, host: Host, first: FakeRexServer, connection: ScriptedRexHost) {
        let world = FakeRexWorld(sessions: [RexChatRig.studio()])
        var servers: [FakeRexServer] = []
        for _ in 0..<2 {
            let server = FakeRexServer()
            await world.install(on: server)
            await server.answer("block_creator.list", with: .result(Self.shellCreators))
            await world.installNewTerminal(on: server)
            servers.append(server)
        }
        let files = VirtualHostFiles(home: "/home/dev")
        await files.makeDirectory("/home/dev/app")
        let connection = ScriptedRexHost(control: servers.map { .server($0) }, files: files, projects: projects)
        let dialer = RexHostSessionDialer([connection])
        let host = Host(
            name: "Rex", address: "rex.example", username: "dev", serverKind: .rex,
            rexSocket: RexSocket(path: RexChatRig.socket))
        let store = ConsoleStore(
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions,
                    connect: { throw TransportError.sshUnreachable(detail: "not a Herdr TUI Host") },
                    keepalive: nil)
            },
            makeRexSession: { _ in
                RexHostSession(
                    storedSocket: host.rexSocket, connect: { try await dialer.dial($0, $1) },
                    reconnectPolicy: ReconnectPolicy(
                        initialDelay: .milliseconds(10), multiplier: 1, maxDelay: .milliseconds(10)))
            })
        store.setHosts([host])
        await store.resume()
        try await until("the Rex Host") {
            store.hostStatuses[host.id] == .connected && !store.hostsAwaitingSnapshot.contains(host.id)
        }
        return (store, host, servers[0], connection)
    }

    private func until(
        _ what: Comment, _ condition: @MainActor () async -> Bool,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        var budget = PollBudget(.seconds(15))
        while budget.hasTimeLeft {
            if await condition() { break }
            try await budget.nextPoll()
        }
        #expect(await condition(), what, sourceLocation: sourceLocation)
    }

    @Test func anAnswerIsRememberedWhileTheLinkHolds() async throws {
        let projects = ScriptedProjects()
        await projects.script(.init(kinds: [.claude, .opencode], openCodeVersion: "opencode v2.2.5"))
        let (store, host, _, _) = try await console(projects)
        defer { store.setHosts([]) }

        #expect(try await store.availableAgentKinds(on: host.id) == [.claude, .opencode])

        #expect(store.detectedAgents(on: host.id) == StartAgentStore.DetectedAgents(kinds: [.claude, .opencode]))
    }

    @Test func anAnswerReleasedLateNeverTakesBackTheVersionALaterAskFound() async throws {
        let projects = ScriptedProjects()
        let (store, host, server, _) = try await console(projects)
        defer { store.setHosts([]) }
        let hostID = host.id
        let earlierGate = ScriptedTransportCallGate()
        await projects.script(.init(kinds: [.claude], openCodeVersion: nil), gate: earlierGate)
        let earlier = Task { try? await store.availableAgentKinds(on: hostID) }
        await earlierGate.waitForEntry()
        let laterGate = ScriptedTransportCallGate()
        await projects.script(
            .init(kinds: [.claude, .opencode], openCodeVersion: "opencode v2.2.5"), gate: laterGate)
        let later = Task { try? await store.availableAgentKinds(on: hostID) }
        await laterGate.waitForEntry()

        await laterGate.open()
        #expect(await later.value == [.claude, .opencode])
        await earlierGate.open()
        #expect(await earlier.value == [.claude])

        #expect(store.detectedAgents(on: hostID)?.kinds == [.claude, .opencode])
        _ = try await store.startAgent(
            AgentLaunchRequest(
                kind: "opencode", name: "opencode", workspaceID: "session:studio", cwd: "/home/dev/app"),
            on: hostID)
        let made = try #require(await server.requests.last { $0.method == RexNewTerminal.newWindowMethod })
        let command = made.payload?["layout"]?["block"]?["options"]?["command"]
        guard case .array(let arguments)? = command else {
            Issue.record("The launch carried no command: \(made.text)")
            return
        }
        #expect(arguments.contains(.string("-s")), "\(made.text)")
    }

    @Test func anAnswerHeldAcrossAReplacedLinkIsNoAnswer() async throws {
        let projects = ScriptedProjects()
        let gate = ScriptedTransportCallGate()
        await projects.script(.init(kinds: [.claude, .opencode], openCodeVersion: "opencode v2.2.5"), gate: gate)
        let (store, host, first, connection) = try await console(projects)
        defer { store.setHosts([]) }

        let held = Task { try? await store.availableAgentKinds(on: host.id) }
        await gate.waitForEntry()
        let projection = try #require(store.hostRuntimeStates[host.id]?.projection)
        let revision = projection.agentDetectionRevision
        await first.close(.goingAway)
        try await until("the link to the same server") {
            await connection.servers.count == 2 && projection.agentDetectionRevision != revision
                && projection.status == .connected && !projection.isAwaitingSnapshot
        }
        await gate.open()

        #expect(await held.value == nil)
        #expect(store.detectedAgents(on: host.id) == nil)
    }

    @Test func anotherServerDropsWhatDetectionTold() async throws {
        let world = FakeRexWorld(sessions: [RexChatRig.studio()])
        let rig = try await RexChatRig.start(FakeRexChatBlock(lines: []), world: world, servers: 2)
        defer { rig.end() }
        let revision = rig.projection.agentDetectionRevision
        let first = rig.projection.inventoryCore

        world.restart(as: "instance-b")
        await rig.server.close(.goingAway)
        try await rig.waitUntil("the next instance") {
            rig.projection.inventoryCore != first && !rig.projection.isAwaitingSnapshot
        }

        #expect(rig.projection.agentDetectionRevision != revision)
    }
}
