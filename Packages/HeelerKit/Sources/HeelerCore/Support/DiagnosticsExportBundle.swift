import Foundation
#if canImport(UIKit)
import UIKit
#endif

package struct DiagnosticsExportBundle: Codable, Sendable, Equatable {
    package struct AppMetadata: Codable, Sendable, Equatable {
        package let version: String
        package let build: String
        package let osVersion: String
        package let deviceModel: String
        package let configuration: String

        package init(
            version: String,
            build: String,
            osVersion: String,
            deviceModel: String,
            configuration: String
        ) {
            self.version = version
            self.build = build
            self.osVersion = osVersion
            self.deviceModel = deviceModel
            self.configuration = configuration
        }

        @MainActor
        package static func current(bundle: Bundle = .main) -> AppMetadata {
            let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
            let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
            #if canImport(UIKit)
            let osVersion = UIDevice.current.systemVersion
            let deviceModel = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? UIDevice.current.model
            #else
            let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
            let deviceModel = "macOS"
            #endif
            #if DEBUG
            let configuration = "debug"
            #else
            let configuration = "release"
            #endif
            return AppMetadata(
                version: version,
                build: build,
                osVersion: osVersion,
                deviceModel: deviceModel,
                configuration: configuration)
        }
    }

    package struct SSHSection: Codable, Sendable, Equatable {
        package let capacity: Int
        package let retainedCount: Int
        package let totalRecorded: UInt64
        package let droppedCount: UInt64
        package let events: [SSHDiagnosticEvent]

        package init(
            capacity: Int,
            retainedCount: Int,
            totalRecorded: UInt64,
            droppedCount: UInt64,
            events: [SSHDiagnosticEvent]
        ) {
            self.capacity = capacity
            self.retainedCount = retainedCount
            self.totalRecorded = totalRecorded
            self.droppedCount = droppedCount
            self.events = events
        }
    }

    package struct MetricKitSection: Codable, Sendable, Equatable {
        package let maxPayloads: Int
        package let retainedCount: Int
        package let totalBytes: Int
        package let payloads: [MetricKitPayloadRecord]

        package init(
            maxPayloads: Int,
            retainedCount: Int,
            totalBytes: Int,
            payloads: [MetricKitPayloadRecord]
        ) {
            self.maxPayloads = maxPayloads
            self.retainedCount = retainedCount
            self.totalBytes = totalBytes
            self.payloads = payloads
        }
    }

    package struct LatencySection: Codable, Sendable, Equatable {
        package let capacity: Int
        package let retainedCount: Int
        package let summaries: [HostLatencySummary]
        package let samples: [HostLatencySample]
    }

    package static let currentSchemaVersion = 1

    package let schemaVersion: Int
    package let exportedAt: Date
    package let app: AppMetadata
    package let sshDiagnostics: SSHSection
    package let metricKit: MetricKitSection
    package let latency: LatencySection?

    package init(
        schemaVersion: Int = DiagnosticsExportBundle.currentSchemaVersion,
        exportedAt: Date,
        app: AppMetadata,
        sshDiagnostics: SSHSection,
        metricKit: MetricKitSection,
        latency: LatencySection? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.app = app
        self.sshDiagnostics = sshDiagnostics
        self.metricKit = metricKit
        self.latency = latency
    }

    package static func capture(
        ringBuffer: DiagnosticsRingBuffer = .shared,
        metricStore: MetricKitPayloadStore = .shared,
        latencyStore: HostLatencySampleStore = .shared,
        app: AppMetadata,
        exportedAt: Date = Date()
    ) -> DiagnosticsExportBundle {
        let events = ringBuffer.snapshot()
        let stats = metricStore.stats()
        let payloads = metricStore.loadAll()
        let samples = latencyStore.snapshot()
        return DiagnosticsExportBundle(
            exportedAt: exportedAt,
            app: app,
            sshDiagnostics: SSHSection(
                capacity: ringBuffer.capacity,
                retainedCount: events.count,
                totalRecorded: ringBuffer.totalRecorded,
                droppedCount: ringBuffer.droppedCount,
                events: events),
            metricKit: MetricKitSection(
                maxPayloads: metricStore.maxPayloads,
                retainedCount: payloads.count,
                totalBytes: stats.totalBytes,
                payloads: payloads),
            latency: LatencySection(
                capacity: latencyStore.capacity,
                retainedCount: samples.count,
                summaries: HostLatencySummary.summarize(samples),
                samples: samples))
    }

    package func encodeJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    package static func suggestedFilename(at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "heeler-diagnostics-\(formatter.string(from: date))Z.json"
    }
}
