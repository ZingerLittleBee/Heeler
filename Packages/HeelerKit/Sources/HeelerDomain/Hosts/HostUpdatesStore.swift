import Foundation
import Observation
import HeelerCore
import HeelerTransport

/// Which of the Hosts' Plugins and Helpers this app carries a newer version
/// of, and the updates that bring them up (ADR 0048).
///
/// What a Host holds is read once as each of its Servers connects, over the
/// Console's connection, and kept until the next read. An update runs over a
/// connection of its own, as the Server's page runs it: Hosts side by side,
/// one Host's updates in turn. One that fails stops no other, and is never
/// tried again unasked.
@MainActor
@Observable
package final class HostUpdatesStore {
    /// What a Helper update left behind.
    package struct HelperOutcome: Sendable, Equatable {
        /// The Helper as read after the action, nil when it could not be.
        package var readBack: HostHelperReading?
        /// Why the action did not finish.
        package var failure: String?
        /// The action may have run and the Helper could not be read back.
        package var isUncertain = false

        package init(
            readBack: HostHelperReading? = nil,
            failure: String? = nil,
            isUncertain: Bool = false
        ) {
            self.readBack = readBack
            self.failure = failure
            self.isUncertain = isUncertain
        }
    }

    /// How the store reaches the Hosts.
    package struct Work: Sendable {
        /// One read of a Herdr TUI Server's plugin over the Console's
        /// connection.
        package var readPlugin: @Sendable (Host.ID) async -> HeelerPluginStatus = { _ in .unavailable }
        /// One read of a Host's Helper through one of its herdr-core or tmux
        /// Servers, nil when it could not be read.
        package var readHelper: @Sendable (Host.ID) async -> HostHelperReading? = { _ in nil }
        package var updatePlugin: @Sendable (Host) async -> HeelerPluginActionRunner.Outcome = { _ in .init() }
        package var updateHelper: @MainActor @Sendable (Host, _ repairing: Bool) async -> HelperOutcome = { _, _ in
            HelperOutcome()
        }
        package var sleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
        package var updateHelperWithReading: (@MainActor @Sendable (Host, _ repairing: Bool, _ current: HostHelperReading?) async -> HelperOutcome)? = nil

        package init(
            readPlugin: @escaping @Sendable (Host.ID) async -> HeelerPluginStatus = { _ in .unavailable },
            readHelper: @escaping @Sendable (Host.ID) async -> HostHelperReading? = { _ in nil },
            updatePlugin: @escaping @Sendable (Host) async -> HeelerPluginActionRunner.Outcome = { _ in .init() },
            updateHelper: @escaping @MainActor @Sendable (Host, _ repairing: Bool) async -> HelperOutcome = { _, _ in
                HelperOutcome()
            },
            sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
            updateHelperWithReading: (@MainActor @Sendable (Host, _ repairing: Bool, _ current: HostHelperReading?) async -> HelperOutcome)? = nil
        ) {
            self.readPlugin = readPlugin
            self.readHelper = readHelper
            self.updatePlugin = updatePlugin
            self.updateHelper = updateHelper
            self.sleep = sleep
            self.updateHelperWithReading = updateHelperWithReading
        }
    }

    /// How long the prompt waits for the first Hosts to connect and be read,
    /// and how long after that a Host still counts as there at launch.
    package struct PromptTiming: Sendable {
        package var grace = Duration.seconds(3)
        package var window = Duration.seconds(30)
        package var poll = Duration.milliseconds(500)

        package init(
            grace: Duration = Duration.seconds(3),
            window: Duration = Duration.seconds(30),
            poll: Duration = Duration.milliseconds(500)
        ) {
            self.grace = grace
            self.window = window
            self.poll = poll
        }
    }

    /// The prompt is due: Hosts read since launch hold versions older than
    /// the ones this app carries, which no prompt has been shown for yet.
    package private(set) var isPromptDue = false
    package private(set) var snapshot = HostUpdatesSnapshot()
    package private(set) var badge: HostUpdatesSnapshot.Badge? = nil

    @ObservationIgnored private var plugins: [Host.ID: HeelerPluginStatus] = [:]
    @ObservationIgnored private var helpers: [HostMachine.ID: HostHelperReading] = [:]
    @ObservationIgnored private var progress: [HostUpdateItem.ID: HostUpdateItem.State] = [:]
    @ObservationIgnored private var run = HostUpdatesSnapshot.Run.idle

    private struct Job {
        let id: HostUpdateItem.ID
        let repairing: Bool
    }

    @ObservationIgnored private var queues: [HostMachine.ID: [Job]] = [:]
    @ObservationIgnored private var workers: [HostMachine.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var readsInFlight = 0
    @ObservationIgnored private var openPages = 0
    @ObservationIgnored private var promptDecided = false
    @ObservationIgnored private var promptWakeWaiter: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var promptWindowExpired = false
    @ObservationIgnored private var pluginNotedAt: [Host.ID: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var helperNotedAt: [HostMachine.ID: ContinuousClock.Instant] = [:]
    private static let freshNotedReadingAge: Duration = .seconds(30)

    @ObservationIgnored private let hosts: @MainActor () -> [Host]
    @ObservationIgnored private let isReachable: @MainActor (Host.ID) -> Bool
    @ObservationIgnored private let work: Work
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let bundledPlugin: PluginVersion
    @ObservationIgnored private let bundledHelper: PluginVersion
    @ObservationIgnored private let promptTiming: PromptTiming
    @ObservationIgnored private let yieldBeforePublish: (@MainActor @Sendable () async -> Void)?

    /// How long a finished run reads All Up to Date before the card goes.
    package static let finishedLinger = Duration.seconds(2.4)
    /// The pause before a Host that ended an update without an answer is read
    /// again.
    package static let readBackDelay = Duration.seconds(3)
    private static let promptedVersionsKey = "host-updates.prompted-versions"

    package init(
        hosts: @escaping @MainActor () -> [Host],
        isReachable: @escaping @MainActor (Host.ID) -> Bool = { _ in true },
        work: Work = Work(),
        defaults: UserDefaults = .standard,
        bundledPlugin: PluginVersion = HeelerPluginCompatibility.bundled,
        bundledHelper: PluginVersion = HostHelperCompatibility.bundled,
        promptTiming: PromptTiming = PromptTiming(),
        yieldBeforePublish: (@MainActor @Sendable () async -> Void)? = nil
    ) {
        self.hosts = hosts
        self.isReachable = isReachable
        self.work = work
        self.defaults = defaults
        self.bundledPlugin = bundledPlugin
        self.bundledHelper = bundledHelper
        self.promptTiming = promptTiming
        self.yieldBeforePublish = yieldBeforePublish
    }

    private func computeSnapshot() -> HostUpdatesSnapshot {
        if plugins.isEmpty, helpers.isEmpty, run == .idle {
            return HostUpdatesSnapshot(groups: [], run: .idle)
        }
        let groups = HostMachine.grouped(hosts()).compactMap { machine -> HostUpdatesSnapshot.Group? in
            let items = baseItems(of: machine).map { overlaid($0) }
            return items.isEmpty ? nil : HostUpdatesSnapshot.Group(id: machine.id, name: machine.name, items: items)
        }
        return HostUpdatesSnapshot(groups: groups, run: run)
    }

    private func publishSnapshot() {
        let next = computeSnapshot()
        if snapshot != next {
            snapshot = next
        }
        let nextBadge = next.badge
        if badge != nextBadge {
            badge = nextBadge
        }
    }

    package func reachabilityDidChange() {
        guard !helpers.isEmpty else { return }
        publishSnapshot()
    }

    /// The Host's items as its last readings alone say them.
    private func baseItems(of machine: HostMachine) -> [HostUpdateItem] {
        var items = machine.servers.filter { $0.serverKind == .herdrTUI }.compactMap { record in
            HostUpdateItem.plugin(plugins[record.id], on: record, bundled: bundledPlugin)
        }
        if let helper = helperItem(of: machine) { items.append(helper) }
        return items
    }

    private func helperItem(of machine: HostMachine) -> HostUpdateItem? {
        guard let reading = helpers[machine.id], reading.unsupportedPlatform == nil else { return nil }
        let records = machine.servers.filter(\.serverKind.usesHostHelper)
        guard let record = records.first(where: { isReachable($0.id) }) ?? records.first else { return nil }
        var kinds: [String] = []
        for kind in records.map(\.serverKind.displayName) where !kinds.contains(kind) { kinds.append(kind) }
        return HostUpdateItem.helper(
            reading, on: machine.id, through: record, scope: kinds.joined(separator: ", "))
    }

    /// An update's mark holds only while the reading under it still fits:
    /// a failure goes once the Host reads current, whoever updated it.
    private func overlaid(_ item: HostUpdateItem) -> HostUpdateItem {
        guard let state = progress[item.id] else { return item }
        var item = item
        switch state {
        case .waiting, .updating, .readingBack:
            item.state = state
        case .updated:
            if item.state == .current { item.state = .updated }
        case .failed:
            if item.state != .current { item.state = state }
        case .damaged:
            if item.offersRepair { item.state = state }
        case .current, .other, .updateAvailable:
            break
        }
        return item
    }

    package func hostsDidConnect(_ ids: [Host.ID]) async {
        let ids = Set(ids)
        await read(hosts().filter { ids.contains($0.id) }, skipFresh: true)
    }

    package func refresh() async {
        await read(hosts().filter { isReachable($0.id) })
    }

    package func helpersDidChange() {
        Task { await read(hosts().filter { $0.serverKind.usesHostHelper && isReachable($0.id) }) }
    }

    package func helperDidChange(on machine: HostMachine.ID, reading: HostHelperReading?) {
        if let reading {
            guard hosts().contains(where: { HostMachine.Connection($0) == machine && $0.serverKind.usesHostHelper }) else {
                return
            }
            helperNotedAt[machine] = .now
            if helpers[machine] != reading {
                helpers[machine] = reading
                publishSnapshot()
            }
            if readsInFlight == 0 { wakePromptWaiter() }
            return
        }
        Task {
            await read(hosts().filter {
                HostMachine.Connection($0) == machine && $0.serverKind.usesHostHelper && isReachable($0.id)
            })
        }
    }

    @discardableResult
    private func applyPlugin(_ status: HeelerPluginStatus, for id: Host.ID) -> Bool {
        switch status {
        case .installed, .notInstalled, .unsupportedPlatform:
            guard hosts().contains(where: { $0.id == id }) else { return false }
            pluginNotedAt[id] = .now
            guard plugins[id] != status else { return false }
            plugins[id] = status
            return true
        case .checking, .unsupportedServerKind, .unavailable:
            return false
        }
    }

    /// Called with every plugin status noted here, so Usage can drop a plugin
    /// folder it remembered from before an update.
    @ObservationIgnored package var onPluginNoted: (@MainActor (HeelerPluginStatus, Host.ID) -> Void)?

    package func notePlugin(_ status: HeelerPluginStatus, for id: Host.ID) {
        onPluginNoted?(status, id)
        let changed = applyPlugin(status, for: id)
        if changed {
            publishSnapshot()
        }
        switch status {
        case .installed, .notInstalled, .unsupportedPlatform:
            if readsInFlight == 0 { wakePromptWaiter() }
        case .checking, .unsupportedServerKind, .unavailable:
            break
        }
    }

    package func noteHelper(_ reading: HostHelperReading, for id: Host.ID) {
        guard let record = hosts().first(where: { $0.id == id && $0.serverKind.usesHostHelper }) else { return }
        let machine = HostMachine.Connection(record)
        helperNotedAt[machine] = .now
        if helpers[machine] != reading {
            helpers[machine] = reading
            publishSnapshot()
        }
        if readsInFlight == 0 { wakePromptWaiter() }
    }

    package func catalogDidChange() {
        let hosts = hosts()
        let records = Set(hosts.map(\.id))
        let machines = Set(hosts.map(HostMachine.Connection.init))
        let nextPlugins = plugins.filter { records.contains($0.key) }
        if nextPlugins != plugins { plugins = nextPlugins }
        let nextHelpers = helpers.filter { machines.contains($0.key) }
        if nextHelpers != helpers { helpers = nextHelpers }
        pluginNotedAt = pluginNotedAt.filter { records.contains($0.key) }
        helperNotedAt = helperNotedAt.filter { machines.contains($0.key) }
        let nextProgress = progress.filter { entry in
            switch entry.key {
            case .plugin(let id): records.contains(id)
            case .helper(let machine): machines.contains(machine)
            }
        }
        if nextProgress != progress { progress = nextProgress }
        publishSnapshot()
    }

    private enum Read: Sendable {
        case plugin(Host.ID, HeelerPluginStatus)
        case helper(HostMachine.ID, HostHelperReading?)
    }

    private func read(_ records: [Host], skipFresh: Bool = false) async {
        let now = ContinuousClock.now
        let pluginRecords = records.filter { record in
            guard record.serverKind == .herdrTUI else { return false }
            if skipFresh, plugins[record.id] != nil, let notedAt = pluginNotedAt[record.id],
                notedAt.duration(to: now) < Self.freshNotedReadingAge
            {
                return false
            }
            return true
        }
        var helperRecords: [HostMachine.ID: Host] = [:]
        for record in records where record.serverKind.usesHostHelper {
            let machine = HostMachine.Connection(record)
            if skipFresh, helpers[machine] != nil, let notedAt = helperNotedAt[machine],
                notedAt.duration(to: now) < Self.freshNotedReadingAge
            {
                continue
            }
            if helperRecords[machine] == nil { helperRecords[machine] = record }
        }
        guard !pluginRecords.isEmpty || !helperRecords.isEmpty else { return }
        readsInFlight += 1
        defer {
            readsInFlight -= 1
            if readsInFlight == 0 { wakePromptWaiter() }
        }
        let work = work
        let results: [Read] = await withTaskGroup(of: Read.self) { group in
            for record in pluginRecords {
                group.addTask { .plugin(record.id, await work.readPlugin(record.id)) }
            }
            for (machine, record) in helperRecords {
                group.addTask { .helper(machine, await work.readHelper(record.id)) }
            }
            var collected: [Read] = []
            for await read in group {
                collected.append(read)
            }
            return collected
        }
        if let yieldBeforePublish {
            await yieldBeforePublish()
        }
        guard !Task.isCancelled else { return }
        var changed = false
        for read in results {
            switch read {
            case .plugin(let id, let status):
                if applyPlugin(status, for: id) {
                    changed = true
                }
            case .helper(let machine, let reading):
                if let reading, hosts().contains(where: { HostMachine.Connection($0) == machine }) {
                    helperNotedAt[machine] = .now
                    if helpers[machine] != reading {
                        helpers[machine] = reading
                        changed = true
                    }
                }
            }
        }
        if changed {
            publishSnapshot()
        }
    }

    // MARK: Updating

    /// Starts every update, retry and repair that can start.
    package func updateAll() {
        start { _, _ in true }
    }

    package func updateAll(on machine: HostMachine.ID) {
        start { group, _ in group.id == machine }
    }

    /// One row's Update, Retry or Repair.
    package func update(_ id: HostUpdateItem.ID) {
        start { _, item in item.id == id }
    }

    private func start(_ picks: (HostUpdatesSnapshot.Group, HostUpdateItem) -> Bool) {
        var started = 0
        for group in snapshot.groups {
            for item in group.items where item.state.isReady && picks(group, item) {
                let repairing = if case .damaged = item.state { true } else { false }
                queues[group.id, default: []].append(Job(id: item.id, repairing: repairing))
                progress[item.id] = .waiting
                started += 1
            }
        }
        guard started > 0 else { return }
        if case .running(let done, let total) = run {
            run = .running(done: done, total: total + started)
        } else {
            run = .running(done: 0, total: started)
        }
        publishSnapshot()
        for machine in queues.keys where workers[machine] == nil {
            workers[machine] = Task { await drain(machine) }
        }
    }

    private func drain(_ machine: HostMachine.ID) async {
        while let job = queues[machine]?.first {
            queues[machine]?.removeFirst()
            await perform(job, on: machine)
            if case .running(let done, let total) = run {
                run = .running(done: done + 1, total: total)
                publishSnapshot()
            }
        }
        queues[machine] = nil
        workers[machine] = nil
        settle()
    }

    private func perform(_ job: Job, on machine: HostMachine.ID) async {
        guard let item = snapshot.item(job.id)?.item, let record = hosts().first(where: { $0.id == item.record })
        else {
            progress[job.id] = nil
            publishSnapshot()
            return
        }
        progress[job.id] = .updating
        publishSnapshot()
        switch job.id {
        case .plugin(let id):
            let outcome = await work.updatePlugin(record)
            if let status = outcome.readBack { notePlugin(status, for: id) }
            var wasRead = true
            if outcome.isUncertain {
                progress[job.id] = .readingBack
                publishSnapshot()
                await work.sleep(Self.readBackDelay)
                let status = await work.readPlugin(id)
                notePlugin(status, for: id)
                switch status {
                case .installed, .notInstalled: break
                case .checking, .unsupportedPlatform, .unsupportedServerKind, .unavailable: wasRead = false
                }
            }
            let base = hosts().first { $0.id == id }.flatMap {
                HostUpdateItem.plugin(plugins[id], on: $0, bundled: bundledPlugin)
            }
            progress[job.id] = conclusion(
                for: item, base: base,
                failure: outcome.failure.map { HostUpdateFailure(message: $0.message, detail: $0.detail) },
                isUncertain: outcome.isUncertain, wasRead: wasRead)
            publishSnapshot()
        case .helper:
            let outcome =
                if let updateWithReading = work.updateHelperWithReading {
                    await updateWithReading(record, job.repairing, helpers[machine])
                } else {
                    await work.updateHelper(record, job.repairing)
                }
            if let reading = outcome.readBack {
                helperNotedAt[machine] = .now
                if helpers[machine] != reading {
                    helpers[machine] = reading
                    publishSnapshot()
                }
            }
            var wasRead = true
            if outcome.isUncertain {
                progress[job.id] = .readingBack
                publishSnapshot()
                await work.sleep(Self.readBackDelay)
                if let reading = await work.readHelper(record.id) {
                    helperNotedAt[machine] = .now
                    if helpers[machine] != reading {
                        helpers[machine] = reading
                        publishSnapshot()
                    }
                } else {
                    wasRead = false
                }
            }
            let reading = helpers[machine]
            if wasRead, let reading, reading.installAction == .repair {
                let said = reading.presentation
                progress[job.id] = .damaged(
                    HostUpdateFailure(
                        message: String(localized: "\(said.value.asSentence) \(said.detail)"),
                        detail: outcome.failure))
                publishSnapshot()
                return
            }
            let base = HostUpdateItem.helper(reading, on: machine, through: record, scope: item.scope)
            progress[job.id] = conclusion(
                for: item, base: base,
                failure: outcome.failure.map {
                    HostUpdateFailure(message: $0, detail: outcome.isUncertain ? $0 : nil)
                },
                isUncertain: outcome.isUncertain, wasRead: wasRead)
            publishSnapshot()
        }
    }

    /// What an update came to, from what the Host reads now. The reading has
    /// the last word: an update that reported a failure and left the Host
    /// current took.
    private func conclusion(
        for item: HostUpdateItem, base: HostUpdateItem?, failure: HostUpdateFailure?, isUncertain: Bool,
        wasRead: Bool
    ) -> HostUpdateItem.State? {
        if wasRead, base?.state == .current { return .updated }
        let name = item.component.name
        if isUncertain {
            // The step's own failure says to run the Server's checks again,
            // which this already did.
            guard wasRead, let base else {
                return .failed(
                    HostUpdateFailure(
                        message: String(localized: "The connection ended or the Host took too long, and Heeler could not read what is installed there now. Try again once the Host is connected."),
                        detail: failure?.detail))
            }
            return .failed(
                HostUpdateFailure(
                    message: String(
                        localized: "The connection ended or the Host took too long, and it still has \(name) \(base.installed). The update may still finish there, so check again in a minute.",
                        comment: "Arguments: Heeler Plugin or Host Helper, then the version the Host holds."),
                    detail: failure?.detail))
        }
        if let failure { return .failed(failure) }
        // Nothing failed and the Host is not current: its reading says why,
        // on the Server's page.
        return base?.state == .updateAvailable
            ? .failed(
                HostUpdateFailure(
                    message: String(
                        localized: "\(name) was not updated.", comment: "Argument: Heeler Plugin or Host Helper.")))
            : nil
    }

    private func settle() {
        guard workers.isEmpty else { return }
        guard snapshot.outstanding.isEmpty else {
            run = .idle
            publishSnapshot()
            return
        }
        run = .finished
        publishSnapshot()
        let sleep = work.sleep
        Task {
            await sleep(Self.finishedLinger)
            guard run == .finished else { return }
            run = .idle
            if openPages == 0 { forgetUpdated() }
            publishSnapshot()
        }
    }

    package func pageDidOpen() {
        openPages += 1
    }

    package func pageDidClose() {
        openPages = max(0, openPages - 1)
        if openPages == 0, run == .idle { forgetUpdated() }
    }

    private func forgetUpdated() {
        let next = progress.filter { $0.value != .updated }
        if next != progress {
            progress = next
            publishSnapshot()
        }
    }

    // MARK: Prompt

    private var bundledVersions: String { "plugin \(bundledPlugin), helper \(bundledHelper)" }

    private var shouldShowPrompt: Bool {
        readsInFlight == 0 && snapshot.items.contains(where: { $0.state == .updateAvailable })
    }

    private func wakePromptWaiter() {
        let waiter = promptWakeWaiter
        promptWakeWaiter = nil
        waiter?.resume()
    }

    package func decidePrompt() async {
        guard !promptDecided else { return }
        promptDecided = true
        guard defaults.string(forKey: Self.promptedVersionsKey) != bundledVersions else { return }
        await work.sleep(promptTiming.grace)
        if shouldShowPrompt {
            isPromptDue = true
            return
        }
        guard promptTiming.window > .zero else { return }
        promptWindowExpired = false
        let sleep = work.sleep
        let window = promptTiming.window
        let timeout = Task { @MainActor [weak self] in
            await sleep(window)
            guard !Task.isCancelled, let self else { return }
            self.promptWindowExpired = true
            self.wakePromptWaiter()
        }
        defer {
            timeout.cancel()
            promptWakeWaiter = nil
        }
        while !promptWindowExpired && !Task.isCancelled {
            if shouldShowPrompt {
                isPromptDue = true
                return
            }
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    if self.promptWindowExpired || Task.isCancelled {
                        continuation.resume()
                    } else {
                        self.promptWakeWaiter = continuation
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.wakePromptWaiter()
                }
            }
        }
        if shouldShowPrompt {
            isPromptDue = true
        }
    }

    /// A window put the prompt up. It is not shown again for the versions
    /// this app carries.
    package func promptDidShow() {
        isPromptDue = false
        defaults.set(bundledVersions, forKey: Self.promptedVersionsKey)
    }
}

extension HostUpdatesStore.Work {
    @MainActor
    package static func app(
        console: ConsoleStore,
        dialing: HostOnboardingDependencies = HostOnboardingDependencies(),
        helperDidChange: @escaping @MainActor @Sendable (HostMachine.ID, HostHelperReading?) -> Void = { _, _ in }
    ) -> Self {
        let runHelperUpdate: @MainActor @Sendable (Host, Bool, HostHelperReading?) async -> HostUpdatesStore.HelperOutcome = { [weak console] host, repairing, current in
            let machine = HostMachine.Connection(host)
            let store = HostHelperStore.dialing(
                host,
                dependencies: dialing,
                borrowConnection: { [weak console] in
                    await console?.liveHostHelperConnection(for: machine, preferring: host.id)
                })
            let updated = await store.updateInstalled(repairing: repairing, over: current)
            helperDidChange(machine, updated)
            switch store.reading {
            case .read(let reading):
                return HostUpdatesStore.HelperOutcome(readBack: reading, failure: store.failure)
            case .checking:
                return HostUpdatesStore.HelperOutcome(failure: store.failure)
            case .unavailable(let message):
                return HostUpdatesStore.HelperOutcome(failure: store.failure ?? message, isUncertain: true)
            }
        }
        return Self(
            readPlugin: { [weak console] id in
                guard let console else { return .unavailable }
                do {
                    let plugin = try await console.withNotificationTransport(for: id) {
                        try await $0.readHeelerPlugin()
                    }
                    return HeelerPluginStatus(.success(plugin))
                } catch {
                    return HeelerPluginStatus(.failure(error))
                }
            },
            readHelper: { [weak console] id in
                try? await console?.withNotificationFiles(for: id) { try await $0.readHostHelper() }
            },
            updatePlugin: { host in
                await HeelerPluginActionRunner(
                    host: host, connector: dialing.connector, knownHosts: dialing.knownHosts,
                    credentials: dialing.credentials
                ).update()
            },
            updateHelper: { host, repairing in
                await runHelperUpdate(host, repairing, nil)
            },
            updateHelperWithReading: { host, repairing, current in
                await runHelperUpdate(host, repairing, current)
            })
    }
}

extension HostHelperStore {
    package static func dialing(
        _ host: Host,
        dependencies: HostOnboardingDependencies,
        overlays: any OverlayRouteResolver = OverlayRouteDefaults.current(),
        borrowConnection: @escaping @Sendable () async -> (any HostHelperConnection)? = { nil }
    ) -> HostHelperStore {
        let connector = dependencies.connector
        let knownHosts = dependencies.knownHosts
        let credentials = dependencies.credentials
        return HostHelperStore(
            connect: {
                let policy = HostKeyPolicy(knownHosts: knownHosts) { _ in false }
                    .answeringKeyboardInteractive(hostName: host.displayName)
                let settings = SSHTransportSettings(
                    host: host, credentials: try credentials.credentials(for: host),
                    hostKeyPolicy: policy, overlays: overlays)
                if host.serverKind == .tmux {
                    return try await connector.connectTmux(settings: settings)
                }
                return try await connector.connectCore(settings: settings)
            },
            borrowConnection: borrowConnection,
            tmuxPaths: { host.storedTmuxPaths },
            rexSocket: { host.rexSocket })
    }
}
