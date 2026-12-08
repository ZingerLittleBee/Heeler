import BackgroundTasks
import Foundation
import HeelerCore
import HeelerTransport
import HeelerDomain

/// Keeps the Usage widgets current while Heeler is closed. An app refresh
/// task reads each stale Host over a connection of its own, publishes the
/// readings, and closes it again; the Console stays suspended. iOS decides
/// when the task runs, from how often the app and its widgets are used.
@MainActor
struct AgentUsageBackgroundRefresh {
    nonisolated static let identifier = "dev.bybee.heeler.usage-refresh"
    /// The earliest next run after one is scheduled.
    nonisolated static let interval: TimeInterval = 30 * 60
    /// Re-reads while the plugin's worker is refreshing, within the about 30
    /// seconds iOS grants the task. A Helper left quiet for half an hour took
    /// 13 seconds to refresh; six re-reads wait up to 18.
    nonisolated static let refreshingRereads = 6

    private let readHost: @Sendable (Host, _ claudeLimits: Bool, _ codexLimits: Bool, _ agyLimits: Bool) async -> AgentUsageStore.State?
    /// Holds each Host's Usage Limits preferences.
    var defaults: UserDefaults = .standard

    init(
        read: @escaping @Sendable (Host, _ claudeLimits: Bool) async -> AgentUsageStore.State?,
        defaults: UserDefaults = .standard
    ) {
        readHost = { host, claudeLimits, _, _ in await read(host, claudeLimits) }
        self.defaults = defaults
    }

    init(
        readWithAgy: @escaping @Sendable (Host, _ claudeLimits: Bool, _ agyLimits: Bool) async -> AgentUsageStore.State?,
        defaults: UserDefaults = .standard
    ) {
        readHost = { host, claudeLimits, _, agyLimits in await readWithAgy(host, claudeLimits, agyLimits) }
        self.defaults = defaults
    }

    init(
        readWithLimits: @escaping @Sendable (
            Host, _ claudeLimits: Bool, _ codexLimits: Bool, _ agyLimits: Bool
        ) async -> AgentUsageStore.State?,
        defaults: UserDefaults = .standard
    ) {
        readHost = readWithLimits
        self.defaults = defaults
    }

    /// One Host's reading, with its Usage Limits choices;
    /// nil when the Host cannot be read in the background.
    nonisolated func read(
        _ host: Host, _ claudeLimits: Bool, _ codexLimits: Bool = true, _ agyLimits: Bool = true
    ) async -> AgentUsageStore.State? {
        await readHost(host, claudeLimits, codexLimits, agyLimits)
    }

    /// Asks iOS for the next run. It fails where background refresh is
    /// unavailable, such as the Simulator or with Background App Refresh off,
    /// which leaves the widgets to the foreground reads.
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: interval)
        try? BGTaskScheduler.shared.submit(request)
    }

    static func cancel() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }

    /// Reads every stale Host at once, through each of its Servers, publishing
    /// each Host's reading as it lands, so a task iOS expires keeps the
    /// readings that finished. Usage turned off during the run ends it, so no
    /// later reading replaces the widgets' "Usage is off" snapshot.
    func run(
        hosts records: [Host], publisher: AgentUsageWidgetPublisher, isUsageEnabled: @MainActor () -> Bool
    ) async {
        let enabledHosts = AgentUsageHost.grouped(records).filter { host in
            AgentUsageSettings.choice(for: host.records.map(\.id), in: defaults).readsUsage
        }
        let records = enabledHosts.flatMap(\.records)
        let stale = enabledHosts.filter { publisher.isStale($0.id, readAt: nil) }
        let staleByID = Dictionary(uniqueKeysWithValues: stale.map { ($0.id, $0) })
        let read = self.readHost
        var readings: [Host.ID: AgentUsageWidgetReading] = [:]
        await withTaskGroup(of: HostAnswers.self) { group in
            for host in stale {
                let limits = AgentUsageSettings.choice(for: host.records.map(\.id), in: defaults).limits
                let claudeLimits = limits.claude
                let codexLimits = limits.codex
                let agyLimits = limits.agy
                group.addTask {
                    var landed: [Int: Answer] = [:]
                    for (index, record) in host.records.enumerated() {
                        guard !Task.isCancelled else { return HostAnswers(hostID: host.id, landed: [:]) }
                        if let state = await read(record, claudeLimits, codexLimits, agyLimits) {
                            let filtered: AgentUsageStore.State =
                                if case .available(var report) = state {
                                    {
                                        if !claudeLimits { report = report.hidingClaudeLimits() }
                                        if !codexLimits { report = report.hidingCodexLimits() }
                                        if !agyLimits { report = report.hidingAgyLimits() }
                                        return .available(report)
                                    }()
                                } else {
                                    state
                                }
                            let answer = Answer(
                                state: filtered,
                                isConnected: !record.serverKind.usesHostHelper || !filtered.couldNotReachHost,
                                readAt: .now)
                            landed[index] = answer
                            if case .available = filtered {
                                break
                            }
                        }
                    }
                    return HostAnswers(hostID: host.id, landed: landed)
                }
            }
            for await result in group {
                let hostID = result.hostID
                let landed = result.landed
                guard isUsageEnabled() else {
                    group.cancelAll()
                    return
                }
                guard !Task.isCancelled,
                    let host = staleByID[hostID],
                    let reading = Self.reading(of: host, from: landed, everyServerAnswered: true)
                else { continue }
                readings[hostID] = reading
                publisher.publish(stale.compactMap { readings[$0.id] }, updating: records)
            }
        }
        await publisher.flush()
    }

    /// What one of a Host's Servers answered.
    private struct HostAnswers: Sendable {
        let hostID: Host.ID
        let landed: [Int: Answer]
    }

    private struct Answer: Sendable {
        let state: AgentUsageStore.State
        let isConnected: Bool
        let readAt: Date
    }

    /// A Host's reading, once what its Servers answered settles it: the Server
    /// `AgentUsageHost.chosen` picks among those that answered, by their place
    /// among the Host's records. nil while that Server has no reading and
    /// another is still out, so a Server that cannot report does not take the
    /// Host's figures away before the others have answered.
    private static func reading(
        of host: AgentUsageHost, from landed: [Int: Answer], everyServerAnswered: Bool
    ) -> AgentUsageWidgetReading? {
        let answers = landed.sorted { $0.key < $1.key }.map(\.value)
        guard !answers.isEmpty else { return nil }
        let chosen = answers[AgentUsageHost.chosen(among: answers.map { ($0.state, $0.isConnected) })]
        if case .available = chosen.state {} else if !everyServerAnswered { return nil }
        return AgentUsageWidgetReading(
            id: host.id, name: host.name, state: chosen.state, readAt: chosen.readAt,
            isConnected: chosen.isConnected, keepsLastReadings: true)
    }
}

extension AgentUsageBackgroundRefresh {
    /// Real SSH, with the Console's credentials and trusted host keys. Routes
    /// through an Overlay Network are skipped: their nodes stay down while
    /// the app is in the background.
    static func live(
        connector: any TransportConnector = SSHTransportConnector(),
        knownHosts: any KnownHostsStore = UserDefaultsKnownHostsStore.shared,
        credentials: HostCredentialsProvider = HostCredentialsProvider(),
        defaults: UserDefaults = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) -> Self {
        Self(readWithLimits: { host, claudeLimits, codexLimits, agyLimits in
            // Nothing says what a Host of an unconfirmed Server Kind runs.
            guard host.serverKind.hasHostIntegrations else { return nil }
            var host = host
            host.routes.removeAll { $0.overlayNetworkID != nil }
            guard !host.routes.isEmpty, let resolved = try? credentials.credentials(for: host) else { return nil }
            let timeZone = TimeZone.current.identifier
            let settings = SSHTransportSettings(
                host: host, credentials: resolved,
                hostKeyPolicy: HostKeyPolicy(knownHosts: knownHosts) { _ in false })
            let diskCache = AgentUsageDiskCache.defaultIfEnabled
            let cacheContext = diskCache.map { AgentUsageActiveCache.Context(hostID: host.id, cache: $0) }
            do {
                if host.serverKind == .herdrCore {
                    let transport = try await connector.connectCore(settings: settings)
                    let helper = transport.hostHelperHost
                    let state = await AgentUsageActiveCache.$context.withValue(cacheContext) {
                        await readWithRereads(sleep: sleep) {
                            try await AgentUsageStore.reading(
                                overHelper: helper, session: host.sessionName,
                                timeZone: timeZone, claudeLimits: claudeLimits,
                                codexLimits: codexLimits, agyLimits: agyLimits
                            ).state
                        }
                    }
                    try? await transport.close()
                    return state
                }
                if host.serverKind == .tmux {
                    let transport = try await connector.connectTmux(settings: settings)
                    let helper = transport.hostHelperHost
                    let state = await AgentUsageActiveCache.$context.withValue(cacheContext) {
                        await readWithRereads(sleep: sleep) {
                            try await AgentUsageStore.reading(
                                overHelper: helper, tmuxSocket: host.tmuxSocketName,
                                tmuxPaths: host.storedTmuxPaths, timeZone: timeZone,
                                claudeLimits: claudeLimits, codexLimits: codexLimits, agyLimits: agyLimits
                            ).state
                        }
                    }
                    try? await transport.close()
                    return state
                }
                if host.serverKind == .rex {
                    let transport = try await connector.connectCore(settings: settings)
                    let helper = transport.hostHelperHost
                    let state = await AgentUsageActiveCache.$context.withValue(cacheContext) {
                        await readWithRereads(sleep: sleep) {
                            try await AgentUsageStore.reading(
                                overHelper: helper, rexSocket: host.rexSocket, timeZone: timeZone,
                                claudeLimits: claudeLimits, codexLimits: codexLimits, agyLimits: agyLimits
                            ).state
                        }
                    }
                    try? await transport.close()
                    return state
                }
                let transport = try await connector.connect(settings: settings)
                let pluginBox = BackgroundPluginBox(initial: diskCache?.loadPlugin(for: host.id))
                let state = await AgentUsageActiveCache.$context.withValue(cacheContext) {
                    await readWithRereads(sleep: sleep) {
                        let cached = await pluginBox.current()
                        return try await AgentUsageStore.reading(
                            over: transport, timeZone: timeZone,
                            claudeLimits: claudeLimits, codexLimits: codexLimits, agyLimits: agyLimits,
                            cachedPlugin: cached,
                            onPluginResolved: { plugin in await pluginBox.store(plugin) }
                        ).state
                    }
                }
                try? await transport.close()
                return state
            } catch {
                return AgentUsageStore.state(for: error)
            }
        }, defaults: defaults)
    }

    private actor BackgroundPluginBox {
        private var plugin: AgentUsageStore.ResolvedPlugin?

        init(initial: AgentUsageStore.ResolvedPlugin? = nil) {
            plugin = initial
        }

        func current() -> AgentUsageStore.ResolvedPlugin? { plugin }

        func store(_ plugin: AgentUsageStore.ResolvedPlugin?) {
            self.plugin = plugin
        }
    }

    private nonisolated static let fastRereadDelays: [Duration] = [
        .milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2), .seconds(3), .seconds(3),
    ]

    private nonisolated static func readWithRereads(
        sleep: @Sendable (Duration) async throws -> Void,
        read: () async throws -> AgentUsageStore.State
    ) async -> AgentUsageStore.State {
        func readOnce() async -> AgentUsageStore.State {
            do {
                return try await read()
            } catch {
                return AgentUsageStore.state(for: error)
            }
        }
        var state = await readOnce()
        for attempt in 0..<refreshingRereads {
            guard let delay = rereadDelay(for: state, attempt: attempt),
                (try? await sleep(delay)) != nil
            else { break }
            let next = await readOnce()
            if case .failed = next { break }
            state = next
        }
        return state
    }

    private nonisolated static func rereadDelay(for state: AgentUsageStore.State, attempt: Int) -> Duration? {
        switch state {
        case .available(let report) where report.refreshing == true:
            fastRereadDelays[min(attempt, fastRereadDelays.count - 1)]
        case .hostHelper(.waitingForCore), .hostHelper(.waitingForTmux), .hostHelper(.waitingForRex):
            AgentUsageStore.pollInterval
        default:
            nil
        }
    }
}
