import CryptoKit
import Foundation
import HeelerCore
import Observation

@MainActor
@Observable
package final class ApprovalStore {
    package struct Pending: Equatable, Identifiable, Sendable {
        package let request: ApprovalRequest
        package let pairing: ApprovalPairing
        package var id: String { request.id }
    }

    package struct Offer: Equatable, Sendable {
        package let offer: ApprovalPairOffer
        fileprivate let pairing: ApprovalPairing
        fileprivate let publicKey: P256.KeyAgreement.PublicKey
        fileprivate(set) package var isSent = false
        fileprivate(set) package var number: String?

        package static func == (left: Offer, right: Offer) -> Bool {
            left.pairing == right.pairing && left.isSent == right.isSent && left.number == right.number
        }
    }

    package enum Notice: Equatable, Sendable {
        case notDelivered
        case gone
        case unread
        case expired
        case refused
        case severalTools
        case biometryUnavailable
        case pairAgain
    }

    package struct Timing: Sendable {
        package var spacing: Duration
        package var withoutSignals: Duration

        package init(spacing: Duration = .milliseconds(500), withoutSignals: Duration = .seconds(5)) {
            self.spacing = spacing
            self.withoutSignals = withoutSignals
        }
    }

    package typealias Run = @Sendable (_ script: Data, _ isAnswer: Bool) async throws -> String

    package private(set) var pending: [Pending] = []
    package private(set) var pairings: [ApprovalPairing] = []
    package private(set) var offer: Offer?
    package private(set) var isAnswering = false
    package private(set) var notice: Notice?
    package private(set) var delivered: Set<String> = []
    @ObservationIgnored private var noticeRequest: String?

    @ObservationIgnored private let hostID: UUID
    @ObservationIgnored private let hostIDs: @MainActor () -> Set<UUID>
    @ObservationIgnored private let store: ApprovalPairingStore
    @ObservationIgnored private let keys: any ApprovalKeyProvider
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let pairingsChanged: @MainActor () -> Void
    @ObservationIgnored private let run: Run
    @ObservationIgnored private var answered: Set<String> = []
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private let receivesSignals: @MainActor () -> Bool
    @ObservationIgnored private var hostSignals = false
    @ObservationIgnored private var watchers: [UUID: AsyncStream<Void>.Continuation] = [:]

    package init(
        hostID: UUID, hostIDs: (@MainActor () -> Set<UUID>)? = nil, store: ApprovalPairingStore = .init(),
        keys: any ApprovalKeyProvider = EnclaveApprovalKeyProvider(),
        now: @escaping @Sendable () -> Date = { Date() }, timing: Timing = .init(),
        receivesSignals: @escaping @MainActor () -> Bool = { false }, pairingsChanged: @escaping @MainActor () -> Void = {},
        run: @escaping Run
    ) {
        self.hostID = hostID
        self.hostIDs = hostIDs ?? { [hostID] }
        self.store = store
        self.keys = keys
        self.now = now
        self.timing = timing
        self.receivesSignals = receivesSignals
        self.pairingsChanged = pairingsChanged
        self.run = run
        reload()
    }

    package func reload() {
        let found = (try? store.pairings(on: hostIDs())) ?? []
        if found != pairings { pairings = found }
    }

    package func notice(for item: Pending) -> Notice? { noticeRequest == item.id ? notice : nil }

    package var pairingNotice: Notice? { noticeRequest == nil ? notice : nil }

    package func signal() {
        for watcher in watchers.values { watcher.yield() }
    }

    package func watch() async {
        let id = UUID()
        let (signals, watcher) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        watchers[id] = watcher
        defer { watchers[id] = nil }
        reload()
        while !Task.isCancelled, !pairings.isEmpty {
            let isCurrent = await refresh()
            let timer = nextLook(after: isCurrent).map { delay in
                Task {
                    try? await Task.sleep(for: delay)
                    if !Task.isCancelled { watcher.yield() }
                }
            }
            defer { timer?.cancel() }
            try? await Task.sleep(for: timing.spacing)
            for await _ in signals { break }
        }
    }

    private func nextLook(after isCurrent: Bool) -> Duration? {
        guard isCurrent, hostSignals, receivesSignals() else { return timing.withoutSignals }
        return pending.map(\.request.expiresAt).min().map { .seconds(max(0, $0.timeIntervalSince(now())) + 1) }
    }

    @discardableResult
    package func refresh() async -> Bool {
        guard !pairings.isEmpty else {
            if !pending.isEmpty { pending = [] }
            return true
        }
        guard let output = try? await run(ApprovalMailbox.listScript(), false) else { return false }
        hostSignals = ApprovalMailbox.signals(stdout: output)
        var found = ApprovalMailbox.entries(stdout: output).compactMap { entry -> Pending? in
            guard !answered.contains(entry.id) else { return nil }
            for pairing in pairings {
                guard let tool = try? Curve25519.Signing.PublicKey(rawRepresentation: pairing.tool),
                    let request = try? ApprovalRequest(file: entry.file, name: entry.id, tool: tool, now: now())
                else { continue }
                return Pending(request: request, pairing: pairing)
            }
            return nil
        }
        if isAnswering, let held = pending.first(where: { $0.id == noticeRequest }), !found.contains(held) {
            found.append(held)
        }
        found.sort { ($0.request.expiresAt, $0.id) < ($1.request.expiresAt, $1.id) }
        if found != pending { pending = found }
        return true
    }

    package func approve(_ item: Pending, reason: String) async {
        await answer(item) { [keys, now] in
            let tool = try Curve25519.Signing.PublicKey(rawRepresentation: item.pairing.tool)
            let key = try keys.key(stored: item.pairing.key, reason: reason)
            return try await item.request.approve(with: key, tool: tool, now: now)
        }
    }

    package func deny(_ item: Pending) async {
        await answer(item) { ApprovalMailbox.denial }
    }

    private func answer(_ item: Pending, _ make: () async throws -> Data) async {
        guard !isAnswering, pending.contains(item) else { return }
        isAnswering = true
        notice = nil
        noticeRequest = item.id
        defer { isAnswering = false }
        do {
            let data = try await make()
            guard now() < item.request.expiresAt else { throw ApprovalError.expired }
            guard let script = ApprovalMailbox.answerScript(id: item.id, answer: data) else {
                throw ApprovalError.malformed
            }
            guard let output = try? await run(script, true) else {
                notice = .notDelivered
                return
            }
            switch ApprovalMailbox.outcome(stdout: output) {
            case .delivered:
                delivered.insert(item.id)
                finish(item)
            case .gone:
                notice = .gone
                finish(item)
            case .unread:
                notice = .unread
                finish(item)
            case .unknown: notice = .notDelivered
            }
        } catch ApprovalKeyError.canceled {
        } catch ApprovalKeyError.biometryUnavailable {
            notice = .biometryUnavailable
        } catch ApprovalError.expired {
            notice = .expired
            finish(item)
        } catch ApprovalKeyError.keyLost, ApprovalError.notForThisDevice {
            notice = .pairAgain
        } catch {
            notice = .refused
        }
    }

    private func finish(_ item: Pending) {
        answered.insert(item.id)
        pending.removeAll { $0.id == item.id }
    }

    package func findOffer() async {
        if let current = offer, current.number != nil || !current.isSent {
            if now() >= current.offer.expiresAt { offer = nil }
            return
        }
        guard let output = try? await run(ApprovalMailbox.listScript(.pair), false) else { return }
        let offers = ApprovalMailbox.entries(stdout: output).compactMap {
            try? ApprovalPairOffer(file: $0.file, id: $0.id, now: now())
        }
        if let current = offer {
            open(current, offers.first { $0.id == current.offer.id })
            return
        }
        let severalTools = offers.count > 1
        if severalTools || notice == .severalTools { say(severalTools ? .severalTools : nil) }
        guard !severalTools, let found = offers.first, !found.isOpen else { return }
        do {
            let (stored, publicKey) = try keys.makeKey()
            offer = Offer(
                offer: found,
                pairing: ApprovalPairing(
                    hostID: hostID, name: found.name, tool: found.tool, key: stored, pairedAt: now()),
                publicKey: publicKey)
        } catch {
            say(.biometryUnavailable)
        }
    }

    private func open(_ current: Offer, _ later: ApprovalPairOffer?) {
        guard offer == current else { return }
        guard let later else {
            offer = nil
            say(.gone)
            return
        }
        guard later.isOpen else { return }
        do {
            offer?.number = try current.offer.number(for: current.publicKey, openedBy: later)
        } catch {
            offer = nil
            say(.refused)
        }
    }

    private func say(_ notice: Notice?) {
        noticeRequest = nil
        self.notice = notice
    }

    package func sendOffer() async {
        guard let current = offer, !current.isSent, !isAnswering else { return }
        isAnswering = true
        say(nil)
        defer { isAnswering = false }
        guard now() < current.offer.expiresAt else {
            offer = nil
            say(.expired)
            return
        }
        guard let reply = try? ApprovalPairOffer.reply(phone: current.publicKey),
            let script = ApprovalMailbox.answerScript(id: current.offer.id, answer: reply, kind: .pair),
            let output = try? await run(script, true)
        else {
            say(.notDelivered)
            return
        }
        guard offer == current else { return }
        switch ApprovalMailbox.outcome(stdout: output) {
        case .delivered: offer?.isSent = true
        case .gone, .unread:
            offer = nil
            say(.gone)
        case .unknown: say(.notDelivered)
        }
    }

    package func keepOffer() throws {
        guard let current = offer, current.number != nil else { return }
        try store.save(current.pairing, on: hostIDs())
        offer = nil
        reload()
        pairingsChanged()
    }

    package func dropOffer() { offer = nil }

    package func remove(_ pairing: ApprovalPairing) throws {
        try store.remove(pairing)
        reload()
        pairingsChanged()
        pending.removeAll { $0.pairing.id == pairing.id }
    }
}
