import Foundation
import Observation
import os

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

    package struct ResolvedPlugin: Sendable {
        package let version: PluginVersion
        package let pluginRoot: String

        package init(
            version: PluginVersion,
            pluginRoot: String
        ) {
            self.version = version
            self.pluginRoot = pluginRoot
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
    package nonisolated static let maximumRetryInterval: Duration = .seconds(30)

    private var snapshotState: State = .idle
    private var snapshotIncludesClaudeLimits = false
    private var snapshotIncludesCodexLimits = true
    private var snapshotIncludesAgyLimits = true
    package var state: State {
        guard case .available(var report) = snapshotState else { return snapshotState }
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
        return .available(report)
    }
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
            endRefresh()
            didChange?()
        }
    }

    package var refreshKey: RefreshKey {
        RefreshKey(limits: limits, generation: refreshGeneration)
    }

    package var hasReport: Bool {
        if case .available = snapshotState { true } else { false }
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
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let pollSchedule: [Duration]
    @ObservationIgnored private let diskCache: AgentUsageDiskCache?
    @ObservationIgnored private var request: UUID?
    @ObservationIgnored private var activeParams: RefreshParams?
    @ObservationIgnored private var lastRead: ContinuousClock.Instant?
    @ObservationIgnored private var consecutiveFailures = 0
    @ObservationIgnored private var consecutiveWaits = 0
    @ObservationIgnored private var consecutiveRefreshingReads = 0
    @ObservationIgnored private var pendingPause: Task<Void, any Error>?
    @ObservationIgnored private var readWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored private var readsStarted = 0
    @ObservationIgnored private var readsCompleted = 0
    @ObservationIgnored private var accountChangeWrites: [UUID: Int] = [:]
    @ObservationIgnored package var onInvalidateCache: (@MainActor () -> Void)?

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

    package init(hostID: Host.ID, reader: Reader, limits: AgentUsageLimitsChoice = AgentUsageLimitsChoice(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        pollSchedule: [Duration] = AgentUsageStore.adaptivePollIntervals,
        diskCache: AgentUsageDiskCache? = AgentUsageDiskCache.defaultIfEnabled) {
        self.hostID = hostID
        read = reader.read
        self.sleep = sleep
        self.pollSchedule = pollSchedule
        self.diskCache = diskCache
        self.limits = limits
        if let cached = diskCache?.loadReport(for: hostID) {
            snapshotState = .available(cached.report.withoutRefreshing())
            snapshotIncludesClaudeLimits = cached.includesClaudeLimits
            snapshotIncludesCodexLimits = cached.includesCodexLimits
            snapshotIncludesAgyLimits = cached.includesAgyLimits
            readAt = cached.readAt
            pluginVersion = cached.pluginVersion.flatMap(PluginVersion.init)
            isShowingCachedData = true
        }
    }

    package func refresh(timeZone: String = TimeZone.current.identifier) async {
        let claudeLimits = limits.claude
        let codexLimits = limits.codex
        let agyLimits = limits.agy
        guard !Task.isCancelled else { return }
        let params = RefreshParams(
            timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits, agyLimits: agyLimits)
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
        while request == id && !Task.isCancelled {
            guard await readOnce(
                id: id, timeZone: timeZone, claudeLimits: claudeLimits,
                codexLimits: codexLimits, agyLimits: agyLimits),
                let interval = pollingInterval
            else { return }
            await pause(for: interval)
        }
    }

    package func pullToRefresh(timeZone: String = TimeZone.current.identifier) async {
        if request != nil {
            pendingPause?.cancel()
            await waitForNextRead()
            return
        }
        let claudeLimits = limits.claude
        let codexLimits = limits.codex
        let agyLimits = limits.agy
        guard !Task.isCancelled else { return }
        let params = RefreshParams(
            timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits, agyLimits: agyLimits)
        let id = beginRefresh(params: params)
        defer { finishRefresh(id) }
        guard await readOnce(
            id: id, timeZone: timeZone, claudeLimits: claudeLimits,
            codexLimits: codexLimits, agyLimits: agyLimits)
        else { return }
        if pollingInterval != nil { refreshGeneration += 1 }
    }

    package func connectionBecameUsable() {
        onInvalidateCache?()
        diskCache?.savePlugin(nil, for: hostID)
        let failed: Bool
        if case .failed = snapshotState { failed = true } else { failed = refreshFailure != nil }
        guard failed else { return }
        lastRead = nil
        if request != nil {
            pendingPause?.cancel()
        } else {
            refreshGeneration += 1
        }
    }

    package func invalidate() {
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
        readAt = nil
        pluginVersion = nil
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
                    agyLimits: effectiveAgyLimits, pluginRoot: effectiveCachedPlugin.pluginRoot)
                if cachedPlugin == nil {
                    await onPluginResolved?(effectiveCachedPlugin)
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
            if let context { context.cache.savePlugin(resolved, for: context.hostID) }
            let effectiveAgyLimits =
                HeelerPluginFeature.antigravityUsage.isSupported(by: version) ? agyLimits : true
            let report = try await transport.readAgentUsage(
                timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits,
                agyLimits: effectiveAgyLimits, pluginRoot: pluginRoot)
            state = report.runtime == "missing" ? .runtimeMissing : .available(report)
        } else {
            await onPluginResolved?(nil)
            if let context { context.cache.savePlugin(nil, for: context.hostID) }
            state = .requirement(String(localized:
                "Herdr did not report where the Heeler plugin is installed. Update Herdr on this Host to read Usage."))
        }
        return Reading(state: state, pluginVersion: version)
    }

    /// A herdr-core Host's read: its Helper's report for the Host's session, from
    /// one bounded exec. A native Windows Host has no Helper and runs nothing.
    package nonisolated static func reading(
        overHelper host: any HostHelperHost, session: String, timeZone: String,
        claudeLimits: Bool, codexLimits: Bool = true, agyLimits: Bool = true
    ) async throws -> Reading {
        try await reading(
            overHelper: host, files: HostHelperFiles(host: host, session: session),
            waiting: .waitingForCore, timeZone: timeZone, claudeLimits: claudeLimits,
            codexLimits: codexLimits, agyLimits: agyLimits)
    }

    /// A tmux Host's read: its Helper's report for the Host's tmux socket, from
    /// one bounded exec.
    package nonisolated static func reading(
        overHelper host: any HostHelperHost, tmuxSocket: String, tmuxPaths: TmuxPaths? = nil,
        timeZone: String, claudeLimits: Bool, codexLimits: Bool = true, agyLimits: Bool = true
    ) async throws -> Reading {
        try await reading(
            overHelper: host, files: HostHelperFiles(host: host, tmuxSocket: tmuxSocket, tmuxPaths: tmuxPaths),
            waiting: .waitingForTmux, timeZone: timeZone, claudeLimits: claudeLimits,
            codexLimits: codexLimits, agyLimits: agyLimits)
    }

    package nonisolated static func reading(
        overHelper host: any HostHelperHost, rexSocket: RexSocket? = nil,
        timeZone: String, claudeLimits: Bool, codexLimits: Bool = true, agyLimits: Bool = true
    ) async throws -> Reading {
        try await reading(
            overHelper: host, files: HostHelperFiles(host: host, rexSocket: rexSocket),
            waiting: .waitingForRex, timeZone: timeZone, claudeLimits: claudeLimits,
            codexLimits: codexLimits, agyLimits: agyLimits)
    }

    private nonisolated static func reading(
        overHelper host: any HostHelperHost, files: HostHelperFiles, waiting: AgentUsageHostHelperNeed,
        timeZone: String, claudeLimits: Bool, codexLimits: Bool, agyLimits: Bool
    ) async throws -> Reading {
        guard try await host.hostPlatform() == .posix else {
            return Reading(state: .hostHelper(.notOnWindows), pluginVersion: nil)
        }
        let report: AgentUsageReport
        do {
            report = try await files.readUsage(
                timeZone: timeZone, claudeLimits: claudeLimits,
                codexLimits: codexLimits, agyLimits: agyLimits)
        } catch {
            // A Host reading over the Helper has no plugin to blame or update.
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
        if snapshotState == .idle { snapshotState = .loading }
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
        id: UUID, timeZone: String, claudeLimits: Bool, codexLimits: Bool, agyLimits: Bool
    ) async -> Bool {
        readsStarted += 1
        let number = readsStarted
        let reading: Reading
        let cacheContext = diskCache.map { AgentUsageActiveCache.Context(hostID: hostID, cache: $0) }
        do {
            reading = try await AgentUsageActiveCache.$context.withValue(cacheContext) {
                try await read(timeZone, claudeLimits, codexLimits, agyLimits)
            }
        } catch {
            reading = Reading(state: Self.state(for: error), pluginVersion: nil)
        }
        let next = reading.state
        guard request == id else { return false }
        guard !Task.isCancelled else {
            if snapshotState == .loading { snapshotState = .idle }
            return false
        }
        readsCompleted += 1
        lastRead = .now
        if case .failed(let message) = next, case .available = snapshotState {
            refreshFailure = message
            consecutiveFailures += 1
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
            if case .available(let report) = next, report.refreshing == true, let previousReport {
                resolvedNext = .available(report.preservingLiveLimits(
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
            consecutiveFailures = 0
            consecutiveWaits =
                (resolvedNext == .hostHelper(.waitingForCore)
                    || resolvedNext == .hostHelper(.waitingForTmux)
                    || resolvedNext == .hostHelper(.waitingForRex))
                ? consecutiveWaits + 1 : 0
            if case .available(let report) = resolvedNext {
                consecutiveRefreshingReads = report.refreshing == true ? consecutiveRefreshingReads + 1 : 0
                if !report.isAwaitingInitialScan {
                    let cachedReport: AgentUsageReport = if report.refreshing == true, let previousReport {
                        report.preservingReadableLimits(
                            from: previousReport,
                            previousIncluded: previousIncluded,
                            currentIncluded: currentIncluded)
                    } else {
                        report
                    }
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
        didChange?()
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
        let id = beginRefresh()
        defer { finishRefresh(id) }
        guard await readOnce(
            id: id, timeZone: timeZone, claudeLimits: claudeLimits,
            codexLimits: codexLimits, agyLimits: agyLimits)
        else { return }
        if pollingInterval != nil { refreshGeneration += 1 }
    }
}

private enum AgentUsageActiveCache {
    struct Context: Sendable {
        let hostID: Host.ID
        let cache: AgentUsageDiskCache
    }

    @TaskLocal static var context: Context?
}

package final class AgentUsageDiskCache: Sendable {
    package static let currentVersion = 1
    private static let maxReportAge: TimeInterval = 7 * 86_400
    private static let maxPluginAge: TimeInterval = 86_400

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

    private struct State: Sendable {
        var reports: [Host.ID: CachedReport] = [:]
        var plugins: [Host.ID: CachedPlugin] = [:]
        var loadedReports: Set<Host.ID> = []
        var loadedPlugins: Set<Host.ID> = []
        var sequence: UInt64 = 0
    }

    private actor Writer {
        enum Operation: Sendable {
            case writeReport(CachedReport)
            case writePlugin(CachedPlugin)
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

    private let directory: URL?
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let writer = Writer()

    package init(directory: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("HeelerUsageCache", isDirectory: true))
    {
        self.directory = directory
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
                state.loadedReports.insert(hostID)
                if state.reports[hostID] == nil {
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
                state.loadedPlugins.insert(hostID)
                if state.plugins[hostID] == nil {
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

    package func savePlugin(_ plugin: AgentUsageStore.ResolvedPlugin?, for hostID: Host.ID) {
        let entry = plugin.map {
            CachedPlugin(version: String(describing: $0.version), pluginRoot: $0.pluginRoot, resolvedAt: .now)
        }
        let sequence: UInt64 = state.withLock { state in
            state.loadedPlugins.insert(hostID)
            state.plugins[hostID] = entry
            state.sequence &+= 1
            return state.sequence
        }
        guard let url = pluginURL(for: hostID) else { return }
        let writer = self.writer
        let operation: Writer.Operation = entry.map { .writePlugin($0) } ?? .remove
        Task.detached(priority: .utility) {
            await writer.apply(operation, at: url, sequence: sequence)
        }
    }

    package func removeAll(for hostID: Host.ID) {
        removeReport(for: hostID)
        savePlugin(nil, for: hostID)
    }

    private func reportURL(for hostID: Host.ID) -> URL? {
        directory?.appendingPathComponent("report-\(hostID.uuidString).json")
    }

    private func pluginURL(for hostID: Host.ID) -> URL? {
        directory?.appendingPathComponent("plugin-\(hostID.uuidString).json")
    }
}
