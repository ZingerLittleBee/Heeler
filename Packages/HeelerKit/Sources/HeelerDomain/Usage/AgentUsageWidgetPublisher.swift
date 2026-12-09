import Foundation
import HeelerExtensionCore
import HeelerCore
#if canImport(WidgetKit) && os(iOS)
import WidgetKit
#endif

/// One Host as the app last read it, for the widgets' snapshot.
package struct AgentUsageWidgetReading: Equatable {
    package let id: Host.ID
    package let name: String
    package let state: AgentUsageStore.State
    package let readAt: Date?
    package let isConnected: Bool
    /// A core Host's read dials its own connection, so a launch that has not read
    /// it yet has nothing new to say, and what it last answered still stands.
    package var keepsLastAnswerUntilRead = false
    package var keepsLastReadings = false

    package init(
        id: Host.ID,
        name: String,
        state: AgentUsageStore.State,
        readAt: Date?,
        isConnected: Bool,
        keepsLastAnswerUntilRead: Bool = false,
        keepsLastReadings: Bool = false
    ) {
        self.id = id
        self.name = name
        self.state = state
        self.readAt = readAt
        self.isConnected = isConnected
        self.keepsLastAnswerUntilRead = keepsLastAnswerUntilRead
        self.keepsLastReadings = keepsLastReadings
    }
}

/// Keeps the widgets' snapshot in step with the app's Usage readings and
/// asks WidgetKit to redraw when it changes.
@MainActor
package final class AgentUsageWidgetPublisher {
    package nonisolated static let staleInterval: TimeInterval = 15 * 60

    private enum PendingPublish {
        case all([AgentUsageWidgetReading], Date)
        case updating([AgentUsageWidgetReading], [Host], Date)
        case usageOff([Host])
    }

    private actor Writer {
        private let store: UsageWidgetSnapshotStore
        private var latestSequence: UInt64 = 0
        private var pending: UsageWidgetSnapshot?
        private var drainTask: Task<Void, Never>?

        init(store: UsageWidgetSnapshotStore) {
            self.store = store
        }

        func enqueue(_ snapshot: UsageWidgetSnapshot, sequence: UInt64) {
            guard sequence > latestSequence else { return }
            latestSequence = sequence
            pending = snapshot
            guard drainTask == nil else { return }
            drainTask = Task.detached(priority: .utility) {
                await self.drain()
            }
        }

        func flush() async {
            while let task = drainTask {
                await task.value
            }
        }

        private func drain() {
            while let next = pending {
                pending = nil
                store.write(next)
                #if canImport(WidgetKit) && os(iOS)
                WidgetCenter.shared.reloadTimelines(ofKind: UsageWidgetSnapshotStore.usageKind)
                WidgetCenter.shared.reloadTimelines(ofKind: UsageWidgetSnapshotStore.limitsKind)
                #endif
            }
            drainTask = nil
        }
    }

    private let store: UsageWidgetSnapshotStore
    private let reloadTimelines: @MainActor () -> Void
    private let installedKinds: @MainActor () async -> Set<String>
    private let asyncIO: Bool
    private let writer: Writer?
    private var hasLoaded = false
    private var published: UsageWidgetSnapshot?
    private var loadTask: Task<UsageWidgetSnapshot?, Never>?
    private var pendingPublishes: [PendingPublish] = []
    private var nextWriteSequence: UInt64 = 0
    private var lastEnqueueTask: Task<Void, Never>?

    package convenience init() {
        self.init(
            store: UsageWidgetSnapshotStore(),
            reloadTimelines: Self.defaultReloadTimelines,
            installedKinds: Self.defaultInstalledKinds,
            asyncIO: true)
    }

    private static func defaultReloadTimelines() {
        #if canImport(WidgetKit) && os(iOS)
        WidgetCenter.shared.reloadTimelines(ofKind: UsageWidgetSnapshotStore.usageKind)
        WidgetCenter.shared.reloadTimelines(ofKind: UsageWidgetSnapshotStore.limitsKind)
        #endif
    }

    private static func defaultInstalledKinds() async -> Set<String> {
        #if canImport(WidgetKit) && os(iOS)
        Set((try? await WidgetCenter.shared.currentConfigurations())?.map(\.kind) ?? [])
        #else
        []
        #endif
    }

    package init(
        store: UsageWidgetSnapshotStore,
        reloadTimelines: @escaping @MainActor () -> Void = AgentUsageWidgetPublisher.defaultReloadTimelines,
        installedKinds: @escaping @MainActor () async -> Set<String> = AgentUsageWidgetPublisher.defaultInstalledKinds,
        asyncIO: Bool = false
    ) {
        self.store = store
        self.reloadTimelines = reloadTimelines
        self.installedKinds = installedKinds
        self.asyncIO = asyncIO
        self.writer = asyncIO ? Writer(store: store) : nil
    }

    package func widgetsInstalled() async -> Bool {
        if asyncIO, !hasLoaded {
            await ensureLoadedAsync()
        }
        let kinds = await installedKinds()
        return kinds.contains(UsageWidgetSnapshotStore.usageKind)
            || kinds.contains(UsageWidgetSnapshotStore.limitsKind)
    }

    package func isStale(_ id: Host.ID, readAt: Date?, now: Date = .now) -> Bool {
        let current = asyncIO ? published : loadSyncIfNeeded()
        let last = [readAt, current?.host(id)?.readAt].compactMap(\.self).max()
        guard let last else { return true }
        return now.timeIntervalSince(last) >= Self.staleInterval
    }

    package func publish(_ readings: [AgentUsageWidgetReading], now: Date = .now) {
        if asyncIO, !hasLoaded {
            deferPublish(.all(readings, now))
            return
        }
        let previous = asyncIO ? published : loadSyncIfNeeded()
        commit(UsageWidgetSnapshot(readings: readings, previous: previous, now: now))
    }

    package func publish(_ readings: [AgentUsageWidgetReading], updating records: [Host], now: Date = .now) {
        if asyncIO, !hasLoaded {
            deferPublish(.updating(readings, records, now))
            return
        }
        let previous = asyncIO ? published : loadSyncIfNeeded()
        commit(makeUpdatingSnapshot(readings, updating: records, previous: previous, now: now))
    }

    package func publishUsageOff(hosts records: [Host]) {
        if asyncIO, !hasLoaded {
            deferPublish(.usageOff(records))
            return
        }
        commit(makeUsageOffSnapshot(hosts: records))
    }

    package func flush() async {
        guard asyncIO else { return }
        if !hasLoaded, loadTask != nil || !pendingPublishes.isEmpty {
            await ensureLoadedAsync()
        }
        while true {
            let targetSequence = nextWriteSequence
            await lastEnqueueTask?.value
            await writer?.flush()
            if nextWriteSequence == targetSequence {
                break
            }
        }
    }

    private func makeUpdatingSnapshot(
        _ readings: [AgentUsageWidgetReading], updating records: [Host], previous: UsageWidgetSnapshot?, now: Date
    ) -> UsageWidgetSnapshot {
        let read = Dictionary(readings.map { ($0.id, $0) }) { _, last in last }
        return UsageWidgetSnapshot(hosts: AgentUsageHost.grouped(records).map { host in
            if let reading = read[host.id] {
                return UsageWidgetSnapshot.Host(reading: reading, previous: previous, now: now)
            }
            if var kept = previous?.host(host.id) {
                kept.name = host.name
                return kept
            }
            return UsageWidgetSnapshot.Host(id: host.id, name: host.name, excludedReason: .notReadYet)
        })
    }

    private func makeUsageOffSnapshot(hosts records: [Host]) -> UsageWidgetSnapshot {
        UsageWidgetSnapshot(hosts: AgentUsageHost.grouped(records).map { host in
            UsageWidgetSnapshot.Host(id: host.id, name: host.name, excludedReason: .usageOff)
        })
    }

    private func loadSyncIfNeeded() -> UsageWidgetSnapshot? {
        if !hasLoaded {
            published = store.read()
            hasLoaded = true
        }
        return published
    }

    private func deferPublish(_ pending: PendingPublish) {
        switch pending {
        case .all, .usageOff:
            pendingPublishes = [pending]
        case .updating:
            pendingPublishes.append(pending)
        }
        startAsyncLoadIfNeeded()
    }

    private func startAsyncLoadIfNeeded() {
        guard !hasLoaded, loadTask == nil else { return }
        let store = self.store
        let task = Task.detached(priority: .utility) {
            store.read()
        }
        loadTask = task
        Task { [weak self] in
            let loaded = await task.value
            self?.finishAsyncLoad(loaded)
        }
    }

    private func ensureLoadedAsync() async {
        guard !hasLoaded else { return }
        if let loadTask {
            let loaded = await loadTask.value
            finishAsyncLoad(loaded)
            return
        }
        let store = self.store
        let task = Task.detached(priority: .utility) {
            store.read()
        }
        loadTask = task
        let loaded = await task.value
        finishAsyncLoad(loaded)
    }

    private func finishAsyncLoad(_ loaded: UsageWidgetSnapshot?) {
        guard !hasLoaded else { return }
        published = loaded
        hasLoaded = true
        loadTask = nil
        let pending = pendingPublishes
        pendingPublishes.removeAll()
        guard !pending.isEmpty else { return }
        var next = published
        for item in pending {
            switch item {
            case .all(let readings, let now):
                next = UsageWidgetSnapshot(readings: readings, previous: next, now: now)
            case .updating(let readings, let records, let now):
                next = makeUpdatingSnapshot(readings, updating: records, previous: next, now: now)
            case .usageOff(let records):
                next = makeUsageOffSnapshot(hosts: records)
            }
        }
        if let next {
            commit(next)
        }
    }

    private func commit(_ next: UsageWidgetSnapshot) {
        let current = asyncIO ? published : loadSyncIfNeeded()
        guard next != current else { return }
        published = next
        if asyncIO, let writer {
            nextWriteSequence &+= 1
            let sequence = nextWriteSequence
            lastEnqueueTask = Task.detached(priority: .utility) {
                await writer.enqueue(next, sequence: sequence)
            }
            return
        }
        store.write(next)
        reloadTimelines()
    }
}

extension UsageWidgetSnapshot {
    /// The snapshot after `readings`, in their order. A Host the app has no
    /// newer report for keeps the one `previous` holds, so a launch or a
    /// dropped connection does not empty the widgets; a Host that answered
    /// it cannot report loses its figures.
    package init(readings: [AgentUsageWidgetReading], previous: UsageWidgetSnapshot?, now: Date) {
        self.init(hosts: readings.map { Host(reading: $0, previous: previous, now: now) })
    }
}

extension UsageWidgetSnapshot.Host {
    package init(reading: AgentUsageWidgetReading, previous: UsageWidgetSnapshot?, now: Date) {
        let kept = previous?.host(reading.id).flatMap { $0.reports ? $0 : nil }
        switch reading.state {
        case .available(let report):
            let readAt = reading.readAt ?? now
            // A reading made while the app was away is newer than the
            // report the app still holds from before. Any later read is the
            // Host's latest answer: its Accounts and this device's opt-out
            // are current even while its figures are the last run's, so it
            // replaces what the snapshot holds and is dated by its figures.
            if var kept, let keptAt = kept.readAt, keptAt > readAt {
                kept.name = reading.name
                self = kept
            } else {
                self.init(
                    id: reading.id, name: reading.name, report: report, readAt: report.figuresDate(readAt: readAt),
                    lastRead: reading.keepsLastReadings ? kept : nil, now: now)
            }
        case .requirement, .unsupportedPlatform, .hostHelper, .runtimeMissing, .updateRequired:
            self.init(id: reading.id, name: reading.name, excludedReason: AgentUsageScope.exclusion(for: reading.state))
        case .idle, .loading, .failed:
            if var kept {
                kept.name = reading.name
                self = kept
                return
            }
            if reading.keepsLastAnswerUntilRead, reading.state == .idle || reading.state == .loading,
                var answered = previous?.host(reading.id)
            {
                answered.name = reading.name
                self = answered
                return
            }
            let reason: AgentUsageExclusion = if !reading.isConnected {
                .notConnected
            } else if case .failed = reading.state {
                AgentUsageScope.exclusion(for: reading.state)
            } else {
                .notReadYet
            }
            self.init(id: reading.id, name: reading.name, excludedReason: reason)
        }
    }

    package init(id: UUID, name: String, excludedReason: AgentUsageExclusion) {
        self.init(id: id, name: name, readAt: nil, excludedReason: excludedReason, timeZone: nil,
            programs: [], limits: [])
    }

    package init(
        id: UUID, name: String, report: AgentUsageReport, readAt: Date,
        lastRead: UsageWidgetSnapshot.Host? = nil, now: Date = .now
    ) {
        let programs = report.programs ?? []
        let entries = AgentUsageLimitsCard.readings(for: report).map { card in
            UsageWidgetSnapshot.Limits(card, lastRead: lastRead, now: now)
        }
        // A program's own reading is its Default Account's, while Codex falls
        // back to each Account's own sessions: an added Account can still
        // show windows when the program reads as missing, and keeps it shown.
        let reporting = Set(entries.filter { !$0.windows.isEmpty }.map(\.program))
        let leftOut = Dictionary(programs.compactMap { program -> (String, UsageWidgetSnapshot.Limits.LeftOut)? in
            guard !reporting.contains(program.program) else { return nil }
            let limits = program.usageLimits
            if limits.state == "disabled" { return (program.program, .limitsOff) }
            if limits.state == "unavailable" && limits.reason == "programMissing" {
                return (program.program, .programMissing)
            }
            return nil
        }, uniquingKeysWith: { first, _ in first })
        self.init(
            id: id, name: name, readAt: readAt, excludedReason: nil, timeZone: report.timeZone,
            programs: programs.compactMap { program in
                guard let totals = program.okTotals else { return nil }
                return UsageWidgetSnapshot.Program(
                    program: program.program, name: program.displayName,
                    today: .init(totals.today), last7Days: .init(totals.last7Days),
                    last30Days: .init(totals.last30Days),
                    days: (program.tokenUsage.daily ?? []).map { .init(date: $0.date, summary: .init($0.summary)) })
            },
            limits: entries.map {
                var limits = $0
                limits.leftOut = leftOut[limits.program]
                return limits
            })
    }
}

extension UsageWidgetSnapshot.Summary {
    package init(_ summary: AgentUsageReport.Summary) {
        self.init(cost: summary.estimatedCostUSD, tokens: summary.tokens.total)
    }
}

extension UsageWidgetSnapshot.Limits {
    /// A reading in the order Usage lists them: Codex's, Claude Code's, or
    /// with several Accounts each Account's, those not counted saying why.
    package init(_ card: AgentUsageLimitsCard) {
        let name = AgentUsageReport.Program.displayName(for: card.program)
        switch card {
        case .limits(let accountID, let program, let account, let limits):
            self.init(program: program, name: name, account: account, accountID: accountID, limits: limits)
        case .unread(let accountID, _, let account, let reason):
            self.init(
                program: card.program, name: name, account: account, accountID: accountID, message: reason,
                isLastReading: false, source: nil, observedAt: nil, windows: [])
        }
    }

    package init(_ card: AgentUsageLimitsCard, lastRead: UsageWidgetSnapshot.Host?, now: Date) {
        let answered = Self(card)
        guard case .limits(_, _, _, let limits) = card,
            let last = lastRead?.limits.first(where: { $0.id == answered.id }),
            last.hasLiveWindows(now: now)
        else {
            self = answered
            return
        }
        let since = last.unavailableSince ?? now
        guard limits.keepsLastReading(unavailableSince: since, now: now) else {
            self = answered
            return
        }
        self.init(
            program: answered.program, name: answered.name, account: answered.account,
            accountID: answered.accountID, message: nil, isLastReading: true, source: last.source,
            observedAt: last.observedAt, windows: last.windows,
            unavailableSince: limits.isKnownUnavailable ? since : nil)
    }

    private init(
        program: String, name: String, account: String?, accountID: String?,
        limits: AgentUsageReport.Program.UsageLimits
    ) {
        let shown = limits.state == "ok" || limits.state == "throttled"
        let windows = shown ? limits.windows ?? [] : []
        let message: String? = if shown {
            windows.isEmpty ? String(localized: "No Usage Limits windows reported.") : nil
        } else if limits.state == "unavailable" && limits.reason == "notReadYet" {
            String(localized: "Open Heeler to read Usage Limits.")
        } else {
            AgentUsageLimitsCopy.unavailableMessage(limits, program: program)
        }
        self.init(
            program: program, name: name, account: account, accountID: accountID, message: message,
            isLastReading: limits.state == "throttled",
            source: shown ? (limits.source == "lastSession" ? .lastSession : .program) : nil,
            observedAt: AgentUsageISO8601.date(limits.observedAt),
            windows: windows.map { window in
                UsageWidgetSnapshot.Window(
                    id: window.id, name: AgentUsageLimitsCopy.windowName(window, program: program),
                    usedPercent: window.usedPercent, resetsAt: AgentUsageISO8601.date(window.resetsAt),
                    expired: window.expired)
            },
            unavailableSince: AgentUsageISO8601.date(limits.unavailableSince))
    }
}
