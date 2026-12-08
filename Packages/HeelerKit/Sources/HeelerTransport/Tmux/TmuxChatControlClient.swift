import Foundation
import Synchronization
import HeelerCore

package actor TmuxChatControlClient {
    package static let idleTimeout: Duration = .seconds(120)
    package static let bracketedPasteProbeFormat = "#{pane_id} #{bracket_paste_flag} #{pane_in_mode}"
    private static let closeTimeout: Duration = .seconds(2)

    private struct ActiveSession: Sendable {
        let token: UInt64
        let sessionName: String
        let paths: TmuxPaths
        let instance: TmuxServerInstance
        let client: TmuxControlClient
        let watcher: Task<Void, Never>
    }

    private final class ReleaseFlag: Sendable {
        private let released = Mutex(false)

        func claim() -> Bool {
            released.withLock { already -> Bool in
                if already { return false }
                already = true
                return true
            }
        }
    }

    private enum PasteReply {
        case pasted
        case refused
        case timedOut
    }

    private final class BufferCounter: Sendable {
        private let value = Mutex<UInt64>(0)

        func next() -> UInt64 {
            value.withLock { current in
                current &+= 1
                return current
            }
        }
    }

    private let connection: any TmuxHostConnection
    private let nextAttachSession: @Sendable () -> String
    private let startLimit: Duration
    private let onActivity: (@Sendable () -> Void)?
    private let bufferCounter = BufferCounter()
    private var activeSession: ActiveSession?
    private var opening: Task<ActiveSession, any Error>?
    private var nextSessionToken: UInt64 = 0
    private var inFlightOperations = 0
    private var idleGeneration: UInt64 = 0
    private var idleTask: Task<Void, Never>?
    private var closed = false

    package init(
        connection: any TmuxHostConnection,
        nextAttachSession: @escaping @Sendable () -> String,
        startLimit: Duration,
        onActivity: (@Sendable () -> Void)? = nil
    ) {
        self.connection = connection
        self.nextAttachSession = nextAttachSession
        self.startLimit = startLimit
        self.onActivity = onActivity
    }

    package func capturePaneScreen(
        pane: String,
        paths: TmuxPaths,
        expectedInstance: String?
    ) async throws -> TmuxCapturedPaneScreen {
        try requireOpen()
        guard TmuxAttachScript.isPaneID(pane) else { throw TransportError.tmuxPaneGone }
        beginOperation()
        defer { endOperation() }

        let (session, wasWarm) = try await acquireSession(paths: paths, expectedInstance: expectedInstance)
        let reply: TmuxControlReply
        let instance: TmuxServerInstance
        do {
            reply = try await session.client.run(
                TmuxControlCommand(["capture-pane", "-p", "-e", "-t", pane]),
                timeout: TmuxPaneAttach.answerTimeout)
            instance = session.instance
        } catch is TmuxControlClient.Ended where wasWarm {
            invalidate(token: session.token)
            let (fresh, _) = try await acquireSession(paths: paths, expectedInstance: expectedInstance)
            do {
                reply = try await fresh.client.run(
                    TmuxControlCommand(["capture-pane", "-p", "-e", "-t", pane]),
                    timeout: TmuxPaneAttach.answerTimeout)
                instance = fresh.instance
            } catch {
                throw Self.mapCommandError(error)
            }
        } catch {
            throw Self.mapCommandError(error)
        }
        onActivity?()
        guard reply.succeeded else {
            throw Self.commandFailure(reply)
        }
        let text = reply.lines.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
        return TmuxCapturedPaneScreen(instance: instance, text: text)
    }

    package func openChatSend(
        pane: String,
        paths: TmuxPaths,
        expectedInstance: String?
    ) async throws -> TmuxChatSendHandle {
        try requireOpen()
        guard TmuxAttachScript.isPaneID(pane) else { throw TransportError.tmuxPaneGone }
        beginOperation()
        var transferredLease = false
        defer {
            if !transferredLease {
                endOperation()
            }
        }

        let probeCommand = TmuxControlCommand(["display-message", "-p", "-t", pane, Self.bracketedPasteProbeFormat])
        var (session, wasWarm) = try await acquireSession(paths: paths, expectedInstance: expectedInstance)
        let reply: TmuxControlReply
        do {
            reply = try await session.client.run(probeCommand, timeout: TmuxPaneAttach.answerTimeout)
        } catch is TmuxControlClient.Ended where wasWarm {
            invalidate(token: session.token)
            let (fresh, _) = try await acquireSession(paths: paths, expectedInstance: expectedInstance)
            session = fresh
            wasWarm = false
            do {
                reply = try await fresh.client.run(probeCommand, timeout: TmuxPaneAttach.answerTimeout)
            } catch {
                throw Self.mapCommandError(error)
            }
        } catch {
            throw Self.mapCommandError(error)
        }
        onActivity?()
        guard reply.succeeded else {
            throw Self.commandFailure(reply)
        }
        let bracketedPaste = Self.parseBracketedPaste(from: reply, pane: pane)
        let client = session.client
        let sessionName = session.sessionName
        let activity = onActivity
        let counter = bufferCounter
        let send = TmuxAttachSend(
            bracketedPaste: { bracketedPaste },
            paste: { text, sleep in
                let outcome = await Self.sendPaste(
                    text,
                    pane: pane,
                    sessionName: sessionName,
                    counter: counter,
                    on: client,
                    sleep: sleep)
                if outcome == .left { activity?() }
                return outcome
            },
            sendKey: { name, sleep in
                let outcome = await Self.runSendCommand(
                    ["send-keys", "-t", pane, name], leavingModeOf: pane, on: client, sleep: sleep)
                if outcome == .left { activity?() }
                return outcome
            },
            sendText: { text, sleep in
                guard !text.isEmpty else { return .left }
                let outcome = await Self.runSendCommand(
                    ["send-keys", "-l", "-t", pane, "--", text], leavingModeOf: pane, on: client, sleep: sleep)
                if outcome == .left { activity?() }
                return outcome
            },
            sendHexByte: { byte, sleep in
                let outcome = await Self.runSendCommand(
                    ["send-keys", "-H", "-t", pane, String(format: "%02x", byte)], leavingModeOf: pane, on: client,
                    sleep: sleep)
                if outcome == .left { activity?() }
                return outcome
            },
            canSendKey: { key, sleep in
                let result = await Self.canSendKey(key, pane: pane, on: client, sleep: sleep)
                if result != nil { activity?() }
                return result
            },
            capturePane: { sleep in
                let result = await Self.capturePane(pane: pane, on: client, sleep: sleep)
                if case .text = result { activity?() }
                return result
            },
            settle: { sleep in
                await Self.runSendCommand(["display-message", "-p", ""], on: client, sleep: sleep)
            })
        let releaseFlag = ReleaseFlag()
        let release: @Sendable () async -> Void = { [weak self] in
            guard releaseFlag.claim() else { return }
            await self?.endOperation()
        }
        transferredLease = true
        return TmuxChatSendHandle(tmuxSend: send, wasWarm: wasWarm, release: release)
    }

    package func settle(sleep: @escaping TmuxAttachSend.Sleep) async -> TmuxSendWriteOutcome {
        guard let session = activeSession, await session.client.end == nil else {
            return .left
        }
        beginOperation()
        defer { endOperation() }
        return await Self.runSendCommand(["display-message", "-p", ""], on: session.client, sleep: sleep)
    }

    package func close() async {
        closed = true
        idleTask?.cancel()
        idleTask = nil
        let pending = opening
        opening = nil
        pending?.cancel()
        let current = activeSession
        activeSession = nil
        if let current {
            current.watcher.cancel()
            await current.client.close()
        }
        if let opened = try? await pending?.value, opened.token != current?.token {
            opened.watcher.cancel()
            await opened.client.close()
        }
    }

    package func abandon() async {
        closed = true
        idleTask?.cancel()
        idleTask = nil
        let pending = opening
        opening = nil
        pending?.cancel()
        let current = activeSession
        activeSession = nil
        if let current {
            current.watcher.cancel()
            let client = current.client
            Task { await client.close() }
        }
    }

    private func requireOpen() throws {
        guard !closed else {
            throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is closed."))
        }
    }

    private func beginOperation() {
        inFlightOperations += 1
        idleTask?.cancel()
        idleTask = nil
    }

    private func endOperation() {
        if inFlightOperations > 0 {
            inFlightOperations -= 1
        }
        guard inFlightOperations == 0, activeSession != nil, !closed else { return }
        idleGeneration &+= 1
        let generation = idleGeneration
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.idleTimeout)
            } catch {
                return
            }
            await self?.expireIdle(generation: generation)
        }
    }

    private func expireIdle(generation: UInt64) async {
        guard !closed, idleGeneration == generation, inFlightOperations == 0, let current = activeSession else {
            return
        }
        activeSession = nil
        idleTask = nil
        current.watcher.cancel()
        await current.client.close()
    }

    private func sessionDidEnd(token: UInt64) {
        guard activeSession?.token == token else { return }
        activeSession = nil
        idleTask?.cancel()
        idleTask = nil
    }

    private func invalidate(token: UInt64) {
        guard let current = activeSession, current.token == token else { return }
        activeSession = nil
        idleTask?.cancel()
        idleTask = nil
        current.watcher.cancel()
        let client = current.client
        Task { await client.close() }
    }

    private func acquireSession(
        paths: TmuxPaths,
        expectedInstance: String?
    ) async throws -> (session: ActiveSession, wasWarm: Bool) {
        while true {
            try requireOpen()
            if let existing = activeSession {
                if await existing.client.end == nil,
                   existing.paths == paths,
                   expectedInstance == nil || existing.instance.id == expectedInstance
                {
                    return (existing, true)
                }
                if activeSession?.token == existing.token {
                    activeSession = nil
                    existing.watcher.cancel()
                    await existing.client.close()
                }
                continue
            }

            if let inFlight = opening {
                let opened = try await inFlight.value
                try requireOpen()
                guard await opened.client.end == nil else { continue }
                guard opened.paths == paths else {
                    if activeSession?.token == opened.token {
                        activeSession = nil
                        opened.watcher.cancel()
                        await opened.client.close()
                    }
                    continue
                }
                if let expectedInstance, opened.instance.id != expectedInstance {
                    throw TransportError.tmuxServerGone
                }
                return (opened, false)
            }

            let openTask = Task<ActiveSession, any Error> {
                try await self.openSession(paths: paths)
            }
            opening = openTask
            let opened: ActiveSession
            do {
                opened = try await openTask.value
            } catch {
                if opening == openTask {
                    opening = nil
                }
                throw error
            }
            if opening == openTask {
                opening = nil
            }
            if closed {
                opened.watcher.cancel()
                await opened.client.close()
                throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is closed."))
            }
            activeSession = opened
            if let expectedInstance, opened.instance.id != expectedInstance {
                throw TransportError.tmuxServerGone
            }
            return (opened, false)
        }
    }

    private func openSession(paths: TmuxPaths) async throws -> ActiveSession {
        try requireOpen()
        let sessionName = nextAttachSession()
        let script = TmuxAttachScript.controlClientScript(paths: paths, session: sessionName)
        let channel = try await SSHOperationContext.withInteractive {
            try await self.connection.openTmuxControlClient(Data(script.utf8))
        }
        if closed || Task.isCancelled {
            try? await channel.close(timeout: Self.closeTimeout)
            if closed {
                throw TransportError.sshUnreachable(detail: String(localized: "The SSH connection is closed."))
            }
            throw CancellationError()
        }
        let client = TmuxControlClient(
            channel: channel,
            closeCommand: TmuxAttachScript.killSession(session: sessionName),
            waitsForFirstOutput: true,
            batchesWrites: true)
        let replies: [TmuxControlReply]
        do {
            replies = try await client.runSequence(
                [
                    TmuxPaneSize.ignoreSizeCommand(),
                    TmuxAttachScript.barrier(session: sessionName),
                ],
                timeout: startLimit)
        } catch {
            await client.close()
            throw Self.mapStartError(error)
        }
        guard replies.count == 2,
              replies[1].succeeded,
              let instance = Self.parseServerInstance(from: replies[1])
        else {
            await client.close()
            throw TransportError.tmuxServerGone
        }
        nextSessionToken &+= 1
        let token = nextSessionToken
        let events = client.events
        let watcher = Task { [weak self] in
            for await event in events {
                if case .ended = event {
                    await self?.sessionDidEnd(token: token)
                    return
                }
            }
            await self?.sessionDidEnd(token: token)
        }
        return ActiveSession(
            token: token,
            sessionName: sessionName,
            paths: paths,
            instance: instance,
            client: client,
            watcher: watcher)
    }

    private static func parseServerInstance(from reply: TmuxControlReply) -> TmuxServerInstance? {
        for line in reply.lines {
            let fields = String(decoding: line, as: UTF8.self).split(separator: " ")
            if fields.count >= 2,
               let pid = Int(fields[0]), pid > 0,
               let startTime = Int(fields[1]), startTime > 0
            {
                return TmuxServerInstance(pid: pid, startTime: startTime)
            }
        }
        return nil
    }

    private static func parseBracketedPaste(from reply: TmuxControlReply, pane: String) -> TmuxPaneFeed.BracketedPaste {
        guard let line = reply.lines.first else { return .unreportedAndNotTurnedOff }
        let text = String(decoding: line, as: UTF8.self)
        let fields = text.split(separator: " ", omittingEmptySubsequences: false)
        if fields.count == 3, fields[0] == pane {
            guard !TmuxPaneModes.isInMode(String(fields[2])) else { return .unreportedAndNotTurnedOff }
            switch fields[1] {
            case "1": return .enabled
            case "0": return .disabled
            default: return .unreportedAndNotTurnedOff
            }
        }
        if let modes = TmuxPaneModes(line) {
            switch modes.bracketedPaste {
            case true: return .enabled
            case false: return .disabled
            case nil: return .unreportedAndNotTurnedOff
            }
        }
        switch text.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "1": return .enabled
        case "0": return .disabled
        default: return .unreportedAndNotTurnedOff
        }
    }

    private static func mapStartError(_ error: any Error) -> any Error {
        if let ended = error as? TmuxControlClient.Ended {
            switch ended.end {
            case .failed(let failure): return failure
            case .closed: return CancellationError()
            case .exited, .channelEnded: return TransportError.tmuxServerGone
            }
        }
        return error
    }

    private static func mapCommandError(_ error: any Error) -> any Error {
        if let ended = error as? TmuxControlClient.Ended {
            switch ended.end {
            case .failed(let failure): return failure
            case .closed: return CancellationError()
            case .exited, .channelEnded: return TransportError.tmuxServerGone
            }
        }
        return error
    }

    private static func commandFailure(_ reply: TmuxControlReply) -> TransportError {
        let lines = reply.lines.map { String(decoding: $0, as: UTF8.self) }
        if lines.contains(where: { $0.contains("can't find pane") }) {
            return .tmuxPaneGone
        }
        if lines.contains(where: { $0.contains("no server running") || $0.contains("error connecting") }) {
            return .tmuxServerGone
        }
        let detail = lines.map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
        if let detail {
            return .malformedResponse(String(localized: "Tmux: \(detail)"))
        }
        return .malformedResponse(String(localized: "Tmux: The command failed."))
    }

    private static func pasteFromNamedBuffer(
        _ text: String,
        pane: String,
        bufferName: String,
        on client: TmuxControlClient,
        sleep: @escaping TmuxAttachSend.Sleep,
        onSent: (@Sendable () -> Void)?
    ) async throws -> PasteReply {
        guard !text.isEmpty else { return .pasted }
        let sent = Mutex(false)
        let reply: PasteReply
        do {
            try await leaveMode(of: pane, on: client)
            let pasted = try await client.run(
                after: TmuxControlCommand(["set-buffer", "-b", bufferName, "--", text]),
                TmuxControlCommand(["paste-buffer", "-p", "-r", "-d", "-b", bufferName, "-t", pane]),
                timeout: TmuxPaneAttach.answerTimeout,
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
                try? await client.post(TmuxControlCommand(["delete-buffer", "-b", bufferName]))
            }
            throw error
        }
        if reply != .pasted {
            try? await client.post(TmuxControlCommand(["delete-buffer", "-b", bufferName]))
        }
        return reply
    }

    private static func sendPaste(
        _ text: String,
        pane: String,
        sessionName: String,
        counter: BufferCounter,
        on client: TmuxControlClient,
        sleep: @escaping TmuxAttachSend.Sleep
    ) async -> TmuxSendWriteOutcome {
        guard !text.isEmpty else { return .left }
        guard await client.end == nil else { return .notLeft }
        let seq = counter.next()
        let bufferName = "\(sessionName)-\(seq)"
        let sent = Mutex(false)
        do {
            switch try await pasteFromNamedBuffer(
                text,
                pane: pane,
                bufferName: bufferName,
                on: client,
                sleep: sleep,
                onSent: { sent.withLock { $0 = true } })
            {
            case .pasted: return .left
            case .refused: return .notLeft
            case .timedOut: return .unknown
            }
        } catch {
            return sent.withLock { $0 } ? .unknown : .notLeft
        }
    }

    private static func leaveMode(of pane: String, on client: TmuxControlClient) async throws {
        try await client.post(.leavingMode(of: pane), replies: 2)
    }

    private static func runSendCommand(
        _ words: [String],
        leavingModeOf pane: String? = nil,
        on client: TmuxControlClient,
        sleep: @escaping TmuxAttachSend.Sleep
    ) async -> TmuxSendWriteOutcome {
        guard await client.end == nil else { return .notLeft }
        let sent = Mutex(false)
        do {
            if let pane { try await leaveMode(of: pane, on: client) }
            let succeeded = try await client.run(
                TmuxControlCommand(words),
                timeout: TmuxPaneAttach.answerTimeout,
                sleep: sleep,
                onSent: { sent.withLock { $0 = true } }
            ).succeeded
            return succeeded ? .left : .notLeft
        } catch {
            return sent.withLock { $0 } ? .unknown : .notLeft
        }
    }

    private static func canSendKey(
        _ key: TmuxKey,
        pane: String,
        on client: TmuxControlClient,
        sleep: @escaping TmuxAttachSend.Sleep
    ) async -> Bool? {
        guard key.isExtended else { return true }
        guard await client.end == nil else { return nil }
        do {
            try await leaveMode(of: pane, on: client)
            let reply = try await client.run(
                TmuxControlCommand(["display-message", "-p", "-t", pane, TmuxKey.paneKeyModeFormat]),
                timeout: TmuxPaneAttach.answerTimeout,
                sleep: sleep)
            guard reply.succeeded else { return false }
            let mode = reply.lines.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
            return key.isSent(whilePaneKeyModeReads: mode)
        } catch TransportError.timedOut {
            return false
        } catch {
            return nil
        }
    }

    private static func capturePane(
        pane: String,
        on client: TmuxControlClient,
        sleep: @escaping TmuxAttachSend.Sleep
    ) async -> TmuxPaneCapture {
        guard await client.end == nil else { return .notLeft }
        let sent = Mutex(false)
        do {
            let reply = try await client.run(
                TmuxControlCommand(["capture-pane", "-p", "-e", "-t", pane]),
                timeout: TmuxPaneAttach.answerTimeout,
                sleep: sleep,
                onSent: { sent.withLock { $0 = true } })
            guard reply.succeeded else { return .notLeft }
            let text = reply.lines.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
            return .text(text)
        } catch {
            return sent.withLock { $0 } ? .unknown : .notLeft
        }
    }
}
