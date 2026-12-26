import Foundation
import Testing

@testable import HeelerCore

@Suite("Diagnostics observability")
struct DiagnosticsObservabilityTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("heeler-diagnostics-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("ring buffer preserves chronological order and evicts oldest past capacity")
    func ringBufferOrderingAndEviction() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let buffer = DiagnosticsRingBuffer(capacity: 3)

        buffer.record(rawMessage: "event 1", at: base)
        buffer.record(rawMessage: "event 2", at: base.addingTimeInterval(1))
        buffer.record(rawMessage: "event 3", at: base.addingTimeInterval(2))
        #expect(buffer.count == 3)
        #expect(buffer.totalRecorded == 3)
        #expect(buffer.droppedCount == 0)
        #expect(buffer.snapshot().map(\.message) == ["event 1", "event 2", "event 3"])

        buffer.record(rawMessage: "event 4", at: base.addingTimeInterval(3))
        buffer.record(rawMessage: "event 5", at: base.addingTimeInterval(4))

        let events = buffer.snapshot()
        #expect(buffer.count == 3)
        #expect(buffer.totalRecorded == 5)
        #expect(buffer.droppedCount == 2)
        #expect(events.map(\.id) == [3, 4, 5])
        #expect(events.map(\.message) == ["event 3", "event 4", "event 5"])

        let text = buffer.formattedText()
        #expect(text.contains("#3 event 3"))
        #expect(text.contains("#5 event 5"))
        #expect(!text.contains("event 1"))

        buffer.clear()
        #expect(buffer.count == 0)
        #expect(buffer.totalRecorded == 0)
        #expect(buffer.droppedCount == 0)
        #expect(buffer.snapshot().isEmpty)
    }

    @Test("ring buffer handles concurrent writes safely")
    func ringBufferConcurrency() async {
        let buffer = DiagnosticsRingBuffer(capacity: 50)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<200 {
                group.addTask {
                    buffer.record(rawMessage: "exec failed: LIBSSH2_ERROR_TIMEOUT (-9) [waits=\(index)]")
                }
            }
        }
        #expect(buffer.count == 50)
        #expect(buffer.totalRecorded == 200)
        #expect(buffer.droppedCount == 150)
        let ids = buffer.snapshot().map(\.id)
        #expect(ids == ids.sorted())
        #expect(Set(ids).count == 50)
    }

    @Test("redactor strips hosts, IPs, overlays, socket paths, and keeps SSH telemetry")
    func redactorSSHMessages() {
        let handshake = SSHDiagnosticRedactor.redact(
            "handshake with prod-box.corp.example:2222 over overlay corp-prod-tailnet, key exchange failed: LIBSSH2_ERROR_TIMEOUT (-9) [negotiated_kex=curve25519-sha256; negotiated_hostkey=ssh-ed25519] [elapsed=1.234s; budget=10.000s; TCP connect=0.456s; last_result=-5; waits=4; last_wait=transport send admission]"
        )
        #expect(!handshake.contains("prod-box.corp.example"))
        #expect(!handshake.contains("corp-prod-tailnet"))
        #expect(handshake.contains("handshake with <redacted-host>:2222"))
        #expect(handshake.contains("over overlay <redacted-network>"))
        #expect(handshake.contains("LIBSSH2_ERROR_TIMEOUT (-9)"))
        #expect(handshake.contains("negotiated_kex=curve25519-sha256"))
        #expect(handshake.contains("negotiated_hostkey=ssh-ed25519"))
        #expect(handshake.contains("elapsed=1.234s"))
        #expect(handshake.contains("budget=10.000s"))
        #expect(handshake.contains("last_result=-5"))
        #expect(handshake.contains("waits=4"))
        #expect(handshake.contains("last_wait=transport send admission"))

        let jumpHost = SSHDiagnosticRedactor.redact(
            "handshake with 10.20.30.40:22 over the Jump Host transport [attempt=1/3; can_redial=true] failed in key exchange, redialling"
        )
        #expect(!jumpHost.contains("10.20.30.40"))
        #expect(jumpHost.contains("over the Jump Host transport"))
        #expect(jumpHost.contains("attempt=1/3"))
        #expect(jumpHost.contains("can_redial=true"))

        let directTCPIP = SSHDiagnosticRedactor.redact(
            "direct-tcpip stream open to [2001:db8::42]:22 timed out [elapsed=5.000s; waits=2; last_wait=socket read]"
        )
        #expect(!directTCPIP.contains("2001:db8::42"))
        #expect(directTCPIP.contains("direct-tcpip stream open to <redacted-host>:22"))
        #expect(directTCPIP.contains("elapsed=5.000s"))

        let streamLocal = SSHDiagnosticRedactor.redact(
            "stream-local exchange on /Users/alice/.herdr/herdr.sock failed: errno 60 (Operation timed out) after 1024 bytes to the Host and 512 bytes from it"
        )
        #expect(!streamLocal.contains("alice"))
        #expect(!streamLocal.contains("herdr.sock"))
        #expect(streamLocal.contains("stream-local exchange on <redacted-path>"))
        #expect(streamLocal.contains("errno 60"))
        #expect(streamLocal.contains("after 1024 bytes to the Host and 512 bytes from it"))
    }

    @Test("redactor strips host commands, credentials, tokens, keys, and file paths")
    func redactorCredentialsAndCommands() {
        let expiredCommand = SSHDiagnosticRedactor.redact(
            "Host command budget 10.0 seconds expired: ssh -i ~/.ssh/id_ed25519 alice@prod.internal curl -H 'Authorization: Bearer sk-live-secret999999999'"
        )
        #expect(expiredCommand == "Host command budget 10.0 seconds expired: <redacted-command>")

        let creds = SSHDiagnosticRedactor.redact(
            "auth failed for user=alice username: bob passphrase=\"my secret\" password='hunter2' token=ghp_1234567890abcdefghij api_key=tskey-auth-1234567890 key=~/.ssh/id_ed25519 path=/var/mobile/Containers/secret.key win=C:\\Users\\alice\\id_rsa"
        )
        #expect(!creds.contains("alice"))
        #expect(!creds.contains("bob"))
        #expect(!creds.contains("my secret"))
        #expect(!creds.contains("hunter2"))
        #expect(!creds.contains("ghp_1234567890abcdefghij"))
        #expect(!creds.contains("tskey-auth-1234567890"))
        #expect(!creds.contains("id_ed25519"))
        #expect(!creds.contains("secret.key"))
        #expect(!creds.contains("id_rsa"))

        let pemHeader = "-----BEGIN " + "OPENSSH " + "PRIVATE KEY-----"
        let pemFooter = "-----END " + "OPENSSH " + "PRIVATE KEY-----"
        let pem = SSHDiagnosticRedactor.redact("loaded \(pemHeader)\nabc123\n\(pemFooter) and ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMockKeyPayload123456 alice@laptop")
        #expect(!pem.contains("abc123"))
        #expect(!pem.contains("AAAAC3NzaC1lZDI1NTE5"))
        #expect(!pem.contains("alice@laptop"))
        #expect(pem.contains("<redacted-key>"))

        let longMessage = String(repeating: "a", count: 500)
        let truncated = SSHDiagnosticRedactor.redact(longMessage, maxLength: 64)
        #expect(truncated.count <= 64)
        #expect(truncated.hasSuffix("...<truncated>"))
    }

    @Test("MetricKit payload store persists, deduplicates, redacts, caps, and evicts")
    func metricKitPayloadStoreLifecycle() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let store = MetricKitPayloadStore(
            directory: dir,
            maxPayloads: 3,
            maxPayloadBytes: 2048,
            maxTotalBytes: 4096,
            now: { base }
        )

        let payload1 = Data(#"{"crashDiagnostics":[{"path":"/Users/alice/app","signal":11}]}"#.utf8)
        let first = try #require(
            store.record(
                kind: .diagnostic,
                data: payload1,
                periodStart: base.addingTimeInterval(-3600),
                periodEnd: base)
        )
        #expect(!first.payloadJSON.contains("alice"))
        #expect(first.payloadJSON.contains("<redacted-path>"))
        #expect((try? JSONSerialization.jsonObject(with: Data(first.payloadJSON.utf8))) != nil)

        let duplicate = try #require(
            store.record(
                kind: .diagnostic,
                data: payload1,
                periodStart: base.addingTimeInterval(-3600),
                periodEnd: base)
        )
        #expect(duplicate.id == first.id)
        #expect(store.stats().count == 1)

        for idx in 2...5 {
            let data = Data("{\"metricIndex\":\(idx)}".utf8)
            _ = store.record(kind: .metric, data: data)
        }

        let reloadedStore = MetricKitPayloadStore(directory: dir, maxPayloads: 3)
        let loaded = reloadedStore.loadAll()
        #expect(loaded.count == 3)
        #expect(loaded.map(\.payloadJSON) == [
            #"{"metricIndex":3}"#,
            #"{"metricIndex":4}"#,
            #"{"metricIndex":5}"#,
        ])

        let oversized = Data(
            ("{\"huge\":\"" + String(repeating: "x", count: 5000) + "\",\"extra\":1}").utf8
        )
        let capped = try #require(store.record(kind: .diagnostic, data: oversized))
        let cappedObject = try #require(
            JSONSerialization.jsonObject(with: Data(capped.payloadJSON.utf8)) as? [String: Any]
        )
        #expect(cappedObject["truncated"] as? Bool == true)
        #expect(cappedObject["originalBytes"] as? Int == oversized.count)
        #expect((cappedObject["topLevelKeys"] as? [String]) == ["extra", "huge"])

        let corruptURL = dir.appendingPathComponent("0000000000000000-corrupt.json")
        try Data("not-json".utf8).write(to: corruptURL)
        #expect(store.loadAll().count == 3)
        #expect(!FileManager.default.fileExists(atPath: corruptURL.path))

        store.clear()
        #expect(store.stats() == MetricKitStoreStats(count: 0, totalBytes: 0))
        #expect(store.loadAll().isEmpty)
    }

    @Test("MetricKit payload store enforces total byte budget")
    func metricKitPayloadStoreTotalByteCap() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = MetricKitPayloadStore(
            directory: dir,
            maxPayloads: 10,
            maxPayloadBytes: 1500,
            maxTotalBytes: 2200
        )

        for idx in 1...4 {
            let body = String(repeating: "\(idx)", count: 800)
            let data = Data("{\"id\":\(idx),\"blob\":\"\(body)\"}".utf8)
            _ = store.record(kind: .diagnostic, data: data)
        }

        let stats = store.stats()
        #expect(stats.count <= 2)
        #expect(stats.totalBytes <= 2200)
    }

    @Test("export bundle serializes redacted SSH events, MetricKit payloads, and app metadata")
    func exportBundleSerialization() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fixedDate = Date(timeIntervalSince1970: 1_733_652_228)
        let ring = DiagnosticsRingBuffer(capacity: 10, now: { fixedDate })
        ring.record(
            rawMessage: "handshake with secret.host.local:22 failed: LIBSSH2_ERROR_TIMEOUT (-9) [elapsed=2.500s; waits=3]",
            at: fixedDate
        )

        let metricStore = MetricKitPayloadStore(directory: dir, now: { fixedDate })
        _ = metricStore.record(
            kind: .diagnostic,
            data: Data(#"{"hangDiagnostics":[{"duration":"250ms"}]}"#.utf8),
            periodStart: fixedDate.addingTimeInterval(-60),
            periodEnd: fixedDate
        )

        let metadata = DiagnosticsExportBundle.AppMetadata(
            version: "0.1.18",
            build: "43",
            osVersion: "18.2",
            deviceModel: "iPhone",
            configuration: "release"
        )
        let latencyStore = HostLatencySampleStore(now: { fixedDate })
        latencyStore.record(.milliseconds(1_226), routeID: nil, routes: [])
        latencyStore.record(.milliseconds(15_000), routeID: nil, routes: [], timedOut: true)
        let bundle = DiagnosticsExportBundle.capture(
            ringBuffer: ring,
            metricStore: metricStore,
            latencyStore: latencyStore,
            app: metadata,
            exportedAt: fixedDate
        )

        let encoded = try bundle.encodeJSON(prettyPrinted: true)
        let jsonText = try #require(String(data: encoded, encoding: .utf8))
        #expect(!jsonText.contains("secret.host.local"))
        #expect(jsonText.contains("<redacted-host>:22"))
        #expect(jsonText.contains("LIBSSH2_ERROR_TIMEOUT (-9)"))
        #expect(jsonText.contains("hangDiagnostics"))

        let decoded = try DiagnosticsExportBundle.decodeJSON(encoded)
        #expect(decoded == bundle)
        #expect(decoded.schemaVersion == DiagnosticsExportBundle.currentSchemaVersion)
        #expect(decoded.sshDiagnostics.retainedCount == 1)
        #expect(decoded.metricKit.retainedCount == 1)
        #expect(decoded.app == metadata)

        let summary = bundle.formattedTextSummary()
        #expect(summary.contains("App: 0.1.18 (43) [release]"))
        #expect(summary.contains("SSH Events: 1 retained"))
        #expect(summary.contains("MetricKit Payloads: 1 retained"))
        #expect(summary.contains("unknown launch: count 1, median 1226 ms"))
        #expect(summary.contains("max 1226 ms, timed out 1"))
        #expect(decoded.latency?.samples.map(\.timedOut) == [nil, true])
        #expect(!summary.contains("secret.host.local"))

        let filename = DiagnosticsExportBundle.suggestedFilename(at: fixedDate)
        #expect(filename == "heeler-diagnostics-20241208-100348Z.json")
    }

    @Test("export summary lists only the timeout count for a group without latencies")
    func exportSummaryForTimeoutsOnly() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fixedDate = Date(timeIntervalSince1970: 1_733_652_228)
        let latencyStore = HostLatencySampleStore(now: { fixedDate })
        latencyStore.record(.milliseconds(31_000), routeID: nil, routes: [], timedOut: true)
        latencyStore.record(.milliseconds(46_000), routeID: nil, routes: [], timedOut: true)
        let bundle = DiagnosticsExportBundle.capture(
            ringBuffer: DiagnosticsRingBuffer(capacity: 10, now: { fixedDate }),
            metricStore: MetricKitPayloadStore(directory: dir, now: { fixedDate }),
            latencyStore: latencyStore,
            app: DiagnosticsExportBundle.AppMetadata(
                version: "0.1.18",
                build: "43",
                osVersion: "18.2",
                deviceModel: "iPhone",
                configuration: "release"
            ),
            exportedAt: fixedDate
        )

        let lines = bundle.formattedTextSummary().split(separator: "\n").map(String.init)
        #expect(lines.contains("Latency Samples: 2 retained"))
        #expect(lines.contains("unknown launch: timed out 2"))
        #expect(!lines.contains { $0.contains("median") })
        #expect(bundle.latency?.summaries.map(\.count) == [0])
    }
}
