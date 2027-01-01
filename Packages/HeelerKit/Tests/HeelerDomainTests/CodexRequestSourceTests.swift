import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerDomain

private actor SourceSocket: HostWebSocket {
    private var incoming: [String]
    private(set) var sent: [String] = []

    init(_ incoming: [String]) {
        self.incoming = incoming
    }

    func send(_ text: String) {
        sent.append(text)
    }

    func receive() throws -> String {
        guard !incoming.isEmpty else { throw CancellationError() }
        return incoming.removeFirst()
    }

    func close() {}
}

private actor Calls {
    private(set) var followed = 0
    private(set) var socketPaths = 0
    private(set) var attempts = 0
    private(set) var opened: [String] = []
    private(set) var sockets: [SourceSocket] = []

    func noteFollowed() { followed += 1 }
    func noteSocketPath() { socketPaths += 1 }
    func noteAttempt() -> Int {
        attempts += 1
        return attempts
    }

    func open(_ path: String, _ socket: SourceSocket) {
        opened.append(path)
        sockets.append(socket)
    }
}

@Suite("Codex requests read for a pane", .timeLimit(.minutes(1)))
struct CodexRequestSourceTests {
    private static let lines = [
        #"{"id":1,"result":{}}"#,
        #"{"id":2,"result":{"thread":{"id":"abc","status":{"type":"active","activeFlags":["waitingOnApproval"]}}}}"#,
        #"{"id":3,"result":{"thread":{"id":"abc"}}}"#,
        #"{"id":0,"method":"item/commandExecution/requestApproval","params":{"threadId":"abc","itemId":"call_1","command":"ls"}}"#,
    ]

    private static func reader(
        _ calls: Calls, nativeWindows: Bool = false,
        followed: ConversationReference? = ConversationReference(program: .codex, sessionID: "ABC"),
        blocked: Bool = false, lines: [String] = CodexRequestSourceTests.lines,
        path: String? = "/run/codex.sock", failing: Bool = false, failsOnce: Bool = false,
        retryAfter: Duration = .seconds(60)
    ) -> @Sendable () async throws -> [AgentRequest.Open] {
        CodexRequestSource.reader(
            CodexRequestSource.Hosting(
                isNativeWindows: { nativeWindows },
                followed: {
                    await calls.noteFollowed()
                    return followed
                },
                isBlocked: { blocked },
                socketPath: {
                    await calls.noteSocketPath()
                    return path
                },
                openSocket: { path in
                    let attempt = await calls.noteAttempt()
                    if failing || (failsOnce && attempt == 1) { throw TransportError.cancelled }
                    let socket = SourceSocket(lines)
                    await calls.open(path, socket)
                    return socket
                }),
            retryAfter: retryAfter)
    }

    @Test func itReadsTheConversationThePaneFollowsOverTheSharedServersSocket() async throws {
        let calls = Calls()

        let open = try await Self.reader(calls)()

        #expect(open.map(\.name) == ["abc#0"])
        #expect(await calls.opened == ["/run/codex.sock"])
        let sent = try #require(await calls.sockets.first?.sent.joined(separator: "\n"))
        #expect(sent.contains(#""threadId":"abc""#))
    }

    @Test func aBlockedPaneThatFollowsNothingAsksForTheOneThreadWaitingOnTheServer() async throws {
        let calls = Calls()
        let lines = [
            #"{"id":1,"result":{}}"#,
            #"{"id":2,"result":{"data":["abc"]}}"#,
            #"{"id":10,"result":{"thread":{"id":"abc","status":{"type":"active","activeFlags":["waitingOnApproval"]}}}}"#,
            #"{"id":3,"result":{"thread":{"id":"abc"}}}"#,
            #"{"id":0,"method":"item/commandExecution/requestApproval","params":{"threadId":"abc","itemId":"call_1","command":"ls"}}"#,
        ]

        let open = try await Self.reader(calls, followed: nil, blocked: true, lines: lines)()

        #expect(open.map(\.name) == ["abc#0"])
        let sent = try #require(await calls.sockets.first?.sent.joined(separator: "\n"))
        #expect(sent.contains("loaded"))
    }

    private static let oneWaiting = [
        #"{"id":1,"result":{}}"#,
        #"{"id":2,"result":{"data":["abc"],"nextCursor":null}}"#,
        #"{"id":10,"result":{"thread":{"id":"abc","status":{"type":"active","activeFlags":["waitingOnApproval"]}}}}"#,
        #"{"id":3,"result":{"thread":{"id":"abc"}}}"#,
        #"{"id":0,"method":"item/commandExecution/requestApproval","params":{"threadId":"abc","itemId":"call_1","command":"ls"}}"#,
    ]

    @Test func twoBlockedPanesThatFollowNothingBothTakeTheOneWaitingThreadsRequest() async throws {
        let first = Calls()
        let second = Calls()

        let a = try await Self.reader(first, followed: nil, blocked: true, lines: Self.oneWaiting)()
        let b = try await Self.reader(second, followed: nil, blocked: true, lines: Self.oneWaiting)()

        #expect(a.map(\.name) == ["abc#0"])
        #expect(b.map(\.name) == ["abc#0"])
    }

    @Test func aBlockedPaneThatFollowsNothingBacksOffWhenNoThreadWaits() async throws {
        let calls = Calls()
        let none = [#"{"id":1,"result":{}}"#, #"{"id":2,"result":{"data":["abc"],"nextCursor":null}}"#,
            #"{"id":10,"result":{"thread":{"id":"abc","status":{"type":"idle"}}}}"#]
        let read = Self.reader(calls, followed: nil, blocked: true, lines: none)

        #expect(try await read().isEmpty)
        await #expect(throws: TransportError.self) { _ = try await read() }

        #expect(await calls.attempts == 1)
    }

    @Test func aBlockedPaneThatFollowsNothingReadsAgainOnceTheBackOffEnds() async throws {
        let calls = Calls()
        let none = [#"{"id":1,"result":{}}"#, #"{"id":2,"result":{"data":[],"nextCursor":null}}"#]
        let read = Self.reader(calls, followed: nil, blocked: true, lines: none, retryAfter: .zero)

        #expect(try await read().isEmpty)
        #expect(try await read().isEmpty)

        #expect(await calls.attempts == 2)
    }

    @Test func aPaneThatFollowsACodexConversationDoesNotBackOffWhenItsThreadIsNotWaiting() async throws {
        let calls = Calls()
        let idle = [#"{"id":1,"result":{}}"#, #"{"id":2,"result":{"thread":{"id":"abc","status":{"type":"idle"}}}}"#]
        let read = Self.reader(calls, lines: idle)

        #expect(try await read().isEmpty)
        #expect(try await read().isEmpty)

        #expect(await calls.attempts == 2)
    }

    @Test func aPaneThatIsNotBlockedAndFollowsNothingAsksNothing() async throws {
        let calls = Calls()

        #expect(try await Self.reader(calls, followed: nil, blocked: false)().isEmpty)
        #expect(await calls.opened.isEmpty)
    }

    @Test func aCodexWithNoSharedServerOpensNoConnection() async throws {
        let calls = Calls()

        #expect(try await Self.reader(calls, path: nil)().isEmpty)
        #expect(await calls.opened.isEmpty)
    }

    @Test(arguments: [nil, ConversationReference(program: .claude, sessionID: "abc")])
    func aPaneFollowingNoCodexConversationAsksNothing(followed: ConversationReference?) async throws {
        let calls = Calls()

        #expect(try await Self.reader(calls, followed: followed)().isEmpty)
        #expect(await calls.socketPaths == 0)
        #expect(await calls.opened.isEmpty)
    }

    @Test func aWindowsHostAsksNothing() async throws {
        let calls = Calls()

        #expect(try await Self.reader(calls, nativeWindows: true)().isEmpty)
        #expect(await calls.followed == 0)
        #expect(await calls.opened.isEmpty)
    }

    @Test func theSocketPathIsLookedUpOnceForManyReads() async throws {
        let calls = Calls()
        let read = Self.reader(calls)

        _ = try await read()
        _ = try await read()

        #expect(await calls.socketPaths == 1)
        #expect(await calls.opened.count == 2)
    }

    @Test func aFailedReadBacksOffInsteadOfRetryingAtEveryInterval() async throws {
        let calls = Calls()
        let read = Self.reader(calls, failing: true)

        await #expect(throws: TransportError.self) { _ = try await read() }
        await #expect(throws: TransportError.self) { _ = try await read() }

        #expect(await calls.attempts == 1)
    }

    @Test func aReadCancelledByTheWatcherDoesNotBackOff() async {
        let calls = Calls()
        let read = Self.reader(calls, failing: true)
        let cancelled = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            return (try? await read()) != nil
        }
        _ = await cancelled.value

        _ = try? await read()

        #expect(await calls.attempts == 2)
    }

    @Test func aReadAfterTheBackOffEndsIsMadeAgain() async throws {
        let calls = Calls()
        let read = Self.reader(calls, failsOnce: true, retryAfter: .zero)

        await #expect(throws: TransportError.self) { _ = try await read() }
        let open = try await read()

        #expect(open.map(\.name) == ["abc#0"])
        #expect(await calls.attempts == 2)
    }
}
