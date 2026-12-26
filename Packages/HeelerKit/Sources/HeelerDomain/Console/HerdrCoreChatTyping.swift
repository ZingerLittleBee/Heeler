import Foundation
import Synchronization
import HeelerCore
import HeelerChatCore
import HeelerTransport

enum HerdrCoreSendLeaseContext {
    final class Lease: Sendable {
        private struct Entry: Sendable {
            let coreID: String?
            let viewer: HerdrCoreChatViewer
            let openedForHolder: (pid: Int, program: HerdrCoreAgentRule.Program)?
        }

        private struct State: Sendable {
            var closed = false
            var entries: [String: Entry] = [:]
        }

        private let state = Mutex<State>(State())

        var isClosed: Bool {
            state.withLock { $0.closed }
        }

        func store(
            _ viewer: HerdrCoreChatViewer,
            for address: String,
            coreID: String?,
            openedForHolder: (pid: Int, program: HerdrCoreAgentRule.Program)?
        ) {
            let toLeave = state.withLock { state -> HerdrCoreChatViewer? in
                if state.closed {
                    return viewer
                }
                let existing = state.entries[address]?.viewer
                state.entries[address] = Entry(
                    coreID: coreID, viewer: viewer, openedForHolder: openedForHolder)
                return existing === viewer ? nil : existing
            }
            toLeave?.leave()
        }

        func take(
            for address: String,
            coreID: String?
        ) -> (viewer: HerdrCoreChatViewer, openedForHolder: (pid: Int, program: HerdrCoreAgentRule.Program)?)? {
            let taken = state.withLock { state -> Entry? in
                state.entries.removeValue(forKey: address)
            }
            guard let taken else { return nil }
            if let coreID, let storedCore = taken.coreID, storedCore != coreID {
                taken.viewer.leave()
                return nil
            }
            return (taken.viewer, taken.openedForHolder)
        }

        func releaseAll() {
            let remaining = state.withLock { state -> [HerdrCoreChatViewer] in
                state.closed = true
                let values = state.entries.values.map(\.viewer)
                state.entries.removeAll()
                return values
            }
            for viewer in remaining {
                viewer.leave()
            }
        }
    }

    @TaskLocal fileprivate static var activeLease: Lease?

    static func withLease<T>(
        isolation: isolated (any Actor)? = #isolation,
        _ operation: () async throws -> T
    ) async rethrows -> T {
        let lease = Lease()
        defer {
            lease.releaseAll()
        }
        return try await $activeLease.withValue(lease, operation: operation, isolation: isolation)
    }

    static func withoutLease<T>(
        isolation: isolated (any Actor)? = #isolation,
        _ operation: () async throws -> T
    ) async rethrows -> T {
        try await $activeLease.withValue(nil, operation: operation, isolation: isolation)
    }

    static func takeViewer(
        for address: String,
        coreID: String?
    ) -> (viewer: HerdrCoreChatViewer, openedForHolder: (pid: Int, program: HerdrCoreAgentRule.Program)?)? {
        activeLease?.take(for: address, coreID: coreID)
    }
}

/// A viewer of Chat's own on the Host's one link (ADR 0035): a resumed viewer, so
/// joining changes nothing, that reports no display facts. Before it types it sends
/// the Terminal's latest size as its own, because typing makes it the viewer whose
/// size counts, so its typing never resizes the Terminal for anyone.
@MainActor
package final class HerdrCoreChatViewer: HerdrCoreTypingSeat {
    package struct Size: Equatable {
        package let columns: Int
        package let rows: Int

        package init(
            columns: Int,
            rows: Int
        ) {
            self.columns = columns
            self.rows = rows
        }
    }

    package private(set) var modes = TerminalModeTracker()
    /// The screen as this viewer joined it.
    package private(set) var paintedScreen: ANSIScreen?
    private let session: TerminalAttachSession
    private let latestSize: @MainActor () -> Size?
    private var sentSize: Size?
    private var paint = HerdrCoreFirstPaint()
    private var hasEnded = false
    private var paintWaiters: [CheckedContinuation<Void, any Error>] = []

    package init(session: TerminalAttachSession, latestSize: @escaping @MainActor () -> Size?) {
        self.session = session
        self.latestSize = latestSize
        // The first paint carries the modes, and the program can change them while
        // a Send waits between its steps. Credit keeps coming back until the end.
        Task { [weak self, session] in
            do {
                for try await output in session.output {
                    session.outputConsumed(output.count)
                    self?.take(output)
                }
            } catch {}
            self?.outputEnded()
        }
    }

    private func take(_ output: Data) {
        modes.receive(output)
        guard paintedScreen == nil, let screen = paint.receive(output) else { return }
        paintedScreen = screen
        let waiters = paintWaiters
        paintWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private func outputEnded() {
        hasEnded = true
        let waiters = paintWaiters
        paintWaiters = []
        for waiter in waiters { waiter.resume(throwing: TransportError.cancelled) }
    }

    /// Returns once the modes can be trusted: the paint turns them all off first.
    package func untilPainted() async throws {
        if paintedScreen != nil { return }
        if hasEnded { throw TransportError.cancelled }
        try await withCheckedThrowingContinuation { paintWaiters.append($0) }
    }

    package func write(_ data: Data) async throws {
        if let size = latestSize(), size != sentSize {
            session.resize(cols: size.columns, rows: size.rows)
            sentSize = size
        }
        try await session.sendAcknowledged(data)
    }

    package var isAlive: Bool { !hasEnded }

    package func recordSubmitted(_ text: String) {}

    package nonisolated func leave() {
        Task { [session] in await session.end() }
    }
}

/// How Chat reads and types in a herdr-core Agent's Terminal (ADR 0035): the screen
/// from an observing attach's first paint, since `terminal.read` has no styles, and
/// keys and text through a viewer of Chat's own, opened for the one action and gone
/// after, so it never holds the Terminal's size longer than it types.
///
/// A key goes only while the Agent holds the foreground: a Terminal keeps its
/// keyboard flags and its stop key after its Agent exits, and the shell left behind
/// must not get what was meant for the Agent. That is checked again once the viewer
/// is open, since opening it can take seconds.
@MainActor
package final class HerdrCoreChatTyping: CheckedChatTyping {
    /// Why nothing was typed, for the user: nothing left Heeler.
    package struct Refusal: LocalizedError, Equatable {
        package let message: String

        package var errorDescription: String? { message }

        package init(
            message: String
        ) {
            self.message = message
        }
    }

    /// The process holding the foreground. A wrapper can keep its pid across
    /// programs, so the program counts too.
    private struct Holder: Equatable {
        let pid: Int
        let program: HerdrCoreAgentRule.Program

        init?(_ record: HerdrCoreTerminalRecord) {
            guard let pid = record.foreground?.pid else { return nil }
            self.pid = pid
            program = HerdrCoreAgentRule.program(of: record)
        }
    }

    private let address: String
    private weak var projection: HerdrCoreConsoleProjection?
    private let clock: BlockedCardClock
    /// The core this Terminal is on: its address means another on any other.
    private let corePin: TerminalCorePin
    /// What held the foreground as the last screen read began.
    private var screenHolder: Holder?
    /// That read saw another process than the read before it, so a dialog it found
    /// may not be the one the user is answering. The next read settles it.
    private var holderChangedAtLastRead = false

    package init(address: String, projection: HerdrCoreConsoleProjection, clock: BlockedCardClock) {
        self.address = address
        self.projection = projection
        self.clock = clock
        corePin = TerminalCorePin(joined: projection.inventoryCore)
    }

    /// A Blocked Card's way to the Agent: its keys must reach the process whose
    /// screen it answered, over that screen. Nothing types without that check, so
    /// the unchecked ways in are left unavailable.
    package var blockedScreen: BlockedScreenIO {
        var screen = BlockedScreenIO.unavailable
        screen.readScreen = { [weak self] in
            guard let self else { throw TransportError.cancelled }
            return try await self.readScreen()
        }
        screen.readOpensAttach = true
        screen.typeWhileShowing = { [weak self] typing, stillShows in
            guard let self else { throw TransportError.cancelled }
            switch typing {
            case .keys(let keys): try await self.press(keys, heldSinceScreenRead: true, whileShowing: stillShows)
            case .paste(let text): try await self.paste(text, heldSinceScreenRead: true, whileShowing: stillShows)
            }
        }
        return screen
    }

    // MARK: Reading

    /// The screen now, colors kept. An attach of its own that only observes, so it
    /// counts for nothing in the Terminal's size, and closes once the paint is in.
    package func readScreen() async throws -> ANSIScreen {
        let projection = try liveProjection()
        let holder = projection.terminalRecord(at: address).flatMap(Holder.init)
        holderChangedAtLastRead = screenHolder != nil && holder != screenHolder
        screenHolder = holder
        if let lease = HerdrCoreSendLeaseContext.activeLease, !lease.isClosed {
            let viewer = try await openViewer()
            guard let screen = viewer.paintedScreen else {
                viewer.leave()
                throw TransportError.cancelled
            }
            lease.store(
                viewer, for: address, coreID: projection.inventoryCore,
                openedForHolder: holder.map { ($0.pid, $0.program) })
            return screen
        }
        let session = try await open(as: .observe, on: projection)
        defer { Task { await session.end() } }
        return try await AsyncDeadline.run(for: HerdrCoreComposerSend.stepTimeout, sleep: clock.sleep) {
            var paint = HerdrCoreFirstPaint()
            for try await output in session.output {
                session.outputConsumed(output.count)
                if let screen = paint.receive(output) { return screen }
            }
            throw TransportError.cancelled
        }
    }

    // MARK: Typing

    /// Keys named as for `agent.send_keys`, in one write: OpenCode's two Escs have
    /// to arrive together.
    package func press(
        _ keys: [String], heldSinceScreenRead: Bool = false,
        whileShowing stillShows: (@Sendable (ANSIScreen) async -> Bool)? = nil
    ) async throws {
        let viewer = try await viewerToType(heldSinceScreenRead: heldSinceScreenRead, stillShows: stillShows)
        defer { viewer.leave() }
        var bytes = Data()
        for key in keys {
            guard let encoded = Self.bytes(forKeyNamed: key, modes: viewer.modes) else {
                throw Refusal(message: Self.unknownKey)
            }
            bytes.append(encoded)
        }
        try await write(bytes, on: viewer)
    }

    package func paste(
        _ text: String, heldSinceScreenRead: Bool = false,
        whileShowing stillShows: (@Sendable (ANSIScreen) async -> Bool)? = nil
    ) async throws {
        let viewer = try await viewerToType(heldSinceScreenRead: heldSinceScreenRead, stillShows: stillShows)
        defer { viewer.leave() }
        try await write(TerminalBracketedPaste.encode(text, bracketed: viewer.modes.usesBracketedPaste), on: viewer)
    }

    /// A viewer whose first paint is in, for one action. The caller leaves it.
    package func openViewer() async throws -> HerdrCoreChatViewer {
        let projection = try liveProjection()
        let session = try await open(as: .resumed, on: projection)
        let address = address
        let viewer = HerdrCoreChatViewer(session: session) { [weak projection] in
            projection?.terminalRecord(at: address).map { .init(columns: $0.columns, rows: $0.rows) }
        }
        do {
            try await AsyncDeadline.run(for: HerdrCoreComposerSend.stepTimeout, sleep: clock.sleep) {
                try await viewer.untilPainted()
            }
        } catch {
            viewer.leave()
            throw error
        }
        return viewer
    }

    /// A viewer to press or paste through, with nothing changed while it opened.
    /// Its paint is newer than any read, so a dialog is checked against that.
    private func viewerToType(
        heldSinceScreenRead: Bool, stillShows: (@Sendable (ANSIScreen) async -> Bool)?
    ) async throws -> HerdrCoreChatViewer {
        let projection = try liveProjection()
        let holder = try await checkHolder(in: projection, heldSinceScreenRead: heldSinceScreenRead)
        let viewer = try await openViewer()
        do {
            let holderNow = try await checkHolder(in: projection, heldSinceScreenRead: heldSinceScreenRead)
            guard holderNow == holder else { throw Refusal(message: Self.holderChangedWhileOpening) }
            if let stillShows {
                guard let screen = viewer.paintedScreen, await stillShows(screen) else {
                    throw Refusal(message: BlockedCardStore.changedMessage)
                }
            }
        } catch {
            viewer.leave()
            throw error
        }
        return viewer
    }

    private func write(_ data: Data, on viewer: HerdrCoreChatViewer) async throws {
        try await AsyncDeadline.run(for: HerdrCoreComposerSend.stepTimeout, sleep: clock.sleep) {
            try await viewer.write(data)
        }
    }

    private func open(
        as role: TerminalViewerRole, on projection: HerdrCoreConsoleProjection
    ) async throws -> TerminalAttachSession {
        let address = address
        return try await SSHOperationContext.withInteractive {
            try await AsyncDeadline.run(for: HerdrCoreComposerSend.stepTimeout, sleep: self.clock.sleep) {
                try await projection.openChatViewer(at: address, as: role)
            }
        }
    }

    private func liveProjection() throws -> HerdrCoreConsoleProjection {
        guard let projection else { throw TransportError.cancelled }
        guard projection.admits(corePin) else { throw Refusal(message: Self.coreGone) }
        return projection
    }

    private func checkHolder(
        in projection: HerdrCoreConsoleProjection, heldSinceScreenRead: Bool
    ) async throws -> Holder? {
        switch await HerdrCoreAgentHolder.current(at: address, in: projection, clock: clock) {
        case .success(let current):
            let holder = Holder(current.record)
            if heldSinceScreenRead, holderChangedAtLastRead || holder != screenHolder {
                throw Refusal(message: Self.holderChanged)
            }
            return holder
        case .failure(.agentLeft), .failure(.ended):
            throw Refusal(message: Self.agentLeft)
        case .failure(.notSampledYet):
            throw Refusal(message: Self.notSampledYet)
        case .failure(.noAnswer):
            throw Refusal(message: Self.noAnswer)
        }
    }

    // MARK: Keys

    /// `agent.send_keys` names its keys nearly as the core's grammar does. It also
    /// takes `plus`, keeps a capital's case, and takes any one character as typed.
    package static func bytes(forKeyNamed name: String, modes: TerminalModeTracker) -> Data? {
        if name == "plus" { return TerminalKeyEncoder.encode("shift+=", modes: modes) }
        guard name.count == 1, let character = name.first else {
            return TerminalKeyEncoder.encode(name, modes: modes)
        }
        if character.isUppercase, character.isASCII {
            return TerminalKeyEncoder.encode("shift+\(character.lowercased())", modes: modes)
        }
        return TerminalKeyEncoder.encode(name, modes: modes) ?? Data(name.utf8)
    }

    // MARK: What Chat says

    private static let coreGone = TransportError.herdrCoreTerminalGone.presentation.message
    private static let agentLeft = String(localized: "The Agent no longer holds this terminal, so Heeler pressed nothing.")
    private static let holderChanged =
        String(localized: "Another process took over the terminal after Heeler read the screen, so Heeler pressed nothing.")
    private static let holderChangedWhileOpening =
        String(localized: "Another process took over the terminal as Heeler reached it, so Heeler pressed nothing.")
    private static let notSampledYet = String(localized: "The Agent is still starting, so Heeler pressed nothing. Try again in a moment.")
    private static let noAnswer = String(localized: "The Host did not answer, so Heeler pressed nothing. Check the connection and retry.")
    private static let unknownKey = String(localized: "Heeler can't press this key in this terminal, so it pressed nothing.")
}
