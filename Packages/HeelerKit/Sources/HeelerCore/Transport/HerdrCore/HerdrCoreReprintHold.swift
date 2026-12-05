import Foundation
import Synchronization

/// A program's reprint of its whole history, found in an attach's output.
///
/// A program that keeps its conversation on the main screen, such as
/// Antigravity CLI, answers every resize by erasing the scrollback (`CSI 3 J`)
/// and printing all of it again inside one synchronized block (`CSI ? 2026 h`
/// to `CSI ? 2026 l`). An attach resizes the terminal to the view, so the
/// reprint follows the first paint, and a keyboard that comes up brings another.
///
/// The block that opens right after the erase is held until it closes, so it
/// goes out as one piece. The erase itself, and everything else, passes as it
/// comes.
///
/// The reprint is not always the first block after the erase: on the resize
/// that follows an attach, Antigravity CLI at times repaints its status line
/// in a block of its own in between. So a block that opens right behind a
/// held one is held as well.
///
/// That leaves the screen to what the program does ahead of its reprint, and
/// Antigravity CLI erases it within moments of the resize. So once an attach
/// has shown one reprint, its program is taken to answer a resize with
/// another: everything that comes after a resize is held as well, and goes out
/// with the reprint, so the screen keeps what it showed until the reprint is
/// whole. Behind a resize, that status line is told from the reprint by having
/// no line of history in it, and what is held waits for the block behind it.
///
/// An attach that is told its program reprints (`TerminalReprint`) need not
/// see a reprint first. Its first read is the first paint, which passes as it
/// came, and where the attach itself is taken to resize the Terminal, what
/// follows the paint is held as after any other resize. Running out of time
/// there says the Terminal already had the size, not that its program has
/// stopped reprinting.
///
/// The link sets how long that takes, so each step has a wait of its own. What
/// a resize brings may take `quiet` to begin, and from then the erase that
/// begins a reprint has `resizeWait` to come: Antigravity CLI sends it about
/// 150 ms after its first answer. The block's first frame then has `quiet`
/// again, as each frame after it has. A resize whose output runs out of time
/// lets go of what it held, and the program is no longer taken to reprint
/// until it does again.
package struct HerdrCoreReprint {
    package typealias Instant = ContinuousClock.Instant

    /// What one read came to: the bytes that go out now, in order, and how
    /// many of the read's own bytes stay held.
    package struct Step: Equatable {
        package var passed: [Data] = []
        package var held = 0
    }

    private enum Phase {
        case passing
        /// Everything since a resize, kept until `until` for a reprint to
        /// begin. A block that opens at `behind`, where one with no history in
        /// it closed, begins it as well.
        case resized(Data, until: Instant, behind: Int?)
        /// A block so far, its close looked for from `from`. Behind what a
        /// resize held ahead of it, its own bytes start at `body`.
        case block(Data, body: Int?, from: Int)
    }

    /// The first paint of an attach that was told its program reprints.
    private enum FirstPaint {
        case passed
        /// Still to come. `resizes` says the attach itself is taken to resize
        /// the Terminal, and `resized` that a resize has gone out meanwhile.
        case awaited(resizes: Bool, resized: Bool)
    }

    private static let blockOpen = Data("\u{1B}[?2026h".utf8)
    private static let blockClose = Data("\u{1B}[?2026l".utf8)
    private static let erase = Data("\u{1B}[3J".utf8)
    private static let lineFeed = UInt8(ascii: "\n")
    private static let openings = [erase + blockOpen, erase + Data("\u{1B}[H".utf8) + blockOpen]
    private static let openingBytes: [[UInt8]] = openings.map { Array($0) }
    private static let minOpeningCount = openings.map(\.count).min() ?? 1
    private static let overlap = (openings.map(\.count).max() ?? 1) - 1

    private var phase = Phase.passing
    private var firstPaint: FirstPaint
    /// The end of what last passed, where an opening cut across reads begins.
    private var passedEnd = Data()
    /// The program is known to reprint: this attach was told so or has shown a
    /// reprint, and no resize since has gone without one.
    private var reprints: Bool
    /// A resize went out while a reprint was held, so another reprint follows.
    private var resizedInBlock = false
    /// What is held follows a resize the attach is only taken to have made.
    private var presumesResize = false
    private let limit: Int
    private let quiet: Duration
    private let resizeWait: Duration

    package init(limit: Int, quiet: Duration, resizeWait: Duration, expecting reprint: TerminalReprint = .unknown) {
        self.limit = limit
        self.quiet = quiet
        self.resizeWait = resizeWait
        reprints = reprint != .unknown
        firstPaint = reprint == .unknown ? .passed : .awaited(resizes: reprint == .afterAttach, resized: false)
    }

    package var isHolding: Bool { heldCount > 0 }

    /// A resize is going out, ahead of anything it brings.
    package mutating func resized(at now: Instant) {
        guard reprints else { return }
        if case .awaited(let resizes, _) = firstPaint {
            // Nothing is held ahead of the first paint.
            firstPaint = .awaited(resizes: resizes, resized: true)
            return
        }
        presumesResize = false
        switch phase {
        case .passing:
            phase = .resized(Data(), until: now + quiet, behind: nil)
        case .resized(let held, let until, let behind):
            // What is held already waits for an erase, and this resize may
            // bring one of its own.
            phase = .resized(
                held, until: held.isEmpty ? now + quiet : max(until, now + resizeWait), behind: behind)
        case .block:
            resizedInBlock = true
        }
    }

    /// Takes the next read. A block that closes in it goes out whole, with what
    /// a resize held ahead of it, and what follows the close is looked at like
    /// any other output. What outgrows `limit` goes out as it stands, and the
    /// rest of it passes.
    package mutating func receive(_ read: Data, at now: Instant) -> Step {
        var step = Step()
        if case .awaited(let resizes, let resized) = firstPaint {
            // The first paint goes out as it came, and what a resize ahead of
            // it brings is held from here.
            firstPaint = .passed
            hand(read, to: &step)
            if resizes || resized {
                phase = .resized(Data(), until: now + quiet, behind: nil)
                presumesResize = !resized
            }
            return step
        }
        if case .resized(_, let until, _) = phase, now >= until { giveUp(into: &step) }
        var rest = read
        while !rest.isEmpty {
            switch phase {
            case .passing:
                rest = pass(rest, into: &step)
            case .resized(var held, var until, var behind):
                phase = .passing
                let scanFrom = max(0, held.count - Self.overlap)
                // The erase is waited for from the resize's first output on.
                if held.isEmpty { until = now + resizeWait }
                held.append(rest)
                rest = Data()
                var opening = Self.opening(in: held, from: scanFrom)
                if let start = behind {
                    let next = held[start...].prefix(Self.blockOpen.count)
                    if next == Self.blockOpen {
                        opening = start..<(start + next.count)
                    } else if !Self.blockOpen.starts(with: next) {
                        behind = nil
                    }
                }
                if let opening {
                    rest = Data(held[opening.upperBound...])
                    held.removeSubrange(opening.upperBound...)
                    phase = .block(held, body: held.count, from: held.count)
                } else if held.count <= limit {
                    // The erase comes in a frame of its own, ahead of the
                    // block, whose first frame is a whole frame away.
                    if Self.endsErased(held) { until = now + quiet }
                    phase = .resized(held, until: until, behind: behind)
                } else {
                    hand(held, to: &step)
                }
            case .block(var held, let body, let from):
                phase = .passing
                held.append(rest)
                rest = Data()
                if let close = held.range(of: Self.blockClose, in: from..<held.count) {
                    rest = Data(held[close.upperBound...])
                    held.removeSubrange(close.upperBound...)
                    if let body, !held[body..<close.lowerBound].contains(Self.lineFeed) {
                        // Not a history: the status line, which the reprint
                        // follows as a frame of its own.
                        phase = .resized(held, until: now + quiet, behind: held.count)
                        continue
                    }
                    hand(held, to: &step)
                    // The erase stands for a block that opens right behind this one.
                    passedEnd = Self.erase
                    if resizedInBlock {
                        resizedInBlock = false
                        phase = .resized(Data(), until: now + quiet, behind: nil)
                    }
                } else if held.count <= limit {
                    phase = .block(held, body: body, from: max(from, held.count - Self.blockClose.count + 1))
                } else {
                    resizedInBlock = false
                    hand(held, to: &step)
                }
            }
        }
        // What is held is the end of the output so far, and this read is the
        // last of it.
        step.held = min(read.count, heldCount)
        return step
    }

    /// How long the next read may take before what is held is let go; nil
    /// while nothing is held.
    package func patience(at now: Instant) -> Duration? {
        switch phase {
        case .passing: nil
        case .resized(let held, let until, _): held.isEmpty ? nil : max(.zero, now.duration(to: until))
        case .block: quiet
        }
    }

    /// Hands over what is held and lets output pass again: the wait for the
    /// next read ran out, or the output `ended`. A resize that has been given
    /// more time since the wait began keeps what it holds.
    package mutating func release(at now: Instant, ended: Bool = false) -> Data? {
        var step = Step()
        switch phase {
        case .passing:
            return nil
        case .resized(_, let until, _):
            guard ended || now >= until else { return nil }
            giveUp(into: &step)
        case .block(let held, _, _):
            phase = .passing
            resizedInBlock = false
            hand(held, to: &step)
        }
        return step.passed.first
    }

    private var heldCount: Int {
        switch phase {
        case .passing: 0
        case .resized(let held, _, _): held.count
        case .block(let held, _, _): held.count
        }
    }

    private mutating func pass(_ output: Data, into step: inout Step) -> Data {
        if !passedEnd.isEmpty {
            let prefixCount = min(output.count, Self.overlap)
            var boundary = Data(capacity: passedEnd.count + prefixCount)
            boundary.append(passedEnd)
            boundary.append(output.prefix(prefixCount))
            if let opening = Self.opening(in: boundary, from: 0) {
                let cut = max(0, opening.upperBound - Self.blockOpen.count - passedEnd.count)
                if cut > 0 { step.passed.append(Data(output.prefix(cut))) }
                passedEnd = Data()
                reprints = true
                phase = .block(Data(), body: nil, from: 0)
                return Data(output.dropFirst(cut))
            }
        }
        if let opening = Self.opening(in: output, from: 0) {
            let cut = max(0, opening.upperBound - Self.blockOpen.count)
            if cut > 0 { step.passed.append(Data(output.prefix(cut))) }
            passedEnd = Data()
            reprints = true
            phase = .block(Data(), body: nil, from: 0)
            return Data(output.dropFirst(cut))
        }
        if output.count >= Self.overlap {
            passedEnd = Data(output.suffix(Self.overlap))
        } else {
            passedEnd.append(output)
            if passedEnd.count > Self.overlap {
                passedEnd = Data(passedEnd.suffix(Self.overlap))
            }
        }
        step.passed.append(output)
        return Data()
    }

    private mutating func giveUp(into step: inout Step) {
        guard case .resized(let held, _, _) = phase else { return }
        phase = .passing
        guard !held.isEmpty else { return }
        if !presumesResize { reprints = false }
        hand(held, to: &step)
    }

    private mutating func hand(_ held: Data, to step: inout Step) {
        presumesResize = false
        guard !held.isEmpty else { return }
        passedEnd = Data(held.suffix(Self.overlap))
        step.passed.append(held)
    }

    private static func opening(in data: Data, from offset: Int) -> Range<Int>? {
        let count = data.count
        guard offset >= 0, count - offset >= minOpeningCount else { return nil }
        return data.withUnsafeBytes { raw -> Range<Int>? in
            guard let base = raw.baseAddress else { return nil }
            let bytes = raw.bindMemory(to: UInt8.self)
            var pos = offset
            while pos <= count - minOpeningCount {
                guard let found = memchr(base + pos, 0x1B, count - pos - minOpeningCount + 1) else {
                    return nil
                }
                let idx = UnsafeRawPointer(found) - base
                if bytes[idx + 1] == 0x5B, bytes[idx + 2] == 0x33, bytes[idx + 3] == 0x4A {
                    for pattern in openingBytes {
                        let len = pattern.count
                        if idx + len <= count, Self.matches(pattern, in: bytes, at: idx) {
                            return idx..<(idx + len)
                        }
                    }
                    pos = idx + 4
                } else {
                    pos = idx + 1
                }
            }
            return nil
        }
    }

    private static func matches(_ pattern: [UInt8], in bytes: UnsafeBufferPointer<UInt8>, at start: Int) -> Bool {
        for offset in 4..<pattern.count where bytes[start + offset] != pattern[offset] {
            return false
        }
        return true
    }

    /// Whether `data` ends with the erase and as much of an opening as came
    /// with it.
    private static func endsErased(_ data: Data) -> Bool {
        openings.contains { opening in
            (erase.count..<opening.count).contains { $0 <= data.count && data.suffix($0) == opening.prefix($0) }
        }
    }
}

/// Holds a reprint (`HerdrCoreReprint`) until it is all here, so a surface takes
/// it in one write. The core cuts the block into 16 KiB frames; handed over
/// frame by frame, Ghostty waits about a second for the block to close and then
/// draws whatever part has arrived, so the history jumps past on screen for as
/// long as the link takes to carry it. One write is parsed under the terminal
/// lock, and the surface draws the latest screen once.
///
/// Held bytes return their credit as they arrive, or the core would stop at the
/// end of its window and the block would never close; the consumer's later
/// report of the same bytes is not credited again.
///
/// A program that dies inside its block never closes it, and what its shell
/// prints next would be held too. So a block that brings nothing for `quiet`
/// is handed over as it stands, and output passes until the next reprint.
///
/// `resized()` says a resize is going out, which is when a program that
/// reprints erases its screen: what follows is held with the reprint, and let
/// go when none begins in time (`HerdrCoreReprint`).
package final class HerdrCoreReprintHold: Sendable {
    package typealias Read = @Sendable () async throws -> Data?
    package typealias Credit = @Sendable (Int) async -> Void

    /// Two seconds: a 16 KiB frame still arrives within it at 8 KB/s, so a slow
    /// link alone does not end a hold. A resize gets as long to be answered.
    package static let quiet: Duration = .seconds(2)
    /// One second, from a resize's first output to the erase: several times
    /// what Antigravity CLI takes, for a link that stalls in between.
    package static let resizeWait: Duration = .seconds(1)

    private struct State {
        var reprint: HerdrCoreReprint
        var ready: [Data] = []
        var readyHead = 0
        var prepaid = 0
        var pump: TimedReadPump?
        var ended = false
    }

    private let state: Mutex<State>
    private let read: Read
    private let credit: Credit

    package init(
        expecting reprint: TerminalReprint = .unknown,
        limit: Int = HerdrCoreFrame.maximumPayload, quiet: Duration = HerdrCoreReprintHold.quiet,
        resizeWait: Duration = HerdrCoreReprintHold.resizeWait,
        read: @escaping Read, credit: @escaping Credit
    ) {
        state = Mutex(
            State(
                reprint: HerdrCoreReprint(limit: limit, quiet: quiet, resizeWait: resizeWait, expecting: reprint)))
        self.read = read
        self.credit = credit
    }

    package func resized() {
        state.withLock { $0.reprint.resized(at: .now) }
    }

    package func next() async throws -> Data? {
        while true {
            let (output, ended, existingPump, patience) = state.withLock { state -> (Data?, Bool, TimedReadPump?, Duration?) in
                let output: Data?
                if state.readyHead < state.ready.count {
                    output = state.ready[state.readyHead]
                    state.readyHead += 1
                    if state.readyHead >= state.ready.count {
                        state.ready.removeAll(keepingCapacity: true)
                        state.readyHead = 0
                    } else if state.readyHead >= 32 && state.readyHead * 2 >= state.ready.count {
                        state.ready.removeFirst(state.readyHead)
                        state.readyHead = 0
                    }
                } else {
                    output = nil
                }
                return (output, state.ended, state.pump, state.reprint.patience(at: .now))
            }
            if let output { return output }
            if ended { return nil }
            let chunk: Data?
            if existingPump == nil, patience == nil {
                chunk = try await read()
            } else {
                let pump = existingPump ?? TimedReadPump(read)
                if existingPump == nil {
                    state.withLock { $0.pump = pump }
                }
                guard let outcome = await pump.next(within: patience) else {
                    release()
                    continue
                }
                let retirePump = state.withLock { state -> Bool in
                    if case .failure = outcome {
                        state.pump = nil
                        return true
                    }
                    if case .success(nil) = outcome {
                        state.pump = nil
                        return true
                    }
                    if state.reprint.patience(at: .now) == nil {
                        state.pump = nil
                        return true
                    }
                    return false
                }
                if retirePump { pump.stop() }
                chunk = try outcome.get()
            }
            guard let chunk else {
                let stopped = state.withLock { state -> TimedReadPump? in
                    state.ended = true
                    defer { state.pump = nil }
                    return state.pump
                }
                stopped?.stop()
                release(ended: true)
                continue
            }
            let (held, stopped) = state.withLock { state -> (Int, TimedReadPump?) in
                let step = state.reprint.receive(chunk, at: .now)
                state.ready.append(contentsOf: step.passed)
                state.prepaid += step.held
                if state.reprint.patience(at: .now) == nil, let pump = state.pump {
                    state.pump = nil
                    return (step.held, pump)
                }
                return (step.held, nil)
            }
            stopped?.stop()
            if held > 0 { await credit(held) }
        }
    }

    package func consumed(_ count: Int) -> Int {
        state.withLock { state in
            let covered = min(count, state.prepaid)
            state.prepaid -= covered
            return count - covered
        }
    }

    private func release(ended: Bool = false) {
        state.withLock { state in
            if let held = state.reprint.release(at: .now, ended: ended) { state.ready.append(held) }
        }
    }
}

private final class TimedReadPump: Sendable {
    typealias Outcome = Result<Data?, any Error>

    private struct State {
        var demandWaiter: CheckedContinuation<Bool, Never>?
        var pendingDemand = false
        var reading = false
        var stopped = false
        var outcome: Outcome?
        var consumerWaiter: CheckedContinuation<Outcome?, Never>?
        var deadline: ContinuousClock.Instant?
        var timerWakeTarget: ContinuousClock.Instant?
        var timerTask: Task<Void, Never>?
        var readerTask: Task<Void, Never>?
    }

    private let state = Mutex(State())

    init(_ read: @escaping HerdrCoreReprintHold.Read) {
        let task = Task { [weak self] in
            while let self, await self.awaitDemand() {
                let result: Outcome
                do {
                    result = .success(try await read())
                } catch {
                    result = .failure(error)
                }
                self.deliver(result)
                switch result {
                case .failure, .success(nil):
                    return
                case .success(.some):
                    continue
                }
            }
        }
        state.withLock { $0.readerTask = task }
    }

    deinit {
        stop()
    }

    func stop() {
        let (demand, consumer, timer, reader) = state.withLock {
            state -> (
                CheckedContinuation<Bool, Never>?,
                CheckedContinuation<Outcome?, Never>?,
                Task<Void, Never>?,
                Task<Void, Never>?
            ) in
            state.stopped = true
            let demand = state.demandWaiter
            state.demandWaiter = nil
            let consumer = state.consumerWaiter
            state.consumerWaiter = nil
            let timer = state.timerTask
            state.timerTask = nil
            state.timerWakeTarget = nil
            state.deadline = nil
            let reader = state.readerTask
            state.readerTask = nil
            return (demand, consumer, timer, reader)
        }
        demand?.resume(returning: false)
        consumer?.resume(returning: .failure(CancellationError()))
        timer?.cancel()
        if demand == nil { reader?.cancel() }
    }

    func next(within limit: Duration?) async -> Outcome? {
        if Task.isCancelled {
            cancelReader()
            return .failure(CancellationError())
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome?, Never>) in
                let action = state.withLock { state -> (Outcome?, CheckedContinuation<Bool, Never>?, Task<Void, Never>?, ContinuousClock.Instant?) in
                    if state.stopped {
                        return (.failure(CancellationError()), nil, nil, nil)
                    }
                    if let outcome = state.outcome {
                        state.outcome = nil
                        state.deadline = nil
                        return (outcome, nil, nil, nil)
                    }
                    state.consumerWaiter = continuation
                    var demandToResume: CheckedContinuation<Bool, Never>?
                    if !state.reading {
                        state.reading = true
                        if let demand = state.demandWaiter {
                            state.demandWaiter = nil
                            demandToResume = demand
                        } else {
                            state.pendingDemand = true
                        }
                    }
                    guard let limit else {
                        let oldTimer = state.timerTask
                        state.timerTask = nil
                        state.timerWakeTarget = nil
                        state.deadline = nil
                        return (nil, demandToResume, oldTimer, nil)
                    }
                    let target = ContinuousClock.now + limit
                    state.deadline = target
                    if let currentWake = state.timerWakeTarget, currentWake <= target, state.timerTask != nil {
                        return (nil, demandToResume, nil, nil)
                    }
                    let oldTimer = state.timerTask
                    state.timerTask = nil
                    state.timerWakeTarget = target
                    return (nil, demandToResume, oldTimer, target)
                }
                action.2?.cancel()
                action.1?.resume(returning: true)
                if let outcome = action.0 {
                    continuation.resume(returning: outcome)
                    return
                }
                if let target = action.3 {
                    armTimer(until: target)
                }
            }
        } onCancel: {
            self.cancelReader()
        }
    }

    private func armTimer(until target: ContinuousClock.Instant) {
        let timer = Task { [weak self] in
            var wake = target
            while let self {
                do {
                    try await Task.sleep(until: wake, clock: .continuous)
                } catch {
                    return
                }
                let nextWake = self.handleTimerFired()
                if let nextWake {
                    wake = nextWake
                } else {
                    return
                }
            }
        }
        let stale = state.withLock { state -> Bool in
            guard !state.stopped, state.timerWakeTarget == target, state.consumerWaiter != nil else {
                return true
            }
            state.timerTask = timer
            return false
        }
        if stale { timer.cancel() }
    }

    private func handleTimerFired() -> ContinuousClock.Instant? {
        let (waiter, nextWake) = state.withLock { state -> (CheckedContinuation<Outcome?, Never>?, ContinuousClock.Instant?) in
            guard let deadline = state.deadline, state.consumerWaiter != nil else {
                state.timerTask = nil
                state.timerWakeTarget = nil
                return (nil, nil)
            }
            let now = ContinuousClock.now
            if now < deadline {
                state.timerWakeTarget = deadline
                return (nil, deadline)
            }
            let waiter = state.consumerWaiter
            state.consumerWaiter = nil
            state.deadline = nil
            state.timerTask = nil
            state.timerWakeTarget = nil
            return (waiter, nil)
        }
        waiter?.resume(returning: nil)
        return nextWake
    }

    private func awaitDemand() async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let decision = state.withLock { state -> Bool? in
                if state.stopped { return false }
                if state.pendingDemand {
                    state.pendingDemand = false
                    return true
                }
                state.demandWaiter = continuation
                return nil
            }
            if let decision { continuation.resume(returning: decision) }
        }
    }

    private func deliver(_ outcome: Outcome) {
        let waiter = state.withLock { state -> CheckedContinuation<Outcome?, Never>? in
            state.reading = false
            state.deadline = nil
            if let waiter = state.consumerWaiter {
                state.consumerWaiter = nil
                return waiter
            }
            state.outcome = outcome
            return nil
        }
        waiter?.resume(returning: outcome)
    }

    private func cancelReader() {
        let (waiter, demand, timer, reader) = state.withLock { state -> (CheckedContinuation<Outcome?, Never>?, CheckedContinuation<Bool, Never>?, Task<Void, Never>?, Task<Void, Never>?) in
            state.stopped = true
            let waiter = state.consumerWaiter
            state.consumerWaiter = nil
            let demand = state.demandWaiter
            state.demandWaiter = nil
            let timer = state.timerTask
            state.timerTask = nil
            state.timerWakeTarget = nil
            state.deadline = nil
            let reader = state.readerTask
            state.readerTask = nil
            return (waiter, demand, timer, reader)
        }
        timer?.cancel()
        demand?.resume(returning: false)
        reader?.cancel()
        waiter?.resume(returning: .failure(CancellationError()))
    }
}
