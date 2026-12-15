import Foundation
import Observation
import HeelerCore

/// Read-only snapshots borrowed from the Console's existing connections.
/// A request identity also protects against removal/re-addition of a Host
/// whose replacement projection starts its generation counter over.
@MainActor
@Observable
package final class HerdrSidebarSnapshotStore {
    package enum HostState: Equatable, Sendable {
        case loading
        case loaded(AgentRowLayoutSnapshot?)
        case unavailable
    }

    package struct Connection: Equatable, Sendable {
        package let generation: UInt64
        package let revision: UInt64

        package init(
            generation: UInt64,
            revision: UInt64
        ) {
            self.generation = generation
            self.revision = revision
        }
    }

    package private(set) var states: [Host.ID: HostState] = [:]
    package private(set) var loadedSnapshots: [Host.ID: AgentRowLayoutSnapshot] = [:]
    @ObservationIgnored package var onLoaded: (@MainActor (Host.ID, AgentRowLayoutSnapshot?) -> Void)?
    @ObservationIgnored private var connections: [Host.ID: Connection] = [:]
    @ObservationIgnored private var requests: [Host.ID: UUID] = [:]
    @ObservationIgnored private var tasks: [Host.ID: Task<Void, Never>] = [:]

    package init() {}

    package func snapshot(for hostID: Host.ID) -> AgentRowLayoutSnapshot? {
        loadedSnapshots[hostID]
    }

    package func reconcile(
        _ next: [Host.ID: Connection],
        transports: any NotificationTransportProvider,
        yieldBeforeRead: (@MainActor @Sendable (Host.ID) async -> Void)? = nil,
        yieldBeforePublish: (@MainActor @Sendable () async -> Void)? = nil,
        didChange: @escaping @MainActor @Sendable () -> Void
    ) {
        for id in Array(connections.keys) where next[id] == nil {
            invalidate(id)
        }
        for (id, connection) in next where connections[id] != connection {
            let generationChanged = connections[id]?.generation != connection.generation
            connections[id] = connection
            startRead(
                id, transports: transports, clear: generationChanged,
                yieldBeforeRead: yieldBeforeRead, yieldBeforePublish: yieldBeforePublish,
                didChange: didChange)
        }
    }

    package func invalidate(_ hostID: Host.ID) {
        tasks.removeValue(forKey: hostID)?.cancel()
        requests[hostID] = nil
        connections[hostID] = nil
        if states[hostID] != nil { states[hostID] = nil }
        if loadedSnapshots[hostID] != nil { loadedSnapshots[hostID] = nil }
    }

    package func invalidateAll() {
        for id in Array(connections.keys) { invalidate(id) }
    }

    /// Explicit refresh also retries missing/error snapshots without a
    /// plugin-version gate. The editor uses it after a Host config edit.
    package func refresh(
        transports: any NotificationTransportProvider,
        didChange: @escaping @MainActor @Sendable () -> Void
    ) async {
        for id in Array(connections.keys) {
            startRead(id, transports: transports, clear: false, didChange: didChange)
        }
        await waitForPendingReads()
    }

    /// Sync from plugin: re-reads one Host on its current connection and
    /// returns the resulting state, or nil when the Host has no connection
    /// to borrow. A read superseded by reconciliation reports that newer state.
    package func refresh(
        _ hostID: Host.ID,
        transports: any NotificationTransportProvider,
        didChange: @escaping @MainActor @Sendable () -> Void
    ) async -> HostState? {
        guard connections[hostID] != nil else { return nil }
        startRead(hostID, transports: transports, clear: false, didChange: didChange)
        while let task = tasks[hostID] { await task.value }
        return states[hostID]
    }

    package func waitForPendingReads() async {
        while !tasks.isEmpty {
            let pending = Array(tasks.values)
            for task in pending { await task.value }
        }
    }

    private func startRead(
        _ id: Host.ID,
        transports: any NotificationTransportProvider,
        clear: Bool,
        yieldBeforeRead: (@MainActor @Sendable (Host.ID) async -> Void)? = nil,
        yieldBeforePublish: (@MainActor @Sendable () async -> Void)? = nil,
        didChange: @escaping @MainActor @Sendable () -> Void
    ) {
        tasks[id]?.cancel()
        let request = UUID()
        requests[id] = request
        if clear || states[id] == nil {
            if states[id] != .loading { states[id] = .loading }
        }
        if clear, loadedSnapshots[id] != nil {
            loadedSnapshots[id] = nil
        }
        tasks[id] = Task { [weak self] in
            if let yieldBeforeRead {
                await yieldBeforeRead(id)
                guard let self, !Task.isCancelled, requests[id] == request,
                    connections[id] != nil
                else { return }
            }
            let result: HostState
            do {
                let data = try await transports.withNotificationTransport(for: id) {
                    try await $0.readSidebarLayout()
                }
                result = .loaded(AgentRowLayoutSnapshot.decode(data))
            } catch {
                result = .unavailable
            }
            if let yieldBeforePublish {
                await yieldBeforePublish()
            }
            guard let self, !Task.isCancelled, requests[id] == request,
                connections[id] != nil
            else { return }
            let nextSnapshot: AgentRowLayoutSnapshot? =
                if case .loaded(let snapshot) = result { snapshot } else { nil }
            let snapshotChanged = loadedSnapshots[id] != nextSnapshot
            if snapshotChanged { loadedSnapshots[id] = nextSnapshot }
            if states[id] != result { states[id] = result }
            tasks[id] = nil
            if case .loaded(let snapshot) = result { onLoaded?(id, snapshot) }
            if snapshotChanged { didChange() }
        }
    }
}
