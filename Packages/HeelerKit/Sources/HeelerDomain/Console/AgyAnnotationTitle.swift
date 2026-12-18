import Foundation
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore

/// Reads Antigravity CLI (`agy`) conversation titles from `<configRoot>/annotations/<id>.pbtxt`
/// (`ConversationAnnotations.title`) without modifying any Host files or `settings.json`.
package enum AgyAnnotationTitle {
    package static let maximumAnnotationBytes = AgyAnnotation.maximumAnnotationBytes

    package enum ReadOutcome: Equatable, Sendable {
        case titled(root: String, rootID: String, title: String)
        case untitled(root: String, rootID: String)
        case unresolved
    }

    package struct ResolvedConversation: Equatable, Sendable {
        package let root: String
        package let rootID: String
        package let isVerifiedRoot: Bool

        package init(
            root: String,
            rootID: String,
            isVerifiedRoot: Bool
        ) {
            self.root = root
            self.rootID = rootID
            self.isVerifiedRoot = isVerifiedRoot
        }
    }

    package static func annotationPath(in root: String, id: String) -> String {
        RemoteFilePath.join(root, "annotations", "\(id).pbtxt")
    }

    package static func sanitize(_ raw: String) -> String? {
        AgyAnnotation.sanitize(raw)
    }

    /// Parses top-level `title` from Antigravity CLI's Go `prototext` (`ConversationAnnotations`).
    /// Fails closed (returns `nil`) when truncated or syntactically malformed.
    package static func parse(_ data: Data) -> String? {
        AgyAnnotation.parse(data)?.title
    }

    package static func readAnnotation(
        in root: String, rootID: String, files: ChatHostFiles
    ) async throws -> ReadOutcome {
        let path = annotationPath(in: root, id: rootID)
        guard RemoteFilePath.isAcceptable(root), RemoteFilePath.isAcceptable(path) else {
            return .unresolved
        }
        let slice = try await files.read(
            RemoteFileRange(path: path, offset: 0, maxBytes: maximumAnnotationBytes + 1))
        guard let length = slice.length else {
            return .untitled(root: root, rootID: rootID)
        }
        if length > UInt64(maximumAnnotationBytes) {
            return .untitled(root: root, rootID: rootID)
        }
        guard UInt64(slice.data.count) == length else {
            throw TransportError.channelFailed(detail: "incomplete annotation read")
        }
        return parse(slice.data).map { .titled(root: root, rootID: rootID, title: $0) }
            ?? .untitled(root: root, rootID: rootID)
    }

    /// Resolves `sessionID` (including subagent hook IDs via `AgyTranscriptLocator`) to the
    /// top-level conversation's config root and canonical lowercase UUID.
    package static func resolveRootConversation(
        sessionID: String, files: ChatHostFiles
    ) async throws -> ResolvedConversation? {
        guard let id = ConversationReference.canonicalUUID(sessionID) else { return nil }
        switch try await AgyTranscriptLocator(files: files).locate(sessionID: id) {
        case .success(let transcriptPath):
            guard let rootID = AgyTranscriptLocator.sessionID(ofTranscript: transcriptPath) else {
                return nil
            }
            let root = AgyTranscriptLocator.root(ofTranscript: transcriptPath)
            guard RemoteFilePath.isAcceptable(root) else { return nil }
            return ResolvedConversation(root: root, rootID: rootID, isVerifiedRoot: true)
        case .failure(.notWritten), .failure(.notFound):
            let home = try await files.home()
            let roots = try await files.configRoots(
                for: .antigravity,
                defaultRoot: RemoteFilePath.join(home, AgyTranscriptLocator.defaultRoot))
            if let root = try await ChatHostFiles.firstAnswer(across: roots, { root -> String? in
                let path = annotationPath(in: root, id: id)
                guard RemoteFilePath.isAcceptable(root), RemoteFilePath.isAcceptable(path),
                    let status = try await files.status(path), status.kind != .directory
                else { return nil }
                return root
            }) {
                return ResolvedConversation(root: root, rootID: id, isVerifiedRoot: true)
            }
            if let root = try await ChatHostFiles.firstAnswer(across: roots, { root -> String? in
                let folder = AgyTranscriptLocator.folder(in: root, id: id)
                guard RemoteFilePath.isAcceptable(root), RemoteFilePath.isAcceptable(folder),
                    let status = try await files.status(folder),
                    status.kind == nil || status.kind == .directory
                else { return nil }
                return root
            }) {
                return ResolvedConversation(root: root, rootID: id, isVerifiedRoot: false)
            }
            return nil
        }
    }
}

/// Owns read-only per-Host and per-Pane Antigravity CLI annotation title resolution
/// for `ConsoleStore` without adding file reads to `ChatConversationEngine`.
@MainActor
package final class AgyAnnotationTitleStore {
    private struct PaneIdentity: Equatable {
        let terminalID: String
        let workspaceID: String
        let tabID: String

        init(_ agent: Agent) {
            terminalID = agent.terminalID
            workspaceID = agent.workspaceID
            tabID = agent.tabID
        }
    }

    private struct BoundConversation: Equatable {
        let root: String
        let rootID: String
    }

    private enum KnownState: Equatable {
        case unknown
        case untitled(root: String, rootID: String)
        case titled(root: String, rootID: String, title: String)

        var rootID: String? {
            switch self {
            case .unknown: nil
            case .untitled(_, let rootID), .titled(_, let rootID, _): rootID
            }
        }
    }

    private struct Entry {
        var identity: PaneIdentity
        var generation: UInt64
        var boundByChat: BoundConversation?
        var sessionFamily: Set<String> = []
        var known: KnownState = .unknown
        var lastReadKey: String?
        var retries: (key: String, count: Int)?
        var lastObservedStatus: AgentStatus?
    }

    private struct ResolvedSession {
        let root: String
        let rootID: String
    }

    private let retryDelay: Duration
    private let onChange: @MainActor () -> Void
    private var entries: [ConsoleAgent.ID: Entry] = [:]
    private var resolvedSessionsByHost: [Host.ID: (generation: UInt64, map: [String: ResolvedSession])] = [:]
    private var refreshEpoch: [Host.ID: UInt64] = [:]
    private var tasks: [Host.ID: (token: UUID, task: Task<Void, Never>)] = [:]
    private var hasPendingReconcileChange = false
    private static let reconcileBatchCount = 4
    private static let reconcileBatchWindow: Duration = .milliseconds(250)

    package init(retryDelay: Duration, onChange: @escaping @MainActor () -> Void) {
        self.retryDelay = retryDelay
        self.onChange = onChange
    }

    package func consumePendingReconcileChange() -> Bool {
        guard hasPendingReconcileChange else { return false }
        hasPendingReconcileChange = false
        return true
    }

    package func applying(to row: ConsoleAgent) -> ConsoleAgent {
        let updated = applying(to: row.agent, id: row.id)
        guard updated != row.agent else { return row }
        var copy = row
        copy.agent = updated
        return copy
    }

    package func applying(to agent: Agent, id: ConsoleAgent.ID) -> Agent {
        knownTitle(for: agent, id: id).map(agent.applyingConversationTitle) ?? agent
    }

    package func knownTitle(for agent: Agent, id: ConsoleAgent.ID) -> String? {
        guard agent.kind == ChatProgram.agy.rawValue,
            let entry = entries[id],
            entry.identity == PaneIdentity(agent),
            case .titled(_, let rootID, let title) = entry.known
        else { return nil }
        if agent.agentSession == nil && entry.boundByChat == nil {
            return nil
        }
        if let rawSession = agent.agentSession?.value {
            guard let reportedID = ConversationReference.canonicalUUID(rawSession) else {
                return nil
            }
            let matchesKnownConversation = entry.sessionFamily.contains(reportedID)
                || resolvedSessionsByHost[id.hostID]?.map[reportedID]?.rootID == rootID
            guard matchesKnownConversation else {
                return nil
            }
        }
        return title
    }

    package func hasResolvedState(for row: ConsoleAgent) -> Bool {
        guard row.agent.kind == ChatProgram.agy.rawValue,
            let entry = entries[row.id],
            entry.identity == PaneIdentity(row.agent)
        else { return false }
        switch entry.known {
        case .unknown:
            return false
        case .untitled(_, let rootID), .titled(_, let rootID, _):
            if row.agent.agentSession == nil && entry.boundByChat == nil {
                return false
            }
            if let rawSession = row.agent.agentSession?.value {
                guard let reportedID = ConversationReference.canonicalUUID(rawSession) else {
                    return false
                }
                return entry.sessionFamily.contains(reportedID)
                    || resolvedSessionsByHost[row.id.hostID]?.map[reportedID]?.rootID == rootID
            }
            return true
        }
    }

    package func rootConversationID(for row: ConsoleAgent) -> String? {
        guard hasResolvedState(for: row) else { return nil }
        return entries[row.id]?.known.rootID
    }

    package func isKnownUntitled(for row: ConsoleAgent) -> Bool {
        guard row.agent.kind == ChatProgram.agy.rawValue,
            let entry = entries[row.id],
            entry.identity == PaneIdentity(row.agent),
            case .untitled = entry.known
        else { return false }
        return true
    }

    package func noteChatBinding(
        for id: ConsoleAgent.ID, agent: Agent, generation: UInt64, root: String?, rootID: String?
    ) {
        guard agent.kind == ChatProgram.agy.rawValue else { return }
        let identity = PaneIdentity(agent)
        var entry = entries[id].flatMap { existing in
            existing.identity == identity ? existing : nil
        } ?? Entry(identity: identity, generation: generation)
        entry.generation = generation

        if let root, RemoteFilePath.isAcceptable(root),
            let rawID = rootID, let canonical = ConversationReference.canonicalUUID(rawID)
        {
            storeResolution(
                ResolvedSession(root: root, rootID: canonical),
                for: canonical, on: id.hostID, generation: generation)
            if let reportedID = agent.agentSession.flatMap({ ConversationReference.canonicalUUID($0.value) }) {
                storeResolution(
                    ResolvedSession(root: root, rootID: canonical),
                    for: reportedID, on: id.hostID, generation: generation)
            }
            let nextBound = BoundConversation(root: root, rootID: canonical)
            let changedBound = entry.boundByChat != nextBound
            entry.boundByChat = nextBound
            if let knownRootID = entry.known.rootID, knownRootID != canonical {
                let hadTitle: Bool = if case .titled = entry.known { true } else { false }
                entry.known = .unknown
                entry.sessionFamily = [canonical]
                entry.lastReadKey = nil
                entry.retries = nil
                entries[id] = entry
                if hadTitle { onChange() }
                return
            }
            entry.sessionFamily.insert(canonical)
            let knownMatchesBinding: Bool = switch entry.known {
            case .untitled(let knownRoot, let knownRootID), .titled(let knownRoot, let knownRootID, _):
                knownRoot == root && knownRootID == canonical
            case .unknown:
                false
            }
            if !knownMatchesBinding && (changedBound || entry.known == .unknown) {
                entry.lastReadKey = nil
                entry.retries = nil
            }
            entries[id] = entry
            return
        }

        let hadTitle: Bool = if case .titled = entry.known { true } else { false }
        entry.boundByChat = nil
        if agent.agentSession == nil {
            entry.known = .unknown
            entry.sessionFamily = []
            entry.lastReadKey = nil
            entry.retries = nil
            entries[id] = entry
            if hadTitle { onChange() }
        } else {
            entries[id] = entry
        }
    }

    package func bumpRefreshEpoch(for hostID: Host.ID? = nil) {
        if let hostID {
            refreshEpoch[hostID, default: 0] &+= 1
            return
        }
        let hostIDs = Set(entries.keys.map(\.hostID)).union(refreshEpoch.keys)
        for id in hostIDs {
            refreshEpoch[id, default: 0] &+= 1
        }
    }

    package func invalidateHost(_ hostID: Host.ID) {
        tasks[hostID]?.task.cancel()
        tasks[hostID] = nil
        entries = entries.filter { $0.key.hostID != hostID }
        resolvedSessionsByHost[hostID] = nil
        refreshEpoch[hostID] = nil
    }

    package func suspendAll() {
        for running in tasks.values { running.task.cancel() }
        tasks.removeAll()
    }

    @discardableResult
    package func cancelInFlight(on hostID: Host.ID) -> Bool {
        guard let running = tasks[hostID] else { return false }
        running.task.cancel()
        tasks[hostID] = nil
        return true
    }

    package func hasCachedResolution(for agent: Agent, paneID: String, on hostID: Host.ID, generation: UInt64) -> Bool {
        if let reportedID = agent.agentSession.flatMap({ ConversationReference.canonicalUUID($0.value) }) {
            return cachedResolution(for: reportedID, on: hostID, generation: generation) != nil
        }
        let id = ConsoleAgent.ID(hostID: hostID, paneID: paneID)
        guard let entry = entries[id], entry.identity == PaneIdentity(agent) else { return false }
        return entry.boundByChat != nil
    }

    package func readLive(
        for agent: Agent, paneID: String, hostID: Host.ID, generation: UInt64, files: ChatHostFiles,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) async throws -> AgyAnnotationTitle.ReadOutcome {
        try await readLiveResult(
            for: agent, paneID: paneID, hostID: hostID, generation: generation, files: files,
            isCurrent: isCurrent, notifiesChange: true
        ).outcome
    }

    private func readLiveResult(
        for agent: Agent, paneID: String, hostID: Host.ID, generation: UInt64, files: ChatHostFiles,
        isCurrent: @escaping @MainActor () -> Bool,
        notifiesChange: Bool
    ) async throws -> (outcome: AgyAnnotationTitle.ReadOutcome, changed: Bool) {
        guard agent.kind == ChatProgram.agy.rawValue else { return (.unresolved, false) }
        let id = ConsoleAgent.ID(hostID: hostID, paneID: paneID)
        let identity = PaneIdentity(agent)

        let reportedID = agent.agentSession.flatMap { ConversationReference.canonicalUUID($0.value) }
        let resolved: AgyAnnotationTitle.ResolvedConversation?
        if let reportedID {
            if let cached = cachedResolution(for: reportedID, on: hostID, generation: generation) {
                resolved = AgyAnnotationTitle.ResolvedConversation(
                    root: cached.root, rootID: cached.rootID, isVerifiedRoot: true)
            } else {
                let located = try await AgyAnnotationTitle.resolveRootConversation(
                    sessionID: reportedID, files: files)
                guard !Task.isCancelled, isCurrent() else { return (.unresolved, false) }
                if let located, located.isVerifiedRoot {
                    storeResolution(
                        ResolvedSession(root: located.root, rootID: located.rootID),
                        for: reportedID, on: hostID, generation: generation)
                }
                resolved = located
            }
        } else if agent.agentSession == nil,
            let entry = entries[id], entry.identity == identity, let bound = entry.boundByChat
        {
            resolved = AgyAnnotationTitle.ResolvedConversation(
                root: bound.root, rootID: bound.rootID, isVerifiedRoot: true)
        } else {
            return (.unresolved, false)
        }

        guard let resolved else { return (.unresolved, false) }
        let outcome = try await AgyAnnotationTitle.readAnnotation(
            in: resolved.root, rootID: resolved.rootID, files: files)
        guard !Task.isCancelled, isCurrent() else { return (.unresolved, false) }

        var entry = entries[id].flatMap { existing in
            existing.identity == identity ? existing : nil
        } ?? Entry(identity: identity, generation: generation)
        entry.generation = generation
        let previousFamily = entry.sessionFamily
        if entry.known.rootID != resolved.rootID {
            entry.sessionFamily = [resolved.rootID]
        } else {
            entry.sessionFamily.insert(resolved.rootID)
        }
        if let reportedID {
            entry.sessionFamily.insert(reportedID)
        }

        let nextKnown: KnownState = switch outcome {
        case .titled(let root, let rootID, let title):
            .titled(root: root, rootID: rootID, title: title)
        case .untitled(let root, let rootID):
            .untitled(root: root, rootID: rootID)
        case .unresolved:
            entry.known
        }
        let familyChangedForTitled: Bool = if case .titled = nextKnown {
            entry.sessionFamily != previousFamily
        } else {
            false
        }
        let changed = nextKnown != entry.known || familyChangedForTitled
        entry.known = nextKnown
        entries[id] = entry
        if changed, notifiesChange { onChange() }
        return (outcome, changed)
    }

    package func reconcile(
        projections: [Host.ID: any ConsoleHostProjection],
        isActive: Bool,
        hostPlatforms: [Host.ID: HostPlatform],
        offersAgyChat: (Host.ID) -> Bool,
        files: (Host.ID) -> ChatHostFiles,
        isProjectionCurrent: @escaping @MainActor (
            _ hostID: Host.ID, _ expected: any ConsoleHostProjection, _ generation: UInt64
        ) -> Bool,
        awaitForegroundReady: (@MainActor (Host.ID) async -> Void)? = nil,
        shouldDeferPublish: (@MainActor () -> Bool)? = nil,
        awaitPublishReady: (@MainActor () async -> Void)? = nil,
        onReconcileNeeded: @escaping @MainActor () -> Void
    ) {
        for projection in projections.values {
            let hostID = projection.host.id
            guard offersAgyChat(hostID), isActive,
                projection.status == .connected, !projection.isAwaitingSnapshot,
                hostPlatforms[hostID] == .posix
            else {
                tasks[hostID]?.task.cancel()
                tasks[hostID] = nil
                continue
            }

            let generation = projection.transportGeneration
            if resolvedSessionsByHost[hostID]?.generation != generation {
                resolvedSessionsByHost[hostID] = (generation, [:])
            }

            let allRows = Dictionary(
                (Array(projection.agentsByPane.values) + Array(projection.departedAgentsByPane.values))
                    .map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first })
            let epoch = refreshEpoch[hostID, default: 0]

            var changedSynchronously = false
            for (id, entry) in entries where id.hostID == hostID {
                guard let row = allRows[id],
                    row.agent.kind == ChatProgram.agy.rawValue,
                    PaneIdentity(row.agent) == entry.identity
                else {
                    entries[id] = nil
                    changedSynchronously = true
                    continue
                }
                if entry.generation != generation {
                    var updated = entry
                    updated.generation = generation
                    updated.lastReadKey = nil
                    updated.retries = nil
                    entries[id] = updated
                }
            }

            var candidates: [(agent: ConsoleAgent, key: String)] = []
            for row in projection.agentsByPane.values
            where row.agent.kind == ChatProgram.agy.rawValue {
                let id = row.id
                let identity = PaneIdentity(row.agent)
                var entry = entries[id] ?? Entry(identity: identity, generation: generation)
                entry.generation = generation
                entries[id] = entry

                let reported = row.agent.agentSession.flatMap {
                    ConversationReference.canonicalUUID($0.value)
                }
                let token = reported ?? entry.boundByChat?.rootID
                guard let token, !token.isEmpty else {
                    if entry.boundByChat == nil, entry.known != .unknown {
                        let hadTitle: Bool = if case .titled = entry.known { true } else { false }
                        entries[id]?.known = .unknown
                        entries[id]?.sessionFamily = []
                        entries[id]?.lastReadKey = nil
                        entries[id]?.retries = nil
                        if hadTitle { changedSynchronously = true }
                    }
                    continue
                }
                let key = "\(generation):\(row.agent.terminalID):\(token):\(epoch)"
                let finishedTurnWhileUntitled: Bool =
                    if case .untitled = entry.known {
                        entry.lastObservedStatus == .working
                            && (row.agent.status == .idle || row.agent.status == .done)
                    } else {
                        false
                    }
                if finishedTurnWhileUntitled {
                    entry.lastReadKey = nil
                    entry.retries = nil
                }
                entry.lastObservedStatus = row.agent.status
                entries[id] = entry
                if entry.lastReadKey != key {
                    candidates.append((row, key))
                }
            }

            if changedSynchronously {
                onChange()
            }

            guard tasks[hostID] == nil, !candidates.isEmpty else { continue }
            let hostFiles = files(hostID)
            let taskToken = UUID()
            let task = Task { [weak self, weak projection] in
                guard let self, let projection else { return }
                var needsRetry = false
                var batchChanges = 0
                var lastNotifyAt = ContinuousClock.now
                @MainActor
                func flushBatch(force: Bool) {
                    guard self.hasPendingReconcileChange else { return }
                    if shouldDeferPublish?() == true { return }
                    if !force {
                        let elapsed = ContinuousClock.now - lastNotifyAt
                        guard batchChanges >= Self.reconcileBatchCount || elapsed >= Self.reconcileBatchWindow else {
                            return
                        }
                    }
                    self.hasPendingReconcileChange = false
                    batchChanges = 0
                    lastNotifyAt = ContinuousClock.now
                    self.onChange()
                }
                for candidate in candidates {
                    await awaitForegroundReady?(hostID)
                    await awaitPublishReady?()
                    guard !Task.isCancelled, isProjectionCurrent(hostID, projection, generation)
                    else { break }

                    let agentID = candidate.agent.id
                    let key = candidate.key
                    let priorRetries = self.entries[agentID]?.retries.flatMap {
                        $0.key == key ? $0.count : nil
                    } ?? 0

                    let outcome: AgyAnnotationTitle.ReadOutcome
                    var changed = false
                    do {
                        let result = try await self.readLiveResult(
                            for: candidate.agent.agent,
                            paneID: candidate.agent.agent.paneID,
                            hostID: hostID,
                            generation: generation,
                            files: hostFiles,
                            isCurrent: { isProjectionCurrent(hostID, projection, generation) },
                            notifiesChange: false)
                        outcome = result.outcome
                        changed = result.changed
                    } catch {
                        outcome = .unresolved
                    }
                    guard !Task.isCancelled, isProjectionCurrent(hostID, projection, generation) else {
                        break
                    }
                    self.entries[agentID]?.lastReadKey = key

                    switch outcome {
                    case .titled, .untitled:
                        self.entries[agentID]?.retries = nil
                    case .unresolved:
                        if priorRetries < 3 {
                            self.entries[agentID]?.retries = (key, priorRetries + 1)
                            self.entries[agentID]?.lastReadKey = nil
                            needsRetry = true
                        } else {
                            self.entries[agentID]?.retries = nil
                        }
                    }

                    if changed {
                        self.hasPendingReconcileChange = true
                        batchChanges += 1
                        flushBatch(force: false)
                    }
                }
                if isProjectionCurrent(hostID, projection, generation) {
                    flushBatch(force: true)
                }
                if needsRetry { try? await Task.sleep(for: self.retryDelay) }
                guard !Task.isCancelled else { return }
                if self.tasks[hostID]?.token == taskToken {
                    self.tasks[hostID] = nil
                }
                if isProjectionCurrent(hostID, projection, generation) {
                    onReconcileNeeded()
                }
            }
            tasks[hostID] = (taskToken, task)
        }
    }

    private func cachedResolution(
        for sessionID: String, on hostID: Host.ID, generation: UInt64
    ) -> ResolvedSession? {
        guard let cached = resolvedSessionsByHost[hostID], cached.generation == generation else {
            return nil
        }
        return cached.map[sessionID]
    }

    private func storeResolution(
        _ resolution: ResolvedSession, for sessionID: String, on hostID: Host.ID, generation: UInt64
    ) {
        if resolvedSessionsByHost[hostID]?.generation != generation {
            resolvedSessionsByHost[hostID] = (generation, [sessionID: resolution])
        } else {
            resolvedSessionsByHost[hostID]?.map[sessionID] = resolution
        }
    }
}
