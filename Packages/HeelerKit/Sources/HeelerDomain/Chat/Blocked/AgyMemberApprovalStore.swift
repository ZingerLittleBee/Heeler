import Foundation
import HeelerChatCore
import HeelerCore
import Observation

package struct AgyMemberApprovalIO: Sendable {
    package var read:
        @Sendable (_ cascades: [String], _ watching: [AgyMemberApproval.ID]) async throws -> AgyMemberApproval.Report?
    package var answer:
        (@Sendable (_ request: AgyMemberApproval.Request, _ allow: Bool) async throws -> AgyMemberApproval.Outcome)?

    package init(
        read: @escaping @Sendable (_ cascades: [String], _ watching: [AgyMemberApproval.ID]) async throws ->
            AgyMemberApproval.Report?,
        answer: (@Sendable (_ request: AgyMemberApproval.Request, _ allow: Bool) async throws ->
            AgyMemberApproval.Outcome)? = nil
    ) {
        self.read = read
        self.answer = answer
    }

    package static func live(
        canAnswer: Bool,
        processIDs: @escaping @Sendable () async throws -> [Int],
        run: @escaping @Sendable (_ script: Data, _ isAnswer: Bool) async throws -> String
    ) -> AgyMemberApprovalIO {
        let processes = Processes(look: processIDs)
        var io = AgyMemberApprovalIO(read: { cascades, watching in
            for _ in 0..<2 {
                let known = try await processes.current()
                guard !known.ids.isEmpty else { return .noServer }
                let script = AgyMemberApproval.readScript(
                    processIDs: known.ids, cascades: cascades, watching: watching)
                let report = AgyMemberApproval.report(stdout: try await run(script, false))
                guard report == .noServer else { return report }
                await processes.forget()
                guard known.isKept else { return report }
            }
            return .noServer
        })
        guard canAnswer else { return io }
        io.answer = { request, allow in
            for _ in 0..<2 {
                let known = try await processes.current()
                guard !known.ids.isEmpty else { return .unavailable }
                let script = AgyMemberApproval.answerScript(processIDs: known.ids, request: request, allow: allow)
                let outcome = AgyMemberApproval.outcome(stdout: try await run(script, true))
                guard outcome == .unavailable else { return outcome }
                await processes.forget()
                guard known.isKept else { return outcome }
            }
            return .unavailable
        }
        return io
    }

    private actor Processes {
        private let look: @Sendable () async throws -> [Int]
        private var ids: [Int] = []

        init(look: @escaping @Sendable () async throws -> [Int]) {
            self.look = look
        }

        func current() async throws -> (ids: [Int], isKept: Bool) {
            if !ids.isEmpty { return (ids, true) }
            let found = try await look()
            ids = found
            return (found, false)
        }

        func forget() {
            ids = []
        }
    }
}

@MainActor
@Observable
package final class AgyMemberApprovalStore {
    package struct Timing: Sendable {
        package var watchInterval: Duration
        package var sweepInterval: Duration
        package var hintLife: Duration
        package var firstSight: Duration
        package var lock: Duration
        package var window: Duration
        package var confirmation: Duration

        package init(
            watchInterval: Duration = .seconds(2),
            sweepInterval: Duration = .seconds(8),
            hintLife: Duration = .seconds(60),
            firstSight: Duration = .milliseconds(1_500),
            lock: Duration = .milliseconds(650),
            window: Duration = .seconds(60),
            confirmation: Duration = .seconds(3)
        ) {
            self.watchInterval = watchInterval
            self.sweepInterval = sweepInterval
            self.hintLife = hintLife
            self.firstSight = firstSight
            self.lock = lock
            self.window = window
            self.confirmation = confirmation
        }
    }

    package struct Item: Identifiable, Equatable, Sendable {
        package let request: AgyMemberApproval.Request
        package let member: String

        package init(request: AgyMemberApproval.Request, member: String) {
            self.request = request
            self.member = member
        }

        package var id: AgyMemberApproval.ID { request.id }
    }

    package enum Form: Equatable, Sendable {
        case hidden
        case line
        case card
    }

    package enum Phase: Equatable, Sendable {
        case locked
        case ready
        case sending(allow: Bool)
        case unconfirmed
    }

    package private(set) var items: [Item] = []
    package private(set) var expired: [Item] = []
    package private(set) var form = Form.hidden
    package private(set) var phase = Phase.locked
    package private(set) var notice: String?
    package private(set) var isLive = false
    package private(set) var canAnswer: Bool
    package private(set) var facts = ChatSwarmApprovalFacts()

    @ObservationIgnored package var onClosedBeforeAnswer: (@MainActor () -> Void)?

    @ObservationIgnored private let io: AgyMemberApprovalIO?
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private let clock: BlockedCardClock

    @ObservationIgnored private var isVisible = false
    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored private var isBusy = false
    @ObservationIgnored private var isUnsupported = false
    @ObservationIgnored private var generation = 0

    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var names: [String: String] = [:]
    @ObservationIgnored private var working: Set<String> = []
    @ObservationIgnored private var told: [String: Int] = [:]
    @ObservationIgnored private var toldAtExpiry: [AgyMemberApproval.ID: Int] = [:]
    @ObservationIgnored private var hintedSince: [String: ContinuousClock.Instant] = [:]

    @ObservationIgnored private var began: [AgyMemberApproval.ID: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var unlimited: Set<AgyMemberApproval.ID> = []
    @ObservationIgnored private var pending: Set<AgyMemberApproval.ID> = []
    @ObservationIgnored private var settling: [AgyMemberApproval.ID: Item] = [:]
    @ObservationIgnored private var tooLate: Set<AgyMemberApproval.ID> = []
    @ObservationIgnored private var settled: Set<AgyMemberApproval.ID> = []
    @ObservationIgnored private var unconfirmed: [AgyMemberApproval.ID: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var sendingID: AgyMemberApproval.ID?

    @ObservationIgnored private var awaitsRead = false
    @ObservationIgnored private var wantsRead = false
    @ObservationIgnored private var hasRead = false
    @ObservationIgnored private var lastReadAt: ContinuousClock.Instant?
    @ObservationIgnored private var lastSweepAt: ContinuousClock.Instant?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var absences = 0
    @ObservationIgnored private var unreadable = 0

    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var nap: Task<Void, Never>?
    @ObservationIgnored private var lockTask: Task<Void, Never>?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?

    package init(io: AgyMemberApprovalIO?, timing: Timing = Timing(), clock: BlockedCardClock = .live) {
        self.io = io
        self.timing = timing
        self.clock = clock
        canAnswer = io?.answer != nil
    }

    package var current: Item? { items.first }

    package var isWaiting: Bool { !items.isEmpty }

    package func offersAnswer(to item: Item) -> Bool {
        canAnswer && item.request.isAnswerable
    }

    package func show() {
        isVisible = true
        wantsRead = true
        changed()
    }

    package func hide() {
        isVisible = false
        holdUntilRead()
        changed()
    }

    package func suspend() {
        isSuspended = true
        holdUntilRead()
        changed()
    }

    package func resume() {
        isSuspended = false
        isUnsupported = false
        wantsRead = true
        changed()
    }

    package func end() {
        isVisible = false
        reset()
    }

    package func reset() {
        generation += 1
        stopReading()
        lockTask?.cancel()
        lockTask = nil
        order = []
        names = [:]
        working = []
        told = [:]
        toldAtExpiry = [:]
        hintedSince = [:]
        began = [:]
        unlimited = []
        pending = []
        settling = [:]
        tooLate = []
        settled = []
        unconfirmed = [:]
        sendingID = nil
        awaitsRead = false
        wantsRead = false
        hasRead = false
        isUnsupported = false
        lastReadAt = nil
        lastSweepAt = nil
        failures = 0
        absences = 0
        unreadable = 0
        if !items.isEmpty { items = [] }
        if !expired.isEmpty { expired = [] }
        if isLive { isLive = false }
        let answers = io?.answer != nil
        if canAnswer != answers { canAnswer = answers }
        present()
        changed()
    }

    package func update(
        members: [AgySwarmMember], hinted: Set<String>, told: [String: Int] = [:], isLive: Bool
    ) {
        guard io != nil else { return }
        guard isLive else {
            guard self.isLive else { return }
            self.isLive = false
            holdUntilRead()
            changed()
            return
        }
        let living = members.filter { !$0.isKilled && !$0.conversationID.isEmpty }
        order = living.map(\.conversationID)
        names = Dictionary(living.map { ($0.conversationID, $0.name) }, uniquingKeysWith: { first, _ in first })
        working = Set(living.filter { Self.isWorking($0.state) }.map(\.conversationID))
        let now = clock.now()
        var hints: [String: ContinuousClock.Instant] = [:]
        for member in living where hinted.contains(member.name) {
            let known = hintedSince[member.conversationID]
            if known == nil { wantsRead = true }
            hints[member.conversationID] = known ?? now
        }
        hintedSince = hints
        self.told = told
        if !self.isLive {
            self.isLive = true
            isUnsupported = false
            wantsRead = true
        }
        forgetFinishedMembers(living)
        changed()
    }

    package func setBusy(_ busy: Bool) {
        isBusy = busy
    }

    package func show(first id: AgyMemberApproval.ID?) {
        guard !items.isEmpty else { return }
        if sendingID == nil, let id, let index = items.firstIndex(where: { $0.id == id }), index > 0 {
            var next = items
            next.insert(next.remove(at: index), at: 0)
            items = next
        }
        form = .card
        if sendingID == nil { present() }
        wantsRead = true
        changed()
    }

    package func show(member: String?) {
        show(first: member.flatMap { name in items.first { $0.member == name }?.id })
    }

    package func putAside() {
        guard form == .card else { return }
        form = .line
        if sendingID == nil { present() }
        changed()
    }

    package func cardDidAppear() {
        guard form == .card, phase == .ready || phase == .locked else { return }
        lock()
    }

    package func forgetExpired(member: String) {
        let kept = expired.filter { $0.member != member }
        guard kept.count != expired.count else { return }
        expired = kept
        changed()
    }

    package func answer(allow: Bool, id: AgyMemberApproval.ID) async {
        guard let deliver = io?.answer, isLive, form == .card, phase == .ready, let item = items.first, item.id == id,
            offersAnswer(to: item)
        else { return }
        sendingID = id
        phase = .sending(allow: allow)
        notice = nil
        changed()
        let outcome: AgyMemberApproval.Outcome
        do {
            outcome = try await deliver(item.request, allow)
        } catch TransportError.hostFeatureUnavailable {
            outcome = .unavailable
        } catch {
            outcome = .unknown
        }
        guard sendingID == id else { return }
        sendingID = nil
        finish(item, outcome: outcome)
        changed()
    }

    private func finish(_ item: Item, outcome: AgyMemberApproval.Outcome) {
        switch outcome {
        case .delivered:
            settled.insert(item.id)
            remove(item.id)
        case .gone:
            tooLate.insert(item.id)
            settling[item.id] = item
            remove(item.id)
            wantsRead = true
        case .notSent:
            present()
            notice = Self.notSentMessage
        case .unknown:
            unconfirmed[item.id] = clock.now()
            present()
        case .unavailable:
            canAnswer = false
            present()
        }
    }

    private func remove(_ id: AgyMemberApproval.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: index)
        unconfirmed[id] = nil
        if index == 0 { present() }
    }

    private func present() {
        guard let first = items.first else {
            lockTask?.cancel()
            lockTask = nil
            if form != .hidden { form = .hidden }
            if phase != .locked { phase = .locked }
            if notice != nil { notice = nil }
            return
        }
        if unconfirmed[first.id] != nil {
            lockTask?.cancel()
            phase = .unconfirmed
            notice = Self.unconfirmedMessage
            return
        }
        if notice != nil { notice = nil }
        lock()
    }

    private func lock() {
        lockTask?.cancel()
        lockTask = nil
        if phase != .locked { phase = .locked }
        guard form == .card, !awaitsRead else { return }
        let clock = clock
        let delay = timing.lock
        lockTask = Task { [weak self] in
            do { try await clock.sleep(delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.unlock()
        }
    }

    private func unlock() {
        guard form == .card, phase == .locked, !awaitsRead else { return }
        phase = .ready
    }

    private func holdUntilRead() {
        guard !items.isEmpty else { return }
        awaitsRead = true
        lockTask?.cancel()
        lockTask = nil
        if phase == .ready { phase = .locked }
    }

    private func changed() {
        publishFacts()
        scheduleExpiry()
        updateReading()
    }

    private func publishFacts() {
        let next = ChatSwarmApprovalFacts(
            waiting: items.map { ChatSwarmApprovalFacts.Waiting(member: $0.member, subject: Self.subject($0.request)) },
            isShownAsCard: form == .card,
            sendingTo: sendingID.flatMap { id in items.first { $0.id == id }?.member },
            unanswered: expired.map {
                ChatSwarmApprovalFacts.Unanswered(
                    member: $0.member, subject: Self.subject($0.request), target: $0.request.subject.target,
                    step: $0.id.stepIndex)
            })
        if next != facts { facts = next }
    }

    private static func subject(_ request: AgyMemberApproval.Request) -> ChatSwarmApprovalFacts.Subject {
        switch request.subject {
        case .command: .command
        case .editFile: .editFile
        case .createFile: .createFile
        case .other, .question: .other
        }
    }

    private static func isWorking(_ state: AgySwarmTaskState) -> Bool {
        switch state {
        case .working, .trouble(.stuck, _): true
        case .waiting, .notStarted, .done, .stopped, .noReport, .halted, .trouble: false
        }
    }

    private func forgetFinishedMembers(_ living: [AgySwarmMember]) {
        for item in items where names[item.id.cascadeID] == nil && item.id != sendingID {
            settled.insert(item.id)
            remove(item.id)
        }
        settling = settling.filter { names[$0.key.cascadeID] != nil }
        pending = pending.filter { names[$0.cascadeID] != nil }
        guard !expired.isEmpty else { return }
        let states = Dictionary(living.map { ($0.conversationID, $0.state) }, uniquingKeysWith: { first, _ in first })
        let kept = expired.filter { item in
            guard let state = states[item.id.cascadeID] else { return false }
            return !state.isSettled && state != .halted
                && told[item.member, default: 0] <= toldAtExpiry[item.id, default: .max]
        }
        guard kept != expired else { return }
        expired = kept
        toldAtExpiry = toldAtExpiry.filter { id, _ in kept.contains { $0.id == id } }
    }

    private func deadline(of id: AgyMemberApproval.ID) -> ContinuousClock.Instant? {
        guard !unlimited.contains(id) else { return nil }
        return began[id]?.advanced(by: timing.window)
    }

    private func scheduleExpiry() {
        expiryTask?.cancel()
        expiryTask = nil
        guard let due = items.filter({ $0.id != sendingID }).compactMap({ deadline(of: $0.id) }).min() else { return }
        let clock = clock
        let delay = max(.zero, clock.now().duration(to: due))
        expiryTask = Task { [weak self] in
            do { try await clock.sleep(delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.expireDue()
        }
    }

    private func expireDue() {
        let now = clock.now()
        let due = items.filter { item in
            guard item.id != sendingID, let end = deadline(of: item.id) else { return false }
            return end <= now
        }
        for item in due {
            settling[item.id] = item
            remove(item.id)
        }
        if !due.isEmpty { wantsRead = true }
        changed()
    }

    private var shouldRead: Bool {
        guard io != nil, isVisible, !isSuspended, isLive, !isUnsupported else { return false }
        return !working.isEmpty || !items.isEmpty || !pending.isEmpty || !settling.isEmpty
            || hasFreshHint(at: clock.now())
    }

    private func hasFreshHint(at now: ContinuousClock.Instant) -> Bool {
        hintedSince.values.contains { $0.duration(to: now) < timing.hintLife }
    }

    private func updateReading() {
        guard shouldRead else {
            stopReading()
            return
        }
        guard reader == nil else {
            if wantsRead { nap?.cancel() }
            return
        }
        reader = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, await self.readWhenDue() else { return }
            }
        }
    }

    private func stopReading() {
        reader?.cancel()
        reader = nil
        nap?.cancel()
        nap = nil
    }

    private func readWhenDue() async -> Bool {
        guard !Task.isCancelled else { return false }
        guard let due = nextRead() else {
            reader = nil
            return false
        }
        let clock = clock
        let wait = clock.now().duration(to: due)
        guard wait > .zero else {
            await read()
            return !Task.isCancelled
        }
        let sleep = Task {
            do { try await clock.sleep(wait) } catch { return }
        }
        nap = sleep
        await sleep.value
        return !Task.isCancelled
    }

    private func nextRead() -> ContinuousClock.Instant? {
        guard shouldRead else { return nil }
        let now = clock.now()
        guard let lastReadAt, !wantsRead else { return now }
        var due: [ContinuousClock.Instant] = []
        for id in pending {
            let ready = (began[id] ?? now).advanced(by: timing.firstSight)
            due.append(ready > lastReadAt ? ready : lastReadAt.advanced(by: timing.watchInterval))
        }
        if !items.isEmpty || !settling.isEmpty || hasFreshHint(at: now) {
            due.append(lastReadAt.advanced(by: timing.watchInterval))
        }
        if !working.isEmpty {
            due.append(lastReadAt.advanced(by: timing.sweepInterval))
        }
        guard let next = due.min() else { return nil }
        guard failures > 0 else { return next }
        return max(next, lastReadAt.advanced(by: timing.watchInterval * (1 << min(failures, 3))))
    }

    private func cascadesToRead(at now: ContinuousClock.Instant) -> [String] {
        var first = Set(items.map(\.id.cascadeID))
        first.formUnion(pending.map(\.cascadeID))
        for (cascade, since) in hintedSince where since.duration(to: now) < timing.hintLife {
            first.insert(cascade)
        }
        var rest: Set<String> = []
        let isSweepDue = lastSweepAt.map { $0.duration(to: now) >= timing.sweepInterval } ?? true
        if isSweepDue {
            lastSweepAt = now
            rest = working.union(hintedSince.keys).subtracting(first)
        }
        return order.filter(first.contains) + order.filter(rest.contains)
    }

    private func read() async {
        guard let io else { return }
        let startedAt = clock.now()
        let turn = generation
        let cascades = cascadesToRead(at: startedAt)
        let watching = items.map(\.id) + settling.keys
        wantsRead = false
        lastReadAt = startedAt
        guard !cascades.isEmpty || !watching.isEmpty else { return }
        let report: AgyMemberApproval.Report?
        do {
            report = try await io.read(cascades, watching)
        } catch TransportError.hostFeatureUnavailable {
            report = .unsupported
        } catch {
            guard !Task.isCancelled, turn == generation else { return }
            lastReadAt = clock.now()
            failures += 1
            return
        }
        guard !Task.isCancelled, turn == generation else { return }
        lastReadAt = clock.now()
        switch report {
        case .reading(let reading):
            failures = 0
            absences = 0
            unreadable = 0
            hasRead = true
            if !canAnswer, io.answer != nil {
                canAnswer = true
                if sendingID == nil { present() }
            }
            apply(reading, of: Set(cascades), startedAt: startedAt)
        case .noServer:
            failures += 1
            absences += 1
            if absences > 1 { closeEverything() }
        case .unsupported:
            isUnsupported = true
        case nil:
            failures += 1
            unreadable += 1
            if !hasRead, unreadable > 2 { isUnsupported = true }
        }
        changed()
    }

    private func apply(_ reading: AgyMemberApproval.Reading, of cascades: Set<String>, startedAt: ContinuousClock.Instant) {
        let now = clock.now()
        for (id, ending) in reading.ended where id != sendingID {
            close(id, ending)
        }
        let seen = Set(reading.waiting.map(\.request.id))
        pending = pending.filter {
            seen.contains($0) || reading.unread.contains($0.cascadeID) || !cascades.contains($0.cascadeID)
        }
        var arrivals: [AgyMemberApproval.Request] = []
        for waiting in reading.waiting {
            let id = waiting.request.id
            guard id != sendingID, !settled.contains(id) else { continue }
            let since = waiting.waited.map { now.advanced(by: .seconds(-$0)) } ?? now
            let start = min(began[id] ?? since, since)
            began[id] = start
            let age = start.duration(to: now)
            if !waiting.request.isPermission || age > timing.window + timing.confirmation { unlimited.insert(id) }
            if items.contains(where: { $0.id == id }) {
                returnButtons(for: id, startedAt: startedAt)
            } else if settling[id] != nil {
                guard unlimited.contains(id) else { continue }
                settling[id] = nil
                tooLate.remove(id)
                arrivals.append(waiting.request)
            } else if age >= timing.firstSight {
                pending.remove(id)
                arrivals.append(waiting.request)
            } else {
                pending.insert(id)
            }
        }
        arrive(arrivals)
        guard awaitsRead else { return }
        awaitsRead = false
        if form == .card, phase == .locked { lock() }
    }

    private func close(_ id: AgyMemberApproval.ID, _ ending: AgyMemberApproval.Ending) {
        pending.remove(id)
        guard let item = settling.removeValue(forKey: id) ?? items.first(where: { $0.id == id }) else { return }
        settled.insert(id)
        remove(id)
        let wasAnswered = tooLate.remove(id) != nil
        switch ending {
        case .expired:
            expired = expired.filter { $0.id.cascadeID != id.cascadeID } + [item]
            toldAtExpiry[id] = told[item.member, default: 0]
        case .closed:
            if wasAnswered { onClosedBeforeAnswer?() }
        }
    }

    private func closeEverything() {
        for item in items where item.id != sendingID {
            settled.insert(item.id)
            remove(item.id)
        }
        settling = [:]
        tooLate = []
        pending = []
    }

    private func returnButtons(for id: AgyMemberApproval.ID, startedAt: ContinuousClock.Instant) {
        guard let sentAt = unconfirmed[id], sentAt.advanced(by: timing.confirmation) <= startedAt else { return }
        unconfirmed[id] = nil
        guard items.first?.id == id else { return }
        present()
        notice = Self.undeliveredMessage
    }

    private func arrive(_ requests: [AgyMemberApproval.Request]) {
        let fresh = requests
            .sorted { (began[$0.id] ?? clock.now()) < (began[$1.id] ?? clock.now()) }
            .compactMap { request in
                names[request.id.cascadeID].map { Item(request: request, member: $0) }
            }
        guard !fresh.isEmpty else { return }
        let first = items.first?.id
        var queue = items
        for item in fresh {
            let place =
                offersAnswer(to: item)
                ? queue.firstIndex(where: { !offersAnswer(to: $0) && $0.id != sendingID }) : nil
            queue.insert(item, at: place ?? queue.endIndex)
        }
        items = queue
        let asking = Set(fresh.map(\.id.cascadeID))
        let kept = expired.filter { !asking.contains($0.id.cascadeID) }
        if kept.count != expired.count { expired = kept }
        guard sendingID == nil, items.first?.id != first else { return }
        if first == nil {
            awaitsRead = false
            form = isBusy ? .line : .card
        }
        present()
    }

    private static let notSentMessage = String(
        localized: "Heeler couldn't reach Antigravity, so nothing was sent.")
    private static let unconfirmedMessage = String(
        localized: "Antigravity hasn't confirmed the answer yet.")
    private static let undeliveredMessage = String(
        localized: "The answer didn't go through. Try again.")
}
