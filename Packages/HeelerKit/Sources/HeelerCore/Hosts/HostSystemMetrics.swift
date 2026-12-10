import Foundation

package struct HostSystemMetrics: Equatable, Sendable {
    package var cpu: Double?
    package var memory: Double?
    package var disk: Double?

    package init(cpu: Double? = nil, memory: Double? = nil, disk: Double? = nil) {
        self.cpu = cpu
        self.memory = memory
        self.disk = disk
    }

    package var isEmpty: Bool { cpu == nil && memory == nil && disk == nil }
}

package protocol HostSystemMetricsReading: Sendable {
    func readHostSystemMetrics() async throws -> HostSystemMetrics
}

package extension HostSystemMetricsReading {
    func readHostSystemMetrics() async throws -> HostSystemMetrics {
        HostSystemMetrics()
    }
}
