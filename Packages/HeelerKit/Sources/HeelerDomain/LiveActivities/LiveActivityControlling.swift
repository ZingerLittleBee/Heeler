#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif
import Foundation
import HeelerExtensionCore

/// A started (or adopted) Live Activity, identified the way ActivityKit
/// identifies it plus the Host it was requested for.
package struct LiveActivityHandle: Hashable, Sendable {
    package var id: String
    package var hostID: UUID

    package init(
        id: String,
        hostID: UUID
    ) {
        self.id = id
        self.hostID = hostID
    }
}

/// ActivityKit's `ActivityState`, reduced to what the coordinator observes.
package enum LiveActivityRunState: Sendable, Equatable {
    case active
    case stale
    case ended
    case dismissed

    /// Whether the activity still takes updates. iOS lists an ended one
    /// until it leaves the Lock Screen, up to four hours later.
    package var isRunning: Bool { self == .active || self == .stale }
}

/// An activity ActivityKit still holds, with its state.
package struct LiveActivitySnapshot: Sendable, Equatable {
    package var id: String
    package var hostID: UUID
    package var state: LiveActivityRunState

    package init(
        id: String,
        hostID: UUID,
        state: LiveActivityRunState
    ) {
        self.id = id
        self.hostID = hostID
        self.state = state
    }
}

package enum LiveActivityRequestError: Error, Sendable, Equatable {
    /// ActivityKit refused the request, or Live Activities are unavailable.
    /// Carries ActivityKit's own reason for the Settings diagnostic row.
    case requestFailed(String = "")
    /// `AgentActivityAttributes.hostID` was not a UUID string.
    case invalidHostID
}

/// Abstracts ActivityKit so `HostLiveActivityCoordinator` can be tested
/// without starting a real Live Activity. Production uses
/// `ActivityKitLiveActivityController`.
@MainActor
package protocol LiveActivityControlling: AnyObject {
    var areEnabled: Bool { get }
    var usesAsyncQueries: Bool { get }

    func loadCurrentActivities() async -> [LiveActivitySnapshot]

    func loadAreEnabled() async -> Bool

    func request(
        attributes: AgentActivityAttributes,
        content: AgentActivityAttributes.ContentState
    ) throws -> LiveActivityHandle

    func update(id: String, content: AgentActivityAttributes.ContentState, refreshesRelevance: Bool)

    func end(
        id: String,
        finalContent: AgentActivityAttributes.ContentState?,
        immediate: Bool
    )

    func currentActivities() -> [LiveActivitySnapshot]

    func pushTokenUpdates(for handle: LiveActivityHandle) -> AsyncStream<Data>

    func stateUpdates(for handle: LiveActivityHandle) -> AsyncStream<LiveActivityRunState>
}

extension LiveActivityControlling {
    package var usesAsyncQueries: Bool { false }

    package func loadCurrentActivities() async -> [LiveActivitySnapshot] {
        currentActivities()
    }

    package func loadAreEnabled() async -> Bool {
        areEnabled
    }
}

#if canImport(ActivityKit) && os(iOS)
/// Production ActivityKit adapter: one `Activity<AgentActivityAttributes>`
/// per Host, started with `pushType: .token` so the plugin can push updates
/// after the app suspends (docs/agents/live-activity-contract.md).
///
/// ActivityKit is the source of truth — this type does not cache `Activity`
/// references, so Swift 6 never treats them as MainActor-isolated bindings
/// when handing them to ActivityKit's nonisolated update/end/async APIs.
@MainActor
package final class ActivityKitLiveActivityController: LiveActivityControlling {
    private var cachedAreEnabled: Bool?
    private var enablementTask: Task<Void, Never>?

    deinit {
        enablementTask?.cancel()
    }

    package var usesAsyncQueries: Bool { true }

    package var areEnabled: Bool {
        if let cachedAreEnabled { return cachedAreEnabled }
        let initial = Self.readAreEnabled()
        cachedAreEnabled = initial
        startEnablementObserverIfNeeded()
        return initial
    }

    package func loadAreEnabled() async -> Bool {
        if let cachedAreEnabled { return cachedAreEnabled }
        let initial = await Task.detached(priority: .utility) {
            Self.readAreEnabled()
        }.value
        if cachedAreEnabled == nil {
            cachedAreEnabled = initial
        }
        startEnablementObserverIfNeeded()
        return cachedAreEnabled ?? initial
    }

    package func loadCurrentActivities() async -> [LiveActivitySnapshot] {
        await Task.detached(priority: .utility) {
            Self.readCurrentActivities()
        }.value
    }

    private func startEnablementObserverIfNeeded() {
        guard enablementTask == nil else { return }
        enablementTask = Task.detached(priority: .utility) { [weak self] in
            await Self.observeEnablement { enabled in
                self?.cachedAreEnabled = enabled
            }
        }
    }

    nonisolated private static func readAreEnabled() -> Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    nonisolated private static func observeEnablement(
        onChange: @escaping @MainActor @Sendable (Bool) -> Void
    ) async {
        let info = ActivityAuthorizationInfo()
        await onChange(info.areActivitiesEnabled)
        for await enabled in info.activityEnablementUpdates {
            guard !Task.isCancelled else { break }
            await onChange(enabled)
        }
    }

    package func request(
        attributes: AgentActivityAttributes,
        content: AgentActivityAttributes.ContentState
    ) throws -> LiveActivityHandle {
        guard let hostID = UUID(uuidString: attributes.hostID) else {
            throw LiveActivityRequestError.invalidHostID
        }
        do {
            let activity = try Activity.request(
                attributes: attributes,
                content: ActivityContent(
                    state: content, staleDate: nil, relevanceScore: content.counts.relevanceScore(at: Date())),
                pushType: .token)
            return LiveActivityHandle(id: activity.id, hostID: hostID)
        } catch {
            throw LiveActivityRequestError.requestFailed(String(describing: error))
        }
    }

    package func update(id: String, content: AgentActivityAttributes.ContentState, refreshesRelevance: Bool) {
        Task { await Self.pushUpdate(id: id, content: content, refreshesRelevance: refreshesRelevance) }
    }

    package func end(
        id: String,
        finalContent: AgentActivityAttributes.ContentState?,
        immediate: Bool
    ) {
        let content = finalContent.map {
            ActivityContent(state: $0, staleDate: nil, relevanceScore: $0.counts.relevanceScore(at: Date()))
        }
        let policy: ActivityUIDismissalPolicy = immediate ? .immediate : .default
        Task { await Self.pushEnd(id: id, content: content, policy: policy) }
    }

    package func currentActivities() -> [LiveActivitySnapshot] {
        Self.readCurrentActivities()
    }

    nonisolated private static func readCurrentActivities() -> [LiveActivitySnapshot] {
        Self.systemActivities().compactMap { activity in
            guard let hostID = UUID(uuidString: activity.attributes.hostID) else { return nil }
            return LiveActivitySnapshot(id: activity.id, hostID: hostID, state: Self.runState(activity.activityState))
        }
    }

    package func pushTokenUpdates(for handle: LiveActivityHandle) -> AsyncStream<Data> {
        AsyncStream { continuation in
            let task = Task { await Self.forwardTokens(id: handle.id, to: continuation) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    package func stateUpdates(for handle: LiveActivityHandle) -> AsyncStream<LiveActivityRunState> {
        AsyncStream { continuation in
            let task = Task { await Self.forwardStates(id: handle.id, to: continuation) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    nonisolated private static func systemActivities() -> [Activity<AgentActivityAttributes>] {
        Activity<AgentActivityAttributes>.activities
    }

    nonisolated private static func activity(id: String) -> Activity<AgentActivityAttributes>? {
        systemActivities().first { $0.id == id }
    }

    nonisolated private static func runState(_ state: ActivityState) -> LiveActivityRunState {
        switch state {
        case .active, .pending: .active
        case .stale: .stale
        case .ended: .ended
        case .dismissed: .dismissed
        @unknown default: .active
        }
    }

    nonisolated private static func pushUpdate(
        id: String, content: AgentActivityAttributes.ContentState, refreshesRelevance: Bool
    ) async {
        guard let activity = activity(id: id) else { return }
        let shown = activity.content
        let now = Date()
        let score = if refreshesRelevance {
            content.counts.relevanceScore(at: now)
        } else {
            content.counts.relevanceScore(at: now, replacing: (shown.state.counts, shown.relevanceScore))
        }
        await activity.update(ActivityContent(state: content, staleDate: nil, relevanceScore: score))
    }

    nonisolated private static func pushEnd(
        id: String,
        content: ActivityContent<AgentActivityAttributes.ContentState>?,
        policy: ActivityUIDismissalPolicy
    ) async {
        guard let activity = activity(id: id) else { return }
        await activity.end(content, dismissalPolicy: policy)
    }

    nonisolated private static func forwardTokens(
        id: String, to continuation: AsyncStream<Data>.Continuation
    ) async {
        guard let activity = activity(id: id) else {
            continuation.finish()
            return
        }
        for await token in activity.pushTokenUpdates {
            continuation.yield(token)
        }
        continuation.finish()
    }

    nonisolated private static func forwardStates(
        id: String, to continuation: AsyncStream<LiveActivityRunState>.Continuation
    ) async {
        guard let activity = activity(id: id) else {
            continuation.finish()
            return
        }
        for await state in activity.activityStateUpdates {
            continuation.yield(runState(state))
        }
        continuation.finish()
    }

    package init() {}
}
#else
@MainActor
package final class ActivityKitLiveActivityController: LiveActivityControlling {
    package var areEnabled: Bool { false }

    package func request(
        attributes: AgentActivityAttributes,
        content: AgentActivityAttributes.ContentState
    ) throws -> LiveActivityHandle {
        throw LiveActivityRequestError.requestFailed("ActivityKit unavailable")
    }

    package func update(id: String, content: AgentActivityAttributes.ContentState, refreshesRelevance: Bool) {}

    package func end(
        id: String,
        finalContent: AgentActivityAttributes.ContentState?,
        immediate: Bool
    ) {}

    package func currentActivities() -> [LiveActivitySnapshot] { [] }

    package func pushTokenUpdates(for handle: LiveActivityHandle) -> AsyncStream<Data> {
        AsyncStream { $0.finish() }
    }

    package func stateUpdates(for handle: LiveActivityHandle) -> AsyncStream<LiveActivityRunState> {
        AsyncStream { $0.finish() }
    }

    package init() {}
}
#endif
