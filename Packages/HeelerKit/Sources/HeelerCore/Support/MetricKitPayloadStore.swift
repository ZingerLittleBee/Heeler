import CryptoKit
import Foundation
import Synchronization
#if canImport(MetricKit)
import MetricKit
#endif

package enum MetricKitPayloadKind: String, Codable, Sendable, Equatable {
    case diagnostic
    case metric
}

package struct MetricKitPayloadRecord: Codable, Sendable, Equatable, Identifiable {
    package let id: String
    package let kind: MetricKitPayloadKind
    package let capturedAt: Date
    package let periodStart: Date?
    package let periodEnd: Date?
    package let byteCount: Int
    package let payloadJSON: String
    package let fingerprint: String

    package init(
        id: String,
        kind: MetricKitPayloadKind,
        capturedAt: Date,
        periodStart: Date?,
        periodEnd: Date?,
        byteCount: Int,
        payloadJSON: String,
        fingerprint: String
    ) {
        self.id = id
        self.kind = kind
        self.capturedAt = capturedAt
        self.periodStart = periodStart
        self.periodEnd = periodEnd
        self.byteCount = byteCount
        self.payloadJSON = payloadJSON
        self.fingerprint = fingerprint
    }
}

package struct MetricKitStoreStats: Sendable, Equatable {
    package let count: Int
    package let totalBytes: Int

    package init(count: Int, totalBytes: Int) {
        self.count = count
        self.totalBytes = totalBytes
    }
}

package final class MetricKitPayloadStore: Sendable {
    package static let defaultMaxPayloads = 10
    package static let defaultMaxPayloadBytes = 256 * 1024
    package static let defaultMaxTotalBytes = 1024 * 1024

    package static let shared = MetricKitPayloadStore()

    package let maxPayloads: Int
    package let maxPayloadBytes: Int
    package let maxTotalBytes: Int

    private let directory: URL?
    private let lock = Mutex<UInt64>(0)
    private let now: @Sendable () -> Date

    package init(
        directory: URL? = MetricKitPayloadStore.defaultDirectory(),
        maxPayloads: Int = MetricKitPayloadStore.defaultMaxPayloads,
        maxPayloadBytes: Int = MetricKitPayloadStore.defaultMaxPayloadBytes,
        maxTotalBytes: Int = MetricKitPayloadStore.defaultMaxTotalBytes,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.directory = directory
        self.maxPayloads = max(1, maxPayloads)
        self.maxPayloadBytes = max(1024, maxPayloadBytes)
        self.maxTotalBytes = max(self.maxPayloadBytes, maxTotalBytes)
        self.now = now
    }

    package static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Diagnostics", isDirectory: true)
            .appendingPathComponent("MetricKit", isDirectory: true)
    }

    @discardableResult
    package func record(
        kind: MetricKitPayloadKind,
        data: Data,
        periodStart: Date? = nil,
        periodEnd: Date? = nil
    ) -> MetricKitPayloadRecord? {
        guard let directory else { return nil }
        let maxBytes = maxPayloadBytes
        let normalized = Self.onLargeStack { Self.normalizePayload(data, maxBytes: maxBytes) }
            ?? Self.truncatedPayload()
        let capturedAt = now()
        let fingerprint = Self.makeFingerprint(
            kind: kind,
            periodStart: periodStart,
            periodEnd: periodEnd,
            payloadJSON: normalized.jsonString)

        return lock.withLock { sequence in
            let fileManager = FileManager.default
            guard Self.prepareDirectory(directory, fileManager: fileManager) else { return nil }

            let existing = Self.readEntries(in: directory, fileManager: fileManager)
            if let duplicate = existing.first(where: { $0.record.fingerprint == fingerprint }) {
                return duplicate.record
            }

            sequence &+= 1
            let millis = Int64((capturedAt.timeIntervalSince1970 * 1000).rounded())
            let id = String(format: "%016lld-%06llu-%@", millis, sequence, UUID().uuidString.lowercased())
            let record = MetricKitPayloadRecord(
                id: id,
                kind: kind,
                capturedAt: capturedAt,
                periodStart: periodStart,
                periodEnd: periodEnd,
                byteCount: normalized.byteCount,
                payloadJSON: normalized.jsonString,
                fingerprint: fingerprint)

            let encoder = Self.makeEncoder()
            guard let encoded = try? encoder.encode(record) else { return nil }
            let fileURL = directory.appendingPathComponent("\(id).json")
            do {
                try Self.writeProtected(encoded, to: fileURL)
            } catch {
                try? fileManager.removeItem(at: fileURL)
                return nil
            }

            Self.evictIfNeeded(
                in: directory,
                fileManager: fileManager,
                maxPayloads: maxPayloads,
                maxTotalBytes: maxTotalBytes)
            return record
        }
    }

    package func loadAll() -> [MetricKitPayloadRecord] {
        guard let directory else { return [] }
        return lock.withLock { _ in
            Self.readEntries(in: directory, fileManager: FileManager.default).map(\.record)
        }
    }

    package func stats() -> MetricKitStoreStats {
        guard let directory else { return MetricKitStoreStats(count: 0, totalBytes: 0) }
        return lock.withLock { _ in
            let entries = Self.readEntries(in: directory, fileManager: FileManager.default)
            let total = entries.reduce(0) { $0 + $1.fileSize }
            return MetricKitStoreStats(count: entries.count, totalBytes: total)
        }
    }

    package func clear() {
        guard let directory else { return }
        lock.withLock { _ in
            let fileManager = FileManager.default
            let urls = (try? fileManager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil)) ?? []
            for url in urls {
                try? fileManager.removeItem(at: url)
            }
        }
    }

    private struct StoredEntry {
        let url: URL
        let fileSize: Int
        let record: MetricKitPayloadRecord
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func prepareDirectory(_ directory: URL, fileManager: FileManager) -> Bool {
        do {
            #if os(iOS)
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            #else
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            #endif
            var mutableURL = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? mutableURL.setResourceValues(values)
            return true
        } catch {
            return false
        }
    }

    private static func writeProtected(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: [.atomic])
        #endif
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }

    private static func readEntries(in directory: URL, fileManager: FileManager) -> [StoredEntry] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey])
        else {
            return []
        }
        let decoder = makeDecoder()
        let jsonURLs = urls
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var entries: [StoredEntry] = []
        entries.reserveCapacity(jsonURLs.count)
        for url in jsonURLs {
            guard let data = try? Data(contentsOf: url),
                  let record = try? decoder.decode(MetricKitPayloadRecord.self, from: data)
            else {
                try? fileManager.removeItem(at: url)
                continue
            }
            entries.append(StoredEntry(url: url, fileSize: data.count, record: record))
        }
        return entries
    }

    private static func evictIfNeeded(
        in directory: URL,
        fileManager: FileManager,
        maxPayloads: Int,
        maxTotalBytes: Int
    ) {
        var entries = readEntries(in: directory, fileManager: fileManager)
        var totalBytes = entries.reduce(0) { $0 + $1.fileSize }
        while entries.count > maxPayloads || (entries.count > 1 && totalBytes > maxTotalBytes) {
            let oldest = entries.removeFirst()
            totalBytes -= oldest.fileSize
            try? fileManager.removeItem(at: oldest.url)
        }
    }

    private static let largeStackSize = 16 * 1024 * 1024

    private final class LargeStackResult<Value: Sendable>: Sendable {
        let value = Mutex<Value?>(nil)
    }

    private static func onLargeStack<Value: Sendable>(_ work: @escaping @Sendable () -> Value) -> Value? {
        let result = LargeStackResult<Value>()
        let finished = DispatchSemaphore(value: 0)
        let thread = Thread {
            let value = work()
            result.value.withLock { $0 = value }
            finished.signal()
        }
        thread.name = "dev.bybee.heeler.metrickit-payload"
        thread.stackSize = largeStackSize
        thread.start()
        finished.wait()
        return result.value.withLock { $0 }
    }

    private static func truncatedPayload() -> (jsonString: String, byteCount: Int) {
        let text = "{\"truncated\":true}"
        return (text, text.utf8.count)
    }

    private static func normalizePayload(_ data: Data, maxBytes: Int) -> (jsonString: String, byteCount: Int) {
        let redactedData = SSHDiagnosticRedactor.redactJSONData(data)
        if let redactedData,
           redactedData.count <= maxBytes,
           let text = String(data: redactedData, encoding: .utf8)
        {
            return (text, redactedData.count)
        }

        var topLevelKeys: [String] = []
        if let redactedData,
           let object = try? JSONSerialization.jsonObject(with: redactedData) as? [String: Any]
        {
            topLevelKeys = object.keys.sorted()
        }
        var summary: [String: Any] = [
            "originalBytes": data.count,
            "topLevelKeys": topLevelKeys,
            "truncated": true,
        ]
        if let redactedData {
            let previewBudget = max(128, min(512, maxBytes / 4))
            let rawText = String(decoding: redactedData.prefix(previewBudget), as: UTF8.self)
            summary["preview"] = SSHDiagnosticRedactor.redact(rawText, maxLength: previewBudget)
        }
        if let summaryData = try? JSONSerialization.data(
            withJSONObject: summary, options: [.sortedKeys, .withoutEscapingSlashes]),
           let summaryText = String(data: summaryData, encoding: .utf8)
        {
            return (summaryText, summaryData.count)
        }
        return truncatedPayload()
    }

    private static func makeFingerprint(
        kind: MetricKitPayloadKind,
        periodStart: Date?,
        periodEnd: Date?,
        payloadJSON: String
    ) -> String {
        var material = kind.rawValue
        material.append("|")
        material.append(periodStart.map { String(Int64($0.timeIntervalSince1970)) } ?? "")
        material.append("|")
        material.append(periodEnd.map { String(Int64($0.timeIntervalSince1970)) } ?? "")
        material.append("|")
        material.append(payloadJSON)
        let digest = SHA256.hash(data: Data(material.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

#if canImport(MetricKit)
@MainActor
package final class MetricKitDiagnosticsSubscriber: NSObject, MXMetricManagerSubscriber {
    package static let shared = MetricKitDiagnosticsSubscriber()

    private nonisolated let store: MetricKitPayloadStore
    private var isStarted = false

    package init(store: MetricKitPayloadStore = .shared) {
        self.store = store
        super.init()
    }

    package func start() {
        guard !isStarted else { return }
        isStarted = true
        MXMetricManager.shared.add(self)
    }

    package func stop() {
        guard isStarted else { return }
        isStarted = false
        MXMetricManager.shared.remove(self)
    }

    package nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            store.record(
                kind: .metric,
                data: payload.jsonRepresentation(),
                periodStart: payload.timeStampBegin,
                periodEnd: payload.timeStampEnd)
        }
    }

    package nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            store.record(
                kind: .diagnostic,
                data: payload.jsonRepresentation(),
                periodStart: payload.timeStampBegin,
                periodEnd: payload.timeStampEnd)
        }
    }
}
#endif
