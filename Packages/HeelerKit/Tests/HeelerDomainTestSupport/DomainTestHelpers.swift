import Foundation
import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif
#if canImport(HeelerChatCoreTestSupport)
import HeelerChatCoreTestSupport
#endif
#if canImport(HeelerTransportTestSupport)
import HeelerTransportTestSupport
#endif
import Synchronization
import UserNotifications

extension HeelerCore.Host {
    package static func fixture(
        id: UUID = UUID(),
        name: String = "",
        address: String = "host.example",
        username: String = "dev",
        authMethod: AuthMethod = .deviceKey
    ) -> HeelerCore.Host {
        HeelerCore.Host(id: id, name: name, address: address, username: username, authMethod: authMethod)
    }
}

package final class ScriptedPushRegistrationClient: PushRegistrationClient {
    package struct Failure: Error {
        package init() {}
    }

    private let scriptedStatus = Mutex<UNAuthorizationStatus>(.notDetermined)
    private let scriptedGrant = Mutex<Result<Bool, any Error>>(.success(false))
    private let registerCalls = Mutex<Int>(0)

    package init() {}

    package var status: UNAuthorizationStatus {
        get { scriptedStatus.withLock { $0 } }
        set { scriptedStatus.withLock { $0 = newValue } }
    }

    package var grantResult: Result<Bool, any Error> {
        get { scriptedGrant.withLock { $0 } }
        set { scriptedGrant.withLock { $0 = newValue } }
    }

    package var registerCallCount: Int {
        registerCalls.withLock { $0 }
    }

    package func authorizationStatus() async -> UNAuthorizationStatus {
        status
    }

    package func requestAuthorization() async throws -> Bool {
        try grantResult.get()
    }

    package func registerForRemoteNotifications() {
        registerCalls.withLock { $0 += 1 }
    }
}

package enum ChangesStoreFixture {
    package static func read(_ recording: (stdout: Data, stderr: Data)) throws -> CheckoutChangesRead {
        try GitProbe.parseChanges(
            stdout: recording.stdout, stderr: recording.stderr,
            nonce: GitProbeRecordings.nonce)
    }
}

package actor ScriptedTransportProvider: NotificationTransportProvider {
    private var transports: [HeelerCore.Host.ID: any Transport]

    package init(transports: [HeelerCore.Host.ID: any Transport]) {
        self.transports = transports
    }

    package func setTransport(_ transport: (any Transport)?, for hostID: HeelerCore.Host.ID) {
        transports[hostID] = transport
    }

    package func withNotificationTransport<Value: Sendable>(
        for hostID: HeelerCore.Host.ID,
        _ operation: @escaping @Sendable (any Transport) async throws -> Value
    ) async throws -> Value {
        guard let transport = transports[hostID] else {
            throw TransportError.sshUnreachable(detail: "The Host is not connected.")
        }
        return try await operation(transport)
    }
}

package final class RexTerminalAttachRig: Sendable {
    package static let redraw = "\u{1B}[H\u{1B}[2Jprompt$ "
    package static let ownerClient = "client:00000000-0000-7000-8000-0000000000aa"
    package static let write = RexInventoryWire.terminalMethod("write")

    package let world: FakeRexWorld
    package let endpoint: FakeRexDataEndpoint
    package let reads = FakeRexTerminalReads(redraw: RexTerminalAttachRig.redraw, title: "lab")
    package let admission = SSHChannelAdmission()

    package init(streams: Int = 3, hostID: String? = nil) {
        world = FakeRexWorld(hostID: hostID, sessions: [FakeRexWorld.studio()])
        endpoint = FakeRexDataEndpoint(nonces: (0..<streams).map { 0x1111_2222_3333_4400 + UInt64($0) })
    }

    package func server() async -> FakeRexServer {
        let server = FakeRexServer()
        await world.install(on: server)
        await endpoint.tickets.install(on: server)
        await reads.install(on: server)
        return server
    }

    package func host(
        _ controls: [ScriptedRexHost.Channel], closingClosesChannels: Bool = false
    ) async -> ScriptedRexHost {
        let host = ScriptedRexHost(
            control: controls, admission: admission, closingClosesChannels: closingClosesChannels)
        await host.serveData(from: endpoint)
        return host
    }

    package func begin(
        stream index: Int = 0, columns: Int = 80, rows: Int = 24,
        owner: String = RexTerminalAttachRig.ownerClient
    ) async {
        await endpoint.waitForStreams(index + 1)
        let nonce = await endpoint.nonce(of: index)
        await endpoint.send(
            FakeRexStream.snapshot(byteCount: 300) + FakeRexStream.resize(
                columns: columns, rows: rows, nonce: nonce, owner: owner),
            on: index)
    }

    package var attachSlotsTaken: Int {
        get async { await admission.snapshot().attach }
    }
}

package enum QuestionFormFixtures {
    package static let codexQuestions = [
        FakeQuestionTUI.Question(header: "Color", text: "Pick a color", options: ["Red", "Green"]),
        FakeQuestionTUI.Question(header: "Size", text: "Pick a size", options: ["Small", "Large"]),
    ]

    package static let codexRequest = ChatPendingRequest(
        entryID: ChatEntryID("call_q"), callID: "call_q", kind: .question, toolName: "request_user_input",
        summary: "Pick a color\nPick a size",
        questions: codexQuestions.map {
            ChatQuestion(header: $0.header, text: $0.text, options: $0.options.map { ChatQuestion.Option(label: $0) })
        })
}
