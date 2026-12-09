import Foundation
import Synchronization

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerExtensionCore
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif
#if canImport(HeelerChatCoreTestSupport)
import HeelerChatCoreTestSupport
#endif
#if canImport(HeelerTransportTestSupport)
import HeelerTransportTestSupport
#endif

/// ActivityKit stand-in for `HostLiveActivityCoordinator` tests: records
/// request/update/end and lets the test push tokens and run-states.
@MainActor
package final class FakeLiveActivityController: LiveActivityControlling {
    package var areEnabled = true
    package var requestError: (any Error)?

    package private(set) var requested: [AgentActivityAttributes.ContentState] = []
    package private(set) var requestedHandles: [LiveActivityHandle] = []
    package private(set) var updates: [
        (id: String, content: AgentActivityAttributes.ContentState, refreshesRelevance: Bool)
    ] = []
    package private(set) var ended: [(id: String, finalContent: AgentActivityAttributes.ContentState?, immediate: Bool)] =
        []

    private var nextID = 1
    private var records: [String: Record] = [:]
    /// Token streams whose consumer has not terminated. A cancelled consumer
    /// or a finished stream removes itself, so the count follows the
    /// coordinator's own cancellation rather than this fake's records.
    private let tokenSubscribers = SubscriberLedger()
    package var onDiagnostic: ((String) -> Void)?

    package init() {}

    package var tokenSubscriberCount: Int { tokenSubscribers.count }

    package func finishStreams() {
        for record in records.values {
            for continuation in record.tokenContinuations { continuation.finish() }
            for continuation in record.stateContinuations { continuation.finish() }
        }
        records.removeAll()
    }

    private struct Record {
        var id: String
        var hostID: UUID
        var content: AgentActivityAttributes.ContentState?
        /// iOS keeps an ended activity on the Lock Screen for a while, and
        /// lists it as ended until then.
        var state: LiveActivityRunState = .active
        var lastToken: Data?
        var tokenContinuations: [AsyncStream<Data>.Continuation] = []
        var stateContinuations: [AsyncStream<LiveActivityRunState>.Continuation] = []
    }

    package func seed(id: String, hostID: UUID, state: LiveActivityRunState = .active) {
        records[id] = Record(id: id, hostID: hostID, state: state)
    }

    package func emitToken(id: String, _ data: Data) {
        onDiagnostic?("token emitted subscribers=\(records[id]?.tokenContinuations.count ?? 0)")
        records[id]?.lastToken = data
        for continuation in records[id]?.tokenContinuations ?? [] {
            continuation.yield(data)
        }
    }

    package func emitState(id: String, _ state: LiveActivityRunState) {
        records[id]?.state = state
        for continuation in records[id]?.stateContinuations ?? [] {
            continuation.yield(state)
        }
    }

    /// iOS moved the activity on while the app was suspended, so the app
    /// learns of it only by listing the activities again.
    package func setStateWhileSuspended(id: String, _ state: LiveActivityRunState) {
        records[id]?.state = state
    }

    package func activityID(for hostID: UUID) -> String? {
        records.values.first(where: { $0.hostID == hostID })?.id
    }

    package func request(
        attributes: AgentActivityAttributes,
        content: AgentActivityAttributes.ContentState
    ) throws -> LiveActivityHandle {
        if let requestError { throw requestError }
        guard areEnabled else { throw LiveActivityRequestError.requestFailed() }
        guard let hostID = UUID(uuidString: attributes.hostID) else {
            throw LiveActivityRequestError.invalidHostID
        }
        let id = "act-\(nextID)"
        nextID += 1
        requested.append(content)
        let handle = LiveActivityHandle(id: id, hostID: hostID)
        requestedHandles.append(handle)
        records[id] = Record(id: id, hostID: hostID, content: content)
        return handle
    }

    package func update(id: String, content: AgentActivityAttributes.ContentState, refreshesRelevance: Bool) {
        updates.append((id, content, refreshesRelevance))
        records[id]?.content = content
    }

    package func end(
        id: String,
        finalContent: AgentActivityAttributes.ContentState?,
        immediate: Bool
    ) {
        ended.append((id, finalContent, immediate))
        if let record = records.removeValue(forKey: id) {
            for continuation in record.tokenContinuations { continuation.finish() }
            for continuation in record.stateContinuations { continuation.finish() }
        }
    }

    package func currentActivities() -> [LiveActivitySnapshot] {
        records.values.map { LiveActivitySnapshot(id: $0.id, hostID: $0.hostID, state: $0.state) }
    }

    package func pushTokenUpdates(for handle: LiveActivityHandle) -> AsyncStream<Data> {
        AsyncStream { continuation in
            guard var record = records[handle.id] else {
                continuation.finish()
                return
            }
            let subscribers = tokenSubscribers
            let subscriber = subscribers.insert()
            continuation.onTermination = { _ in subscribers.remove(subscriber) }
            record.tokenContinuations.append(continuation)
            let replay = record.lastToken
            records[handle.id] = record
            // ActivityKit yields the current token as soon as the sequence
            // is observed, then subsequent rotations.
            if let replay { continuation.yield(replay) }
        }
    }

    package func stateUpdates(for handle: LiveActivityHandle) -> AsyncStream<LiveActivityRunState> {
        stream(for: handle) { $0.stateContinuations.append($1) }
    }

    private func stream<Element>(
        for handle: LiveActivityHandle,
        register: (inout Record, AsyncStream<Element>.Continuation) -> Void
    ) -> AsyncStream<Element> {
        AsyncStream { continuation in
            guard var record = records[handle.id] else {
                continuation.finish()
                return
            }
            register(&record, continuation)
            records[handle.id] = record
        }
    }
}

/// Live subscriber ids. `onTermination` runs off the main actor, synchronously
/// with the cancellation or finish that ends a stream.
private final class SubscriberLedger: Sendable {
    private let ids = Mutex<Set<UUID>>([])

    var count: Int { ids.withLock { $0.count } }

    func insert() -> UUID {
        let id = UUID()
        ids.withLock { _ = $0.insert(id) }
        return id
    }

    func remove(_ id: UUID) {
        ids.withLock { _ = $0.remove(id) }
    }
}
