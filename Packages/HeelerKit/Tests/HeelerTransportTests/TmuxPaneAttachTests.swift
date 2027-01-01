import Foundation
import Synchronization
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
@testable import HeelerTransport
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport

/// An Attach on a tmux Pane through the tmux transport (ADR 0045): a session
/// of Heeler's own with one control client, a first paint, the Pane's output
/// after it, and an end for each way the Pane or the connection can go.
@Suite("tmux pane attach", .timeLimit(.minutes(1)))
struct TmuxPaneAttachTests {
    private let request = TerminalAttachRequest(target: .terminal("%0"), surfaceHasHistory: true, cols: 80, rows: 4)

    private func host(height: Int = 4) async -> ScriptedTmuxHost {
        let tmux = ScriptedTmuxHost()
        await tmux.setPanes([
            .make(pane: 0, command: "claude", height: height),
            .make(pane: 1, paneIndex: 1, command: "zsh", height: height),
            .make(session: 1, sessionName: "other", window: 2, pane: 2, command: "zsh", height: height),
        ])
        return tmux
    }

    private func attach(
        _ pane: String = "%0", on tmux: ScriptedTmuxHost, startLimit: Duration = .seconds(5)
    ) async throws -> TerminalAttachSession {
        let transport = await tmux.transport(
            socketName: "default", storedPaths: ScriptedTmuxHost.paths(), attachStartLimit: startLimit)
        return try await transport.attachPane(pane, request: request)
    }

    private func waitUntil(
        _ what: String, _ condition: () async -> Bool,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for \(what)", sourceLocation: sourceLocation)
    }

    /// Reads output until `text` shows up in it.
    private func read(
        until text: String, from output: inout AsyncThrowingStream<Data, any Error>.Iterator
    ) async throws -> String {
        var read = ""
        while !read.contains(text), let bytes = try await output.next() {
            read += String(decoding: bytes, as: UTF8.self)
        }
        return read
    }

    /// Each command the Attaches' clients wrote, as the words tmux parses it into.
    private func commands(on tmux: ScriptedTmuxHost) async -> [[String]] {
        await tmux.controlCommands.flatMap(ScriptedTmuxHost.commandList(of:))
    }

    private static func endsASession(_ words: [String]) -> Bool {
        words.count == 3 && words[0] == "kill-session" && words[1] == "-t" && words[2].hasPrefix("$")
    }

    private func ending(of output: inout AsyncThrowingStream<Data, any Error>.Iterator) async -> (any Error)? {
        do {
            while try await output.next() != nil {}
            return nil
        } catch {
            return error
        }
    }

    // MARK: Starting

    @Test func anAttachStartsItsOwnSessionOnThePane() async throws {
        let tmux = await host()
        let session = try await attach(on: tmux)
        defer { Task { await session.end() } }
        let script = try #require(await tmux.controlScripts.first)
        #expect(script.contains("a='%0'"))
        #expect(await tmux.openControlClients == 1)
        let first = try #require(await commands(on: tmux).first)
        #expect(first.prefix(3) == ["list-panes", "-s", "-t"])
        #expect(first.dropFirst(3).first?.hasPrefix("=heeler-attach-") == true)
    }

    @Test func aPreExistingSessionWithTheAttachNameSurvivesUntouched() async throws {
        let tmux = await host()
        let collision = "\(TmuxAttachScript.sessionPrefix)0a1b2c3d"
        await tmux.setPanes([
            .make(pane: 0, command: "claude", height: 4),
            .make(session: 2, sessionName: collision, window: 3, pane: 3, command: "zsh", height: 4),
        ])
        let transport = await tmux.transport(
            socketName: "default", storedPaths: ScriptedTmuxHost.paths(),
            nextAttachSession: { collision })
        await #expect(throws: (any Error).self) {
            try await transport.attachPane("%0", request: request)
        }
        #expect(await tmux.openControlClients == 0)
        #expect(await commands(on: tmux).isEmpty)
        let listed = try await transport.inventory()
        var iterator = listed.makeAsyncIterator()
        var firstRead: TmuxInventory?
        if case .inventory(let read) = try await iterator.next() { firstRead = read }
        let first = try #require(firstRead)
        #expect(first.panes.contains { $0.sessionName == collision && $0.paneID == "%3" && !$0.isInHeelerSession })
    }

    /// What was typed is written, then `kill-session` for this Attach's own
    /// session, and the output ends without the Pane-gone failure `%exit`
    /// would otherwise be.
    @Test func closingDetachesAfterQueuedInputAndTheOutputEndsCleanly() async throws {
        let tmux = await host()
        let session = try await attach(on: tmux)
        var output = session.output.makeAsyncIterator()
        _ = try await output.next()
        session.send(Data("ab".utf8))
        try await waitUntil("the text") { await commands(on: tmux).contains(Self.text("ab")) }
        await session.end()
        let written = await commands(on: tmux)
        let textAt = try #require(written.firstIndex(of: Self.text("ab")))
        let killAt = try #require(
            written.lastIndex { words in
                words.count == 3 && words[0] == "kill-session" && words[1] == "-t"
                    && words[2].hasPrefix("=\(TmuxAttachScript.sessionPrefix)")
            })
        #expect(textAt < killAt)
        #expect(await tmux.openControlClients == 0)
        #expect(await ending(of: &output) == nil)
    }

    @Test func theFirstPaintComesFirstThenThePanesOutput() async throws {
        let tmux = await host()
        await tmux.setScreen(["$ claude", "> hello", "", ""], of: "%0")
        let session = try await attach(on: tmux)
        defer { Task { await session.end() } }
        var output = session.output.makeAsyncIterator()
        let painted = try await read(until: "> hello", from: &output)
        #expect(painted.hasPrefix(TmuxPanePaint.reset))
        await tmux.paneOutput("other pane\r\n", in: "%1")
        await tmux.paneOutput("thinking\r\n", in: "%0")
        let live = try await read(until: "thinking", from: &output)
        #expect(live == "thinking\r\n")
    }

    /// A Pane gone before its session linked it ends the Terminal, and the
    /// session that started around its placeholder is ended.
    @Test func aPaneThatIsGoneEndsTheAttachAndItsSession() async throws {
        let tmux = await host()
        await #expect(throws: TransportError.tmuxPaneGone) { try await attach("%7", on: tmux) }
        #expect(await commands(on: tmux).contains(where: Self.endsASession))
        try await waitUntil("the client to go") { await tmux.openControlClients == 0 }
    }

    /// The Terminal joined one server; another took the socket since, with a
    /// pane of the same id.
    @Test func anAttachOnAnotherServerEndsItsSession() async throws {
        let tmux = await host()
        let transport = await tmux.transport(socketName: "default", storedPaths: ScriptedTmuxHost.paths())
        var request = request
        request.coreID = "tmux-4242-1"
        await #expect(throws: TransportError.tmuxServerGone) { try await transport.attachPane("%0", request: request) }
        #expect(await commands(on: tmux).contains(where: Self.endsASession))
        try await waitUntil("the client to go") { await tmux.openControlClients == 0 }

        request.coreID = ScriptedTmuxHost.instance.id
        let session = try await transport.attachPane("%0", request: request)
        await session.end()
    }

    @Test func aStartThatNeverAnswersTimesOutAndClosesItsExec() async throws {
        let tmux = await host()
        await tmux.silenceNextControlClient()
        await #expect(throws: TransportError.timedOut) {
            try await attach(on: tmux, startLimit: .milliseconds(100))
        }
    }

    // MARK: While attached

    @Test func aPausedPaneIsPaintedAgain() async throws {
        let tmux = await host()
        await tmux.setScreen(["first", "", "", ""], of: "%0")
        let session = try await attach(on: tmux)
        defer { Task { await session.end() } }
        var output = session.output.makeAsyncIterator()
        _ = try await read(until: "first", from: &output)
        await tmux.setScreen(["after the pause", "", "", ""], of: "%0")
        await tmux.pause("%0")
        let repainted = try await read(until: "after the pause", from: &output)
        #expect(repainted.hasPrefix(TmuxPanePaint.reset))
        #expect(await commands(on: tmux).contains(["refresh-client", "-A", "%0:continue"]))
    }

    // MARK: Ending

    /// Heeler's session would keep the window, and its program, alive.
    @Test func aWindowOnlyHeelerHoldsIsClosedAndTheAttachEnds() async throws {
        let tmux = await host()
        let session = try await attach(on: tmux)
        var output = session.output.makeAsyncIterator()
        _ = try await output.next()
        await tmux.endUserSessions(holding: "%0")
        let error = await ending(of: &output)
        #expect(error as? TransportError == .tmuxPaneGone)
        #expect(await commands(on: tmux).contains(["kill-window", "-t", "@0"]))
    }

    @Test func aServerThatStopsEndsTheAttach() async throws {
        let tmux = await host()
        let session = try await attach(on: tmux)
        var output = session.output.makeAsyncIterator()
        _ = try await output.next()
        await tmux.stopServer()
        #expect(await ending(of: &output) as? TransportError == .tmuxPaneGone)
    }

    @Test func aLostConnectionEndsTheAttachWithTheLoss() async throws {
        let tmux = await host()
        let transport = await tmux.transport(socketName: "default", storedPaths: ScriptedTmuxHost.paths())
        let session = try await transport.attachPane("%0", request: request)
        var output = session.output.makeAsyncIterator()
        _ = try await output.next()
        try await transport.close()
        guard case .sshUnreachable = await ending(of: &output) as? TransportError else {
            Issue.record("The attach did not end with the loss")
            return
        }
    }

    // MARK: Input

    /// What the Attach's client wrote for input, as tmux parses it: keys,
    /// text, buffers, pastes, and the reads of `#{pane_key_mode}`.
    private func input(on tmux: ScriptedTmuxHost) async -> [[String]] {
        await commands(on: tmux).filter { words in
            ["send-keys", "set-buffer", "paste-buffer", "delete-buffer"].contains(words.first ?? "")
                || words.contains(TmuxKey.paneKeyModeFormat)
        }
    }

    private static let keyModeRead = ["display-message", "-p", "-t", "%0", TmuxKey.paneKeyModeFormat]

    private static func text(_ text: String) -> [String] { ["send-keys", "-l", "-t", "%0", "--", text] }

    private static func key(_ name: String) -> [String] { ["send-keys", "-t", "%0", name] }

    /// Text goes as text and each key by its tmux name, in the order typed,
    /// through the Attach's own client.
    @Test func textAndKeysGoThroughTheClientInOrder() async throws {
        let tmux = await host()
        let session = try await attach(on: tmux)
        defer { Task { await session.end() } }
        session.send(Data(#"echo "hi" $HOME ~ #{x};"#.utf8) + Data([0x0D]))
        session.send(Data("\u{1B}[A\u{03}\u{1B}[Z".utf8))
        let expected = [
            Self.text(#"echo "hi" $HOME ~ #{x};"#), Self.key("Enter"), Self.key("Up"), Self.key("C-c"), Self.key("BTab"),
        ]
        try await waitUntil("the input") { await input(on: tmux).count >= expected.count }
        #expect(await input(on: tmux) == expected)
    }

    /// A key with no legacy encoding goes only while the Pane's program reads
    /// keys in an extended mode, never before tmux 3.5 (an empty read), and
    /// what was typed after it follows it.
    @Test(arguments: [("VT10x", false), ("", false), ("Ext 1", true), ("Ext 2", true)])
    func aKeyWithNoLegacyEncodingGoesOnlyInAnExtendedMode(mode: String, sent: Bool) async throws {
        let tmux = await host()
        await tmux.setKeyMode(mode, of: "%0")
        let session = try await attach(on: tmux)
        defer { Task { await session.end() } }
        session.send(Data("\u{1B}[27;2;13~".utf8))
        session.send(Data("x".utf8))
        let expected = [Self.keyModeRead] + (sent ? [Self.key("S-Enter")] : []) + [Self.text("x")]
        try await waitUntil("the input") { await input(on: tmux).count >= expected.count }
        #expect(await input(on: tmux) == expected)
    }

    /// Every measured key reaches tmux by the name the shared vector holds,
    /// and none as bytes with `send-keys -H`.
    @Test func everyMeasuredKeyGoesByItsName() async throws {
        let vector = try TmuxInputVectorFile.load()
        let tmux = await host()
        await tmux.setKeyMode("Ext 2", of: "%0")
        let session = try await attach(on: tmux)
        defer { Task { await session.end() } }
        for key in vector.keys { session.send(TmuxInputVectorFile.bytes(key.desktop)) }
        let expected = vector.keys.map { key in key.text.map(Self.text) ?? Self.key(key.key ?? "") }
        let sent = { await self.input(on: tmux).filter { $0 != Self.keyModeRead } }
        try await waitUntil("every key") { await sent().count >= expected.count }
        #expect(await sent() == expected)
        #expect(await !commands(on: tmux).contains { $0.first == "send-keys" && $0.contains("-H") })
    }

    private static let pasted = Data("\u{1B}[200~line one\nline \"two\"\u{1B}[201~\r".utf8)

    private static func pasteCommands(_ name: String) -> [[String]] {
        [
            ["set-buffer", "-b", name, "--", "line one\nline \"two\""],
            ["paste-buffer", "-p", "-r", "-d", "-b", name, "-t", "%0"],
            Self.key("Enter"),
        ]
    }

    /// The view can write a paste's start marker, its text and its end marker
    /// apart: it is still one paste, whose line feeds stay line feeds. Cut
    /// inside the start marker after `ESC [ 2`, in the text, and inside the
    /// end marker; cuts after `ESC` and `ESC [` are `TmuxInputStreamTests`'.
    @Test(arguments: [[3], [4], [5], [6], [14], [20], [26], [27], [29], [3, 14, 27], [6, 26, 30]])
    func aPasteCutAcrossWritesIsOnePaste(cuts: [Int]) async throws {
        let tmux = await host()
        let session = try await attach(on: tmux)
        defer { Task { await session.end() } }
        let name = try #require(await tmux.attachSessions.first)
        var start = 0
        for cut in cuts + [Self.pasted.count] {
            session.send(Data(Self.pasted.prefix(cut).dropFirst(start)))
            start = cut
        }
        let expected = Self.pasteCommands(name)
        try await waitUntil("the paste") { await input(on: tmux).count >= expected.count }
        #expect(await input(on: tmux) == expected)
    }

    /// A paste that failed leaves its buffer, which Heeler deletes by its
    /// name; the user's own buffers stay.
    @Test func aBufferAFailedPasteLeftIsDeleted() async throws {
        let tmux = await host()
        await tmux.setBuffer("the user's", named: "buffer0")
        await tmux.failNextPaste()
        let session = try await attach(on: tmux)
        defer { Task { await session.end() } }
        let name = try #require(await tmux.attachSessions.first)
        session.send(Data("\u{1B}[200~text\u{1B}[201~".utf8))
        let expected = [
            ["set-buffer", "-b", name, "--", "text"],
            ["paste-buffer", "-p", "-r", "-d", "-b", name, "-t", "%0"],
            ["delete-buffer", "-b", name],
        ]
        try await waitUntil("the buffer to go") { await input(on: tmux).count >= expected.count }
        #expect(await input(on: tmux) == expected)
        #expect(await tmux.buffers == ["buffer0": "the user's"])
    }

    private static let leavesMode = [
        "if-shell", "-F", "-t", "%0", "#{pane_in_mode}", #"copy-mode -q -t "%0""#, #"display-message -p """#,
    ]

    private static let sleep: TmuxAttachSend.Sleep = { try await Task.sleep(for: $0) }

    private func inputLines(on tmux: ScriptedTmuxHost) async -> [[[String]]] {
        await tmux.controlCommands.map(ScriptedTmuxHost.commandList(of:)).filter { list in
            list.contains { words in
                ["send-keys", "set-buffer", "paste-buffer"].contains(words.first ?? "") || words == Self.keyModeRead
                    || words == Self.leavesMode
            }
        }
    }

    @Test func typingIntoAPaneInAModeLeavesTheModeFirst() async throws {
        let tmux = await host()
        await tmux.setKeyMode("Ext 1", of: "%0")
        let session = try await attach(on: tmux)
        defer { Task { await session.end() } }
        let name = try #require(await tmux.attachSessions.first)
        let send = try #require(session.tmuxSend)
        for typed in ["x", "\u{1B}[27;2;13~", "\u{1B}[200~a\nb\u{1B}[201~"] {
            await tmux.enterMode(of: "%0")
            session.send(Data(typed.utf8))
            #expect(await send.settle(Self.sleep) == .left)
            #expect(await !tmux.isInMode("%0"))
        }
        await tmux.enterMode(of: "%0")
        session.send(Data("\u{1B}[I".utf8))
        #expect(await send.settle(Self.sleep) == .left)
        #expect(await tmux.isInMode("%0"))
        #expect(await tmux.inputInMode.isEmpty)
        #expect(
            await inputLines(on: tmux) == [
                [Self.leavesMode], [Self.text("x")],
                [Self.leavesMode], [Self.keyModeRead],
                [Self.leavesMode], [Self.key("S-Enter")],
                [Self.leavesMode],
                [["set-buffer", "-b", name, "--", "a\nb"], ["paste-buffer", "-p", "-r", "-d", "-b", name, "-t", "%0"]],
            ])
    }

    @Test func checkedSendLeavesAModeFirstAndItsSettleDoesNot() async throws {
        let tmux = await host()
        await tmux.setKeyMode("Ext 1", of: "%0")
        await tmux.setBracketedPaste(true, of: "%0")
        await tmux.enterMode(of: "%0")
        let session = try await attach(on: tmux)
        defer { Task { await session.end() } }
        var output = session.output.makeAsyncIterator()
        _ = try await output.next()
        let send = try #require(session.tmuxSend)
        #expect(await send.bracketedPaste() == .unreportedAndNotTurnedOff)
        #expect(await send.settle(Self.sleep) == .left)
        #expect(await tmux.isInMode("%0"))

        #expect(await send.canSendKey(TmuxKey(name: "S-Enter", isExtended: true), Self.sleep) == true)
        #expect(await !tmux.isInMode("%0"))
        await tmux.enterMode(of: "%0")
        #expect(await send.paste("line 1\nline 2", Self.sleep) == .left)
        #expect(await !tmux.isInMode("%0"))
        await tmux.enterMode(of: "%0")
        #expect(await send.sendText("1", Self.sleep) == .left)
        #expect(await !tmux.isInMode("%0"))
        await tmux.enterMode(of: "%0")
        #expect(await send.sendKey("Enter", Self.sleep) == .left)
        #expect(await !tmux.isInMode("%0"))
        await tmux.enterMode(of: "%0")
        #expect(await send.sendHexByte(0x03, Self.sleep) == .left)
        #expect(await !tmux.isInMode("%0"))
        #expect(await tmux.inputInMode.isEmpty)
        #expect(await tmux.buffers.isEmpty)

        await tmux.failNextSendKeys()
        #expect(await send.sendKey("Enter", Self.sleep) == .notLeft)
        #expect(await send.sendText("after", Self.sleep) == .left)
    }

    @Test func scrollingAPaneInAModeLeavesTheModeAlone() async throws {
        let tmux = await host()
        let session = try await attach(on: tmux)
        defer { Task { await session.end() } }
        await tmux.enterMode(of: "%0")
        let up = [
            "if-shell", "-F", "-t", "%0", "#{pane_in_mode}", #"display-message -p """#, #"send-keys -t "%0" Up"#,
        ]

        session.scroll(Data("\u{1B}[A".utf8), rows: 2)

        try await waitUntil("the scroll") { await commands(on: tmux).filter { $0 == up }.count == 2 }
        #expect(await tmux.isInMode("%0"))
        #expect(await tmux.inputInMode.isEmpty)
        #expect(await input(on: tmux).isEmpty)
    }

    /// Once the Attach ended, input is refused rather than kept.
    @Test func inputAfterTheEndIsRefused() async throws {
        let tmux = await host()
        let session = try await attach(on: tmux)
        var output = session.output.makeAsyncIterator()
        _ = try await output.next()
        await tmux.endUserSessions(holding: "%0")
        _ = await ending(of: &output)
        await #expect(throws: (any Error).self) {
            try await session.sendAcknowledged(Data("ls".utf8))
        }
        await session.end()
    }

    // MARK: Sizing

    @Test func aViewedAttachScalesAndCorrectsItsWindowsSizeWithoutZooming() async throws {
        let tmux = ScriptedTmuxHost()
        await tmux.setPanes([
            .make(pane: 0, command: "claude", width: 53, height: 24),
            .make(pane: 1, paneIndex: 1, command: "zsh", width: 53, height: 24),
            .make(pane: 2, paneIndex: 2, command: "zsh", width: 52, height: 24),
            .make(session: 1, sessionName: "other", window: 2, pane: 3, command: "zsh", width: 132, height: 40),
        ])
        await tmux.setWindow("@0", width: 160, height: 24, layout: ScriptedTmuxHost.horizontalSplit(["%0", "%1", "%2"]))
        await tmux.setWindow("@2", width: 132, height: 40)
        let transport = await tmux.transport(socketName: "default", storedPaths: ScriptedTmuxHost.paths())
        let session = try await transport.attachPane(
            "%0", request: TerminalAttachRequest(target: .terminal("%0"), surfaceHasHistory: true, cols: 40, rows: 10))
        defer { Task { await session.end() } }

        let size = try #require(await tmux.paneSize("%0"))
        #expect(size.width <= 40 && size.height <= 10)
        #expect(size == (40, 10))
        #expect(await tmux.windowSize("@2") == (132, 40))
        let sent = await commands(on: tmux)
        #expect(sent.contains { $0.prefix(2) == ["refresh-client", "-C"] && $0.last?.hasPrefix("@0:") == true })
        #expect(!sent.contains { $0.contains("resize-pane") || $0.contains("-Z") })
    }

    @Test func aDesktopClientIsToldToIgnoreItsSizeSoTheWindowFollowsTheDevice() async throws {
        let tmux = await host(height: 6)
        await tmux.setWindow("@0", width: 50, height: 6)
        await tmux.setDesktopClients([.init(windowID: "@0", width: 50, height: 7, status: "on")])
        await tmux.setScreen(["sized", "", "", "", "", "", "", "", "", "", "", ""], of: "%0")
        let transport = await tmux.transport(socketName: "default", storedPaths: ScriptedTmuxHost.paths())
        let session = try await transport.attachPane(
            "%0", request: TerminalAttachRequest(target: .terminal("%0"), surfaceHasHistory: true, cols: 80, rows: 12))

        var output = session.output.makeAsyncIterator()
        _ = try await read(until: "sized", from: &output)
        #expect(await commands(on: tmux).contains(["refresh-client", "-t", "/dev/ttys001", "-f", "ignore-size"]))
        #expect(await tmux.windowSize("@0") == (80, 12))
        #expect(await commands(on: tmux).contains(["refresh-client", "-C", "@0:80x12"]))

        await session.end()
        try await waitUntil("desktop client counts again after the Terminal closes") {
            await commands(on: tmux).contains(["refresh-client", "-t", "/dev/ttys001", "-f", "!ignore-size"])
        }
    }

    @Test func clientsThatDoNotQualifyLeaveTheWindowUncapped() async throws {
        // Control clients, ignore-size clients, and clients on another window do not cap @0;
        // with no qualifying client on @0, there is no ceiling.
        let tmux = await host(height: 12)
        await tmux.setWindow("@0", width: 60, height: 10)
        await tmux.setDesktopClients([
            .init(name: "/dev/ttys010", windowID: "@0", width: 30, height: 6, ignoringSize: true),
            .init(name: "/dev/ttys011", windowID: "@0", width: 30, height: 6, controlMode: true),
            .init(name: "/dev/ttys012", sessionID: "$2", windowID: "@2", width: 30, height: 6),
        ])
        let transport = await tmux.transport(socketName: "default", storedPaths: ScriptedTmuxHost.paths())
        let session = try await transport.attachPane(
            "%0", request: TerminalAttachRequest(target: .terminal("%0"), surfaceHasHistory: true, cols: 80, rows: 12))
        defer { Task { await session.end() } }
        #expect(await tmux.windowSize("@0") == (80, 12))
        #expect(await commands(on: tmux).contains(["refresh-client", "-C", "@0:80x12"]))
    }

    @Test func aDesktopClientThatAttachesLaterIsToldToIgnoreItsSizeToo() async throws {
        let tmux = await host(height: 20)
        await tmux.setWindow("@0", width: 80, height: 20)
        let transport = await tmux.transport(socketName: "default", storedPaths: ScriptedTmuxHost.paths())
        let session = try await transport.attachPane(
            "%0", request: TerminalAttachRequest(target: .terminal("%0"), surfaceHasHistory: true, cols: 80, rows: 20))
        defer { Task { await session.end() } }
        #expect(await tmux.windowSize("@0") == (80, 20))

        await tmux.attachDesktopClient(
            .init(name: "/dev/ttys020", sessionID: "$0", windowID: "@0", width: 44, height: 9, status: "on"))
        try await waitUntil("later client ignored") {
            await commands(on: tmux).contains(["refresh-client", "-t", "/dev/ttys020", "-f", "ignore-size"])
        }
        #expect(await tmux.windowSize("@0") == (80, 20))

        await tmux.attachDesktopClient(
            .init(name: "/dev/ttys021", sessionID: "$1", windowID: "@2", width: 36, height: 10, status: "2"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(
            await !commands(on: tmux).contains(["refresh-client", "-t", "/dev/ttys021", "-f", "ignore-size"]))
    }

    @Test func aDesktopClientThatReattachesWithTheSameTTYIsIgnoredAgain() async throws {
        let tmux = await host(height: 20)
        await tmux.setWindow("@0", width: 50, height: 20)
        await tmux.setDesktopClients([
            .init(name: "/dev/ttys020", sessionID: "$0", windowID: "@0", width: 50, height: 21, status: "on")
        ])
        let transport = await tmux.transport(socketName: "default", storedPaths: ScriptedTmuxHost.paths())
        let session = try await transport.attachPane(
            "%0", request: TerminalAttachRequest(target: .terminal("%0"), surfaceHasHistory: true, cols: 80, rows: 20))
        defer { Task { await session.end() } }

        let ignoreCommand = ["refresh-client", "-t", "/dev/ttys020", "-f", "ignore-size"]
        #expect(await commands(on: tmux).filter { $0 == ignoreCommand }.count == 1)
        #expect(await tmux.windowSize("@0") == (80, 20))

        await tmux.detachDesktopClient(named: "/dev/ttys020")
        try await waitUntil("option unset after desktop detaches") {
            await commands(on: tmux).contains { $0.prefix(2) == ["set-option", "-gu"] }
        }

        await tmux.attachDesktopClient(
            .init(name: "/dev/ttys020", sessionID: "$0", windowID: "@0", width: 50, height: 21, status: "on"))
        try await waitUntil("reattached same-tty client ignored again") {
            await commands(on: tmux).filter { $0 == ignoreCommand }.count == 2
        }
        #expect(await tmux.windowSize("@0") == (80, 20))

        await tmux.attachDesktopClient(
            .init(name: "/dev/ttys020", sessionID: "$0", windowID: "@0", width: 50, height: 21, status: "on"))
        try await waitUntil("coalesced same-tty reattach ignored again") {
            await commands(on: tmux).filter { $0 == ignoreCommand }.count == 3
        }
        #expect(await tmux.windowSize("@0") == (80, 20))
    }

    @Test func aDesktopClientThatAlreadyIgnoredSizeIsNeverClearedWhenTheTerminalCloses() async throws {
        let tmux = await host(height: 20)
        await tmux.setWindow("@0", width: 50, height: 20)
        await tmux.setDesktopClients([
            .init(name: "/dev/ttys030", sessionID: "$0", windowID: "@0", width: 50, height: 21, status: "on"),
            .init(
                name: "/dev/ttys031", sessionID: "$0", windowID: "@0", width: 50, height: 21, status: "on",
                ignoringSize: true),
        ])
        let transport = await tmux.transport(socketName: "default", storedPaths: ScriptedTmuxHost.paths())
        let session = try await transport.attachPane(
            "%0", request: TerminalAttachRequest(target: .terminal("%0"), surfaceHasHistory: true, cols: 80, rows: 20))

        let ignoreManaged = ["refresh-client", "-t", "/dev/ttys030", "-f", "ignore-size"]
        let unignoreManaged = ["refresh-client", "-t", "/dev/ttys030", "-f", "!ignore-size"]
        let ignorePreExisting = ["refresh-client", "-t", "/dev/ttys031", "-f", "ignore-size"]
        let unignorePreExisting = ["refresh-client", "-t", "/dev/ttys031", "-f", "!ignore-size"]
        #expect(await commands(on: tmux).filter { $0 == ignoreManaged }.count == 1)
        #expect(await !commands(on: tmux).contains(ignorePreExisting))
        #expect(await tmux.windowSize("@0") == (80, 20))

        await session.end()
        try await waitUntil("managed desktop client regains size on close") {
            await commands(on: tmux).contains(unignoreManaged)
        }
        #expect(await !commands(on: tmux).contains(unignorePreExisting))
    }

    @Test func aQuickReturnAndLeaveClearsTheDesktopFlag() async throws {
        let tmux = await host(height: 20)
        await tmux.setWindow("@0", width: 50, height: 20)
        await tmux.setDesktopClients([
            .init(name: "/dev/ttys040", sessionID: "$0", windowID: "@0", width: 50, height: 21, status: "on")
        ])
        let transport = await tmux.transport(socketName: "default", storedPaths: ScriptedTmuxHost.paths())
        let session = try await transport.attachPane(
            "%0", request: TerminalAttachRequest(target: .terminal("%0"), surfaceHasHistory: true, cols: 80, rows: 20))
        defer { Task { await session.end() } }

        #expect(await tmux.desktopClientIgnoringSize(named: "/dev/ttys040") == true)

        session.setPresence(.hidden)
        try await waitUntil("hidden clears desktop ignore-size") {
            let phoneIgnored = await tmux.controlClientsIgnoringSize() == [true]
            let desktopUnignored = await tmux.desktopClientIgnoringSize(named: "/dev/ttys040") == false
            return phoneIgnored && desktopUnignored
        }

        let commandsBeforeReturn = await commands(on: tmux).count
        await tmux.holdControlReplies(true)
        defer { Task { await tmux.holdControlReplies(false) } }
        session.setPresence(.viewed(nil))
        try await waitUntil("clients and geometry reads held") {
            await tmux.heldControlReplyCount() >= 2
        }

        _ = await tmux.releaseNextHeldControlReply()
        try await waitUntil("desktop client marked before geometry reply returns") {
            await commands(on: tmux).dropFirst(commandsBeforeReturn).contains([
                "refresh-client", "-t", "/dev/ttys040", "-f", "ignore-size",
            ])
        }
        #expect(await tmux.desktopClientIgnoringSize(named: "/dev/ttys040") == true)

        session.setPresence(.hidden)
        await tmux.holdControlReplies(false)
        try await waitUntil("quick return and leave clears desktop ignore-size") {
            await tmux.desktopClientIgnoringSize(named: "/dev/ttys040") == false
        }
        #expect(await tmux.controlClientsIgnoringSize() == [true])
        #expect(await tmux.windowSize("@0") == (50, 20))
    }

    @Test func hidingWhileClientsReadIsInFlightLeavesDesktopClientUnignored() async throws {
        let tmux = await host(height: 20)
        await tmux.setWindow("@0", width: 50, height: 20)
        await tmux.setDesktopClients([
            .init(name: "/dev/ttys041", sessionID: "$0", windowID: "@0", width: 50, height: 21, status: "on")
        ])
        let transport = await tmux.transport(socketName: "default", storedPaths: ScriptedTmuxHost.paths())
        let session = try await transport.attachPane(
            "%0", request: TerminalAttachRequest(target: .terminal("%0"), surfaceHasHistory: true, cols: 80, rows: 20))
        defer { Task { await session.end() } }

        session.setPresence(.hidden)
        try await waitUntil("hidden clears desktop ignore-size") {
            let phoneIgnored = await tmux.controlClientsIgnoringSize() == [true]
            let desktopUnignored = await tmux.desktopClientIgnoringSize(named: "/dev/ttys041") == false
            return phoneIgnored && desktopUnignored
        }

        let commandsBeforeReturn = await commands(on: tmux).count
        await tmux.holdControlReplies(true)
        defer { Task { await tmux.holdControlReplies(false) } }
        session.setPresence(.viewed(nil))
        try await waitUntil("clients read in flight") {
            await tmux.heldControlReplyCount() >= 2
        }

        session.setPresence(.hidden)
        try await Task.sleep(for: .milliseconds(30))
        await tmux.holdControlReplies(false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await tmux.desktopClientIgnoringSize(named: "/dev/ttys041") == false)
        #expect(await !commands(on: tmux).dropFirst(commandsBeforeReturn).contains([
            "refresh-client", "-t", "/dev/ttys041", "-f", "ignore-size",
        ]))
    }

    @Test func closingWhileAnotherDesktopAttachesLeavesNoFlagBehind() async throws {
        let tmux = await host(height: 20)
        await tmux.setWindow("@0", width: 50, height: 20)
        await tmux.setDesktopClients([
            .init(name: "/dev/ttys050", sessionID: "$0", windowID: "@0", width: 50, height: 21, status: "on")
        ])
        let transport = await tmux.transport(socketName: "default", storedPaths: ScriptedTmuxHost.paths())
        let session = try await transport.attachPane(
            "%0", request: TerminalAttachRequest(target: .terminal("%0"), surfaceHasHistory: true, cols: 80, rows: 20))

        #expect(await tmux.desktopClientIgnoringSize(named: "/dev/ttys050") == true)

        let countBeforeAttach = await commands(on: tmux).count
        await tmux.holdControlReplies(true)
        defer { Task { await tmux.holdControlReplies(false) } }
        await tmux.attachDesktopClient(
            .init(name: "/dev/ttys051", sessionID: "$0", windowID: "@0", width: 50, height: 21, status: "on"))
        try await waitUntil("list-clients in flight after second desktop attaches") {
            let sentClients = await commands(on: tmux).dropFirst(countBeforeAttach).contains { $0.first == "list-clients" }
            let heldCount = await tmux.heldControlReplyCount()
            return sentClients && heldCount >= 1
        }

        let endTask = Task { await session.end() }
        try await waitUntil("close waiting on stopIgnoringOtherClients reply") {
            await commands(on: tmux).dropFirst(countBeforeAttach).contains([
                "refresh-client", "-t", "/dev/ttys050", "-f", "!ignore-size",
            ])
        }

        _ = await tmux.releaseNextHeldControlReply()
        try await Task.sleep(for: .milliseconds(30))
        await tmux.holdControlReplies(false)
        await endTask.value

        #expect(await tmux.desktopClientIgnoringSize(named: "/dev/ttys050") == false)
        #expect(await tmux.desktopClientIgnoringSize(named: "/dev/ttys051") == false)
        #expect(await !commands(on: tmux).contains(["refresh-client", "-t", "/dev/ttys051", "-f", "ignore-size"]))
    }

    @Test func recordsIgnoredClientsOptionBeforeSettingIgnoreSizeFlag() async throws {
        let tmux = await host(height: 20)
        await tmux.setWindow("@0", width: 50, height: 20)
        await tmux.setDesktopClients([
            .init(name: "/dev/ttys060", sessionID: "$0", windowID: "@0", width: 50, height: 21, status: "on")
        ])
        let transport = await tmux.transport(socketName: "default", storedPaths: ScriptedTmuxHost.paths())
        let session = try await transport.attachPane(
            "%0", request: TerminalAttachRequest(target: .terminal("%0"), surfaceHasHistory: true, cols: 80, rows: 20))
        defer { Task { await session.end() } }

        let initialCommands = await commands(on: tmux)
        let firstRecord = try #require(initialCommands.firstIndex {
            $0.count == 4 && $0[0] == "set-option" && $0[1] == "-g" && $0[2].hasPrefix("@heeler-ign-")
                && $0[3] == "/dev/ttys060"
        })
        let firstFlag = try #require(
            initialCommands.firstIndex(of: ["refresh-client", "-t", "/dev/ttys060", "-f", "ignore-size"]))
        #expect(firstRecord < firstFlag)

        await tmux.attachDesktopClient(
            .init(name: "/dev/ttys061", sessionID: "$0", windowID: "@0", width: 50, height: 21, status: "on"))
        try await waitUntil("second desktop client ignored") {
            await commands(on: tmux).contains(["refresh-client", "-t", "/dev/ttys061", "-f", "ignore-size"])
        }
        let afterSecond = await commands(on: tmux)
        let secondRecord = try #require(afterSecond.firstIndex {
            $0.count == 4 && $0[0] == "set-option" && $0[1] == "-g" && $0[2].hasPrefix("@heeler-ign-")
                && $0[3] == "/dev/ttys060 /dev/ttys061"
        })
        let secondFlag = try #require(
            afterSecond.firstIndex(of: ["refresh-client", "-t", "/dev/ttys061", "-f", "ignore-size"]))
        #expect(secondRecord < secondFlag)
    }

    @Test func hidingDuringPendingResizeStillClearsDesktopIgnoreSize() async throws {
        let tmux = await host(height: 20)
        await tmux.setWindow("@0", width: 50, height: 20)
        await tmux.setDesktopClients([
            .init(name: "/dev/ttys070", sessionID: "$0", windowID: "@0", width: 50, height: 21, status: "on")
        ])
        let transport = await tmux.transport(socketName: "default", storedPaths: ScriptedTmuxHost.paths())
        let session = try await transport.attachPane(
            "%0", request: TerminalAttachRequest(target: .terminal("%0"), surfaceHasHistory: true, cols: 80, rows: 20))
        defer { Task { await session.end() } }

        #expect(await tmux.desktopClientIgnoringSize(named: "/dev/ttys070") == true)
        session.resize(cols: 90, rows: 22)
        session.setPresence(.hidden)
        try await waitUntil("hidesAfterSizing clears desktop ignore-size") {
            let phoneIgnored = await tmux.controlClientsIgnoringSize() == [true]
            let desktopUnignored = await tmux.desktopClientIgnoringSize(named: "/dev/ttys070") == false
            return phoneIgnored && desktopUnignored
        }
        #expect(await tmux.windowSize("@0") == (50, 20))
    }

    @Test func resizesRideTheInputQueueInOrderAndKeepSplitSequencesTogether() async throws {
        let tmux = await host()
        let session = try await attach(on: tmux)
        defer { Task { await session.end() } }
        let name = try #require(await tmux.attachSessions.first)

        await tmux.holdControlReplies(true)
        defer { Task { await tmux.holdControlReplies(false) } }
        session.send(Data("before".utf8))
        session.send(Data("\u{1B}".utf8))
        session.resize(cols: 100, rows: 12)
        session.send(Data("after".utf8))
        session.send(Data("\u{1B}[200~hel".utf8))
        session.resize(cols: 90, rows: 10)
        session.send(Data("lo\u{1B}[201~".utf8))

        // Keystrokes and split paste arrive without waiting for sizing reads to finish.
        try await waitUntil("input sent before sizing finishes") {
            await commands(on: tmux).contains(["paste-buffer", "-p", "-r", "-d", "-b", name, "-t", "%0"])
        }
        let sentBeforeSizingFinished = await commands(on: tmux).filter {
            $0.first == "send-keys" || $0.first == "paste-buffer"
        }
        #expect(sentBeforeSizingFinished == [
            Self.text("before"),
            Self.key("Escape"),
            Self.text("after"),
            ["paste-buffer", "-p", "-r", "-d", "-b", name, "-t", "%0"],
        ])

        await tmux.holdControlReplies(false)
        try await waitUntil("coalesced resize to 90x10") { await tmux.windowSize("@0") == (90, 10) }
        let sizeRequests = await commands(on: tmux).filter {
            $0.first == "refresh-client" && $0.contains("-C")
        }
        #expect(sizeRequests == [
            ["refresh-client", "-C", "@0:80x4"],
            ["refresh-client", "-C", "@0:90x10"],
        ])

        // Also when an earlier resize's read is already in flight, queued resizes
        // coalesce to the last target and never block trailing keystrokes.
        let countBeforeBurst = await commands(on: tmux).count
        await tmux.holdControlReplies(true)
        session.resize(cols: 110, rows: 14)
        try await waitUntil("first resize read in flight") {
            await commands(on: tmux).dropFirst(countBeforeBurst).contains { $0.first == "list-clients" }
        }
        session.resize(cols: 120, rows: 16)
        session.resize(cols: 130, rows: 18)
        session.send(Data("next".utf8))
        try await waitUntil("trailing keystrokes sent while sizing read held") {
            await commands(on: tmux).dropFirst(countBeforeBurst).contains(Self.text("next"))
        }
        await tmux.holdControlReplies(false)
        try await waitUntil("settled on 130x18") { await tmux.windowSize("@0") == (130, 18) }
        let burstSizeRequests = await commands(on: tmux).dropFirst(countBeforeBurst).filter {
            $0.first == "refresh-client" && $0.contains("-C")
        }
        #expect(burstSizeRequests == [["refresh-client", "-C", "@0:130x18"]])
    }

    @Test func hidingAndShowingTurnsIgnoreSizeOnAndOff() async throws {
        let tmux = await host(height: 48)
        await tmux.setWindow("@0", width: 160, height: 48)
        await tmux.setDesktopClients([.init(windowID: "@0", width: 160, height: 49, status: "on")])
        let transport = await tmux.transport(socketName: "default", storedPaths: ScriptedTmuxHost.paths())
        let session = try await transport.attachPane(
            "%0", request: TerminalAttachRequest(target: .terminal("%0"), surfaceHasHistory: true, cols: 80, rows: 24))
        defer { Task { await session.end() } }

        #expect(await tmux.windowSize("@0") == (80, 24))
        #expect(await tmux.controlClientsIgnoringSize() == [false])

        session.setPresence(.hidden)
        try await waitUntil("ignore-size on") { await tmux.controlClientsIgnoringSize() == [true] }
        #expect(await tmux.windowSize("@0") == (160, 48))
        #expect(await commands(on: tmux).contains(["refresh-client", "-f", "ignore-size", "-C", "@0:80x24"]))

        let countWhileHidden = await commands(on: tmux).count
        await tmux.setDesktopClients([.init(windowID: "@0", width: 140, height: 41, status: "on")])
        try await waitUntil("check after desktop resize") { await commands(on: tmux).count >= countWhileHidden + 1 }
        #expect(await tmux.windowSize("@0") == (140, 40))
        // Only TmuxPaneFeed's link check runs while hidden; no sizing or repaint commands leave.
        let whileHidden = Array((await commands(on: tmux)).dropFirst(countWhileHidden))
        #expect(!whileHidden.contains { $0.first == "refresh-client" || $0.first == "capture-pane" })

        session.setPresence(.viewed(nil))
        try await waitUntil("ignore-size off") { await tmux.controlClientsIgnoringSize() == [false] }
        #expect(await tmux.windowSize("@0") == (80, 24))
        #expect(await commands(on: tmux).contains(["refresh-client", "-f", "!ignore-size", "-C", "@0:80x24"]))
    }

    @Test func anAttachOpenedHiddenOrObservingLeavesTheWindowsSizeAlone() async throws {
        let tmux = await host(height: 48)
        await tmux.setWindow("@0", width: 160, height: 48)
        await tmux.setDesktopClients([.init(windowID: "@0", width: 160, height: 49, status: "on")])
        let transport = await tmux.transport(socketName: "default", storedPaths: ScriptedTmuxHost.paths())

        let hidden = try await transport.attachPane(
            "%0",
            request: TerminalAttachRequest(
                target: .terminal("%0"), viewer: .resumed, isViewed: false, surfaceHasHistory: true, cols: 80, rows: 24))
        try await waitUntil("ignore-size on") { await tmux.controlClientsIgnoringSize() == [true] }
        #expect(await tmux.windowSize("@0") == (160, 48))
        #expect(await commands(on: tmux).contains(["refresh-client", "-f", "ignore-size"]))
        #expect(await !commands(on: tmux).contains { $0.first == "refresh-client" && $0.contains("-C") })
        await hidden.end()

        let observing = try await transport.attachPane(
            "%0",
            request: TerminalAttachRequest(
                target: .terminal("%0"), viewer: .observe, surfaceHasHistory: true, cols: 80, rows: 24))
        try await waitUntil("ignore-size on") { await tmux.controlClientsIgnoringSize() == [true] }
        observing.setPresence(.viewed(nil))
        var observingOutput = observing.output.makeAsyncIterator()
        _ = try await observingOutput.next()
        #expect(await tmux.controlClientsIgnoringSize() == [true])
        #expect(await tmux.windowSize("@0") == (160, 48))
        #expect(await !commands(on: tmux).contains { $0.first == "refresh-client" && $0.contains("-C") })
        await observing.end()
    }

    @Test func hidingWithNoDesktopClientKeepsTheWindowsSize() async throws {
        let tmux = await host(height: 30)
        await tmux.setWindow("@0", width: 120, height: 30)
        let transport = await tmux.transport(socketName: "default", storedPaths: ScriptedTmuxHost.paths())
        let session = try await transport.attachPane(
            "%0", request: TerminalAttachRequest(target: .terminal("%0"), surfaceHasHistory: true, cols: 80, rows: 24))
        defer { Task { await session.end() } }

        #expect(await tmux.windowSize("@0") == (80, 24))
        session.setPresence(.hidden)
        try await waitUntil("ignore-size on") { await tmux.controlClientsIgnoringSize() == [true] }
        #expect(await tmux.windowSize("@0") == (80, 24))
    }

    @Test func checkedSendSurfaceSharesTheNamedBufferOrdersAfterTypingAndReportsOutcomes() async throws {
        let tmux = await host()
        await tmux.setBracketedPaste(true, of: "%0")
        let session = try await attach(on: tmux)
        defer { Task { await session.end() } }
        var output = session.output.makeAsyncIterator()
        _ = try await output.next()

        let send = try #require(session.tmuxSend)
        #expect(await send.bracketedPaste() == .enabled)

        let sessionName = try #require(await tmux.attachSessions.first)
        session.send(Data("a".utf8))
        let pasted = await send.paste("line 1\nline 2", { try await Task.sleep(for: $0) })
        let submitted = await send.sendKey("Enter", { try await Task.sleep(for: $0) })
        #expect(pasted == .left)
        #expect(submitted == .left)
        #expect(await tmux.buffers.isEmpty)
        #expect(
            await input(on: tmux) == [
                Self.text("a"),
                ["set-buffer", "-b", sessionName, "--", "line 1\nline 2"],
                ["paste-buffer", "-p", "-r", "-d", "-b", sessionName, "-t", "%0"],
                Self.key("Enter"),
            ])

        await tmux.failNextPaste()
        let refusedPaste = await send.paste("gone", { try await Task.sleep(for: $0) })
        #expect(refusedPaste == .notLeft)
        try await waitUntil("the failed paste's buffer is deleted") { await tmux.buffers.isEmpty }

        await tmux.holdControlReplies(true)
        let unansweredPaste = await send.paste("held", { _ in })
        #expect(unansweredPaste == .unknown)
        try await waitUntil("delete-buffer queued after timeout") {
            await commands(on: tmux).contains(["delete-buffer", "-b", sessionName])
        }
        await tmux.holdControlReplies(false)
        try await waitUntil("held paste cleaned up") { await tmux.buffers.isEmpty }
    }

    @Test func olderTmuxAttachReportsUnreportedBracketedPasteUntilOutputTurnsItOff() async throws {
        let tmux = ScriptedTmuxHost(version: "tmux 3.3a")
        await tmux.setPanes([.make(pane: 0, command: "claude", height: 4)])
        let session = try await attach(on: tmux)
        defer { Task { await session.end() } }
        var output = session.output.makeAsyncIterator()
        _ = try await output.next()

        let send = try #require(session.tmuxSend)
        #expect(await send.bracketedPaste() == .unreportedAndNotTurnedOff)
        await tmux.paneOutput("\u{1B}[?2004lprompt", in: "%0")
        _ = try await read(until: "prompt", from: &output)
        #expect(await send.bracketedPaste() == .disabled)
    }

    @Test func aClientEndingMidPasteLeavesNoHeelerBufferAndReportsUnknownOnceStarted() async throws {
        let tmux = await host()
        await tmux.setBuffer("the user's", named: "buffer0")

        // 1. Typed paste (#690) whose control client breaks mid-paste leaves no Heeler buffer.
        let first = try await attach(on: tmux)
        var firstOutput = first.output.makeAsyncIterator()
        _ = try await firstOutput.next()
        await tmux.breakControlClientOnNextPasteWrite()
        first.send(Data("\u{1B}[200~sensitive typed paste\u{1B}[201~".utf8))
        _ = await ending(of: &firstOutput)
        #expect(await tmux.buffers == ["buffer0": "the user's"])
        await first.end()

        // 2. Checked Send paste (#691) whose control client breaks mid-paste leaves no Heeler buffer
        // and reports `.unknown` (since the paste already started), whereas a paste called after the
        // session's queue ended never starts and reports `.notLeft`.
        let second = try await attach(on: tmux)
        var secondOutput = second.output.makeAsyncIterator()
        _ = try await secondOutput.next()
        let secondSend = try #require(second.tmuxSend)
        await tmux.breakControlClientOnNextPasteWrite()
        let brokenMidPaste = await secondSend.paste("sensitive composer paste", { try await Task.sleep(for: $0) })
        #expect(brokenMidPaste == .unknown)
        #expect(await tmux.buffers == ["buffer0": "the user's"])
        await second.end()

        let neverStarted = await secondSend.paste("after end", { try await Task.sleep(for: $0) })
        #expect(neverStarted == .notLeft)
        #expect(await tmux.buffers == ["buffer0": "the user's"])

        // 3. If tmux exits (`%exit`) or the Attach ends while a paste is held in flight, the started
        // paste reports `.unknown` rather than `.notLeft`, and leaves no Heeler buffer.
        let third = try await attach(on: tmux)
        var thirdOutput = third.output.makeAsyncIterator()
        _ = try await thirdOutput.next()
        let thirdSend = try #require(third.tmuxSend)
        await tmux.holdControlReplies(true)
        let inFlight = Task { await thirdSend.paste("in flight before server exit", { try await Task.sleep(for: $0) }) }
        try await waitUntil("in-flight paste written") {
            await commands(on: tmux).contains { $0 == ["set-buffer", "-b", $0.dropFirst(2).first ?? "", "--", "in flight before server exit"] }
        }
        #expect(await tmux.buffers == ["buffer0": "the user's"])
        await tmux.stopServer()
        #expect(await inFlight.value == .unknown)
        await tmux.holdControlReplies(false)
        await third.end()
    }

    @Test func runOrderedReportsNotLeftBeforeStartingAndUnknownOnceStarted() async throws {
        // 1. Queue already finished before `runOrdered`: never starts -> `.notLeft`.
        let finishedQueue = TerminalAttachInputQueue()
        finishedQueue.finish()
        let ranOnFinished = Mutex(false)
        let afterFinish = await TmuxPaneAttach.runOrdered(on: finishedQueue) {
            ranOnFinished.withLock { $0 = true }
            return .left
        }
        #expect(afterFinish == .notLeft)
        #expect(!ranOnFinished.withLock { $0 })

        // 2. Queued behind a failing write: `pump` stops before reaching the action -> `.notLeft`.
        let failingQueue = TerminalAttachInputQueue()
        let allowWriteFailure = AsyncStream.makeStream(of: Void.self)
        let enteredWrite = Mutex(false)
        let failingPump = Task {
            try await failingQueue.pump(
                write: { _ in
                    enteredWrite.withLock { $0 = true }
                    for await _ in allowWriteFailure.stream { break }
                    throw TransportError.channelFailed(detail: "lost")
                },
                resize: { _, _ in })
        }
        failingQueue.send(Data("x".utf8))
        try await waitUntil("write in flight") { enteredWrite.withLock { $0 } }
        let ranBehindFailure = Mutex(false)
        let queuedBehindFailure = Task {
            await TmuxPaneAttach.runOrdered(on: failingQueue) {
                ranBehindFailure.withLock { $0 = true }
                return .left
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        allowWriteFailure.continuation.finish()
        _ = try? await failingPump.value
        #expect(await queuedBehindFailure.value == .notLeft)
        #expect(!ranBehindFailure.withLock { $0 })

        // 3. Operation started, then queue finishes and `pump` cancels while in flight
        // (`performAcknowledged` throws `sessionEnded` before a result is recorded) -> `.unknown`.
        let activeQueue = TerminalAttachInputQueue()
        let started = Mutex(false)
        let activePump = Task {
            try? await activeQueue.pump(write: { _ in }, resize: { _, _ in })
        }
        let inFlight = Task {
            await TmuxPaneAttach.runOrdered(on: activeQueue) {
                started.withLock { $0 = true }
                try await Task.sleep(for: .seconds(60))
                return .left
            }
        }
        try await waitUntil("operation started") { started.withLock { $0 } }
        activeQueue.finish()
        activePump.cancel()
        #expect(await inFlight.value == .unknown)
    }
}
