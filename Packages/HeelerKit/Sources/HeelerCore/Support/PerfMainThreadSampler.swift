import Darwin
import Foundation
import Synchronization

/// Takes the main thread's stack while a frame is overdue, so a hitch names
/// the code that held it even where no span was placed.
///
/// A watchdog thread reads when the last frame came. Once one is half a
/// frame overdue, it signals the main thread, whose handler walks its own
/// frame pointers into a fixed buffer: no lock, no allocation. The addresses
/// are resolved later, off both threads. Only started by `PerfTrace`, so a
/// build without the trace on installs no handler and starts no thread.
package enum PerfMainThreadSampler {
    package struct Sample: Sendable {
        /// Seconds the frame was overdue when the stack was taken.
        package let overdue: Double
        /// Where the main thread was executing, from the signal's context.
        package let pc: UInt
        /// Return addresses, the handler's own frames first.
        package let frames: [UInt]

        package init(overdue: Double, pc: UInt, frames: [UInt]) {
            self.overdue = overdue
            self.pc = pc
            self.frames = frames
        }
    }

    private static let signal = SIGUSR2
    /// The first stacks of a stall come close together, to catch a short
    /// one; a long stall then gets a few more, further apart.
    private static let denseSamples = 8
    private static let mostSamples = 16
    private static let denseSpacing: UInt64 = 8_000_000
    private static let sparseSpacing: UInt64 = 50_000_000
    private static let pollMicroseconds: UInt32 = 4_000
    /// How far into a stack the handler's own frames can reach.
    private static let handlerDepth = 8
    package static let innermostKept = 160
    package static let outermostKept = 60

    private static let samples = Mutex<[Sample]>([])

    /// Called on the main thread, once.
    package static func start() {
        guard !perfSamplerStarted.exchange(true, ordering: .relaxed) else { return }
        // Everything the handler touches exists before a signal can arrive:
        // a first use inside the handler would run a lazy initializer there.
        perfSampleBuffer.initialize(repeating: nil, count: Int(perfSampleCapacity))
        perfSampleCount = 0
        perfSamplePC = 0
        perfSampleState.store(PerfSampleState.idle, ordering: .relaxed)
        perfMainThread = pthread_self()

        var action = sigaction()
        action.__sigaction_u.__sa_sigaction = { _, _, context in
            let saved = errno
            if perfSampleState.compareExchange(
                expected: PerfSampleState.requested,
                desired: PerfSampleState.writing,
                ordering: .sequentiallyConsistent
            ).exchanged {
                perfSampleCount = backtrace(perfSampleBuffer, perfSampleCapacity)
                perfSamplePC = perfProgramCounter(context)
                perfSampleState.store(PerfSampleState.ready, ordering: .sequentiallyConsistent)
            }
            errno = saved
        }
        sigemptyset(&action.sa_mask)
        // On the thread's alternate stack where it has one, as runtimes that
        // manage their own stacks require of every handler in the process.
        action.sa_flags = SA_SIGINFO | SA_RESTART | SA_ONSTACK
        sigaction(signal, &action, nil)

        let thread = Thread { watch() }
        thread.name = "dev.bybee.heeler.perf-sampler"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// The main thread says a frame came, and how long one lasts.
    package static func noteFrame(interval: Double) {
        perfFrameNanoseconds.store(UInt64(max(interval, 0) * 1_000_000_000), ordering: .relaxed)
        perfLastFrame.store(clock_gettime_nsec_np(CLOCK_UPTIME_RAW), ordering: .relaxed)
    }

    /// No frame is due while the app is not in front.
    package static func pause() {
        perfLastFrame.store(0, ordering: .relaxed)
    }

    /// The stacks taken since the last call.
    package static func takeSamples() -> [Sample] {
        samples.withLock { taken in
            guard !taken.isEmpty else { return [] }
            defer { taken.removeAll(keepingCapacity: true) }
            return taken
        }
    }

    private static func watch() {
        var origin: UInt64 = 0
        var taken = 0
        var lastSample: UInt64 = 0
        while true {
            usleep(pollMicroseconds)
            let last = perfLastFrame.load(ordering: .relaxed)
            guard last != 0 else { continue }
            if last != origin {
                origin = last
                taken = 0
                lastSample = 0
            }
            let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let frame = max(perfFrameNanoseconds.load(ordering: .relaxed), 4_000_000)
            guard now > last, now - last >= frame + frame / 2, taken < mostSamples else { continue }
            let spacing = taken < denseSamples ? denseSpacing : sparseSpacing
            guard now - lastSample >= spacing, let sample = capture(overdue: now - last - frame) else { continue }
            // The frame came while the stack was being taken: not a stall's.
            guard perfLastFrame.load(ordering: .relaxed) == last else { continue }
            samples.withLock { $0.append(sample) }
            taken += 1
            lastSample = now
        }
    }

    private static func capture(overdue: UInt64) -> Sample? {
        guard let main = perfMainThread else { return nil }
        _ = perfSampleState.compareExchange(
            expected: PerfSampleState.ready,
            desired: PerfSampleState.idle,
            ordering: .sequentiallyConsistent)
        guard perfSampleState.compareExchange(
            expected: PerfSampleState.idle,
            desired: PerfSampleState.requested,
            ordering: .sequentiallyConsistent
        ).exchanged else {
            return nil
        }
        guard pthread_kill(main, signal) == 0 else {
            _ = perfSampleState.compareExchange(
                expected: PerfSampleState.requested,
                desired: PerfSampleState.idle,
                ordering: .sequentiallyConsistent)
            return nil
        }
        var waited = 0
        while perfSampleState.load(ordering: .sequentiallyConsistent) != PerfSampleState.ready {
            guard waited < 200 else {
                _ = perfSampleState.compareExchange(
                    expected: PerfSampleState.requested,
                    desired: PerfSampleState.idle,
                    ordering: .sequentiallyConsistent)
                return nil
            }
            usleep(50)
            waited += 1
        }
        let count = Int(max(0, min(perfSampleCount, perfSampleCapacity)))
        let frames = (0..<count).map { UInt(bitPattern: perfSampleBuffer[$0]) }
        let pc = perfSamplePC
        perfSampleState.store(PerfSampleState.idle, ordering: .sequentiallyConsistent)
        return Sample(overdue: Double(overdue) / 1_000_000_000, pc: pc, frames: frames)
    }

    /// The stack as text, innermost first, without the handler's own frames.
    /// A SwiftUI update under a collection view layout runs hundreds of
    /// frames deep: such a stack keeps both ends, where the thread was and
    /// what led there, and says how many frames it left out between them.
    package static func symbolicated(_ sample: Sample, resolve: (UInt) -> String) -> [String] {
        var addresses = sample.frames[...]
        // The handler's frames end at the signal trampoline, a few frames in.
        let handler = addresses.prefix(handlerDepth)
        if let trampoline = handler.lastIndex(where: { resolve($0).contains(" _sigtramp+") }) {
            addresses = addresses[(trampoline + 1)...]
        }
        var frames: [String] = sample.pc != 0 ? [resolve(sample.pc)] : []
        let omitted = addresses.count - innermostKept - outermostKept
        guard omitted > 0 else { return frames + addresses.map(resolve) }
        frames += addresses.prefix(innermostKept).map(resolve)
        frames.append("… \(omitted) frames")
        frames += addresses.suffix(outermostKept).map(resolve)
        return frames
    }

    /// `image symbol+offset`, the symbol still mangled, or the offset into
    /// the image where it has no symbol, which `atos` resolves with a dSYM.
    package static func describe(_ address: UInt) -> String {
        var info = Dl_info()
        guard dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0 else {
            return "? 0x" + String(address, radix: 16)
        }
        let image = info.dli_fname.map { String(cString: $0) }.map { path in
            path.split(separator: "/").last.map(String.init) ?? path
        } ?? "?"
        if let name = info.dli_sname, let start = info.dli_saddr {
            return "\(image) \(String(cString: name))+\(address &- UInt(bitPattern: start))"
        }
        return "\(image) 0x" + String(address &- UInt(bitPattern: info.dli_fbase), radix: 16)
    }
}

private enum PerfSampleState {
    static var idle: UInt8 { 0 }
    static var requested: UInt8 { 1 }
    static var writing: UInt8 { 2 }
    static var ready: UInt8 { 3 }
}

private let perfSampleCapacity: Int32 = 1024
private nonisolated(unsafe) let perfSampleBuffer =
    UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: Int(perfSampleCapacity))
private nonisolated(unsafe) var perfSampleCount: Int32 = 0
private nonisolated(unsafe) var perfSamplePC: UInt = 0
private nonisolated(unsafe) var perfMainThread: pthread_t?
private let perfSampleState = Atomic<UInt8>(PerfSampleState.idle)
private let perfSamplerStarted = Atomic<Bool>(false)
/// When the last frame came, on the uptime clock; 0 while none is due.
private let perfLastFrame = Atomic<UInt64>(0)
private let perfFrameNanoseconds = Atomic<UInt64>(16_666_667)

private func perfProgramCounter(_ context: UnsafeMutableRawPointer?) -> UInt {
    guard let machine = context?.assumingMemoryBound(to: ucontext_t.self).pointee.uc_mcontext else { return 0 }
    #if arch(arm64)
        return UInt(machine.pointee.__ss.__pc)
    #elseif arch(x86_64)
        return UInt(machine.pointee.__ss.__rip)
    #else
        return 0
    #endif
}
