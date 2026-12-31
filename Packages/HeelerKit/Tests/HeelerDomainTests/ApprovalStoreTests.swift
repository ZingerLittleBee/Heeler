import CryptoKit
import Foundation
import HeelerExtensionCore
import Synchronization
import Testing

@testable import HeelerCore
@testable import HeelerDomain

private struct TestKeys: ApprovalKeyProvider {
    var failure: ApprovalKeyError?

    func makeKey() throws -> (stored: Data, publicKey: P256.KeyAgreement.PublicKey) {
        let key = P256.KeyAgreement.PrivateKey()
        return (key.rawRepresentation, key.publicKey)
    }

    func key(stored: Data, reason: String) throws -> any ApprovalKeyAgreement {
        if let failure { throw failure }
        return SoftwareApprovalKey(key: try .init(rawRepresentation: stored))
    }
}

private final class TestTool: Sendable {
    let signer = Curve25519.Signing.PrivateKey()
    let reply = P256.KeyAgreement.PrivateKey()
    let id = String(repeating: "5e", count: 32)
    let files = Mutex<[String: Data]>([:])
    let isReachable = Mutex(true)
    let sent = Mutex<[String]>([])
    let extra = Mutex<[String]>([])
    let outcome = Mutex("HEELER_APPROVAL_DONE\n")
    let opening = Mutex(Data(repeating: 2, count: 32))
    let looks = Mutex(0)
    let signals = Mutex(false)

    func run(_ script: Data) throws -> String {
        guard isReachable.withLock({ $0 }) else { throw CancellationError() }
        let text = String(decoding: script, as: UTF8.self)
        for kind in ["request", "pair"] where script == ApprovalMailbox.listScript(.init(rawValue: kind)!) {
            if kind == "request" { looks.withLock { $0 += 1 } }
            let mark = signals.withLock { $0 } ? "HEELER_APPROVAL_SIGNALS\n" : ""
            guard let file = files.withLock({ $0[kind] }) else { return mark }
            return mark + (["HEELER_APPROVAL \(id) \(file.base64EncodedString())"] + extra.withLock { $0 }).joined(separator: "\n")
        }
        sent.withLock { $0.append(text) }
        if files.withLock({ $0["pair"] != nil }) { try offer(until: 1_800_000_300, opened: true) }
        return files.withLock { $0.isEmpty } ? "HEELER_APPROVAL_GONE\n" : outcome.withLock { $0 }
    }

    func offer(until: Int64, opened: Bool = false) throws {
        let commit = SHA256.hash(data: Data("heeler approval pair commit 1\n".utf8) + Data(repeating: 2, count: 32))
        var object: [String: Any] = [
            "v": 1, "id": id, "name": "agent-keys", "tool": signer.publicKey.rawRepresentation.approvalBase64,
            "commit": Data(commit).approvalBase64, "until": until,
        ]
        if opened { object["open"] = opening.withLock { $0.approvalBase64 } }
        let file = try JSONSerialization.data(withJSONObject: object)
        files.withLock { $0 = ["pair": file] }
    }

    func ask(
        phone: P256.KeyAgreement.PublicKey, until: Int64, by key: Curve25519.Signing.PrivateKey? = nil,
        also other: String? = nil
    ) throws {
        if let other {
            let file = try request(other, phone: phone, until: until + 1, by: key)
            extra.withLock { $0 = ["HEELER_APPROVAL \(other) \(file.base64EncodedString())"] }
        }
        let file = try request(id, phone: phone, until: until, by: key)
        files.withLock { $0 = ["request": file] }
    }

    private func request(
        _ id: String, phone: P256.KeyAgreement.PublicKey, until: Int64, by key: Curve25519.Signing.PrivateKey?
    ) throws -> Data {
        let body = String(decoding: try JSONSerialization.data(withJSONObject: [
            "id": id, "text": "Use test/key", "until": until,
            "reply": reply.publicKey.x963Representation.approvalBase64,
        ] as [String: Any]), as: UTF8.self)
        let box = try ApprovalSeal.seal(
            JSONEncoder().encode([
                "secret": "made-up", "tool": signer.publicKey.rawRepresentation.approvalBase64,
            ]), to: phone, purpose: .box)
        let signature = try (key ?? signer).signature(for: Data("heeler approval request 1\n\(body)".utf8))
        return try JSONSerialization.data(withJSONObject: [
            "v": 1, "body": body, "sig": signature.approvalBase64, "box": box.approvalBase64,
        ] as [String: Any])
    }
}

@MainActor
struct ApprovalStoreTests {
    private let tool = TestTool()
    private let hostID = UUID()
    private let saved = ApprovalPairingStore(secrets: VolatileSecretStore())

    private func store(_ keys: TestKeys = TestKeys(), at date: Date? = nil) -> ApprovalStore {
        let tool = tool
        let date = date ?? Date(timeIntervalSince1970: 1_800_000_000)
        return ApprovalStore(hostID: hostID, store: saved, keys: keys, now: { date }, run: { script, _ in try tool.run(script) })
    }

    private func pair() async throws -> P256.KeyAgreement.PublicKey {
        try tool.offer(until: 1_800_000_300)
        let store = store()
        await store.findOffer()
        await store.sendOffer()
        await store.findOffer()
        try store.keepOffer()
        let pairing = try #require(try saved.pairings(on: hostID).first)
        return try P256.KeyAgreement.PrivateKey(rawRepresentation: pairing.key).publicKey
    }

    @Test func pairingIsKeptOnlyOnceTheUserHasCompared() async throws {
        try tool.offer(until: 1_800_000_300)
        let store = store()
        await store.findOffer()
        #expect(store.offer != nil && store.offer?.number == nil)
        try store.keepOffer()
        #expect(store.pairings.isEmpty)
        await store.sendOffer()
        #expect(store.offer?.isSent == true && store.offer?.number == nil)
        try store.keepOffer()
        #expect(store.pairings.isEmpty)
        await store.findOffer()
        #expect(store.offer?.number?.count == 19)
        #expect(try saved.pairings(on: hostID).isEmpty)
        try store.keepOffer()
        #expect(store.pairings.map(\.name) == ["agent-keys"])
        #expect(try saved.pairings(on: UUID()).isEmpty)
    }

    @Test func anotherServerOnTheSameHostUsesTheSamePairing() async throws {
        let phone = try await pair()
        try tool.ask(phone: phone, until: 1_800_000_600)
        let tool = tool
        let first = hostID
        let second = UUID()
        let other = ApprovalStore(
            hostID: second, hostIDs: { [first, second] }, store: saved, keys: TestKeys(),
            now: { Date(timeIntervalSince1970: 1_800_000_000) }, run: { script, _ in try tool.run(script) })
        await other.refresh()
        #expect(other.pending.count == 1)
        try saved.retainHosts([first]) { _ in nil }
        #expect(try saved.pairings(on: first).count == 1)
        try saved.retainHosts([second]) { $0 == first ? second : nil }
        #expect(try saved.pairings(on: second).count == 1)
        try saved.retainHosts([]) { _ in nil }
        #expect(try saved.pairings(on: [first, second]).isEmpty)
    }

    @Test func aHostOutOfSightKeepsItsPairing() throws {
        let host = Host(address: "a.example", username: "dev")
        let sameMachine = Host(address: "a.example", username: "dev")
        let other = Host(address: "b.example", username: "dev")
        let pairing = ApprovalPairing(
            hostID: host.id, name: "agent-keys", tool: Data([1]), key: Data([2]),
            pairedAt: Date(timeIntervalSince1970: 1_800_000_000))
        try saved.save(pairing)
        let console = ConsoleStore(approvalPairings: saved)
        console.setHosts([host, sameMachine, other])
        console.setHosts([], hostsOutOfSight: nil)
        #expect(try saved.pairings(on: host.id).count == 1)
        console.setHosts([other], hostsOutOfSight: [host.id])
        #expect(try saved.pairings(on: host.id).count == 1)
        console.setHosts([host, sameMachine, other])
        console.setHosts([sameMachine, other])
        #expect(try saved.pairings(on: sameMachine.id).count == 1)
        console.setHosts([other])
        #expect(try saved.pairings(on: [host.id, sameMachine.id, other.id]).isEmpty)
    }

    @Test func theRequestStaysWhileItsAnswerIsOnTheWay() async throws {
        let phone = try await pair()
        try tool.ask(phone: phone, until: 1_800_000_600)
        let tool = tool
        let (steps, step) = AsyncStream.makeStream(of: Void.self)
        let (sending, sent) = AsyncStream.makeStream(of: Void.self)
        let store = ApprovalStore(
            hostID: hostID, store: saved, keys: TestKeys(), now: { Date(timeIntervalSince1970: 1_800_000_000) },
            run: { script, isAnswer in
                guard isAnswer else { return try tool.run(script) }
                sent.yield()
                for await _ in steps { break }
                return "HEELER_APPROVAL_DONE\n"
            })
        await store.refresh()
        let item = try #require(store.pending.first)
        let answer = Task { await store.approve(item, reason: "test") }
        for await _ in sending { break }
        tool.files.withLock { $0 = [:] }
        await store.refresh()
        #expect(store.pending == [item])
        step.yield()
        await answer.value
        #expect(store.pending.isEmpty && store.delivered == [item.id])
    }

    private func watched(
        connected: Bool = true, withoutSignals: Duration = .milliseconds(40), now: @escaping @Sendable () -> Date = { Date() }
    ) -> ApprovalStore {
        ApprovalStore(
            hostID: hostID, store: saved, keys: TestKeys(), now: now,
            timing: .init(spacing: .milliseconds(10), withoutSignals: withoutSignals), receivesSignals: { connected },
            run: { [tool] script, _ in try tool.run(script) })
    }

    private func until(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    @Test func aHostThatSignalsIsReadOnlyWhenItDoes() async throws {
        let phone = try await pair()
        tool.signals.withLock { $0 = true }
        let store = watched()
        let watching = Task { await store.watch() }
        try await until { tool.looks.withLock { $0 } == 1 }
        try await Task.sleep(for: .milliseconds(400))
        #expect(tool.looks.withLock { $0 } == 1)
        try tool.ask(phone: phone, until: Int64(Date().timeIntervalSince1970) + 600)
        store.signal()
        try await until { store.pending.count == 1 }
        #expect(tool.looks.withLock { $0 } == 2)
        tool.files.withLock { $0 = [:] }
        store.signal()
        try await until { store.pending.isEmpty }
        watching.cancel()
        await watching.value
    }

    @Test(arguments: [(true, false), (false, true)])
    func withoutSignalsTheAppKeepsLooking(connected: Bool, marked: Bool) async throws {
        let phone = try await pair()
        tool.signals.withLock { $0 = marked }
        let store = watched(connected: connected)
        let watching = Task { await store.watch() }
        try await until { tool.looks.withLock { $0 } >= 3 }
        try tool.ask(phone: phone, until: Int64(Date().timeIntervalSince1970) + 600)
        try await until { store.pending.count == 1 }
        watching.cancel()
        await watching.value
    }

    @Test func aFailedLookIsRepeatedEvenIfTheHostSignals() async throws {
        let phone = try await pair()
        tool.signals.withLock { $0 = true }
        let store = watched()
        await store.refresh()
        try tool.ask(phone: phone, until: Int64(Date().timeIntervalSince1970) + 600)
        tool.isReachable.withLock { $0 = false }
        let watching = Task { await store.watch() }
        try await Task.sleep(for: .milliseconds(100))
        tool.isReachable.withLock { $0 = true }
        try await until { store.pending.count == 1 }
        watching.cancel()
        await watching.value
    }

    @Test func aRequestLeavesTheListWhenItExpiresWithoutASignal() async throws {
        let phone = try await pair()
        tool.signals.withLock { $0 = true }
        try tool.ask(phone: phone, until: Int64(Date().timeIntervalSince1970) + 2)
        let store = watched(withoutSignals: .seconds(60))
        let watching = Task { await store.watch() }
        try await until { store.pending.count == 1 }
        try await until { store.pending.isEmpty }
        #expect(tool.looks.withLock { $0 } == 2)
        watching.cancel()
        await watching.value
    }

    @Test func manySignalsAndTwoWindowsCostFewLooks() async throws {
        _ = try await pair()
        tool.signals.withLock { $0 = true }
        let store = watched()
        let windows = [Task { await store.watch() }, Task { await store.watch() }]
        try await until { tool.looks.withLock { $0 } == 2 }
        try await Task.sleep(for: .milliseconds(100))
        for _ in 0..<200 { store.signal() }
        try await Task.sleep(for: .milliseconds(300))
        let looks = tool.looks.withLock { $0 }
        #expect(looks > 2 && looks <= 6)
        for window in windows { window.cancel() }
        for window in windows { await window.value }
    }

    @Test func eachPairingHasANewKey() async throws {
        let first = try await pair()
        let second = try await pair()
        #expect(first.x963Representation != second.x963Representation)
        #expect(try saved.pairings(on: hostID).count == 1)
    }

    @Test func approvalIsSentOnceAndLeavesTheList() async throws {
        let phone = try await pair()
        try tool.ask(phone: phone, until: 1_800_000_600)
        let store = store()
        await store.refresh()
        let item = try #require(store.pending.first)
        let before = tool.sent.withLock { $0.count }
        await store.approve(item, reason: "test")
        #expect(store.pending.isEmpty && store.notice == nil)
        await store.approve(item, reason: "test")
        await store.refresh()
        #expect(store.pending.isEmpty)
        #expect(tool.sent.withLock { $0.count } == before + 1)
    }

    @Test func canceledFaceIDSendsNothingAndKeepsTheRequest() async throws {
        let phone = try await pair()
        try tool.ask(phone: phone, until: 1_800_000_600)
        let store = store(TestKeys(failure: .canceled))
        await store.refresh()
        let before = tool.sent.withLock { $0.count }
        await store.approve(try #require(store.pending.first), reason: "test")
        #expect(store.pending.count == 1 && store.notice == nil && !store.isAnswering)
        #expect(tool.sent.withLock { $0.count } == before)
    }

    @Test func denyingNeedsNoKey() async throws {
        let phone = try await pair()
        try tool.ask(phone: phone, until: 1_800_000_600)
        let store = store(TestKeys(failure: .keyLost))
        await store.refresh()
        await store.deny(try #require(store.pending.first))
        #expect(store.pending.isEmpty && store.notice == nil)
    }

    @Test func anotherToolsRequestIsNeverShown() async throws {
        let phone = try await pair()
        try tool.ask(phone: phone, until: 1_800_000_600, by: Curve25519.Signing.PrivateKey())
        let store = store()
        await store.refresh()
        #expect(store.pending.isEmpty)
    }

    @Test func nothingIsShownWithoutAPairing() async throws {
        try tool.ask(phone: P256.KeyAgreement.PrivateKey().publicKey, until: 1_800_000_600)
        let store = store()
        await store.refresh()
        #expect(store.pending.isEmpty)
    }

    @Test func aLostConnectionKeepsTheRequestForAnotherTry() async throws {
        let phone = try await pair()
        try tool.ask(phone: phone, until: 1_800_000_600)
        let store = store()
        await store.refresh()
        tool.isReachable.withLock { $0 = false }
        await store.approve(try #require(store.pending.first), reason: "test")
        #expect(store.pending.count == 1 && store.notice == .notDelivered)
    }

    @Test func aFinishedRequestSaysSo() async throws {
        let phone = try await pair()
        try tool.ask(phone: phone, until: 1_800_000_600)
        let store = store()
        await store.refresh()
        let item = try #require(store.pending.first)
        tool.files.withLock { $0 = [:] }
        await store.approve(item, reason: "test")
        #expect(store.pending.isEmpty && store.delivered.isEmpty)
        #expect(store.notice(for: item) == .gone && store.pairingNotice == nil)
    }

    @Test func whatAToolRevealsHasToFitWhatItCommittedTo() async throws {
        try tool.offer(until: 1_800_000_300)
        tool.opening.withLock { $0 = Data(repeating: 3, count: 32) }
        let store = store()
        await store.findOffer()
        await store.sendOffer()
        await store.findOffer()
        #expect(store.offer == nil && store.pairingNotice == .refused)
        try store.keepOffer()
        #expect(store.pairings.isEmpty)
    }

    @Test func severalToolsAtOnceAreNotPaired() async throws {
        try tool.offer(until: 1_800_000_300)
        let other = String(repeating: "6f", count: 32)
        let file = try #require(tool.files.withLock { $0["pair"] })
        let renamed = Data(String(decoding: file, as: UTF8.self).replacingOccurrences(of: tool.id, with: other).utf8)
        tool.extra.withLock { $0 = ["HEELER_APPROVAL \(other) \(renamed.base64EncodedString())"] }
        let store = store()
        await store.findOffer()
        #expect(store.offer == nil && store.pairingNotice == .severalTools)
        tool.extra.withLock { $0 = [] }
        await store.findOffer()
        #expect(store.offer != nil && store.pairingNotice == nil)
    }

    @Test func aNoticeBelongsToItsOwnRequest() async throws {
        let phone = try await pair()
        try tool.ask(phone: phone, until: 1_800_000_600, also: String(repeating: "6f", count: 32))
        let store = store()
        await store.refresh()
        #expect(store.pending.count == 2)
        let first = store.pending[0]
        let second = store.pending[1]
        tool.outcome.withLock { $0 = "HEELER_APPROVAL_UNREAD\n" }
        await store.approve(first, reason: "test")
        #expect(store.notice(for: first) == .unread && store.notice(for: second) == nil)
        #expect(store.pending == [second] && store.delivered.isEmpty)
        tool.outcome.withLock { $0 = "HEELER_APPROVAL_DONE\n" }
        await store.approve(first, reason: "test")
        #expect(store.pending == [second] && store.delivered.isEmpty)
        await store.approve(second, reason: "test")
        #expect(store.delivered == [second.id])
    }

    @Test func expiredRequestsAreNotShown() async throws {
        let phone = try await pair()
        try tool.ask(phone: phone, until: 1_800_000_600)
        let store = store(at: Date(timeIntervalSince1970: 1_800_000_600))
        await store.refresh()
        #expect(store.pending.isEmpty)
    }
}
