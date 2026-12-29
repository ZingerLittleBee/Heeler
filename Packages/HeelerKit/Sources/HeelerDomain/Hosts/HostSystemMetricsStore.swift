import Foundation
import Observation
import HeelerCore

@MainActor
@Observable
package final class HostSystemMetricsStore {
    private struct Sample {
        let metrics: HostSystemMetrics
        let connection: UInt64
        let readAt: ContinuousClock.Instant
    }

    package static let interval: Duration = .seconds(10)
    package static let shelfLife: Duration = .seconds(30)

    private var samples: [Host.ID: Sample] = [:]
    @ObservationIgnored private var targets: [HostMachine.ID: Host.ID] = [:]
    @ObservationIgnored private var inFlight: Set<HostMachine.ID> = []
    @ObservationIgnored private var isSampling = false
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private let connection: @MainActor @Sendable (Host.ID) -> UInt64?
    @ObservationIgnored private let read: @MainActor @Sendable (Host.ID) async throws -> HostSystemMetrics

    package init(
        connection: @escaping @MainActor @Sendable (Host.ID) -> UInt64?,
        read: @escaping @MainActor @Sendable (Host.ID) async throws -> HostSystemMetrics
    ) {
        self.connection = connection
        self.read = read
    }

    package convenience init(console: ConsoleStore) {
        self.init(
            connection: { console.hostConnectionGenerations[$0] },
            read: { try await console.readHostSystemMetrics(for: $0) })
    }

    package var readings: [Host.ID: HostSystemMetrics] {
        samples.reduce(into: [:]) { readings, entry in
            if connection(entry.key) == entry.value.connection {
                readings[entry.key] = entry.value.metrics
            }
        }
    }

    package static func targets(
        in machines: [HostMachine], statuses: [Host.ID: EventsSessionStatus]
    ) -> [HostMachine.ID: Host.ID] {
        machines.reduce(into: [:]) { targets, machine in
            if let record = machine.servers.first(where: { $0.usesSSH && statuses[$0.id] == .connected }) {
                targets[machine.id] = record.id
            }
        }
    }

    package func setTargets(_ targets: [HostMachine.ID: Host.ID]) {
        let previous = self.targets
        self.targets = targets
        let kept = Set(targets.values)
        for record in samples.keys.filter({ !kept.contains($0) }) {
            samples[record] = nil
        }
        guard isSampling else { return }
        for (machine, record) in targets where previous[machine] != record {
            readIfIdle(machine, through: record)
        }
    }

    package func setSampling(_ sampling: Bool) {
        guard sampling != isSampling else { return }
        isSampling = sampling
        ticker?.cancel()
        ticker = nil
        guard sampling else { return }
        tick()
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: HostSystemMetricsStore.interval)
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        let now = ContinuousClock.now
        for record in samples.filter({ now - $0.value.readAt > Self.shelfLife }).keys {
            samples[record] = nil
        }
        for (machine, record) in targets {
            readIfIdle(machine, through: record)
        }
    }

    private func readIfIdle(_ machine: HostMachine.ID, through record: Host.ID) {
        guard !inFlight.contains(machine), let generation = connection(record) else { return }
        inFlight.insert(machine)
        Task { @MainActor [weak self, read] in
            let metrics = try? await read(record)
            self?.finish(machine, through: record, on: generation, with: metrics)
        }
    }

    private func finish(
        _ machine: HostMachine.ID, through record: Host.ID, on generation: UInt64, with metrics: HostSystemMetrics?
    ) {
        inFlight.remove(machine)
        guard let metrics, !metrics.isEmpty else {
            if samples[record] != nil { samples[record] = nil }
            return
        }
        guard targets[machine] == record, connection(record) == generation else { return }
        samples[record] = Sample(metrics: metrics, connection: generation, readAt: ContinuousClock.now)
    }
}
