import Foundation
import Synchronization

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerExtensionCore
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif
#if canImport(HeelerChatCoreTestSupport)
import HeelerChatCoreTestSupport
#endif

/// What a fake Rex server lists: sessions, their windows and layers, and the
/// blocks in them, answered in the shapes Rex 0.1.0-preview.14 (API revision
/// 12) was seen to use. Ids, labels, titles and paths are invented.
package final class FakeRexWorld: Sendable {
    package struct Block: Sendable {
        package var id: String
        package var label = "shell"
        package var creator = RexInventoryWire.terminalCreator
        package var flavor = "com.superlogical.terminal.shell"
        package var owner: String? = "client:00000000-0000-7000-8000-0000000000aa"
        package var title = ""
        package var program: String? = "zsh"
        package var directory: String? = "/home/dev"
        package var processID = 4242
        package var argv0: String?
        package var script: String?
        /// The root Program Status record `program_status` answers; nil for none.
        package var status: JSONValue?

        package init(_ id: String) {
            self.id = id
        }

        /// A terminal whose foreground is `program` started as `argv0`, as an
        /// agent typed into a shell is.
        package static func running(_ id: String, program: String, argv0: String? = nil) -> Block {
            var block = Block(id)
            block.program = program
            block.argv0 = argv0 ?? program
            return block
        }

        /// The root record a report of `state` from the foreground leaves, or
        /// from `owner` when another process made it, taken at `at`: Rex
        /// moves the time on every report, the same one made again too.
        /// `message` is what the program said it is doing.
        package func record(
            _ state: String, app: String? = nil, owner: (pid: Int, name: String)? = nil,
            at time: String = "2026-11-16T12:00:00+00:00", message: String? = nil
        ) -> JSONValue {
            var record: [String: JSONValue] = [
                "state": .string(state), "updated_at": .string(time),
                "owner": [
                    "pid": .number(Double(owner?.pid ?? processID)), "name": .string(owner?.name ?? program ?? ""),
                ],
            ]
            if let app {
                record["app"] = .string(app)
                record["effective_app"] = .string(app)
            }
            if let message { record["msg"] = .string(message) }
            return .object(record)
        }

        /// A block some other creator made, which is not a terminal.
        package static func notes(_ id: String) -> Block {
            var block = Block(id)
            block.label = "notes"
            block.creator = "com.example.notes"
            block.flavor = "com.example.notes.page"
            return block
        }
    }

    package indirect enum Layout: Sendable {
        case block(String)
        case split(Layout, Layout)
    }

    package struct Layer: Sendable {
        package var floating = false
        package var layout: Layout?
        package var blocks: [Block]

        package init(
            floating: Bool = false,
            layout: Layout? = nil,
            blocks: [Block]
        ) {
            self.floating = floating
            self.layout = layout
            self.blocks = blocks
        }
    }

    package struct Window: Sendable {
        package var id: String
        package var label: String
        package var layers: [Layer]

        package init(
            id: String,
            label: String,
            layers: [Layer]
        ) {
            self.id = id
            self.label = label
            self.layers = layers
        }
    }

    package struct Session: Sendable {
        package var id: String
        package var label: String
        package var revision = 1
        package var activeWindowID: String?
        package var windows: [Window]
        package var detached: [Block] = []

        package init(
            id: String,
            label: String,
            revision: Int = 1,
            activeWindowID: String? = nil,
            windows: [Window],
            detached: [Block] = []
        ) {
            self.id = id
            self.label = label
            self.revision = revision
            self.activeWindowID = activeWindowID
            self.windows = windows
            self.detached = detached
        }
    }

    private struct State {
        package var instanceID: String
        /// What `server.status` names as `host_id`; nil answers without one.
        package var hostID: String?
        package var sessions: [Session]
        /// Numbers the windows, blocks and sessions New Terminal makes.
        package var made = 0
        /// The sessions each control client attached with `session.attach`,
        /// by client id: Rex tracks attachment per control stream.
        package var attached: [String: Set<String>] = [:]
    }

    private let state: Mutex<State>
    /// What `server.version` names as the server's `platform`; nil answers
    /// without one.
    package let platform: String?

    package init(
        instanceID: String = "instance-0001", hostID: String? = nil, sessions: [Session] = [],
        platform: String? = "darwin_arm64"
    ) {
        state = Mutex(State(instanceID: instanceID, hostID: hostID, sessions: sessions))
        self.platform = platform
    }

    package var sessions: [Session] { state.withLock { $0.sessions } }

    package func update(_ change: (inout [Session]) -> Void) {
        state.withLock { change(&$0.sessions) }
    }

    /// Another server process on the same socket, seeing the same files, so
    /// with the same `host_id`. Its sessions stay unless `update` changes
    /// them, as a server that restored them keeps them.
    package func restart(as instanceID: String) {
        state.withLock {
            $0.instanceID = instanceID
            // A restarted server knows no client's attachments.
            $0.attached = [:]
        }
    }

    /// Answers every read the inventory makes as this world stands at the time,
    /// and what an open terminal asks of `client`'s blocks.
    package func install(on server: FakeRexServer, client: String? = FakeRexServer.Welcome().clientID) async {
        await server.answer("server.status") { [self] _ in
            let (instanceID, hostID) = state.withLock { ($0.instanceID, $0.hostID) }
            var status: [String: JSONValue] = ["instance_id": .string(instanceID), "session_count": 1]
            if let hostID { status["host_id"] = .string(hostID) }
            return .result(.object(status))
        }
        await server.answer("server.version") { [platform] _ in
            .result(.object(platform.map { ["platform": .string($0)] } ?? [:]))
        }
        await server.answer("session.attach_all") { [self] _ in .result(attachAll) }
        await server.answer("session.list") { [self] _ in .result(attachAll) }
        await server.answer("session.view") { [self] request in
            guard let session = session(request) else { return Self.sessionNotFound }
            return .result(Self.view(session))
        }
        await server.answer("session.list_blocks") { [self] request in
            guard let session = session(request) else { return Self.sessionNotFound }
            return .result(Self.listing(session))
        }
        await server.answer(RexInventoryWire.terminalMethod("title")) { [self] request in
            guard let block = block(request) else { return Self.blockNotFound }
            return .result(["title": .string(block.title)])
        }
        await server.answer(RexInventoryWire.terminalMethod("process")) { [self] request in
            guard let block = block(request) else { return Self.blockNotFound }
            return .result(Self.process(block))
        }
        await server.answer(RexInventoryWire.terminalMethod("program_status")) { [self] request in
            guard let block = block(request) else { return Self.blockNotFound }
            return .result(["records": .array(block.status.map { [$0] } ?? [])])
        }
        // What an open terminal asks: its session attached, and its size.
        await server.answer("session.attach") { [self] request in
            guard let session = session(request) else { return Self.sessionNotFound }
            state.withLock { _ = $0.attached[client ?? "", default: []].insert(session.id) }
            return .result(["session_id": .string(session.id)])
        }
        await server.answer(RexInventoryWire.terminalMethod("resize")) { [self] request in
            guard block(request) != nil else { return Self.blockNotFound }
            return .result(.object([:]))
        }
        // Taking a block makes `client` its owner; giving it back leaves it
        // with none, as when nobody else is in line. Neither pushes the owner
        // change, which a test pushes as the server would.
        await server.answer("session.own_block") { [self] request in
            claim(request) { _ in client }
        }
        // Rex 0.1.0-preview.23 refuses a give back from a client not
        // attached to the session.
        await server.answer("session.disown_block") { [self] request in
            let sessionID = request.payload?["session_id"]?.stringValue ?? ""
            guard state.withLock({ $0.attached[client ?? ""]?.contains(sessionID) == true }) else {
                return .error(
                    code: "conflict", message: "stream is not attached to session \(sessionID)", status: 409)
            }
            return claim(request) { owner in owner == client ? nil : owner }
        }
    }

    /// What New Terminal asks, as Rex 0.1.0-preview.23 answered it at API
    /// revision 12: a window, kept in the background, holding one new shell
    /// in `cwd` or the home directory, in a session or a new one. The new
    /// block is `client`'s, as the creator's is. Neither pushes the events
    /// that follow it, which a test pushes as the server would.
    package func installNewTerminal(on server: FakeRexServer, client: String? = FakeRexServer.Welcome().clientID) async {
        await server.answer(RexNewTerminal.newWindowMethod) { [self] request in
            guard let sessionID = request.payload?["session_id"]?.stringValue else { return Self.sessionNotFound }
            let cwd = request.payload?["layout"]?["block"]?["options"]?["cwd"]?.stringValue
            let made = state.withLock { state -> (window: Window, revision: Int)? in
                guard let index = state.sessions.firstIndex(where: { $0.id == sessionID }) else { return nil }
                let window = Self.newWindow(&state.made, cwd: cwd, owner: client)
                state.sessions[index].windows.append(window)
                state.sessions[index].revision += 1
                return (window, state.sessions[index].revision)
            }
            guard let made else { return Self.sessionNotFound }
            return .result(Self.madeWindow(made.window, revision: made.revision))
        }
        await server.answer(RexNewTerminal.newSessionMethod) { [self] request in
            guard case .array(let windows)? = request.payload?["initial_windows"], let first = windows.first else {
                return .error(code: "bad_request", message: "no window", status: 400)
            }
            let cwd = first["layout"]?["block"]?["options"]?["cwd"]?.stringValue
            let label = request.payload?["label"]?.stringValue ?? "quiet-meadow"
            let session = state.withLock { state -> Session in
                let window = Self.newWindow(&state.made, cwd: cwd, owner: client)
                state.made += 1
                let session = Session(
                    id: "session:made-\(state.made)", label: label, activeWindowID: window.id, windows: [window])
                state.sessions.append(session)
                return session
            }
            return .result([
                "session_id": .string(session.id),
                "initial_windows": .array([Self.madeWindow(session.windows[0], revision: 1)]),
            ])
        }
    }

    private static func newWindow(_ made: inout Int, cwd: String?, owner: String?) -> Window {
        made += 1
        var block = Block("block:made-\(made)")
        block.directory = cwd ?? "/home/dev"
        block.owner = owner
        let id = "window:made-\(made)"
        return Window(id: id, label: "Window \(made)", layers: [Layer(layout: .block(block.id), blocks: [block])])
    }

    private static func madeWindow(_ window: Window, revision: Int) -> JSONValue {
        .object([
            "window_id": .string(window.id),
            "block_ids": .array(window.layers.flatMap(\.blocks).map { .string($0.id) }),
            "revision": .number(Double(revision)),
        ])
    }

    /// Sets the owner of each block a take or give back names, and answers
    /// with each one's owner after it, as Rex does.
    private func claim(_ request: FakeRexServer.Request, owner next: (String?) -> String?) -> FakeRexServer.Answer {
        guard case .array(let ids)? = request.payload?["block_ids"], !ids.isEmpty,
            let sessionID = request.payload?["session_id"]?.stringValue
        else { return .error(code: "bad_request", message: "name the blocks", status: 400) }
        let named = ids.compactMap(\.stringValue)
        var answered: [JSONValue] = []
        let found = state.withLock { state -> Bool in
            guard let index = state.sessions.firstIndex(where: { $0.id == sessionID }) else { return false }
            var session = state.sessions[index]
            for id in named {
                guard Self.update(id, in: &session, { $0.owner = next($0.owner) }) else { return false }
            }
            state.sessions[index] = session
            for id in named {
                let owner = Self.blocks(of: session).first { $0.id == id }?.owner
                var entry: [String: JSONValue] = ["block_id": .string(id)]
                if let owner { entry["owner"] = .string(owner) }
                answered.append(.object(entry))
            }
            return true
        }
        guard found else { return .error(code: "bad_request", message: "no such block", status: 400) }
        return .result(["blocks": .array(answered)])
    }

    private static func blocks(of session: Session) -> [Block] {
        session.windows.flatMap { $0.layers.flatMap(\.blocks) } + session.detached
    }

    private static func update(_ id: String, in session: inout Session, _ change: (inout Block) -> Void) -> Bool {
        for window in session.windows.indices {
            for layer in session.windows[window].layers.indices {
                if let index = session.windows[window].layers[layer].blocks.firstIndex(where: { $0.id == id }) {
                    change(&session.windows[window].layers[layer].blocks[index])
                    return true
                }
            }
        }
        if let index = session.detached.firstIndex(where: { $0.id == id }) {
            change(&session.detached[index])
            return true
        }
        return false
    }

    /// The owner of `blockID` in `sessionID`, as the world stands.
    package func owner(of blockID: String, in sessionID: String = "session:studio") -> String? {
        sessions.first { $0.id == sessionID }.flatMap { Self.blocks(of: $0).first { $0.id == blockID }?.owner }
    }

    // MARK: Answers

    package var attachAll: JSONValue {
        .object([
            "sessions": .array(
                sessions.map { .object(["session_id": .string($0.id), "label": .string($0.label)]) })
        ])
    }

    package static func view(_ session: Session) -> JSONValue {
        var view: [String: JSONValue] = [
            "revision": .number(Double(session.revision)), "session_id": .string(session.id),
            "label": .string(session.label),
            "windows": .array(session.windows.map(window)),
        ]
        if let active = session.activeWindowID ?? session.windows.first?.id { view["active_window_id"] = .string(active) }
        return .object(view)
    }

    package static func listing(_ session: Session) -> JSONValue {
        var blocks: [JSONValue] = []
        for window in session.windows {
            for layer in window.layers {
                for block in layer.blocks {
                    blocks.append(facts(block, extra: ["placement": "placed", "window_id": .string(window.id)]))
                }
            }
        }
        for block in session.detached {
            blocks.append(facts(block, extra: ["placement": "detached"]))
        }
        return .object(["blocks": .array(blocks)])
    }

    package static func process(_ block: Block) -> JSONValue {
        guard let program = block.program else { return .object(["foreground": .null]) }
        var foreground: [String: JSONValue] = ["pid": .number(Double(block.processID)), "name": .string(program)]
        if let directory = block.directory { foreground["cwd"] = .string(directory) }
        if let argv0 = block.argv0 { foreground["argv0"] = .string(argv0) }
        if let script = block.script { foreground["script"] = .string(script) }
        return .object(["foreground": .object(foreground)])
    }

    private static func window(_ window: Window) -> JSONValue {
        .object([
            "window_id": .string(window.id), "label": .string(window.label),
            "layers": .array(
                window.layers.enumerated().map { index, layer in
                    var value: [String: JSONValue] = [
                        "layer_id": .string("layer:\(window.id)-\(index)"),
                        "kind": .string(layer.floating ? "floating" : "tiled"),
                        "blocks": .array(layer.blocks.map { facts($0) }),
                    ]
                    if let layout = layer.layout { value["layout"] = node(layout) }
                    return .object(value)
                }),
        ])
    }

    private static func node(_ layout: Layout) -> JSONValue {
        switch layout {
        case .block(let id):
            .object(["rect": [0, 0, 1, 1], "block_id": .string(id)])
        case .split(let before, let after):
            .object([
                "rect": [0, 0, 1, 1],
                "split": .object([
                    "split_id": "split:fake", "direction": "horizontal", "ratio": .number(0.5),
                    "before": node(before), "after": node(after),
                ]),
            ])
        }
    }

    private static func facts(_ block: Block, extra: [String: JSONValue] = [:]) -> JSONValue {
        var value: [String: JSONValue] = [
            "block_id": .string(block.id), "label": .string(block.label), "creator_name": .string(block.creator),
            "flavor": .string(block.flavor), "host_id": "host-0001",
        ]
        if let owner = block.owner { value["owner"] = .string(owner) }
        return .object(value.merging(extra) { _, new in new })
    }

    private static let sessionNotFound = FakeRexServer.Answer.error(
        code: "session_not_found", message: "no such session", status: 404)
    private static let blockNotFound = FakeRexServer.Answer.error(
        code: "not_found", message: "no such block", status: 404)

    private func session(_ request: FakeRexServer.Request) -> Session? {
        let id = request.payload?["session_id"]?.stringValue
        return sessions.first { $0.id == id }
    }

    private func block(_ request: FakeRexServer.Request) -> Block? {
        guard let session = session(request), let id = request.payload?["block_id"]?.stringValue else { return nil }
        let blocks = session.windows.flatMap { $0.layers.flatMap(\.blocks) } + session.detached
        return blocks.first { $0.id == id }
    }
}

extension FakeRexWorld {
    /// One session laid out as Rex lays out a busy one: a window split in two
    /// with a notes block beside them, a window with a floating layer over its
    /// one terminal, and a terminal detached from both.
    package static func studio(id: String = "session:studio", label: String = "studio") -> Session {
        var left = Block("block:left")
        left.label = "left"
        left.title = "make test"
        left.program = "make"
        left.directory = "/home/dev/app"
        let right = Block("block:right")
        let notes = Block.notes("block:notes")
        var solo = Block("block:solo")
        solo.program = "vim"
        solo.directory = "/home/dev/app/src"
        var float = Block("block:float")
        float.label = "scratch"
        var detached = Block("block:detached")
        detached.program = "tail"
        return Session(
            id: id, label: label, revision: 3, activeWindowID: "window:0000-0000-0000-00000000b0b0",
            windows: [
                Window(
                    id: "window:0000-0000-0000-00000000a0a0", label: "editor",
                    layers: [
                        Layer(
                            layout: .split(.block(left.id), .split(.block(notes.id), .block(right.id))),
                            blocks: [right, notes, left])
                    ]),
                Window(
                    // Rex's own label for a new window, its id's last eight digits: unnamed.
                    id: "window:0000-0000-0000-00000000b0b0", label: "Window 0000b0b0",
                    layers: [
                        Layer(layout: .block(solo.id), blocks: [solo]),
                        Layer(floating: true, layout: .block(float.id), blocks: [float]),
                    ]),
            ],
            detached: [detached])
    }
}
