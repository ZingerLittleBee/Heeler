import Foundation
import Synchronization
import HeelerCore

/// One Attach on a tmux Pane (ADR 0045): a control client in a session of
/// Heeler's own, whose events `TmuxPaneFeed` turns into the bytes of a
/// terminal that shows only that Pane.
///
/// The client's first reply to a command it wrote answers the barrier, and
/// says whether the session came out as `TmuxAttachScript` meant it, on the
/// server the request's `coreID` names. What came before it belongs to the
/// session's start and is dropped. A session that started wrong is ended: on
/// another server with `TransportError.tmuxServerGone`.
///
/// While shown, the client asks for a per-window size scaled from the Pane's
/// share of its window and corrects it until the Pane fits inside the view's
/// grid; when hidden or retained it turns on `ignore-size` so tmux hands the
/// window back to any other client at once.
///
/// The output ends with `TransportError.tmuxPaneGone` once the Pane is gone or
/// Heeler's session no longer holds it, and with the client's own failure when
/// its exec failed. Ending the Attach kills Heeler's own session (`kill-session`
/// clears `c->session` before `CLIENT_EXIT` and before `session_destroy`) and
/// keeps reading until `%exit` or EOF, then closes the exec. What was typed
/// before the end is written first.
///
/// What the user types and the view's resizes go through the same client, in
/// order (`type(_:)`, `resize(columns:rows:)`).
package actor TmuxPaneAttach {
    private let client: TmuxControlClient
    private let session: String
    private let pane: String
    private var viewColumns: Int
    private var viewRows: Int
    private let sizesWindow: Bool
    private var isViewed: Bool
    private let includingHistory: Bool
    private let instance: String?
    private let onActivity: (@Sendable () -> Void)?
    private var window: String?
    private var ignoringSize = false
    private var ignoredClients: [String] = []
    private var lastSizedWindow: (width: Int, height: Int)?
    private var settled: (geometry: TmuxPaneGeometry, columns: Int, rows: Int, ceiling: TmuxPaneSize.Request?)?
    private var lastPainted: (paneWidth: Int, paneHeight: Int, viewColumns: Int, viewRows: Int)?
    private var syncingPlacement = false
    private var needsPlacementSync = false
    private var resizeDebounceTask: Task<Void, Never>?
    private var hidesAfterSizing = false
    private var notificationSyncTask: Task<Void, Never>?
    private var feed: TmuxPaneFeed?
    private var starting: CheckedContinuation<Void, any Error>?
    private var startResult: Result<Void, any Error>?
    private var readyStart: (session: String, window: String)?
    private var initialClientsReply: TmuxControlReply?
    private var initialGeometryReply: TmuxControlReply?
    private var pipelinedPlacement = false
    private var waitingInitialSize = false
    private var pendingInitialSizeCheck: (columns: Int, rows: Int)?
    private var cachedPaneKeyMode: String?
    private var pending = Data()
    private var reader: (id: UInt64, continuation: CheckedContinuation<Data?, any Error>)?
    private var nextReaderID: UInt64 = 0
    private var outcome: Result<Void, any Error>?
    private var isClosing = false
    private var typed = TmuxInputStream()
    private let leavingMode: TmuxControlCommand

    private static let barrierTag: UInt64 = 0
    private static let initialClientsTag: UInt64 = UInt64.max - 1
    private static let initialGeometryTag: UInt64 = UInt64.max - 2
    private static let initialSizeTag: UInt64 = UInt64.max - 3
    private static let resizeSettleDelay: Duration = .milliseconds(120)
    private static let notificationCoalesceDelay: Duration = .milliseconds(30)

    private init(
        client: TmuxControlClient, session: String, pane: String, request: TerminalAttachRequest,
        onActivity: (@Sendable () -> Void)? = nil
    ) {
        self.client = client
        self.session = session
        self.pane = pane
        viewColumns = request.cols
        viewRows = request.rows
        sizesWindow = request.viewer != .observe
        isViewed = request.isViewed && request.viewer != .observe
        includingHistory = !request.surfaceHasHistory
        instance = request.coreID
        self.onActivity = onActivity
        leavingMode = .leavingMode(of: pane)
    }

    package static func open(
        channel: any WindowsTerminalExecChannel, session: String, pane: String, request: TerminalAttachRequest,
        startLimit: Duration,
        onActivity: (@Sendable () -> Void)? = nil
    ) async throws -> TerminalAttachSession {
        let client = TmuxControlClient(
            channel: channel,
            closeCommand: TmuxAttachScript.killSession(session: session),
            batchesWrites: true)
        let attach = TmuxPaneAttach(
            client: client, session: session, pane: pane, request: request, onActivity: onActivity)
        try await attach.start(within: startLimit)
        let input = TerminalAttachInputQueue()
        let pump = Task {
            try? await input.pump(
                write: { first in
                    let queued = input.takeQueuedKeystrokes()
                    if queued.isEmpty {
                        try await attach.type(first, moreQueued: { input.hasQueuedKeystrokes })
                    } else {
                        var batch: [Data] = []
                        batch.reserveCapacity(queued.count + 1)
                        batch.append(first)
                        batch.append(contentsOf: queued)
                        try await attach.typeBatch(batch, moreQueued: { input.hasQueuedKeystrokes })
                    }
                },
                scroll: { try await attach.scroll($0) },
                resize: { cols, rows in await attach.resize(columns: cols, rows: rows) })
        }
        let tmuxSend = TmuxAttachSend(
            bracketedPaste: { await attach.bracketedPaste() },
            paste: { text, sleep in
                await Self.runOrdered(on: input) {
                    await attach.sendPaste(text, sleep: sleep)
                }
            },
            sendKey: { name, sleep in
                await Self.runOrdered(on: input) {
                    await attach.sendKey(name, sleep: sleep)
                }
            },
            sendText: { text, sleep in
                await Self.runOrdered(on: input) {
                    await attach.sendText(text, sleep: sleep)
                }
            },
            sendHexByte: { byte, sleep in
                await Self.runOrdered(on: input) {
                    await attach.sendHexByte(byte, sleep: sleep)
                }
            },
            canSendKey: { key, sleep in
                await Self.runOrderedFlag(on: input) {
                    await attach.canSendKey(key, sleep: sleep)
                }
            },
            capturePane: { sleep in
                await Self.runOrdered(on: input) {
                    await attach.capturePane(sleep: sleep)
                }
            },
            settle: { sleep in
                await Self.runOrdered(on: input) {
                    await attach.settleSend(sleep: sleep)
                }
            })
        return TerminalAttachSession(
            output: { AsyncThrowingStream { try await attach.read() } },
            input: input,
            onPresence: { change in input.perform { await attach.applyPresence(change) } },
            tmuxSend: tmuxSend
        ) {
            input.finish()
            await attach.prepareToClose()
            await pump.value
            await attach.close()
        }
    }

    package static func runOrderedFlag(
        on input: TerminalAttachInputQueue,
        _ operation: @escaping @Sendable () async throws -> Bool?
    ) async -> Bool? {
        let outcome = Mutex<Bool?>(nil)
        do {
            try await input.performAcknowledged {
                let result = try await operation()
                outcome.withLock { $0 = result }
            }
        } catch {
            return outcome.withLock { $0 }
        }
        return outcome.withLock { $0 }
    }

    package static func runOrdered(
        on input: TerminalAttachInputQueue,
        _ operation: @escaping @Sendable () async throws -> TmuxPaneCapture
    ) async -> TmuxPaneCapture {
        let outcome = Mutex(TmuxPaneCapture.notLeft)
        do {
            try await input.performAcknowledged {
                outcome.withLock { $0 = .unknown }
                let result = try await operation()
                outcome.withLock { $0 = result }
            }
        } catch {
            return outcome.withLock { $0 }
        }
        return outcome.withLock { $0 }
    }

    package static func runOrdered(
        on input: TerminalAttachInputQueue,
        _ operation: @escaping @Sendable () async throws -> TmuxSendWriteOutcome
    ) async -> TmuxSendWriteOutcome {
        let outcome = Mutex(TmuxSendWriteOutcome.notLeft)
        do {
            try await input.performAcknowledged {
                outcome.withLock { $0 = .unknown }
                let result = try await operation()
                outcome.withLock { $0 = result }
            }
        } catch {
            return outcome.withLock { $0 }
        }
        return outcome.withLock { $0 }
    }

    private func start(within limit: Duration) async throws {
        let events = client.events
        Task {
            for await event in events { await self.take(event) }
        }
        try await client.send(TmuxAttachScript.barrier(session: session), tag: Self.barrierTag)
        if isViewed, sizesWindow, viewColumns > 0, viewRows > 0 {
            pipelinedPlacement = true
            try await client.send(TmuxPaneSize.clientsCommand(), tag: Self.initialClientsTag)
            try await client.send(TmuxPaneSize.readCommand(pane: pane), tag: Self.initialGeometryTag)
        } else {
            pipelinedPlacement = false
            waitingInitialSize = true
            ignoringSize = true
            try await client.send(TmuxPaneSize.ignoreSizeCommand(), tag: Self.initialSizeTag)
        }
        let timer = Task { [weak self] in
            try await Task.sleep(for: limit)
            await self?.failStart(TransportError.timedOut)
        }
        defer { timer.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let startResult {
                    continuation.resume(with: startResult)
                } else {
                    starting = continuation
                }
            }
        } onCancel: {
            Task { await self.failStart(CancellationError()) }
        }
    }

    private func failStart(_ error: any Error) async {
        guard startResult == nil else { return }
        finishStart(.failure(error))
        await client.close()
    }

    private func finishStart(_ result: Result<Void, any Error>) {
        guard startResult == nil else { return }
        startResult = result
        starting?.resume(with: result)
        starting = nil
    }

    package func prepareToClose() async {
        isClosing = true
        resizeDebounceTask?.cancel()
        resizeDebounceTask = nil
        notificationSyncTask?.cancel()
        notificationSyncTask = nil
        await client.abortFlushWaiters()
    }

    package func close() async {
        isClosing = true
        resizeDebounceTask?.cancel()
        resizeDebounceTask = nil
        notificationSyncTask?.cancel()
        notificationSyncTask = nil
        await stopIgnoringOtherClients()
        await client.close()
        finishOutput(.success(()))
    }

    private func take(_ event: TmuxControlClient.Event) async {
        if case .output(let from, let bytes) = event, from == pane {
            onActivity?()
            if cachedPaneKeyMode != nil, bytes.contains(0x1B) {
                cachedPaneKeyMode = nil
            }
        } else if case .notification(.paused(let paused)) = event, paused == pane {
            cachedPaneKeyMode = nil
        }
        if case .replied(Self.initialSizeTag, _) = event, startResult == nil {
            waitingInitialSize = false
            if feed != nil {
                finishStart(.success(()))
            } else {
                await maybeFinishStart()
            }
            return
        }
        guard var feed else {
            await starting(with: event)
            return
        }
        if case .ended(let end) = event {
            finishStart(.failure(Self.startFailure(end)))
            finishOutput(isClosing ? .success(()) : Self.outcome(of: end))
            return
        }
        let actions = feed.receive(event)
        self.feed = feed
        if let expected = pendingInitialSizeCheck, let actual = feed.paneSize {
            pendingInitialSizeCheck = nil
            if actual.columns != expected.columns || actual.rows != expected.rows {
                settled = nil
                schedulePlacementSync()
            }
        }
        await perform(actions)
        if shouldSyncPlacement(after: event) {
            scheduleCoalescedPlacementSync()
        }
    }

    private func shouldSyncPlacement(after event: TmuxControlClient.Event) -> Bool {
        guard isViewed, sizesWindow, outcome == nil, case .notification(let notification) = event else {
            return false
        }
        switch notification {
        case .layoutChanged(let changed):
            return changed == window
        case .clientSessionChanged, .clientDetached, .sessionWindowChanged:
            return true
        default:
            return false
        }
    }

    private func starting(with event: TmuxControlClient.Event) async {
        guard startResult == nil else { return }
        switch event {
        case .replied(Self.barrierTag, let reply):
            switch TmuxAttachScript.started(reply, pane: pane, instance: instance) {
            case .ready(let session, let window):
                self.window = window
                readyStart = (session, window)
                await maybeFinishStart()
            case .failed(let session):
                let failure = await refusal()
                if let session { await end(session) }
                await failStart(failure)
            case .otherServer(let session):
                await end(session)
                await failStart(TransportError.tmuxServerGone)
            }
        case .replied(Self.initialClientsTag, let reply):
            initialClientsReply = reply
            await maybeFinishStart()
        case .replied(Self.initialGeometryTag, let reply):
            initialGeometryReply = reply
            await maybeFinishStart()
        case .ended(let end):
            finishStart(.failure(Self.startFailure(end)))
        default:
            break
        }
    }

    private func maybeFinishStart() async {
        guard startResult == nil, let ready = readyStart else { return }
        if pipelinedPlacement {
            guard let clientsReply = initialClientsReply, let geometryReply = initialGeometryReply else { return }
            pipelinedPlacement = false
            initialClientsReply = nil
            initialGeometryReply = nil
            if clientsReply.succeeded, geometryReply.succeeded,
                let line = geometryReply.lines.first,
                let initial = TmuxPaneGeometry(line)
            {
                let ceiling = await ignoreOtherClients(from: clientsReply.lines, window: ready.window)
                let targetColumns = viewColumns
                let targetRows = viewRows
                if initial.paneWidth == initial.windowWidth, initial.paneHeight == initial.windowHeight {
                    var sizer = TmuxPaneSizer(targetColumns: targetColumns, targetRows: targetRows, ceiling: ceiling)
                    let first = sizer.initialRequest(from: initial)
                    do {
                        waitingInitialSize = true
                        try await client.send(
                            TmuxPaneSize.sizeCommand(
                                window: initial.windowID, columns: first.columns, rows: first.rows,
                                clearingIgnoreSize: ignoringSize),
                            tag: Self.initialSizeTag)
                        ignoringSize = false
                        lastSizedWindow = (first.columns, first.rows)
                        lastPainted = (
                            paneWidth: first.columns, paneHeight: first.rows,
                            viewColumns: targetColumns, viewRows: targetRows
                        )
                        settled = (
                            TmuxPaneGeometry(
                                windowID: initial.windowID, windowWidth: first.columns, windowHeight: first.rows,
                                paneWidth: first.columns, paneHeight: first.rows),
                            targetColumns, targetRows, ceiling
                        )
                        pendingInitialSizeCheck = (first.columns, first.rows)
                        var feed = TmuxPaneFeed(
                            pane: pane, window: ready.window, session: ready.session, viewRows: viewRows,
                            includingHistory: includingHistory, historyFirst: true)
                        let actions = feed.start()
                        self.feed = feed
                        await perform(actions)
                        return
                    } catch let ended as TmuxControlClient.Ended {
                        finishStart(.failure(Self.startFailure(ended.end)))
                        return
                    } catch {
                        await failStart(error)
                        return
                    }
                } else {
                    do {
                        if let final = try await runSizer(
                            from: initial, targetColumns: targetColumns, targetRows: targetRows, ceiling: ceiling)
                        {
                            lastPainted = (
                                paneWidth: final.paneWidth, paneHeight: final.paneHeight,
                                viewColumns: targetColumns, viewRows: targetRows
                            )
                        }
                    } catch let ended as TmuxControlClient.Ended {
                        finishStart(.failure(Self.startFailure(ended.end)))
                        return
                    } catch {
                        await failStart(error)
                        return
                    }
                }
            }
            guard startResult == nil else { return }
            var feed = TmuxPaneFeed(
                pane: pane, window: ready.window, session: ready.session, viewRows: viewRows,
                includingHistory: includingHistory, historyFirst: true)
            let actions = feed.start()
            self.feed = feed
            finishStart(.success(()))
            await perform(actions)
        } else {
            guard !waitingInitialSize else { return }
            var feed = TmuxPaneFeed(
                pane: pane, window: ready.window, session: ready.session, viewRows: viewRows,
                includingHistory: includingHistory, historyFirst: true)
            let actions = feed.start()
            self.feed = feed
            finishStart(.success(()))
            await perform(actions)
        }
    }

    private func end(_ session: String) async {
        _ = try? await client.run(TmuxControlCommand(["kill-session", "-t", session]), timeout: .seconds(5))
    }

    /// Why the session did not come out as meant: a Pane that is gone ends the
    /// Terminal, anything else is tmux's own word.
    private func refusal() async -> any Error {
        let said = await client.startReplies.filter { !$0.succeeded }.flatMap(\.lines)
            .map { String(decoding: $0, as: UTF8.self) }
        if said.isEmpty || said.contains(where: { $0.hasPrefix("can't find pane") }) {
            return TransportError.tmuxPaneGone
        }
        return TransportError.malformedResponse(said.joined(separator: " "))
    }

    private static func startFailure(_ end: TmuxControlClient.End) -> any Error {
        switch end {
        case .failed(let failure): failure
        case .closed: CancellationError()
        case .exited, .channelEnded:
            TransportError.malformedResponse(String(localized: "Tmux: The control client ended before it attached."))
        }
    }

    private static func outcome(of end: TmuxControlClient.End) -> Result<Void, any Error> {
        switch end {
        case .closed: .success(())
        case .failed(let failure): .failure(failure)
        // The session went with its window, or the server with everything.
        case .exited, .channelEnded: .failure(TransportError.tmuxPaneGone)
        }
    }

    private func perform(_ actions: [TmuxPaneFeed.Action]) async {
        for action in actions {
            switch action {
            case .send(let command, let tag):
                try? await client.send(command, tag: tag)
            case .write(let bytes):
                deliver(bytes)
            case .end(.moved):
                finishOutput(isClosing ? .success(()) : .failure(TmuxPaneFeed.End.moved))
                await client.close()
            case .end(.paneGone), .end(.sessionLeft):
                // Detach ends the session, and tmux may say so before `%exit`.
                // That is the close the user asked for, not the Pane going away.
                finishOutput(isClosing ? .success(()) : .failure(TransportError.tmuxPaneGone))
                await client.close()
            case .end(.paintFailed):
                finishOutput(
                    isClosing
                        ? .success(())
                        : .failure(
                            TransportError.malformedResponse(
                                String(localized: "Tmux: The Pane's screen could not be read."))))
                await client.close()
            }
        }
    }

    // MARK: Sizing and presence

    private enum CeilingRead {
        case ceiling(TmuxPaneSize.Request?)
        case unreadable
    }

    package func resize(columns: Int, rows: Int) {
        guard columns > 0, rows > 0, outcome == nil else { return }
        if columns != viewColumns || rows != viewRows {
            viewColumns = columns
            viewRows = rows
            settled = nil
            feed?.updateViewRows(rows)
        }
        guard isViewed, sizesWindow else { return }
        resizeDebounceTask?.cancel()
        resizeDebounceTask = Task { [weak self] in
            do { try await Task.sleep(for: Self.resizeSettleDelay) } catch { return }
            await self?.schedulePlacementSync()
        }
    }

    package func applyPresence(_ presence: TerminalViewerPresence) {
        guard outcome == nil else { return }
        switch presence {
        case .viewed:
            hidesAfterSizing = false
            guard sizesWindow else { return }
            if !isViewed {
                isViewed = true
                settled = nil
            }
            resizeDebounceTask?.cancel()
            resizeDebounceTask = nil
            notificationSyncTask?.cancel()
            notificationSyncTask = nil
            schedulePlacementSync()
        case .hidden:
            guard isViewed || !ignoringSize, !hidesAfterSizing else { return }
            if isViewed, let pending = resizeDebounceTask {
                pending.cancel()
                resizeDebounceTask = nil
                hidesAfterSizing = true
                schedulePlacementSync()
                return
            }
            isViewed = false
            settled = nil
            resizeDebounceTask?.cancel()
            resizeDebounceTask = nil
            notificationSyncTask?.cancel()
            notificationSyncTask = nil
            schedulePlacementSync()
        case .factsChanged:
            return
        }
    }

    private func scheduleCoalescedPlacementSync() {
        guard outcome == nil else { return }
        if syncingPlacement {
            needsPlacementSync = true
            return
        }
        notificationSyncTask?.cancel()
        notificationSyncTask = Task { [weak self] in
            do { try await Task.sleep(for: Self.notificationCoalesceDelay) } catch { return }
            await self?.schedulePlacementSync()
        }
    }

    private func schedulePlacementSync() {
        guard outcome == nil else { return }
        needsPlacementSync = true
        guard !syncingPlacement else { return }
        syncingPlacement = true
        Task { await self.drainPlacementSync() }
    }

    private func drainPlacementSync() async {
        defer { syncingPlacement = false }
        while needsPlacementSync, outcome == nil {
            needsPlacementSync = false
            let hiding = hidesAfterSizing
            await applyPlacementOnce()
            if hiding, hidesAfterSizing {
                hidesAfterSizing = false
                isViewed = false
                settled = nil
                needsPlacementSync = true
            }
        }
    }

    private func applyPlacementOnce() async {
        guard let window, outcome == nil else { return }
        let wantsSize = isViewed && sizesWindow && viewColumns > 0 && viewRows > 0
        if !wantsSize {
            guard !ignoringSize else {
                await stopIgnoringOtherClients()
                return
            }
            let releasing = lastSizedWindow.map { (window: window, width: $0.width, height: $0.height) }
            guard (try? await client.post(TmuxPaneSize.ignoreSizeCommand(releasing: releasing))) != nil else { return }
            ignoringSize = true
            settled = nil
            await stopIgnoringOtherClients()
            return
        }
        let targetColumns = viewColumns
        let targetRows = viewRows
        do {
            async let ceilingRead = readClientCeiling(for: window)
            async let initialRead = readGeometry()
            let (ceilingResult, initialOpt) = try await (ceilingRead, initialRead)
            guard case .ceiling(let ceiling) = ceilingResult else { return }
            guard isViewed, sizesWindow, viewColumns == targetColumns, viewRows == targetRows else { return }
            guard let initial = initialOpt else { return }
            if lastSizedWindow != nil {
                lastSizedWindow = (initial.windowWidth, initial.windowHeight)
            }
            if !ignoringSize,
                let settled,
                settled.geometry == initial,
                settled.columns == targetColumns,
                settled.rows == targetRows,
                settled.ceiling == ceiling,
                initial.windowWidth <= (ceiling?.columns ?? Int.max),
                initial.windowHeight <= (ceiling?.rows ?? Int.max)
            {
                await repaintIfNeeded(
                    paneWidth: initial.paneWidth, paneHeight: initial.paneHeight,
                    viewColumns: targetColumns, viewRows: targetRows)
                return
            }
            guard
                let final = try await runSizer(
                    from: initial, targetColumns: targetColumns, targetRows: targetRows, ceiling: ceiling)
            else {
                return
            }
            await repaintIfNeeded(
                paneWidth: final.paneWidth, paneHeight: final.paneHeight,
                viewColumns: targetColumns, viewRows: targetRows)
        } catch {
            return
        }
    }

    private func runSizer(
        from initial: TmuxPaneGeometry, targetColumns: Int, targetRows: Int, ceiling: TmuxPaneSize.Request?
    ) async throws -> TmuxPaneGeometry? {
        var sizer = TmuxPaneSizer(targetColumns: targetColumns, targetRows: targetRows, ceiling: ceiling)
        let first = sizer.initialRequest(from: initial)
        try await client.post(
            TmuxPaneSize.sizeCommand(
                window: initial.windowID, columns: first.columns, rows: first.rows,
                clearingIgnoreSize: ignoringSize))
        ignoringSize = false
        guard var geometry = try await readGeometry() else { return nil }
        lastSizedWindow = (geometry.windowWidth, geometry.windowHeight)
        while let next = sizer.nextRequest(after: geometry) {
            guard isViewed, sizesWindow, viewColumns == targetColumns, viewRows == targetRows else {
                return nil
            }
            try await client.post(
                TmuxPaneSize.sizeCommand(window: geometry.windowID, columns: next.columns, rows: next.rows))
            guard let updated = try await readGeometry() else { return nil }
            geometry = updated
            lastSizedWindow = (geometry.windowWidth, geometry.windowHeight)
        }
        guard isViewed, sizesWindow, viewColumns == targetColumns, viewRows == targetRows else {
            return nil
        }
        settled = (geometry, targetColumns, targetRows, ceiling)
        return geometry
    }

    private func readClientCeiling(for window: String) async throws -> CeilingRead {
        let reply: TmuxControlReply
        do {
            reply = try await client.run(TmuxPaneSize.clientsCommand(), timeout: Self.answerTimeout)
        } catch TransportError.timedOut {
            return .unreadable
        }
        guard reply.succeeded else { return .unreadable }
        return .ceiling(await ignoreOtherClients(from: reply.lines, window: window))
    }

    private func ignoreOtherClients(from lines: [Data], window: String) async -> TmuxPaneSize.Request? {
        guard !isClosing, isViewed else { return nil }
        let previous = ignoredClients
        let activeNames = Set(TmuxPaneSize.desktopClients(from: lines).map(\.name))
        let targets = TmuxPaneSize.otherClients(from: lines, forWindow: window)
        var nextIgnored = ignoredClients.filter { activeNames.contains($0) }
        for name in targets where !nextIgnored.contains(name) {
            nextIgnored.append(name)
        }
        if nextIgnored != previous, let ready = readyStart {
            let option = TmuxAttachScript.ignoredClientsOption(session: ready.session)
            do {
                if nextIgnored.isEmpty {
                    try await client.post(TmuxControlCommand(["set-option", "-gu", option]))
                } else {
                    try await client.post(
                        TmuxControlCommand(["set-option", "-g", option, nextIgnored.joined(separator: " ")]))
                }
            } catch {
                return targets.isEmpty ? nil : TmuxPaneSize.clientCeiling(from: lines, forWindow: window)
            }
        }
        guard !isClosing else { return nil }
        ignoredClients = nextIgnored
        var failed = false
        for name in targets {
            guard !isClosing, isViewed else { return nil }
            do {
                try await client.post(TmuxPaneSize.ignoreSizeCommand(of: name))
            } catch {
                failed = true
            }
        }
        return failed ? TmuxPaneSize.clientCeiling(from: lines, forWindow: window) : nil
    }

    private func stopIgnoringOtherClients() async {
        let names = ignoredClients
        ignoredClients = []
        for name in names {
            _ = try? await client.run(TmuxPaneSize.stopIgnoringSizeCommand(of: name), timeout: .seconds(2))
        }
        if !names.isEmpty, let ready = readyStart {
            _ = try? await client.run(
                TmuxControlCommand(["set-option", "-gu", TmuxAttachScript.ignoredClientsOption(session: ready.session)]),
                timeout: .seconds(2))
        }
    }

    private func readGeometry() async throws -> TmuxPaneGeometry? {
        let reply: TmuxControlReply
        do {
            reply = try await client.run(TmuxPaneSize.readCommand(pane: pane), timeout: Self.answerTimeout)
        } catch TransportError.timedOut {
            return nil
        }
        guard reply.succeeded, let line = reply.lines.first else { return nil }
        return TmuxPaneGeometry(line)
    }

    private func repaintIfNeeded(paneWidth: Int, paneHeight: Int, viewColumns: Int, viewRows: Int) async {
        let current = (paneWidth: paneWidth, paneHeight: paneHeight, viewColumns: viewColumns, viewRows: viewRows)
        if let last = lastPainted,
            last.paneWidth == current.paneWidth,
            last.paneHeight == current.paneHeight,
            last.viewColumns == current.viewColumns,
            last.viewRows == current.viewRows
        {
            return
        }
        lastPainted = current
        guard var feed else { return }
        feed.updateViewRows(viewRows)
        let actions = feed.repaint()
        self.feed = feed
        await perform(actions)
    }

    // MARK: Input

    /// How long tmux may take to answer a read of `#{pane_key_mode}`, whose
    /// key is then dropped, or a paste, whose buffer is then deleted.
    static let answerTimeout = Duration.seconds(10)

    package func type(_ bytes: Data, moreQueued: @Sendable () -> Bool = { false }) async throws {
        try await typeBatch([bytes], moreQueued: moreQueued)
    }

    package func typeBatch(_ batches: [Data], moreQueued: @Sendable () -> Bool = { false }) async throws {
        var posted = false
        for (index, bytes) in batches.enumerated() {
            let hasMore = index + 1 < batches.count || moreQueued()
            for input in typed.read(bytes, moreQueued: hasMore) {
                switch input {
                case .text(let text):
                    try await leaveMode()
                    try await client.post(TmuxControlCommand(["send-keys", "-l", "-t", pane, "--", text]))
                    posted = true
                case .key(let key):
                    guard try await tmuxEncodes(key) else { continue }
                    try await leaveMode()
                    try await client.post(TmuxControlCommand(["send-keys", "-t", pane, key.name]))
                    posted = true
                case .paste(let text):
                    try await paste(text)
                case .reports(let reports):
                    try await sendReports(reports)
                    posted = true
                }
            }
        }
        if posted, !isClosing {
            try await flushPosted()
        }
    }

    package func scroll(_ bytes: Data) async throws {
        var posted = false
        for input in TmuxKeyReader.keys(in: Array(bytes)).inputs {
            switch input {
            case .key(let key) where !key.isExtended:
                try await client.post(unlessInMode(TmuxControlCommand(["send-keys", "-t", pane, key.name])), replies: 2)
                posted = true
            case .reports(let reports):
                try await sendReports(reports)
                posted = true
            case .text, .key, .paste:
                continue
            }
        }
        if posted, !isClosing {
            try await flushPosted()
        }
    }

    private func flushPosted() async throws {
        do {
            try await client.flushWrites()
        } catch is CancellationError where isClosing {
        }
    }

    private static let doesNothing = TmuxControlCommand(["display-message", "-p", ""])

    private func unlessInMode(_ command: TmuxControlCommand) -> TmuxControlCommand {
        TmuxControlCommand(["if-shell", "-F", "-t", pane, "#{pane_in_mode}", Self.doesNothing.line, command.line])
    }

    private func leaveMode() async throws {
        try await client.post(leavingMode, replies: 2)
    }

    private var keyModeRead: TmuxControlCommand {
        TmuxControlCommand(["display-message", "-p", "-t", pane, TmuxKey.paneKeyModeFormat])
    }

    private func sendReports(_ reports: [TmuxReport]) async throws {
        let size = feed?.paneSize
        let bytes = reports.flatMap { report in
            size.map { report.aimed(columns: $0.columns, rows: $0.rows) } ?? report.bytes
        }
        let sendKeys = TmuxControlCommand(["send-keys", "-H", "-t", pane] + bytes.map { String(format: "%02x", $0) })
        try await client.post(unlessInMode(sendKeys), replies: 2)
    }

    private enum PasteReply {
        case pasted
        case refused
        case timedOut
    }

    /// Pastes `text` from the buffer named for this Attach, setting and
    /// pasting it in one `;`-separated command list so the server runs both
    /// (with `-d` deleting the buffer) or neither if the client disconnects.
    /// A paste that failed or went unanswered while the client lives still
    /// posts an explicit `delete-buffer` by that name.
    private func paste(_ text: String) async throws {
        _ = try await pasteFromNamedBuffer(text)
    }

    private func pasteFromNamedBuffer(
        _ text: String,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        onSent: (@Sendable () -> Void)? = nil
    ) async throws -> PasteReply {
        guard !text.isEmpty else { return .pasted }
        let sent = Mutex(false)
        let reply: PasteReply
        do {
            try await leaveMode()
            let pasted = try await client.run(
                after: TmuxControlCommand(["set-buffer", "-b", session, "--", text]),
                TmuxControlCommand(["paste-buffer", "-p", "-r", "-d", "-b", session, "-t", pane]),
                timeout: Self.answerTimeout,
                sleep: sleep,
                onSent: {
                    sent.withLock { $0 = true }
                    onSent?()
                }
            ).succeeded
            reply = pasted ? .pasted : .refused
        } catch TransportError.timedOut {
            reply = .timedOut
        } catch {
            if sent.withLock({ $0 }) {
                try? await client.post(TmuxControlCommand(["delete-buffer", "-b", session]))
            }
            throw error
        }
        if reply != .pasted {
            try await client.post(TmuxControlCommand(["delete-buffer", "-b", session]))
        }
        return reply
    }

    package func bracketedPaste() -> TmuxBracketedPaste {
        feed?.bracketedPaste ?? .disabled
    }

    package func sendPaste(
        _ text: String,
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async -> TmuxSendWriteOutcome {
        guard !text.isEmpty else { return .left }
        guard await client.end == nil else { return .notLeft }
        let sent = Mutex(false)
        do {
            switch try await pasteFromNamedBuffer(
                text, sleep: sleep, onSent: { sent.withLock { $0 = true } })
            {
            case .pasted: return .left
            case .refused: return .notLeft
            case .timedOut: return .unknown
            }
        } catch {
            return sent.withLock { $0 } ? .unknown : .notLeft
        }
    }

    package func sendKey(
        _ name: String,
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async -> TmuxSendWriteOutcome {
        await runSendCommand(["send-keys", "-t", pane, name], leavingMode: true, sleep: sleep)
    }

    package func sendText(
        _ text: String,
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async -> TmuxSendWriteOutcome {
        guard !text.isEmpty else { return .left }
        return await runSendCommand(["send-keys", "-l", "-t", pane, "--", text], leavingMode: true, sleep: sleep)
    }

    package func canSendKey(
        _ key: TmuxKey,
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async -> Bool? {
        guard key.isExtended else { return true }
        guard await client.end == nil else { return nil }
        do {
            try await leaveMode()
            let reply = try await client.run(keyModeRead, timeout: Self.answerTimeout, sleep: sleep)
            guard reply.succeeded else { return false }
            let mode = reply.lines.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
            return key.isSent(whilePaneKeyModeReads: mode)
        } catch TransportError.timedOut {
            return false
        } catch {
            return nil
        }
    }

    /// `capture-pane -e -p`: the screen a Stop guard reads, escape sequences kept.
    package func capturePane(
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async -> TmuxPaneCapture {
        guard await client.end == nil else { return .notLeft }
        let sent = Mutex(false)
        do {
            let reply = try await client.run(
                TmuxControlCommand(["capture-pane", "-p", "-e", "-t", pane]),
                timeout: Self.answerTimeout,
                sleep: sleep,
                onSent: { sent.withLock { $0 = true } })
            guard reply.succeeded else { return .notLeft }
            let text = reply.lines.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
            return .text(text)
        } catch {
            return sent.withLock { $0 } ? .unknown : .notLeft
        }
    }

    package func sendHexByte(
        _ byte: UInt8,
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async -> TmuxSendWriteOutcome {
        await runSendCommand(
            ["send-keys", "-H", "-t", pane, String(format: "%02x", byte)], leavingMode: true, sleep: sleep)
    }

    package func settleSend(
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async -> TmuxSendWriteOutcome {
        await runSendCommand(["display-message", "-p", ""], sleep: sleep)
    }

    private func runSendCommand(
        _ words: [String],
        leavingMode leaves: Bool = false,
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async -> TmuxSendWriteOutcome {
        guard await client.end == nil else { return .notLeft }
        let sent = Mutex(false)
        do {
            if leaves { try await leaveMode() }
            let succeeded = try await client.run(
                TmuxControlCommand(words),
                timeout: Self.answerTimeout,
                sleep: sleep,
                onSent: { sent.withLock { $0 = true } }
            ).succeeded
            return succeeded ? .left : .notLeft
        } catch {
            return sent.withLock { $0 } ? .unknown : .notLeft
        }
    }

    private func tmuxEncodes(_ key: TmuxKey) async throws -> Bool {
        guard key.isExtended else { return true }
        if let cached = cachedPaneKeyMode {
            return key.isSent(whilePaneKeyModeReads: cached)
        }
        let reply: TmuxControlReply
        do {
            try await leaveMode()
            reply = try await client.run(keyModeRead, timeout: Self.answerTimeout)
        } catch TransportError.timedOut {
            return false
        }
        guard reply.succeeded else { return false }
        let mode = reply.lines.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
        cachedPaneKeyMode = mode
        return key.isSent(whilePaneKeyModeReads: mode)
    }

    // MARK: Output

    private func deliver(_ bytes: Data) {
        guard outcome == nil, !bytes.isEmpty else { return }
        if let reader {
            self.reader = nil
            reader.continuation.resume(returning: bytes)
        } else {
            pending.append(bytes)
        }
    }

    private func finishOutput(_ result: Result<Void, any Error>) {
        guard outcome == nil else { return }
        outcome = result
        guard let reader else { return }
        self.reader = nil
        if pending.isEmpty {
            reader.continuation.resume(with: result.map { nil })
        } else {
            let bytes = pending
            pending = Data()
            reader.continuation.resume(returning: bytes)
        }
    }

    private func cancelReader(_ id: UInt64) {
        guard let reader, reader.id == id else { return }
        self.reader = nil
        reader.continuation.resume(throwing: CancellationError())
    }

    package func read() async throws -> Data? {
        try Task.checkCancellation()
        if !pending.isEmpty {
            defer { pending = Data() }
            return pending
        }
        if let outcome { return try outcome.map { nil }.get() }
        guard reader == nil else { throw CancellationError() }
        nextReaderID &+= 1
        let id = nextReaderID
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    reader = (id, continuation)
                }
            }
        } onCancel: {
            Task { await self.cancelReader(id) }
        }
    }
}
