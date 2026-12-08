import Foundation
import HeelerExtensionCore
import HeelerCore

/// A Terminal's OSC 7501 report, in the program's own words.
package struct HerdrCoreTerminalStatus: Decodable, Equatable, Sendable {
    package let state: String
    package let kind: String?
    package let progress: Int?
    package let app: String
    package let title: String
    package let message: String

    package init(state: String, kind: String?, progress: Int?, app: String, title: String, message: String) {
        self.state = state
        self.kind = kind
        self.progress = progress
        self.app = app
        self.title = title
        self.message = message
    }

    private enum CodingKeys: String, CodingKey {
        case state, kind, progress, app, title
        case message = "msg"
    }

    package init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        state = try fields.decodeIfPresent(String.self, forKey: .state) ?? ""
        kind = try fields.decodeIfPresent(String.self, forKey: .kind)
        progress = try fields.decodeIfPresent(Int.self, forKey: .progress)
        app = try fields.decodeIfPresent(String.self, forKey: .app) ?? ""
        title = try fields.decodeIfPresent(String.self, forKey: .title) ?? ""
        message = try fields.decodeIfPresent(String.self, forKey: .message) ?? ""
    }

    package var normalizedState: String {
        HerdrCoreAgentRule.normalizedProgramState(state, app: app, kind: kind, message: message)
    }
}

/// What holds a Terminal's foreground right now.
package struct HerdrCoreForeground: Decodable, Equatable, Sendable {
    package let pid: Int?
    package let name: String
    package let argv: [String]
    package let cwd: String

    package init(pid: Int?, name: String, argv: [String], cwd: String) {
        self.pid = pid
        self.name = name
        self.argv = argv
        self.cwd = cwd
    }

    private enum CodingKeys: String, CodingKey {
        case pid, name, argv, cwd
    }

    package init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        pid = try fields.decodeIfPresent(Int.self, forKey: .pid)
        name = try fields.decodeIfPresent(String.self, forKey: .name) ?? ""
        argv = try fields.decodeIfPresent([String].self, forKey: .argv) ?? []
        cwd = try fields.decodeIfPresent(String.self, forKey: .cwd) ?? ""
    }
}

/// How a Terminal's program ended, for `lost` and `finished`.
package struct HerdrCoreTerminalEnd: Decodable, Equatable, Sendable {
    package let reason: String?
    package let exitCode: Int?
    package let signal: Int?
    package let finishedMilliseconds: Int?

    private enum CodingKeys: String, CodingKey {
        case reason, signal
        case exitCode = "exit_code"
        case finishedMilliseconds = "finished_ms"
    }

    package init(
        reason: String?,
        exitCode: Int?,
        signal: Int?,
        finishedMilliseconds: Int?
    ) {
        self.reason = reason
        self.exitCode = exitCode
        self.signal = signal
        self.finishedMilliseconds = finishedMilliseconds
    }
}

/// A Terminal as the core's API shows it. Only the address is required, so a
/// newer core may drop or add any other field without breaking inventory.
package struct HerdrCoreTerminalRecord: Decodable, Equatable, Sendable {
    package let address: String
    package let name: String?
    package var labels: [String: String]
    package let argv: [String]
    package let cwd: String
    package var keep: Bool
    package var state: String
    package var pid: Int?
    package var exitCode: Int?
    package let signal: Int?
    package var reason: String?
    package let createdMilliseconds: Int?
    package let finishedMilliseconds: Int?
    package let screen: String?
    package var columns: Int
    package var rows: Int
    package let identity: String?
    package var status: HerdrCoreTerminalStatus?
    package let statusMilliseconds: Int?
    package var records: [String: HerdrCoreTerminalStatus]
    package var turn: Int
    package var reported: Bool
    package var title: String
    package let parent: String?
    package let notify: Bool
    package let dieWithParent: Bool
    package let removeOnExit: Bool
    package let template: String?
    package let submit: String?
    package let stop: String?
    package let pasteGapMilliseconds: Int?
    package var foreground: HerdrCoreForeground?

    /// The core keeps a finished Terminal until it is removed. The Console hides it.
    package var hasFinished: Bool { state == "finished" }

    /// One `foreground` event. A cleared one says the core cannot name the group
    /// holding the terminal, as when its leader has left and a member stays. That
    /// names no program, so the last sample stands until the next.
    package mutating func noteForeground(_ sample: HerdrCoreForeground?) {
        if let sample { foreground = sample }
    }

    /// Between losing a kept Terminal's program and its new shell: live, with
    /// no process and a reason that is not a first spawn still pending.
    package var isRestarting: Bool {
        guard state == "live", pid == nil, let reason else { return false }
        return reason != "spawn_pending"
    }

    private enum CodingKeys: String, CodingKey {
        case address, name, labels, argv, cwd, keep, state, pid, signal, reason, screen, rows
        case identity, status, records, turn, reported, title, parent, notify, template, submit
        case stop, foreground
        case exitCode = "exit_code"
        case createdMilliseconds = "created_ms"
        case finishedMilliseconds = "finished_ms"
        case columns = "cols"
        case statusMilliseconds = "status_ms"
        case dieWithParent = "die_with_parent"
        case removeOnExit = "rm"
        case pasteGapMilliseconds = "paste_gap_ms"
    }

    package init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        address = try fields.decode(String.self, forKey: .address)
        guard !address.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .address, in: fields, debugDescription: "A terminal has an empty address.")
        }
        name = try fields.decodeIfPresent(String.self, forKey: .name)
        labels = try fields.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
        argv = try fields.decodeIfPresent([String].self, forKey: .argv) ?? []
        cwd = try fields.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        keep = try fields.decodeIfPresent(Bool.self, forKey: .keep) ?? false
        state = try fields.decodeIfPresent(String.self, forKey: .state) ?? ""
        pid = try fields.decodeIfPresent(Int.self, forKey: .pid)
        exitCode = try fields.decodeIfPresent(Int.self, forKey: .exitCode)
        signal = try fields.decodeIfPresent(Int.self, forKey: .signal)
        reason = try fields.decodeIfPresent(String.self, forKey: .reason)
        createdMilliseconds = try fields.decodeIfPresent(Int.self, forKey: .createdMilliseconds)
        finishedMilliseconds = try fields.decodeIfPresent(Int.self, forKey: .finishedMilliseconds)
        screen = try fields.decodeIfPresent(String.self, forKey: .screen)
        columns = try fields.decodeIfPresent(Int.self, forKey: .columns) ?? 0
        rows = try fields.decodeIfPresent(Int.self, forKey: .rows) ?? 0
        identity = try fields.decodeIfPresent(String.self, forKey: .identity)
        status = try fields.decodeIfPresent(HerdrCoreTerminalStatus.self, forKey: .status)
        statusMilliseconds = try fields.decodeIfPresent(Int.self, forKey: .statusMilliseconds)
        records = try fields.decodeIfPresent([String: HerdrCoreTerminalStatus].self, forKey: .records) ?? [:]
        turn = try fields.decodeIfPresent(Int.self, forKey: .turn) ?? 0
        reported = try fields.decodeIfPresent(Bool.self, forKey: .reported) ?? false
        title = try fields.decodeIfPresent(String.self, forKey: .title) ?? ""
        parent = try fields.decodeIfPresent(String.self, forKey: .parent)
        notify = try fields.decodeIfPresent(Bool.self, forKey: .notify) ?? false
        dieWithParent = try fields.decodeIfPresent(Bool.self, forKey: .dieWithParent) ?? false
        removeOnExit = try fields.decodeIfPresent(Bool.self, forKey: .removeOnExit) ?? false
        template = try fields.decodeIfPresent(String.self, forKey: .template)
        submit = try fields.decodeIfPresent(String.self, forKey: .submit)
        stop = try fields.decodeIfPresent(String.self, forKey: .stop)
        pasteGapMilliseconds = try fields.decodeIfPresent(Int.self, forKey: .pasteGapMilliseconds)
        foreground = try fields.decodeIfPresent(HerdrCoreForeground.self, forKey: .foreground)
    }

    package init(tmuxPane pane: TmuxInventory.Pane, launchSession: String? = nil) {
        var labels: [String: String] = [:]
        if !pane.agentSession.isEmpty {
            labels[HerdrCoreSessionHint.sessionLabel] = pane.agentSession
        }
        if !pane.chatPick.isEmpty {
            labels[HerdrCoreSessionHint.pickLabel] = pane.chatPick
        }
        if let launchSession, !launchSession.isEmpty {
            labels[HerdrCoreLaunch.sessionHintLabel] = launchSession
        }
        let pid = pane.processID > 0 ? pane.processID : nil
        let argv = pane.foregroundArguments ?? []
        address = pane.paneID
        name = nil
        self.labels = labels
        self.argv = argv
        cwd = pane.path
        keep = false
        state = pane.isDead ? "finished" : "live"
        self.pid = pid
        exitCode = nil
        signal = nil
        reason = nil
        createdMilliseconds = nil
        finishedMilliseconds = nil
        screen = nil
        columns = pane.width
        rows = pane.height
        identity = nil
        status = nil
        statusMilliseconds = nil
        records = [:]
        turn = 0
        reported = false
        title = ""
        parent = nil
        notify = false
        dieWithParent = false
        removeOnExit = false
        template = nil
        submit = nil
        stop = nil
        pasteGapMilliseconds = nil
        // `pane.processID` (`#{pane_pid}`) is the Pane's top process (`self.pid`),
        // often a login shell, while `command`, `foregroundArguments`, and `path`
        // describe its foreground job without reporting that job's pid. Leave
        // `foreground.pid` nil so `HerdrCoreSessionBinder` walks from `record.pid`
        // and relies on `foreground` only for `name`, `argv`, and `cwd`.
        foreground = !pane.isDead && pid != nil
            ? HerdrCoreForeground(pid: nil, name: pane.command, argv: argv, cwd: pane.path)
            : nil
    }

    /// A Rex terminal as `HerdrCoreSessionBinder` reads it: the foreground Rex
    /// names, by pid, name and directory. Rex gives no process of the
    /// terminal's own and only the first argument, so `pid` is nil and `argv`
    /// empty: what needs either says it cannot tell, or leaves it to a pick.
    /// `chatPick` is the pick this device keeps for the terminal, its only
    /// label: nothing on the Host labels a Rex terminal.
    package init(rexTerminal details: RexTerminalDetails, paneID: String, chatPick: String?) {
        address = paneID
        name = nil
        labels = chatPick.map { [HerdrCoreSessionHint.pickLabel: $0] } ?? [:]
        argv = []
        cwd = details.directory ?? ""
        keep = false
        state = "live"
        pid = nil
        exitCode = nil
        signal = nil
        reason = nil
        createdMilliseconds = nil
        finishedMilliseconds = nil
        screen = nil
        columns = 0
        rows = 0
        identity = nil
        status = nil
        statusMilliseconds = nil
        records = [:]
        turn = 0
        reported = false
        title = ""
        parent = nil
        notify = false
        dieWithParent = false
        removeOnExit = false
        template = nil
        submit = nil
        stop = nil
        pasteGapMilliseconds = nil
        foreground = details.processID.map {
            HerdrCoreForeground(pid: $0, name: details.program ?? "", argv: [], cwd: details.directory ?? "")
        }
    }

    package init(
        address: String,
        name: String?,
        labels: [String: String],
        argv: [String],
        cwd: String,
        keep: Bool,
        state: String,
        pid: Int? = nil,
        exitCode: Int? = nil,
        signal: Int?,
        reason: String? = nil,
        createdMilliseconds: Int?,
        finishedMilliseconds: Int?,
        screen: String?,
        columns: Int,
        rows: Int,
        identity: String?,
        status: HerdrCoreTerminalStatus? = nil,
        statusMilliseconds: Int?,
        records: [String: HerdrCoreTerminalStatus],
        turn: Int,
        reported: Bool,
        title: String,
        parent: String?,
        notify: Bool,
        dieWithParent: Bool,
        removeOnExit: Bool,
        template: String?,
        submit: String?,
        stop: String?,
        pasteGapMilliseconds: Int?,
        foreground: HerdrCoreForeground? = nil
    ) {
        self.address = address
        self.name = name
        self.labels = labels
        self.argv = argv
        self.cwd = cwd
        self.keep = keep
        self.state = state
        self.pid = pid
        self.exitCode = exitCode
        self.signal = signal
        self.reason = reason
        self.createdMilliseconds = createdMilliseconds
        self.finishedMilliseconds = finishedMilliseconds
        self.screen = screen
        self.columns = columns
        self.rows = rows
        self.identity = identity
        self.status = status
        self.statusMilliseconds = statusMilliseconds
        self.records = records
        self.turn = turn
        self.reported = reported
        self.title = title
        self.parent = parent
        self.notify = notify
        self.dieWithParent = dieWithParent
        self.removeOnExit = removeOnExit
        self.template = template
        self.submit = submit
        self.stop = stop
        self.pasteGapMilliseconds = pasteGapMilliseconds
        self.foreground = foreground
    }
}

package struct HerdrCoreSnapshot: Equatable, Sendable {
    package let sequence: Int
    package let terminals: [HerdrCoreTerminalRecord]
    package let channel: UInt32?

    package init(sequence: Int, terminals: [HerdrCoreTerminalRecord], channel: UInt32?) {
        self.sequence = sequence
        self.terminals = terminals
        self.channel = channel
    }

    package init(result: JSONValue) throws {
        guard let sequence = HerdrCoreWire.integer(result["seq"]), sequence >= 0,
            let terminalsValue = result["terminals"], case .array = terminalsValue
        else { throw TransportError.malformedResponse(String(localized: "Herdr Core: Invalid subscription snapshot.")) }
        self.sequence = sequence
        let decoded: [HerdrCoreTerminalRecord] = try HerdrCoreWire.typed(terminalsValue)
        terminals = decoded.filter { !$0.address.contains("/") }
        channel = HerdrCoreWire.integer(result["channel"]).flatMap(UInt32.init(exactly:))
    }
}

/// One fact change from the core, or the local `dropped` marker.
package enum HerdrCoreEvent: Equatable, Sendable {
    case created(HerdrCoreTerminalRecord)
    case restarted(HerdrCoreTerminalRecord)
    case size(terminal: String, columns: Int, rows: Int)
    case title(terminal: String, title: String)
    case foreground(terminal: String, HerdrCoreForeground?)
    case status(terminal: String, HerdrCoreTerminalStatus?, records: [String: HerdrCoreTerminalStatus], reported: Bool)
    case turn(terminal: String, turn: Int, state: String?)
    case labels(terminal: String, [String: String])
    case keep(terminal: String, Bool)
    case document(name: String, version: Int, machine: String?)
    case lost(terminal: String, HerdrCoreTerminalEnd)
    case finished(terminal: String, HerdrCoreTerminalEnd)
    case removed(terminal: String)
    /// A kind this app does not know. It says nothing of the kinds this app does
    /// know, so the deltas stay good and no snapshot is needed.
    case unknown(type: String)
    /// The core dropped this subscriber's backlog and sent this instead.
    case missed(HerdrCoreSnapshot)
    case heartbeat(sequence: Int)
    /// The bounded stream shed older events: the consumer resyncs from a snapshot.
    case dropped
}

/// A subscription's sequence belongs to one core process, so each connection
/// gets a fresh cursor from its own subscribe snapshot. `missed` replaces the
/// inventory and sets a new lower bound: buffered older events must not be
/// reapplied after it.
package struct HerdrCoreTypedEventCursor {
    package private(set) var sequence: Int

    package init(snapshot: HerdrCoreSnapshot) {
        sequence = snapshot.sequence
    }

    package init(sequence: Int) {
        self.sequence = sequence
    }

    package mutating func decode(line: Data) throws -> HerdrCoreEvent? {
        try decode(line: line, using: JSONDecoder())
    }

    package mutating func decode(line: Data, using decoder: JSONDecoder) throws -> HerdrCoreEvent? {
        let decoded: DecodedNotification
        do {
            decoded = try decoder.decode(DecodedNotification.self, from: line)
        } catch let error as TransportError {
            throw error
        } catch {
            throw TransportError.malformedResponse(String(localized: "Herdr Core: Invalid event notification."))
        }
        switch decoded.kind {
        case .ignored:
            return nil
        case .heartbeat(let next):
            return .heartbeat(sequence: next)
        case .missed(let snapshot):
            sequence = snapshot.sequence
            return .missed(snapshot)
        case .event(let next, let event):
            guard next > sequence else { return nil }
            sequence = next
            return event
        }
    }

    private static let terminalKinds: Set<String> = [
        "created", "restarted", "size", "title", "foreground", "status", "turn", "labels", "keep",
        "lost", "finished", "removed",
    ]

    private struct DecodedNotification: Decodable {
        package enum Kind {
            case ignored
            case heartbeat(Int)
            case missed(HerdrCoreSnapshot)
            case event(Int, HerdrCoreEvent?)
        }

        package let kind: Kind

        private enum RootKeys: String, CodingKey {
            case method, params
        }

        private enum ParamsKeys: String, CodingKey {
            case seq, type, terminal, data, machine, terminals, channel
        }

        package init(from decoder: any Decoder) throws {
            let root = try decoder.container(keyedBy: RootKeys.self)
            let method = try? root.decode(String.self, forKey: .method)
            guard method == "event" || method == "heartbeat" || method == "missed" else {
                kind = .ignored
                return
            }
            guard let params = try? root.nestedContainer(keyedBy: ParamsKeys.self, forKey: .params),
                let next = Self.decodeNonNegativeInteger(in: params, forKey: .seq)
            else {
                throw TransportError.malformedResponse(String(localized: "Herdr Core: An event has no sequence."))
            }
            if method == "heartbeat" {
                kind = .heartbeat(next)
                return
            }
            if method == "missed" {
                guard let records = try? params.decode([HerdrCoreTerminalRecord].self, forKey: .terminals) else {
                    throw TransportError.malformedResponse(String(localized: "Herdr Core: Invalid subscription snapshot."))
                }
                let channel = Self.decodeNonNegativeInteger(in: params, forKey: .channel).flatMap(UInt32.init(exactly:))
                kind = .missed(HerdrCoreSnapshot(
                    sequence: next,
                    terminals: records.filter { !$0.address.contains("/") },
                    channel: channel))
                return
            }
            guard let type = try? params.decode(String.self, forKey: .type) else {
                throw TransportError.malformedResponse(String(localized: "Herdr Core: An event has no type."))
            }
            if type == "doc" {
                let document: DocumentData
                do {
                    document = try params.decode(DocumentData.self, forKey: .data)
                } catch {
                    throw TransportError.malformedResponse(String(localized: "Herdr Core: Invalid DocumentData."))
                }
                let machine = try? params.decode(String.self, forKey: .machine)
                kind = .event(next, .document(name: document.name, version: document.version, machine: machine))
                return
            }
            let terminal = try? params.decode(String.self, forKey: .terminal)
            guard let terminal, !terminal.isEmpty else {
                guard HerdrCoreTypedEventCursor.terminalKinds.contains(type) else {
                    kind = .event(next, .unknown(type: type))
                    return
                }
                throw TransportError.malformedResponse(
                    String(localized: "Herdr Core: A terminal event has no terminal address."))
            }
            guard !terminal.contains("/") else {
                kind = .event(next, nil)
                return
            }
            kind = .event(next, try Self.decodeTerminalEvent(type: type, terminal: terminal, params: params))
        }

        private static func decodeTerminalEvent(
            type: String,
            terminal: String,
            params: KeyedDecodingContainer<ParamsKeys>
        ) throws -> HerdrCoreEvent {
            do {
                switch type {
                case "created":
                    return .created(try params.decode(HerdrCoreTerminalRecord.self, forKey: .data))
                case "restarted":
                    return .restarted(try params.decode(HerdrCoreTerminalRecord.self, forKey: .data))
                case "size":
                    let size = try params.decode(SizeData.self, forKey: .data)
                    return .size(terminal: terminal, columns: size.cols, rows: size.rows)
                case "title":
                    let title = try params.decode(TitleData.self, forKey: .data)
                    return .title(terminal: terminal, title: title.title)
                case "foreground":
                    if (try? params.decodeNil(forKey: .data)) == true || !params.contains(.data) {
                        return .foreground(terminal: terminal, nil)
                    }
                    return .foreground(terminal: terminal, try params.decode(HerdrCoreForeground.self, forKey: .data))
                case "status":
                    let status = try params.decode(StatusData.self, forKey: .data)
                    return .status(
                        terminal: terminal, status.status, records: status.records ?? [:],
                        reported: status.reported ?? false)
                case "turn":
                    let turn = try params.decode(TurnData.self, forKey: .data)
                    return .turn(terminal: terminal, turn: turn.turn, state: turn.state)
                case "labels":
                    let labels = try params.decode(LabelsData.self, forKey: .data)
                    return .labels(terminal: terminal, labels.labels)
                case "keep":
                    let keep = try params.decode(KeepData.self, forKey: .data)
                    return .keep(terminal: terminal, keep.keep)
                case "lost":
                    return .lost(terminal: terminal, try params.decode(HerdrCoreTerminalEnd.self, forKey: .data))
                case "finished":
                    return .finished(terminal: terminal, try params.decode(HerdrCoreTerminalEnd.self, forKey: .data))
                case "removed":
                    return .removed(terminal: terminal)
                default:
                    return .unknown(type: type)
                }
            } catch {
                throw TransportError.malformedResponse(String(localized: "Herdr Core: Invalid event payload."))
            }
        }

        private static func decodeNonNegativeInteger(
            in container: KeyedDecodingContainer<ParamsKeys>,
            forKey key: ParamsKeys
        ) -> Int? {
            if let value = try? container.decode(Int.self, forKey: key), value >= 0 {
                return value
            }
            if let number = try? container.decode(Double.self, forKey: key),
                number.isFinite,
                number.rounded(.towardZero) == number,
                number >= 0,
                number < Double(Int.max)
            {
                return Int(number)
            }
            return nil
        }
    }

    private struct DocumentData: Decodable {
        package let name: String
        package let version: Int
    }

    private struct SizeData: Decodable {
        package let cols: Int
        package let rows: Int
    }

    private struct TitleData: Decodable {
        package let title: String
    }

    private struct StatusData: Decodable {
        package let status: HerdrCoreTerminalStatus?
        package let records: [String: HerdrCoreTerminalStatus]?
        package let reported: Bool?
    }

    private struct TurnData: Decodable {
        package let turn: Int
        package let state: String?
    }

    private struct LabelsData: Decodable {
        package let labels: [String: String]
    }

    private struct KeepData: Decodable {
        package let keep: Bool
    }
}

/// The events channel is a byte stream of newline-terminated JSON, cut at
/// 16 KiB and at the credit edge, so a DATA frame can hold part of a line or
/// several lines.
package struct HerdrCoreLineBuffer {
    private let maximumLineBytes: Int
    private var pending = Data()

    package init(maximumLineBytes: Int = HerdrCoreFrame.maximumPayload) {
        self.maximumLineBytes = maximumLineBytes
    }

    package mutating func append(_ bytes: Data) throws -> [Data] {
        var lines: [Data] = []
        var start = bytes.startIndex
        while let newline = bytes[start...].firstIndex(of: 0x0A) {
            if pending.isEmpty {
                let length = newline - start
                guard length <= maximumLineBytes else {
                    throw TransportError.malformedResponse(
                        String(localized: "Herdr Core: An event line exceeds \(maximumLineBytes) bytes."))
                }
                if length > 0 { lines.append(bytes.subdata(in: start..<newline)) }
            } else {
                pending.append(bytes[start..<newline])
                try checkLength()
                if !pending.isEmpty { lines.append(pending) }
                pending = Data()
            }
            start = newline + 1
        }
        if start < bytes.endIndex {
            pending.append(bytes[start..<bytes.endIndex])
            try checkLength()
        }
        return lines
    }

    private func checkLength() throws {
        guard pending.count <= maximumLineBytes else {
            throw TransportError.malformedResponse(
                String(localized: "Herdr Core: An event line exceeds \(maximumLineBytes) bytes."))
        }
    }
}

/// The bytes of an events channel. Real ones are a `HerdrCoreLinkStream`.
package protocol HerdrCoreEventBytes: Sendable {
    /// The next bytes, or nil once the channel ended.
    func read() async throws -> Data?
    func close() async
}

/// What `terminal.read` returns. `lines: 0` reads the screen as the core holds
/// it, so a full-screen program is never scrolled to read it.
package struct HerdrCoreTerminalRead: Decodable, Equatable, Sendable {
    package let text: String
    package let complete: Bool
    /// "screen", "history", or "stitched" for a full-screen program scrolled to read it.
    package let how: String

    package init(
        text: String,
        complete: Bool,
        how: String
    ) {
        self.text = text
        self.complete = complete
        self.how = how
    }
}

/// A live subscription: the subscribe snapshot, then what follows it.
///
/// The snapshot is a property, so no flood can shed it. `events` is bounded:
/// its pump keeps reading, and so keeps returning credit, whether or not the
/// consumer does, and marks what it sheds with `.dropped`, after which the
/// consumer resyncs. Ending is explicit: call `end()`.
package final class HerdrCoreEventStream: Sendable {
    package static let bufferLimit = 256

    package let snapshot: HerdrCoreSnapshot
    /// The core of the link this subscription is on, which is the one `snapshot`
    /// lists and the addresses in it mean something to.
    package let coreID: String
    /// Finishes without error after `end()` or a server CLOSE, and throws if the link dies.
    package let events: AsyncThrowingStream<HerdrCoreEvent, any Error>
    private let source: any HerdrCoreEventBytes
    private let pump: Task<Void, Never>

    package init(
        snapshot: HerdrCoreSnapshot, coreID: String, source: any HerdrCoreEventBytes,
        bufferLimit: Int = HerdrCoreEventStream.bufferLimit
    ) {
        self.snapshot = snapshot
        self.coreID = coreID
        self.source = source
        let (events, continuation) = AsyncThrowingStream<HerdrCoreEvent, any Error>.makeStream(
            bufferingPolicy: .bufferingNewest(bufferLimit))
        self.events = events
        let pump = Task {
            var cursor = HerdrCoreTypedEventCursor(snapshot: snapshot)
            var lines = HerdrCoreLineBuffer()
            let decoder = JSONDecoder()
            do {
                while let bytes = try await source.read() {
                    for line in try lines.append(bytes) {
                        guard let event = try cursor.decode(line: line, using: decoder) else { continue }
                        if case .dropped = continuation.yield(event) {
                            _ = continuation.yield(.dropped)
                        }
                    }
                }
                continuation.finish()
            } catch is CancellationError {
                continuation.finish()
            } catch {
                await source.close()
                continuation.finish(throwing: error)
            }
        }
        self.pump = pump
        continuation.onTermination = { _ in pump.cancel() }
    }

    /// Closes the events channel. The stream then finishes without error. Idempotent.
    package func end() async {
        pump.cancel()
        await source.close()
        await pump.value
    }
}
