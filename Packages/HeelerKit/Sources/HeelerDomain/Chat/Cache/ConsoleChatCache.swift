import Foundation
import Observation
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore

/// Saved Chat entry points are display data, never live Agent inventory.
/// Notifications, Live Activities and command eligibility keep using the
/// Console's authoritative projection.
@MainActor
@Observable
package final class ConsoleChatCache {
    package private(set) var records: [Host.ID: [ChatCachedAgent]] = [:]
    /// The Workspace structure of each Host's last snapshot, saved with its
    /// entries.
    package private(set) var structures: [Host.ID: [ChatCachedWorkspace]] = [:]
    /// Each Host's last loaded plugin sidebar snapshot, saved with its
    /// entries so layout fields and sort order do not jump while connecting.
    package private(set) var sidebarSnapshots: [Host.ID: AgentRowLayoutSnapshot] = [:]
    package private(set) var restoringHosts: Set<Host.ID> = []
    @ObservationIgnored package var onChange: (@MainActor (Host.ID?) -> Void)?
    @ObservationIgnored package var yieldBeforePublish: (@MainActor @Sendable () async -> Void)?
    @ObservationIgnored private let cache: any ChatTranscriptCache
    @ObservationIgnored private let writeDebounce: Duration
    @ObservationIgnored private var hosts: [Host.ID: Host] = [:]
    @ObservationIgnored private var loads: [Host.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var writes: [Host.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var debounceTasks: [Host.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingDirectoryContents:
        [Host.ID: (host: Host, contents: ChatAgentDirectory.Contents)] = [:]
    @ObservationIgnored private var revisions: [Host.ID: Int] = [:]
    @ObservationIgnored private var confirmed: [ConsoleAgent.ID: ConfirmedSession] = [:]
    @ObservationIgnored private var placements: [Host.ID: (leads: [String: String], orders: [String: Int])] = [:]
    @ObservationIgnored private var pendingUpdates: [Host.ID: [Update]] = [:]
    @ObservationIgnored private var pendingLoadChangeHostIDs: Set<Host.ID> = []
    @ObservationIgnored private var loadChangeCoalescer: Task<Void, Never>?
    @ObservationIgnored private var recordsByPane: [Host.ID: [String: ChatCachedAgent]] = [:]
    @ObservationIgnored private var hasUniquePaneIndex: Set<Host.ID> = []

    private enum Update {
        case snapshot(
            [ConsoleAgent], workspaces: [ConsoleWorkspace], conversationTitles: [ConsoleAgent.ID: String],
            coreScope: String?, awaitingPaneIDs: Set<String>, preservingWorkspaceStructure: Bool)
        case confirmation(Agent, ConsoleAgent, conversationTitle: String?, coreScope: String?)
        case removal(paneID: String)
        case branch(CheckoutHead.Branch, checkoutPath: String)
        case sidebarSnapshot(AgentRowLayoutSnapshot?)
    }

    private struct ConfirmedSession {
        let terminalID: String
        let workspaceID: String
        let tabID: String
        let kind: String
        let snapshot: AgentSessionInfo?
        let current: AgentSessionInfo?
        let fresh: Agent
        let conversationTitle: String?
        let coreScope: String?
    }

    package init(cache: any ChatTranscriptCache, writeDebounce: Duration = .seconds(2)) {
        self.cache = cache
        self.writeDebounce = writeDebounce
    }

    private static func hasSameCacheIdentity(_ lhs: Host, _ rhs: Host) -> Bool {
        lhs.id == rhs.id
            && lhs.username == rhs.username
            && lhs.serverKind == rhs.serverKind
            && lhs.sessionName == rhs.sessionName
            && lhs.herdrEndpoint == rhs.herdrEndpoint
            && lhs.routes == rhs.routes
    }

    private func matchesHost(_ host: Host) -> Bool {
        hosts[host.id].map { Self.hasSameCacheIdentity($0, host) } == true
    }

    private func updateRecords(_ next: [ChatCachedAgent]?, for hostID: Host.ID) {
        records[hostID] = next
        guard let next, !next.isEmpty else {
            recordsByPane[hostID] = nil
            hasUniquePaneIndex.remove(hostID)
            return
        }
        var index: [String: ChatCachedAgent] = [:]
        index.reserveCapacity(next.count)
        var unique = true
        for record in next {
            if index[record.paneID] == nil {
                index[record.paneID] = record
            } else {
                unique = false
            }
        }
        recordsByPane[hostID] = index
        if unique {
            hasUniquePaneIndex.insert(hostID)
        } else {
            hasUniquePaneIndex.remove(hostID)
        }
    }

    package func setHosts(_ next: [Host]) {
        let incoming = Dictionary(next.map { ($0.id, $0) }) { _, last in last }
        var removedAny = false
        for (id, existing) in hosts {
            if let updated = incoming[id], Self.hasSameCacheIdentity(existing, updated) {
                if let pending = pendingDirectoryContents[id] {
                    pendingDirectoryContents[id] = (updated, pending.contents)
                }
                continue
            }
            loads[id]?.cancel()
            loads[id] = nil
            restoringHosts.remove(id)
            flushPendingDirectoryWrite(for: id)
            if records[id] != nil || structures[id] != nil || sidebarSnapshots[id] != nil {
                updateRecords(nil, for: id)
                structures[id] = nil
                sidebarSnapshots[id] = nil
                removedAny = true
            }
            pendingUpdates[id] = nil
            revisions[id, default: 0] += 1
            confirmed = confirmed.filter { $0.key.hostID != id }
            placements[id] = nil
        }
        let changed = incoming.values.filter { host in
            hosts[host.id].map { !Self.hasSameCacheIdentity($0, host) } ?? true
        }
        hosts = incoming
        var loadedSync = false
        for host in changed {
            if writes[host.id] == nil, let saved = cache.loadAgentDirectorySync(for: host) {
                let changedLoaded =
                    records[host.id] != saved.agents || structures[host.id] != saved.workspaces
                    || sidebarSnapshots[host.id] != saved.sidebarSnapshot
                updateRecords(saved.agents, for: host.id)
                structures[host.id] = saved.workspaces
                sidebarSnapshots[host.id] = saved.sidebarSnapshot
                loads[host.id] = nil
                restoringHosts.remove(host.id)
                applyPendingUpdates(on: host)
                if changedLoaded {
                    loadedSync = true
                }
            } else {
                let revision = revisions[host.id, default: 0]
                restoringHosts.insert(host.id)
                loads[host.id] = Task(priority: .userInitiated) { [weak self, cache] in
                    let saved = await Self.readAgentDirectory(cache, for: host)
                    guard !Task.isCancelled, let self else { return }
                    if let yieldBeforePublish = self.yieldBeforePublish {
                        await yieldBeforePublish()
                    }
                    guard !Task.isCancelled, matchesHost(host),
                        revisions[host.id, default: 0] == revision else { return }
                    let changedLoaded =
                        records[host.id] != saved.agents || structures[host.id] != saved.workspaces
                        || sidebarSnapshots[host.id] != saved.sidebarSnapshot
                    updateRecords(saved.agents, for: host.id)
                    structures[host.id] = saved.workspaces
                    sidebarSnapshots[host.id] = saved.sidebarSnapshot
                    loads[host.id] = nil
                    applyPendingUpdates(on: host)
                    restoringHosts.remove(host.id)
                    if changedLoaded {
                        enqueueLoadChange(for: host.id)
                    }
                }
            }
        }
        if removedAny || loadedSync {
            pendingLoadChangeHostIDs.removeAll()
            loadChangeCoalescer?.cancel()
            loadChangeCoalescer = nil
            onChange?(nil)
        }
    }

    package func revalidate(on host: Host) {
        guard matchesHost(host), loads[host.id] == nil else { return }
        debounceTasks.removeValue(forKey: host.id)?.cancel()
        let pendingWrite = pendingDirectoryContents.removeValue(forKey: host.id)
        let revision = revisions[host.id, default: 0]
        loads[host.id] = Task(priority: .utility) { [weak self, cache, write = writes[host.id]] in
            await write?.value
            let belongs = await Self.checkAgentDirectoryBelongs(cache, to: host)
            guard !Task.isCancelled, let self else { return }
            if let yieldBeforePublish = self.yieldBeforePublish {
                await yieldBeforePublish()
            }
            guard !Task.isCancelled, matchesHost(host),
                revisions[host.id, default: 0] == revision else { return }
            loads[host.id] = nil
            var cleared = false
            if !belongs {
                cleared =
                    records[host.id] != nil || structures[host.id] != nil
                    || sidebarSnapshots[host.id] != nil
                updateRecords(nil, for: host.id)
                structures[host.id] = nil
                sidebarSnapshots[host.id] = nil
                confirmed = confirmed.filter { $0.key.hostID != host.id }
                placements[host.id] = nil
            } else if let pendingWrite, pendingDirectoryContents[host.id] == nil {
                pendingDirectoryContents[host.id] = pendingWrite
                flushPendingDirectoryWrite(for: host.id)
            }
            applyPendingUpdates(on: host)
            if cleared {
                onChange?(host.id)
            }
        }
    }

    private nonisolated static func readAgentDirectory(
        _ cache: any ChatTranscriptCache, for host: Host
    ) async -> ChatAgentDirectory.Contents {
        await cache.loadAgentDirectory(for: host)
    }

    private nonisolated static func checkAgentDirectoryBelongs(
        _ cache: any ChatTranscriptCache, to host: Host
    ) async -> Bool {
        await cache.agentDirectoryBelongs(to: host)
    }

    private func enqueueLoadChange(for hostID: Host.ID) {
        pendingLoadChangeHostIDs.insert(hostID)
        guard loadChangeCoalescer == nil else { return }
        loadChangeCoalescer = Task { @MainActor [weak self] in
            await Task.yield()
            self?.flushPendingLoadChanges()
        }
    }

    private func flushPendingLoadChanges() {
        loadChangeCoalescer?.cancel()
        loadChangeCoalescer = nil
        guard !pendingLoadChangeHostIDs.isEmpty else { return }
        let ids = pendingLoadChangeHostIDs
        pendingLoadChangeHostIDs.removeAll()
        onChange?(ids.count == 1 ? ids.first : nil)
    }

    /// Applies everything that arrived during a disk read before another
    /// task can use the restored entries.
    private func applyPendingUpdates(on host: Host) {
        for update in pendingUpdates.removeValue(forKey: host.id) ?? [] {
            switch update {
            case .snapshot(
                let agents, let workspaces, let titles, let coreScope, let awaitingPaneIDs,
                let preservingWorkspaceStructure
            ):
                observe(
                    agents, workspaces: workspaces, conversationTitles: titles, coreScope: coreScope,
                    awaitingPaneIDs: awaitingPaneIDs,
                    preservingWorkspaceStructure: preservingWorkspaceStructure, on: host)
            case .confirmation(let fresh, let snapshot, let title, let coreScope):
                confirm(fresh, for: snapshot, conversationTitle: title, coreScope: coreScope, on: host)
            case .removal(let paneID):
                remove(paneID: paneID, on: host)
            case .branch(let branch, let path):
                record(branch, atCheckoutPath: path, on: host)
            case .sidebarSnapshot(let snapshot):
                record(sidebarSnapshot: snapshot, on: host)
            }
        }
    }

    package func observe(
        _ agents: [ConsoleAgent],
        workspaces: [ConsoleWorkspace] = [],
        conversationTitles: [ConsoleAgent.ID: String] = [:],
        coreScope: String? = nil,
        awaitingPaneIDs: Set<String> = [],
        preservingWorkspaceStructure: Bool = false,
        on host: Host
    ) {
        guard matchesHost(host) else { return }
        if loads[host.id] != nil {
            pendingUpdates[host.id, default: []].append(
                .snapshot(
                    agents, workspaces: workspaces, conversationTitles: conversationTitles, coreScope: coreScope,
                    awaitingPaneIDs: awaitingPaneIDs,
                    preservingWorkspaceStructure: preservingWorkspaceStructure))
            return
        }
        let ids = Set(agents.map(\.id))
        confirmed = confirmed.filter {
            $0.key.hostID != host.id || ids.contains($0.key) || awaitingPaneIDs.contains($0.key.paneID)
        }
        let livePaneIDs = Set(agents.map(\.agent.paneID))
        let awaiting = (records[host.id] ?? []).filter {
            awaitingPaneIDs.contains($0.paneID) && !livePaneIDs.contains($0.paneID)
                && Self.coreScope($0.coreScope, matches: coreScope)
        }
        let helperLeads = WorkspaceHelperGrouping.leads(in: workspaces.sorted { $0.order < $1.order })
        let workspaceOrders = Dictionary(
            workspaces.map { ($0.id, $0.order) }, uniquingKeysWith: { first, _ in first })
        if !workspaces.isEmpty {
            placements[host.id] = (helperLeads, workspaceOrders)
        }
        let listed = agents.compactMap { agent -> ChatCachedAgent? in
            guard AgentChatAvailability.mayOfferChat(for: agent.agent) else { return nil }
            var entry: ChatCachedAgent
            if let known = confirmed[agent.id], known.snapshot == agent.agent.agentSession,
                known.terminalID == agent.agent.terminalID, known.workspaceID == agent.agent.workspaceID,
                known.tabID == agent.agent.tabID, known.kind == agent.agent.kind,
                Self.coreScope(known.coreScope, matches: coreScope) {
                if known.current != agent.agent.agentSession {
                    var source = agent
                    source.agent = known.fresh
                    entry = ChatCachedAgent(
                        source, conversationTitle: known.conversationTitle,
                        coreScope: known.coreScope ?? coreScope)
                } else {
                    entry = ChatCachedAgent(
                        agent, conversationTitle: conversationTitles[agent.id],
                        coreScope: known.coreScope ?? coreScope)
                    entry.agentSession = known.current
                }
            } else {
                confirmed[agent.id] = nil
                entry = ChatCachedAgent(
                    agent, conversationTitle: conversationTitles[agent.id], coreScope: coreScope)
            }
            if entry.agentSession == nil, let saved = savedBinding(for: agent, on: host, coreScope: coreScope) {
                entry.agentSession = saved.session
                entry.coreScope = saved.coreScope ?? entry.coreScope
            }
            let workspaceID = agent.agent.workspaceID
            if workspaces.isEmpty {
                let kept = records[host.id]?.first { $0.paneID == entry.paneID && $0.workspaceID == workspaceID }
                entry.helperLead = kept?.helperLead
                entry.workspaceOrder = kept?.workspaceOrder
            } else {
                entry.helperLead = helperLeads[workspaceID]
                entry.workspaceOrder = workspaceOrders[workspaceID]
            }
            guard entry.isValid(for: host) else { return nil }
            return entry
        }
        let next = (listed + awaiting).sorted { $0.paneID < $1.paneID }
        let previous = structures[host.id] ?? []
        var structure = ChatCachedWorkspace.structure(of: agents, workspaces: workspaces, keeping: previous)
        let listedWorkspaceIDs = Set(structure.map(\.id))
        if preservingWorkspaceStructure {
            let keptWorkspaceIDs = Set(agents.map(\.agent.workspaceID)).union(awaiting.map(\.workspaceID))
            let openWorkspaceIDs = Set(workspaces.map(\.id))
            structure += previous.filter {
                (keptWorkspaceIDs.contains($0.id)
                    || (!$0.checkout.isLinkedWorktree && openWorkspaceIDs.contains($0.id)))
                    && !listedWorkspaceIDs.contains($0.id)
            }
        } else {
            let awaitingWorkspaceIDs = Set(awaiting.map(\.workspaceID))
            structure += previous.filter {
                awaitingWorkspaceIDs.contains($0.id) && !listedWorkspaceIDs.contains($0.id)
            }
        }
        replace(
            next, structure: structure.sorted { $0.id < $1.id },
            sidebarSnapshot: sidebarSnapshots[host.id], on: host)
    }

    package func confirm(
        _ fresh: Agent, for snapshot: ConsoleAgent, conversationTitle: String? = nil,
        coreScope: String? = nil, on host: Host
    ) {
        guard matchesHost(host), fresh.paneID == snapshot.agent.paneID,
            fresh.terminalID == snapshot.agent.terminalID, fresh.workspaceID == snapshot.agent.workspaceID,
            fresh.tabID == snapshot.agent.tabID, fresh.kind == snapshot.agent.kind else { return }
        if loads[host.id] != nil {
            pendingUpdates[host.id, default: []].append(
                .confirmation(fresh, snapshot, conversationTitle: conversationTitle, coreScope: coreScope))
            return
        }
        confirmed[snapshot.id] = ConfirmedSession(
            terminalID: fresh.terminalID, workspaceID: fresh.workspaceID, tabID: fresh.tabID, kind: fresh.kind,
            snapshot: snapshot.agent.agentSession, current: fresh.agentSession,
            fresh: fresh, conversationTitle: conversationTitle, coreScope: coreScope)
        var source = snapshot
        source.agent = fresh
        var entry = ChatCachedAgent(source, conversationTitle: conversationTitle, coreScope: coreScope)
        if fresh.agentSession == nil, let saved = savedBinding(for: source, on: host, coreScope: coreScope) {
            entry.agentSession = saved.session
            entry.coreScope = saved.coreScope ?? entry.coreScope
        }
        let replaced = (records[host.id] ?? []).first { $0.paneID == fresh.paneID }
        if let placement = placements[host.id], placement.orders[fresh.workspaceID] != nil {
            entry.helperLead = placement.leads[fresh.workspaceID]
            entry.workspaceOrder = placement.orders[fresh.workspaceID]
        } else {
            entry.helperLead = replaced?.helperLead
            entry.workspaceOrder = replaced?.workspaceOrder
        }
        var next = (records[host.id] ?? []).filter { $0.paneID != fresh.paneID }
        if entry.isValid(for: host), AgentChatAvailability.mayOfferChat(for: fresh) {
            next.append(entry)
        }
        replace(
            next.sorted { $0.paneID < $1.paneID },
            structure: structures[host.id] ?? [],
            sidebarSnapshot: sidebarSnapshots[host.id],
            on: host)
    }

    /// A Changes read found the checkout at `path` on `branch`. Only a
    /// checkout of the saved structure keeps it.
    package func record(_ branch: CheckoutHead.Branch, atCheckoutPath path: String, on host: Host) {
        guard matchesHost(host) else { return }
        if loads[host.id] != nil {
            pendingUpdates[host.id, default: []].append(.branch(branch, checkoutPath: path))
            return
        }
        let current = structures[host.id] ?? []
        let next = current.map { workspace in
            guard workspace.checkout.checkoutPath == path else { return workspace }
            var updated = workspace
            updated.branch = branch
            return updated
        }
        guard next != current else { return }
        replace(
            records[host.id] ?? [], structure: next,
            sidebarSnapshot: sidebarSnapshots[host.id], on: host)
    }

    /// The Host's plugin sidebar snapshot loaded on a connection (`nil` when
    /// the plugin file was absent).
    package func record(sidebarSnapshot: AgentRowLayoutSnapshot?, on host: Host) {
        guard matchesHost(host) else { return }
        if loads[host.id] != nil {
            pendingUpdates[host.id, default: []].append(.sidebarSnapshot(sidebarSnapshot))
            return
        }
        replace(
            records[host.id] ?? [],
            structure: structures[host.id] ?? [],
            sidebarSnapshot: sidebarSnapshot,
            on: host)
    }

    /// The user's removal of a saved entry: it and its saved messages leave
    /// this device, unless another entry still shows that conversation. A
    /// later snapshot still lists the Agent if it is running on the Host.
    package func remove(paneID: String, on host: Host) {
        guard matchesHost(host) else { return }
        if loads[host.id] != nil {
            pendingUpdates[host.id, default: []].append(.removal(paneID: paneID))
            return
        }
        let entries = records[host.id] ?? []
        guard let removed = entries.first(where: { $0.paneID == paneID }) else { return }
        let remaining = entries.filter { $0.paneID != paneID }
        confirmed[ConsoleAgent.ID(hostID: host.id, paneID: paneID)] = nil
        replace(
            remaining, structure: structures[host.id] ?? [],
            sidebarSnapshot: sidebarSnapshots[host.id], on: host)
        guard case .bound(let reference) = ConversationReference.resolve(removed.agentSession),
            !remaining.contains(where: {
                ConversationReference.resolve($0.agentSession) == .bound(reference)
                    && $0.coreScope == removed.coreScope
            })
        else { return }
        flushPendingDirectoryWrite(for: host.id)
        let key = ChatCacheKey(
            hostID: host.id, socketLocation: host.socketLocation, reference: reference,
            coreScope: removed.coreScope)
        writes[host.id] = Task { [previous = writes[host.id], cache] in
            await previous?.value
            await cache.remove(key)
        }
    }

    package func agents(on host: Host) -> [ConsoleAgent] {
        guard matchesHost(host) else { return [] }
        return (records[host.id] ?? []).map { $0.consoleAgent(for: host) }
    }

    package func hasAgents(on host: Host) -> Bool {
        guard matchesHost(host) else { return false }
        return !(records[host.id]?.isEmpty ?? true)
    }

    package func containsAgent(_ id: ConsoleAgent.ID, on host: Host) -> Bool {
        guard matchesHost(host), id.hostID == host.id, let entries = records[host.id], !entries.isEmpty else {
            return false
        }
        if hasUniquePaneIndex.contains(host.id) {
            return recordsByPane[host.id]?[id.paneID] != nil
        }
        return entries.contains { $0.paneID == id.paneID }
    }

    package func containsAnyAgent(withPaneIDs paneIDs: Set<String>, on host: Host) -> Bool {
        guard !paneIDs.isEmpty, matchesHost(host), let entries = records[host.id], !entries.isEmpty else {
            return false
        }
        if hasUniquePaneIndex.contains(host.id), let index = recordsByPane[host.id], paneIDs.count < entries.count {
            return paneIDs.contains { index[$0] != nil }
        }
        return entries.contains { paneIDs.contains($0.paneID) }
    }

    package func agent(for id: ConsoleAgent.ID, on host: Host) -> ConsoleAgent? {
        guard matchesHost(host), id.hostID == host.id, let entries = records[host.id], !entries.isEmpty else {
            return nil
        }
        if hasUniquePaneIndex.contains(host.id), let record = recordsByPane[host.id]?[id.paneID] {
            return record.consoleAgent(for: host)
        }
        return entries.first { $0.paneID == id.paneID }?.consoleAgent(for: host)
    }

    package func sortBuckets(on host: Host) -> [ConsoleAgent.ID: Int] {
        guard matchesHost(host) else { return [:] }
        var result: [ConsoleAgent.ID: Int] = [:]
        for record in records[host.id] ?? [] {
            if let bucket = record.sortBucket {
                result[ConsoleAgent.ID(hostID: host.id, paneID: record.paneID)] = bucket
            }
        }
        return result
    }

    package func structure(on host: Host) -> [ChatCachedWorkspace] {
        guard matchesHost(host) else { return [] }
        return structures[host.id] ?? []
    }

    package func sidebarSnapshot(on host: Host) -> AgentRowLayoutSnapshot? {
        guard matchesHost(host) else { return nil }
        return sidebarSnapshots[host.id]
    }

    package func cachedConversationTitle(
        for agent: Agent, on host: Host, coreScope: String? = nil
    ) -> String? {
        guard matchesHost(host), let entries = records[host.id], !entries.isEmpty else { return nil }
        func matches(_ record: ChatCachedAgent) -> Bool {
            guard record.paneID == agent.paneID && record.terminalID == agent.terminalID
                && record.workspaceID == agent.workspaceID && record.tabID == agent.tabID
                && record.kind == agent.kind
            else { return false }
            if let session = agent.agentSession {
                return record.agentSession == session
            }
            return Self.coreScope(record.coreScope, matches: coreScope)
        }
        if hasUniquePaneIndex.contains(host.id) {
            guard let record = recordsByPane[host.id]?[agent.paneID], matches(record) else { return nil }
            return record.conversationTitle
        }
        return entries.first(where: matches)?.conversationTitle
    }

    package func cachedSession(for agent: Agent, on host: Host, coreScope: String? = nil) async -> AgentSessionInfo? {
        await loads[host.id]?.value
        guard !Task.isCancelled, matchesHost(host) else { return nil }
        return records[host.id]?.first {
            $0.hostID == host.id && $0.paneID == agent.paneID && $0.terminalID == agent.terminalID
                && $0.workspaceID == agent.workspaceID && $0.tabID == agent.tabID && $0.kind == agent.kind
                && Self.coreScope($0.coreScope, matches: coreScope)
                && $0.isValid(for: host)
        }?.agentSession
    }

    package func cachedCoreScope(for agent: Agent, on host: Host) -> String? {
        guard matchesHost(host) else { return nil }
        return records[host.id]?.first {
            $0.hostID == host.id && $0.paneID == agent.paneID && $0.terminalID == agent.terminalID
                && $0.workspaceID == agent.workspaceID && $0.tabID == agent.tabID && $0.kind == agent.kind
                && $0.isValid(for: host)
        }?.coreScope
    }

    package func settled() async {
        for task in Array(loads.values) { await task.value }
        flushPendingLoadChanges()
        for id in Array(pendingDirectoryContents.keys) {
            flushPendingDirectoryWrite(for: id)
        }
        for task in Array(writes.values) { await task.value }
    }

    private func savedBinding(
        for agent: ConsoleAgent, on host: Host, coreScope: String?
    ) -> (session: AgentSessionInfo, coreScope: String?)? {
        guard let entries = records[host.id], !entries.isEmpty else { return nil }
        func matches(_ record: ChatCachedAgent) -> Bool {
            record.paneID == agent.agent.paneID && record.terminalID == agent.agent.terminalID
                && record.workspaceID == agent.agent.workspaceID && record.tabID == agent.agent.tabID
                && record.kind == agent.agent.kind
                && Self.coreScope(record.coreScope, matches: coreScope)
        }
        let found: ChatCachedAgent?
        if hasUniquePaneIndex.contains(host.id) {
            found = recordsByPane[host.id]?[agent.agent.paneID].flatMap { matches($0) ? $0 : nil }
        } else {
            found = entries.first(where: matches)
        }
        guard let record = found, let session = record.agentSession else { return nil }
        return (session, record.coreScope)
    }

    private static func coreScope(_ entryScope: String?, matches liveScope: String?) -> Bool {
        guard let liveScope else { return true }
        guard let entryScope else { return false }
        return entryScope == liveScope || entryScope.hasPrefix(liveScope + "/")
    }

    private func flushPendingDirectoryWrite(for id: Host.ID) {
        debounceTasks.removeValue(forKey: id)?.cancel()
        guard let pending = pendingDirectoryContents.removeValue(forKey: id) else { return }
        writes[id] = Task { [previous = writes[id], cache] in
            await previous?.value
            await cache.saveAgentDirectory(pending.contents, for: pending.host)
        }
    }

    private func scheduleDirectoryWrite(_ contents: ChatAgentDirectory.Contents, on host: Host) {
        pendingDirectoryContents[host.id] = (host, contents)
        guard debounceTasks[host.id] == nil else { return }
        let delay = writeDebounce
        debounceTasks[host.id] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.debounceTasks[host.id] = nil
            self.flushPendingDirectoryWrite(for: host.id)
        }
    }

    private func replace(
        _ next: [ChatCachedAgent],
        structure: [ChatCachedWorkspace],
        sidebarSnapshot: AgentRowLayoutSnapshot?,
        on host: Host
    ) {
        // Invalidate a cold restore even when a fresh empty snapshot matches
        // the initial empty in-memory value.
        revisions[host.id, default: 0] += 1
        loads[host.id]?.cancel()
        loads[host.id] = nil
        guard
            records[host.id] != next || structures[host.id] != structure
                || sidebarSnapshots[host.id] != sidebarSnapshot
        else { return }
        updateRecords(next, for: host.id)
        structures[host.id] = structure
        sidebarSnapshots[host.id] = sidebarSnapshot
        pendingLoadChangeHostIDs.remove(host.id)
        onChange?(host.id)
        let contents = ChatAgentDirectory.Contents(
            agents: next, workspaces: structure, sidebarSnapshot: sidebarSnapshot)
        scheduleDirectoryWrite(contents, on: host)
    }
}
