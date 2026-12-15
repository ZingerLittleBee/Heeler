import Foundation
import Observation
import os
import HeelerExtensionCore
import HeelerCore
import HeelerTransport

extension AgentUsageHostHelperNeed {
    package var exclusion: AgentUsageExclusion {
        switch self {
        case .notInstalled: .needsHostHelper
        case .outdated: .updateHostHelper
        case .waitingForCore: .waitingForCore
        case .waitingForTmux: .waitingForTmux
        case .waitingForRex: .waitingForRex
        case .nodeGone: .repairHostHelper
        case .notOnWindows: .hostHelperNotOnWindows
        }
    }
}

/// One Host's on-demand Usage reading. A Herdr TUI Host's connection is borrowed
/// from Console, so opening Usage starts no independent SSH connection there. A
/// core Host's read dials one when Console has none (ADR 0033).
@MainActor
@Observable
package final class AgentUsageStore {
    package enum State: Equatable, Sendable {
        case idle
        case loading
        case requirement(String)
        case unsupportedPlatform
        case hostHelper(AgentUsageHostHelperNeed)
        case runtimeMissing
        case updateRequired
        case available(AgentUsageReport)
        case failed(String)

        /// The read failed on the way to the Host, not at the Host's answer.
        package nonisolated var couldNotReachHost: Bool {
            self == .failed(AgentUsageStore.connectionFailureMessage)
        }
    }

    package struct Reading: Sendable {
        package let state: State
        package let pluginVersion: PluginVersion?

        package init(
            state: State,
            pluginVersion: PluginVersion?
        ) {
            self.state = state
            self.pluginVersion = pluginVersion
        }
    }

    package struct ResolvedPlugin: Equatable, Sendable {
        package let version: PluginVersion
        package let pluginRoot: String

        package init(
            version: PluginVersion,
            pluginRoot: String
        ) {
            self.version = version
            self.pluginRoot = pluginRoot
        }

        package init?(_ installation: HeelerPluginInstallation) {
            guard let version = installation.parsedVersion,
                HeelerPluginFeature.usage.isSupported(by: version),
                installation.isEnabled,
                !installation.hasManifestWarning,
                let pluginRoot = installation.pluginRoot
            else { return nil }
            self.init(version: version, pluginRoot: pluginRoot)
        }
    }

    private actor ResolvedPluginCache {
        private static let ttl: Duration = .seconds(900)
        private var cached: (plugin: ResolvedPlugin, resolvedAt: ContinuousClock.Instant)?

        func current() -> ResolvedPlugin? {
            guard let cached, cached.resolvedAt.duration(to: .now) < Self.ttl else { return nil }
            return cached.plugin
        }

        func store(_ plugin: ResolvedPlugin?) {
            cached = plugin.map { ($0, .now) }
        }
    }

    private struct RefreshParams: Equatable {
        let timeZone: String
        let claudeLimits: Bool
        let codexLimits: Bool
        let agyLimits: Bool
    }

    package struct RefreshKey: Hashable {
        package let limits: AgentUsageLimitsChoice
        package let generation: Int

        package init(
            limits: AgentUsageLimitsChoice,
            generation: Int
        ) {
            self.limits = limits
            self.generation = generation
        }
    }

    package nonisolated static let pollInterval: Duration = .seconds(3)
    package nonisolated static let adaptivePollIntervals: [Duration] = [
        .milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2), .seconds(3),
    ]
    package nonisolated static let limitsPollIntervals: [Duration] = [
        .milliseconds(200), .milliseconds(300), .milliseconds(500), .milliseconds(500), .seconds(1),
    ]
    package nonisolated static let autoRefreshFreshnessTTL: Duration = .seconds(15)
    package nonisolated static let prewarmLimitsFreshnessTTL: Duration = .seconds(50)
    package nonisolated static let maximumRetryInterval: Duration = .seconds(30)

    private var snapshotState: State = .idle
    @ObservationIgnored private var snapshotIncludesClaudeLimits = false
    @ObservationIgnored private var snapshotIncludesCodexLimits = true
    @ObservationIgnored private var snapshotIncludesAgyLimits = true
    package private(set) var state: State = .idle
    package private(set) var isLoading = false
    package private(set) var isShowingCachedData = false
    package private(set) var refreshFailure: String?
    package private(set) var readAt: Date?
    package var figuresReadAt: Date? {
        guard let readAt, case .available(let report) = snapshotState else { return readAt }
        return report.figuresDate(readAt: readAt)
    }
    package private(set) var pluginVersion: PluginVersion?
    @ObservationIgnored package var didChange: (@MainActor () -> Void)?
    package private(set) var refreshGeneration = 0
    package var limits: AgentUsageLimitsChoice {
        didSet {
            guard oldValue != limits else { return }
            syncDerivedState()
            endRefresh()
            didChange?()
        }
    }

    private func syncDerivedState() {
        let next: State
        if case .available(var report) = snapshotState {
            if !limits.claude {
                report = report.hidingClaudeLimits()
            } else if !snapshotIncludesClaudeLimits {
                report = refreshFailure == nil ? report.readingClaudeLimits() : report.failedClaudeLimits()
            }
            if !limits.codex {
                report = report.hidingCodexLimits()
            } else if !snapshotIncludesCodexLimits {
                report = refreshFailure == nil ? report.readingCodexLimits() : report.failedCodexLimits()
            }
            if !limits.agy {
                report = report.hidingAgyLimits()
            } else if !snapshotIncludesAgyLimits {
                report = refreshFailure == nil ? report.readingAgyLimits() : report.failedAgyLimits()
            }
            next = .available(report)
        } else {
            next = snapshotState
        }
        if state != next {
            state = next
        }
    }

    package var refreshKey: RefreshKey {
        RefreshKey(limits: limits, generation: refreshGeneration)
    }

    package var hasReport: Bool {
        if case .available = snapshotState { true } else { false }
    }

    package var hasReadyLimits: Bool {
        if case .available(let report) = state { report.hasReadyLimits } else { false }
    }

    package var isInitialLoading: Bool {
        switch snapshotState {
        case .loading: true
        case .idle: isLoading
        case .available(let report): report.isAwaitingInitialScan && refreshFailure == nil
        default: false
        }
    }

    package var isRefreshingInBackground: Bool {
        guard case .available(let report) = snapshotState, !report.isAwaitingInitialScan, refreshFailure == nil else {
            return false
        }
        return isLoading || report.refreshing == true
    }

    package var isRetryingRefresh: Bool { refreshFailure != nil && pollingInterval != nil }

    @ObservationIgnored private let hostID: Host.ID
    @ObservationIgnored private let read: @MainActor (String, Bool, Bool, Bool) async throws -> Reading
    @ObservationIgnored private let limitsReader: LimitsReader?
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let pollSchedule: [Duration]
    @ObservationIgnored private let freshnessTTL: Duration
    @ObservationIgnored private let diskCache: AgentUsageDiskCache?
    @ObservationIgnored private var request: UUID?
    @ObservationIgnored private var activeParams: RefreshParams?
    @ObservationIgnored private var lastRead: ContinuousClock.Instant?
    @ObservationIgnored private var lastFullCompletedAt: ContinuousClock.Instant?
    @ObservationIgnored private var lastLimitsCompletedAt: ContinuousClock.Instant?
    @ObservationIgnored private var lastCompletedParams: RefreshParams?
    @ObservationIgnored private var lastLimitsParams: RefreshParams?
    @ObservationIgnored private var consecutiveFailures = 0
    @ObservationIgnored private var consecutiveWaits = 0
    @ObservationIgnored private var consecutiveRefreshingReads = 0
    @ObservationIgnored private var pendingPause: Task<Void, any Error>?
    @ObservationIgnored private var readWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored private var readsStarted = 0
    @ObservationIgnored private var readsCompleted = 0
    @ObservationIgnored private var accountChangeWrites: [UUID: Int] = [:]
    @ObservationIgnored private var hydrationTask: Task<Void, Never>?
    @ObservationIgnored private var isPrewarmingLimits = false
    @ObservationIgnored package var onInvalidateCache: (@MainActor () -> Void)?
    @ObservationIgnored package var onInvalidatePluginCache: (@Sendable () async -> Void)?

    package convenience init(hostID: Host.ID, transports: any NotificationTransportProvider,
        limits: AgentUsageLimitsChoice = AgentUsageLimitsChoice(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        let pluginCache = ResolvedPluginCache()
        self.init(hostID: hostID, reader: Reader { timeZone, claudeLimits, codexLimits, agyLimits in
            let cachedPlugin = await pluginCache.current()
            return try await transports.withNotificationTransport(for: hostID) { transport in
                try await Self.reading(
                    over: transport, timeZone: timeZone, claudeLimits: claudeLimits,
                    codexLimits: codexLimits, agyLimits: agyLimits,
                    cachedPlugin: cachedPlugin,
                    onPluginResolved: { plugin in
                        await pluginCache.store(plugin)
                    })
            }
        }, limits: limits, sleep: sleep, pollSchedule: [Self.pollInterval], diskCache: nil)
        onInvalidateCache = {
            Task { await pluginCache.store(nil) }
        }
        onInvalidatePluginCache = {
            await pluginCache.store(nil)
        }
    }

    package convenience init(hostID: Host.ID, limits: AgentUsageLimitsChoice = AgentUsageLimitsChoice(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        read: @escaping @MainActor (String, Bool) async throws -> State) {
        self.init(hostID: hostID, reader: Reader { timeZone, claudeLimits, _, _ in
            Reading(state: try await read(timeZone, claudeLimits), pluginVersion: nil)
        }, limits: limits, sleep: sleep, pollSchedule: [Self.pollInterval], diskCache: nil)
    }

    package convenience init(hostID: Host.ID, limits: AgentUsageLimitsChoice = AgentUsageLimitsChoice(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        readWithAgy: @escaping @MainActor (String, Bool, Bool) async throws -> State) {
        self.init(hostID: hostID, reader: Reader { timeZone, claudeLimits, _, agyLimits in
            Reading(state: try await readWithAgy(timeZone, claudeLimits, agyLimits), pluginVersion: nil)
        }, limits: limits, sleep: sleep, pollSchedule: [Self.pollInterval], diskCache: nil)
    }

    package struct Reader {
        package let read: @MainActor (String, Bool, Bool, Bool) async throws -> Reading

        package init(_ read: @escaping @MainActor (String, Bool, Bool, Bool) async throws -> Reading) {
            self.read = read
        }

        package init(_ read: @escaping @MainActor (String, Bool, Bool) async throws -> Reading) {
            self.read = { timeZone, claudeLimits, _, agyLimits in
                try await read(timeZone, claudeLimits, agyLimits)
            }
        }

        package init(_ read: @escaping @MainActor (String, Bool) async throws -> Reading) {
            self.read = { timeZone, claudeLimits, _, _ in
                try await read(timeZone, claudeLimits)
            }
        }
    }

    package struct LimitsReader {
        package let readSnapshot: @MainActor () async throws -> AgentUsageLimitsSnapshot?
        package let readLimitsOnly: @MainActor (String, Bool, Bool, Bool, Bool) async throws -> AgentUsageLimitsSnapshot?
        package let readFull: @MainActor (String, Bool, Bool, Bool, Bool) async throws -> Reading
        package let withSession: @MainActor (@MainActor () async -> Void) async -> Void

        package init(
            readSnapshot: @escaping @MainActor () async throws -> AgentUsageLimitsSnapshot?,
            readLimitsOnly: @escaping @MainActor (String, Bool, Bool, Bool, Bool) async throws -> AgentUsageLimitsSnapshot?,
            readFull: @escaping @MainActor (String, Bool, Bool, Bool, Bool) async throws -> Reading,
            withSession: @escaping @MainActor (@MainActor () async -> Void) async -> Void
        ) {
            self.readSnapshot = readSnapshot
            self.readLimitsOnly = readLimitsOnly
            self.readFull = readFull
            self.withSession = withSession
        }
    }

    package init(hostID: Host.ID, reader: Reader, limits: AgentUsageLimitsChoice = AgentUsageLimitsChoice(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        pollSchedule: [Duration] = AgentUsageStore.adaptivePollIntervals,
        diskCache: AgentUsageDiskCache? = AgentUsageDiskCache.defaultIfEnabled,
        limitsReader: LimitsReader? = nil,
        freshnessTTL: Duration = .zero) {
        self.hostID = hostID
        read = reader.read
        self.limitsReader = limitsReader
        self.sleep = sleep
        self.pollSchedule = pollSchedule
        self.freshnessTTL = freshnessTTL
        self.diskCache = diskCache
        self.limits = limits
        if let diskCache {
            if let cached = diskCache.cachedReportIfLoaded(for: hostID) {
                applyHydratedCache(cached)
            } else if !diskCache.isSharedCache, let cached = diskCache.loadReport(for: hostID) {
                applyHydratedCache(cached)
            } else {
                hydrationTask = Task { [weak self] in
                    let loaded = await diskCache.loadReportAsync(for: hostID)
                    guard let self, !Task.isCancelled else { return }
                    self.hydrationTask = nil
                    guard let loaded else { return }
                    if self.snapshotState == .idle || self.snapshotState == .loading {
                        self.applyHydratedCache(loaded)
                    } else if case .available(let current) = self.snapshotState, current.isLimitsOnlyPlaceholder {
                        let merged = loaded.report.withoutRefreshing().merging(
                            limitsSnapshot: AgentUsageLimitsSnapshot(
                                version: 1,
                                runtime: current.runtime,
                                generatedAt: current.generatedAt,
                                limitsRefreshing: current.limitsRefreshing,
                                refreshingProviders: current.refreshingProviders,
                                prefs: nil,
                                programs: (current.programs ?? []).map {
                                    AgentUsageLimitsSnapshot.Program(
                                        program: $0.program, usageLimits: $0.usageLimits, accounts: $0.accounts)
                                }),
                            timeZone: current.timeZone ?? TimeZone.current.identifier)
                        self.snapshotState = .available(merged)
                        self.readAt = loaded.readAt
                        self.pluginVersion = self.pluginVersion ?? loaded.pluginVersion.flatMap(PluginVersion.init)
                        self.isShowingCachedData = true
                        self.syncDerivedState()
                    }
                }
            }
        }
    }

    private func applyHydratedCache(_ cached: AgentUsageDiskCache.CachedReport) {
        snapshotState = .available(cached.report.withoutRefreshing())
        snapshotIncludesClaudeLimits = cached.includesClaudeLimits
        snapshotIncludesCodexLimits = cached.includesCodexLimits
        snapshotIncludesAgyLimits = cached.includesAgyLimits
        readAt = cached.readAt
        pluginVersion = cached.pluginVersion.flatMap(PluginVersion.init)
        isShowingCachedData = true
        syncDerivedState()
    }

    package func refresh(timeZone: String = TimeZone.current.identifier, userInitiated: Bool = false) async {
        let claudeLimits = limits.claude
        let codexLimits = limits.codex
        let agyLimits = limits.agy
        guard !Task.isCancelled else { return }
        let params = RefreshParams(
            timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits, agyLimits: agyLimits)
        if request == nil, freshnessTTL > .zero, refreshFailure == nil,
            let lastFullCompletedAt, lastFullCompletedAt.duration(to: .now) < freshnessTTL,
            lastCompletedParams == params,
            case .available(let report) = snapshotState,
            report.refreshing != true, !report.isLimitsRefreshing, !report.isLimitsOnlyPlaceholder
        {
            return
        }
        if request != nil, activeParams == params {
            let initialCompleted = readsCompleted
            while request != nil && activeParams == params && !Task.isCancelled {
                await waitForNextRead()
            }
            guard !Task.isCancelled else { return }
            if readsCompleted > initialCompleted && snapshotState != .idle && snapshotState != .loading
                && pollingInterval == nil
            {
                return
            }
        }
        let id = beginRefresh(params: params)
        defer { finishRefresh(id) }
        if refreshFailure == nil, let interval = pollingInterval, let lastRead {
            let remaining = interval - lastRead.duration(to: .now)
            if remaining > .zero { await pause(for: remaining) }
        }
        await runInUsageSession(interactive: userInitiated) {
            if let limitsReader = self.limitsReader {
                await self.refreshLimitsFast(
                    id: id, limitsReader: limitsReader, timeZone: timeZone,
                    claudeLimits: claudeLimits, codexLimits: codexLimits, agyLimits: agyLimits,
                    forceRefresh: false)
            }
            var limitsPollTask: Task<Void, Never>?
            if let limitsReader = self.limitsReader, self.needsLimitsSFTPPoll {
                limitsPollTask = Task { [weak self] in
                    await self?.pollLimitsSnapshotOverSFTP(
                        id: id, limitsReader: limitsReader, timeZone: timeZone,
                        claudeLimits: claudeLimits, codexLimits: codexLimits, agyLimits: agyLimits)
                }
            }
            while self.request == id && !Task.isCancelled {
                guard await self.readOnce(
                    id: id, timeZone: timeZone, claudeLimits: claudeLimits,
                    codexLimits: codexLimits, agyLimits: agyLimits, forceRefresh: false),
                    let interval = self.pollingInterval
                else { break }
                if let limitsReader = self.limitsReader, limitsPollTask == nil, self.needsLimitsSFTPPoll {
                    limitsPollTask = Task { [weak self] in
                        await self?.pollLimitsSnapshotOverSFTP(
                            id: id, limitsReader: limitsReader, timeZone: timeZone,
                            claudeLimits: claudeLimits, codexLimits: codexLimits, agyLimits: agyLimits)
                    }
                }
                await self.pause(for: interval)
            }
            if let limitsPollTask {
                limitsPollTask.cancel()
                await limitsPollTask.value
            }
        }
    }

    package func pullToRefresh(timeZone: String = TimeZone.current.identifier) async {
        if limitsReader == nil, request != nil {
            diskCache?.savePlugin(nil, for: hostID)
            await onInvalidatePluginCache?()
            pendingPause?.cancel()
            await waitForNextRead()
            return
        }
        let claudeLimits = limits.claude
        let codexLimits = limits.codex
        let agyLimits = limits.agy
        guard !Task.isCancelled else { return }
        pendingPause?.cancel()
        let params = RefreshParams(
            timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits, agyLimits: agyLimits)
        let id = beginRefresh(params: params)
        defer { finishRefresh(id) }
        diskCache?.savePlugin(nil, for: hostID)
        await onInvalidatePluginCache?()
        guard request == id, !Task.isCancelled else { return }
        await runInUsageSession(interactive: true) {
            if let limitsReader = self.limitsReader {
                await self.refreshLimitsFast(
                    id: id, limitsReader: limitsReader, timeZone: timeZone,
                    claudeLimits: claudeLimits, codexLimits: codexLimits, agyLimits: agyLimits,
                    forceRefresh: true)
            }
            guard await self.readOnce(
                id: id, timeZone: timeZone, claudeLimits: claudeLimits,
                codexLimits: codexLimits, agyLimits: agyLimits, forceRefresh: true)
            else { return }
            if self.pollingInterval != nil { self.refreshGeneration += 1 }
        }
    }

    package func prewarmLimits(timeZone: String = TimeZone.current.identifier) async {
        guard let limitsReader, !isPrewarmingLimits, request == nil, !Task.isCancelled else { return }
        let claudeLimits = limits.claude
        let codexLimits = limits.codex
        let agyLimits = limits.agy
        let params = RefreshParams(
            timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits, agyLimits: agyLimits)
        if let lastLimitsCompletedAt, lastLimitsCompletedAt.duration(to: .now) < Self.prewarmLimitsFreshnessTTL,
            lastLimitsParams == params, hasReadyLimits
        {
            return
        }
        isPrewarmingLimits = true
        defer { isPrewarmingLimits = false }
        if let hydrationTask {
            await hydrationTask.value
        }
        guard request == nil, !Task.isCancelled else { return }
        await runInUsageSession(interactive: false) {
            guard self.request == nil, !Task.isCancelled else { return }
            let choice = AgentUsageLimitsChoice(claude: claudeLimits, codex: codexLimits, agy: agyLimits)
            if let snapshot = try? await limitsReader.readSnapshot(),
                snapshot.runtime == "recorded",
                self.request == nil, !Task.isCancelled
            {
                self.applyLimitsSnapshot(
                    snapshot, timeZone: timeZone, claudeLimits: claudeLimits,
                    codexLimits: codexLimits, agyLimits: agyLimits)
                if snapshot.isFresh() && snapshot.coversEnabledProviders(choice) {
                    self.lastLimitsCompletedAt = .now
                    self.lastLimitsParams = params
                    return
                }
            }
            guard self.request == nil, !Task.isCancelled else { return }
            if let snapshot = try? await limitsReader.readLimitsOnly(
                timeZone, claudeLimits, codexLimits, agyLimits, false),
                snapshot.runtime == "recorded",
                self.request == nil, !Task.isCancelled
            {
                self.applyLimitsSnapshot(
                    snapshot, timeZone: timeZone, claudeLimits: claudeLimits,
                    codexLimits: codexLimits, agyLimits: agyLimits)
                if snapshot.limitsRefreshing != true {
                    self.lastLimitsCompletedAt = .now
                    self.lastLimitsParams = params
                    return
                }
                await self.pollLimitsSnapshotOverSFTP(
                    id: nil, limitsReader: limitsReader, timeZone: timeZone,
                    claudeLimits: claudeLimits, codexLimits: codexLimits, agyLimits: agyLimits)
                if !Task.isCancelled {
                    self.lastLimitsCompletedAt = .now
                    self.lastLimitsParams = params
                }
            }
        }
    }

    private var needsLimitsSFTPPoll: Bool {
        if case .available(let report) = snapshotState {
            return report.limitsRefreshing == true
        }
        return false
    }

    private func runInUsageSession(interactive: Bool, _ body: @MainActor () async -> Void) async {
        if interactive {
            await SSHOperationContext.withInteractive {
                if let limitsReader = self.limitsReader {
                    await limitsReader.withSession(body)
                } else {
                    await body()
                }
            }
        } else if let limitsReader {
            await limitsReader.withSession(body)
        } else {
            await body()
        }
    }

    private func refreshLimitsFast(
        id: UUID,
        limitsReader: LimitsReader,
        timeZone: String,
        claudeLimits: Bool,
        codexLimits: Bool,
        agyLimits: Bool,
        forceRefresh: Bool
    ) async {
        let choice = AgentUsageLimitsChoice(claude: claudeLimits, codex: codexLimits, agy: agyLimits)
        let params = RefreshParams(
            timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits, agyLimits: agyLimits)
        if !forceRefresh,
            let snapshot = try? await limitsReader.readSnapshot(),
            snapshot.runtime == "recorded",
            request == id, !Task.isCancelled
        {
            applyLimitsSnapshot(
                snapshot, timeZone: timeZone, claudeLimits: claudeLimits,
                codexLimits: codexLimits, agyLimits: agyLimits)
            if snapshot.isFresh() && snapshot.coversEnabledProviders(choice) {
                lastLimitsCompletedAt = .now
                lastLimitsParams = params
                return
            }
            if snapshot.limitsRefreshing == true && snapshot.coversEnabledProviders(choice, allowPending: true) {
                return
            }
        }
        guard request == id, !Task.isCancelled else { return }
        if let snapshot = try? await limitsReader.readLimitsOnly(
            timeZone, claudeLimits, codexLimits, agyLimits, forceRefresh),
            snapshot.runtime == "recorded",
            request == id, !Task.isCancelled
        {
            applyLimitsSnapshot(
                snapshot, timeZone: timeZone, claudeLimits: claudeLimits,
                codexLimits: codexLimits, agyLimits: agyLimits)
            if snapshot.limitsRefreshing != true {
                lastLimitsCompletedAt = .now
                lastLimitsParams = params
            }
        }
    }

    private func pollLimitsSnapshotOverSFTP(
        id: UUID?,
        limitsReader: LimitsReader,
        timeZone: String,
        claudeLimits: Bool,
        codexLimits: Bool,
        agyLimits: Bool
    ) async {
        let params = RefreshParams(
            timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits, agyLimits: agyLimits)
        for attempt in 0..<25 {
            guard !Task.isCancelled else { return }
            if let id, request != id { return }
            if id == nil, request != nil { return }
            let delay = Self.limitsPollIntervals[min(attempt, Self.limitsPollIntervals.count - 1)]
            guard (try? await sleep(delay)) != nil, !Task.isCancelled else { return }
            if let id, request != id { return }
            if id == nil, request != nil { return }
            guard let snapshot = try? await limitsReader.readSnapshot(),
                snapshot.runtime == "recorded"
            else { continue }
            if let id, request != id { return }
            if id == nil, request != nil { return }
            applyLimitsSnapshot(
                snapshot, timeZone: timeZone, claudeLimits: claudeLimits,
                codexLimits: codexLimits, agyLimits: agyLimits)
            if snapshot.limitsRefreshing != true {
                lastLimitsCompletedAt = .now
                lastLimitsParams = params
                return
            }
        }
    }

    private func applyLimitsSnapshot(
        _ snapshot: AgentUsageLimitsSnapshot,
        timeZone: String,
        claudeLimits: Bool,
        codexLimits: Bool,
        agyLimits: Bool
    ) {
        let now = Date.now
        let previousReport: AgentUsageReport? = if case .available(let existing) = snapshotState { existing } else { nil }
        let previousIncluded = AgentUsageLimitsChoice(
            claude: snapshotIncludesClaudeLimits,
            codex: snapshotIncludesCodexLimits,
            agy: snapshotIncludesAgyLimits)
        func snapshotIncludes(_ programID: String, enabled: Bool) -> Bool {
            guard enabled,
                let program = snapshot.programs?.first(where: { $0.program == programID })
            else { return false }
            return program.usageLimits.state != "disabled"
        }
        let includesClaude = snapshotIncludes("claude", enabled: claudeLimits)
        let includesCodex = snapshotIncludes("codex", enabled: codexLimits)
        let includesAgy = snapshotIncludes("agy", enabled: agyLimits)
        let currentIncluded = AgentUsageLimitsChoice(
            claude: includesClaude,
            codex: includesCodex,
            agy: includesAgy)
        var merged: AgentUsageReport
        if let previousReport {
            merged = previousReport.merging(limitsSnapshot: snapshot, timeZone: timeZone)
            if snapshot.limitsRefreshing == true {
                merged = merged.preservingLiveLimits(
                    from: previousReport,
                    previousIncluded: previousIncluded,
                    currentIncluded: currentIncluded,
                    now: now)
            } else {
                merged = merged.preservingLiveLimitsNotReadAgain(
                    from: previousReport,
                    previousIncluded: previousIncluded,
                    currentIncluded: currentIncluded,
                    now: now)
            }
        } else {
            merged = AgentUsageReport.fromLimitsSnapshot(snapshot, timeZone: timeZone)
        }
        let changed = previousReport.map { !$0.hasSameVisibleContent(as: merged) } ?? true
        snapshotState = .available(merged)
        snapshotIncludesClaudeLimits = includesClaude
        snapshotIncludesCodexLimits = includesCodex
        snapshotIncludesAgyLimits = includesAgy
        syncDerivedState()
        if !merged.isLimitsOnlyPlaceholder {
            if readAt == nil { readAt = now }
            if changed {
                var cachedReport: AgentUsageReport = if merged.isLimitsRefreshing, let previousReport {
                    merged.preservingReadableLimits(
                        from: previousReport,
                        previousIncluded: previousIncluded,
                        currentIncluded: currentIncluded)
                } else {
                    merged
                }
                if !claudeLimits { cachedReport = cachedReport.hidingClaudeLimits() }
                if !codexLimits { cachedReport = cachedReport.hidingCodexLimits() }
                if !agyLimits { cachedReport = cachedReport.hidingAgyLimits() }
                diskCache?.saveReport(
                    AgentUsageDiskCache.CachedReport(
                        version: AgentUsageDiskCache.currentVersion,
                        report: cachedReport.withoutRefreshing(),
                        readAt: readAt ?? now,
                        pluginVersion: pluginVersion.map(String.init(describing:)),
                        includesClaudeLimits: includesClaude,
                        includesCodexLimits: includesCodex,
                        includesAgyLimits: includesAgy),
                    for: hostID)
                didChange?()
            }
        }
    }

    package func connectionBecameUsable() {
        let failed: Bool
        if case .failed = snapshotState { failed = true } else { failed = refreshFailure != nil }
        guard failed else { return }
        lastRead = nil
        lastFullCompletedAt = nil
        if request != nil {
            pendingPause?.cancel()
        } else {
            refreshGeneration += 1
        }
    }

    package func notePluginChanged() {
        diskCache?.savePlugin(nil, for: hostID)
        lastRead = nil
        lastFullCompletedAt = nil
        lastLimitsCompletedAt = nil
        lastCompletedParams = nil
        lastLimitsParams = nil
        if request != nil {
            pendingPause?.cancel()
        }
        refreshGeneration += 1
    }

    package func invalidate() {
        hydrationTask?.cancel()
        hydrationTask = nil
        onInvalidateCache?()
        diskCache?.removeAll(for: hostID)
        accountChangeWrites = [:]
        endRefresh()
        snapshotState = .idle
        snapshotIncludesClaudeLimits = false
        snapshotIncludesCodexLimits = true
        snapshotIncludesAgyLimits = true
        isShowingCachedData = false
        refreshFailure = nil
        syncDerivedState()
        readAt = nil
        pluginVersion = nil
        lastFullCompletedAt = nil
        lastLimitsCompletedAt = nil
        lastCompletedParams = nil
        lastLimitsParams = nil
        consecutiveFailures = 0
        consecutiveWaits = 0
        consecutiveRefreshingReads = 0
        didChange?()
    }

    package nonisolated static func read(
        over transport: any Transport, timeZone: String, claudeLimits: Bool,
        codexLimits: Bool = true, agyLimits: Bool = true
    ) async throws -> State {
        try await reading(
            over: transport, timeZone: timeZone, claudeLimits: claudeLimits,
            codexLimits: codexLimits, agyLimits: agyLimits
        ).state
    }

    package nonisolated static func reading(
        over transport: any Transport, timeZone: String, claudeLimits: Bool,
        codexLimits: Bool = true, agyLimits: Bool = true,
        forceRefresh: Bool = false,
        cachedPlugin: ResolvedPlugin? = nil,
        onPluginResolved: (@Sendable (ResolvedPlugin?) async -> Void)? = nil
    ) async throws -> Reading {
        let context = AgentUsageActiveCache.context
        let effectiveCachedPlugin = cachedPlugin ?? context.flatMap { $0.cache.loadPlugin(for: $0.hostID) }
        if let effectiveCachedPlugin {
            let effectiveAgyLimits =
                HeelerPluginFeature.antigravityUsage.isSupported(by: effectiveCachedPlugin.version) ? agyLimits : true
            do {
                let report = try await transport.readAgentUsage(
                    timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits,
                    agyLimits: effectiveAgyLimits, forceRefresh: forceRefresh,
                    pluginRoot: effectiveCachedPlugin.pluginRoot)
                if cachedPlugin == nil {
                    await onPluginResolved?(effectiveCachedPlugin)
                }
                if let context, let dir = await transport.cachedUsageRuntimeDirectory() {
                    context.cache.saveRuntimeDirectory(dir, for: context.hostID)
                }
                let state: State = report.runtime == "missing" ? .runtimeMissing : .available(report)
                return Reading(state: state, pluginVersion: effectiveCachedPlugin.version)
            } catch is CancellationError {
                throw CancellationError()
            } catch TransportError.cancelled {
                throw TransportError.cancelled
            } catch {
                await onPluginResolved?(nil)
                if let context { context.cache.savePlugin(nil, for: context.hostID) }
                guard Self.state(for: error) == .failed(pluginFailureMessage) else { throw error }
            }
        }
        let diskPluginEpoch = context.map { $0.cache.pluginEpoch(for: $0.hostID) }
        guard let plugin = try await transport.readHeelerPlugin() else {
            await onPluginResolved?(nil)
            if let context { context.cache.savePlugin(nil, for: context.hostID) }
            return Reading(
                state: .requirement(String(localized: "Usage needs the Heeler plugin 0.7.0 or newer on this Host.")), pluginVersion: nil)
        }
        guard let version = plugin.parsedVersion else {
            await onPluginResolved?(nil)
            if let context { context.cache.savePlugin(nil, for: context.hostID) }
            return Reading(
                state: .requirement(String(localized: "Could not verify the plugin version. Usage needs plugin 0.7.0 or newer.")),
                pluginVersion: nil)
        }
        let state: State
        if !HeelerPluginFeature.usage.isSupported(by: version) {
            await onPluginResolved?(nil)
            if let context { context.cache.savePlugin(nil, for: context.hostID) }
            state = .requirement(HeelerPluginFeature.usage.requirementNote(installed: version))
        } else if !plugin.isEnabled {
            await onPluginResolved?(nil)
            if let context { context.cache.savePlugin(nil, for: context.hostID) }
            state = .requirement(String(localized: "Enable the Heeler plugin on this Host to read Usage."))
        } else if let pluginRoot = plugin.pluginRoot {
            let resolved = ResolvedPlugin(version: version, pluginRoot: pluginRoot)
            await onPluginResolved?(resolved)
            if let context { context.cache.savePlugin(resolved, for: context.hostID, ifEpoch: diskPluginEpoch) }
            let effectiveAgyLimits =
                HeelerPluginFeature.antigravityUsage.isSupported(by: version) ? agyLimits : true
            let report = try await transport.readAgentUsage(
                timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits,
                agyLimits: effectiveAgyLimits, forceRefresh: forceRefresh, pluginRoot: pluginRoot)
            if let context, let dir = await transport.cachedUsageRuntimeDirectory() {
                context.cache.saveRuntimeDirectory(dir, for: context.hostID)
            }
            state = report.runtime == "missing" ? .runtimeMissing : .available(report)
        } else {
            await onPluginResolved?(nil)
            if let context { context.cache.savePlugin(nil, for: context.hostID) }
            state = .requirement(String(localized:
                "Herdr did not report where the Heeler plugin is installed. Update Herdr on this Host to read Usage."))
        }
        return Reading(state: state, pluginVersion: version)
    }

    package nonisolated static func readLimitsSnapshot(
        over transport: any Transport, hostID: Host.ID, cache: AgentUsageDiskCache?
    ) async throws -> AgentUsageLimitsSnapshot? {
        let cachedDir = cache?.loadRuntimeDirectory(for: hostID)
        let snapshot = try await transport.readUsageLimitsSnapshot(cachedRuntimeDirectory: cachedDir)
        if snapshot != nil, let dir = await transport.cachedUsageRuntimeDirectory() {
            cache?.saveRuntimeDirectory(dir, for: hostID)
        }
        return snapshot
    }

    package nonisolated static func readLimitsOnly(
        over transport: any Transport, timeZone: String, claudeLimits: Bool,
        codexLimits: Bool = true, agyLimits: Bool = true, forceRefresh: Bool = false,
        hostID: Host.ID, cache: AgentUsageDiskCache?,
        cachedPlugin: ResolvedPlugin? = nil,
        onPluginResolved: (@Sendable (ResolvedPlugin?) async -> Void)? = nil
    ) async throws -> AgentUsageLimitsSnapshot? {
        let effectiveCachedPlugin = cachedPlugin ?? cache?.loadPlugin(for: hostID)
        if let effectiveCachedPlugin {
            let effectiveAgyLimits =
                HeelerPluginFeature.antigravityUsage.isSupported(by: effectiveCachedPlugin.version) ? agyLimits : true
            do {
                let snapshot = try await transport.readAgentUsageLimits(
                    timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits,
                    agyLimits: effectiveAgyLimits, forceRefresh: forceRefresh,
                    pluginRoot: effectiveCachedPlugin.pluginRoot)
                if let dir = await transport.cachedUsageRuntimeDirectory() {
                    cache?.saveRuntimeDirectory(dir, for: hostID)
                }
                if cachedPlugin == nil {
                    await onPluginResolved?(effectiveCachedPlugin)
                }
                return snapshot
            } catch is CancellationError {
                throw CancellationError()
            } catch TransportError.cancelled {
                throw TransportError.cancelled
            } catch {
                await onPluginResolved?(nil)
                cache?.savePlugin(nil, for: hostID)
                guard Self.state(for: error) == .failed(pluginFailureMessage) else { throw error }
            }
        }
        let diskPluginEpoch = cache?.pluginEpoch(for: hostID)
        guard let plugin = try await transport.readHeelerPlugin(),
            let version = plugin.parsedVersion,
            HeelerPluginFeature.usage.isSupported(by: version),
            plugin.isEnabled,
            let pluginRoot = plugin.pluginRoot
        else {
            await onPluginResolved?(nil)
            cache?.savePlugin(nil, for: hostID)
            return nil
        }
        let resolved = ResolvedPlugin(version: version, pluginRoot: pluginRoot)
        await onPluginResolved?(resolved)
        cache?.savePlugin(resolved, for: hostID, ifEpoch: diskPluginEpoch)
        let effectiveAgyLimits =
            HeelerPluginFeature.antigravityUsage.isSupported(by: version) ? agyLimits : true
        let snapshot = try await transport.readAgentUsageLimits(
            timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits,
            agyLimits: effectiveAgyLimits, forceRefresh: forceRefresh, pluginRoot: pluginRoot)
        if let dir = await transport.cachedUsageRuntimeDirectory() {
            cache?.saveRuntimeDirectory(dir, for: hostID)
        }
        return snapshot
    }

    package nonisolated static func reading(
        overHelper host: any HostHelperHost, session: String, timeZone: String,
        claudeLimits: Bool, codexLimits: Bool = true, agyLimits: Bool = true,
        forceRefresh: Bool = false
    ) async throws -> Reading {
        try await reading(
            overHelper: host, files: HostHelperFiles(host: host, session: session),
            waiting: .waitingForCore, timeZone: timeZone, claudeLimits: claudeLimits,
            codexLimits: codexLimits, agyLimits: agyLimits, forceRefresh: forceRefresh)
    }

    /// A tmux Host's read: its Helper's report for the Host's tmux socket, from
    /// one bounded exec.
    package nonisolated static func reading(
        overHelper host: any HostHelperHost, tmuxSocket: String, tmuxPaths: TmuxPaths? = nil,
        timeZone: String, claudeLimits: Bool, codexLimits: Bool = true, agyLimits: Bool = true,
        forceRefresh: Bool = false
    ) async throws -> Reading {
        try await reading(
            overHelper: host, files: HostHelperFiles(host: host, tmuxSocket: tmuxSocket, tmuxPaths: tmuxPaths),
            waiting: .waitingForTmux, timeZone: timeZone, claudeLimits: claudeLimits,
            codexLimits: codexLimits, agyLimits: agyLimits, forceRefresh: forceRefresh)
    }

    package nonisolated static func reading(
        overHelper host: any HostHelperHost, rexSocket: RexSocket? = nil,
        timeZone: String, claudeLimits: Bool, codexLimits: Bool = true, agyLimits: Bool = true,
        forceRefresh: Bool = false
    ) async throws -> Reading {
        try await reading(
            overHelper: host, files: HostHelperFiles(host: host, rexSocket: rexSocket),
            waiting: .waitingForRex, timeZone: timeZone, claudeLimits: claudeLimits,
            codexLimits: codexLimits, agyLimits: agyLimits, forceRefresh: forceRefresh)
    }

    nonisolated static func readLimitsSnapshot(
        overHelper host: any HostHelperHost, files: HostHelperFiles,
        hostID: Host.ID, cache: AgentUsageDiskCache?
    ) async throws -> AgentUsageLimitsSnapshot? {
        let cachedDir = cache?.loadRuntimeDirectory(for: hostID)
        return try await files.readLimitsSnapshot(cachedRuntimeDirectory: cachedDir)
    }

    nonisolated static func readLimitsOnly(
        overHelper host: any HostHelperHost, files: HostHelperFiles, timeZone: String,
        claudeLimits: Bool, codexLimits: Bool = true, agyLimits: Bool = true,
        forceRefresh: Bool = false, hostID: Host.ID, cache: AgentUsageDiskCache?
    ) async throws -> AgentUsageLimitsSnapshot? {
        guard try await host.hostPlatform() == .posix else { return nil }
        return try await files.readUsageLimits(
            timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits,
            agyLimits: agyLimits, forceRefresh: forceRefresh,
            onRuntimeDirectory: { dir in
                cache?.saveRuntimeDirectory(dir, for: hostID)
            })
    }

    private nonisolated static func reading(
        overHelper host: any HostHelperHost, files: HostHelperFiles, waiting: AgentUsageHostHelperNeed,
        timeZone: String, claudeLimits: Bool, codexLimits: Bool, agyLimits: Bool,
        forceRefresh: Bool
    ) async throws -> Reading {
        guard try await host.hostPlatform() == .posix else {
            return Reading(state: .hostHelper(.notOnWindows), pluginVersion: nil)
        }
        let context = AgentUsageActiveCache.context
        let report: AgentUsageReport
        do {
            report = try await files.readUsage(
                timeZone: timeZone, claudeLimits: claudeLimits,
                codexLimits: codexLimits, agyLimits: agyLimits,
                forceRefresh: forceRefresh,
                onRuntimeDirectory: { dir in
                    if let context { context.cache.saveRuntimeDirectory(dir, for: context.hostID) }
                })
        } catch {
            guard Self.state(for: error) == .failed(pluginFailureMessage) else { throw error }
            return Reading(state: .failed(helperFailureMessage), pluginVersion: nil)
        }
        return Reading(
            state: report.runtime == "missing" ? .hostHelper(waiting) : .available(report),
            pluginVersion: nil)
    }

    /// Link failures ask the user to check the connection. A Host that
    /// answered, but not with a readable report, would answer the same way
    /// over any connection, so its copy does not blame the link.
    package nonisolated static func state(for error: any Error) -> State {
        switch error {
        case let need as AgentUsageHostHelperNeed: .hostHelper(need)
        case AgentUsageError.unsupportedVersion: .updateRequired
        case TransportError.hostFeatureUnavailable: .unsupportedPlatform
        case TransportError.hostFileTimedOut: .failed(timeoutMessage)
        case AgentUsageError.invalidReport, is DecodingError,
            TransportError.malformedResponse, TransportError.apiRejected:
            .failed(pluginFailureMessage)
        default: .failed(connectionFailureMessage)
        }
    }

    package nonisolated static let connectionFailureMessage =
        String(localized: "Could not read Usage. Check the Host connection and try again.")
    package nonisolated static let pluginFailureMessage =
        String(localized: "The Heeler plugin on this Host could not report Usage. Try again, or update the plugin.")
    package nonisolated static let helperFailureMessage =
        String(localized: "The Host Helper on this Host could not report Usage. Try again, or see this Host's details.")
    package nonisolated static let timeoutMessage =
        String(localized: "The Host took too long to report Usage. Try again in a moment.")

    private var pollingInterval: Duration? {
        if snapshotState == .hostHelper(.waitingForCore)
            || snapshotState == .hostHelper(.waitingForTmux)
            || snapshotState == .hostHelper(.waitingForRex)
        {
            let doublings = min(max(consecutiveWaits - 1, 0), 4)
            return min(Self.pollInterval * (1 << doublings), Self.maximumRetryInterval)
        }
        guard case .available(let report) = snapshotState, report.refreshing == true else { return nil }
        guard refreshFailure != nil else {
            guard !pollSchedule.isEmpty else { return Self.pollInterval }
            let index = min(max(consecutiveRefreshingReads - 1, 0), pollSchedule.count - 1)
            return pollSchedule[index]
        }
        let doublings = min(max(consecutiveFailures - 1, 0), 4)
        return min(Self.pollInterval * (1 << doublings), Self.maximumRetryInterval)
    }

    private func beginRefresh(params: RefreshParams? = nil) -> UUID {
        let id = UUID()
        request = id
        activeParams = params
        isLoading = true
        if snapshotState == .idle {
            snapshotState = .loading
            syncDerivedState()
        }
        return id
    }

    private func finishRefresh(_ id: UUID) {
        guard request == id else { return }
        request = nil
        activeParams = nil
        isLoading = false
        resumeReadWaiters()
    }

    private func endRefresh() {
        request = nil
        activeParams = nil
        isLoading = false
        lastRead = nil
        consecutiveRefreshingReads = 0
        pendingPause?.cancel()
        resumeReadWaiters()
    }

    private func readOnce(
        id: UUID, timeZone: String, claudeLimits: Bool, codexLimits: Bool, agyLimits: Bool,
        forceRefresh: Bool = false
    ) async -> Bool {
        readsStarted += 1
        let number = readsStarted
        let reading: Reading
        let cacheContext = diskCache.map { AgentUsageActiveCache.Context(hostID: hostID, cache: $0) }
        do {
            reading = try await AgentUsageActiveCache.$context.withValue(cacheContext) {
                if let limitsReader {
                    return try await limitsReader.readFull(
                        timeZone, claudeLimits, codexLimits, agyLimits, forceRefresh)
                }
                return try await read(timeZone, claudeLimits, codexLimits, agyLimits)
            }
        } catch {
            reading = Reading(state: Self.state(for: error), pluginVersion: nil)
        }
        let next = reading.state
        guard request == id else { return false }
        guard !Task.isCancelled else {
            if snapshotState == .loading {
                snapshotState = .idle
                syncDerivedState()
            }
            return false
        }
        readsCompleted += 1
        lastRead = .now
        var shouldNotifyChange = true
        if case .failed(let message) = next, case .available = snapshotState {
            refreshFailure = message
            consecutiveFailures += 1
            syncDerivedState()
        } else {
            let now = Date.now
            let previousReport: AgentUsageReport? = if case .available(let existing) = snapshotState { existing } else { nil }
            let previousIncluded = AgentUsageLimitsChoice(
                claude: snapshotIncludesClaudeLimits,
                codex: snapshotIncludesCodexLimits,
                agy: snapshotIncludesAgyLimits)
            let currentIncluded = AgentUsageLimitsChoice(
                claude: claudeLimits,
                codex: codexLimits,
                agy: agyLimits)
            let resolvedNext: State
            if case .available(let report) = next, let previousReport {
                resolvedNext = .available(
                    report.refreshing == true
                        ? report.preservingLiveLimits(
                            from: previousReport,
                            previousIncluded: previousIncluded,
                            currentIncluded: currentIncluded,
                            now: now)
                        : report.preservingLiveLimitsNotReadAgain(
                            from: previousReport,
                            previousIncluded: previousIncluded,
                            currentIncluded: currentIncluded,
                            now: now))
            } else {
                resolvedNext = next
            }
            snapshotState = resolvedNext
            snapshotIncludesClaudeLimits = claudeLimits
            snapshotIncludesCodexLimits = codexLimits
            snapshotIncludesAgyLimits = agyLimits
            isShowingCachedData = false
            pluginVersion = reading.pluginVersion
            refreshFailure = nil
            readAt = now
            syncDerivedState()
            consecutiveFailures = 0
            consecutiveWaits =
                (resolvedNext == .hostHelper(.waitingForCore)
                    || resolvedNext == .hostHelper(.waitingForTmux)
                    || resolvedNext == .hostHelper(.waitingForRex))
                ? consecutiveWaits + 1 : 0
            if case .available(let report) = resolvedNext {
                consecutiveRefreshingReads = report.refreshing == true ? consecutiveRefreshingReads + 1 : 0
                let params = RefreshParams(
                    timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits, agyLimits: agyLimits)
                if report.refreshing != true {
                    lastFullCompletedAt = .now
                    lastCompletedParams = params
                }
                if !report.isLimitsRefreshing {
                    lastLimitsCompletedAt = .now
                    lastLimitsParams = params
                }
                let contentChanged = previousReport.map { !$0.hasSameVisibleContent(as: report) } ?? true
                if !report.isAwaitingInitialScan && !report.isLimitsOnlyPlaceholder {
                    let cachedReport: AgentUsageReport = if report.refreshing == true, let previousReport {
                        report.preservingReadableLimits(
                            from: previousReport,
                            previousIncluded: previousIncluded,
                            currentIncluded: currentIncluded)
                    } else {
                        report
                    }
                    let shouldSave = report.refreshing != true
                        || previousReport == nil
                        || previousReport?.isLimitsOnlyPlaceholder == true
                        || contentChanged
                    if shouldSave {
                        diskCache?.saveReport(
                            AgentUsageDiskCache.CachedReport(
                                version: AgentUsageDiskCache.currentVersion,
                                report: cachedReport.withoutRefreshing(),
                                readAt: now,
                                pluginVersion: reading.pluginVersion.map(String.init(describing:)),
                                includesClaudeLimits: claudeLimits,
                                includesCodexLimits: codexLimits,
                                includesAgyLimits: agyLimits),
                            for: hostID)
                    }
                }
                if report.refreshing == true && !contentChanged && previousReport != nil {
                    shouldNotifyChange = false
                }
            } else {
                consecutiveRefreshingReads = 0
                switch resolvedNext {
                case .requirement, .unsupportedPlatform, .hostHelper, .runtimeMissing, .updateRequired:
                    diskCache?.removeReport(for: hostID)
                case .idle, .loading, .available, .failed:
                    break
                }
            }
        }
        for (change, readsBefore) in accountChangeWrites where readsBefore < number {
            accountChangeWrites[change] = nil
        }
        resumeReadWaiters()
        if shouldNotifyChange {
            didChange?()
        }
        return true
    }

    /// Sleeps for `delay` unless a pull, a reconnect, or cancellation ends
    /// the pause first.
    private func pause(for delay: Duration) async {
        let sleep = self.sleep
        let pause = Task { try await sleep(delay) }
        pendingPause = pause
        await withTaskCancellationHandler {
            _ = await pause.result
        } onCancel: {
            pause.cancel()
        }
        if pendingPause == pause { pendingPause = nil }
    }

    private func waitForNextRead() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                } else {
                    readWaiters[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor in self.readWaiters.removeValue(forKey: id)?.resume() }
        }
    }

    private func resumeReadWaiters() {
        let waiters = readWaiters.values
        readWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
}

// MARK: Claude Code Accounts

extension AgentUsageStore {
    /// Whether the Host's plugin reports Claude Code Accounts and reads the
    /// Account file: from the last read's plugin version, or, when the read
    /// did not say, from the shown report carrying Accounts.
    package var supportsClaudeAccounts: Bool {
        if let pluginVersion { return HeelerPluginFeature.claudeAccounts.isSupported(by: pluginVersion) }
        guard case .available(let report) = snapshotState else { return false }
        return report.claudeProgram?.accounts != nil
    }

    /// The Accounts entry's note when the Host's plugin is too old for them;
    /// nil when it is new enough or its version is unknown.
    package var claudeAccountsRequirement: String? {
        guard let pluginVersion, !HeelerPluginFeature.claudeAccounts.isSupported(by: pluginVersion)
        else { return nil }
        return HeelerPluginFeature.claudeAccounts.requirementNote(installed: pluginVersion)
    }

    /// The Account file changed on the Host: reads Usage again and returns
    /// once a read started after the change lands, so a row can keep its
    /// spinner until Usage shows it. A newer read may replace the one this
    /// starts; dropping it (turning Claude Code limits on or off) reads
    /// again. Turning Usage off ends the wait.
    package func showAccountFileChange() async {
        let change = UUID()
        accountChangeWrites[change] = readsStarted
        await readAfterAccountChange()
        while accountChangeWrites[change] != nil, !Task.isCancelled {
            if request == nil {
                await readAfterAccountChange()
            } else {
                await waitForNextRead()
            }
        }
        accountChangeWrites[change] = nil
    }

    /// One read right after the Account file changed. A read already in
    /// flight may predate the change, so this one supersedes it, and a
    /// refreshing answer restarts the visible surfaces' polling.
    private func readAfterAccountChange(timeZone: String = TimeZone.current.identifier) async {
        let claudeLimits = limits.claude
        let codexLimits = limits.codex
        let agyLimits = limits.agy
        pendingPause?.cancel()
        lastFullCompletedAt = nil
        lastLimitsCompletedAt = nil
        let id = beginRefresh()
        defer { finishRefresh(id) }
        await runInUsageSession(interactive: true) {
            guard await self.readOnce(
                id: id, timeZone: timeZone, claudeLimits: claudeLimits,
                codexLimits: codexLimits, agyLimits: agyLimits, forceRefresh: true)
            else { return }
            if self.pollingInterval != nil { self.refreshGeneration += 1 }
        }
    }
}

package enum AgentUsageActiveCache {
    package struct Context: Sendable {
        package let hostID: Host.ID
        package let cache: AgentUsageDiskCache

        package init(hostID: Host.ID, cache: AgentUsageDiskCache) {
            self.hostID = hostID
            self.cache = cache
        }
    }

    @TaskLocal package static var context: Context?
}

package final class AgentUsageDiskCache: Sendable {
    package static let currentVersion = 1
    private static let maxReportAge: TimeInterval = 7 * 86_400
    private static let maxPluginAge: TimeInterval = 86_400
    private static let maxRuntimeAge: TimeInterval = 7 * 86_400

    package struct CachedReport: Codable, Sendable {
        package let version: Int
        package let report: AgentUsageReport
        package let readAt: Date
        package let pluginVersion: String?
        package let includesClaudeLimits: Bool
        package let includesCodexLimits: Bool
        package let includesAgyLimits: Bool

        package init(
            version: Int,
            report: AgentUsageReport,
            readAt: Date,
            pluginVersion: String?,
            includesClaudeLimits: Bool,
            includesCodexLimits: Bool,
            includesAgyLimits: Bool
        ) {
            self.version = version
            self.report = report
            self.readAt = readAt
            self.pluginVersion = pluginVersion
            self.includesClaudeLimits = includesClaudeLimits
            self.includesCodexLimits = includesCodexLimits
            self.includesAgyLimits = includesAgyLimits
        }
    }

    package struct CachedPlugin: Codable, Sendable {
        package let version: String
        package let pluginRoot: String
        package let resolvedAt: Date

        package init(
            version: String,
            pluginRoot: String,
            resolvedAt: Date
        ) {
            self.version = version
            self.pluginRoot = pluginRoot
            self.resolvedAt = resolvedAt
        }
    }

    struct CachedRuntimeDirectory: Codable, Sendable {
        let runtimeDirectory: String
        let resolvedAt: Date
    }

    private struct State: Sendable {
        var reports: [Host.ID: CachedReport] = [:]
        var plugins: [Host.ID: CachedPlugin] = [:]
        var runtimes: [Host.ID: CachedRuntimeDirectory] = [:]
        var loadedReports: Set<Host.ID> = []
        var loadedPlugins: Set<Host.ID> = []
        var loadedRuntimes: Set<Host.ID> = []
        var pluginEpochs: [Host.ID: UInt64] = [:]
        var sequence: UInt64 = 0
    }

    private actor Writer {
        enum Operation: Sendable {
            case writeReport(CachedReport)
            case writePlugin(CachedPlugin)
            case writeRuntime(CachedRuntimeDirectory)
            case remove
        }

        private var appliedSequence: [URL: UInt64] = [:]

        func apply(_ operation: Operation, at url: URL, sequence: UInt64) {
            guard sequence > (appliedSequence[url] ?? 0) else { return }
            appliedSequence[url] = sequence
            switch operation {
            case .writeReport(let entry):
                write(entry, to: url)
            case .writePlugin(let entry):
                write(entry, to: url)
            case .writeRuntime(let entry):
                write(entry, to: url)
            case .remove:
                try? FileManager.default.removeItem(at: url)
            }
        }

        private func write<T: Encodable>(_ value: T, to url: URL) {
            guard let data = try? JSONEncoder().encode(value) else { return }
            let parent = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            do {
                try data.write(to: url, options: [.atomic])
                var target = url
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? target.setResourceValues(values)
            } catch {}
        }
    }

    private static let shared = AgentUsageDiskCache()

    package static var defaultIfEnabled: AgentUsageDiskCache? {
        let env = ProcessInfo.processInfo.environment
        if NSClassFromString("XCTestCase") != nil
            || env["XCTestConfigurationFilePath"] != nil
            || env["XCTestBundlePath"] != nil
            || ProcessInfo.processInfo.arguments.contains("--demo-screenshots")
        {
            return nil
        }
        return shared
    }

    var isSharedCache: Bool {
        self === Self.shared
    }

    private let directory: URL?
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let writer = Writer()

    package init(directory: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("HeelerUsageCache", isDirectory: true))
    {
        self.directory = directory
    }

    package func prehydrate(hostIDs: [Host.ID]) {
        guard !hostIDs.isEmpty else { return }
        Task.detached(priority: .userInitiated) { [self] in
            for hostID in hostIDs {
                _ = self.loadReport(for: hostID)
                _ = self.loadPlugin(for: hostID)
                _ = self.loadRuntimeDirectory(for: hostID)
            }
        }
    }

    package func cachedReportIfLoaded(for hostID: Host.ID) -> CachedReport? {
        let entry: CachedReport? = state.withLock { state in
            guard state.loadedReports.contains(hostID) else { return nil }
            return state.reports[hostID]
        }
        guard let entry,
            entry.version == Self.currentVersion,
            Date.now.timeIntervalSince(entry.readAt) <= Self.maxReportAge
        else { return nil }
        return entry
    }

    package func loadReportAsync(for hostID: Host.ID) async -> CachedReport? {
        let loaded = state.withLock { $0.loadedReports.contains(hostID) }
        if loaded {
            return cachedReportIfLoaded(for: hostID)
        }
        return await Task.detached(priority: .userInitiated) { [self] in
            self.loadReport(for: hostID)
        }.value
    }

    package func loadReport(for hostID: Host.ID) -> CachedReport? {
        let memory: (loaded: Bool, entry: CachedReport?) = state.withLock { state in
            (state.loadedReports.contains(hostID), state.reports[hostID])
        }
        let candidate: CachedReport?
        if memory.loaded {
            candidate = memory.entry
        } else {
            let decoded: CachedReport? = reportURL(for: hostID).flatMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? JSONDecoder().decode(CachedReport.self, from: data)
            }
            state.withLock { state in
                if !state.loadedReports.contains(hostID) {
                    state.loadedReports.insert(hostID)
                    state.reports[hostID] = decoded
                }
            }
            candidate = state.withLock { $0.reports[hostID] }
        }
        guard let entry = candidate,
            entry.version == Self.currentVersion,
            Date.now.timeIntervalSince(entry.readAt) <= Self.maxReportAge
        else { return nil }
        return entry
    }

    package func saveReport(_ entry: CachedReport, for hostID: Host.ID) {
        let sequence: UInt64 = state.withLock { state in
            state.loadedReports.insert(hostID)
            state.reports[hostID] = entry
            state.sequence &+= 1
            return state.sequence
        }
        guard let url = reportURL(for: hostID) else { return }
        let writer = self.writer
        Task.detached(priority: .utility) {
            await writer.apply(.writeReport(entry), at: url, sequence: sequence)
        }
    }

    package func removeReport(for hostID: Host.ID) {
        let sequence: UInt64 = state.withLock { state in
            state.loadedReports.insert(hostID)
            state.reports.removeValue(forKey: hostID)
            state.sequence &+= 1
            return state.sequence
        }
        guard let url = reportURL(for: hostID) else { return }
        let writer = self.writer
        Task.detached(priority: .utility) {
            await writer.apply(.remove, at: url, sequence: sequence)
        }
    }

    package func loadPlugin(for hostID: Host.ID) -> AgentUsageStore.ResolvedPlugin? {
        let memory: (loaded: Bool, entry: CachedPlugin?) = state.withLock { state in
            (state.loadedPlugins.contains(hostID), state.plugins[hostID])
        }
        let candidate: CachedPlugin?
        if memory.loaded {
            candidate = memory.entry
        } else {
            let decoded: CachedPlugin? = pluginURL(for: hostID).flatMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? JSONDecoder().decode(CachedPlugin.self, from: data)
            }
            state.withLock { state in
                if !state.loadedPlugins.contains(hostID) {
                    state.loadedPlugins.insert(hostID)
                    state.plugins[hostID] = decoded
                }
            }
            candidate = state.withLock { $0.plugins[hostID] }
        }
        guard let entry = candidate,
            Date.now.timeIntervalSince(entry.resolvedAt) <= Self.maxPluginAge,
            let version = PluginVersion(entry.version)
        else { return nil }
        return AgentUsageStore.ResolvedPlugin(version: version, pluginRoot: entry.pluginRoot)
    }

    package func pluginEpoch(for hostID: Host.ID) -> UInt64 {
        state.withLock { $0.pluginEpochs[hostID, default: 0] }
    }

    package func savePlugin(
        _ plugin: AgentUsageStore.ResolvedPlugin?,
        for hostID: Host.ID,
        ifEpoch expectedEpoch: UInt64? = nil
    ) {
        let entry = plugin.map {
            CachedPlugin(version: String(describing: $0.version), pluginRoot: $0.pluginRoot, resolvedAt: .now)
        }
        let sequence: UInt64? = state.withLock { state in
            if entry != nil, let expectedEpoch, state.pluginEpochs[hostID, default: 0] != expectedEpoch {
                return nil
            }
            state.loadedPlugins.insert(hostID)
            state.plugins[hostID] = entry
            if entry == nil {
                state.pluginEpochs[hostID, default: 0] &+= 1
            }
            state.sequence &+= 1
            return state.sequence
        }
        guard let sequence, let url = pluginURL(for: hostID) else { return }
        let writer = self.writer
        let operation: Writer.Operation = entry.map { .writePlugin($0) } ?? .remove
        Task.detached(priority: .utility) {
            await writer.apply(operation, at: url, sequence: sequence)
        }
    }

    package func removePluginNow(for hostID: Host.ID) async {
        let sequence: UInt64 = state.withLock { state in
            state.loadedPlugins.insert(hostID)
            state.plugins[hostID] = nil
            state.pluginEpochs[hostID, default: 0] &+= 1
            state.sequence &+= 1
            return state.sequence
        }
        guard let url = pluginURL(for: hostID) else { return }
        await writer.apply(.remove, at: url, sequence: sequence)
    }

    @discardableResult
    package func reconcilePluginNow(_ status: HeelerPluginStatus, for hostID: Host.ID) async -> Bool {
        switch status {
        case .checking, .unavailable:
            return false
        case .notInstalled, .unsupportedPlatform, .unsupportedServerKind:
            let hadCached = loadPlugin(for: hostID) != nil
            await removePluginNow(for: hostID)
            return hadCached
        case .installed(let installation):
            let reported = AgentUsageStore.ResolvedPlugin(installation)
            guard let cached = loadPlugin(for: hostID), cached != reported else { return false }
            await removePluginNow(for: hostID)
            return true
        }
    }

    package func loadRuntimeDirectory(for hostID: Host.ID) -> String? {
        let memory: (loaded: Bool, entry: CachedRuntimeDirectory?) = state.withLock { state in
            (state.loadedRuntimes.contains(hostID), state.runtimes[hostID])
        }
        let candidate: CachedRuntimeDirectory?
        if memory.loaded {
            candidate = memory.entry
        } else {
            let decoded: CachedRuntimeDirectory? = runtimeURL(for: hostID).flatMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? JSONDecoder().decode(CachedRuntimeDirectory.self, from: data)
            }
            state.withLock { state in
                if !state.loadedRuntimes.contains(hostID) {
                    state.loadedRuntimes.insert(hostID)
                    state.runtimes[hostID] = decoded
                }
            }
            candidate = state.withLock { $0.runtimes[hostID] }
        }
        guard let entry = candidate,
            Date.now.timeIntervalSince(entry.resolvedAt) <= Self.maxRuntimeAge,
            RemoteShellPath.isQuotableAbsolute(entry.runtimeDirectory)
        else { return nil }
        return entry.runtimeDirectory
    }

    package func saveRuntimeDirectory(_ directory: String?, for hostID: Host.ID) {
        let normalized = directory.flatMap { RemoteShellPath.isQuotableAbsolute($0) ? $0 : nil }
        let existing: String? = state.withLock { state in
            state.loadedRuntimes.contains(hostID) ? state.runtimes[hostID]?.runtimeDirectory : nil
        }
        if existing == normalized, normalized != nil {
            return
        }
        let entry = normalized.map { CachedRuntimeDirectory(runtimeDirectory: $0, resolvedAt: .now) }
        let sequence: UInt64 = state.withLock { state in
            state.loadedRuntimes.insert(hostID)
            state.runtimes[hostID] = entry
            state.sequence &+= 1
            return state.sequence
        }
        guard let url = runtimeURL(for: hostID) else { return }
        let writer = self.writer
        let operation: Writer.Operation = entry.map { .writeRuntime($0) } ?? .remove
        Task.detached(priority: .utility) {
            await writer.apply(operation, at: url, sequence: sequence)
        }
    }

    package func removeAll(for hostID: Host.ID) {
        removeReport(for: hostID)
        savePlugin(nil, for: hostID)
        saveRuntimeDirectory(nil, for: hostID)
    }

    private func reportURL(for hostID: Host.ID) -> URL? {
        directory?.appendingPathComponent("report-\(hostID.uuidString).json")
    }

    private func pluginURL(for hostID: Host.ID) -> URL? {
        directory?.appendingPathComponent("plugin-\(hostID.uuidString).json")
    }

    private func runtimeURL(for hostID: Host.ID) -> URL? {
        directory?.appendingPathComponent("runtime-\(hostID.uuidString).json")
    }
}
