import Darwin
import Foundation
import Synchronization

/// The remote object one interactive PTY Attach resolves.
///
/// Agent Attach addresses herdr's Agent-facing command with a Pane id. An
/// ordinary shell terminal instead addresses `herdr terminal attach` with the
/// terminal id returned by `tab.create`. Keeping the distinction in the
/// request prevents UI code from selecting remote commands itself.
package enum TerminalAttachTarget: Sendable, Hashable {
    case agentPane(String)
    case terminal(String)

    package var identifier: String {
        switch self {
        case .agentPane(let identifier), .terminal(let identifier):
            identifier
        }
    }
}

/// How a viewer joins a herdr-core Terminal, which has no Take Over: any viewer
/// that is not only observing may type, and the last one to type, resize or
/// take focus sets the Terminal's size.
package enum TerminalViewerRole: Sendable, Equatable {
    /// Sets the Terminal's size on arrival.
    case interactive
    /// Back after a dropped line: sets the size only once it is active again.
    case resumed
    /// Watches only: its input and size count for nothing.
    case observe
}

/// What a viewer's own terminal looks like, which a core uses to answer the
/// program's display queries.
package struct TerminalDisplayFacts: Sendable, Equatable {
    package struct CellPixels: Sendable, Equatable {
        package let width: Int
        package let height: Int

        package init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    /// Default foreground as `#rrggbb`.
    package var foreground: String?
    /// Default background as `#rrggbb`.
    package var background: String?
    /// Cursor color as `#rrggbb`.
    package var cursor: String?
    package var cell: CellPixels?

    package init(foreground: String? = nil, background: String? = nil, cursor: String? = nil, cell: CellPixels? = nil) {
        self.foreground = foreground
        self.background = background
        self.cursor = cursor
        self.cell = cell
    }
}

/// Whether anyone is looking at a retained terminal. Only a herdr-core or tmux
/// attach passes this on: a hidden one yields its size and reports no focus.
package enum TerminalViewerPresence: Sendable, Equatable {
    case viewed(TerminalDisplayFacts?)
    case hidden
    case factsChanged(TerminalDisplayFacts)
}

/// What is known, before any of its output, of how a Terminal's program
/// answers a resize (`HerdrCoreReprintHold`).
package enum TerminalReprint: Sendable, Equatable {
    /// Nothing: an attach finds out from the output.
    case unknown
    /// The program prints its whole history again after every resize.
    case afterResize
    /// It does, and this attach resizes its Terminal, so a reprint follows the
    /// first paint.
    case afterAttach
}

/// One interactive terminal request: its typed remote target, how it joins
/// (herdr's takeover flag, a core's viewer role and display facts), and the
/// initial geometry.
package struct TerminalAttachRequest: Sendable, Equatable {
    package let target: TerminalAttachTarget
    package let takeover: Bool
    package let viewer: TerminalViewerRole
    /// Whether a surface is showing this attach now. On a reconnect while
    /// shown, `viewer` is `.resumed` for a core while `isViewed` stays true.
    package let isViewed: Bool
    package let displayFacts: TerminalDisplayFacts?
    /// The surface this attach paints already holds its scrollback, so a server
    /// that can send it should not send it again.
    package let surfaceHasHistory: Bool
    package let cols: Int
    package let rows: Int
    /// The core this attach means, on a herdr-core Host. It goes to no other,
    /// since an address means another Terminal there.
    package var coreID: String?
    /// What a herdr-core Host knows of the program's reprints.
    package var reprint = TerminalReprint.unknown

    package init(
        target: TerminalAttachTarget,
        takeover: Bool = false,
        viewer: TerminalViewerRole = .interactive,
        isViewed: Bool? = nil,
        displayFacts: TerminalDisplayFacts? = nil,
        surfaceHasHistory: Bool = false,
        cols: Int,
        rows: Int
    ) {
        self.target = target
        self.takeover = takeover
        self.viewer = viewer
        self.isViewed = isViewed ?? (viewer == .interactive)
        self.displayFacts = displayFacts
        self.surfaceHasHistory = surfaceHasHistory
        self.cols = cols
        self.rows = rows
    }

    /// Compatibility spelling for existing Agent Attach callers. New call
    /// sites that can target more than an Agent use the typed initializer.
    package init(target: String, takeover: Bool = false, cols: Int, rows: Int) {
        self.init(
            target: .agentPane(target),
            takeover: takeover,
            cols: cols,
            rows: rows)
    }
}

/// The handshake that separates an attach channel's pre-attach noise from
/// the attach session itself.
///
/// OpenSSH still hands every exec request to the remote account shell as
/// `shell -c command`, even when Heeler requests a PTY and an exec together
/// (no interactive login shell, no socat bootstrap). The account shell or SSH
/// session can still emit generic startup or rc chatter before the `printf` of
/// this marker and the subsequent `exec herdr agent attach`. None of that
/// belongs on the terminal: it would paint until the TUI's first frame wiped
/// it, a flash of unrelated output on every attach.
///
/// So the attach exec command prints this marker immediately before it
/// execs attach, and everything up to it is dropped. Printing it as real
/// control bytes is what makes it unambiguous: chatter that contains the
/// literal text `\033` has no ESC byte, so it cannot open the gate. APC is the
/// one string terminals are required to ignore, which keeps a stray copy
/// harmless.
package enum AttachBootstrapHandshake {
    package static let marker = Data("\u{1B}_heeler-attach\u{1B}\\".utf8)
    /// `marker` as a `printf` format. Octal throughout: the format has to
    /// survive the Host's account shell (fish included) and `/bin/sh` before
    /// printf ever sees it, and octal escapes are the portable spelling.
    package static let markerPrintfFormat = "\\033_heeler-attach\\033\\134"
}

/// Holds an attach channel's output back until the bootstrap handshake lands.
///
/// The withheld bytes are buffered rather than dropped: a channel that dies
/// before the handshake has said everything it is ever going to say in that
/// startup diagnostic, so `flush()` hands it back.
package struct AttachBootstrapGate {
    /// A ceiling for a channel that never handshakes. The tail is what
    /// carries the failure, and it stays far longer than the marker, so a
    /// marker split across chunks still matches after a trim.
    package static let maximumWithheldBytes = 8 * 1024

    package private(set) var isOpen = false
    private var withheld = Data()

    package init() {}

    /// The bytes the terminal should paint: nothing until the marker arrives,
    /// everything after it once it has.
    package mutating func admit(_ bytes: Data) -> Data {
        if isOpen { return bytes }
        withheld.append(bytes)
        guard let marker = withheld.range(of: AttachBootstrapHandshake.marker) else {
            if withheld.count > Self.maximumWithheldBytes {
                withheld = Data(withheld.suffix(Self.maximumWithheldBytes))
            }
            return Data()
        }
        isOpen = true
        let session = Data(withheld[marker.upperBound...])
        withheld = Data()
        return session
    }

    /// The withheld noise, for a channel that ended before it handshook.
    /// Empty once the gate is open — by then the noise is long past.
    package mutating func flush() -> Data {
        guard !isOpen else { return Data() }
        defer { withheld = Data() }
        return withheld
    }
}

/// Drops herdr's direct-attach startup probe from attach output (#451).
///
/// herdr 0.9.4's `agent attach` and `terminal attach` set the terminal up
/// before their handshake and, once in the alternate screen, query it: a
/// DECRQM for SGR pixel mouse, then DA1. herdr waits up to 250 ms for the
/// answer. One that arrives later, as it does over a slow link, reaches the
/// Pane as typed input. With the probe gone, the terminal never answers.
///
/// The probe starts 138 bytes after the bootstrap marker in 0.9.4's output,
/// so only the first 4 KiB after the marker are searched, and only the first
/// probe found there is removed. Every byte after it, or after the window,
/// passes unchanged. At most 15 bytes, the start of a probe split across
/// reads, are held back until the next read settles them; `finish()` hands
/// them on when the output ends.
package struct HerdrStartupProbeFilter {
    /// The probe shapes herdr writes: direct attach's, and its client
    /// shell's, which adds the kitty keyboard query.
    package static let probes = [
        Data("\u{1B}[?1016$p\u{1B}[c".utf8),
        Data("\u{1B}[?1016$p\u{1B}[?u\u{1B}[c".utf8),
    ]

    /// How far after the marker a probe may start and still be herdr's.
    package static let scanWindow = 4 * 1024

    private var isScanning: Bool
    /// The bytes after the marker already handed on.
    private var scanned = 0
    /// A trailing partial probe, held until the next read completes or
    /// refutes it.
    private var held = Data()

    /// A disabled filter passes every byte through, for a channel that never
    /// carries the probe.
    package init(isEnabled: Bool) {
        isScanning = isEnabled
    }

    /// The bytes the terminal should paint, given the next bytes after the
    /// bootstrap marker.
    package mutating func filter(_ bytes: Data) -> Data {
        guard isScanning else { return bytes }
        var data = held
        data.append(bytes)
        held = Data()
        // Offsets into `data` below this still lie inside the window.
        let limit = Self.scanWindow - scanned
        if let probe = Self.earliestProbe(in: data) {
            isScanning = false
            if data.distance(from: data.startIndex, to: probe.lowerBound) < limit {
                data.removeSubrange(probe)
            }
            return data
        }
        let heldStart = data.count - Self.trailingProbePrefixLength(of: data)
        guard heldStart < limit else {
            isScanning = false
            return data
        }
        held = Data(data.dropFirst(heldStart))
        scanned += heldStart
        return Data(data.prefix(heldStart))
    }

    /// The partial probe still held when the output ends: no read is left to
    /// complete it, so it is output like any other.
    package mutating func finish() -> Data {
        isScanning = false
        defer { held = Data() }
        return held
    }

    private static func earliestProbe(in data: Data) -> Range<Data.Index>? {
        probes.compactMap { data.range(of: $0) }.min { $0.lowerBound < $1.lowerBound }
    }

    /// The length of the longest suffix of `data` that is a proper prefix of
    /// a probe.
    private static func trailingProbePrefixLength(of data: Data) -> Int {
        probes.map { probe in
            for length in stride(from: min(probe.count - 1, data.count), to: 0, by: -1)
            where data.suffix(length).elementsEqual(probe.prefix(length)) {
                return length
            }
            return 0
        }.max() ?? 0
    }
}

/// The last thing an attach command said before it exited, as one line a
/// failure message can quote (#431).
///
/// herdr's own error line ("herdr: lost connection to server: ...") reaches
/// the terminal, but the Session Ended card covers it, and the exit status
/// alone does not say which herdr failed or why. This keeps a bounded tail of
/// the output that was outside the alternate screen and extracts one line
/// from it.
///
/// Alternate-screen content is never retained: it is a TUI's screen, which
/// can show anything, secrets included. Output recorded before the first
/// alternate-screen entry, or after the last leave, is ordinary command
/// output. A command that exits while still inside the alternate screen has
/// no line to quote.
///
/// One flag is enough because the only alternate-screen switches in an attach
/// stream are herdr's own: `herdr terminal attach` draws the pane through its
/// cell-diff renderer (`RenderEncoding::TerminalAnsi` in herdr 0.8.2 and
/// later), which never forwards the inner application's mode switches.
package struct AttachExitDiagnostic {
    /// The retained tail. herdr's failure is its last line or two.
    package static let maximumRetainedBytes = 4 * 1024
    /// The quoted line's ceiling, in characters, including the ellipsis.
    package static let maximumLineLength = 120
    /// Longest escape sequence held back while waiting for the rest of a
    /// mode switch split across chunks. Real mode switches are far shorter.
    private static let maximumCarriedBytes = 32

    private var isInAlternateScreen = false

    package init() {}
    /// Output outside the alternate screen since the last leave, or since the
    /// start when it was never entered. Bounded to the tail.
    private var retained: [UInt8] = []
    private var didTruncate = false
    /// A trailing escape sequence that may be an incomplete mode switch.
    private var carried: [UInt8] = []

    package mutating func record(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        if carried.isEmpty {
            chunk.withUnsafeBytes { raw in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                scan(UnsafeBufferPointer(start: base, count: raw.count))
            }
            return
        }
        var bytes = carried
        carried = []
        bytes.append(contentsOf: chunk)
        bytes.withUnsafeBufferPointer { scan($0) }
    }

    private mutating func scan(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard let base = bytes.baseAddress else { return }
        let count = bytes.count
        var index = 0
        var runStart = 0
        while index < count {
            guard let found = memchr(base.advanced(by: index), 0x1B, count - index) else {
                retain(bytes, from: runStart, to: count)
                return
            }
            let escIndex = UnsafePointer(found.assumingMemoryBound(to: UInt8.self)) - base
            switch Self.modeSwitch(in: bytes, at: escIndex) {
            case .incomplete:
                retain(bytes, from: runStart, to: escIndex)
                carried = Array(UnsafeBufferPointer(rebasing: bytes[escIndex..<count]))
                return
            case .notAModeSwitch:
                index = escIndex + 1
            case .modeSwitch(let entersAlternateScreen, let end):
                retain(bytes, from: runStart, to: escIndex)
                if let entersAlternateScreen {
                    if entersAlternateScreen != isInAlternateScreen {
                        retained = []
                        didTruncate = false
                    }
                    isInAlternateScreen = entersAlternateScreen
                }
                index = end
                runStart = end
            }
        }
        retain(bytes, from: runStart, to: count)
    }

    /// The line to quote, or nil when the command left nothing quotable.
    package var line: String? {
        guard !isInAlternateScreen else { return nil }
        var bytes = Array(retained.suffix(Self.maximumRetainedBytes))
        bytes.append(contentsOf: carried)
        var text = String(decoding: bytes, as: UTF8.self)
        if didTruncate || retained.count > Self.maximumRetainedBytes,
            let firstBreak = text.firstIndex(where: \.isNewline)
        {
            // The first line was cut mid-way, possibly inside an escape
            // sequence or a UTF-8 scalar; drop it rather than quote debris.
            text = String(text[text.index(after: firstBreak)...])
        }
        return Self.line(fromOutput: text)
    }

    /// Picks the line to quote from command output already decoded as text.
    package static func line(fromOutput output: String) -> String? {
        let lines = sanitized(output)
            // `isNewline`, because "\r\n" is one Character equal to neither.
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        // An explicit error line beats whatever usage text follows it: clap
        // prints "error: ...", herdr "herdr: ...", a Rust main "Error: ...".
        let chosen =
            lines.last(where: { line in
                let lowered = line.lowercased()
                return lowered.hasPrefix("error:") || lowered.hasPrefix("herdr:")
            })
            ?? lines.last(where: { !isHint($0) })
            ?? lines.last
        guard let chosen else { return nil }
        guard chosen.count > maximumLineLength else { return chosen }
        return String(chosen.prefix(maximumLineLength - 1)) + "…"
    }

    /// Trailing advice that never explains a failure on its own.
    private static func isHint(_ line: String) -> Bool {
        let lowered = line.lowercased()
        return lowered.hasPrefix("note:") || lowered.hasPrefix("for more information")
    }

    private mutating func retain(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int) {
        guard !isInAlternateScreen, end > start else { return }
        retained.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[start..<end]))
        if retained.count > 2 * Self.maximumRetainedBytes {
            retained.removeFirst(retained.count - Self.maximumRetainedBytes)
            didTruncate = true
        }
    }

    private enum ModeSwitchScan {
        case incomplete
        case notAModeSwitch
        case modeSwitch(entersAlternateScreen: Bool?, end: Int)
    }

    private static func modeSwitch(in bytes: UnsafeBufferPointer<UInt8>, at start: Int) -> ModeSwitchScan {
        let count = bytes.count
        if start + 1 >= count {
            return count - start <= maximumCarriedBytes ? .incomplete : .notAModeSwitch
        }
        guard bytes[start + 1] == UInt8(ascii: "[") else { return .notAModeSwitch }
        if start + 2 >= count {
            return count - start <= maximumCarriedBytes ? .incomplete : .notAModeSwitch
        }
        guard bytes[start + 2] == UInt8(ascii: "?") else { return .notAModeSwitch }
        var index = start + 3
        var switchesScreen = false
        var current = 0
        while index < count {
            let byte = bytes[index]
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                current = min(current * 10 + Int(byte - UInt8(ascii: "0")), 100_000)
            case UInt8(ascii: ";"):
                if current == 1049 || current == 1047 || current == 47 {
                    switchesScreen = true
                }
                current = 0
            case UInt8(ascii: "h"), UInt8(ascii: "l"):
                if current == 1049 || current == 1047 || current == 47 {
                    switchesScreen = true
                }
                return .modeSwitch(
                    entersAlternateScreen: switchesScreen ? byte == UInt8(ascii: "h") : nil,
                    end: index + 1)
            default:
                return .notAModeSwitch
            }
            index += 1
            if index - start > maximumCarriedBytes { return .notAModeSwitch }
        }
        return .incomplete
    }

    /// Removes escape sequences, control characters, and bidirectional
    /// formatting, keeping line breaks and tabs.
    private static func sanitized(_ text: String) -> String {
        enum State {
            case text
            case escape
            case escapeIntermediate
            case controlSequence
            case controlString
            case controlStringEscape
        }
        var result = String.UnicodeScalarView()
        var state = State.text
        for scalar in text.unicodeScalars {
            let value = scalar.value
            switch state {
            case .text:
                if value == 0x1B {
                    state = .escape
                } else if value == 0x0A || value == 0x0D || value == 0x09 {
                    result.append(scalar)
                } else if value < 0x20 || (0x7F...0x9F).contains(value)
                    || isBidiFormatting(value)
                {
                    continue
                } else {
                    result.append(scalar)
                }
            case .escape:
                switch value {
                case 0x5B:  // [
                    state = .controlSequence
                case 0x5D, 0x50, 0x58, 0x5E, 0x5F:  // ] P X ^ _
                    state = .controlString
                case 0x20...0x2F:
                    state = .escapeIntermediate
                case 0x1B:
                    state = .escape
                default:
                    state = .text
                }
            case .escapeIntermediate:
                if !(0x20...0x2F).contains(value) { state = .text }
            case .controlSequence:
                if (0x40...0x7E).contains(value) {
                    state = .text
                } else if value == 0x1B {
                    state = .escape
                } else if value == 0x0A || value == 0x0D {
                    // A line break aborts a malformed sequence; keep the break.
                    result.append(scalar)
                    state = .text
                }
            case .controlString:
                if value == 0x07 {
                    state = .text
                } else if value == 0x1B {
                    state = .controlStringEscape
                }
            case .controlStringEscape:
                state = value == 0x5C ? .text : (value == 0x1B ? .controlStringEscape : .controlString)
            }
        }
        return String(result)
    }

    private static func isBidiFormatting(_ value: UInt32) -> Bool {
        value == 0x200E || value == 0x200F || value == 0x061C
            || (0x202A...0x202E).contains(value) || (0x2066...0x2069).contains(value)
    }
}

/// Input riding down a live Attach session. Keystrokes and resizes are
/// reliable, while touch scrolling is bounded and may be coalesced.
package enum TerminalAttachInput: Sendable, Equatable {
    case keystrokes(Data)
    case scroll(Data)
    case resize(cols: Int, rows: Int)
}

package enum TerminalAttachInputError: Error, Equatable {
    /// The session ended with these bytes still on this side.
    case sessionEnded
    /// The session could not take these bytes now and never sent them, but
    /// goes on: a writer throws it for input to skip, and the queue moves on
    /// to what follows.
    case notSent
}

/// Pastes for a Server Kind whose server sends a paste to the program itself,
/// framed as the terminal's modes say (Rex, ADR 0052). The view then never
/// frames a paste with bracket markers of its own.
package struct TerminalAttachPaster: Sendable {
    /// Why `text` cannot go as one paste, in words for the user; nil when it can.
    package let refusal: @Sendable (_ text: String) -> String?
    /// Queues `text` as one paste, in order with everything else the view sends.
    package let paste: @Sendable (_ text: String) -> Void

    package init(refusal: @escaping @Sendable (_ text: String) -> String?, paste: @escaping @Sendable (_ text: String) -> Void) {
        self.refusal = refusal
        self.paste = paste
    }
}

package enum TmuxSendWriteOutcome: Equatable, Sendable {
    /// tmux answered `%end`.
    case left
    /// Nothing reached the Pane: the client had already ended, or tmux answered
    /// `%error` and any buffer was deleted.
    case notLeft
    /// The command left this side and tmux never answered `%end` or `%error`.
    case unknown
}

/// One `capture-pane` on the Attach's control client.
package enum TmuxPaneCapture: Equatable, Sendable {
    /// The Pane's screen, lines joined the way `capture-pane -p` prints them.
    case text(String)
    /// The client had ended, or tmux answered `%error`.
    case notLeft
    /// The command left this side and tmux never answered.
    case unknown
}

/// Checked Send's control-client operations on one tmux Attach (ADR 0045).
package struct TmuxAttachSend: Sendable {
    package typealias Sleep = @Sendable (Duration) async throws -> Void

    package let bracketedPaste: @Sendable () async -> TmuxBracketedPaste
    package let paste: @Sendable (String, @escaping Sleep) async -> TmuxSendWriteOutcome
    package let sendKey: @Sendable (String, @escaping Sleep) async -> TmuxSendWriteOutcome
    package let sendText: @Sendable (String, @escaping Sleep) async -> TmuxSendWriteOutcome
    package let sendHexByte: @Sendable (UInt8, @escaping Sleep) async -> TmuxSendWriteOutcome
    /// Whether tmux can encode `key` for the Pane's program now (`nil` once the
    /// control client has ended).
    package let canSendKey: @Sendable (TmuxKey, @escaping Sleep) async -> Bool?
    /// The Pane's screen, after anything already queued on this Attach.
    package let capturePane: @Sendable (@escaping Sleep) async -> TmuxPaneCapture
    package let settle: @Sendable (@escaping Sleep) async -> TmuxSendWriteOutcome

    package init(bracketedPaste: @escaping @Sendable () async -> TmuxBracketedPaste, paste: @escaping @Sendable (String, @escaping Sleep) async -> TmuxSendWriteOutcome, sendKey: @escaping @Sendable (String, @escaping Sleep) async -> TmuxSendWriteOutcome, sendText: @escaping @Sendable (String, @escaping Sleep) async -> TmuxSendWriteOutcome, sendHexByte: @escaping @Sendable (UInt8, @escaping Sleep) async -> TmuxSendWriteOutcome, canSendKey: @escaping @Sendable (TmuxKey, @escaping Sleep) async -> Bool?, capturePane: @escaping @Sendable (@escaping Sleep) async -> TmuxPaneCapture, settle: @escaping @Sendable (@escaping Sleep) async -> TmuxSendWriteOutcome) {
        self.bracketedPaste = bracketedPaste
        self.paste = paste
        self.sendKey = sendKey
        self.sendText = sendText
        self.sendHexByte = sendHexByte
        self.canSendKey = canSendKey
        self.capturePane = capturePane
        self.settle = settle
    }
}

/// The live PTY's mixed-reliability input queue.
///
/// Keystrokes and resizes are reliable and ordered. Touch scrolling is an
/// ephemeral viewport intent: keeping every momentum row under backpressure
/// only makes stale scrolling delay later keyboard input. Scroll rows are
/// therefore coalesced, bounded, expired after 200 ms, and discarded as soon
/// as a reliable key arrives. The writer takes an item only after the previous
/// SSH write completes, so freshness is checked at the last useful moment.
package final class TerminalAttachInputQueue: Sendable {
    package static let maximumPendingScrollRows = 12
    package static let maximumScrollRowsPerWrite = 3
    package static let scrollPacingInterval = Duration.milliseconds(33)
    package static let scrollLifetime = Duration.milliseconds(200)

    private struct PendingScroll: Sendable {
        let sequence: Data
        var rows: Int
        let expiresAt: ContinuousClock.Instant
    }

    private typealias Acknowledgement = CheckedContinuation<Void, any Error>

    private enum ReliablePayload: Sendable {
        case input(TerminalAttachInput)
        case action(@Sendable () async throws -> Void)
    }

    private struct ReliableItem: Sendable {
        let payload: ReliablePayload
        var acknowledgement: Acknowledgement?
    }

    private struct State: ~Copyable {
        var reliable: [ReliableItem] = []
        var pendingScroll: PendingScroll?
        var waiter: CheckedContinuation<Void, Never>?
        var scrollPaceWaiter: CheckedContinuation<Void, Never>?
        var scrollPaceGeneration: UInt64 = 0
        var scrollPaceElapsed = false
        var isFinished = false
        var inFlightAcknowledgement: Acknowledgement?
        var hasStoppedPumping = false
    }

    private enum NextDecision {
        case wait
        case resume(ReliablePayload?)
    }

    private let state = Mutex(State())
    private let now: @Sendable () -> ContinuousClock.Instant

    package init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.now = now
    }

    package func send(_ keystrokes: Data) {
        guard !keystrokes.isEmpty else { return }
        enqueueReliable(ReliableItem(payload: .input(.keystrokes(keystrokes))), discardingPendingScroll: true)
    }

    /// `send` that returns once the writer has written the bytes, in the same
    /// order as everything else. It throws what the write threw, or
    /// `TerminalAttachInputError.sessionEnded` when the bytes were never written.
    /// Cancelling the caller changes nothing: the bytes stay queued.
    package func sendAcknowledged(_ keystrokes: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: Acknowledgement) in
            let isOpen = state.withLock { !$0.isFinished && !$0.hasStoppedPumping }
            guard isOpen else {
                continuation.resume(throwing: TerminalAttachInputError.sessionEnded)
                return
            }
            enqueueReliable(
                ReliableItem(payload: .input(.keystrokes(keystrokes)), acknowledgement: continuation),
                discardingPendingScroll: true)
        }
    }

    /// Runs `action` in FIFO order with queued keystrokes and resizes, throwing
    /// what `action` threw or `TerminalAttachInputError.sessionEnded` if the
    /// queue ended before `action` finished.
    package func performAcknowledged(_ action: @escaping @Sendable () async throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: Acknowledgement) in
            let isOpen = state.withLock { !$0.isFinished && !$0.hasStoppedPumping }
            guard isOpen else {
                continuation.resume(throwing: TerminalAttachInputError.sessionEnded)
                return
            }
            enqueueReliable(
                ReliableItem(payload: .action(action), acknowledgement: continuation),
                discardingPendingScroll: true)
        }
    }

    /// Runs `action` in FIFO order with queued keystrokes and resizes, for a
    /// caller that does not wait to hear of it. What it throws goes nowhere.
    package func perform(_ action: @escaping @Sendable () async throws -> Void) {
        enqueueReliable(ReliableItem(payload: .action(action)), discardingPendingScroll: true)
    }

    /// Takes the keystrokes queued at the head, each write whole, up to the
    /// first that someone waits on or anything that is not keystrokes, so a
    /// writer can send them along with the write in hand.
    package func takeQueuedKeystrokes() -> [Data] {
        state.withLock { state in
            var taken: [Data] = []
            while let item = state.reliable.first, item.acknowledgement == nil,
                case .input(.keystrokes(let data)) = item.payload
            {
                taken.append(data)
                state.reliable.removeFirst()
            }
            return taken
        }
    }

    /// Drops everything queued and takes nothing more, for input whose fate
    /// is in doubt, which nothing may follow. Whoever waits on queued bytes
    /// hears they never left, and the pump stops once its current item is done.
    package func abandon() {
        stopPumping()
        finish()
    }

    package func scroll(_ sequence: Data, rows: Int) {
        guard !sequence.isEmpty, rows > 0 else { return }

        var waiter: CheckedContinuation<Void, Never>?
        state.withLock { state in
            guard !state.isFinished else { return }
            let instant = now()
            if var pending = state.pendingScroll,
                pending.expiresAt > instant, pending.sequence == sequence
            {
                pending.rows = min(
                    Self.maximumPendingScrollRows,
                    pending.rows + rows)
                // New rows must never extend the lifetime of old momentum.
                state.pendingScroll = pending
            } else {
                // Expiry or a direction change replaces the previous intent.
                state.pendingScroll = PendingScroll(
                    sequence: sequence,
                    rows: min(rows, Self.maximumPendingScrollRows),
                    expiresAt: instant + Self.scrollLifetime)
            }
            waiter = state.waiter
            state.waiter = nil
        }
        waiter?.resume()
    }

    package func discardPendingScroll() {
        state.withLock { $0.pendingScroll = nil }
    }

    /// Whether keystrokes wait behind what the writer has, so a writer can
    /// tell a write cut short from one that ends where it ends.
    package var hasQueuedKeystrokes: Bool {
        state.withLock { state in
            if case .input(.keystrokes)? = state.reliable.first?.payload { true } else { false }
        }
    }

    package func resize(cols: Int, rows: Int) {
        enqueueReliable(ReliableItem(payload: .input(.resize(cols: cols, rows: rows))), discardingPendingScroll: false)
    }

    package func next() async -> TerminalAttachInput? {
        while let payload = await nextPayload() {
            switch payload {
            case .input(let input):
                return input
            case .action(let action):
                do {
                    try await action()
                    finishInFlight(.success(()))
                } catch {
                    finishInFlight(.failure(error))
                }
            }
        }
        return nil
    }

    private func nextPayload() async -> ReliablePayload? {
        while true {
            let decision = state.withLock { state -> NextDecision in
                if !state.reliable.isEmpty {
                    let item = state.reliable.removeFirst()
                    state.inFlightAcknowledgement = item.acknowledgement
                    return .resume(item.payload)
                }
                if let scroll = state.pendingScroll, scroll.expiresAt <= now() {
                    state.pendingScroll = nil
                }
                if let scroll = state.pendingScroll {
                    let deliveredRows = min(scroll.rows, Self.maximumScrollRowsPerWrite)
                    let remainingRows = scroll.rows - deliveredRows
                    state.pendingScroll =
                        remainingRows > 0
                        ? PendingScroll(
                            sequence: scroll.sequence, rows: remainingRows, expiresAt: scroll.expiresAt)
                        : nil
                    return .resume(
                        .input(.scroll(Self.repeated(scroll.sequence, count: deliveredRows))))
                }
                if state.isFinished {
                    return .resume(nil)
                }
                return .wait
            }

            if case .resume(let payload) = decision { return payload }
            // Wake the writer, rather than handing it bytes here. A suspended
            // writer must recheck expiry and recovery cancellation when it runs.
            await withCheckedContinuation { continuation in
                let waiting = state.withLock { state in
                    guard state.reliable.isEmpty, state.pendingScroll == nil, !state.isFinished
                    else { return false }
                    precondition(state.waiter == nil, "Attach input has more than one consumer")
                    state.waiter = continuation
                    return true
                }
                if !waiting { continuation.resume() }
            }
        }
    }

    package func finish() {
        var waiter: CheckedContinuation<Void, Never>?
        var paceWaiter: CheckedContinuation<Void, Never>?
        state.withLock { state in
            guard !state.isFinished else { return }
            state.isFinished = true
            state.pendingScroll = nil
            waiter = state.waiter
            state.waiter = nil
            paceWaiter = state.scrollPaceWaiter
            state.scrollPaceWaiter = nil
        }
        waiter?.resume()
        paceWaiter?.resume()
    }

    private func enqueueReliable(
        _ item: ReliableItem,
        discardingPendingScroll: Bool
    ) {
        var waiter: CheckedContinuation<Void, Never>?
        var paceWaiter: CheckedContinuation<Void, Never>?
        var refused: Acknowledgement?
        state.withLock { state in
            guard !state.isFinished, !state.hasStoppedPumping else {
                refused = item.acknowledgement
                return
            }
            if discardingPendingScroll {
                state.pendingScroll = nil
            }
            if item.acknowledgement == nil,
                case .input(.resize) = item.payload,
                let last = state.reliable.last,
                last.acknowledgement == nil,
                case .input(.resize) = last.payload
            {
                state.reliable[state.reliable.count - 1] = item
            } else {
                state.reliable.append(item)
            }
            waiter = state.waiter
            state.waiter = nil
            paceWaiter = state.scrollPaceWaiter
            state.scrollPaceWaiter = nil
        }
        refused?.resume(throwing: TerminalAttachInputError.sessionEnded)
        waiter?.resume()
        paceWaiter?.resume()
    }

    private func finishInFlight(_ result: Result<Void, any Error>) {
        let acknowledgement = state.withLock { state in
            defer { state.inFlightAcknowledgement = nil }
            return state.inFlightAcknowledgement
        }
        acknowledgement?.resume(with: result)
    }

    private func stopPumping() {
        var paceWaiter: CheckedContinuation<Void, Never>?
        let abandoned = state.withLock { state -> [Acknowledgement] in
            state.hasStoppedPumping = true
            paceWaiter = state.scrollPaceWaiter
            state.scrollPaceWaiter = nil
            defer {
                state.inFlightAcknowledgement = nil
                state.reliable.removeAll()
            }
            return ([state.inFlightAcknowledgement] + state.reliable.map(\.acknowledgement)).compactMap { $0 }
        }
        paceWaiter?.resume()
        for acknowledgement in abandoned {
            acknowledgement.resume(throwing: TerminalAttachInputError.sessionEnded)
        }
    }

    private func wakeScrollPace() {
        let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.scrollPaceElapsed = true
            defer { state.scrollPaceWaiter = nil }
            return state.scrollPaceWaiter
        }
        waiter?.resume()
    }

    private func expireScrollPace(generation: UInt64) {
        let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard state.scrollPaceGeneration == generation else { return nil }
            state.scrollPaceElapsed = true
            defer { state.scrollPaceWaiter = nil }
            return state.scrollPaceWaiter
        }
        waiter?.resume()
    }

    private func waitForScrollPace() async throws {
        try Task.checkCancellation()
        let generation = state.withLock { state -> UInt64 in
            state.scrollPaceGeneration &+= 1
            state.scrollPaceElapsed = false
            return state.scrollPaceGeneration
        }
        let timer = Task { [weak self] in
            do { try await Task.sleep(for: Self.scrollPacingInterval) } catch { return }
            self?.expireScrollPace(generation: generation)
        }
        defer { timer.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let parked = state.withLock { state -> Bool in
                    guard !Task.isCancelled,
                        !state.scrollPaceElapsed,
                        state.reliable.isEmpty,
                        !state.isFinished,
                        !state.hasStoppedPumping
                    else { return false }
                    state.scrollPaceWaiter = continuation
                    return true
                }
                if !parked {
                    continuation.resume()
                }
            }
        } onCancel: {
            timer.cancel()
            wakeScrollPace()
        }
        try Task.checkCancellation()
    }

    package func pump(
        coalesceKeystrokes: Bool = false,
        write: (Data) async throws -> Void,
        resize: (Int, Int) async throws -> Void
    ) async throws {
        defer { stopPumping() }
        while let payload = await nextPayload() {
            guard !Task.isCancelled else { return }
            switch payload {
            case .input(.keystrokes(let data)):
                let bytesToWrite: Data
                if coalesceKeystrokes, state.withLock({ $0.inFlightAcknowledgement == nil }) {
                    let extra = takeQueuedKeystrokes()
                    if extra.isEmpty {
                        bytesToWrite = data
                    } else {
                        var combined = Data(capacity: data.count + extra.reduce(0) { $0 + $1.count })
                        combined.append(data)
                        for chunk in extra {
                            combined.append(chunk)
                        }
                        bytesToWrite = combined
                    }
                } else {
                    bytesToWrite = data
                }
                do {
                    try await write(bytesToWrite)
                    finishInFlight(.success(()))
                } catch TerminalAttachInputError.notSent {
                    finishInFlight(.failure(TerminalAttachInputError.notSent))
                } catch {
                    finishInFlight(.failure(error))
                    throw error
                }
            case .input(.scroll(let data)):
                do {
                    try await write(data)
                } catch TerminalAttachInputError.notSent {
                    continue
                }
                try await waitForScrollPace()
            case .input(.resize(let cols, let rows)):
                try await resize(cols, rows)
            case .action(let action):
                do {
                    try await action()
                    guard !Task.isCancelled else { return }
                    finishInFlight(.success(()))
                } catch {
                    finishInFlight(.failure(error))
                }
            }
        }
    }

    private static func repeated(_ sequence: Data, count: Int) -> Data {
        var result = Data(capacity: sequence.count * count)
        for _ in 0..<count {
            result.append(sequence)
        }
        return result
    }
}

/// How a terminal's size stands between one view and a server whose terminals
/// keep their own size, as a Rex block does (ADR 0051). The view asks for its
/// grid; the server applies it only while no other client owns the block, or
/// once this view took the size (ADR 0053).
package struct TerminalSizeReport: Sendable, Equatable {
    package struct Grid: Sendable, Equatable {
        package let columns: Int
        package let rows: Int

        package init(columns: Int, rows: Int) {
            self.columns = columns
            self.rows = rows
        }
    }

    /// The size the server's terminal has, once its stream said.
    package var server: Grid?
    /// The size this view asked for last.
    package var local: Grid?
    /// The client that owns the block and so sets its size; nil for none.
    package var owner: String?
    /// This view's own client, so `owner == client` says the size is its own.
    package var client: String?
    /// How many times, in this attach, another client took the size from this
    /// one: while this client held it, or after a take of this client's went
    /// out. Only ever grows, so a view that missed a report still sees it.
    package var takenAway = 0

    package init(
        server: Grid? = nil,
        local: Grid? = nil,
        owner: String? = nil,
        client: String? = nil,
        takenAway: Int = 0
    ) {
        self.server = server
        self.local = local
        self.owner = owner
        self.client = client
        self.takenAway = takenAway
    }

    /// The view shows the terminal at another size than it asked for.
    package var isMismatched: Bool {
        guard let server, let local else { return false }
        return server != local
    }

    /// Another client sets the size, and it is not the one this view asked
    /// for: only taking the size would change it (ADR 0053).
    package var isSetElsewhere: Bool {
        guard let owner, owner != client else { return false }
        return isMismatched
    }
}

/// How a request to take a terminal's size for this view ended (ADR 0053).
package enum TerminalSizeTake: Sendable, Equatable {
    /// This view's client sets the size now, and asked for the view's grid.
    case taken
    /// The server said no.
    case refused
    /// It never left: no link was the terminal's, or the attach was ending.
    case notSent
    /// It left, or may have, with no answer. The server may have applied it.
    case unknown
}

/// Taking a terminal's size for one view, on a Server Kind whose terminals
/// keep their own size and follow one client at a time (ADR 0053). Shown
/// means fitted: the attach takes the size as it opens for a view that shows
/// it, the view takes it when it is shown again and at the user's tap, and
/// what was taken is given back once the view stops showing it. Every take is
/// sent once, never again on its own.
package struct TerminalSizeOwnership: Sendable {
    /// Takes the size for this view at the user's tap, and asks for its grid.
    package let take: @Sendable () async -> TerminalSizeTake
    /// Takes the size for a view that shows the terminal again, on its own: as
    /// `take`, but nothing goes out while this client owns it already, as when
    /// the server handed it over after its owner's link dropped.
    package let fit: @Sendable () async -> TerminalSizeTake
    /// How the take the attach made on its own as it opened ended, once it
    /// has; nil when it made none.
    package let opened: @Sendable () async -> TerminalSizeTake?
    /// The view stopped showing the terminal: it went off screen, or its
    /// scene went to the background. A size the view took is given back.
    package let viewerLeft: @Sendable () -> Void

    package init(take: @escaping @Sendable () async -> TerminalSizeTake, fit: @escaping @Sendable () async -> TerminalSizeTake, opened: @escaping @Sendable () async -> TerminalSizeTake?, viewerLeft: @escaping @Sendable () -> Void) {
        self.take = take
        self.fit = fit
        self.opened = opened
        self.viewerLeft = viewerLeft
    }
}

/// A live interactive Attach session over its Host's dedicated terminal
/// channel: raw PTY bytes out, keystrokes and window changes in. The byte
/// stream feeds the terminal emulator directly without app-level framing.
///
/// Ending is explicit: call `end()`. The channel is closed by the session's
/// own teardown, which nothing else invokes — dropping the session, or
/// cancelling the task reading `output`, leaves the channel open until the
/// SSH connection closes.
package final class TerminalAttachSession: Sendable {
    /// Raw PTY output in arrival order. Finishes without error when the
    /// remote attach exits cleanly (the user detached inside the TUI) or
    /// after `end()`; finishes throwing if the channel dies.
    ///
    /// Each access returns its own stream over the shared source. An
    /// unfolding stream keeps one produce storage per stream *instance*,
    /// shared by every iterator, and its own cancellation handler clears
    /// that storage for a reader whose task is already cancelled — before
    /// the source underneath can refuse the read. Through a single shared
    /// instance, such a reader silently terminates the legitimate consumer's
    /// iteration (#164). A per-access stream confines the damage to the
    /// offending reader; who may consume at all is still decided underneath,
    /// where the first reading task claims the output (#153).
    package var output: AsyncThrowingStream<Data, any Error> { makeOutput() }
    private let makeOutput: @Sendable () -> AsyncThrowingStream<Data, any Error>
    private let input: TerminalAttachInputQueue
    private let onEndStarted: @Sendable () -> Void
    private let onConsumed: (@Sendable (Int) -> Void)?
    private let onPresence: (@Sendable (TerminalViewerPresence) -> Void)?
    package let tmuxSend: TmuxAttachSend?
    /// The view takes input only once the first output is in, rather than as
    /// soon as the session opens. A Rex terminal's first output is its first
    /// paint, before which nothing typed may leave (ADR 0052).
    package let inputBeginsWithOutput: Bool
    /// Pastes go as the server's own paste rather than as bytes; nil for a
    /// Server Kind whose pastes are bytes the view frames.
    package let paster: TerminalAttachPaster?
    /// How the terminal's size stands with its server, for a Server Kind whose
    /// terminals keep a size of their own. One reader; nil for the others.
    package let sizeReports: AsyncStream<TerminalSizeReport>?
    /// Takes the terminal's size for the view that shows it, and gives it
    /// back; nil for a Server Kind that sizes to the view.
    package let sizeOwnership: TerminalSizeOwnership?
    private let ender: @Sendable () async -> Void

    package init(
        output makeOutput: @escaping @Sendable () -> AsyncThrowingStream<Data, any Error>,
        input: TerminalAttachInputQueue,
        onEndStarted: @escaping @Sendable () -> Void = {},
        onConsumed: (@Sendable (Int) -> Void)? = nil,
        onPresence: (@Sendable (TerminalViewerPresence) -> Void)? = nil,
        tmuxSend: TmuxAttachSend? = nil,
        inputBeginsWithOutput: Bool = false,
        paster: TerminalAttachPaster? = nil,
        sizeReports: AsyncStream<TerminalSizeReport>? = nil,
        sizeOwnership: TerminalSizeOwnership? = nil,
        ender: @escaping @Sendable () async -> Void
    ) {
        self.makeOutput = makeOutput
        self.input = input
        self.onEndStarted = onEndStarted
        self.onConsumed = onConsumed
        self.onPresence = onPresence
        self.tmuxSend = tmuxSend
        self.inputBeginsWithOutput = inputBeginsWithOutput
        self.paster = paster
        self.sizeReports = sizeReports
        self.sizeOwnership = sizeOwnership
        self.ender = ender
    }

    /// The view took `count` bytes of `output`. A herdr-core attach returns
    /// their credit now, never on receipt.
    package func outputConsumed(_ count: Int) {
        onConsumed?(count)
    }

    /// A herdr-core viewer, which says what it took and whether it is seen.
    package var isCoreViewer: Bool { onPresence != nil }

    /// Whether anyone is looking at this terminal. A herdr-core attach alone
    /// passes this on.
    package func setPresence(_ presence: TerminalViewerPresence) {
        onPresence?(presence)
    }

    /// Forwards raw keystroke bytes to the remote PTY. Fire-and-forget: a
    /// dead channel drops them, and the death surfaces on `output`.
    package func send(_ keystrokes: Data) {
        input.send(keystrokes)
    }

    /// `send` for a caller that has to know the bytes left.
    package func sendAcknowledged(_ keystrokes: Data) async throws {
        try await input.sendAcknowledged(keystrokes)
    }

    /// Coalesces touch-scroll rows behind at most one small in-flight batch.
    /// Pending rows are intentionally lossy so typing never waits behind old
    /// momentum after the user's intent has changed.
    package func scroll(_ sequence: Data, rows: Int) {
        input.scroll(sequence, rows: rows)
    }

    /// Cancels unsent viewport intent without discarding reliable input.
    package func discardPendingScroll() {
        input.discardPendingScroll()
    }

    /// Propagates a terminal geometry change (rotation, split view) to the
    /// remote PTY via SSH window-change; no reattach needed.
    package func resize(cols: Int, rows: Int) {
        input.resize(cols: cols, rows: rows)
    }

    /// Closes the terminal channel explicitly and waits for its teardown;
    /// `output` then finishes without error. Idempotent.
    package func end() async {
        onEndStarted()
        input.finish()
        await ender()
    }
}
