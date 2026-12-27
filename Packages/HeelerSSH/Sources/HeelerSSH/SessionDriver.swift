import CLibSSH2
import CHeelerSSHSupport
import Darwin
import Foundation
import Synchronization

actor SessionDriver {
    private var diagnosticStep: String {
        get { SSHDiagnosticOperation.current?.step ?? "" }
        set { SSHDiagnosticOperation.current?.step = newValue }
    }

    enum BridgeWriteResult: Equatable {
        case blocked
        case peerClosed
        case wrote(Int)
    }

    /// `writeBridge` folded every unexpected errno into `connectionFailed`,
    /// which left the forwarding pump with nothing to report (#351). The pump
    /// maps this back to `connectionFailed` after recording the errno.
    struct BridgeWriteFailure: Error, Equatable {
        let code: Int32
    }

    enum TransportSendOwnerDisposition: Equatable, Sendable {
        case unchanged
        case clear
        case invalidate
    }

    private struct PacketOperationResult {
        let code: Int32
        let disposition: TransportSendOwnerDisposition
    }

    static let hostKeyAlgorithms = [
        "ssh-ed25519",
        "ecdsa-sha2-nistp384",
        "ecdsa-sha2-nistp256",
        "ecdsa-sha2-nistp521",
        "rsa-sha2-512",
        "rsa-sha2-256",
    ]

    private static let hostKeyPreference = hostKeyAlgorithms.joined(separator: ",")

    static let signatureAlgorithms = ["rsa-sha2-512"]

    private static let signaturePreference = signatureAlgorithms.joined(separator: ",")

    private static let keyExchangePreference = [
        "mlkem768x25519-sha256",
        "curve25519-sha256",
        "curve25519-sha256@libssh.org",
        "ecdh-sha2-nistp384",
        "ecdh-sha2-nistp256",
        "ecdh-sha2-nistp521",
        "diffie-hellman-group18-sha512",
        "diffie-hellman-group16-sha512",
        "diffie-hellman-group14-sha256",
        "diffie-hellman-group-exchange-sha256",
    ].joined(separator: ",")

    private static let cipherPreference = [
        "aes128-gcm@openssh.com",
        "aes256-gcm@openssh.com",
        "chacha20-poly1305@openssh.com",
        "aes256-ctr",
        "aes192-ctr",
        "aes128-ctr",
    ].joined(separator: ",")

    private static let macPreference = [
        "hmac-sha2-512-etm@openssh.com",
        "hmac-sha2-256-etm@openssh.com",
        "hmac-sha2-512",
        "hmac-sha2-256",
    ].joined(separator: ",")

    private var session: OpaquePointer?
    private var socket: SessionSocket?
    private var socketMonitor: SessionSocketMonitor?
    private var isRunningOffExecutorLibssh2Call = false
    private var pendingDeferredInvalidation = false
    private static let keyboardInteractiveQueue = DispatchQueue(
        label: "dev.bybee.heeler.ssh.keyboard-interactive",
        qos: .userInitiated,
        attributes: .concurrent)
    private static let maxRetainedReadScratchBytes = 64 * 1024
    private var readScratch: [UInt8] = []
    private var stateMachine = SessionDriverStateMachine()

    private var valid: Bool { stateMachine.isValid }
    private var transportSendOwner: UInt64? { stateMachine.transportSendOwner }
    private var channelOpenInProgress: Bool { stateMachine.channelOpenInProgress }

    /// Whether the handshake this driver attempted ended in libssh2's key
    /// exchange rather than anywhere else. `SSHConnection` redials once on it
    /// (#332).
    private(set) var handshakeFailedInKeyExchange = false
    /// Time spent in synchronous diagnostic sinks after the handshake result
    /// was captured. This includes sink scheduling and output, not just formatting.
    private(set) var handshakeFailureDiagnosticDuration: Duration?
    /// The identification string the server sent during the handshake
    /// (RFC 4253 section 4.2, without the trailing CR LF), such as
    /// `SSH-2.0-OpenSSH_9.9`. Nil until a handshake completes.
    private(set) var serverIdentification: String?
    private static let interactiveChannelWindowBytes: UInt32 = 256 * 1_024
    private static let bulkChannelWindowBytes: UInt32 = 2 * 1024 * 1024
    private static let maxWriteBurstPerTurnBytes = 64 * 1_024
    private static let execStderrDrainCadence: UInt8 = 8
    private struct StreamLocalChannelState {
        let channel: OpaquePointer
        var pendingOutput = Data()
    }
    private var streamLocalChannels: [UInt64: StreamLocalChannelState] = [:]
    private struct PTYChannelState {
        let channel: OpaquePointer
        var pendingPTYOutput = Data()
        var pendingExecOutput = Data()
        var execReadsSinceStderrDrain: UInt8 = 0
    }
    private var ptyChannels: [UInt64: PTYChannelState] = [:]
    private struct SFTPState {
        let handle: OpaquePointer
        var files: [UInt64: OpaquePointer] = [:]
    }
    private enum SFTPCompensationPhase {
        case unlink
        case stat
    }
    private var nextSFTPFileID: UInt64 = 0
    private var sftpClients: [UInt64: SFTPState] = [:]

    /// A channel open that failed and left nothing of itself on the session:
    /// it gave up in the queue for the serialized open slot, or its caller
    /// left while it was on the wire and the channel the server then granted
    /// has been closed again. The operation that sees any other failure from
    /// an open decides for itself whether the session can stay.
    private struct SettledChannelOpenError: Error, Sendable {
        let underlying: SSHError
    }

    private static let abandonedChannelOpenBudget: Duration = .seconds(4)
    private static let nonExecCleanupBudget: Duration = .seconds(4)

    private struct OneShotChannel {
        let channel: OpaquePointer
        let session: OpaquePointer
    }

    private enum ChannelIdentity: Equatable {
        case oneShot(UInt64)
        case pty(UInt64)
        case streamLocal(UInt64)
    }

    private var oneShotChannels: [UInt64: OneShotChannel] = [:]
    private var transportSendDrain: (() -> Int32?)?
    private struct DriverWaiter {
        let continuation: CheckedContinuation<Void, any Error>
        let deadlineTask: Task<Void, Never>
    }
    private var channelOpenWaiters: [UInt64: DriverWaiter] = [:]
    private var transportSendAdmissionWaiters: [UInt64: DriverWaiter] = [:]
    private var ptyTeardownWaiters: [UInt64: DriverWaiter] = [:]
    private var sftpIdleWaiters: [UInt64: DriverWaiter] = [:]
    private var operationMutexWaitCount: UInt64 = 0
    private var operationMutexWaitNanoseconds: UInt64 = 0
    private var operationMutexMaxWaitNanoseconds: UInt64 = 0

#if DEBUG
    private var directTCPIPInboundBufferHighWaterMark = 0
    private var nextDirectTCPIPInboundBufferFullHoldForTesting: (@Sendable () async -> Void)?
    private var nextSFTPWriteDelayForTesting: Duration?
    private var sftpWriteDelayIsActiveForTesting = false
    private var sftpWriteDelayReleaseWaiterForTesting: CheckedContinuation<Void, any Error>?
    private var nextSessionWaitHoldForTesting: (@Sendable () async throws -> Void)?
    private var nextExecStderrReadErrorForTesting: SSHError?
    private var nextExecStdoutOwnerErrorForTesting: SSHError?
    private var nextExchangeStderrOwnerForTesting: Bool?
    private var nextExchangeOwnedReadHoldForTesting: (@Sendable () async -> Void)?
    /// Where a hook that holds one read round until it has taken a command's
    /// whole reply off the socket stands (#523).
    private enum ReplyDrainForTesting {
        case off
        case armed
        /// The held reads took the server's channel close off the socket and
        /// left the other stream's reply queued behind it.
        case tookReply
    }
    private var exchangeStderrReadDrainForTesting = ReplyDrainForTesting.off
    private var execStdoutReadDrainForTesting = ReplyDrainForTesting.off
    private var nextStreamLocalTimeoutHookForTesting: (@Sendable () async throws -> Void)?
    private var nextExecChannelAllocatedHoldForTesting: (@Sendable () async throws -> Void)?
    private var nextExecCleanupHoldForTesting: (@Sendable () async throws -> Void)?
    private var nextCompensationUnlinkPhaseHookForTesting: (@Sendable () async throws -> Void)?
    private var nextCompensationStatPhaseHookForTesting: (@Sendable () async throws -> Void)?
    private var nextCompensationShutdownHoldForTesting: (@Sendable () async throws -> Void)?
    private var nextOutboundWriteParkHoldForTesting: (@Sendable () async -> Void)?
    private var nextOneShotEstablishedHoldForTesting: (@Sendable () async throws -> Void)?
    private var nextOwnedLoopTopHoldForTesting: (@Sendable () async throws -> Void)?
    private var nextOwnedDrainHoldForTesting: (@Sendable () async throws -> Void)?
    private var nextChannelOpenSlotHoldForTesting: (@Sendable () async throws -> Void)?
    private var nextChannelTeardownHoldForTesting: (@Sendable () async -> Void)?
    private var nextChannelCloseSentHoldForTesting: (@Sendable () async -> Void)?
    private var nextResumedChannelOpenWaiterErrorForTesting: SSHError?
    private var nextChannelOpenWaiterRegistrationHoldForTesting: (@Sendable () async -> Void)?
    private var ownerSamplesForTesting: [TransportSendOwnerSample]?
    private var shouldFailNextSFTPInitBeforeEAGAINForTesting = false
#endif

    // Actor reentrancy would otherwise allow a second task to call libssh2
    // while the first one is suspended on socket readiness.
    private static let maxConsecutiveInteractiveAdmissions = 4
    private var operationInProgress = false
    private var consecutiveInteractiveAdmissions = 0
    private var nextOperationWaiterID: UInt64 = 0
    enum OperationPriority: Equatable, Sendable {
        case interactive
        case normal
    }
    private enum OperationWaiterContinuation {
        case infallible(CheckedContinuation<Void, Never>)
        case bounded(CheckedContinuation<Void, any Error>, deadlineTask: Task<Void, Never>)
    }
    private struct OperationWaiter {
        let id: UInt64
        let priority: OperationPriority
        let continuation: OperationWaiterContinuation
    }
    private var operationWaiters: [OperationWaiter] = []
    private let compressInbound: Bool
    private(set) var negotiatedInboundCompression: String?

    init(compressInbound: Bool = true) {
        self.compressInbound = compressInbound
    }

    // Whoever holds the session may consume the bytes the operations waiting
    // for it are blocked on, which leaves them nothing to see on the socket.
    private let activity = SessionActivity()

    func handshake(endpoint: SSHEndpoint, timeout: Duration) async throws -> SSHHostKey {
        try await withDiagnosticPhase("handshake with \(endpoint.host):\(endpoint.port)") {
            await acquireOperation()
            defer { releaseOperation() }

            guard session == nil, socket == nil, stateMachine.beginHandshake() == .proceed else {
                throw SSHError.connectionInvalidated
            }
            let deadline = ContinuousClock.now.advanced(by: timeout)

            do {
                do {
                    SSHDiagnosticOperation.current?.step = "TCP connect"
                    let createdSocket = SessionSocket(
                        descriptor: try await SocketConnector.connect(to: endpoint, until: deadline))
                    socket = createdSocket
                    socketMonitor = SessionSocketMonitor(socket: createdSocket)
                } catch {
                    SSHDiagnostics.note(
                        "\(diagnosticContext) failed before the TCP connection completed: \(error)")
                    throw error
                }
                SSHDiagnosticOperation.current?.step = ""
                return try await performHandshake(deadline: deadline)
            } catch {
                invalidateResources()
                throw normalize(error)
            }
        }
    }

    func handshake(
        transport: any SSHByteTransport,
        endpoint: SSHEndpoint,
        timeout: Duration,
        transportLabel: String = "the Jump Host transport"
    ) async throws -> SSHHostKey {
        try await withDiagnosticPhase(
            "handshake with \(endpoint.host):\(endpoint.port) over \(transportLabel)"
        ) {
            await acquireOperation()
            defer { releaseOperation() }

            guard session == nil, socket == nil, stateMachine.beginHandshake() == .proceed else {
                throw SSHError.connectionInvalidated
            }
            let deadline = ContinuousClock.now.advanced(by: timeout)

            do {
                let createdSocket = SessionSocket(descriptor: try transport.takeDescriptor())
                socket = createdSocket
                socketMonitor = SessionSocketMonitor(socket: createdSocket)
                return try await performHandshake(deadline: deadline)
            } catch {
                invalidateResources()
                throw normalize(error)
            }
        }
    }

    func authenticate(username: String, password: String, timeout: Duration) async throws {
        try await withDiagnosticPhase("password authentication") {
            await acquireOperation()
            defer { releaseOperation() }

            guard stateMachine.canAuthenticate, let session else {
                throw SSHError.connectionInvalidated
            }
            guard !username.isEmpty else { throw SSHError.authenticationFailed }
            let deadline = ContinuousClock.now.advanced(by: timeout)

            do {
                let result = try await repeatUntilComplete(deadline: deadline) {
                    username.withCString { usernamePointer in
                        password.withCString { passwordPointer in
                            libssh2_userauth_password_ex(
                                session,
                                usernamePointer,
                                UInt32(username.utf8.count),
                                passwordPointer,
                                UInt32(password.utf8.count),
                                nil)
                        }
                    }
                }
                guard result == 0 else { throw mapAuthenticationError(result) }
                guard stateMachine.completeAuthentication() else {
                    throw SSHError.connectionInvalidated
                }
            } catch {
                let normalized = normalize(error)
                if normalized != .authenticationFailed {
                    invalidateResources()
                }
                throw normalized
            }
        }
    }

    func authenticate(
        username: String,
        publicKey: Data,
        signer: @escaping SSHSigningClosure,
        timeout: Duration
    ) async throws {
        try await withDiagnosticPhase("public-key authentication") {
            await acquireOperation()
            defer { releaseOperation() }

            guard stateMachine.canAuthenticate, let session else {
                throw SSHError.connectionInvalidated
            }
            guard !username.isEmpty, !publicKey.isEmpty else {
                throw SSHError.authenticationFailed
            }
            let deadline = ContinuousClock.now.advanced(by: timeout)
            let context = SigningContext(publicKey: publicKey, signer: signer)
            let retainedContext = Unmanaged.passRetained(context)
            defer { retainedContext.release() }
            var abstract: UnsafeMutableRawPointer? = retainedContext.toOpaque()

            do {
                let result = try await repeatUntilComplete(deadline: deadline) {
                    username.withCString { usernamePointer in
                        publicKey.withUnsafeBytes { publicKeyBytes in
                            withUnsafeMutablePointer(to: &abstract) { abstractPointer in
                                libssh2_userauth_publickey(
                                    session,
                                    usernamePointer,
                                    publicKeyBytes.bindMemory(to: UInt8.self).baseAddress,
                                    publicKeyBytes.count,
                                    signPublicKey,
                                    abstractPointer)
                            }
                        }
                    }
                }
                guard result == 0 else {
                    if context.refusedSignatureAlgorithm {
                        noteFailure(result)
                        throw SSHError.algorithmNegotiationFailed
                    }
                    throw mapAuthenticationError(result)
                }
                guard stateMachine.completeAuthentication() else {
                    throw SSHError.connectionInvalidated
                }
            } catch {
                let normalized = normalize(error)
                if normalized != .authenticationFailed {
                    invalidateResources()
                }
                throw normalized
            }
        }
    }

    func authenticationMethods(username: String, timeout: Duration) async throws -> [String] {
        try await withDiagnosticPhase("authentication method list") {
            await acquireOperation()
            defer { releaseOperation() }

            guard stateMachine.canAuthenticate, let session else {
                throw SSHError.connectionInvalidated
            }
            guard !username.isEmpty else { throw SSHError.authenticationFailed }
            let deadline = ContinuousClock.now.advanced(by: timeout)
            let methods = Mutex<String?>(nil)

            do {
                let result = try await repeatUntilComplete(deadline: deadline) {
                    username.withCString { usernamePointer in
                        guard
                            let list = libssh2_userauth_list(
                                session, usernamePointer, UInt32(username.utf8.count))
                        else {
                            if libssh2_userauth_authenticated(session) != 0 { return 0 }
                            let code = libssh2_session_last_errno(session)
                            return code == 0 ? LIBSSH2_ERROR_PROTO : code
                        }
                        let text = String(cString: list)
                        methods.withLock { $0 = text }
                        return 0
                    }
                }
                guard result == 0 else { throw mapSessionError(result) }
                guard let text = methods.withLock({ $0 }) else {
                    guard stateMachine.completeAuthentication() else {
                        throw SSHError.connectionInvalidated
                    }
                    return []
                }
                return text.split(separator: ",").map(String.init)
            } catch {
                let normalized = normalize(error)
                if normalized != .authenticationFailed {
                    invalidateResources()
                }
                throw normalized
            }
        }
    }

    func authenticate(
        username: String,
        keyboardInteractive responder: @escaping SSHKeyboardInteractiveResponder,
        timeout: Duration
    ) async throws {
        try await withDiagnosticPhase("keyboard-interactive authentication") {
            await acquireOperation()
            defer { releaseOperation() }

            guard stateMachine.canAuthenticate, session != nil else {
                throw SSHError.connectionInvalidated
            }
            guard !username.isEmpty else { throw SSHError.authenticationFailed }
            let deadline = ContinuousClock.now.advanced(by: timeout)
            let context = KeyboardInteractiveContext(responder: responder, deadline: deadline)
            activity.keyboardInteractive.withLock { $0 = context }
            defer {
                context.cancelForTask()
                activity.keyboardInteractive.withLock { $0 = nil }
            }

            do {
                let result = try await runKeyboardInteractiveLoop(
                    username: username,
                    context: context,
                    deadline: deadline)
                guard result == 0 else {
                    switch context.outcome {
                    case .userCancelled, .taskCancelled:
                        throw SSHError.cancelled
                    case .timedOut:
                        throw SSHError.timedOut
                    case .none:
                        throw mapAuthenticationError(result)
                    }
                }
                guard stateMachine.completeAuthentication() else {
                    throw SSHError.connectionInvalidated
                }
            } catch {
                let normalized = normalize(error)
                if normalized != .authenticationFailed {
                    invalidateResources()
                }
                throw normalized
            }
        }
    }

    private func runKeyboardInteractiveLoop(
        username: String,
        context: KeyboardInteractiveContext,
        deadline: ContinuousClock.Instant
    ) async throws -> Int32 {
        let owner = allocateTransportSendOwner()
        while true {
            try await waitForTransportSendAdmission(
                owner: owner,
                deadline: deadline,
                cancellable: true,
                priority: .normal)
            let currentSession = try requireSession()
            let sessionBox = SendableSessionPointer(rawValue: currentSession)
            isRunningOffExecutorLibssh2Call = true
            let result = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    Self.keyboardInteractiveQueue.async {
                        let code = username.withCString { usernamePointer in
                            libssh2_userauth_keyboard_interactive_ex(
                                sessionBox.rawValue,
                                usernamePointer,
                                UInt32(username.utf8.count),
                                answerKeyboardInteractive)
                        }
                        continuation.resume(returning: code)
                    }
                }
            } onCancel: {
                context.cancelForTask()
            }
            isRunningOffExecutorLibssh2Call = false
            if pendingDeferredInvalidation {
                pendingDeferredInvalidation = false
                invalidateResources()
                throw SSHError.connectionInvalidated
            }
            switch context.outcome {
            case .none:
                break
            case .userCancelled, .taskCancelled:
                throw SSHError.cancelled
            case .timedOut:
                throw SSHError.timedOut
            }
            let liveSession = try requireSession()
            let disposition = notePacketProducingResult(
                result,
                owner: owner,
                session: liveSession,
                drain: nil)
            if result != LIBSSH2_ERROR_EAGAIN {
                applyTransportSendOwnerDisposition(disposition)
                return result
            }
            try await waitForSession(
                liveSession,
                deadline: deadline,
                cancellable: true)
        }
    }

    func execute(
        command: String,
        input: Data,
        timeout: Duration,
        interactive: Bool = false
    ) async throws -> SSHExecResult {
        try await withDiagnosticPhase("exec") {
            let priority: OperationPriority = interactive ? .interactive : .normal
            await acquireOperation(priority: priority)
            defer { releaseOperation() }

            guard stateMachine.canStartSessionOperation, session != nil else {
                throw SSHError.connectionInvalidated
            }
            guard !command.isEmpty else { throw SSHError.channelFailed }
            let deadline = ContinuousClock.now.advanced(by: timeout)
            var oneShotID: UInt64?

            do {
                let channel = try await openSessionChannel(
                    windowBytes: interactive ? Self.interactiveChannelWindowBytes : Self.bulkChannelWindowBytes,
                    priority: priority,
                    deadline: deadline)
                let session = try requireSession()
                let id = try registerOneShot(channel: channel, session: session)
                oneShotID = id
                #if DEBUG
                try await holdExecChannelAllocationForTestingIfNeeded()
                try await holdOneShotEstablishedForTestingIfNeeded()
                #endif
                try await startExec(
                    identity: .oneShot(id),
                    command: command,
                    priority: priority,
                    deadline: deadline)

                let result = try await exchange(
                    identity: .oneShot(id),
                    input: input,
                    deadline: deadline,
                    priority: priority)
                diagnosticStep = "channel free"
                let freeResult = try await repeatUntilCompleteYielding(
                    deadline: deadline,
                    priority: priority,
                    identity: .oneShot(id)
                ) {
                    libssh2_channel_free($0)
                }
                guard freeResult == 0 else { throw SSHError.channelFailed }
                removeOneShot(id)
                return result
            } catch {
                let normalized = normalize(error)
                if let id = oneShotID {
                    do {
                        let cleanupDeadline = ContinuousClock.now.advanced(by: .seconds(2))
                        #if DEBUG
                        try await holdExecCleanupForTestingIfNeeded()
                        #endif
                        try await cleanChannel(
                            identity: .oneShot(id),
                            deadline: cleanupDeadline,
                            cancellable: false,
                            priority: .interactive)
                        removeOneShot(id)
                    } catch {
                        invalidateResources()
                    }
                } else if !(error is SettledChannelOpenError) {
                    invalidateResources()
                }
                throw normalized
            }
        }
    }

    func executeResponseLine(
        command: String,
        input: Data,
        maximumResponseBytes: Int,
        timeout: Duration,
        interactive: Bool = false
    ) async throws -> Data {
        try await withDiagnosticPhase("exec (response line)") {
            let priority: OperationPriority = interactive ? .interactive : .normal
            await acquireOperation(priority: priority)
            defer { releaseOperation() }

            guard stateMachine.canStartSessionOperation, session != nil else {
                throw SSHError.connectionInvalidated
            }
            guard
                !command.isEmpty,
                !input.isEmpty,
                input.last == 0x0A,
                !input.dropLast().contains(0x0A),
                maximumResponseBytes > 0
            else {
                throw SSHError.channelFailed
            }
            let deadline = ContinuousClock.now.advanced(by: timeout)
            var oneShotID: UInt64?

            do {
                let channel = try await openSessionChannel(
                    windowBytes: interactive ? Self.interactiveChannelWindowBytes : Self.bulkChannelWindowBytes,
                    priority: priority,
                    deadline: deadline)
                let session = try requireSession()
                let id = try registerOneShot(channel: channel, session: session)
                oneShotID = id
                #if DEBUG
                try await holdExecChannelAllocationForTestingIfNeeded()
                try await holdOneShotEstablishedForTestingIfNeeded()
                #endif
                try await startExec(
                    identity: .oneShot(id),
                    command: command,
                    priority: priority,
                    deadline: deadline)
                let response = try await exchangeResponseLine(
                    identity: .oneShot(id),
                    request: input,
                    maximumResponseBytes: maximumResponseBytes,
                    deadline: deadline,
                    priority: priority)
                try await cleanChannel(
                    identity: .oneShot(id),
                    deadline: deadline,
                    cancellable: true,
                    priority: priority)
                removeOneShot(id)
                return response
            } catch {
                let normalized = normalize(error)
                if let id = oneShotID {
                    do {
                        let cleanupDeadline = ContinuousClock.now.advanced(by: .seconds(2))
                        #if DEBUG
                        try await holdExecCleanupForTestingIfNeeded()
                        #endif
                        try await cleanChannel(
                            identity: .oneShot(id),
                            deadline: cleanupDeadline,
                            cancellable: false,
                            priority: .interactive)
                        removeOneShot(id)
                    } catch {
                        invalidateResources()
                    }
                } else if !(error is SettledChannelOpenError) {
                    invalidateResources()
                }
                throw normalized
            }
        }
    }

    func openPTY(
        command: String,
        terminal: String,
        columns: Int,
        rows: Int,
        timeout: Duration
    ) async throws -> SSHPTYChannel {
        try await withDiagnosticPhase("PTY open", budget: timeout) {
            await acquireOperation(priority: .interactive)
            defer { releaseOperation() }

            guard stateMachine.canStartSessionOperation, session != nil else {
                throw SSHError.connectionInvalidated
            }
            guard
                !command.isEmpty,
                !command.utf8.contains(0),
                command.utf8.count <= Int(UInt32.max),
                !terminal.isEmpty,
                !terminal.utf8.contains(0),
                terminal.utf8.count <= Int(UInt32.max),
                columns > 0,
                columns <= Int(Int32.max),
                rows > 0,
                rows <= Int(Int32.max)
            else {
                throw SSHError.channelFailed
            }
            let deadline = ContinuousClock.now.advanced(by: timeout)
            var registeredID: UInt64?

            do {
                let channel = try await openSessionChannel(
                    windowBytes: Self.interactiveChannelWindowBytes,
                    priority: .interactive,
                    deadline: deadline)
                guard let id = stateMachine.registerPTYChannel(priority: .interactive) else {
                    try? await cleanChannel(
                        channel,
                        session: try requireSession(),
                        deadline: ContinuousClock.now.advanced(by: Self.nonExecCleanupBudget),
                        cancellable: false,
                        yieldingOperation: true,
                        priority: .interactive)
                    throw SSHError.connectionInvalidated
                }
                ptyChannels[id] = PTYChannelState(channel: channel)
                registeredID = id
                try await configurePTY(
                    identity: .pty(id),
                    terminal: terminal,
                    columns: columns,
                    rows: rows,
                    priority: .interactive,
                    deadline: deadline)
                try await startExec(
                    identity: .pty(id),
                    command: command,
                    priority: .interactive,
                    deadline: deadline)
                return SSHPTYChannel(id: id, driver: self)
            } catch {
                let normalized = normalize(error)
                if let id = registeredID {
                    do {
                        try await cleanChannel(
                            identity: .pty(id),
                            deadline: ContinuousClock.now.advanced(by: Self.nonExecCleanupBudget),
                            cancellable: false,
                            priority: .interactive)
                        let wakeWaiters = stateMachine.finishPTYClose(id: id)
                        ptyChannels.removeValue(forKey: id)
                        resumePTYTeardownWaiters(wakeWaiters)
                    } catch {
                        invalidateResources()
                    }
                } else if !(error is SettledChannelOpenError) {
                    invalidateResources()
                }
                throw normalized
            }
        }
    }

    func openExec(command: String, timeout: Duration, interactive: Bool = true) async throws -> SSHExecChannel {
        try await withDiagnosticPhase("exec stream open", budget: timeout) {
            let priority: OperationPriority = interactive ? .interactive : .normal
            await acquireOperation(priority: priority)
            defer { releaseOperation() }

            guard stateMachine.canStartSessionOperation, session != nil else {
                throw SSHError.connectionInvalidated
            }
            guard
                !command.isEmpty,
                !command.utf8.contains(0),
                command.utf8.count <= Int(UInt32.max)
            else {
                throw SSHError.channelFailed
            }
            let deadline = ContinuousClock.now.advanced(by: timeout)
            var registeredID: UInt64?

            do {
                let channel = try await openSessionChannel(
                    windowBytes: interactive ? Self.interactiveChannelWindowBytes : Self.bulkChannelWindowBytes,
                    priority: priority,
                    deadline: deadline)
                guard let id = stateMachine.registerPTYChannel(priority: priority) else {
                    try? await cleanChannel(
                        channel,
                        session: try requireSession(),
                        deadline: ContinuousClock.now.advanced(by: Self.nonExecCleanupBudget),
                        cancellable: false,
                        yieldingOperation: true,
                        priority: .interactive)
                    throw SSHError.connectionInvalidated
                }
                ptyChannels[id] = PTYChannelState(channel: channel)
                registeredID = id
                try await startExec(
                    identity: .pty(id),
                    command: command,
                    priority: priority,
                    deadline: deadline)
                return SSHExecChannel(id: id, driver: self)
            } catch {
                let normalized = normalize(error)
                if let id = registeredID {
                    do {
                        try await cleanChannel(
                            identity: .pty(id),
                            deadline: ContinuousClock.now.advanced(by: Self.nonExecCleanupBudget),
                            cancellable: false,
                            priority: .interactive)
                        let wakeWaiters = stateMachine.finishPTYClose(id: id)
                        ptyChannels.removeValue(forKey: id)
                        resumePTYTeardownWaiters(wakeWaiters)
                    } catch {
                        invalidateResources()
                    }
                } else if !(error is SettledChannelOpenError) {
                    invalidateResources()
                }
                throw normalized
            }
        }
    }

    func writePTY(id: UInt64, data: Data, timeout: Duration) async throws {
        try await withDiagnosticPhase("PTY write channel \(id)", budget: timeout) {
            guard !data.isEmpty else { return }
            let priority = stateMachine.channelPriority(for: .init(kind: .pty, id: id)) ?? .interactive
            let isInteractive = priority == .interactive
            var deadline = ContinuousClock.now.advanced(by: timeout)
            var offset = 0
            let owner = allocateTransportSendOwner()

            while offset < data.count {
                let queuedAt = ContinuousClock.now
                await acquireOperation(priority: priority)
                deadline = deadline.advanced(by: queuedAt.duration(to: ContinuousClock.now))
                let progress: (written: Int, wait: SessionWaitPlan?, parkedOutbound: Bool)
                do {
                    try await holdOwnedLoopTopForTestingIfNeeded(owner: owner)
                    try checkProgress(deadline: deadline)
                    try await waitForTransportSendAdmission(
                        owner: owner,
                        deadline: deadline,
                        cancellable: true,
                        priority: priority)
                    let session = try requireSession()
                    let channel = try resolveChannel(.pty(id))
                    var turnWritten = 0
                    var blocked = false
                    var parkedOutbound = false
                    while offset < data.count && turnWritten < Self.maxWriteBurstPerTurnBytes {
                        let currentOffset = offset
                        let written = writeChannel(channel, data: data, offset: currentOffset)
                        let disposition = notePacketProducingWriteLazy(
                            written,
                            owner: owner,
                            session: session,
                            makeDrain: { { Self.rawChannelWriteOnce(channel, data: data, offset: currentOffset) } })
                        applyTransportSendOwnerDisposition(disposition)
                        guard written >= 0 || written == Int(LIBSSH2_ERROR_EAGAIN) else {
                            throw channelIOFailure(written)
                        }
                        if written > 0 {
                            offset += written
                            turnWritten += written
                        } else {
                            blocked = true
                            parkedOutbound = written == Int(LIBSSH2_ERROR_EAGAIN) && transportSendOwner == owner
                            break
                        }
                    }
                    let waitPlan = (turnWritten == 0 || parkedOutbound) && blocked ? sessionWaitPlan(session) : nil
                    progress = (turnWritten, waitPlan, parkedOutbound)
                    releaseOperation()
                } catch {
                    let normalized = normalize(error)
                    await finishOwnedSendIfNeeded(owner: owner) {
                        writeChannelOnce(identity: .pty(id), data: data, offset: offset)
                    }
                    releaseOperation()
                    throw normalized
                }

                if progress.written > 0 && !progress.parkedOutbound {
                    if offset < data.count {
                        await Task.yield()
                    }
                } else if let wait = progress.wait {
                    #if DEBUG
                    if progress.parkedOutbound {
                        await holdOutboundWriteParkForTestingIfNeeded()
                    }
                    #endif
                    do {
                        try await awaitSessionProgress(wait, until: deadline, isInteractive: isInteractive)
                    } catch {
                        await acquireOperation(priority: priority)
                        await finishOwnedSendIfNeeded(owner: owner) {
                            writeChannelOnce(identity: .pty(id), data: data, offset: offset)
                        }
                        releaseOperation()
                        throw normalize(error)
                    }
                }
            }
        }
    }

    func readPTY(
        id: UInt64,
        maximumBytes: Int,
        timeout: Duration
    ) async throws -> Data? {
        try await withDiagnosticPhase("PTY read channel \(id)", budget: timeout) {
            guard maximumBytes > 0 else { throw SSHError.channelFailed }
            let priority = stateMachine.channelPriority(for: .init(kind: .pty, id: id)) ?? .interactive
            let isInteractive = priority == .interactive
            let deadline = ContinuousClock.now.advanced(by: timeout)
            let owner = allocateTransportSendOwner()
            var collected = Data()

            while true {
                await acquireOperation(priority: priority)
                let progress: (eof: Bool, pendingSend: Bool, wait: SessionWaitPlan?)
                do {
                    try checkProgress(deadline: deadline)
                    _ = try resolveChannel(.pty(id))
                    if collected.isEmpty, let pending = takePendingPTYOutput(id: id, maximumBytes: maximumBytes) {
                        releaseOperation()
                        return pending
                    }
                    try await waitForTransportSendAdmission(
                        owner: owner,
                        deadline: deadline,
                        cancellable: true,
                        priority: priority)
                    let session = try requireSession()
                    let channel = try resolveChannel(.pty(id))
                    let remaining = maximumBytes - collected.count
                    if remaining > 0 {
                        let chunk: Data
                        if let pending = takePendingPTYOutput(id: id, maximumBytes: remaining) {
                            chunk = pending
                        } else {
                            chunk = try readAvailableDrainingNoting(
                                channel: channel,
                                stream: 0,
                                maximumBytes: remaining,
                                owner: owner,
                                session: session,
                                failure: channelIOFailure)
                        }
                        if !chunk.isEmpty {
                            if collected.isEmpty {
                                collected = chunk
                            } else {
                                collected.append(chunk)
                            }
                        }
                    }
                    let eof = libssh2_channel_eof(channel) == 1
                        && ptyChannels[id]?.pendingPTYOutput.isEmpty == true
                    if eof { stateMachine.markPTYReachedEOF(id: id) }
                    let pendingSend = transportSendOwner == owner
                    let needsWait = pendingSend || (collected.isEmpty && !eof)
                    progress = (eof, pendingSend, needsWait ? sessionWaitPlan(session) : nil)
                    releaseOperation()
                } catch {
                    await finishPTYReadIfNeeded(
                        id: id, owner: owner, capacity: max(1, maximumBytes - collected.count))
                    if !collected.isEmpty {
                        ptyChannels[id]?.pendingPTYOutput = collected + (ptyChannels[id]?.pendingPTYOutput ?? Data())
                    }
                    releaseOperation()
                    throw normalize(error)
                }

                if !progress.pendingSend {
                    if !collected.isEmpty { return collected }
                    if progress.eof { return nil }
                }
                if let wait = progress.wait {
                    do {
                        try await awaitSessionProgress(wait, until: deadline, isInteractive: isInteractive)
                    } catch {
                        await acquireOperation(priority: priority)
                        await finishPTYReadIfNeeded(
                            id: id, owner: owner, capacity: max(1, maximumBytes - collected.count))
                        if !collected.isEmpty {
                            ptyChannels[id]?.pendingPTYOutput = collected + (ptyChannels[id]?.pendingPTYOutput ?? Data())
                        }
                        releaseOperation()
                        throw normalize(error)
                    }
                }
            }
        }
    }

    private func finishPTYReadIfNeeded(id: UInt64, owner: UInt64, capacity: Int) async {
        await finishOwnedSendIfNeeded(owner: owner) {
            guard let channel = try? resolveChannel(.pty(id)) else { return nil }
            let (count, chunk) = rawChannelReadCapturing(
                channel: channel,
                stream: 0,
                maximumBytes: capacity,
                capture: true)
            if let chunk {
                ptyChannels[id]?.pendingPTYOutput.append(chunk)
            }
            if count == Int(LIBSSH2_ERROR_EAGAIN) { return LIBSSH2_ERROR_EAGAIN }
            if count >= 0 { return 0 }
            return Int32(clamping: count)
        }
    }

    private func takePendingPTYOutput(id: UInt64, maximumBytes: Int) -> Data? {
        guard var state = ptyChannels[id], !state.pendingPTYOutput.isEmpty else { return nil }
        let count = min(maximumBytes, state.pendingPTYOutput.count)
        let data = Data(state.pendingPTYOutput.prefix(count))
        state.pendingPTYOutput.removeFirst(count)
        ptyChannels[id] = state
        return data
    }

    func readExec(
        id: UInt64,
        maximumBytes: Int,
        timeout: Duration
    ) async throws -> Data? {
        try await withDiagnosticPhase("exec stream read channel \(id)", budget: timeout) {
            guard maximumBytes > 0 else { throw SSHError.channelFailed }
            let priority = stateMachine.channelPriority(for: .init(kind: .pty, id: id)) ?? .interactive
            let isInteractive = priority == .interactive
            let deadline = ContinuousClock.now.advanced(by: timeout)
            let stdoutOwner = allocateTransportSendOwner()
            let stderrOwner = allocateTransportSendOwner()
            let stderrCapacity = 64 * 1024
            var collected = Data()

            while true {
                await acquireOperation(priority: priority)
                let progress: (
                    eof: Bool, pendingSend: Bool,
                    madeProgress: Bool, wait: SessionWaitPlan?)
                do {
                    try checkProgress(deadline: deadline)
                    let roundWatch = activity.watch()
                    _ = try resolveChannel(.pty(id))
                    if collected.isEmpty, let pending = takePendingExecOutput(id: id, maximumBytes: maximumBytes) {
                        releaseOperation()
                        return pending
                    }
                    var madeProgress = false
                    let resumingRead = transportSendOwner == stdoutOwner || transportSendOwner == stderrOwner
                    let forceStderrFirst: Bool
                    #if DEBUG
                    forceStderrFirst = nextExecStderrReadErrorForTesting != nil
                    #else
                    forceStderrFirst = false
                    #endif

                    var drainedStderr = false
                    if (forceStderrFirst || transportSendOwner == stderrOwner), transportSendOwner != stdoutOwner {
                        if try await drainExecStderr(
                            id: id,
                            stderrOwner: stderrOwner,
                            stderrCapacity: stderrCapacity,
                            deadline: deadline,
                            priority: priority)
                        {
                            madeProgress = true
                        }
                        drainedStderr = true
                    }

                    if transportSendOwner != stderrOwner {
                        try await waitForTransportSendAdmission(
                            owner: stdoutOwner,
                            deadline: deadline,
                            cancellable: true,
                            priority: priority)
                        let channel = try resolveChannel(.pty(id))
                        let session = try requireSession()
                        let remaining = maximumBytes - collected.count
                        var output = Data()
                        if remaining > 0 {
                            if let pending = takePendingExecOutput(id: id, maximumBytes: remaining) {
                                output = pending
                            } else {
                                #if DEBUG
                                if let error = nextExecStdoutOwnerErrorForTesting {
                                    nextExecStdoutOwnerErrorForTesting = nil
                                    stateMachine.forceTransportSendOwnerForTesting(stdoutOwner)
                                    throw error
                                }
                                if execStdoutReadDrainForTesting == .armed, !madeProgress {
                                    execStdoutReadDrainForTesting = .off
                                    let held = try await readThroughServerCloseForTesting(
                                        identity: .pty(id),
                                        stream: 0,
                                        owner: stdoutOwner,
                                        capacity: remaining,
                                        deadline: deadline)
                                    output = held.data
                                    if held.leftReplyQueued { execStdoutReadDrainForTesting = .tookReply }
                                }
                                #endif
                                if output.isEmpty {
                                    output = try readAvailableDrainingNoting(
                                        channel: channel,
                                        stream: 0,
                                        maximumBytes: remaining,
                                        owner: stdoutOwner,
                                        session: session,
                                        failure: channelIOFailure)
                                }
                            }
                        }
                        if !output.isEmpty {
                            if collected.isEmpty {
                                collected = output
                            } else {
                                collected.append(output)
                            }
                            madeProgress = true
                        }
                    }

                    if !drainedStderr, transportSendOwner != stdoutOwner {
                        let readsSinceDrain = ptyChannels[id]?.execReadsSinceStderrDrain ?? 0
                        if collected.isEmpty || readsSinceDrain >= Self.execStderrDrainCadence {
                            if try await drainExecStderr(
                                id: id,
                                stderrOwner: stderrOwner,
                                stderrCapacity: stderrCapacity,
                                deadline: deadline,
                                priority: priority)
                            {
                                madeProgress = true
                            }
                        } else {
                            ptyChannels[id]?.execReadsSinceStderrDrain = readsSinceDrain &+ 1
                        }
                    }

                    if resumingRead, transportSendOwner != stdoutOwner,
                       transportSendOwner != stderrOwner {
                        madeProgress = true
                    }
                    let channel = try resolveChannel(.pty(id))
                    let eof = libssh2_channel_eof(channel) == 1
                        && ptyChannels[id]?.pendingExecOutput.isEmpty == true
                    if eof { stateMachine.markPTYReachedEOF(id: id) }
                    let pendingSend = transportSendOwner == stdoutOwner
                        || transportSendOwner == stderrOwner
                    let shouldWait = pendingSend || (!madeProgress && collected.isEmpty && !eof)
                    progress = (
                        eof, pendingSend, madeProgress,
                        shouldWait ? sessionWaitPlan(try requireSession(), watching: roundWatch) : nil)
                    releaseOperation()
                } catch {
                    await finishExecReadsIfNeeded(
                        id: id, stdoutOwner: stdoutOwner, stderrOwner: stderrOwner,
                        stdoutCapacity: max(1, maximumBytes - collected.count), stderrCapacity: stderrCapacity)
                    if !collected.isEmpty {
                        ptyChannels[id]?.pendingExecOutput = collected + (ptyChannels[id]?.pendingExecOutput ?? Data())
                    }
                    releaseOperation()
                    throw normalize(error)
                }

                if !progress.pendingSend {
                    if !collected.isEmpty { return collected }
                    if progress.eof { return nil }
                }
                if progress.madeProgress, !progress.pendingSend {
                    await Task.yield()
                } else if let wait = progress.wait {
                    do {
                        try await awaitSessionProgress(wait, until: deadline, isInteractive: isInteractive)
                    } catch {
                        await acquireOperation(priority: priority)
                        await finishExecReadsIfNeeded(
                            id: id, stdoutOwner: stdoutOwner, stderrOwner: stderrOwner,
                            stdoutCapacity: max(1, maximumBytes - collected.count), stderrCapacity: stderrCapacity)
                        if !collected.isEmpty {
                            ptyChannels[id]?.pendingExecOutput = collected + (ptyChannels[id]?.pendingExecOutput ?? Data())
                        }
                        releaseOperation()
                        throw normalize(error)
                    }
                }
            }
        }
    }

    private func drainExecStderr(
        id: UInt64,
        stderrOwner: UInt64,
        stderrCapacity: Int,
        deadline: ContinuousClock.Instant,
        priority: OperationPriority
    ) async throws -> Bool {
        try await waitForTransportSendAdmission(
            owner: stderrOwner,
            deadline: deadline,
            cancellable: true,
            priority: priority)
        let channel = try resolveChannel(.pty(id))
        let session = try requireSession()
        let discardedCount = try discardAvailableDrainingNoting(
            channel: channel,
            stream: Int32(SSH_EXTENDED_DATA_STDERR),
            maximumBytes: stderrCapacity,
            owner: stderrOwner,
            session: session,
            failure: channelIOFailure)
        ptyChannels[id]?.execReadsSinceStderrDrain = 0
        #if DEBUG
        if discardedCount > 0, let error = nextExecStderrReadErrorForTesting {
            nextExecStderrReadErrorForTesting = nil
            throw error
        }
        #endif
        return discardedCount > 0
    }

    private func finishExecReadsIfNeeded(
        id: UInt64,
        stdoutOwner: UInt64,
        stderrOwner: UInt64,
        stdoutCapacity: Int,
        stderrCapacity: Int
    ) async {
        for (owner, stream, capacity) in [
            (stdoutOwner, Int32(0), stdoutCapacity),
            (stderrOwner, Int32(SSH_EXTENDED_DATA_STDERR), stderrCapacity),
        ] {
            await finishOwnedSendIfNeeded(owner: owner) {
                guard let channel = try? resolveChannel(.pty(id)) else { return nil }
                let (count, chunk) = rawChannelReadCapturing(
                    channel: channel,
                    stream: stream,
                    maximumBytes: capacity,
                    capture: stream == 0)
                if let chunk {
                    ptyChannels[id]?.pendingExecOutput.append(chunk)
                }
                if count == Int(LIBSSH2_ERROR_EAGAIN) { return LIBSSH2_ERROR_EAGAIN }
                if count >= 0 { return 0 }
                return Int32(clamping: count)
            }
        }
    }

    private func takePendingExecOutput(id: UInt64, maximumBytes: Int) -> Data? {
        guard var state = ptyChannels[id], !state.pendingExecOutput.isEmpty else { return nil }
        let count = min(maximumBytes, state.pendingExecOutput.count)
        let data = Data(state.pendingExecOutput.prefix(count))
        state.pendingExecOutput.removeFirst(count)
        ptyChannels[id] = state
        return data
    }

    func resizePTY(
        id: UInt64,
        columns: Int,
        rows: Int,
        timeout: Duration
    ) async throws {
        try await withDiagnosticPhase("PTY resize channel \(id)", budget: timeout) {
            guard
                columns > 0,
                columns <= Int(Int32.max),
                rows > 0,
                rows <= Int(Int32.max)
            else {
                throw SSHError.channelFailed
            }
            await acquireOperation(priority: .interactive)
            defer { releaseOperation() }

            guard valid, session != nil else { throw SSHError.connectionInvalidated }
            guard ptyChannels[id] != nil else { throw SSHError.channelFailed }
            let result = try await repeatUntilCompleteYielding(
                deadline: ContinuousClock.now.advanced(by: timeout),
                priority: .interactive,
                identity: .pty(id)
            ) {
                libssh2_channel_request_pty_size_ex($0, Int32(columns), Int32(rows), 0, 0)
            }
            guard result == 0 else { throw channelIOFailure(Int(result)) }
        }
    }

    func ptyExitStatus(id: UInt64, timeout: Duration) async throws -> Int32 {
        try await withDiagnosticPhase("PTY exit status channel \(id)", budget: timeout) {
            diagnosticStep = "operation admission"
            await acquireOperation()
            defer { releaseOperation() }

            let deadline = ContinuousClock.now.advanced(by: timeout)
            diagnosticStep = "exit status preflight"
            try checkProgress(deadline: deadline)
            guard session != nil else { throw SSHError.connectionInvalidated }
            switch stateMachine.beginPTYExitStatusClose(id: id) {
            case .rejectInvalidated:
                throw SSHError.connectionInvalidated
            case .rejectChannelFailed:
                throw SSHError.channelFailed
            case .proceed:
                break
            }
            #if DEBUG
            diagnosticStep = "teardown test hold"
            await holdChannelTeardownForTestingIfNeeded()
            #endif

            do {
                let exitStatus = try await exitStatusAfterChannelClose(
                    identity: .pty(id),
                    deadline: deadline,
                    allowClosing: true)
                resumePTYTeardownWaiters(stateMachine.completePTYExitStatusClose(id: id))
                return exitStatus
            } catch {
                resumePTYTeardownWaiters(stateMachine.abortPTYExitStatusClose(id: id))
                throw error
            }
        }
    }

    func closePTY(id: UInt64, timeout: Duration) async throws {
        try await withDiagnosticPhase("PTY close channel \(id)", budget: timeout) {
            let deadline = ContinuousClock.now.advanced(by: timeout)
            diagnosticStep = "operation admission"
            do {
                try await acquireOperation(until: deadline, cancellable: false)
            } catch {
                invalidateResources()
                throw normalize(error)
            }
            defer { releaseOperation() }

            let closeAction: Bool
            while true {
                switch stateMachine.beginPTYClose(id: id, hasSession: session != nil) {
                case .missing:
                    ptyChannels.removeValue(forKey: id)
                    return
                case .removeImmediately(let wakeWaiters):
                    ptyChannels.removeValue(forKey: id)
                    resumePTYTeardownWaiters(wakeWaiters)
                    return
                case .waitForTeardown(let waiterID):
                    diagnosticStep = "teardown admission"
                    do {
                        try await waitForPTYTeardownSignal(
                            waiterID: waiterID,
                            ptyID: id,
                            deadline: deadline)
                    } catch {
                        throw normalize(error)
                    }
                    continue
                case .cleanAndRemove:
                    closeAction = false
                case .freeAndRemove:
                    closeAction = true
                }
                break
            }
            #if DEBUG
            diagnosticStep = "teardown test hold"
            await holdChannelTeardownForTestingIfNeeded()
            #endif
            do {
                if closeAction {
                    diagnosticStep = "channel free"
                    let freeResult = try await repeatUntilCompleteYielding(
                        deadline: deadline,
                        cancellable: false,
                        identity: .pty(id),
                        allowClosing: true
                    ) {
                        libssh2_channel_free($0)
                    }
                    guard freeResult == 0 else { throw SSHError.channelFailed }
                } else {
                    try await cleanChannel(
                        identity: .pty(id),
                        deadline: deadline,
                        cancellable: false,
                        allowClosing: true)
                }
                let wakeWaiters = stateMachine.finishPTYClose(id: id)
                ptyChannels.removeValue(forKey: id)
                resumePTYTeardownWaiters(wakeWaiters)
            } catch {
                let wakeWaiters = stateMachine.finishPTYClose(id: id)
                ptyChannels.removeValue(forKey: id)
                resumePTYTeardownWaiters(wakeWaiters)
                throw teardownFailure(error)
            }
        }
    }

    func exchangeStreamLocal(
        socketPath: String,
        request: Data,
        maximumResponseBytes: Int,
        timeout: Duration,
        interactive: Bool = false,
        beforeRequestWrite: (@Sendable () async throws -> Void)? = nil,
        onRequestWritten: (@Sendable () async -> Void)? = nil,
        onChannelClosed: (@Sendable () async -> Void)? = nil
    ) async throws -> Data {
        try await withDiagnosticPhase("stream-local exchange on \(socketPath)") {
            let priority: OperationPriority = interactive ? .interactive : .normal
            await acquireOperation(priority: priority)
            defer {
                #if DEBUG
                nextStreamLocalTimeoutHookForTesting = nil
                #endif
                releaseOperation()
            }

            guard stateMachine.canStartSessionOperation, session != nil else {
                throw SSHError.connectionInvalidated
            }
            guard
                socketPath.hasPrefix("/"),
                !socketPath.utf8.contains(0),
                !request.isEmpty,
                request.last == 0x0A,
                maximumResponseBytes > 0
            else {
                throw SSHError.channelFailed
            }

            let deadline = ContinuousClock.now.advanced(by: timeout)
            var oneShotID: UInt64?

            do {
                let channel = try await openStreamLocalChannel(
                    socketPath: socketPath,
                    priority: priority,
                    deadline: deadline)
                let session = try requireSession()
                let id = try registerOneShot(
                    channel: channel,
                    session: session)
                oneShotID = id
                #if DEBUG
                try await holdOneShotEstablishedForTestingIfNeeded()
                #endif
                let response = try await exchangeResponseLine(
                    identity: .oneShot(id),
                    request: request,
                    maximumResponseBytes: maximumResponseBytes,
                    deadline: deadline,
                    priority: priority,
                    beforeRequestWrite: beforeRequestWrite,
                    onRequestWritten: onRequestWritten)
                let teardownDeadline = max(
                    deadline,
                    ContinuousClock.now.advanced(by: Self.nonExecCleanupBudget))
                Task.detached { [self] in
                    await self.teardownOneShotChannel(
                        id: id,
                        deadline: teardownDeadline,
                        priority: priority,
                        onClosed: onChannelClosed)
                }
                return response
            } catch {
                let normalized: SSHError?
                if error is SettledChannelOpenError {
                    normalized = normalize(error)
                } else {
                    normalized = (error as? SSHError).map(normalize)
                }
                #if DEBUG
                try? await runStreamLocalTimeoutHookForTestingIfNeeded(normalized ?? error)
                #endif
                if let id = oneShotID {
                    do {
                        try await cleanChannel(
                            identity: .oneShot(id),
                            deadline: ContinuousClock.now.advanced(by: Self.nonExecCleanupBudget),
                            cancellable: false,
                            priority: .interactive)
                        removeOneShot(id)
                    } catch {
                        invalidateResources()
                    }
                } else if !(error is SettledChannelOpenError),
                    normalized != .streamLocalOpenFailed
                {
                    invalidateResources()
                }
                if let normalized {
                    throw normalized
                }
                throw error
            }
        }
    }

    private func teardownOneShotChannel(
        id: UInt64,
        deadline: ContinuousClock.Instant,
        priority: OperationPriority = .normal,
        onClosed: (@Sendable () async -> Void)?
    ) async {
        await withDiagnosticPhase("stream-local channel close") {
            await acquireOperation(priority: priority)
            defer { releaseOperation() }
            guard
                valid,
                !stateMachine.isForwarding,
                let session,
                let entry = oneShotChannels[id],
                entry.session == session
            else {
                return
            }
            do {
                try await cleanChannel(
                    identity: .oneShot(id),
                    deadline: deadline,
                    cancellable: false,
                    priority: priority)
                removeOneShot(id)
            } catch {
                if valid, self.session != nil {
                    invalidateResources()
                }
            }
        }
        await onClosed?()
    }

    func openStreamLocal(
        socketPath: String,
        timeout: Duration,
        interactive: Bool = true
    ) async throws -> SSHStreamLocalChannel {
        try await withDiagnosticPhase("stream-local open on \(socketPath)") {
            let priority: OperationPriority = interactive ? .interactive : .normal
            await acquireOperation(priority: priority)
            defer { releaseOperation() }

            guard stateMachine.canStartSessionOperation, session != nil else {
                throw SSHError.connectionInvalidated
            }
            guard socketPath.hasPrefix("/"), !socketPath.utf8.contains(0) else {
                throw SSHError.channelFailed
            }
            let deadline = ContinuousClock.now.advanced(by: timeout)
            var channel: OpaquePointer?

            do {
                channel = try await openStreamLocalChannel(
                    socketPath: socketPath,
                    priority: priority,
                    deadline: deadline)
                guard let channel else { throw SSHError.streamLocalOpenFailed }
                guard let id = stateMachine.registerStreamLocalChannel(priority: priority) else {
                    throw SSHError.connectionInvalidated
                }
                streamLocalChannels[id] = StreamLocalChannelState(channel: channel)
                return SSHStreamLocalChannel(id: id, driver: self)
            } catch {
                let normalized = normalize(error)
                if let channel {
                    do {
                        try await cleanChannel(
                            channel,
                            session: try requireSession(),
                            deadline: ContinuousClock.now.advanced(by: Self.nonExecCleanupBudget),
                            cancellable: false,
                            yieldingOperation: true,
                            priority: .interactive)
                    } catch {
                        invalidateResources()
                    }
                } else if !(error is SettledChannelOpenError),
                    normalized != .streamLocalOpenFailed
                {
                    invalidateResources()
                }
                throw normalized
            }
        }
    }

    func writeStreamLocal(
        id: UInt64,
        data: Data,
        timeout: Duration
    ) async throws {
        try await withDiagnosticPhase("stream-local write channel \(id)") {
            guard !data.isEmpty else { return }
            let priority = stateMachine.channelPriority(for: .init(kind: .streamLocal, id: id)) ?? .interactive
            let isInteractive = priority == .interactive
            var deadline = ContinuousClock.now.advanced(by: timeout)
            var offset = 0
            let owner = allocateTransportSendOwner()

            while offset < data.count {
                let queuedAt = ContinuousClock.now
                await acquireOperation(priority: priority)
                deadline = deadline.advanced(by: queuedAt.duration(to: ContinuousClock.now))
                let progress: (written: Int, wait: SessionWaitPlan?, parkedOutbound: Bool)
                do {
                    try await holdOwnedLoopTopForTestingIfNeeded(owner: owner)
                    try checkProgress(deadline: deadline)
                    try await waitForTransportSendAdmission(
                        owner: owner,
                        deadline: deadline,
                        cancellable: true,
                        priority: priority)
                    let session = try requireSession()
                    let channel = try resolveChannel(.streamLocal(id))
                    var turnWritten = 0
                    var blocked = false
                    var parkedOutbound = false
                    while offset < data.count && turnWritten < Self.maxWriteBurstPerTurnBytes {
                        let currentOffset = offset
                        let written = writeChannel(channel, data: data, offset: currentOffset)
                        let disposition = notePacketProducingWriteLazy(
                            written,
                            owner: owner,
                            session: session,
                            makeDrain: { { Self.rawChannelWriteOnce(channel, data: data, offset: currentOffset) } })
                        applyTransportSendOwnerDisposition(disposition)
                        guard written >= 0 || written == Int(LIBSSH2_ERROR_EAGAIN) else {
                            throw channelIOFailure(written)
                        }
                        if written > 0 {
                            offset += written
                            turnWritten += written
                        } else {
                            blocked = true
                            parkedOutbound = written == Int(LIBSSH2_ERROR_EAGAIN) && transportSendOwner == owner
                            break
                        }
                    }
                    let waitPlan = (turnWritten == 0 || parkedOutbound) && blocked ? sessionWaitPlan(session) : nil
                    progress = (turnWritten, waitPlan, parkedOutbound)
                    releaseOperation()
                } catch {
                    let normalized = normalize(error)
                    await finishOwnedSendIfNeeded(owner: owner) {
                        writeChannelOnce(identity: .streamLocal(id), data: data, offset: offset)
                    }
                    releaseOperation()
                    throw normalized
                }

                if progress.written > 0 && !progress.parkedOutbound {
                    if offset < data.count {
                        await Task.yield()
                    }
                } else if let wait = progress.wait {
                    #if DEBUG
                    if progress.parkedOutbound {
                        await holdOutboundWriteParkForTestingIfNeeded()
                    }
                    #endif
                    do {
                        try await awaitSessionProgress(wait, until: deadline, isInteractive: isInteractive)
                    } catch {
                        await acquireOperation(priority: priority)
                        await finishOwnedSendIfNeeded(owner: owner) {
                            writeChannelOnce(identity: .streamLocal(id), data: data, offset: offset)
                        }
                        releaseOperation()
                        throw normalize(error)
                    }
                }
            }
        }
    }

    func readStreamLocal(
        id: UInt64,
        maximumBytes: Int,
        timeout: Duration
    ) async throws -> Data? {
        try await withDiagnosticPhase("stream-local read channel \(id)") {
            guard maximumBytes > 0 else { throw SSHError.channelFailed }
            let priority = stateMachine.channelPriority(for: .init(kind: .streamLocal, id: id)) ?? .interactive
            let isInteractive = priority == .interactive
            let deadline = ContinuousClock.now.advanced(by: timeout)
            let owner = allocateTransportSendOwner()
            var collected = Data()

            while true {
                await acquireOperation(priority: priority)
                let progress: (eof: Bool, pendingSend: Bool, wait: SessionWaitPlan?)
                do {
                    try checkProgress(deadline: deadline)
                    _ = try resolveChannel(.streamLocal(id))
                    if collected.isEmpty, let pending = takePendingStreamLocalOutput(id: id, maximumBytes: maximumBytes) {
                        releaseOperation()
                        return pending
                    }
                    try await waitForTransportSendAdmission(
                        owner: owner,
                        deadline: deadline,
                        cancellable: true,
                        priority: priority)
                    let session = try requireSession()
                    let channel = try resolveChannel(.streamLocal(id))
                    let remaining = maximumBytes - collected.count
                    if remaining > 0 {
                        let chunk: Data
                        if let pending = takePendingStreamLocalOutput(id: id, maximumBytes: remaining) {
                            chunk = pending
                        } else {
                            chunk = try readAvailableDrainingNoting(
                                channel: channel,
                                stream: 0,
                                maximumBytes: remaining,
                                owner: owner,
                                session: session,
                                failure: channelIOFailure)
                        }
                        if !chunk.isEmpty {
                            if collected.isEmpty {
                                collected = chunk
                            } else {
                                collected.append(chunk)
                            }
                        }
                    }
                    let eof = libssh2_channel_eof(channel) == 1
                        && streamLocalChannels[id]?.pendingOutput.isEmpty == true
                    let pendingSend = transportSendOwner == owner
                    let needsWait = pendingSend || (collected.isEmpty && !eof)
                    progress = (eof, pendingSend, needsWait ? sessionWaitPlan(session) : nil)
                    releaseOperation()
                } catch {
                    await finishStreamLocalReadIfNeeded(
                        id: id, owner: owner, capacity: max(1, maximumBytes - collected.count))
                    if !collected.isEmpty {
                        streamLocalChannels[id]?.pendingOutput = collected + (streamLocalChannels[id]?.pendingOutput ?? Data())
                    }
                    releaseOperation()
                    throw normalize(error)
                }

                if !progress.pendingSend {
                    if !collected.isEmpty { return collected }
                    if progress.eof { return nil }
                }
                if let wait = progress.wait {
                    do {
                        try await awaitSessionProgress(wait, until: deadline, isInteractive: isInteractive)
                    } catch {
                        await acquireOperation(priority: priority)
                        await finishStreamLocalReadIfNeeded(
                            id: id, owner: owner, capacity: max(1, maximumBytes - collected.count))
                        if !collected.isEmpty {
                            streamLocalChannels[id]?.pendingOutput = collected + (streamLocalChannels[id]?.pendingOutput ?? Data())
                        }
                        releaseOperation()
                        throw normalize(error)
                    }
                }
            }
        }
    }

    private func finishStreamLocalReadIfNeeded(id: UInt64, owner: UInt64, capacity: Int) async {
        await finishOwnedSendIfNeeded(owner: owner) {
            guard let channel = try? resolveChannel(.streamLocal(id)) else { return nil }
            let (count, chunk) = rawChannelReadCapturing(
                channel: channel,
                stream: 0,
                maximumBytes: capacity,
                capture: true)
            if let chunk {
                streamLocalChannels[id]?.pendingOutput.append(chunk)
            }
            if count == Int(LIBSSH2_ERROR_EAGAIN) { return LIBSSH2_ERROR_EAGAIN }
            if count >= 0 { return 0 }
            return Int32(clamping: count)
        }
    }

    private func takePendingStreamLocalOutput(id: UInt64, maximumBytes: Int) -> Data? {
        guard var state = streamLocalChannels[id], !state.pendingOutput.isEmpty else { return nil }
        let count = min(maximumBytes, state.pendingOutput.count)
        let data = Data(state.pendingOutput.prefix(count))
        state.pendingOutput.removeFirst(count)
        streamLocalChannels[id] = state
        return data
    }

    func closeStreamLocal(id: UInt64, timeout: Duration) async throws {
        try await withDiagnosticPhase("stream-local close channel \(id)") {
            let deadline = ContinuousClock.now.advanced(by: timeout)
            do {
                try await acquireOperation(until: deadline, cancellable: false)
            } catch {
                invalidateResources()
                throw normalize(error)
            }
            defer { releaseOperation() }

            switch stateMachine.beginStreamLocalClose(id: id, hasSession: session != nil) {
            case .missing:
                streamLocalChannels.removeValue(forKey: id)
                return
            case .removeImmediately:
                streamLocalChannels.removeValue(forKey: id)
                return
            case .alreadyClosing:
                return
            case .cleanAndRemove:
                break
            }
            #if DEBUG
            await holdChannelTeardownForTestingIfNeeded()
            #endif
            do {
                try await cleanChannel(
                    identity: .streamLocal(id),
                    deadline: deadline,
                    cancellable: false,
                    allowClosing: true)
                stateMachine.finishStreamLocalClose(id: id)
                streamLocalChannels.removeValue(forKey: id)
            } catch {
                stateMachine.finishStreamLocalClose(id: id)
                streamLocalChannels.removeValue(forKey: id)
                throw teardownFailure(error)
            }
        }
    }

    func openSFTP(timeout: Duration, interactive: Bool = false) async throws -> SSHSFTPClient {
        try await withDiagnosticPhase("SFTP open") {
            let priority: OperationPriority = interactive ? .interactive : .normal
            await acquireOperation(priority: priority)
            defer { releaseOperation() }

            guard stateMachine.canStartSessionOperation, session != nil else {
                throw SSHError.connectionInvalidated
            }
            let deadline = ContinuousClock.now.advanced(by: timeout)
            var initWasPending = false
            let owner = allocateTransportSendOwner()

            do {
                let openID = try await claimChannelOpenSlot(
                    deadline: deadline,
                    cancellable: true,
                    priority: priority)
                defer { releaseChannelOpenSlot(openID) }
                while true {
                    try checkProgress(deadline: deadline)
                    try await waitForTransportSendAdmission(
                        owner: owner,
                        deadline: deadline,
                        cancellable: true,
                        priority: priority)
                    #if DEBUG
                    if shouldFailNextSFTPInitBeforeEAGAINForTesting {
                        shouldFailNextSFTPInitBeforeEAGAINForTesting = false
                        throw SSHError.sftpUnavailable
                    }
                    #endif
                    let session = try requireSession()
                    if let sftp = libssh2_sftp_init(session) {
                        let disposition = notePacketProducingResult(
                            0,
                            owner: owner,
                            session: session,
                            drain: { Self.rawSFTPInitOnce(session) })
                        applyTransportSendOwnerDisposition(disposition)
                        guard let id = stateMachine.registerSFTPChannel(priority: priority) else {
                            invalidateResources()
                            throw SSHError.connectionInvalidated
                        }
                        sftpClients[id] = SFTPState(handle: sftp)
                        return SSHSFTPClient(id: id, driver: self)
                    }
                    let error = libssh2_session_last_errno(session)
                    let disposition = notePacketProducingResult(
                        error,
                        owner: owner,
                        session: session,
                        drain: { Self.rawSFTPInitOnce(session) })
                    applyTransportSendOwnerDisposition(disposition)
                    if error == LIBSSH2_ERROR_EAGAIN {
                        initWasPending = true
                        try await waitForSessionYielding(session, deadline: deadline, priority: priority)
                    } else if isConnectionLoss(error) {
                        throw SSHError.connectionInvalidated
                    } else {
                        if Self.lastErrorMessage(session) != Self.sftpInitChannelOpenFailure {
                            do {
                                try await releaseFailedSFTPInit(
                                    session, owner: owner, deadline: deadline, priority: priority)
                                initWasPending = false
                            } catch {
                                initWasPending = true
                            }
                        }
                        throw SSHError.sftpUnavailable
                    }
                }
            } catch {
                if transportSendOwner == owner {
                    abandonOwnedSend(owner: owner) {
                        guard let session = self.session else { return nil }
                        return Self.rawSFTPInitOnce(session)
                    }
                }
                let normalized = normalize(error)
                if initWasPending || normalized == .connectionInvalidated {
                    invalidateResources()
                }
                throw normalized
            }
        }
    }

    private static let sftpInitChannelOpenFailure = "Unable to startup channel"

    private func releaseFailedSFTPInit(
        _ session: OpaquePointer,
        owner: UInt64,
        deadline: ContinuousClock.Instant,
        priority: OperationPriority
    ) async throws {
        while true {
            try checkProgress(deadline: deadline)
            try await waitForTransportSendAdmission(
                owner: owner,
                deadline: deadline,
                cancellable: true,
                priority: priority)
            guard try requireSession() == session else { throw SSHError.connectionInvalidated }
            _ = libssh2_session_set_last_error(session, 0, nil)
            if libssh2_sftp_init(session) != nil { throw SSHError.connectionInvalidated }
            let result = libssh2_session_last_errno(session)
            let disposition = notePacketProducingResult(
                result,
                owner: owner,
                session: session,
                drain: { Self.rawSFTPInitOnce(session) })
            applyTransportSendOwnerDisposition(disposition)
            if result == 0 { return }
            guard result == LIBSSH2_ERROR_EAGAIN else { throw SSHError.connectionInvalidated }
            try await waitForSessionYielding(session, deadline: deadline, priority: priority)
        }
    }

    private func sftpPriority(for id: UInt64) -> OperationPriority {
        stateMachine.channelPriority(for: .init(kind: .sftp, id: id)) ?? .normal
    }

    func createSFTPDirectory(
        id: UInt64,
        path: String,
        permissions: UInt32,
        timeout: Duration
    ) async throws {
        try await withDiagnosticPhase("SFTP create directory") {
            guard Self.isValidSFTPPath(path), Self.isValidPermissions(permissions) else {
                throw SSHError.channelFailed
            }
            await acquireOperation(priority: sftpPriority(for: id))
            defer { releaseOperation() }
            let result = try await repeatUntilCompleteHoldingSFTP(
                id: id,
                deadline: ContinuousClock.now.advanced(by: timeout)
            ) { sftp in
                path.withCString { pathPointer in
                    libssh2_sftp_mkdir_ex(
                        sftp,
                        pathPointer,
                        UInt32(path.utf8.count),
                        Int(permissions))
                }
            }
            try checkSFTPResult(result, sftpID: id)
        }
    }

    func sftpAttributes(
        id: UInt64,
        path: String,
        timeout: Duration
    ) async throws -> SSHSFTPAttributes {
        try await withDiagnosticPhase("SFTP attributes") {
            guard Self.isValidSFTPPath(path) else { throw SSHError.channelFailed }
            await acquireOperation(priority: sftpPriority(for: id))
            defer { releaseOperation() }
            var attributes = LIBSSH2_SFTP_ATTRIBUTES()
            let result = try await repeatUntilCompleteHoldingSFTP(
                id: id,
                deadline: ContinuousClock.now.advanced(by: timeout)
            ) { sftp in
                path.withCString { pathPointer in
                    libssh2_sftp_stat_ex(
                        sftp,
                        pathPointer,
                        UInt32(path.utf8.count),
                        Int32(LIBSSH2_SFTP_STAT),
                        &attributes)
                }
            }
            try checkSFTPResult(result, sftpID: id)
            let hasSize = attributes.flags & UInt(LIBSSH2_SFTP_ATTR_SIZE) != 0
            let hasPermissions = attributes.flags & UInt(LIBSSH2_SFTP_ATTR_PERMISSIONS) != 0
            return SSHSFTPAttributes(
                size: hasSize ? attributes.filesize : nil,
                permissions: hasPermissions
                    ? UInt32(truncatingIfNeeded: attributes.permissions) & 0o777
                    : nil)
        }
    }

    func setSFTPPermissions(
        id: UInt64,
        path: String,
        permissions: UInt32,
        timeout: Duration
    ) async throws {
        try await withDiagnosticPhase("SFTP set permissions") {
            guard Self.isValidSFTPPath(path), Self.isValidPermissions(permissions) else {
                throw SSHError.channelFailed
            }
            await acquireOperation(priority: sftpPriority(for: id))
            defer { releaseOperation() }
            var attributes = LIBSSH2_SFTP_ATTRIBUTES()
            attributes.flags = UInt(LIBSSH2_SFTP_ATTR_PERMISSIONS)
            attributes.permissions = UInt(permissions)
            let result = try await repeatUntilCompleteHoldingSFTP(
                id: id,
                deadline: ContinuousClock.now.advanced(by: timeout)
            ) { sftp in
                path.withCString { pathPointer in
                    libssh2_sftp_stat_ex(
                        sftp,
                        pathPointer,
                        UInt32(path.utf8.count),
                        Int32(LIBSSH2_SFTP_SETSTAT),
                        &attributes)
                }
            }
            try checkSFTPResult(result, sftpID: id)
        }
    }

    func readSFTPFileIfPresent(
        id: UInt64,
        path: String,
        timeout: Duration
    ) async throws -> Data? {
        try await withDiagnosticPhase("SFTP read file") {
            guard Self.isValidSFTPPath(path) else { throw SSHError.channelFailed }
            let deadline = ContinuousClock.now.advanced(by: timeout)
            return try await withSFTPUse(id: id, deadline: deadline) {
                guard
                    let fileID = try await openSFTPHandleIfPresent(
                        sftpID: id,
                        path: path,
                        kind: .fileForReading,
                        deadline: deadline)
                else { return nil }

                do {
                    var contents = Data()
                    while let chunk = try await readSFTPFileChunk(
                        sftpID: id,
                        fileID: fileID,
                        deadline: deadline)
                    {
                        contents.append(chunk)
                    }
                    try await closeSFTPFileWithinUse(
                        sftpID: id,
                        fileID: fileID,
                        timeout: timeout)
                    return contents
                } catch {
                    try? await closeSFTPFileWithinUse(
                        sftpID: id,
                        fileID: fileID,
                        timeout: .seconds(2))
                    throw normalize(error)
                }
            }
        }
    }

    /// Reads up to `maxBytes` starting at `offset`, so a follower of a file
    /// that only ever grows can ask for the tail it has not folded yet.
    ///
    /// `length` is the file's own reported size, and `nil` only when the file
    /// is absent — the follower's signal to drop what it had. It is the raw
    /// size rather than the byte count this call happened to read, because a
    /// follower compares it against its own offset to notice that the path now
    /// holds a different, shorter file; reporting the read count instead would
    /// hide exactly that case.
    func readSFTPFileRange(
        id: UInt64,
        path: String,
        offset: UInt64,
        maxBytes: Int,
        bytesInFlight: Int? = nil,
        skipFileSize: Bool = false,
        timeout: Duration
    ) async throws -> SSHSFTPFileSlice {
        guard Self.isValidSFTPPath(path), maxBytes >= 0 else { throw SSHError.channelFailed }
        if maxBytes == 0 {
            do {
                let reportedSize = try await sftpAttributes(id: id, path: path, timeout: timeout).size
                return SSHSFTPFileSlice(data: Data(), length: reportedSize)
            } catch {
                if case SSHError.sftpFailure(let status) = error,
                    status == UInt64(LIBSSH2_FX_NO_SUCH_FILE)
                {
                    return SSHSFTPFileSlice(data: Data(), length: nil)
                }
                throw error
            }
        }

        let deadline = ContinuousClock.now.advanced(by: timeout)
        let result: (data: Data, length: UInt64?)? = try await withSFTPUse(id: id, deadline: deadline) {
            let asked = ContinuousClock.now
            guard
                let fileID = try await openSFTPHandleIfPresent(
                    sftpID: id,
                    path: path,
                    kind: .fileForReading,
                    deadline: deadline)
            else { return nil }
            let roundTrip = asked.duration(to: .now)

            do {
                if offset > 0 {
                    try await seekSFTPFileToStart(sftpID: id, fileID: fileID, offset: offset)
                }
                let (contents, reachedEOF) = try await readSFTPFileBytes(
                    sftpID: id,
                    fileID: fileID,
                    maxBytes: maxBytes,
                    bytesInFlight: bytesInFlight,
                    roundTrip: roundTrip,
                    deadline: deadline)
                let reportedSize: UInt64?
                if reachedEOF, !contents.isEmpty || offset == 0 {
                    reportedSize = offset + UInt64(contents.count)
                } else if skipFileSize {
                    reportedSize = nil
                } else {
                    reportedSize = try await sftpFileSizeWithinUse(
                        sftpID: id,
                        fileID: fileID,
                        deadline: deadline)
                }
                try await closeSFTPFileWithinUse(
                    sftpID: id,
                    fileID: fileID,
                    timeout: timeout)
                return (contents, reportedSize)
            } catch {
                try? await closeSFTPFileWithinUse(
                    sftpID: id,
                    fileID: fileID,
                    timeout: .seconds(2))
                throw normalize(error)
            }
        }
        guard let result else { return SSHSFTPFileSlice(data: Data(), length: nil) }
        return SSHSFTPFileSlice(
            data: result.data,
            length: result.length ?? offset + UInt64(result.data.count))
    }

    func readSFTPFileHeadAndTail(
        id: UInt64,
        path: String,
        headBytes: Int,
        tailBytes: Int,
        expectedSize: UInt64?,
        timeout: Duration
    ) async throws -> SSHSFTPFileHeadAndTail? {
        guard Self.isValidSFTPPath(path), headBytes >= 0, tailBytes >= 0 else { throw SSHError.channelFailed }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        return try await withSFTPUse(id: id, deadline: deadline) {
            let fileID: UInt64?
            do {
                fileID = try await openSFTPHandleIfPresent(
                    sftpID: id,
                    path: path,
                    kind: .fileForReading,
                    deadline: deadline)
            } catch SSHError.sftpFailure(let status) where Self.isMissingPathStatus(status) {
                fileID = nil
            }
            guard let fileID else { return nil }

            do {
                let asked = ContinuousClock.now
                let status = try await sftpFileStatusWithinUse(
                    sftpID: id,
                    fileID: fileID,
                    deadline: deadline)
                let roundTrip = asked.duration(to: .now)
                var head = Data()
                while head.count < headBytes {
                    guard
                        let chunk = try await readSFTPFileChunk(
                            sftpID: id,
                            fileID: fileID,
                            wanted: headBytes - head.count,
                            deadline: deadline)
                    else { break }
                    head.append(chunk.prefix(headBytes - head.count))
                }
                var tail = Data()
                if tailBytes > 0, let size = status.size, expectedSize == nil || expectedSize == size {
                    let wantTail = min(UInt64(tailBytes), size)
                    if size <= UInt64(head.count) {
                        tail = Data(head.prefix(Int(size)).suffix(Int(wantTail)))
                    } else if wantTail > 0 {
                        let tailStart = size - wantTail
                        let tailLimit = Int(wantTail)
                        try await seekSFTPFileToStart(sftpID: id, fileID: fileID, offset: tailStart)
                        tail = try await readSFTPFileBytes(
                            sftpID: id,
                            fileID: fileID,
                            maxBytes: tailLimit,
                            bytesInFlight: tailLimit > Self.pacedSFTPReadLeastBytes ? .max : nil,
                            roundTrip: roundTrip,
                            deadline: deadline
                        ).data
                    }
                }
                try await closeSFTPFileWithinUse(
                    sftpID: id,
                    fileID: fileID,
                    timeout: timeout)
                return SSHSFTPFileHeadAndTail(status: status, head: head, tail: tail)
            } catch {
                try? await closeSFTPFileWithinUse(
                    sftpID: id,
                    fileID: fileID,
                    timeout: .seconds(2))
                throw normalize(error)
            }
        }
    }

    private func sftpFileSizeWithinUse(
        sftpID: UInt64,
        fileID: UInt64,
        deadline: ContinuousClock.Instant
    ) async throws -> UInt64? {
        try await sftpFileStatusWithinUse(
            sftpID: sftpID,
            fileID: fileID,
            deadline: deadline
        ).size
    }

    private func sftpFileStatusWithinUse(
        sftpID: UInt64,
        fileID: UInt64,
        deadline: ContinuousClock.Instant
    ) async throws -> SSHSFTPFileStatus {
        let priority = sftpPriority(for: sftpID)
        await acquireOperation(priority: priority)
        defer { releaseOperation() }
        var attributes = LIBSSH2_SFTP_ATTRIBUTES()
        let owner = allocateTransportSendOwner()
        var isOnSFTP = false
        var abandonedUntil: ContinuousClock.Instant?
        func abandon() {
            abandonedUntil = min(
                deadline,
                ContinuousClock.now.advanced(by: Self.abandonedChannelOpenBudget))
        }
        func drive() -> Int32? {
            guard let file = sftpClients[sftpID]?.files[fileID] else { return nil }
            return libssh2_sftp_fstat_ex(file, &attributes, 0)
        }
        while true {
            if isOnSFTP, abandonedUntil == nil, Task.isCancelled { abandon() }
            if let abandonedUntil {
                if ContinuousClock.now >= abandonedUntil {
                    await finishOwnedSendIfNeeded(owner: owner, drive: drive)
                    await retireDesyncedSFTPClient(id: sftpID)
                    throw SSHError.channelFailed
                }
            } else {
                do {
                    try await checkProgressFinishingOwnedSend(
                        owner: owner, deadline: deadline, cancellable: true, drive: drive)
                } catch {
                    if isOnSFTP {
                        await retireDesyncedSFTPClient(id: sftpID)
                    }
                    throw error
                }
            }
            do {
                try await waitForTransportSendAdmission(
                    owner: owner,
                    deadline: abandonedUntil ?? deadline,
                    cancellable: abandonedUntil == nil,
                    priority: priority)
            } catch {
                if isOnSFTP, abandonedUntil == nil, error as? SSHError == .cancelled {
                    abandon()
                    continue
                }
                await finishOwnedSendIfNeeded(owner: owner, drive: drive)
                if abandonedUntil != nil {
                    await retireDesyncedSFTPClient(id: sftpID)
                    throw SSHError.channelFailed
                }
                if isOnSFTP {
                    await retireDesyncedSFTPClient(id: sftpID)
                }
                throw error
            }
            guard let state = sftpClients[sftpID], let file = state.files[fileID] else {
                if transportSendOwner == owner { invalidateResources() }
                throw missingSFTPResource
            }
            let session = try requireSession()
            let code = libssh2_sftp_fstat_ex(file, &attributes, 0)
            let disposition = notePacketProducingResult(
                code,
                owner: owner,
                session: session,
                drain: {
                    var scratch = LIBSSH2_SFTP_ATTRIBUTES()
                    return libssh2_sftp_fstat_ex(file, &scratch, 0)
                })
            if code != LIBSSH2_ERROR_EAGAIN {
                applyTransportSendOwnerDisposition(disposition)
                if abandonedUntil != nil {
                    if disposition == .invalidate { invalidateResources(); throw SSHError.connectionInvalidated }
                    throw SSHError.cancelled
                }
                try checkSFTPResult(PacketOperationResult(code: code, disposition: disposition), sftpID: sftpID)
                return Self.fileStatus(of: attributes)
            }
            isOnSFTP = true
            do {
                try await waitForSessionYielding(
                    session,
                    deadline: abandonedUntil ?? deadline,
                    cancellable: abandonedUntil == nil,
                    priority: priority)
            } catch {
                if abandonedUntil == nil, error as? SSHError == .cancelled {
                    abandon()
                    continue
                }
                await finishOwnedSendIfNeeded(owner: owner, drive: drive)
                await retireDesyncedSFTPClient(id: sftpID)
                if abandonedUntil != nil {
                    throw SSHError.channelFailed
                }
                throw error
            }
        }
    }

    private func retireDesyncedSFTPClient(id: UInt64) async {
        _ = stateMachine.removeSFTPChannel(id: id)
        guard let state = sftpClients.removeValue(forKey: id) else { return }
        guard valid, session != nil else { return }
        let deadline = ContinuousClock.now.advanced(by: Self.nonExecCleanupBudget)
        for file in state.files.values {
            guard valid, session != nil else { return }
            do {
                let result = try await repeatUntilComplete(
                    deadline: deadline,
                    cancellable: false,
                    yieldingOperation: true,
                    priority: .interactive
                ) {
                    libssh2_sftp_close_handle(file)
                }
                if result != 0, isConnectionLoss(result) {
                    invalidateResources()
                    return
                }
            } catch {
                if normalize(error) == .connectionInvalidated {
                    invalidateResources()
                    return
                }
            }
        }
        guard valid, session != nil else { return }
        let shutdownDeadline = max(deadline, ContinuousClock.now.advanced(by: Self.nonExecCleanupBudget))
        do {
            let result = try await repeatUntilComplete(
                deadline: shutdownDeadline,
                cancellable: false,
                yieldingOperation: true,
                priority: .interactive
            ) {
                libssh2_sftp_shutdown(state.handle)
            }
            if result != 0 {
                invalidateResources()
            }
        } catch {
            invalidateResources()
        }
    }

    private func closeAbandonedSFTPHandle(
        _ file: OpaquePointer,
        sftpID: UInt64
    ) async {
        guard valid, session != nil else { return }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        do {
            let result = try await repeatUntilComplete(
                deadline: deadline,
                cancellable: false,
                yieldingOperation: true
            ) {
                libssh2_sftp_close_handle(file)
            }
            if result != 0 {
                if isConnectionLoss(result) {
                    invalidateResources()
                } else {
                    await retireDesyncedSFTPClient(id: sftpID)
                }
            }
        } catch {
            if normalize(error) == .connectionInvalidated {
                invalidateResources()
            } else {
                await retireDesyncedSFTPClient(id: sftpID)
            }
        }
    }

    /// Moves an open read handle to `offset`. Local to the handle — the next
    /// read is what travels — so it takes no send admission of its own.
    private func seekSFTPFileToStart(
        sftpID: UInt64,
        fileID: UInt64,
        offset: UInt64
    ) async throws {
        await acquireOperation(priority: sftpPriority(for: sftpID))
        defer { releaseOperation() }
        guard valid, let state = sftpClients[sftpID], let file = state.files[fileID] else {
            throw missingSFTPResource
        }
        libssh2_sftp_seek64(file, offset)
    }

    private enum SFTPOpenKind {
        case fileForReading
        case directory
    }

    private func openSFTPHandleIfPresent(
        sftpID: UInt64,
        path: String,
        kind: SFTPOpenKind,
        deadline: ContinuousClock.Instant
    ) async throws -> UInt64? {
        let priority = sftpPriority(for: sftpID)
        await acquireOperation(priority: priority)
        defer { releaseOperation() }
        guard valid, session != nil, sftpClients[sftpID]?.handle != nil else {
            throw missingSFTPResource
        }
        let (flags, openType): (UInt, Int32) =
            switch kind {
            case .fileForReading: (UInt(LIBSSH2_FXF_READ), Int32(LIBSSH2_SFTP_OPENFILE))
            case .directory: (0, Int32(LIBSSH2_SFTP_OPENDIR))
            }
        let owner = allocateTransportSendOwner()
        var isOnSFTP = false
        var completed = false
        var abandonedUntil: ContinuousClock.Instant?
        var abandonedHandle: OpaquePointer?
        func abandon() {
            abandonedUntil = min(
                deadline,
                ContinuousClock.now.advanced(by: Self.abandonedChannelOpenBudget))
        }
        func drive() -> Int32? {
            guard let session = self.session, let sftp = sftpClients[sftpID]?.handle else {
                return nil
            }
            if let opened = path.withCString({ pathPointer in
                libssh2_sftp_open_ex(
                    sftp,
                    pathPointer,
                    UInt32(path.utf8.count),
                    flags,
                    0,
                    openType)
            }) {
                abandonedHandle = opened
                return 0
            }
            return libssh2_session_last_errno(session)
        }

        do {
            while true {
                if isOnSFTP, abandonedUntil == nil, Task.isCancelled { abandon() }
                if let abandonedUntil {
                    if ContinuousClock.now >= abandonedUntil {
                        throw SSHError.channelFailed
                    }
                } else {
                    try checkProgress(deadline: deadline)
                }
                do {
                    try await waitForTransportSendAdmission(
                        owner: owner,
                        deadline: abandonedUntil ?? deadline,
                        cancellable: abandonedUntil == nil,
                        priority: priority)
                } catch {
                    if isOnSFTP, abandonedUntil == nil, error as? SSHError == .cancelled {
                        abandon()
                        continue
                    }
                    if abandonedUntil != nil {
                        throw SSHError.channelFailed
                    }
                    throw error
                }
                let session = try requireSession()
                guard let sftp = sftpClients[sftpID]?.handle else {
                    throw missingSFTPResource
                }
                let drain: () -> Int32? = {
                    Self.rawSFTPOpenOnce(
                        session: session,
                        sftp: sftp,
                        path: path,
                        flags: flags,
                        permissions: 0,
                        openType: openType)
                }
                let file = path.withCString { pathPointer in
                    libssh2_sftp_open_ex(
                        sftp,
                        pathPointer,
                        UInt32(path.utf8.count),
                        flags,
                        0,
                        openType)
                }
                if let file {
                    completed = true
                    let disposition = notePacketProducingResult(
                        0,
                        owner: owner,
                        session: session,
                        drain: drain)
                    applyTransportSendOwnerDisposition(disposition)
                    if abandonedUntil != nil {
                        await closeAbandonedSFTPHandle(file, sftpID: sftpID)
                        throw SSHError.cancelled
                    }
                    nextSFTPFileID &+= 1
                    let fileID = nextSFTPFileID
                    sftpClients[sftpID]?.files[fileID] = file
                    return fileID
                }

                let error = libssh2_session_last_errno(session)
                let disposition = notePacketProducingResult(
                    error,
                    owner: owner,
                    session: session,
                    drain: drain)
                if error == LIBSSH2_ERROR_EAGAIN {
                    isOnSFTP = true
                    do {
                        try await waitForSessionYielding(
                            session,
                            deadline: abandonedUntil ?? deadline,
                            cancellable: abandonedUntil == nil,
                            priority: priority)
                    } catch {
                        if abandonedUntil == nil, error as? SSHError == .cancelled {
                            abandon()
                            continue
                        }
                        if abandonedUntil != nil {
                            throw SSHError.channelFailed
                        }
                        throw error
                    }
                    continue
                }
                if isConnectionLoss(error) {
                    invalidateResources()
                    throw SSHError.connectionInvalidated
                }
                completed = true
                let status = Self.serverSFTPStatus(
                    code: error, lastError: { UInt64(libssh2_sftp_last_error(sftp)) })
                applyTransportSendOwnerDisposition(disposition)
                if disposition == .invalidate { throw SSHError.connectionInvalidated }
                if abandonedUntil != nil { throw SSHError.cancelled }
                guard let status else { throw SSHError.channelFailed }
                if status == UInt64(LIBSSH2_FX_NO_SUCH_FILE) { return nil }
                throw SSHError.sftpFailure(status: status)
            }
        } catch {
            if transportSendOwner == owner {
                await finishOwnedSendIfNeeded(owner: owner, drive: drive)
            }
            if let handle = abandonedHandle {
                abandonedHandle = nil
                await closeAbandonedSFTPHandle(handle, sftpID: sftpID)
            }
            if isOnSFTP, !completed, valid {
                await retireDesyncedSFTPClient(id: sftpID)
            }
            throw error
        }
    }

    /// The most one read hands libssh2 to fill.
    static let maximumSFTPReadBufferBytes = 256 * 1_024
    /// The least: under it a range's last bytes would come a few at a time.
    static let minimumSFTPReadBufferBytes = 1_024

    /// The buffer for one read of a file that `wanted` more bytes are asked
    /// of; nil reads to the file's end.
    ///
    /// libssh2 reads ahead. Every call asks the server for whatever brings
    /// the bytes requested and not yet handed over up to four buffers, wanted
    /// or not. A full buffer on each call of a ranged read therefore had the
    /// server send up to 256 KiB past the range, which crossed the link to be
    /// dropped: a read from the middle of a long file cost twice its size. A
    /// quarter of what is still wanted makes the first call request the whole
    /// range at once and the calls after it request nothing past its end, bar
    /// the last request's rounding, which is less than one buffer.
    static func sftpReadBufferBytes(wanted: Int?) -> Int {
        guard let wanted else { return maximumSFTPReadBufferBytes }
        return min(maximumSFTPReadBufferBytes, max(minimumSFTPReadBufferBytes, wanted / 4))
    }

    static let pacedSFTPReadTime: Duration = .seconds(2)
    static let pacedSFTPReadFirstBytes = 64 * 1_024
    static let pacedSFTPReadLeastBytes = 256 * 1_024
    static let pacedSFTPReadMostInFlight = 256 * 1_024
    static let measuredSFTPReadQueueTime: Duration = .milliseconds(15)

    private func readSFTPFileBytes(
        sftpID: UInt64,
        fileID: UInt64,
        maxBytes: Int,
        bytesInFlight: Int?,
        roundTrip: Duration,
        deadline: ContinuousClock.Instant
    ) async throws -> (data: Data, reachedEOF: Bool) {
        var contents = Data()
        var limit = maxBytes
        var bytesInFlight = bytesInFlight
        if bytesInFlight != nil, isSFTPWaitedFor(sftpID) {
            limit = min(limit, Self.pacedSFTPReadLeastBytes)
            bytesInFlight = nil
        }
        let cutoff = ContinuousClock.now.advanced(by: Self.pacedSFTPReadTime)
        var first: (bytes: Int, arrival: ContinuousClock.Instant)?
        var measured: Int?
        while contents.count < limit {
            var wanted = limit - contents.count
            if let bytesInFlight {
                let most = min(bytesInFlight, Self.pacedSFTPReadMostInFlight)
                let window =
                    bytesInFlight == .max
                    ? measured ?? Self.pacedSFTPReadLeastBytes - contents.count
                    : min(most, contents.count + max(most / 4, Self.pacedSFTPReadFirstBytes))
                if isSFTPWaitedFor(sftpID) || ContinuousClock.now >= cutoff {
                    limit = min(limit, max(contents.count + window, Self.pacedSFTPReadLeastBytes))
                }
                wanted = min(limit - contents.count, window)
            }
            guard
                let chunk = try await readSFTPFileChunk(
                    sftpID: sftpID,
                    fileID: fileID,
                    wanted: wanted,
                    deadline: deadline)
            else { return (contents, true) }
            contents.append(chunk.prefix(limit - contents.count))
            guard bytesInFlight == .max, contents.count <= Self.pacedSFTPReadLeastBytes else { continue }
            if let first, contents.count >= Self.pacedSFTPReadLeastBytes / 2 {
                let carrying = max(first.arrival.duration(to: .now), .microseconds(1))
                let filling =
                    Double(contents.count - first.bytes)
                    * ((roundTrip + Self.measuredSFTPReadQueueTime) / carrying)
                measured = max(
                    Self.pacedSFTPReadFirstBytes, Int(min(filling, Double(Self.pacedSFTPReadMostInFlight))))
            }
            first = first ?? (contents.count, .now)
        }
        return (contents, false)
    }

    private func isSFTPWaitedFor(_ id: UInt64) -> Bool {
        stateMachine.sftpIdleWaiters.contains { $0.sftpID == id }
    }

    private func readSFTPFileChunk(
        sftpID: UInt64,
        fileID: UInt64,
        wanted: Int? = nil,
        deadline: ContinuousClock.Instant
    ) async throws -> Data? {
        let priority = sftpPriority(for: sftpID)
        let isInteractive = priority == .interactive
        let bufferBytes = Self.sftpReadBufferBytes(wanted: wanted)
        let owner = allocateTransportSendOwner()

        while true {
            await acquireOperation(priority: priority)
            let progress: (data: Data, reachedEOF: Bool, wait: SessionWaitPlan?)
            do {
                try checkProgress(deadline: deadline)
                try await waitForTransportSendAdmission(
                    owner: owner,
                    deadline: deadline,
                    cancellable: true,
                    priority: priority)
                guard
                    valid,
                    let session,
                    let state = sftpClients[sftpID],
                    let file = state.files[fileID]
                else {
                    throw missingSFTPResource
                }
                let (read, chunk) = rawSFTPReadCapturing(file: file, maximumBytes: bufferBytes)
                let disposition = notePacketProducingWriteLazy(
                    read,
                    owner: owner,
                    session: session,
                    makeDrain: { { Self.rawSFTPReadOnce(file) } })
                if read < 0, read != Int(LIBSSH2_ERROR_EAGAIN) {
                    let mappedError = mappedSFTPError(
                        sftp: state.handle,
                        code: Int32(read))
                    applyTransportSendOwnerDisposition(disposition)
                    throw mappedError
                }
                applyTransportSendOwnerDisposition(disposition)
                let needsWait = chunk.isEmpty && read != 0
                progress = (
                    chunk,
                    read == 0,
                    needsWait ? sessionWaitPlan(session) : nil)
                releaseOperation()
            } catch {
                let normalized = normalize(error)
                if normalized == .connectionInvalidated { invalidateResources() }
                await finishOwnedSendIfNeeded(owner: owner) {
                    readSFTPOnce(sftpID: sftpID, fileID: fileID)
                }
                releaseOperation()
                throw normalized
            }

            if !progress.data.isEmpty { return progress.data }
            if progress.reachedEOF { return nil }
            if let wait = progress.wait {
                do {
                    try await awaitSessionProgress(wait, until: deadline, isInteractive: isInteractive)
                } catch {
                    let normalized = normalize(error)
                    if normalized == .connectionInvalidated { invalidateResources() }
                    await acquireOperation(priority: priority)
                    await finishOwnedSendIfNeeded(owner: owner) {
                        readSFTPOnce(sftpID: sftpID, fileID: fileID)
                    }
                    releaseOperation()
                    throw normalized
                }
            }
        }
    }

    /// Lists the directories directly inside one remote directory, sorted by
    /// name. Regular files are dropped, `.` and `..` are dropped, and the
    /// result is capped at `SSHSFTPDirectoryListing.maximumEntries` with
    /// `truncated` set when more directories exist. A missing directory
    /// surfaces as `SSHError.sftpFailure`; every other failure maps the same
    /// way file-operation failures do.
    func listSFTPDirectories(
        id: UInt64,
        path: String,
        timeout: Duration
    ) async throws -> SSHSFTPDirectoryListing {
        try await withDiagnosticPhase("SFTP list directories") {
            guard Self.isValidSFTPPath(path) else { throw SSHError.channelFailed }
            let deadline = ContinuousClock.now.advanced(by: timeout)
            return try await withSFTPUse(id: id, deadline: deadline) {
                guard
                    let dirID = try await openSFTPHandleIfPresent(
                        sftpID: id,
                        path: path,
                        kind: .directory,
                        deadline: deadline)
                else {
                    throw SSHError.sftpFailure(
                        status: UInt64(LIBSSH2_FX_NO_SUCH_FILE))
                }
                do {
                    var rawEntries: [(name: String, isDirectory: Bool)] = []
                    while let entry = try await readSFTPDirEntry(
                        sftpID: id,
                        fileID: dirID,
                        deadline: deadline)
                    {
                        rawEntries.append((entry.name, entry.isDirectory))
                    }
                    try await closeSFTPFileWithinUse(
                        sftpID: id,
                        fileID: dirID,
                        timeout: timeout)
                    return SSHSFTPDirectoryListing(rawEntries: rawEntries)
                } catch {
                    try? await closeSFTPFileWithinUse(
                        sftpID: id,
                        fileID: dirID,
                        timeout: .seconds(2))
                    throw normalize(error)
                }
            }
        }
    }

    /// Stats one path: STAT follows a symlink, LSTAT reports the link itself.
    /// A missing path (`NO_SUCH_FILE` or `NO_SUCH_PATH`) is the expected nil
    /// case; every other SFTP status surfaces as a path-free
    /// `SSHError.sftpFailure`.
    func sftpFileStatus(
        id: UInt64,
        path: String,
        followSymlinks: Bool,
        timeout: Duration
    ) async throws -> SSHSFTPFileStatus? {
        try await withDiagnosticPhase("SFTP file status") {
            guard Self.isValidSFTPPath(path) else { throw SSHError.channelFailed }
            await acquireOperation(priority: sftpPriority(for: id))
            defer { releaseOperation() }
            var attributes = LIBSSH2_SFTP_ATTRIBUTES()
            let statType = Int32(followSymlinks ? LIBSSH2_SFTP_STAT : LIBSSH2_SFTP_LSTAT)
            let result = try await repeatUntilCompleteHoldingSFTP(
                id: id,
                deadline: ContinuousClock.now.advanced(by: timeout)
            ) { sftp in
                path.withCString { pathPointer in
                    libssh2_sftp_stat_ex(
                        sftp,
                        pathPointer,
                        UInt32(path.utf8.count),
                        statType,
                        &attributes)
                }
            }
            do {
                try checkSFTPResult(result, sftpID: id)
            } catch SSHError.sftpFailure(let status) where Self.isMissingPathStatus(status) {
                return nil
            }
            return Self.fileStatus(of: attributes)
        }
    }

    /// Lists the entries of one directory that match `query`, with the
    /// attributes readdir reported for each. A missing directory is nil.
    ///
    /// Names are decoded into a 1 KiB buffer without the `ls -l` long entry,
    /// which libssh2 permits; a batch the client still cannot decode loses
    /// only that batch, so the listing reports `scanIncomplete` instead of
    /// failing whole.
    func listSFTPEntries(
        id: UInt64,
        path: String,
        query: SSHSFTPEntryQuery,
        timeout: Duration
    ) async throws -> SSHSFTPEntryListing? {
        try await withDiagnosticPhase("SFTP list entries") {
            guard Self.isValidSFTPPath(path) else { throw SSHError.channelFailed }
            let deadline = ContinuousClock.now.advanced(by: timeout)
            return try await withSFTPUse(id: id, deadline: deadline) {
                let opened: UInt64?
                do {
                    opened = try await openSFTPHandleIfPresent(
                        sftpID: id,
                        path: path,
                        kind: .directory,
                        deadline: deadline)
                } catch SSHError.sftpFailure(let status) where Self.isMissingPathStatus(status) {
                    opened = nil
                }
                guard let dirID = opened else { return nil }
                do {
                    var matches: [SSHSFTPEntry] = []
                    var truncated = false
                    let trimThreshold =
                        query.maximumEntries <= Int.max / 2 ? query.maximumEntries * 2 : Int.max
                    var scanned = 0
                    var lostBatches = 0
                    var incomplete = false
                    scan: while true {
                        switch try await readSFTPEntry(
                            sftpID: id,
                            fileID: dirID,
                            deadline: deadline)
                        {
                        case .end:
                            break scan
                        case .lostBatch:
                            incomplete = true
                            lostBatches += 1
                            if lostBatches >= Self.maximumLostReaddirBatches { break scan }
                        case .entry(let entry):
                            scanned += 1
                            if query.matches(entry) {
                                matches.append(entry)
                                if matches.count >= trimThreshold {
                                    matches.sort(by: query.sortOrder.isOrderedBefore)
                                    matches.removeSubrange(query.maximumEntries...)
                                    truncated = true
                                }
                            }
                            if scanned >= query.maximumScanned {
                                incomplete = true
                                break scan
                            }
                        }
                    }
                    try await closeSFTPFileWithinUse(
                        sftpID: id,
                        fileID: dirID,
                        timeout: timeout)
                    matches.sort(by: query.sortOrder.isOrderedBefore)
                    let isTruncated = truncated || matches.count > query.maximumEntries
                    return SSHSFTPEntryListing(
                        entries: Array(matches.prefix(query.maximumEntries)),
                        truncated: isTruncated,
                        scanIncomplete: incomplete)
                } catch {
                    try? await closeSFTPFileWithinUse(
                        sftpID: id,
                        fileID: dirID,
                        timeout: .seconds(2))
                    throw normalize(error)
                }
            }
        }
    }

    private static let maximumLostReaddirBatches = 64

    private enum ReaddirStep {
        case entry(SSHSFTPEntry)
        case lostBatch
        case end
    }

    /// Reads one readdir entry with its attributes for `listSFTPEntries`.
    private func readSFTPEntry(
        sftpID: UInt64,
        fileID: UInt64,
        deadline: ContinuousClock.Instant
    ) async throws -> ReaddirStep {
        var nameBuffer = [CChar](repeating: 0, count: 1_024)
        var attributes = LIBSSH2_SFTP_ATTRIBUTES()
        let read = try await readSFTPDirectory(
            sftpID: sftpID,
            fileID: fileID,
            deadline: deadline
        ) { dir in
            nameBuffer.withUnsafeMutableBufferPointer { namePointer in
                withUnsafeMutablePointer(to: &attributes) { attributesPointer in
                    libssh2_sftp_readdir_ex(
                        dir,
                        namePointer.baseAddress,
                        namePointer.count,
                        nil,
                        0,
                        attributesPointer)
                }
            }
        }
        switch read {
        case .undecodableBatch:
            // libssh2 could not decode a name in the current batch and
            // dropped the rest of it; the next call asks for a new one.
            return .lostBatch
        case .name(let length):
            if length == 0 { return .end }
            let nameData = Data(nameBuffer.prefix(Int(length)).map { UInt8(bitPattern: $0) })
            let name =
                String(data: nameData, encoding: .utf8)
                ?? String(decoding: nameData, as: UTF8.self)
            return .entry(SSHSFTPEntry(name: name, status: Self.fileStatus(of: attributes)))
        }
    }

    private static func fileStatus(of attributes: LIBSSH2_SFTP_ATTRIBUTES) -> SSHSFTPFileStatus {
        let flags = attributes.flags
        return SSHSFTPFileStatus(
            permissions: flags & UInt(LIBSSH2_SFTP_ATTR_PERMISSIONS) != 0
                ? attributes.permissions : nil,
            size: flags & UInt(LIBSSH2_SFTP_ATTR_SIZE) != 0 ? attributes.filesize : nil,
            modificationTime: flags & UInt(LIBSSH2_SFTP_ATTR_ACMODTIME) != 0
                ? attributes.mtime : nil)
    }

    private static func isMissingPathStatus(_ status: UInt64) -> Bool {
        status == UInt64(LIBSSH2_FX_NO_SUCH_FILE) || status == UInt64(LIBSSH2_FX_NO_SUCH_PATH)
    }

    private enum SFTPDirectoryRead {
        case name(length: Int32)
        case undecodableBatch(status: UInt64)
    }

    private func readSFTPDirectory(
        sftpID: UInt64,
        fileID: UInt64,
        deadline: ContinuousClock.Instant,
        _ readdir: @escaping (OpaquePointer) -> Int32
    ) async throws -> SFTPDirectoryRead {
        let priority = sftpPriority(for: sftpID)
        await acquireOperation(priority: priority)
        defer { releaseOperation() }
        let owner = allocateTransportSendOwner()
        var isOnSFTP = false
        var completed = false
        var abandonedUntil: ContinuousClock.Instant?
        func abandon() {
            abandonedUntil = min(
                deadline,
                ContinuousClock.now.advanced(by: Self.abandonedChannelOpenBudget))
        }
        func drive() -> Int32? {
            guard let dir = sftpClients[sftpID]?.files[fileID] else { return nil }
            return readdir(dir)
        }

        do {
            while true {
                if isOnSFTP, abandonedUntil == nil, Task.isCancelled { abandon() }
                if let abandonedUntil {
                    if ContinuousClock.now >= abandonedUntil {
                        throw SSHError.channelFailed
                    }
                } else {
                    try checkProgress(deadline: deadline)
                }
                do {
                    try await waitForTransportSendAdmission(
                        owner: owner,
                        deadline: abandonedUntil ?? deadline,
                        cancellable: abandonedUntil == nil,
                        priority: priority)
                } catch {
                    if isOnSFTP, abandonedUntil == nil, error as? SSHError == .cancelled {
                        abandon()
                        continue
                    }
                    if abandonedUntil != nil {
                        throw SSHError.channelFailed
                    }
                    throw error
                }
                let session = try requireSession()
                guard
                    let state = sftpClients[sftpID],
                    let dir = state.files[fileID]
                else {
                    throw missingSFTPResource
                }
                let count = readdir(dir)
                let disposition = notePacketProducingResult(
                    count,
                    owner: owner,
                    session: session,
                    drain: { readdir(dir) })
                if count == LIBSSH2_ERROR_EAGAIN {
                    isOnSFTP = true
                    do {
                        try await waitForSessionYielding(
                            session,
                            deadline: abandonedUntil ?? deadline,
                            cancellable: abandonedUntil == nil,
                            priority: priority)
                    } catch {
                        if abandonedUntil == nil, error as? SSHError == .cancelled {
                            abandon()
                            continue
                        }
                        if abandonedUntil != nil {
                            throw SSHError.channelFailed
                        }
                        throw error
                    }
                    continue
                }
                if count < 0, isConnectionLoss(libssh2_session_last_errno(session)) {
                    invalidateResources()
                    throw SSHError.connectionInvalidated
                }
                completed = true
                applyTransportSendOwnerDisposition(disposition)
                if disposition == .invalidate { throw SSHError.connectionInvalidated }
                if abandonedUntil != nil { throw SSHError.cancelled }
                if count >= 0 { return .name(length: count) }
                let lastError = UInt64(libssh2_sftp_last_error(state.handle))
                if count == LIBSSH2_ERROR_PROTO { return .undecodableBatch(status: lastError) }
                guard let status = Self.serverSFTPStatus(code: count, lastError: { lastError }) else {
                    throw SSHError.channelFailed
                }
                throw SSHError.sftpFailure(status: status)
            }
        } catch {
            if transportSendOwner == owner {
                await finishOwnedSendIfNeeded(owner: owner, drive: drive)
            }
            if isOnSFTP, !completed, valid {
                await retireDesyncedSFTPClient(id: sftpID)
            }
            throw error
        }
    }

    /// Reads one readdir entry from an open directory handle. Returns `nil`
    /// at end of directory.
    private func readSFTPDirEntry(
        sftpID: UInt64,
        fileID: UInt64,
        deadline: ContinuousClock.Instant
    ) async throws -> SSHSFTPDirectoryEntry? {
        var nameBuffer = [CChar](repeating: 0, count: 512)
        var longBuffer = [CChar](repeating: 0, count: 512)
        var attributes = LIBSSH2_SFTP_ATTRIBUTES()
        let read = try await readSFTPDirectory(
            sftpID: sftpID,
            fileID: fileID,
            deadline: deadline
        ) { dir in
            nameBuffer.withUnsafeMutableBufferPointer { namePointer in
                longBuffer.withUnsafeMutableBufferPointer { longPointer in
                    withUnsafeMutablePointer(to: &attributes) { attributesPointer in
                        libssh2_sftp_readdir_ex(
                            dir,
                            namePointer.baseAddress,
                            namePointer.count,
                            longPointer.baseAddress,
                            longPointer.count,
                            attributesPointer)
                    }
                }
            }
        }
        switch read {
        case .undecodableBatch(let status):
            throw SSHError.sftpFailure(status: status)
        case .name(let length):
            if length == 0 { return nil }
            let nameData = Data(nameBuffer.prefix(Int(length)).map { UInt8(bitPattern: $0) })
            let name =
                String(data: nameData, encoding: .utf8)
                ?? String(decoding: nameData, as: UTF8.self)
            return SSHSFTPDirectoryEntry(
                name: name,
                isDirectory: isSFTPDirectory(
                    attributes: attributes,
                    longEntry: longBuffer))
        }
    }

    /// Directory test for one readdir entry. SFTP servers normally fill in
    /// the permissions bits; when they do not, fall back to the `ls -l`
    /// style long entry, whose first character is `d` for directories.
    private func isSFTPDirectory(
        attributes: LIBSSH2_SFTP_ATTRIBUTES,
        longEntry: [CChar]
    ) -> Bool {
        if attributes.flags & UInt(LIBSSH2_SFTP_ATTR_PERMISSIONS) != 0 {
            return attributes.permissions & UInt(LIBSSH2_SFTP_S_IFMT)
                == UInt(LIBSSH2_SFTP_S_IFDIR)
        }
        return longEntry.first == CChar(UInt8(ascii: "d"))
    }

    func openSFTPFileForWriting(
        sftpID: UInt64,
        path: String,
        permissions: UInt32,
        timeout: Duration
    ) async throws -> SSHSFTPFile {
        try await withDiagnosticPhase("SFTP open file") {
            guard Self.isValidSFTPPath(path), Self.isValidPermissions(permissions) else {
                throw SSHError.channelFailed
            }
            let priority = sftpPriority(for: sftpID)
            await acquireOperation(priority: priority)
            defer { releaseOperation() }
            let deadline = ContinuousClock.now.advanced(by: timeout)
            guard valid, session != nil, sftpClients[sftpID]?.handle != nil else {
                throw missingSFTPResource
            }
            try await waitUntilSFTPIdle(
                id: sftpID,
                deadline: deadline,
                cancellable: true)
            try beginSFTPUse(sftpID)
            defer { endSFTPUse(sftpID) }
            let flags = UInt(
                LIBSSH2_FXF_WRITE | LIBSSH2_FXF_CREAT | LIBSSH2_FXF_TRUNC | LIBSSH2_FXF_EXCL)
            let owner = allocateTransportSendOwner()
            var isOnSFTP = false
            var completed = false
            var abandonedUntil: ContinuousClock.Instant?
            var abandonedHandle: OpaquePointer?
            func abandon() {
                abandonedUntil = min(
                    deadline,
                    ContinuousClock.now.advanced(by: Self.abandonedChannelOpenBudget))
            }
            func drive() -> Int32? {
                guard let session = self.session, let sftp = sftpClients[sftpID]?.handle else {
                    return nil
                }
                if let opened = path.withCString({ pathPointer in
                    libssh2_sftp_open_ex(
                        sftp,
                        pathPointer,
                        UInt32(path.utf8.count),
                        flags,
                        Int(permissions),
                        Int32(LIBSSH2_SFTP_OPENFILE))
                }) {
                    abandonedHandle = opened
                    return 0
                }
                return libssh2_session_last_errno(session)
            }

            do {
                while true {
                    if isOnSFTP, abandonedUntil == nil, Task.isCancelled { abandon() }
                    if let abandonedUntil {
                        if ContinuousClock.now >= abandonedUntil {
                            throw SSHError.channelFailed
                        }
                    } else {
                        try checkProgress(deadline: deadline)
                    }
                    do {
                        try await waitForTransportSendAdmission(
                            owner: owner,
                            deadline: abandonedUntil ?? deadline,
                            cancellable: abandonedUntil == nil,
                            priority: priority)
                    } catch {
                        if isOnSFTP, abandonedUntil == nil, error as? SSHError == .cancelled {
                            abandon()
                            continue
                        }
                        if abandonedUntil != nil {
                            throw SSHError.channelFailed
                        }
                        throw error
                    }
                    let session = try requireSession()
                    guard let sftp = sftpClients[sftpID]?.handle else {
                        throw missingSFTPResource
                    }
                    let drain: () -> Int32? = {
                        Self.rawSFTPOpenOnce(
                            session: session,
                            sftp: sftp,
                            path: path,
                            flags: flags,
                            permissions: Int(permissions),
                            openType: Int32(LIBSSH2_SFTP_OPENFILE))
                    }
                    let file = path.withCString { pathPointer in
                        libssh2_sftp_open_ex(
                            sftp,
                            pathPointer,
                            UInt32(path.utf8.count),
                            flags,
                            Int(permissions),
                            Int32(LIBSSH2_SFTP_OPENFILE))
                    }
                    if let file {
                        completed = true
                        let disposition = notePacketProducingResult(
                            0,
                            owner: owner,
                            session: session,
                            drain: drain)
                        applyTransportSendOwnerDisposition(disposition)
                        if abandonedUntil != nil {
                            await closeAbandonedSFTPHandle(file, sftpID: sftpID)
                            throw SSHError.cancelled
                        }
                        nextSFTPFileID &+= 1
                        let fileID = nextSFTPFileID
                        sftpClients[sftpID]?.files[fileID] = file
                        return SSHSFTPFile(sftpID: sftpID, fileID: fileID, driver: self)
                    }
                    let error = libssh2_session_last_errno(session)
                    let disposition = notePacketProducingResult(
                        error,
                        owner: owner,
                        session: session,
                        drain: drain)
                    if error == LIBSSH2_ERROR_EAGAIN {
                        isOnSFTP = true
                        do {
                            try await waitForSessionYielding(
                                session,
                                deadline: abandonedUntil ?? deadline,
                                cancellable: abandonedUntil == nil,
                                priority: priority)
                        } catch {
                            if abandonedUntil == nil, error as? SSHError == .cancelled {
                                abandon()
                                continue
                            }
                            if abandonedUntil != nil {
                                throw SSHError.channelFailed
                            }
                            throw error
                        }
                        continue
                    }
                    completed = true
                    let mappedError = mappedSFTPError(sftp: sftp, code: error)
                    if mappedError == .connectionInvalidated {
                        invalidateResources()
                    }
                    applyTransportSendOwnerDisposition(disposition)
                    if disposition == .invalidate { throw SSHError.connectionInvalidated }
                    if abandonedUntil != nil {
                        throw mappedError == .connectionInvalidated ? mappedError : SSHError.cancelled
                    }
                    throw mappedError
                }
            } catch {
                if transportSendOwner == owner {
                    await finishOwnedSendIfNeeded(owner: owner, drive: drive)
                }
                if let handle = abandonedHandle {
                    abandonedHandle = nil
                    await closeAbandonedSFTPHandle(handle, sftpID: sftpID)
                }
                if isOnSFTP, !completed, valid {
                    await retireDesyncedSFTPClient(id: sftpID)
                }
                throw error
            }
        }
    }

    private static let maxSFTPWriteChunkBytes = 1_024 * 1_024
    private static let interactiveCoexistenceSFTPWriteChunkBytes = 512 * 1_024
    private static let nonInteractiveFloorSFTPWriteChunkBytes = 128 * 1_024
    private static let interactiveFloorSFTPWriteChunkBytes = 24 * 1_024
    private static let bulkLowatActivationWindowBytes = 128 * 1_024
    private static let sftpWriteBurstLimitBytes = 256 * 1_024
    private static let sftpInteractiveDrainBudgetSeconds: Double = 0.25
    private static let sftpNonInteractiveDrainBudgetSeconds: Double = 0.5
    private static let sftpHighThroughputBytesPerSecond: Double = 512 * 1_024
    private static let sftpThroughputSampleMinSeconds: Double = 0.015
    private static let sftpBackpressureStallSeconds: Double = 0.2
    private static let sftpThroughputEWMAAlphaUp: Double = 0.35
    private static let sftpThroughputEWMAAlphaDown: Double = 0.5
    private static let sftpProgressByteInterval = 256 * 1_024
    private static let sftpProgressFastTimeInterval: Duration = .milliseconds(50)
    private static let sftpProgressSlowTimeInterval: Duration = .milliseconds(150)
    private var activeBulkSFTPWrites = 0
    private var currentSocketNotSentLowatBytes: Int32 = SocketConnector.defaultNotSentLowatBytes

    private var hasActiveInteractiveChannel: Bool {
        stateMachine.hasActiveInteractiveChannel
    }

    private var hasWaitingInteractiveOperation: Bool {
        operationWaiters.contains(where: { $0.priority == .interactive })
    }

    private static func durationSeconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }

    private static func sftpWindowBounds(
        hasActiveInteractiveChannel: Bool,
        throughputBytesPerSecond: Double?
    ) -> (floor: Int, cap: Int) {
        if hasActiveInteractiveChannel {
            let floor = interactiveFloorSFTPWriteChunkBytes
            let cap = sftpDrainBudgetCap(
                throughputBytesPerSecond: throughputBytesPerSecond,
                budgetSeconds: sftpInteractiveDrainBudgetSeconds,
                floor: floor,
                ceiling: interactiveCoexistenceSFTPWriteChunkBytes)
            return (floor, cap)
        }
        let floor = nonInteractiveFloorSFTPWriteChunkBytes
        let cap = sftpDrainBudgetCap(
            throughputBytesPerSecond: throughputBytesPerSecond,
            budgetSeconds: sftpNonInteractiveDrainBudgetSeconds,
            floor: floor,
            ceiling: maxSFTPWriteChunkBytes)
        return (floor, cap)
    }

    private static func sftpDrainBudgetCap(
        throughputBytesPerSecond: Double?,
        budgetSeconds: Double,
        floor: Int,
        ceiling: Int
    ) -> Int {
        guard let throughputBytesPerSecond, throughputBytesPerSecond.isFinite, throughputBytesPerSecond > 0 else {
            return floor
        }
        let budgeted = throughputBytesPerSecond * budgetSeconds
        if budgeted >= Double(ceiling) {
            return ceiling
        }
        return max(floor, Int(budgeted))
    }

    private static func updatedSFTPThroughputEWMA(
        previous: Double?,
        sample: Double
    ) -> Double {
        guard let previous else { return sample }
        if sample < previous {
            let blended = previous * (1.0 - sftpThroughputEWMAAlphaDown)
                + sample * sftpThroughputEWMAAlphaDown
            return min(blended, sample * 2.0)
        }
        return previous * (1.0 - sftpThroughputEWMAAlphaUp)
            + sample * sftpThroughputEWMAAlphaUp
    }

    private static func nextSFTPWriteWindow(
        after current: Int,
        floor: Int,
        maxCap: Int
    ) -> Int {
        let baseline = max(current, floor)
        let candidate = baseline < 64 * 1_024
            ? max(64 * 1_024, baseline * 2)
            : baseline * 2
        return min(maxCap, max(floor, candidate))
    }

    private static func shouldEmitIntermediateProgress(
        unreportedWritten: Int,
        lastEmission: ContinuousClock.Instant?,
        startedAt: ContinuousClock.Instant,
        now: ContinuousClock.Instant
    ) -> Bool {
        guard unreportedWritten > 0 else { return false }
        guard let lastEmission else {
            return unreportedWritten >= sftpProgressByteInterval
                || startedAt.duration(to: now) >= sftpProgressSlowTimeInterval
        }
        let elapsed = lastEmission.duration(to: now)
        return (unreportedWritten >= sftpProgressByteInterval && elapsed >= sftpProgressFastTimeInterval)
            || elapsed >= sftpProgressSlowTimeInterval
    }

    private func beginBulkSFTPWriteSocketTuning() {
        activeBulkSFTPWrites += 1
        if activeBulkSFTPWrites == 1 {
            setSocketNotSentLowat(SocketConnector.bulkNotSentLowatBytes)
        }
    }

    private func endBulkSFTPWriteSocketTuning() {
        guard activeBulkSFTPWrites > 0 else { return }
        activeBulkSFTPWrites -= 1
        if activeBulkSFTPWrites == 0 {
            setSocketNotSentLowat(SocketConnector.defaultNotSentLowatBytes)
        }
    }

    private func setSocketNotSentLowat(_ bytes: Int32) {
        guard currentSocketNotSentLowatBytes != bytes else { return }
        currentSocketNotSentLowatBytes = bytes
        #if canImport(Darwin)
        guard valid, let currentSocket = socket, currentSocket.beginWait() else { return }
        defer { currentSocket.endWait() }
        var value = bytes
        _ = setsockopt(
            currentSocket.descriptor,
            IPPROTO_TCP,
            TCP_NOTSENT_LOWAT,
            &value,
            socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    func writeSFTPFile(
        sftpID: UInt64,
        fileID: UInt64,
        data: Data,
        timeout: Duration,
        onProgress: (@Sendable (Int) async -> Void)? = nil
    ) async throws {
        try await writeSFTPFileCore(
            sftpID: sftpID,
            fileID: fileID,
            initialBuffer: data,
            initialEOF: true,
            timeout: timeout,
            maximumDuration: timeout,
            nextChunk: nil,
            onProgress: onProgress)
    }

    func writeSFTPFileStream(
        sftpID: UInt64,
        fileID: UInt64,
        expectedBytes: Int64? = nil,
        timeout: Duration,
        maximumDuration: Duration? = nil,
        nextChunk: @escaping @Sendable () async throws -> Data?,
        onProgress: (@Sendable (Int) async -> Void)? = nil
    ) async throws {
        let resolvedMaxDuration: Duration
        if let maximumDuration {
            resolvedMaxDuration = maximumDuration
        } else if let expectedBytes {
            let scaledSeconds = max(Int64(0), expectedBytes) / 8_192 + 30
            resolvedMaxDuration = max(timeout * 4, .seconds(scaledSeconds))
        } else {
            resolvedMaxDuration = timeout * 4
        }
        try await writeSFTPFileCore(
            sftpID: sftpID,
            fileID: fileID,
            initialBuffer: Data(),
            initialEOF: false,
            timeout: timeout,
            maximumDuration: resolvedMaxDuration,
            nextChunk: nextChunk,
            onProgress: onProgress)
    }

    private func writeSFTPFileCore(
        sftpID: UInt64,
        fileID: UInt64,
        initialBuffer: Data,
        initialEOF: Bool,
        timeout: Duration,
        maximumDuration: Duration,
        nextChunk: (@Sendable () async throws -> Data?)?,
        onProgress: (@Sendable (Int) async -> Void)?
    ) async throws {
        try await withDiagnosticPhase("SFTP write file \(fileID)") {
            if initialEOF && initialBuffer.isEmpty { return }
            #if DEBUG
            try await runSFTPWriteDelayForTestingIfNeeded()
            #endif
            let startedAt = ContinuousClock.now
            let totalDeadline = startedAt.advanced(by: maximumDuration)
            var inactivityDeadline = startedAt.advanced(by: timeout)
            func effectiveDeadline() -> ContinuousClock.Instant {
                min(inactivityDeadline, totalDeadline)
            }

            try await withSFTPUse(id: sftpID, deadline: effectiveDeadline()) {
                var hasBulkLowatLease = false
                func setBulkLowatLease(_ enabled: Bool) {
                    guard enabled != hasBulkLowatLease else { return }
                    hasBulkLowatLease = enabled
                    if enabled {
                        beginBulkSFTPWriteSocketTuning()
                    } else {
                        endBulkSFTPWriteSocketTuning()
                    }
                }
                defer {
                    setBulkLowatLease(false)
                }

                let priority = sftpPriority(for: sftpID)
                let isInteractive = priority == .interactive
                var buffer = initialBuffer
                var bufferOffset = 0
                var reachedEOF = initialEOF
                let initialFloor = hasActiveInteractiveChannel
                    ? Self.interactiveFloorSFTPWriteChunkBytes
                    : Self.nonInteractiveFloorSFTPWriteChunkBytes
                var windowBytes = initialFloor
                var lastChunkLength = initialFloor
                var unreportedWritten = 0
                var lastProgressEmission: ContinuousClock.Instant?
                var ewmaBytesPerSecond: Double?
                var windowAckBytes = 0
                var activeTransferSeconds: Double = 0
                let owner = allocateTransportSendOwner()

                while true {
                    if !reachedEOF, transportSendOwner != owner {
                        let unread = buffer.count - bufferOffset
                        if unread < Self.maxSFTPWriteChunkBytes, let nextChunk {
                            if bufferOffset >= buffer.count {
                                buffer.removeAll(keepingCapacity: true)
                                bufferOffset = 0
                            } else if bufferOffset > 0 {
                                let end = buffer.index(buffer.startIndex, offsetBy: bufferOffset)
                                buffer.removeSubrange(buffer.startIndex..<end)
                                bufferOffset = 0
                            }
                            while !reachedEOF, (buffer.count - bufferOffset) < Self.maxSFTPWriteChunkBytes {
                                if Task.isCancelled { throw SSHError.cancelled }
                                if ContinuousClock.now >= effectiveDeadline() {
                                    throw SSHError.timedOut
                                }
                                if let chunk = try await nextChunk(), !chunk.isEmpty {
                                    if buffer.isEmpty {
                                        buffer = chunk
                                    } else {
                                        buffer.append(chunk)
                                    }
                                } else {
                                    reachedEOF = true
                                }
                            }
                        }
                    }

                    if bufferOffset >= buffer.count && reachedEOF {
                        break
                    }

                    await acquireOperation(priority: priority)
                    let progress: (
                        written: Int,
                        wait: SessionWaitPlan?,
                        parkedForTesting: Bool,
                        blockedOutbound: Bool,
                        holdsTransportSendOwner: Bool,
                        hadInteractiveWaiter: Bool,
                        bufferExhausted: Bool,
                        writeElapsedSeconds: Double
                    )
                    do {
                        let currentDeadline = effectiveDeadline()
                        try checkProgress(deadline: currentDeadline)
                        try await waitForTransportSendAdmission(
                            owner: owner,
                            deadline: currentDeadline,
                            cancellable: true,
                            priority: priority)
                        guard
                            valid,
                            let session,
                            let state = sftpClients[sftpID],
                            let file = state.files[fileID]
                        else {
                            throw missingSFTPResource
                        }
                        let writeStartedAt = ContinuousClock.now
                        var turnWritten = 0
                        var waitPlan: SessionWaitPlan?
                        var parkedForTesting = false
                        var blockedOutbound = false
                        var sawInteractiveWaiter = false

                        while bufferOffset < buffer.count {
                            let interactiveWaiter = hasWaitingInteractiveOperation
                            if interactiveWaiter {
                                sawInteractiveWaiter = true
                            }
                            let bounds = Self.sftpWindowBounds(
                                hasActiveInteractiveChannel: hasActiveInteractiveChannel,
                                throughputBytesPerSecond: ewmaBytesPerSecond)
                            let effectiveCap = interactiveWaiter
                                ? Self.interactiveFloorSFTPWriteChunkBytes
                                : min(max(windowBytes, bounds.floor), bounds.cap)
                            let currentOffset = bufferOffset
                            let available = buffer.count - currentOffset
                            let chunkLength = transportSendOwner == owner
                                ? min(available, lastChunkLength)
                                : min(available, effectiveCap)
                            lastChunkLength = chunkLength
                            let written = buffer.withUnsafeBytes { bytes -> Int in
                                guard let baseAddress = bytes.baseAddress else { return 0 }
                                return libssh2_sftp_write(
                                    file,
                                    baseAddress.advanced(by: currentOffset).assumingMemoryBound(to: CChar.self),
                                    chunkLength)
                            }
                            let drainBuffer = buffer
                            let disposition = notePacketProducingWriteLazy(
                                written,
                                owner: owner,
                                session: session,
                                makeDrain: {
                                    { Self.rawSFTPWriteOnce(file, data: drainBuffer, offset: currentOffset, chunkLength: chunkLength) }
                                })
                            if written < 0, written != Int(LIBSSH2_ERROR_EAGAIN) {
                                let mappedError = mappedSFTPError(
                                    sftp: state.handle,
                                    code: Int32(written))
                                applyTransportSendOwnerDisposition(disposition)
                                throw mappedError
                            }
                            applyTransportSendOwnerDisposition(disposition)
                            if written > 0 {
                                bufferOffset += written
                                turnWritten += written
                                let remainingUnread = buffer.count - bufferOffset
                                let needsRefill = !reachedEOF && remainingUnread < Self.maxSFTPWriteChunkBytes
                                let progressReady = onProgress != nil
                                    && Self.shouldEmitIntermediateProgress(
                                        unreportedWritten: unreportedWritten + turnWritten,
                                        lastEmission: lastProgressEmission,
                                        startedAt: startedAt,
                                        now: ContinuousClock.now)
                                if !operationWaiters.isEmpty
                                    || turnWritten >= Self.sftpWriteBurstLimitBytes
                                    || needsRefill
                                    || progressReady
                                    || Task.isCancelled
                                {
                                    break
                                }
                            } else {
                                let isEAGAIN = written == Int(LIBSSH2_ERROR_EAGAIN)
                                parkedForTesting = isEAGAIN
                                blockedOutbound = isEAGAIN
                                    && (transportSendOwner == owner || sessionReportsOutbound(session))
                                waitPlan = sessionWaitPlan(session)
                                break
                            }
                        }

                        if hasWaitingInteractiveOperation {
                            sawInteractiveWaiter = true
                        }
                        let holdsOwner = transportSendOwner == owner
                        let exhausted = bufferOffset >= buffer.count && reachedEOF
                        let writeElapsedSeconds = max(
                            0,
                            Self.durationSeconds(writeStartedAt.duration(to: ContinuousClock.now)))
                        progress = (
                            turnWritten,
                            waitPlan,
                            parkedForTesting,
                            blockedOutbound,
                            holdsOwner,
                            sawInteractiveWaiter,
                            exhausted,
                            writeElapsedSeconds
                        )
                        releaseOperation()
                    } catch {
                        let normalized = normalize(error)
                        if normalized == .connectionInvalidated { invalidateResources() }
                        let finishBuffer = buffer
                        let finishOffset = bufferOffset
                        let finishChunkLength = lastChunkLength
                        await finishOwnedSendIfNeeded(owner: owner) {
                            writeSFTPOnce(
                                sftpID: sftpID,
                                fileID: fileID,
                                data: finishBuffer,
                                offset: finishOffset,
                                chunkLength: finishChunkLength)
                        }
                        releaseOperation()
                        throw normalized
                    }

                    activeTransferSeconds += progress.writeElapsedSeconds
                    if progress.written > 0 {
                        inactivityDeadline = ContinuousClock.now.advanced(by: timeout)
                        unreportedWritten += progress.written
                        windowAckBytes += progress.written
                        if activeTransferSeconds >= Self.sftpThroughputSampleMinSeconds {
                            let sample = Double(windowAckBytes) / activeTransferSeconds
                            ewmaBytesPerSecond = Self.updatedSFTPThroughputEWMA(
                                previous: ewmaBytesPerSecond,
                                sample: sample)
                            windowAckBytes = 0
                            activeTransferSeconds = 0
                        }
                    }

                    let bounds = Self.sftpWindowBounds(
                        hasActiveInteractiveChannel: hasActiveInteractiveChannel,
                        throughputBytesPerSecond: ewmaBytesPerSecond)

                    if progress.hadInteractiveWaiter {
                        windowBytes = bounds.floor
                        setBulkLowatLease(false)
                    } else if progress.blockedOutbound {
                        let hasHighThroughput = (ewmaBytesPerSecond ?? 0) >= Self.sftpHighThroughputBytesPerSecond
                        let isSustainedStall = windowAckBytes == 0
                            && activeTransferSeconds >= Self.sftpBackpressureStallSeconds
                        if hasHighThroughput && !isSustainedStall {
                            windowBytes = max(bounds.floor, min(windowBytes, bounds.cap) / 2)
                            setBulkLowatLease(windowBytes >= Self.bulkLowatActivationWindowBytes)
                        } else {
                            windowBytes = bounds.floor
                            setBulkLowatLease(false)
                        }
                    } else if progress.written > 0 {
                        windowBytes = Self.nextSFTPWriteWindow(
                            after: windowBytes,
                            floor: bounds.floor,
                            maxCap: bounds.cap)
                        let allowBulkLowat = windowBytes >= Self.bulkLowatActivationWindowBytes
                            && (ewmaBytesPerSecond ?? 0) >= Self.sftpHighThroughputBytesPerSecond
                        setBulkLowatLease(allowBulkLowat)
                    } else {
                        windowBytes = min(max(windowBytes, bounds.floor), bounds.cap)
                        if windowBytes < Self.bulkLowatActivationWindowBytes
                            || (ewmaBytesPerSecond ?? 0) < Self.sftpHighThroughputBytesPerSecond
                        {
                            setBulkLowatLease(false)
                        }
                    }

                    if let wait = progress.wait {
                        #if DEBUG
                        if progress.parkedForTesting {
                            await holdOutboundWriteParkForTestingIfNeeded()
                        }
                        #endif
                        let waitStart = ContinuousClock.now
                        do {
                            try await awaitSessionProgress(
                                wait,
                                until: effectiveDeadline(),
                                isInteractive: isInteractive)
                        } catch {
                            let normalized = normalize(error)
                            if normalized == .connectionInvalidated { invalidateResources() }
                            await acquireOperation(priority: priority)
                            let finishBuffer = buffer
                            let finishOffset = bufferOffset
                            let finishChunkLength = lastChunkLength
                            await finishOwnedSendIfNeeded(owner: owner) {
                                writeSFTPOnce(
                                    sftpID: sftpID,
                                    fileID: fileID,
                                    data: finishBuffer,
                                    offset: finishOffset,
                                    chunkLength: finishChunkLength)
                            }
                            releaseOperation()
                            throw normalized
                        }
                        activeTransferSeconds += max(
                            0,
                            Self.durationSeconds(waitStart.duration(to: ContinuousClock.now)))
                    } else {
                        if !progress.holdsTransportSendOwner,
                            let onProgress,
                            unreportedWritten > 0,
                            !Task.isCancelled || progress.bufferExhausted
                        {
                            let now = ContinuousClock.now
                            if progress.bufferExhausted
                                || Self.shouldEmitIntermediateProgress(
                                    unreportedWritten: unreportedWritten,
                                    lastEmission: lastProgressEmission,
                                    startedAt: startedAt,
                                    now: now)
                            {
                                let delta = unreportedWritten
                                unreportedWritten = 0
                                lastProgressEmission = now
                                await onProgress(delta)
                            }
                        }

                        if !progress.bufferExhausted {
                            await Task.yield()
                        }
                    }
                }

                if unreportedWritten > 0, transportSendOwner != owner, let onProgress {
                    let delta = unreportedWritten
                    unreportedWritten = 0
                    await onProgress(delta)
                }
            }
        }
    }

    func closeSFTPFile(
        sftpID: UInt64,
        fileID: UInt64,
        timeout: Duration
    ) async throws {
        try await withDiagnosticPhase("SFTP close file \(fileID)") {
            let deadline = ContinuousClock.now.advanced(by: timeout)
            do {
                try await acquireOperation(until: deadline, cancellable: false)
            } catch {
                invalidateResources()
                throw normalize(error)
            }
            defer { releaseOperation() }
            guard sftpClients[sftpID]?.files[fileID] != nil else { return }
            guard valid, session != nil else { return }
            do {
                try await waitUntilSFTPIdle(
                    id: sftpID,
                    deadline: deadline,
                    cancellable: false)
                try beginSFTPUse(sftpID)
                defer { endSFTPUse(sftpID) }
                try await closeSFTPFileHoldingOperation(
                    sftpID: sftpID,
                    fileID: fileID,
                    deadline: deadline)
            } catch {
                throw teardownFailure(error)
            }
        }
    }

    private func closeSFTPFileWithinUse(
        sftpID: UInt64,
        fileID: UInt64,
        timeout: Duration
    ) async throws {
        await acquireOperation()
        defer { releaseOperation() }
        guard sftpClients[sftpID]?.files[fileID] != nil else { return }
        guard valid, session != nil else { return }
        do {
            try await closeSFTPFileHoldingOperation(
                sftpID: sftpID,
                fileID: fileID,
                deadline: ContinuousClock.now.advanced(by: timeout))
        } catch {
            throw teardownFailure(error)
        }
    }

    private func closeSFTPFileHoldingOperation(
        sftpID: UInt64,
        fileID: UInt64,
        deadline: ContinuousClock.Instant
    ) async throws {
        let owner = allocateTransportSendOwner()
        func drive() -> Int32? {
            guard let file = sftpClients[sftpID]?.files[fileID] else { return nil }
            let result = libssh2_sftp_close_handle(file)
            if result == 0 {
                sftpClients[sftpID]?.files[fileID] = nil
            }
            return result
        }
        while true {
            try await checkProgressFinishingOwnedSend(
                owner: owner,
                deadline: deadline,
                cancellable: false,
                drive: drive)
            do {
                try await waitForTransportSendAdmission(
                    owner: owner,
                    deadline: deadline,
                    cancellable: false)
            } catch {
                await finishOwnedSendIfNeeded(owner: owner, drive: drive)
                throw error
            }
            guard let file = sftpClients[sftpID]?.files[fileID] else { return }
            let session = try requireSession()
            let result = libssh2_sftp_close_handle(file)
            let disposition = notePacketProducingResult(
                result,
                owner: owner,
                session: session,
                drain: { libssh2_sftp_close_handle(file) })
            if result != LIBSSH2_ERROR_EAGAIN {
                applyTransportSendOwnerDisposition(disposition)
                guard result == 0 else { throw SSHError.channelFailed }
                sftpClients[sftpID]?.files[fileID] = nil
                return
            }
            do {
                try await waitForSessionYielding(session, deadline: deadline, cancellable: false)
            } catch {
                await finishOwnedSendIfNeeded(owner: owner, drive: drive)
                throw error
            }
        }
    }

    func removeSFTPFile(
        id: UInt64,
        path: String,
        timeout: Duration
    ) async throws {
        try await withDiagnosticPhase("SFTP remove file") {
            guard Self.isValidSFTPPath(path) else { throw SSHError.channelFailed }
            await acquireOperation(priority: sftpPriority(for: id))
            defer { releaseOperation() }
            let result = try await repeatUntilCompleteHoldingSFTP(
                id: id,
                deadline: ContinuousClock.now.advanced(by: timeout)
            ) { sftp in
                path.withCString { pathPointer in
                    libssh2_sftp_unlink_ex(sftp, pathPointer, UInt32(path.utf8.count))
                }
            }
            try checkSFTPResult(result, sftpID: id)
        }
    }

    func removeSFTPFileForCompensation(
        id: UInt64,
        path: String,
        timeout: Duration
    ) async throws {
        try await withDiagnosticPhase("SFTP compensation") {
            guard Self.isValidSFTPPath(path) else { throw SSHError.channelFailed }
            await acquireOperation()
            defer { releaseOperation() }

            // Keep this permit through failure reclamation. If caller close ran
            // between the failed unlink/stat and shutdown, it could remove the
            // only SFTP state and leave this code unable to reclaim the handle.
            do {
                try await removeSFTPFileHoldingOperation(
                    id: id,
                    path: path,
                    timeout: timeout)
            } catch {
                let normalized = normalize(error)
                var shutdownFailed = false
                do {
                    try await reclaimSFTPAfterCompensationFailureHoldingOperation(id: id)
                } catch {
                    shutdownFailed = true
                }
                // libssh2 1.11.1 shutdown frees pending unlink/stat packets and the
                // subsystem channel. That bounds an abandoned request to this SFTP
                // client; only a failed shutdown or a lost transport poisons the
                // owning SSH session.
                if shutdownFailed || normalized == .connectionInvalidated {
                    invalidateResources()
                }
                throw normalized
            }
        }
    }

    private func reclaimSFTPAfterCompensationFailureHoldingOperation(
        id: UInt64
    ) async throws {
        // The caller owns the operation permit until this handle is either
        // shut down here or reclaimed by whole-session invalidation.
        _ = stateMachine.removeSFTPChannel(id: id)
        guard let state = sftpClients.removeValue(forKey: id) else { return }
        guard valid, session != nil else { throw SSHError.connectionInvalidated }

        // Compensation has already exhausted its operation budget. Reclamation
        // gets a separate bounded chance because the caller cannot safely reuse
        // this subsystem until libssh2 has freed its pending packet state.
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
#if DEBUG
        if let hold = nextCompensationShutdownHoldForTesting {
            nextCompensationShutdownHoldForTesting = nil
            try await hold()
        }
#endif
        let result = try await repeatUntilCompleteHolding(
            deadline: deadline,
            cancellable: false
        ) {
            libssh2_sftp_shutdown(state.handle)
        }
        guard result == 0 else {
            if isConnectionLoss(result) { throw SSHError.connectionInvalidated }
            throw SSHError.channelFailed
        }
    }

    private func removeSFTPFileHoldingOperation(
        id: UInt64,
        path: String,
        timeout: Duration
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        try await waitUntilSFTPIdle(
            id: id,
            deadline: deadline,
            cancellable: false)
        try beginSFTPUse(id)
        defer { endSFTPUse(id) }
        try await waitForTransportSendAdmission(
            owner: allocateTransportSendOwner(),
            deadline: deadline,
            cancellable: false)
        guard valid, let session, let sftp = sftpClients[id]?.handle else {
            throw missingSFTPResource
        }
        let result = try await repeatCompensationOperation(
            phase: .unlink,
            deadline: deadline,
            cancellable: false
        ) {
            path.withCString { pathPointer in
                libssh2_sftp_unlink_ex(sftp, pathPointer, UInt32(path.utf8.count))
            }
        }
        if result.code != 0 {
            if isConnectionLoss(result.code) {
                applyTransportSendOwnerDisposition(result.disposition)
                throw SSHError.connectionInvalidated
            }
            let status = Self.serverSFTPStatus(
                code: result.code, lastError: { UInt64(libssh2_sftp_last_error(sftp)) })
            applyTransportSendOwnerDisposition(result.disposition)
            if result.disposition == .invalidate { throw SSHError.connectionInvalidated }
            guard let status else { throw SSHError.channelFailed }
            guard status == UInt64(LIBSSH2_FX_NO_SUCH_FILE) else {
                throw SSHError.sftpFailure(status: status)
            }
        } else {
            applyTransportSendOwnerDisposition(result.disposition)
        }

        var attributes = LIBSSH2_SFTP_ATTRIBUTES()
        let statResult = try await repeatCompensationOperation(
            phase: .stat,
            deadline: deadline,
            cancellable: false
        ) {
            path.withCString { pathPointer in
                libssh2_sftp_stat_ex(
                    sftp,
                    pathPointer,
                    UInt32(path.utf8.count),
                    Int32(LIBSSH2_SFTP_STAT),
                    &attributes)
            }
        }
        if statResult.code == 0 {
            applyTransportSendOwnerDisposition(statResult.disposition)
            throw SSHError.channelFailed
        }
        if isConnectionLoss(statResult.code) {
            applyTransportSendOwnerDisposition(statResult.disposition)
            throw SSHError.connectionInvalidated
        }
        let status = Self.serverSFTPStatus(
            code: statResult.code, lastError: { UInt64(libssh2_sftp_last_error(sftp)) })
        applyTransportSendOwnerDisposition(statResult.disposition)
        if statResult.disposition == .invalidate { throw SSHError.connectionInvalidated }
        guard let status else { throw SSHError.channelFailed }
        guard status == UInt64(LIBSSH2_FX_NO_SUCH_FILE) else {
            throw SSHError.sftpFailure(status: status)
        }
        guard valid, self.session == session else {
            throw SSHError.connectionInvalidated
        }
    }

    func renameSFTPFileAtomically(
        id: UInt64,
        sourcePath: String,
        destinationPath: String,
        timeout: Duration
    ) async throws {
        try await withDiagnosticPhase("SFTP rename file") {
            guard
                Self.isValidSFTPPath(sourcePath),
                Self.isValidSFTPPath(destinationPath)
            else {
                throw SSHError.channelFailed
            }
            await acquireOperation(priority: sftpPriority(for: id))
            defer { releaseOperation() }
            let result = try await repeatUntilCompleteHoldingSFTP(
                id: id,
                deadline: ContinuousClock.now.advanced(by: timeout)
            ) { sftp in
                sourcePath.withCString { sourcePointer in
                    destinationPath.withCString { destinationPointer in
                        libssh2_sftp_posix_rename_ex(
                            sftp,
                            sourcePointer,
                            sourcePath.utf8.count,
                            destinationPointer,
                            destinationPath.utf8.count)
                    }
                }
            }
            try checkSFTPResult(result, sftpID: id)
        }
    }

    func canonicalSFTPPath(
        id: UInt64,
        path: String,
        timeout: Duration
    ) async throws -> String {
        try await withDiagnosticPhase("SFTP canonical path") {
            guard Self.isValidSFTPPath(path), path.utf8.count <= Int(UInt32.max) else {
                throw SSHError.channelFailed
            }
            await acquireOperation(priority: sftpPriority(for: id))
            defer { releaseOperation() }
            var target = [CChar](repeating: 0, count: 4_097)
            let targetCount = UInt32(target.count)
            let result = try await repeatUntilCompleteHoldingSFTP(
                id: id,
                deadline: ContinuousClock.now.advanced(by: timeout)
            ) { sftp in
                path.withCString { pathPointer in
                    target.withUnsafeMutableBufferPointer { targetPointer in
                        libssh2_sftp_symlink_ex(
                            sftp,
                            pathPointer,
                            UInt32(path.utf8.count),
                            targetPointer.baseAddress,
                            targetCount,
                            LIBSSH2_SFTP_REALPATH)
                    }
                }
            }
            // A success is the answer's length, which no result check expects.
            try checkSFTPResult(
                PacketOperationResult(code: min(result.code, 0), disposition: result.disposition),
                sftpID: id)
            guard result.code > 0 else { throw SSHError.channelFailed }
            return String(
                decoding: target[..<Int(result.code)].map { UInt8(bitPattern: $0) },
                as: UTF8.self)
        }
    }

    func closeSFTP(id: UInt64, timeout: Duration) async throws {
        try await withDiagnosticPhase("SFTP close channel \(id)") {
            let deadline = ContinuousClock.now.advanced(by: timeout)
            do {
                try await acquireOperation(until: deadline, cancellable: false)
            } catch {
                invalidateResources()
                throw normalize(error)
            }
            defer { releaseOperation() }
            guard sftpClients[id] != nil else { return }
            do {
                try await waitUntilSFTPIdle(
                    id: id,
                    deadline: deadline,
                    cancellable: false)
                _ = stateMachine.removeSFTPChannel(id: id)
                guard let state = sftpClients.removeValue(forKey: id) else { return }
                guard valid, session != nil else { return }
                let result = try await repeatUntilComplete(
                    deadline: deadline,
                    cancellable: false,
                    yieldingOperation: true
                ) {
                    libssh2_sftp_shutdown(state.handle)
                }
                guard result == 0 else { throw SSHError.channelFailed }
            } catch {
                throw teardownFailure(error)
            }
        }
    }

    func close(timeout: Duration) async throws {
        try await withDiagnosticPhase("close", budget: timeout) {
            let deadline = ContinuousClock.now.advanced(by: timeout)
            diagnosticStep = "operation admission"
            do {
                try await acquireOperation(until: deadline)
            } catch {
                invalidateResources()
                throw normalize(error)
            }
            defer { releaseOperation() }

            switch stateMachine.beginClose(hasSession: session != nil) {
            case .rejectForwarding:
                throw SSHError.channelFailed
            case .alreadyClosing:
                return
            case .alreadyClosed:
                invalidateResources()
                return
            case .invalidateAndReturn(let effects):
                applyTeardownEffects(effects)
                invalidateResources()
                return
            case .proceed(let wakeChannelOpenWaiters):
                resumeChannelOpenWaiters(wakeChannelOpenWaiters)
            }
            guard let session else {
                invalidateResources()
                return
            }

            do {
                diagnosticStep = "disconnect"
                let disconnectResult = try await repeatUntilComplete(deadline: deadline) {
                    libssh2_session_disconnect_ex(
                        session,
                        SSH_DISCONNECT_BY_APPLICATION,
                        "Heeler closed the connection",
                        "")
                }
                guard disconnectResult == 0 else {
                    throw mapSessionError(disconnectResult)
                }
                try await freeSession(session, deadline: deadline, cancellable: true)
                self.session = nil
                transportSendDrain = nil
                let effects = stateMachine.completeClose()
                oneShotChannels.removeAll()
                streamLocalChannels.removeAll()
                ptyChannels.removeAll()
                sftpClients.removeAll()
                applyTeardownEffects(effects)
                activity.releaseAllWaiters()
                closeDescriptor()
                readScratch.removeAll(keepingCapacity: false)
            } catch {
                invalidateResources()
                throw normalize(error)
            }
        }
    }

    func invalidate() {
        invalidateResources()
    }

    var isReusable: Bool {
        stateMachine.isAuthenticated && session != nil && socket != nil
    }

    func probeLiveness(
        recentActivityWindow: Duration = .seconds(3),
        timeout: Duration = .seconds(8)
    ) async -> Bool {
        guard isReusable else { return false }
        if let elapsed = activity.timeSinceLastReceive, elapsed <= recentActivityWindow {
            return true
        }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        do {
            try await acquireOperation(until: deadline, priority: .interactive, cancellable: true)
        } catch {
            return false
        }

        guard isReusable else {
            releaseOperation()
            return false
        }
        if let elapsed = activity.timeSinceLastReceive, elapsed <= recentActivityWindow {
            releaseOperation()
            return true
        }

        let owner = allocateTransportSendOwner()
        var baselineWatch = activity.watch()
        var beforeQueued: Int32 = 0
        var activeSocket: SessionSocket?

        do {
            while true {
                try checkProgress(deadline: deadline)
                try await waitForTransportSendAdmission(
                    owner: owner,
                    deadline: deadline,
                    cancellable: true,
                    priority: .interactive)
                guard isReusable, let session, let currentSocket = socket else {
                    releaseOperation()
                    return false
                }
                if transportSendOwner != owner,
                    let elapsed = activity.timeSinceLastReceive, elapsed <= recentActivityWindow
                {
                    releaseOperation()
                    return true
                }
                activeSocket = currentSocket
                baselineWatch = activity.watch()
                beforeQueued = max(0, heeler_socket_readable_bytes(currentSocket.descriptor))
                let sendsBefore = activity.sendCalls
                var secondsToNext: Int32 = 0
                let result = libssh2_keepalive_send(session, &secondsToNext)
                let disposition = notePacketProducingResultLazy(
                    result,
                    owner: owner,
                    session: session,
                    makeDrain: {
                        {
                            var next: Int32 = 0
                            return libssh2_keepalive_send(session, &next)
                        }
                    })
                applyTransportSendOwnerDisposition(disposition)
                if result == LIBSSH2_ERROR_EAGAIN {
                    let plan = sessionWaitPlan(session)
                    releaseOperation()
                    do {
                        try await awaitSessionProgress(plan, until: deadline, cancellable: true, isInteractive: true)
                    } catch {
                        await acquireOperation(priority: .interactive)
                        await finishOwnedSendIfNeeded(owner: owner) {
                            guard let session = self.session else { return nil }
                            var next: Int32 = 0
                            return libssh2_keepalive_send(session, &next)
                        }
                        releaseOperation()
                        return false
                    }
                    await acquireOperation(priority: .interactive)
                    continue
                }
                if result != 0 {
                    if isConnectionLoss(result) {
                        invalidateResources()
                    }
                    releaseOperation()
                    return false
                }
                if activity.sendCalls == sendsBefore, secondsToNext > 0 {
                    let remaining = ContinuousClock.now.duration(to: deadline)
                    let delay = min(remaining, .seconds(Int64(secondsToNext)))
                    guard delay > .zero else {
                        releaseOperation()
                        return false
                    }
                    releaseOperation()
                    do {
                        try await Task.sleep(for: delay)
                    } catch {
                        return false
                    }
                    await acquireOperation(priority: .interactive)
                    continue
                }
                releaseOperation()
                break
            }
        } catch {
            await finishOwnedSendIfNeeded(owner: owner) {
                guard let session = self.session else { return nil }
                var next: Int32 = 0
                return libssh2_keepalive_send(session, &next)
            }
            releaseOperation()
            return false
        }

        guard let probeSocket = activeSocket else { return false }
        if beforeQueued == 0 {
            while ContinuousClock.now < deadline {
                if activity.currentReceiveCount != baselineWatch.token {
                    return true
                }
                let waitPlan = SessionWaitPlan(
                    socket: probeSocket,
                    directions: .read,
                    watch: baselineWatch,
                    monitor: socketMonitor)
                do {
                    try await awaitSessionProgress(
                        waitPlan,
                        until: deadline,
                        cancellable: true,
                        isInteractive: true)
                } catch {
                    return false
                }
                if activity.currentReceiveCount != baselineWatch.token {
                    return true
                }
                guard valid else { return false }
                var peekByte: UInt8 = 0
                let peek = Darwin.recv(probeSocket.descriptor, &peekByte, 1, MSG_PEEK | MSG_DONTWAIT)
                if peek == 0 {
                    await acquireOperation(priority: .interactive)
                    invalidateResources()
                    releaseOperation()
                    return false
                }
                if peek < 0 {
                    let code = errno
                    if code == EAGAIN || code == EWOULDBLOCK || code == EINTR {
                        continue
                    }
                    await acquireOperation(priority: .interactive)
                    invalidateResources()
                    releaseOperation()
                    return false
                }
                let afterQueued = heeler_socket_readable_bytes(probeSocket.descriptor)
                if afterQueued > beforeQueued || peek > 0 {
                    activity.noteInboundActivity()
                    return true
                }
            }
            return false
        }

        var pollDelay: Duration = .milliseconds(25)
        while ContinuousClock.now < deadline {
            if activity.currentReceiveCount != baselineWatch.token {
                return true
            }
            guard valid else { return false }
            var peekByte: UInt8 = 0
            let peek = Darwin.recv(probeSocket.descriptor, &peekByte, 1, MSG_PEEK | MSG_DONTWAIT)
            if peek == 0 {
                await acquireOperation(priority: .interactive)
                invalidateResources()
                releaseOperation()
                return false
            }
            if peek < 0 {
                let code = errno
                if code != EAGAIN && code != EWOULDBLOCK && code != EINTR {
                    await acquireOperation(priority: .interactive)
                    invalidateResources()
                    releaseOperation()
                    return false
                }
            } else {
                let afterQueued = heeler_socket_readable_bytes(probeSocket.descriptor)
                if afterQueued > beforeQueued {
                    activity.noteInboundActivity()
                    return true
                }
            }
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { return false }
            do {
                try await Task.sleep(for: min(pollDelay, remaining))
            } catch {
                return false
            }
            pollDelay = min(pollDelay * 2, .milliseconds(200))
        }
        return false
    }

#if DEBUG
    func directTCPIPInboundBufferHighWaterMarkForTesting() -> Int {
        directTCPIPInboundBufferHighWaterMark
    }

    func holdNextDirectTCPIPInboundBufferFullForTesting(
        _ hold: @escaping @Sendable () async -> Void
    ) {
        nextDirectTCPIPInboundBufferFullHoldForTesting = hold
    }

    func delayNextSFTPWriteForTesting(_ delay: Duration) {
        nextSFTPWriteDelayForTesting = delay
    }

    func releaseSFTPWriteDelayForTesting() {
        finishSFTPWriteDelayForTesting(throwing: nil)
    }

    private func runSFTPWriteDelayForTestingIfNeeded() async throws {
        guard let delay = nextSFTPWriteDelayForTesting else { return }
        nextSFTPWriteDelayForTesting = nil
        sftpWriteDelayIsActiveForTesting = true
        let timer = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            await self?.finishSFTPWriteDelayForTesting(throwing: nil)
        }
        defer {
            timer.cancel()
            sftpWriteDelayIsActiveForTesting = false
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    sftpWriteDelayReleaseWaiterForTesting = continuation
                }
            }
        } onCancel: {
            Task { await self.finishSFTPWriteDelayForTesting(throwing: CancellationError()) }
        }
    }

    private func finishSFTPWriteDelayForTesting(throwing error: (any Error)?) {
        guard let waiter = sftpWriteDelayReleaseWaiterForTesting else { return }
        sftpWriteDelayReleaseWaiterForTesting = nil
        if let error {
            waiter.resume(throwing: error)
        } else {
            waiter.resume()
        }
    }

    var isSFTPWriteDelayedForTesting: Bool {
        sftpWriteDelayIsActiveForTesting
    }

    /// Holds the next operation that blocks on the session in the window it
    /// naturally passes through: released to the next operation, not yet
    /// watching the socket. Widening that window turns the race this driver
    /// has to survive into something a test can drive.
    func holdNextSessionWaitForTesting(
        _ hold: @escaping @Sendable () async throws -> Void
    ) {
        nextSessionWaitHoldForTesting = hold
    }

    /// Occupies the operation mutex, so later operations queue behind it
    /// without any network impairment.
    func holdOperationForTesting(_ hold: @Sendable () async -> Void) async {
        await acquireOperation()
        await hold()
        releaseOperation()
    }

    func failNextExecStderrReadForTesting(_ error: SSHError) {
        nextExecStderrReadErrorForTesting = error
    }

    func interruptNextExecStdoutOwnerForTesting(_ error: SSHError) {
        nextExecStdoutOwnerErrorForTesting = error
    }

    func forceNextExchangeReadOwnerForTesting(
        stderr: Bool,
        holdingOwnedRead hold: (@Sendable () async -> Void)? = nil
    ) {
        nextExchangeStderrOwnerForTesting = stderr
        nextExchangeOwnedReadHoldForTesting = hold
    }

    func runNextStreamLocalTimeoutHookForTesting(
        _ hook: @escaping @Sendable () async throws -> Void
    ) {
        nextStreamLocalTimeoutHookForTesting = hook
    }

    /// Makes the next one-shot exec round that reaches its stderr read with no
    /// progress, after some stderr has arrived and before any stdout has,
    /// repeat that read across socket edges until it has taken the server's
    /// channel close off the socket, so it is the read that takes the stdout
    /// reply (#523).
    func waitForInboundBeforeNextExchangeStderrReadForTesting() {
        exchangeStderrReadDrainForTesting = .armed
    }

    /// Whether the held stderr read took the server's close and left the
    /// stdout reply queued, the interleaving its hook exists to create.
    func exchangeStderrReadTookReplyForTesting() -> Bool {
        exchangeStderrReadDrainForTesting == .tookReply
    }

    /// Makes the next exec stream round whose stderr read found nothing
    /// repeat its stdout read across socket edges until it has taken the
    /// server's channel close off the socket, so it is the read that takes the
    /// trailing stderr (#523).
    func waitForInboundBeforeNextExecStdoutReadForTesting() {
        execStdoutReadDrainForTesting = .armed
    }

    /// Whether the held stdout read took the server's close and left the
    /// trailing stderr queued, the interleaving its hook exists to create.
    func execStdoutReadTookReplyForTesting() -> Bool {
        execStdoutReadDrainForTesting == .tookReply
    }

    /// Repeats one stream's read, waiting on the socket between reads, until
    /// the server has closed the channel. Nothing arrives on a connection
    /// after its last channel closes, so a round that then misses the reply
    /// these reads queued for the other stream has no edge left to wake it.
    /// Waiting for the close rather than for a fixed time keeps that true
    /// however slowly a loaded Host runs the command.
    ///
    /// Returns any data the reads found on their own stream, which is the
    /// round's progress, and whether the close left the other stream's reply
    /// queued.
    private func readThroughServerCloseForTesting(
        identity: ChannelIdentity,
        stream: Int32,
        owner: UInt64,
        capacity: Int,
        deadline: ContinuousClock.Instant
    ) async throws -> (data: Data, leftReplyQueued: Bool) {
        var buffer = [UInt8](repeating: 0, count: capacity)
        while true {
            let channel = try resolveChannel(identity)
            let session = try requireSession()
            let data = try readAvailableNoting(
                channel: channel, stream: stream, buffer: &buffer,
                owner: owner, session: session)
            if !data.isEmpty || transportSendOwner == owner { return (data, false) }
            // Close implies EOF, and wait_closed refuses a channel without it.
            // Both return EAGAIN until the server's message has been read.
            if libssh2_channel_wait_eof(channel) == 0,
               libssh2_channel_wait_closed(channel) == 0 {
                // libssh2 masks EOF while either stream still has data queued.
                return (data, libssh2_channel_eof(channel) == 0)
            }
            try await socket?.wait(
                for: .read,
                until: deadline,
                watching: activity.watch())
        }
    }

    private func runStreamLocalTimeoutHookForTestingIfNeeded(_ error: any Error) async throws {
        // The app's request deadline can cancel before the driver's own timer.
        guard let failure = error as? SSHError,
            failure == .timedOut || failure == .cancelled,
            let hook = nextStreamLocalTimeoutHookForTesting
        else { return }
        nextStreamLocalTimeoutHookForTesting = nil
        try await hook()
    }

    func holdNextExecChannelAllocationForTesting(
        _ hold: @escaping @Sendable () async throws -> Void
    ) {
        nextExecChannelAllocatedHoldForTesting = hold
    }

    func holdNextExecCleanupForTesting(
        _ hold: @escaping @Sendable () async throws -> Void
    ) {
        nextExecCleanupHoldForTesting = hold
    }

    func holdNextOutboundWriteParkForTesting(
        _ hold: @escaping @Sendable () async -> Void
    ) {
        nextOutboundWriteParkHoldForTesting = hold
    }

    func holdNextOneShotEstablishedForTesting(
        _ hold: @escaping @Sendable () async throws -> Void
    ) {
        nextOneShotEstablishedHoldForTesting = hold
    }

    func holdNextOwnedLoopTopForTesting(
        _ hold: @escaping @Sendable () async throws -> Void
    ) {
        nextOwnedLoopTopHoldForTesting = hold
    }

    func holdNextOwnedDrainForTesting(
        _ hold: @escaping @Sendable () async throws -> Void
    ) {
        nextOwnedDrainHoldForTesting = hold
    }

    func holdNextChannelOpenSlotForTesting(
        _ hold: @escaping @Sendable () async throws -> Void
    ) {
        nextChannelOpenSlotHoldForTesting = hold
    }

    func holdNextChannelTeardownForTesting(
        _ hold: @escaping @Sendable () async -> Void
    ) {
        nextChannelTeardownHoldForTesting = hold
    }

    /// Holds the next channel teardown right after libssh2's close returned
    /// with the channel's CLOSE on the wire and the server's CLOSE read, before
    /// the teardown takes its next step. sshd frees a channel once CLOSE has
    /// crossed both ways (for a session, once its process has also exited),
    /// so whatever the client sends for it after this point names a channel
    /// the server no longer has. Cancelling the owning task here reproduces
    /// an interruption that reaches a teardown that late.
    func holdNextChannelCloseSentForTesting(
        _ hold: @escaping @Sendable () async -> Void
    ) {
        nextChannelCloseSentHoldForTesting = hold
    }

    func failNextResumedChannelOpenWaiterForTesting(_ error: SSHError) {
        nextResumedChannelOpenWaiterErrorForTesting = error
    }

    func holdNextChannelOpenWaiterRegistrationForTesting(
        _ hold: @escaping @Sendable () async -> Void
    ) {
        nextChannelOpenWaiterRegistrationHoldForTesting = hold
    }

    func sftpUseCountForTesting() -> Int {
        stateMachine.sftpUseCount
    }

    func sftpIdleWaiterCountForTesting() -> Int {
        stateMachine.sftpIdleWaiters.count
    }

    func channelOpenWaiterCountForTesting() -> Int {
        stateMachine.channelOpenWaiters.count
    }

    func ptyTeardownWaiterCountForTesting() -> Int {
        stateMachine.ptyTeardownWaiters.count
    }

    func ptyChannelCountForTesting() -> Int {
        stateMachine.channelCount(of: .pty)
    }

    func ptyAcceptsIOForTesting(id: UInt64) -> Bool {
        stateMachine.ptyAcceptsIO(id: id)
    }

    func startSamplingTransportSendOwnerForTesting() {
        ownerSamplesForTesting = []
    }

    func transportSendOwnerSamplesForTesting() -> [TransportSendOwnerSample] {
        ownerSamplesForTesting ?? []
    }

    func oneShotRegistryCountForTesting() -> Int {
        stateMachine.channelCount(of: .oneShot)
    }

    func shrinkSendBufferForTesting(bytes: Int) throws {
        guard let socket else { throw SSHError.connectionInvalidated }
        var size = Int32(clamping: bytes)
        let result = setsockopt(
            socket.descriptor,
            SOL_SOCKET,
            SO_SNDBUF,
            &size,
            socklen_t(MemoryLayout<Int32>.size))
        guard result == 0 else { throw SSHError.connectionInvalidated }
    }

    func runNextCompensationUnlinkPhaseHookForTesting(
        _ hook: @escaping @Sendable () async throws -> Void
    ) {
        nextCompensationUnlinkPhaseHookForTesting = hook
    }

    func runNextCompensationStatPhaseHookForTesting(
        _ hook: @escaping @Sendable () async throws -> Void
    ) {
        nextCompensationStatPhaseHookForTesting = hook
    }

    func runNextCompensationShutdownHookForTesting(
        _ hook: @escaping @Sendable () async throws -> Void
    ) {
        nextCompensationShutdownHoldForTesting = hook
    }

    func failNextSFTPInitBeforeEAGAINForTesting() {
        shouldFailNextSFTPInitBeforeEAGAINForTesting = true
    }

    var operationWaiterCountForTesting: Int {
        operationWaiters.count
    }

    func resourceStateForTesting() -> SessionDriverResourceState {
        SessionDriverResourceState(
            hasSession: session != nil,
            descriptorIsOpen: socket != nil,
            isValid: valid)
    }
#endif

    private func configureAlgorithms(_ session: OpaquePointer) throws {
        let inboundCompression = compressInbound ? "zlib@openssh.com,none" : "none"
        let preferences: [(Int32, String)] = [
            (LIBSSH2_METHOD_HOSTKEY, Self.hostKeyPreference),
            (LIBSSH2_METHOD_SIGN_ALGO, Self.signaturePreference),
            (LIBSSH2_METHOD_KEX, Self.keyExchangePreference),
            (LIBSSH2_METHOD_CRYPT_CS, Self.cipherPreference),
            (LIBSSH2_METHOD_CRYPT_SC, Self.cipherPreference),
            (LIBSSH2_METHOD_MAC_CS, Self.macPreference),
            (LIBSSH2_METHOD_MAC_SC, Self.macPreference),
            // One-way delayed post-auth compression (Host -> App only).
            // Client -> Host stays uncompressed so keystrokes, credentials,
            // and already-compressed uploads are never compressed.
            (LIBSSH2_METHOD_COMP_CS, "none"),
            (LIBSSH2_METHOD_COMP_SC, inboundCompression),
        ]
        for (method, preference) in preferences {
            let result = preference.withCString {
                libssh2_session_method_pref(session, method, $0)
            }
            guard result == 0 else { throw SSHError.algorithmNegotiationFailed }
        }
    }

    private func performHandshake(
        deadline: ContinuousClock.Instant
    ) async throws -> SSHHostKey {
        guard NativeLibrary.initializationResult == 0 else {
            throw SSHError.connectionFailed
        }
        guard let createdSession = libssh2_session_init_ex(nil, nil, nil, nil) else {
            throw SSHError.connectionFailed
        }
        session = createdSession
        libssh2_session_set_blocking(createdSession, 0)
        if compressInbound {
            libssh2_session_flag(createdSession, LIBSSH2_FLAG_COMPRESS, 1)
        }
        activity.install(on: createdSession)
        try configureAlgorithms(createdSession)

        guard let handshakeDescriptor = socket?.descriptor else {
            throw SSHError.connectionInvalidated
        }
        let handshakeResult = try await repeatUntilComplete(deadline: deadline) {
            libssh2_session_handshake(createdSession, handshakeDescriptor)
        }
        guard handshakeResult == 0 else {
            handshakeFailedInKeyExchange =
                handshakeResult == LIBSSH2_ERROR_KEY_EXCHANGE_FAILURE
            throw mapSessionError(handshakeResult, includeHandshakeMethods: true)
        }
        libssh2_keepalive_config(createdSession, 1, 2)
        serverIdentification = libssh2_session_banner_get(createdSession).map {
            String(cString: $0)
        }
        negotiatedInboundCompression = libssh2_session_methods(
            createdSession, LIBSSH2_METHOD_COMP_SC
        ).map { String(cString: $0) }
        let hostKey = try extractHostKey(createdSession)
        guard stateMachine.completeHandshake() else {
            throw SSHError.connectionInvalidated
        }
        return hostKey
    }

    /// Opens a direct-tcpip channel that shares this session with its other
    /// channels, where `openDirectTCPIP` below hands the whole session to one
    /// pump for a Jump Host. Once open it is a stream-local channel in every
    /// way but its far end, so it joins that registry and is read, written
    /// and closed through the same turns.
    func openDirectTCPIPStream(
        endpoint: SSHEndpoint,
        timeout: Duration,
        interactive: Bool = false
    ) async throws -> SSHDirectTCPIPChannel {
        try await withDiagnosticPhase("direct-tcpip stream open to \(endpoint.host):\(endpoint.port)") {
            let priority: OperationPriority = interactive ? .interactive : .normal
            await acquireOperation(priority: priority)
            defer { releaseOperation() }

            guard stateMachine.canStartSessionOperation, session != nil else {
                throw SSHError.connectionInvalidated
            }
            guard !endpoint.host.isEmpty, !endpoint.host.utf8.contains(0), endpoint.port > 0 else {
                throw SSHError.channelFailed
            }
            let deadline = ContinuousClock.now.advanced(by: timeout)

            do {
                let channel = try await openDirectTCPIPChannel(
                    endpoint: endpoint,
                    priority: priority,
                    deadline: deadline,
                    sharesSession: true)
                guard let id = stateMachine.registerStreamLocalChannel(priority: priority) else {
                    throw SSHError.connectionInvalidated
                }
                streamLocalChannels[id] = StreamLocalChannelState(channel: channel)
                return SSHDirectTCPIPChannel(id: id, driver: self)
            } catch {
                let normalized = normalize(error)
                if !(error is SettledChannelOpenError),
                    normalized != .forwardingDenied,
                    normalized != .targetUnreachable
                {
                    invalidateResources()
                }
                throw normalized
            }
        }
    }

    func openDirectTCPIP(
        endpoint: SSHEndpoint,
        timeout: Duration
    ) async throws -> DirectTCPIPByteTransport {
        try await withDiagnosticPhase("direct-tcpip open to \(endpoint.host):\(endpoint.port)") {
            await acquireOperation()
            defer { releaseOperation() }

            guard
                stateMachine.canStartSessionOperation,
                let session,
                !endpoint.host.isEmpty,
                endpoint.port > 0
            else {
                throw SSHError.connectionInvalidated
            }
            let deadline = ContinuousClock.now.advanced(by: timeout)
            var channel: OpaquePointer?

            do {
                channel = try await openDirectTCPIPChannel(
                    endpoint: endpoint,
                    deadline: deadline,
                    sharesSession: false)
                guard let channel else { throw SSHError.channelFailed }
                let transport = try DirectTCPIPByteTransport()
                let pumpDescriptor = try transport.takePumpDescriptor()
                #if DEBUG
                directTCPIPInboundBufferHighWaterMark = 0
                #endif
                guard let wokenOpenWaiters = stateMachine.beginForwarding() else {
                    throw SSHError.connectionInvalidated
                }
                resumeChannelOpenWaiters(wokenOpenWaiters)
                let task = Task { [self] in
                    await withDiagnosticPhase("direct-tcpip forwarding") {
                        await pumpDirectTCPIP(
                            channel: channel,
                            bridgeDescriptor: pumpDescriptor,
                            session: session)
                    }
                }
                transport.start(task)
                return transport
            } catch {
                let normalized = normalize(error)
                if let channel {
                    do {
                        try await cleanChannel(
                            channel,
                            session: session,
                            deadline: ContinuousClock.now.advanced(by: .seconds(2)),
                            cancellable: false,
                            yieldingOperation: true)
                    } catch {
                        invalidateResources()
                    }
                } else if !(error is SettledChannelOpenError),
                    normalized == .timedOut || normalized == .cancelled
                {
                    invalidateResources()
                }
                throw normalized
            }
        }
    }

    private func openDirectTCPIPChannel(
        endpoint: SSHEndpoint,
        priority: OperationPriority = .normal,
        deadline: ContinuousClock.Instant,
        sharesSession: Bool
    ) async throws -> OpaquePointer {
        try await openChannel(priority: priority, deadline: deadline) { code, session in
            sharesSession
                ? sharedDirectTCPIPOpenFailure(code, session: session)
                : classifyDirectTCPIPOpenFailure(session)
        } open: { session in
            endpoint.host.withCString { hostPointer in
                libssh2_channel_direct_tcpip_ex(
                    session,
                    hostPointer,
                    Int32(endpoint.port),
                    "127.0.0.1",
                    0)
            }
        }
    }

    private func classifyDirectTCPIPOpenFailure(_ session: OpaquePointer) -> SSHError {
        var messagePointer: UnsafeMutablePointer<CChar>?
        var messageLength: Int32 = 0
        _ = libssh2_session_last_error(session, &messagePointer, &messageLength, 0)
        guard let messagePointer, messageLength > 0 else { return .channelFailed }
        let message = String(
            decoding: Data(bytes: messagePointer, count: Int(messageLength)),
            as: UTF8.self)
            .lowercased()
        if message.contains("administratively prohibited")
            || message.contains("forwarding disabled")
            || message.contains("not allowed")
        {
            return .forwardingDenied
        }
        if message.contains("connect failed") || message.contains("connection refused") {
            return .targetUnreachable
        }
        return .channelFailed
    }

    /// What a failed open means on a session other channels keep using. The
    /// caller invalidates on everything but a refusal, so the two causes are
    /// split on the code first: `LIBSSH2_ERROR_CHANNEL_FAILURE` is the
    /// server's own answer to this one open, and its reason is in the message
    /// libssh2 kept. A refusal that names neither reason reads as an
    /// unreachable target, which is what it is to whoever asked.
    private func sharedDirectTCPIPOpenFailure(_ code: Int32, session: OpaquePointer) -> SSHError {
        guard code == LIBSSH2_ERROR_CHANNEL_FAILURE else {
            return isConnectionLoss(code) ? .connectionInvalidated : .channelFailed
        }
        return classifyDirectTCPIPOpenFailure(session) == .forwardingDenied
            ? .forwardingDenied
            : .targetUnreachable
    }

    private func pumpDirectTCPIP(
        channel: OpaquePointer,
        bridgeDescriptor: Int32,
        session: OpaquePointer
    ) async -> Result<Void, SSHError> {
        let bridgeSocket = SessionSocket(descriptor: bridgeDescriptor)
        let pumpMonitor = socket.flatMap { DirectTCPIPPumpMonitor(outer: $0, inner: bridgeSocket) }
        defer {
            pumpMonitor?.close()
            bridgeSocket.close()
            stateMachine.endForwarding()
        }

        do {
            try await runDirectTCPIPPump(
                channel: channel,
                bridgeDescriptor: bridgeDescriptor,
                pumpMonitor: pumpMonitor,
                session: session)
            try await cleanChannel(
                channel,
                session: session,
                deadline: ContinuousClock.now.advanced(by: .seconds(2)),
                cancellable: false,
                yieldingOperation: false)
            return .success(())
        } catch {
            let normalized = normalize(error)
            do {
                try await cleanChannel(
                    channel,
                    session: session,
                    deadline: ContinuousClock.now.advanced(by: .seconds(2)),
                    cancellable: false,
                    yieldingOperation: false)
            } catch {
                invalidateResources()
            }
            return .failure(normalized)
        }
    }

    private func runDirectTCPIPPump(
        channel: OpaquePointer,
        bridgeDescriptor: Int32,
        pumpMonitor: DirectTCPIPPumpMonitor?,
        session: OpaquePointer
    ) async throws {
        let bufferLimit = 1_048_576
        let compactThreshold = 64 * 1_024
        var toOuter = Data()
        var toOuterOffset = 0
        var toInner = Data()
        var toInnerOffset = 0
        var scratch = [UInt8](repeating: 0, count: 64 * 1024)
        var innerEOF = false
        var outerEOF = false
        var forwardedToHost = 0
        var forwardedFromHost = 0

        while true {
            if Task.isCancelled { throw SSHError.cancelled }
            guard valid else { throw SSHError.connectionInvalidated }
            var madeProgress = false
            var outerDirections: SocketDirections = []
            var outerWriteBlockedOutbound = false

            let toOuterPending = toOuter.count - toOuterOffset
            if !innerEOF, toOuterPending < bufferLimit {
                let maxRead = min(scratch.count, bufferLimit - toOuterPending)
                let (readCount, readErrno) = scratch.withUnsafeMutableBytes {
                    bytes -> (Int, Int32) in
                    let result = Darwin.read(bridgeDescriptor, bytes.baseAddress, maxRead)
                    return (result, result < 0 ? errno : 0)
                }
                if readCount > 0 {
                    toOuter.append(contentsOf: scratch.prefix(readCount))
                    madeProgress = true
                } else if readCount == 0 {
                    innerEOF = true
                    madeProgress = true
                } else if readErrno != EAGAIN && readErrno != EWOULDBLOCK {
                    notePumpFailure(
                        "bridge read",
                        errnoCode: readErrno,
                        toHost: forwardedToHost,
                        fromHost: forwardedFromHost)
                    throw SSHError.connectionFailed
                }
            }

            if toOuterOffset < toOuter.count {
                let remaining = toOuter.count - toOuterOffset
                let currentOffset = toOuterOffset
                let written = toOuter.withUnsafeBytes { bytes -> Int in
                    guard let baseAddress = bytes.baseAddress else { return 0 }
                    return libssh2_channel_write_ex(
                        channel,
                        0,
                        baseAddress.advanced(by: currentOffset).assumingMemoryBound(to: CChar.self),
                        remaining)
                }
                if written > 0 {
                    toOuterOffset += written
                    if toOuterOffset == toOuter.count {
                        toOuter.removeAll(keepingCapacity: true)
                        toOuterOffset = 0
                    } else if toOuterOffset >= compactThreshold && toOuterOffset * 2 >= toOuter.count {
                        toOuter.removeSubrange(..<toOuterOffset)
                        toOuterOffset = 0
                    }
                    forwardedToHost += written
                    madeProgress = true
                } else if written == Int(LIBSSH2_ERROR_EAGAIN) {
                    outerDirections.formUnion(sessionDirections(session))
                    if sessionReportsOutbound(session) {
                        outerWriteBlockedOutbound = true
                    }
                } else {
                    notePumpFailure(
                        "channel write",
                        libssh2Code: Int32(clamping: written),
                        toHost: forwardedToHost,
                        fromHost: forwardedFromHost)
                    throw SSHError.connectionFailed
                }
            }

            let toInnerPending = toInner.count - toInnerOffset
            if !outerEOF, !outerWriteBlockedOutbound, toInnerPending < bufferLimit {
                let maximumReadCount = min(scratch.count, bufferLimit - toInnerPending)
                let readCount = scratch.withUnsafeMutableBytes { bytes -> Int in
                    guard let baseAddress = bytes.baseAddress else { return 0 }
                    return libssh2_channel_read_ex(
                        channel,
                        0,
                        baseAddress.assumingMemoryBound(to: CChar.self),
                        maximumReadCount)
                }
                if readCount > 0 {
                    toInner.append(contentsOf: scratch.prefix(readCount))
#if DEBUG
                    let currentBuffered = toInner.count - toInnerOffset
                    directTCPIPInboundBufferHighWaterMark = max(
                        directTCPIPInboundBufferHighWaterMark,
                        currentBuffered)
                    if currentBuffered >= bufferLimit,
                        let hold = nextDirectTCPIPInboundBufferFullHoldForTesting
                    {
                        nextDirectTCPIPInboundBufferFullHoldForTesting = nil
                        await hold()
                        if Task.isCancelled { throw SSHError.cancelled }
                        guard valid else { throw SSHError.connectionInvalidated }
                    }
#endif
                    madeProgress = true
                } else if readCount == Int(LIBSSH2_ERROR_EAGAIN) {
                    outerDirections.formUnion(sessionDirections(session))
                } else if readCount != 0 {
                    notePumpFailure(
                        "channel read",
                        libssh2Code: Int32(clamping: readCount),
                        toHost: forwardedToHost,
                        fromHost: forwardedFromHost)
                    throw SSHError.connectionFailed
                }
                if libssh2_channel_eof(channel) == 1 {
                    outerEOF = true
                    madeProgress = true
                }
            }

            let shouldHoldBridgeWrites: Bool
#if DEBUG
            shouldHoldBridgeWrites = nextDirectTCPIPInboundBufferFullHoldForTesting != nil
#else
            shouldHoldBridgeWrites = false
#endif
            if toInnerOffset < toInner.count, !shouldHoldBridgeWrites {
                let bridgeWrite: BridgeWriteResult
                do {
                    bridgeWrite = try Self.writeBridge(toInner, offset: toInnerOffset, descriptor: bridgeDescriptor)
                } catch let failure as BridgeWriteFailure {
                    notePumpFailure(
                        "bridge write",
                        errnoCode: failure.code,
                        toHost: forwardedToHost,
                        fromHost: forwardedFromHost)
                    throw SSHError.connectionFailed
                }
                switch bridgeWrite {
                case .wrote(let written):
                    toInnerOffset += written
                    if toInnerOffset == toInner.count {
                        toInner.removeAll(keepingCapacity: true)
                        toInnerOffset = 0
                    } else if toInnerOffset >= compactThreshold && toInnerOffset * 2 >= toInner.count {
                        toInner.removeSubrange(..<toInnerOffset)
                        toInnerOffset = 0
                    }
                    forwardedFromHost += written
                    madeProgress = true
                case .blocked:
                    break
                case .peerClosed:
                    toInner.removeAll(keepingCapacity: true)
                    toInnerOffset = 0
                    innerEOF = true
                    madeProgress = true
                }
            }

            let toInnerEmpty = toInnerOffset >= toInner.count
            let toOuterEmpty = toOuterOffset >= toOuter.count
            if outerEOF, toInnerEmpty {
                _ = Darwin.shutdown(bridgeDescriptor, SHUT_WR)
            }
            if innerEOF, toOuterEmpty { return }

            if !madeProgress {
                var innerDirections: SocketDirections = []
                if !innerEOF, (toOuter.count - toOuterOffset) < bufferLimit { innerDirections.insert(.read) }
                if !toInnerEmpty { innerDirections.insert(.write) }
                let pumpDeadline = ContinuousClock.now.advanced(by: .seconds(60))
                do {
                    if let pumpMonitor {
                        try await pumpMonitor.wait(
                            outerDirections: outerDirections,
                            innerDirections: innerDirections,
                            until: pumpDeadline)
                    } else {
                        try await socket?.wait(
                            for: outerDirections,
                            alongside: [
                                .init(
                                    descriptor: bridgeDescriptor,
                                    directions: innerDirections),
                            ],
                            until: pumpDeadline)
                    }
                } catch SSHError.timedOut {
                    continue
                }
            }
        }
    }

    static func writeBridge(_ data: Data, descriptor: Int32) throws -> BridgeWriteResult {
        try writeBridge(data, offset: 0, descriptor: descriptor)
    }

    private static func writeBridge(_ data: Data, offset: Int, descriptor: Int32) throws -> BridgeWriteResult {
        let count = data.count - offset
        guard count > 0 else { return .blocked }
        let (written, writeErrno) = data.withUnsafeBytes { bytes -> (Int, Int32) in
            guard let baseAddress = bytes.baseAddress else { return (0, 0) }
            let result = Darwin.write(descriptor, baseAddress.advanced(by: offset), count)
            return (result, result < 0 ? errno : 0)
        }
        if written > 0 { return .wrote(written) }
        if written == 0 || writeErrno == EAGAIN || writeErrno == EWOULDBLOCK {
            return .blocked
        }
        if writeErrno == EPIPE { return .peerClosed }
        throw BridgeWriteFailure(code: writeErrno)
    }

    private struct SessionWaitPlan {
        let socket: SessionSocket?
        let directions: SocketDirections
        let watch: SessionActivityWatch
        let monitor: SessionSocketMonitor?
    }

    private func sessionWaitPlan(
        _ session: OpaquePointer,
        watching watch: SessionActivityWatch? = nil
    ) -> SessionWaitPlan {
        SessionWaitPlan(
            socket: socket,
            directions: sessionDirections(session),
            watch: watch ?? activity.watch(),
            monitor: socketMonitor)
    }

    private func awaitSessionProgress(
        _ plan: SessionWaitPlan,
        until deadline: ContinuousClock.Instant,
        cancellable: Bool = true,
        holdingOperation: Bool = false,
        isInteractive: Bool = false,
        waitingFor: String = "socket"
    ) async throws {
        if SSHDiagnostics.isEnabled, let context = SSHDiagnosticOperation.current {
            let directions = [
                plan.directions.contains(.read) ? "read" : nil,
                plan.directions.contains(.write) ? "write" : nil,
            ].compactMap { $0 }.joined(separator: "/")
            context.recordWait("\(waitingFor) \(directions)")
        }
#if DEBUG
        if let hold = nextSessionWaitHoldForTesting {
            nextSessionWaitHoldForTesting = nil
            do {
                try await hold()
            } catch {
                if error as? SSHError == .timedOut { noteTimedOutOnce() }
                throw error
            }
        }
#endif
        if let monitor = plan.monitor {
            try await monitor.wait(
                directions: plan.directions,
                until: deadline,
                cancellable: cancellable,
                holdingOperation: holdingOperation,
                isInteractive: isInteractive,
                watching: plan.watch,
                onTimeout: SSHDiagnostics.isEnabled ? SSHDiagnosticOperation.current?.noteTimeout : nil)
        } else {
            try await plan.socket?.wait(
                for: plan.directions,
                until: deadline,
                cancellable: cancellable,
                watching: plan.watch,
                onTimeout: SSHDiagnostics.isEnabled ? SSHDiagnosticOperation.current?.noteTimeout : nil)
        }
    }

    private func sessionDirections(_ session: OpaquePointer) -> SocketDirections {
        let rawDirections = libssh2_session_block_directions(session)
        var directions: SocketDirections = []
        if rawDirections & LIBSSH2_SESSION_BLOCK_INBOUND != 0 {
            directions.insert(.read)
        }
        if rawDirections & LIBSSH2_SESSION_BLOCK_OUTBOUND != 0 {
            directions.insert(.write)
        }
        if directions.isEmpty { directions = [.read, .write] }
        return directions
    }

    private func sessionReportsOutbound(_ session: OpaquePointer) -> Bool {
        libssh2_session_block_directions(session) & LIBSSH2_SESSION_BLOCK_OUTBOUND != 0
    }

    private func requireSession() throws -> OpaquePointer {
        guard valid, let session else { throw SSHError.connectionInvalidated }
        return session
    }

    private func allocateTransportSendOwner() -> UInt64 {
        stateMachine.allocateTransportSendOwner()
    }

    private func notePacketProducingResult(
        _ result: Int32,
        owner: UInt64,
        session: OpaquePointer,
        drain: (() -> Int32?)? = nil,
        clearOnEAGAINWithoutOutbound: Bool = false
    ) -> TransportSendOwnerDisposition {
        if SSHDiagnostics.isEnabled {
            SSHDiagnosticOperation.current?.recordResult(result)
        }
        let effects = stateMachine.recordPacketResult(
            code: result,
            owner: owner,
            hasOutbound: sessionReportsOutbound(session),
            clearOnEAGAINWithoutOutbound: clearOnEAGAINWithoutOutbound)
        switch effects.drainUpdate {
        case .none:
            break
        case .set:
            if let drain {
                transportSendDrain = drain
            } else if transportSendOwner == owner, transportSendDrain == nil {
                transportSendDrain = nil
            }
        case .clear:
            transportSendDrain = nil
        }
        resumeTransportSendAdmissionWaiters(effects.admissionWaitersToWake)
        return effects.disposition
    }

    private func notePacketProducingResultLazy(
        _ result: Int32,
        owner: UInt64,
        session: OpaquePointer,
        clearOnEAGAINWithoutOutbound: Bool = false,
        makeDrain: () -> (() -> Int32?)
    ) -> TransportSendOwnerDisposition {
        if SSHDiagnostics.isEnabled {
            SSHDiagnosticOperation.current?.recordResult(result)
        }
        let effects = stateMachine.recordPacketResult(
            code: result,
            owner: owner,
            hasOutbound: sessionReportsOutbound(session),
            clearOnEAGAINWithoutOutbound: clearOnEAGAINWithoutOutbound)
        switch effects.drainUpdate {
        case .none:
            break
        case .set:
            transportSendDrain = makeDrain()
        case .clear:
            transportSendDrain = nil
        }
        resumeTransportSendAdmissionWaiters(effects.admissionWaitersToWake)
        return effects.disposition
    }

    static func transportSendOwnerDisposition(
        result: Int32,
        isCurrentOwner: Bool,
        hasOutbound: Bool
    ) -> TransportSendOwnerDisposition {
        SessionDriverStateMachine.transportSendOwnerDisposition(
            result: result,
            isCurrentOwner: isCurrentOwner,
            hasOutbound: hasOutbound)
    }

    private func applyTransportSendOwnerDisposition(
        _ disposition: TransportSendOwnerDisposition
    ) {
        if disposition == .invalidate { invalidateResources() }
    }

    private func notePacketProducingWrite(
        _ written: Int,
        owner: UInt64,
        session: OpaquePointer,
        drain: (() -> Int32?)? = nil,
        clearOnEAGAINWithoutOutbound: Bool = false
    ) -> TransportSendOwnerDisposition {
        if written == Int(LIBSSH2_ERROR_EAGAIN) {
            return notePacketProducingResult(
                LIBSSH2_ERROR_EAGAIN,
                owner: owner,
                session: session,
                drain: drain,
                clearOnEAGAINWithoutOutbound: clearOnEAGAINWithoutOutbound)
        } else if written >= 0 {
            return notePacketProducingResult(
                0,
                owner: owner,
                session: session,
                drain: drain,
                clearOnEAGAINWithoutOutbound: clearOnEAGAINWithoutOutbound)
        } else {
            return notePacketProducingResult(
                Int32(clamping: written),
                owner: owner,
                session: session,
                drain: drain,
                clearOnEAGAINWithoutOutbound: clearOnEAGAINWithoutOutbound)
        }
    }

    private func notePacketProducingWriteLazy(
        _ written: Int,
        owner: UInt64,
        session: OpaquePointer,
        clearOnEAGAINWithoutOutbound: Bool = false,
        makeDrain: () -> (() -> Int32?)
    ) -> TransportSendOwnerDisposition {
        if written == Int(LIBSSH2_ERROR_EAGAIN) {
            return notePacketProducingResultLazy(
                LIBSSH2_ERROR_EAGAIN,
                owner: owner,
                session: session,
                clearOnEAGAINWithoutOutbound: clearOnEAGAINWithoutOutbound,
                makeDrain: makeDrain)
        } else if written >= 0 {
            return notePacketProducingResultLazy(
                0,
                owner: owner,
                session: session,
                clearOnEAGAINWithoutOutbound: clearOnEAGAINWithoutOutbound,
                makeDrain: makeDrain)
        } else {
            return notePacketProducingResultLazy(
                Int32(clamping: written),
                owner: owner,
                session: session,
                clearOnEAGAINWithoutOutbound: clearOnEAGAINWithoutOutbound,
                makeDrain: makeDrain)
        }
    }

    private func clearTransportSendOwner() {
        transportSendDrain = nil
        resumeTransportSendAdmissionWaiters(stateMachine.clearTransportSendOwner())
    }

    private func waitForTransportSendAdmission(
        owner: UInt64,
        deadline: ContinuousClock.Instant,
        cancellable: Bool,
        priority: OperationPriority = .normal
    ) async throws {
        while true {
            switch stateMachine.requestTransportSendAdmission(owner: owner) {
            case .admitted:
                return
            case .rejectInvalidated:
                throw SSHError.connectionInvalidated
            case .wait(let waiterID):
                _ = try requireSession()
                if cancellable {
                    try checkProgress(deadline: deadline)
                } else if ContinuousClock.now >= deadline {
                    throw noteTimedOut()
                }
                SSHDiagnosticOperation.current?.recordWait("transport send admission")
                do {
                    try await waitForTransportSendAdmissionSignal(
                        id: waiterID,
                        owner: owner,
                        deadline: deadline,
                        cancellable: cancellable)
                } catch {
                    if error as? SSHError == .timedOut { noteTimedOutOnce() }
                    await acquireOperation(priority: priority)
                    throw error
                }
                await acquireOperation(priority: priority)
                if cancellable {
                    try checkProgress(deadline: deadline)
                } else if ContinuousClock.now >= deadline {
                    throw noteTimedOut()
                }
                guard valid else { throw SSHError.connectionInvalidated }
            }
        }
    }

    private func waitForTransportSendAdmissionSignal(
        id: UInt64,
        owner: UInt64,
        deadline: ContinuousClock.Instant,
        cancellable: Bool
    ) async throws {
        if cancellable {
            try await withTaskCancellationHandler {
                try await parkTransportSendAdmissionWaiterUntilDeadline(
                    id: id,
                    owner: owner,
                    deadline: deadline,
                    cancellable: true)
            } onCancel: {
                Task {
                    await self.resumeTransportSendAdmissionWaiter(
                        id: id,
                        .failure(SSHError.cancelled))
                }
            }
        } else {
            try await parkTransportSendAdmissionWaiterUntilDeadline(
                id: id,
                owner: owner,
                deadline: deadline,
                cancellable: false)
        }
    }

    private func parkTransportSendAdmissionWaiterUntilDeadline(
        id: UInt64,
        owner: UInt64,
        deadline: ContinuousClock.Instant,
        cancellable: Bool
    ) async throws {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, any Error>) in
            guard !cancellable || !Task.isCancelled else {
                releaseOperation()
                continuation.resume(throwing: SSHError.cancelled)
                return
            }
            guard stateMachine.registerTransportSendAdmissionWaiter(id: id, owner: owner) else {
                releaseOperation()
                continuation.resume(returning: ())
                return
            }
            let deadlineTask = Task {
                do {
                    try await Task.sleep(until: deadline, clock: .continuous)
                } catch {
                    return
                }
                self.resumeTransportSendAdmissionWaiter(id: id, .failure(SSHError.timedOut))
            }
            transportSendAdmissionWaiters[id] = DriverWaiter(
                continuation: continuation,
                deadlineTask: deadlineTask)
            releaseOperation()
        }
    }

    private func resumeTransportSendAdmissionWaiter(
        id: UInt64,
        _ result: Result<Void, any Error>
    ) {
        _ = stateMachine.removeTransportSendAdmissionWaiter(id: id)
        guard let waiter = transportSendAdmissionWaiters.removeValue(forKey: id) else { return }
        waiter.deadlineTask.cancel()
        waiter.continuation.resume(with: result)
    }

    private func resumeTransportSendAdmissionWaiters(_ ids: [UInt64]) {
        for id in ids {
            guard let waiter = transportSendAdmissionWaiters.removeValue(forKey: id) else { continue }
            waiter.deadlineTask.cancel()
            waiter.continuation.resume(with: .success(()))
        }
    }

    /// Drives the exact owning libssh2 call to a non-`EAGAIN` result, or
    /// invalidates. Cancellation and timeout never clear ownership by themselves.
    private func finishOwnedSendIfNeeded(
        owner: UInt64,
        drive: () -> Int32
    ) async {
        await finishOwnedSendIfNeeded(owner: owner, drive: { drive() as Int32? })
    }

    private func finishOwnedSendIfNeeded(
        owner: UInt64,
        drive: () -> Int32?
    ) async {
        guard transportSendOwner == owner else { return }
#if DEBUG
        if let hold = nextOwnedDrainHoldForTesting {
            nextOwnedDrainHoldForTesting = nil
            do {
                try await hold()
            } catch {
                abandonOwnedSend(owner: owner, drive: drive)
                return
            }
        }
#endif
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        do {
            while transportSendOwner == owner {
                if ContinuousClock.now >= deadline {
                    abandonOwnedSend(owner: owner, drive: drive)
                    return
                }
                guard valid else { return }
                guard let result = drive() else {
                    invalidateResources()
                    return
                }
                let session = try requireSession()
                let disposition = notePacketProducingResult(
                    result,
                    owner: owner,
                    session: session)
                if disposition == .invalidate {
                    abandonOwnedSend(owner: owner, drive: drive)
                    return
                }
                applyTransportSendOwnerDisposition(disposition)
                if result != LIBSSH2_ERROR_EAGAIN { return }
                try await waitForSession(
                    session,
                    deadline: deadline,
                    cancellable: false)
            }
        } catch {
            abandonOwnedSend(owner: owner, drive: drive)
        }
    }

    /// Completes the one pending packet through its exact owning call while
    /// native I/O is redirected locally, then synchronously frees the session.
    private func abandonOwnedSend(
        owner: UInt64,
        drive: () -> Int32?
    ) {
        if transportSendOwner == owner, let session {
            transportSendDrain = nil
            heeler_libssh2_prepare_session_abandonment(session)
            _ = drive()
        }
        invalidateResources()
    }

    private func claimChannelOpenSlot(
        deadline: ContinuousClock.Instant,
        cancellable: Bool,
        priority: OperationPriority = .normal
    ) async throws -> UInt64 {
        if cancellable, Task.isCancelled { throw SSHError.cancelled }
        let openID: UInt64
        while true {
            switch stateMachine.requestChannelOpenSlot(priority: priority) {
            case .rejectInvalidated:
                throw SSHError.connectionInvalidated
            case .acquired(let acquiredID):
                openID = acquiredID
            case .wait(let waiterID):
                if cancellable {
                    try checkProgress(deadline: deadline)
                } else if ContinuousClock.now >= deadline {
                    throw noteTimedOut()
                }
                SSHDiagnosticOperation.current?.recordWait("channel open admission")
                do {
                    try await waitForChannelOpenSlot(
                        id: waiterID,
                        deadline: deadline,
                        cancellable: cancellable,
                        priority: priority)
                } catch {
                    if error as? SSHError == .timedOut { noteTimedOutOnce() }
                    await acquireOperation(priority: priority)
                    resumeNextChannelOpenWaiterIfIdle()
                    throw error
                }
                await acquireOperation(priority: priority)
#if DEBUG
                if let error = nextResumedChannelOpenWaiterErrorForTesting {
                    nextResumedChannelOpenWaiterErrorForTesting = nil
                    resumeNextChannelOpenWaiterIfIdle()
                    throw error
                }
#endif
                do {
                    if cancellable {
                        try checkProgress(deadline: deadline)
                    } else if ContinuousClock.now >= deadline {
                        throw noteTimedOut()
                    }
                    guard stateMachine.canOpenChannel else { throw SSHError.connectionInvalidated }
                } catch {
                    resumeNextChannelOpenWaiterIfIdle()
                    throw error
                }
                continue
            }
            break
        }
#if DEBUG
        if let hold = nextChannelOpenSlotHoldForTesting {
            nextChannelOpenSlotHoldForTesting = nil
            releaseOperation()
            do {
                try await hold()
            } catch {
                await acquireOperation(priority: priority)
                releaseChannelOpenSlot(openID)
                throw error
            }
            await acquireOperation(priority: priority)
        }
#endif
        return openID
    }

    private func waitForChannelOpenSlot(
        id: UInt64,
        deadline: ContinuousClock.Instant,
        cancellable: Bool,
        priority: OperationPriority
    ) async throws {
        if cancellable {
            try await withTaskCancellationHandler {
#if DEBUG
                await holdChannelOpenWaiterRegistrationForTestingIfNeeded()
#endif
                try await parkChannelOpenWaiterUntilDeadline(
                    id: id,
                    deadline: deadline,
                    cancellable: true,
                    priority: priority)
            } onCancel: {
                Task { await self.resumeChannelOpenWaiter(id: id, .failure(SSHError.cancelled)) }
            }
        } else {
            try await parkChannelOpenWaiterUntilDeadline(
                id: id,
                deadline: deadline,
                cancellable: false,
                priority: priority)
        }
    }

    private func parkChannelOpenWaiterUntilDeadline(
        id: UInt64,
        deadline: ContinuousClock.Instant,
        cancellable: Bool,
        priority: OperationPriority
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            guard !cancellable || !Task.isCancelled else {
                releaseOperation()
                continuation.resume(throwing: SSHError.cancelled)
                return
            }
            guard stateMachine.registerChannelOpenWaiter(id: id, priority: priority) else {
                releaseOperation()
                continuation.resume(returning: ())
                return
            }
            let deadlineTask = Task {
                do {
                    try await Task.sleep(until: deadline, clock: .continuous)
                } catch {
                    return
                }
                self.resumeChannelOpenWaiter(id: id, .failure(SSHError.timedOut))
            }
            channelOpenWaiters[id] = DriverWaiter(
                continuation: continuation,
                deadlineTask: deadlineTask)
            releaseOperation()
        }
    }

    private func resumeChannelOpenWaiter(id: UInt64, _ result: Result<Void, any Error>) {
        _ = stateMachine.removeChannelOpenWaiter(id: id)
        guard let waiter = channelOpenWaiters.removeValue(forKey: id) else { return }
        waiter.deadlineTask.cancel()
        waiter.continuation.resume(with: result)
    }

    private func releaseChannelOpenSlot(_ openID: UInt64) {
        if let nextWaiter = stateMachine.releaseChannelOpenSlot(id: openID) {
            resumeChannelOpenWaiters([nextWaiter])
        }
    }

    private func resumeNextChannelOpenWaiterIfIdle() {
        if let nextWaiter = stateMachine.popNextChannelOpenWaiterIfIdle() {
            resumeChannelOpenWaiters([nextWaiter])
        }
    }

    private func resumeChannelOpenWaiters(_ ids: [UInt64]) {
        for id in ids {
            guard let waiter = channelOpenWaiters.removeValue(forKey: id) else { continue }
            waiter.deadlineTask.cancel()
            waiter.continuation.resume(with: .success(()))
        }
    }

    private func waitForPTYTeardownSignal(
        waiterID: UInt64,
        ptyID: UInt64,
        deadline: ContinuousClock.Instant
    ) async throws {
        guard ContinuousClock.now < deadline else { throw noteTimedOut() }
        SSHDiagnosticOperation.current?.recordWait("PTY teardown completion")
        do {
            try await parkPTYTeardownWaiter(
                id: waiterID,
                ptyID: ptyID,
                deadline: deadline)
        } catch {
            if error as? SSHError == .timedOut { noteTimedOutOnce() }
            await acquireOperation()
            throw error
        }
        await acquireOperation()
        guard ContinuousClock.now < deadline else { throw noteTimedOut() }
        guard valid else { throw SSHError.connectionInvalidated }
    }

    private func parkPTYTeardownWaiter(
        id: UInt64,
        ptyID: UInt64,
        deadline: ContinuousClock.Instant
    ) async throws {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, any Error>) in
            guard stateMachine.registerPTYTeardownWaiter(id: id, ptyID: ptyID) else {
                releaseOperation()
                continuation.resume(returning: ())
                return
            }
            let deadlineTask = Task {
                do {
                    try await Task.sleep(until: deadline, clock: .continuous)
                } catch {
                    return
                }
                self.resumePTYTeardownWaiter(
                    id: id,
                    .failure(SSHError.timedOut))
            }
            ptyTeardownWaiters[id] = DriverWaiter(
                continuation: continuation,
                deadlineTask: deadlineTask)
            releaseOperation()
        }
    }

    private func resumePTYTeardownWaiter(
        id: UInt64,
        _ result: Result<Void, any Error>
    ) {
        _ = stateMachine.removePTYTeardownWaiter(id: id)
        guard let waiter = ptyTeardownWaiters.removeValue(forKey: id) else { return }
        waiter.deadlineTask.cancel()
        waiter.continuation.resume(with: result)
    }

    private func resumePTYTeardownWaiters(_ ids: [UInt64]) {
        for id in ids {
            guard let waiter = ptyTeardownWaiters.removeValue(forKey: id) else { continue }
            waiter.deadlineTask.cancel()
            waiter.continuation.resume(with: .success(()))
        }
    }

    private func registerOneShot(
        channel: OpaquePointer,
        session: OpaquePointer
    ) throws -> UInt64 {
        guard let id = stateMachine.registerOneShotChannel() else {
            throw SSHError.connectionInvalidated
        }
        oneShotChannels[id] = OneShotChannel(
            channel: channel,
            session: session)
        return id
    }

    private func removeOneShot(_ id: UInt64) {
        stateMachine.removeOneShotChannel(id: id)
        oneShotChannels.removeValue(forKey: id)
    }

    private func resolveChannel(
        _ identity: ChannelIdentity,
        allowClosing: Bool = false
    ) throws -> OpaquePointer {
        let session = try requireSession()
        switch identity {
        case .oneShot(let id):
            guard
                stateMachine.canAccessChannel(.init(kind: .oneShot, id: id), allowClosing: allowClosing),
                let entry = oneShotChannels[id],
                entry.session == session
            else {
                throw SSHError.channelFailed
            }
            return entry.channel
        case .pty(let id):
            guard
                stateMachine.canAccessChannel(.init(kind: .pty, id: id), allowClosing: allowClosing),
                let state = ptyChannels[id]
            else {
                throw SSHError.channelFailed
            }
            return state.channel
        case .streamLocal(let id):
            guard
                stateMachine.canAccessChannel(.init(kind: .streamLocal, id: id), allowClosing: allowClosing),
                let state = streamLocalChannels[id]
            else {
                throw SSHError.channelFailed
            }
            return state.channel
        }
    }

    private static func rawChannelWrite(
        _ channel: OpaquePointer,
        data: Data,
        offset: Int
    ) -> Int {
        data.withUnsafeBytes { bytes -> Int in
            guard let baseAddress = bytes.baseAddress else { return 0 }
            return libssh2_channel_write_ex(
                channel,
                0,
                baseAddress.advanced(by: offset).assumingMemoryBound(to: CChar.self),
                data.count - offset)
        }
    }

    private static func rawChannelWriteOnce(
        _ channel: OpaquePointer,
        data: Data,
        offset: Int
    ) -> Int32 {
        let written = rawChannelWrite(channel, data: data, offset: offset)
        if written == Int(LIBSSH2_ERROR_EAGAIN) { return LIBSSH2_ERROR_EAGAIN }
        if written >= 0 { return 0 }
        return Int32(clamping: written)
    }

    private static func rawChannelReadOnce(
        _ channel: OpaquePointer,
        stream: Int32,
        maximumBytes: Int
    ) -> Int32 {
        var scratch = [UInt8](repeating: 0, count: max(1, maximumBytes))
        let count = scratch.withUnsafeMutableBytes { bytes -> Int in
            guard let baseAddress = bytes.baseAddress else { return 0 }
            return libssh2_channel_read_ex(
                channel,
                stream,
                baseAddress.assumingMemoryBound(to: CChar.self),
                bytes.count)
        }
        if count == Int(LIBSSH2_ERROR_EAGAIN) { return LIBSSH2_ERROR_EAGAIN }
        if count >= 0 { return 0 }
        return Int32(clamping: count)
    }

    private static func rawSFTPReadOnce(_ file: OpaquePointer) -> Int32 {
        var scratch = [UInt8](repeating: 0, count: 64 * 1_024)
        let read = scratch.withUnsafeMutableBytes { bytes -> Int in
            guard let baseAddress = bytes.baseAddress else { return 0 }
            return libssh2_sftp_read(
                file,
                baseAddress.assumingMemoryBound(to: CChar.self),
                bytes.count)
        }
        if read == Int(LIBSSH2_ERROR_EAGAIN) { return LIBSSH2_ERROR_EAGAIN }
        if read >= 0 { return 0 }
        return Int32(clamping: read)
    }

    private static func rawSFTPWriteOnce(
        _ file: OpaquePointer,
        data: Data,
        offset: Int,
        chunkLength: Int = maxSFTPWriteChunkBytes
    ) -> Int32 {
        let clampedLength = min(data.count - offset, chunkLength)
        let written = data.withUnsafeBytes { bytes -> Int in
            guard let baseAddress = bytes.baseAddress else { return 0 }
            return libssh2_sftp_write(
                file,
                baseAddress.advanced(by: offset).assumingMemoryBound(to: CChar.self),
                clampedLength)
        }
        if written == Int(LIBSSH2_ERROR_EAGAIN) { return LIBSSH2_ERROR_EAGAIN }
        if written >= 0 { return 0 }
        return Int32(clamping: written)
    }

    private static func rawSFTPInitOnce(_ session: OpaquePointer) -> Int32 {
        if let sftp = libssh2_sftp_init(session) {
            _ = libssh2_sftp_shutdown(sftp)
            return 0
        }
        return libssh2_session_last_errno(session)
    }

    private static func rawSFTPOpenOnce(
        session: OpaquePointer,
        sftp: OpaquePointer,
        path: String,
        flags: UInt,
        permissions: Int,
        openType: Int32
    ) -> Int32 {
        let opened = path.withCString { pathPointer in
            libssh2_sftp_open_ex(
                sftp,
                pathPointer,
                UInt32(path.utf8.count),
                flags,
                permissions,
                openType)
        }
        if let opened {
            _ = libssh2_sftp_close_handle(opened)
            return 0
        }
        return libssh2_session_last_errno(session)
    }

    private static func rawChannelOpenOnce(
        session: OpaquePointer,
        open: (_ session: OpaquePointer) -> OpaquePointer?
    ) -> Int32 {
        if let channel = open(session) {
            _ = libssh2_channel_free(channel)
            return 0
        }
        return libssh2_session_last_errno(session)
    }

    private func writeChannel(
        _ channel: OpaquePointer,
        data: Data,
        offset: Int
    ) -> Int {
        Self.rawChannelWrite(channel, data: data, offset: offset)
    }

    private func writeChannelOnce(
        identity: ChannelIdentity,
        data: Data,
        offset: Int
    ) -> Int32? {
        guard let channel = try? resolveChannel(identity) else { return nil }
        return Self.rawChannelWriteOnce(channel, data: data, offset: offset)
    }

    private func readSFTPOnce(sftpID: UInt64, fileID: UInt64) -> Int32? {
        guard let file = sftpClients[sftpID]?.files[fileID] else { return nil }
        return Self.rawSFTPReadOnce(file)
    }

    private func writeSFTPOnce(
        sftpID: UInt64,
        fileID: UInt64,
        data: Data,
        offset: Int,
        chunkLength: Int = maxSFTPWriteChunkBytes
    ) -> Int32? {
        guard let file = sftpClients[sftpID]?.files[fileID] else { return nil }
        return Self.rawSFTPWriteOnce(file, data: data, offset: offset, chunkLength: chunkLength)
    }

    private func sampleTransportSendOwnerIfNeeded() {
#if DEBUG
        guard ownerSamplesForTesting != nil else { return }
        let outboundPending: Bool
        if let session {
            outboundPending = sessionReportsOutbound(session)
        } else {
            outboundPending = false
        }
        ownerSamplesForTesting?.append(
            TransportSendOwnerSample(
                hasOwner: transportSendOwner != nil,
                isValid: valid,
                outboundPending: outboundPending))
#endif
    }

#if DEBUG
    private func holdOutboundWriteParkForTestingIfNeeded() async {
        guard let hold = nextOutboundWriteParkHoldForTesting else { return }
        nextOutboundWriteParkHoldForTesting = nil
        await hold()
    }

    private func holdOneShotEstablishedForTestingIfNeeded() async throws {
        guard let hold = nextOneShotEstablishedHoldForTesting else { return }
        nextOneShotEstablishedHoldForTesting = nil
        try await hold()
    }
#endif

    private func extractHostKey(_ session: OpaquePointer) throws -> SSHHostKey {
        var length = 0
        var type: Int32 = 0
        guard
            let keyPointer = libssh2_session_hostkey(session, &length, &type),
            length > 0,
            let methodPointer = libssh2_session_methods(session, LIBSSH2_METHOD_HOSTKEY)
        else {
            throw SSHError.algorithmNegotiationFailed
        }
        return SSHHostKey(
            algorithm: String(cString: methodPointer),
            key: Data(bytes: keyPointer, count: length))
    }

    private func openSessionChannel(
        windowBytes: UInt32 = bulkChannelWindowBytes,
        priority: OperationPriority = .normal,
        deadline: ContinuousClock.Instant
    ) async throws -> OpaquePointer {
        try await openChannel(step: "channel open", priority: priority, deadline: deadline) { _, _ in
            .channelFailed
        } open: { session in
            libssh2_channel_open_ex(
                session,
                "session",
                UInt32("session".utf8.count),
                windowBytes,
                32 * 1024,
                nil,
                0)
        }
    }

    private func openStreamLocalChannel(
        socketPath: String,
        priority: OperationPriority = .normal,
        deadline: ContinuousClock.Instant
    ) async throws -> OpaquePointer {
        try await openChannel(priority: priority, deadline: deadline) { code, _ in
            mappedStreamLocalOpenError(code)
        } open: { session in
            socketPath.withCString { socketPathPointer in
                libssh2_channel_direct_streamlocal_ex(
                    session,
                    socketPathPointer,
                    "127.0.0.1",
                    0)
            }
        }
    }

    private func openChannel(
        step: String? = nil,
        priority: OperationPriority = .normal,
        deadline: ContinuousClock.Instant,
        failure: (_ code: Int32, _ session: OpaquePointer) -> SSHError,
        open: @escaping (_ session: OpaquePointer) -> OpaquePointer?
    ) async throws -> OpaquePointer {
        let opened = try await driveChannelOpen(
            step: step,
            priority: priority,
            deadline: deadline,
            failure: failure,
            open: open)
        if !opened.callerLeft, stateMachine.canOpenChannel {
            return opened.channel
        }
        do {
            try await cleanChannel(
                opened.channel,
                session: opened.session,
                deadline: ContinuousClock.now.advanced(by: Self.nonExecCleanupBudget),
                cancellable: false,
                yieldingOperation: true,
                priority: .interactive)
        } catch {
            invalidateResources()
        }
        throw SettledChannelOpenError(
            underlying: opened.callerLeft ? .cancelled : .connectionInvalidated)
    }

    private func driveChannelOpen(
        step: String?,
        priority: OperationPriority,
        deadline: ContinuousClock.Instant,
        failure: (_ code: Int32, _ session: OpaquePointer) -> SSHError,
        open: @escaping (_ session: OpaquePointer) -> OpaquePointer?
    ) async throws -> (channel: OpaquePointer, session: OpaquePointer, callerLeft: Bool) {
        let openID: UInt64
        do {
            openID = try await claimChannelOpenSlot(
                deadline: deadline,
                cancellable: true,
                priority: priority)
        } catch {
            throw SettledChannelOpenError(underlying: normalize(error))
        }
        defer { releaseChannelOpenSlot(openID) }
        if let step { diagnosticStep = step }
        let owner = allocateTransportSendOwner()
        var abandonedUntil: ContinuousClock.Instant?
        func abandon() {
            guard stateMachine.abandonChannelOpen(id: openID) else { return }
            abandonedUntil = min(
                deadline,
                ContinuousClock.now.advanced(by: Self.abandonedChannelOpenBudget))
        }
        func interruption(_ error: any Error) -> any Error {
            guard abandonedUntil != nil, error as? SSHError == .timedOut else { return error }
            return SSHError.cancelled
        }
        func drive() -> Int32? {
            guard let session = self.session else { return nil }
            return Self.rawChannelOpenOnce(session: session, open: open)
        }
        while true {
            if stateMachine.activeChannelOpenPhase(id: openID) == .inFlight,
               abandonedUntil == nil,
               Task.isCancelled
            {
                abandon()
            }
            if let abandonedUntil {
                if ContinuousClock.now >= abandonedUntil {
                    if transportSendOwner == owner {
                        abandonOwnedSend(owner: owner, drive: drive)
                    }
                    throw interruption(noteTimedOut())
                }
            } else {
                do {
                    try checkProgress(deadline: deadline)
                } catch {
                    if transportSendOwner == owner {
                        abandonOwnedSend(owner: owner, drive: drive)
                    }
                    throw error
                }
            }
            do {
                try await waitForTransportSendAdmission(
                    owner: owner,
                    deadline: abandonedUntil ?? deadline,
                    cancellable: abandonedUntil == nil,
                    priority: priority)
            } catch {
                if stateMachine.activeChannelOpenPhase(id: openID) == .inFlight,
                   abandonedUntil == nil,
                   error as? SSHError == .cancelled
                {
                    abandon()
                    continue
                }
                if transportSendOwner == owner {
                    abandonOwnedSend(owner: owner, drive: drive)
                }
                throw interruption(error)
            }
            let session = try requireSession()
            let drain: () -> Int32? = {
                Self.rawChannelOpenOnce(session: session, open: open)
            }
            if let channel = open(session) {
                let disposition = notePacketProducingResult(
                    0,
                    owner: owner,
                    session: session,
                    drain: drain)
                applyTransportSendOwnerDisposition(disposition)
                return (channel, session, stateMachine.isChannelOpenAbandoned(id: openID))
            }

            let code = libssh2_session_last_errno(session)
            let openFailure = code == LIBSSH2_ERROR_EAGAIN ? nil : failure(code, session)
            let disposition = notePacketProducingResult(
                code,
                owner: owner,
                session: session,
                drain: drain)
            if let openFailure {
                noteFailure(code)
                applyTransportSendOwnerDisposition(disposition)
                throw openFailure
            }
            stateMachine.markChannelOpenInFlight(id: openID)
            do {
                try await waitForSessionYielding(
                    session,
                    deadline: abandonedUntil ?? deadline,
                    cancellable: abandonedUntil == nil,
                    priority: priority)
            } catch {
                if abandonedUntil == nil, error as? SSHError == .cancelled {
                    abandon()
                    continue
                }
                if transportSendOwner == owner {
                    abandonOwnedSend(owner: owner, drive: drive)
                }
                throw interruption(error)
            }
        }
    }

    /// Two causes arrive on the same failure path and the errno is all that
    /// separates them. SSH forwarding policy or a stale socket refuses this one
    /// channel and leaves the session healthy, so the callers must spare it;
    /// a socket-level loss means there is no session left to spare, and
    /// reporting it as a refusal is what lets `isReusable` stay true on a dead
    /// connection. `mappedSFTPError` splits the same two cases the same way,
    /// down to the verdict it returns for the loss.
    ///
    /// `mapSessionError` is deliberately not consulted: it classifies
    /// handshake- and authentication-class codes and funnels everything else
    /// into `.connectionFailed`, which would erase the `.streamLocalOpenFailed`
    /// the socket diagnostic above this layer keys on.
    private func mappedStreamLocalOpenError(_ code: Int32) -> SSHError {
        if isConnectionLoss(code) { return .connectionInvalidated }
        return .streamLocalOpenFailed
    }

    private func startExec(
        identity: ChannelIdentity,
        command: String,
        priority: OperationPriority = .normal,
        deadline: ContinuousClock.Instant
    ) async throws {
        diagnosticStep = "exec request"
        let result = try await repeatUntilCompleteYielding(
            deadline: deadline,
            priority: priority,
            identity: identity
        ) { channel in
            command.withCString { commandPointer in
                libssh2_channel_process_startup(
                    channel,
                    "exec",
                    UInt32("exec".utf8.count),
                    commandPointer,
                    UInt32(command.utf8.count))
            }
        }
        guard result == 0 else {
            noteFailure(result)
            throw SSHError.channelFailed
        }
    }

    private func configurePTY(
        identity: ChannelIdentity,
        terminal: String,
        columns: Int,
        rows: Int,
        priority: OperationPriority = .normal,
        deadline: ContinuousClock.Instant
    ) async throws {
        diagnosticStep = "PTY request"
        let mergeChannel = try resolveChannel(identity)
        let mergeResult = libssh2_channel_handle_extended_data2(
            mergeChannel,
            LIBSSH2_CHANNEL_EXTENDED_DATA_MERGE)
        guard mergeResult == 0 else { throw SSHError.channelFailed }

        let result = try await repeatUntilCompleteYielding(
            deadline: deadline,
            priority: priority,
            identity: identity
        ) { channel in
            terminal.withCString { terminalPointer in
                libssh2_channel_request_pty_ex(
                    channel,
                    terminalPointer,
                    UInt32(terminal.utf8.count),
                    nil,
                    0,
                    Int32(columns),
                    Int32(rows),
                    0,
                    0)
            }
        }
        guard result == 0 else { throw SSHError.channelFailed }
    }

    private func exchange(
        identity: ChannelIdentity,
        input: Data,
        deadline: ContinuousClock.Instant,
        priority: OperationPriority = .normal
    ) async throws -> SSHExecResult {
        diagnosticStep = "exchange"
        let isInteractive = priority == .interactive
        var inputOffset = 0
        var sentEOF = false
        var stdout = Data()
        var stderr = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        let writeOwner = allocateTransportSendOwner()
        let eofOwner = allocateTransportSendOwner()
        let stdoutOwner = allocateTransportSendOwner()
        let stderrOwner = allocateTransportSendOwner()

        func drainOwnedSends(inputOffset: Int) async {
            await finishOwnedSendIfNeeded(owner: writeOwner) {
                writeChannelOnce(identity: identity, data: input, offset: inputOffset)
            }
            await finishOwnedSendIfNeeded(owner: eofOwner) {
                guard let channel = try? resolveChannel(identity) else { return nil }
                return libssh2_channel_send_eof(channel)
            }
            await finishOwnedSendIfNeeded(owner: stdoutOwner) {
                guard let channel = try? resolveChannel(identity) else { return nil }
                var scratch = [UInt8](repeating: 0, count: 16 * 1024)
                return readOnce(channel: channel, stream: 0, buffer: &scratch)
            }
            await finishOwnedSendIfNeeded(owner: stderrOwner) {
                guard let channel = try? resolveChannel(identity) else { return nil }
                var scratch = [UInt8](repeating: 0, count: 16 * 1024)
                return readOnce(
                    channel: channel,
                    stream: Int32(SSH_EXTENDED_DATA_STDERR),
                    buffer: &scratch)
            }
        }

        #if DEBUG
        if let stderr = nextExchangeStderrOwnerForTesting {
            nextExchangeStderrOwnerForTesting = nil
            stateMachine.forceTransportSendOwnerForTesting(stderr ? stderrOwner : stdoutOwner)
            if let hold = nextExchangeOwnedReadHoldForTesting {
                nextExchangeOwnedReadHoldForTesting = nil
                await hold()
            }
        }
        #endif

        while true {
            do {
                try checkProgress(deadline: deadline)
                let roundWatch = activity.watch()
                var madeProgress = false
                var skipReads = false
                let resumingRead = transportSendOwner == stdoutOwner || transportSendOwner == stderrOwner

                if !resumingRead, inputOffset < input.count {
                    try await waitForTransportSendAdmission(
                        owner: writeOwner,
                        deadline: deadline,
                        cancellable: true,
                        priority: priority)
                    let channel = try resolveChannel(identity)
                    let session = try requireSession()
                    let currentOffset = inputOffset
                    let written = writeChannel(channel, data: input, offset: currentOffset)
                    let disposition = notePacketProducingWrite(
                        written,
                        owner: writeOwner,
                        session: session,
                        drain: { Self.rawChannelWriteOnce(channel, data: input, offset: currentOffset) })
                    applyTransportSendOwnerDisposition(disposition)
                    if written > 0 {
                        inputOffset += written
                        madeProgress = true
                    } else if written != Int(LIBSSH2_ERROR_EAGAIN) {
                        throw SSHError.channelFailed
                    } else if transportSendOwner == writeOwner {
                        skipReads = true
                    }
                } else if !resumingRead, !sentEOF {
                    try await waitForTransportSendAdmission(
                        owner: eofOwner,
                        deadline: deadline,
                        cancellable: true,
                        priority: priority)
                    let channel = try resolveChannel(identity)
                    let session = try requireSession()
                    let result = libssh2_channel_send_eof(channel)
                    let disposition = notePacketProducingResult(
                        result,
                        owner: eofOwner,
                        session: session,
                        drain: { libssh2_channel_send_eof(channel) })
                    applyTransportSendOwnerDisposition(disposition)
                    if result == 0 {
                        sentEOF = true
                        madeProgress = true
                    } else if result != LIBSSH2_ERROR_EAGAIN {
                        throw SSHError.channelFailed
                    } else if transportSendOwner == eofOwner {
                        skipReads = true
                    }
                }

                if !skipReads {
                    if transportSendOwner != stderrOwner {
                        try await waitForTransportSendAdmission(
                            owner: stdoutOwner,
                            deadline: deadline,
                            cancellable: true,
                            priority: priority)
                        let stdoutChannel = try resolveChannel(identity)
                        let session = try requireSession()
                        let stdoutRead = try readAvailableNoting(
                            channel: stdoutChannel,
                            stream: 0,
                            buffer: &buffer,
                            owner: stdoutOwner,
                            session: session)
                        if stdoutRead.count > 0 {
                            stdout.append(stdoutRead)
                            madeProgress = true
                        }
                    }
                    if transportSendOwner != stdoutOwner {
                        try await waitForTransportSendAdmission(
                            owner: stderrOwner,
                            deadline: deadline,
                            cancellable: true,
                            priority: priority)
                        #if DEBUG
                        if exchangeStderrReadDrainForTesting == .armed, sentEOF, !madeProgress,
                           stdout.isEmpty, !stderr.isEmpty {
                            exchangeStderrReadDrainForTesting = .off
                            let held = try await readThroughServerCloseForTesting(
                                identity: identity,
                                stream: Int32(SSH_EXTENDED_DATA_STDERR),
                                owner: stderrOwner,
                                capacity: buffer.count,
                                deadline: deadline)
                            if !held.data.isEmpty {
                                stderr.append(held.data)
                                madeProgress = true
                            }
                            if held.leftReplyQueued { exchangeStderrReadDrainForTesting = .tookReply }
                        }
                        #endif
                        let stderrChannel = try resolveChannel(identity)
                        let stderrSession = try requireSession()
                        let stderrRead = try readAvailableNoting(
                            channel: stderrChannel,
                            stream: Int32(SSH_EXTENDED_DATA_STDERR),
                            buffer: &buffer,
                            owner: stderrOwner,
                            session: stderrSession)
                        if stderrRead.count > 0 {
                            stderr.append(stderrRead)
                            madeProgress = true
                        }
                    }
                }

                // Ending a read's send skipped this round's input, and that
                // read may have queued the other stream's data. Retry at once
                // instead of waiting for a socket edge that already passed.
                if resumingRead, transportSendOwner != stdoutOwner,
                   transportSendOwner != stderrOwner {
                    madeProgress = true
                }

                let eofChannel = try resolveChannel(identity)
                let ownsSend = transportSendOwner == writeOwner || transportSendOwner == eofOwner
                    || transportSendOwner == stdoutOwner || transportSendOwner == stderrOwner
                if !ownsSend, libssh2_channel_eof(eofChannel) == 1 {
                    let exitStatus = try await exitStatusAfterChannelClose(
                        identity: identity,
                        deadline: deadline,
                        priority: priority)
                    return SSHExecResult(
                        stdout: stdout,
                        stderr: stderr,
                        exitStatus: exitStatus,
                        reachedEOF: true)
                }

                let plan = sessionWaitPlan(try requireSession(), watching: roundWatch)
                if madeProgress {
                    releaseOperation()
                    await Task.yield()
                    await acquireOperation(priority: priority)
                } else {
                    releaseOperation()
                    do {
                        try await awaitSessionProgress(plan, until: deadline, isInteractive: isInteractive)
                    } catch {
                        let drainInputOffset = inputOffset
                        await acquireOperation(priority: priority)
                        await drainOwnedSends(inputOffset: drainInputOffset)
                        throw error
                    }
                    await acquireOperation(priority: priority)
                }
            } catch {
                await drainOwnedSends(inputOffset: inputOffset)
                throw error
            }
        }
    }

    private func exchangeResponseLine(
        identity: ChannelIdentity,
        request: Data,
        maximumResponseBytes: Int,
        deadline: ContinuousClock.Instant,
        priority: OperationPriority = .normal,
        beforeRequestWrite: (@Sendable () async throws -> Void)? = nil,
        onRequestWritten: (@Sendable () async -> Void)? = nil
    ) async throws -> Data {
        diagnosticStep = "response exchange"
        let isInteractive = priority == .interactive
        var requestOffset = 0
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        var didAnnounceWrite = false
        let writeOwner = allocateTransportSendOwner()
        let readOwner = allocateTransportSendOwner()

        try await beforeRequestWrite?()

        func drainOwnedSends(requestOffset: Int) async {
            await finishOwnedSendIfNeeded(owner: writeOwner) {
                writeChannelOnce(identity: identity, data: request, offset: requestOffset)
            }
            await finishOwnedSendIfNeeded(owner: readOwner) {
                guard let channel = try? resolveChannel(identity) else { return nil }
                var scratch = [UInt8](repeating: 0, count: 16 * 1024)
                return readOnce(channel: channel, stream: 0, buffer: &scratch)
            }
        }

        while true {
            do {
                try checkProgress(deadline: deadline)
                var madeProgress = false
                var skipRead = false
                let resumingRead = transportSendOwner == readOwner

                if !resumingRead, requestOffset < request.count {
                    try await waitForTransportSendAdmission(
                        owner: writeOwner,
                        deadline: deadline,
                        cancellable: true,
                        priority: priority)
                    let channel = try resolveChannel(identity)
                    let session = try requireSession()
                    let currentOffset = requestOffset
                    let written = writeChannel(channel, data: request, offset: currentOffset)
                    let disposition = notePacketProducingWrite(
                        written,
                        owner: writeOwner,
                        session: session,
                        drain: { Self.rawChannelWriteOnce(channel, data: request, offset: currentOffset) })
                    applyTransportSendOwnerDisposition(disposition)
                    if written > 0 {
                        requestOffset += written
                        madeProgress = true
                    } else if written != Int(LIBSSH2_ERROR_EAGAIN) {
                        throw SSHError.channelFailed
                    } else if transportSendOwner == writeOwner {
                        skipRead = true
                    }
                }
                if requestOffset == request.count, !didAnnounceWrite {
                    didAnnounceWrite = true
                    await onRequestWritten?()
                }

                if !skipRead {
                    try await waitForTransportSendAdmission(
                        owner: readOwner,
                        deadline: deadline,
                        cancellable: true,
                        priority: priority)
                    let channel = try resolveChannel(identity)
                    let session = try requireSession()
                    let received = try readAvailableNoting(
                        channel: channel,
                        stream: 0,
                        buffer: &buffer,
                        owner: readOwner,
                        session: session)
                    if !received.isEmpty {
                        response.append(received)
                        madeProgress = true
                        if let newline = response.firstIndex(of: 0x0A) {
                            let lineLength = response.distance(
                                from: response.startIndex,
                                to: newline) + 1
                            guard lineLength <= maximumResponseBytes else {
                                throw SSHError.responseTooLarge(limit: maximumResponseBytes)
                            }
                            return Data(response.prefix(lineLength))
                        }
                        guard response.count <= maximumResponseBytes else {
                            throw SSHError.responseTooLarge(limit: maximumResponseBytes)
                        }
                    }
                }
                if resumingRead, transportSendOwner != readOwner {
                    madeProgress = true
                }

                if libssh2_channel_eof(try resolveChannel(identity)) == 1 {
                    throw SSHError.unexpectedEOF
                }

                let plan = sessionWaitPlan(try requireSession())
                if madeProgress {
                    releaseOperation()
                    await Task.yield()
                    await acquireOperation(priority: priority)
                } else {
                    releaseOperation()
                    do {
                        try await awaitSessionProgress(plan, until: deadline, isInteractive: isInteractive)
                    } catch {
                        let drainRequestOffset = requestOffset
                        await acquireOperation(priority: priority)
                        #if DEBUG
                        try await runStreamLocalTimeoutHookForTestingIfNeeded(error)
                        #endif
                        await drainOwnedSends(requestOffset: drainRequestOffset)
                        throw error
                    }
                    await acquireOperation(priority: priority)
                }
            } catch {
                #if DEBUG
                try await runStreamLocalTimeoutHookForTestingIfNeeded(error)
                #endif
                await drainOwnedSends(requestOffset: requestOffset)
                throw error
            }
        }
    }

    private func readAvailableNoting(
        channel: OpaquePointer,
        stream: Int32,
        buffer: inout [UInt8],
        owner: UInt64,
        session: OpaquePointer,
        failure: (Int) -> SSHError = { _ in .channelFailed }
    ) throws -> Data {
        let drainBytes = max(1, buffer.count)
        let count = rawChannelRead(channel: channel, stream: stream, buffer: &buffer)
        let disposition = notePacketProducingWrite(
            count,
            owner: owner,
            session: session,
            drain: { Self.rawChannelReadOnce(channel, stream: stream, maximumBytes: drainBytes) },
            clearOnEAGAINWithoutOutbound: true)
        applyTransportSendOwnerDisposition(disposition)
        if count > 0 { return Data(buffer.prefix(count)) }
        if count == 0 || count == Int(LIBSSH2_ERROR_EAGAIN) { return Data() }
        throw failure(count)
    }

    private func channelIOFailure(_ result: Int) -> SSHError {
        switch Int32(clamping: result) {
        case LIBSSH2_ERROR_SOCKET_SEND, LIBSSH2_ERROR_SOCKET_RECV,
            LIBSSH2_ERROR_SOCKET_DISCONNECT:
            invalidateResources()
            return .connectionInvalidated
        default:
            return .channelFailed
        }
    }

    private func readAvailableDrainingNoting(
        channel: OpaquePointer,
        stream: Int32,
        maximumBytes: Int,
        owner: UInt64,
        session: OpaquePointer,
        failure: (Int) -> SSHError = { _ in .channelFailed }
    ) throws -> Data {
        guard maximumBytes > 0 else { return Data() }
        if maximumBytes <= Self.maxRetainedReadScratchBytes {
            if readScratch.count < maximumBytes {
                readScratch = [UInt8](repeating: 0, count: maximumBytes)
            }
            var totalRead = 0
            while totalRead < maximumBytes {
                let remaining = maximumBytes - totalRead
                let count = readScratch.withUnsafeMutableBytes { bytes -> Int in
                    guard let baseAddress = bytes.baseAddress else { return 0 }
                    return libssh2_channel_read_ex(
                        channel,
                        stream,
                        baseAddress.advanced(by: totalRead).assumingMemoryBound(to: CChar.self),
                        remaining)
                }
                let disposition = notePacketProducingWriteLazy(
                    count,
                    owner: owner,
                    session: session,
                    clearOnEAGAINWithoutOutbound: true,
                    makeDrain: { { Self.rawChannelReadOnce(channel, stream: stream, maximumBytes: remaining) } })
                applyTransportSendOwnerDisposition(disposition)
                if count > 0 {
                    totalRead += count
                    continue
                }
                if count == 0 || count == Int(LIBSSH2_ERROR_EAGAIN) {
                    break
                }
                if totalRead > 0 {
                    break
                }
                throw failure(count)
            }
            guard totalRead > 0 else { return Data() }
            return readScratch.withUnsafeBytes { bytes in
                guard let baseAddress = bytes.baseAddress else { return Data() }
                return Data(bytes: baseAddress, count: totalRead)
            }
        }
        var buffer = [UInt8](repeating: 0, count: maximumBytes)
        var totalRead = 0
        while totalRead < maximumBytes {
            let remaining = maximumBytes - totalRead
            let count = buffer.withUnsafeMutableBytes { bytes -> Int in
                guard let baseAddress = bytes.baseAddress else { return 0 }
                return libssh2_channel_read_ex(
                    channel,
                    stream,
                    baseAddress.advanced(by: totalRead).assumingMemoryBound(to: CChar.self),
                    remaining)
            }
            let disposition = notePacketProducingWriteLazy(
                count,
                owner: owner,
                session: session,
                clearOnEAGAINWithoutOutbound: true,
                makeDrain: { { Self.rawChannelReadOnce(channel, stream: stream, maximumBytes: remaining) } })
            applyTransportSendOwnerDisposition(disposition)
            if count > 0 {
                totalRead += count
                continue
            }
            if count == 0 || count == Int(LIBSSH2_ERROR_EAGAIN) {
                break
            }
            if totalRead > 0 {
                break
            }
            throw failure(count)
        }
        guard totalRead > 0 else { return Data() }
        return buffer.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return Data() }
            return Data(bytes: baseAddress, count: totalRead)
        }
    }

    private func discardAvailableDrainingNoting(
        channel: OpaquePointer,
        stream: Int32,
        maximumBytes: Int,
        owner: UInt64,
        session: OpaquePointer,
        failure: (Int) -> SSHError = { _ in .channelFailed }
    ) throws -> Int {
        guard maximumBytes > 0 else { return 0 }
        let scratchSize = min(maximumBytes, Self.maxRetainedReadScratchBytes)
        if readScratch.count < scratchSize {
            readScratch = [UInt8](repeating: 0, count: scratchSize)
        }
        var totalDiscarded = 0
        while totalDiscarded < maximumBytes {
            let remaining = min(scratchSize, maximumBytes - totalDiscarded)
            let count = readScratch.withUnsafeMutableBytes { bytes -> Int in
                guard let baseAddress = bytes.baseAddress else { return 0 }
                return libssh2_channel_read_ex(
                    channel,
                    stream,
                    baseAddress.assumingMemoryBound(to: CChar.self),
                    remaining)
            }
            let disposition = notePacketProducingWriteLazy(
                count,
                owner: owner,
                session: session,
                clearOnEAGAINWithoutOutbound: true,
                makeDrain: { { Self.rawChannelReadOnce(channel, stream: stream, maximumBytes: remaining) } })
            applyTransportSendOwnerDisposition(disposition)
            if count > 0 {
                totalDiscarded += count
                continue
            }
            if count == 0 || count == Int(LIBSSH2_ERROR_EAGAIN) {
                break
            }
            if totalDiscarded > 0 {
                break
            }
            throw failure(count)
        }
        return totalDiscarded
    }

    private func readAvailableNoting(
        channel: OpaquePointer,
        stream: Int32,
        maximumBytes: Int,
        owner: UInt64,
        session: OpaquePointer,
        failure: (Int) -> SSHError = { _ in .channelFailed }
    ) throws -> Data {
        let (count, chunk) = rawChannelReadCapturing(
            channel: channel,
            stream: stream,
            maximumBytes: maximumBytes,
            capture: true)
        let disposition = notePacketProducingWriteLazy(
            count,
            owner: owner,
            session: session,
            clearOnEAGAINWithoutOutbound: true,
            makeDrain: { { Self.rawChannelReadOnce(channel, stream: stream, maximumBytes: maximumBytes) } })
        applyTransportSendOwnerDisposition(disposition)
        if count > 0 { return chunk ?? Data() }
        if count == 0 || count == Int(LIBSSH2_ERROR_EAGAIN) { return Data() }
        throw failure(count)
    }

    private func readOnce(
        channel: OpaquePointer,
        stream: Int32,
        maximumBytes: Int
    ) -> Int32 {
        let count = rawChannelReadCapturing(
            channel: channel,
            stream: stream,
            maximumBytes: maximumBytes,
            capture: false).count
        if count == Int(LIBSSH2_ERROR_EAGAIN) { return LIBSSH2_ERROR_EAGAIN }
        if count >= 0 { return 0 }
        return Int32(clamping: count)
    }

    private func rawChannelReadCapturing(
        channel: OpaquePointer,
        stream: Int32,
        maximumBytes: Int,
        capture: Bool
    ) -> (count: Int, data: Data?) {
        if maximumBytes <= Self.maxRetainedReadScratchBytes {
            if readScratch.count < maximumBytes {
                readScratch = [UInt8](repeating: 0, count: maximumBytes)
            }
            let count = readScratch.withUnsafeMutableBytes { bytes -> Int in
                guard let baseAddress = bytes.baseAddress else { return 0 }
                return libssh2_channel_read_ex(
                    channel,
                    stream,
                    baseAddress.assumingMemoryBound(to: CChar.self),
                    min(bytes.count, maximumBytes))
            }
            if capture, count > 0 {
                return (count, Data(readScratch.prefix(count)))
            }
            return (count, nil)
        }
        var buffer = [UInt8](repeating: 0, count: maximumBytes)
        let count = rawChannelRead(channel: channel, stream: stream, buffer: &buffer)
        if capture, count > 0 {
            return (count, Data(buffer.prefix(count)))
        }
        return (count, nil)
    }

    private func rawSFTPReadCapturing(
        file: OpaquePointer,
        maximumBytes: Int
    ) -> (read: Int, data: Data) {
        if maximumBytes <= Self.maxRetainedReadScratchBytes {
            if readScratch.count < maximumBytes {
                readScratch = [UInt8](repeating: 0, count: maximumBytes)
            }
            let read = readScratch.withUnsafeMutableBytes { bytes -> Int in
                guard let baseAddress = bytes.baseAddress else { return 0 }
                return libssh2_sftp_read(
                    file,
                    baseAddress.assumingMemoryBound(to: CChar.self),
                    min(bytes.count, maximumBytes))
            }
            return (read, read > 0 ? Data(readScratch.prefix(read)) : Data())
        }
        var buffer = [UInt8](repeating: 0, count: maximumBytes)
        let read = buffer.withUnsafeMutableBytes { bytes -> Int in
            guard let baseAddress = bytes.baseAddress else { return 0 }
            return libssh2_sftp_read(
                file,
                baseAddress.assumingMemoryBound(to: CChar.self),
                bytes.count)
        }
        return (read, read > 0 ? Data(buffer.prefix(read)) : Data())
    }

    private func readOnce(
        channel: OpaquePointer,
        stream: Int32,
        buffer: inout [UInt8]
    ) -> Int32 {
        let count = rawChannelRead(channel: channel, stream: stream, buffer: &buffer)
        if count == Int(LIBSSH2_ERROR_EAGAIN) { return LIBSSH2_ERROR_EAGAIN }
        if count >= 0 { return 0 }
        return Int32(clamping: count)
    }

    private func rawChannelRead(
        channel: OpaquePointer,
        stream: Int32,
        buffer: inout [UInt8]
    ) -> Int {
        buffer.withUnsafeMutableBytes { bytes -> Int in
            guard let baseAddress = bytes.baseAddress else { return 0 }
            return libssh2_channel_read_ex(
                channel,
                stream,
                baseAddress.assumingMemoryBound(to: CChar.self),
                bytes.count)
        }
    }

    /// Close the remote channel, wait for the peer to acknowledge close, then
    /// read exit status. Remote EOF can precede the exit-status request, so
    /// status is only reliable after wait_closed.
    private func exitStatusAfterChannelClose(
        identity: ChannelIdentity,
        deadline: ContinuousClock.Instant,
        allowClosing: Bool = false,
        priority: OperationPriority = .normal
    ) async throws -> Int32 {
        diagnosticStep = "channel close"
        let closeResult = try await repeatUntilCompleteYielding(
            deadline: deadline,
            priority: priority,
            identity: identity,
            allowClosing: allowClosing
        ) {
            libssh2_channel_close($0)
        }
        guard closeResult == 0 || closeResult == LIBSSH2_ERROR_CHANNEL_CLOSED else {
            throw SSHError.channelFailed
        }
        #if DEBUG
        await holdChannelCloseSentForTestingIfNeeded()
        #endif
        diagnosticStep = "wait closed"
        let waitResult = try await repeatUntilCompleteYielding(
            deadline: deadline,
            priority: priority,
            identity: identity,
            allowClosing: allowClosing
        ) {
            libssh2_channel_wait_closed($0)
        }
        guard waitResult == 0 || waitResult == LIBSSH2_ERROR_CHANNEL_CLOSED else {
            throw SSHError.channelFailed
        }
        return Int32(libssh2_channel_get_exit_status(
            try resolveChannel(identity, allowClosing: allowClosing)))
    }

    private func cleanChannel(
        identity: ChannelIdentity,
        deadline: ContinuousClock.Instant,
        cancellable: Bool,
        allowClosing: Bool = false,
        priority: OperationPriority = .normal
    ) async throws {
        diagnosticStep = "channel close"
        let closeResult = try await repeatUntilCompleteYielding(
            deadline: deadline,
            cancellable: cancellable,
            priority: priority,
            identity: identity,
            allowClosing: allowClosing
        ) {
            libssh2_channel_close($0)
        }
        guard closeResult == 0 || closeResult == LIBSSH2_ERROR_CHANNEL_CLOSED else {
            throw SSHError.channelFailed
        }
        #if DEBUG
        await holdChannelCloseSentForTestingIfNeeded()
        #endif

        diagnosticStep = "channel free"
        let freeResult = try await repeatUntilCompleteYielding(
            deadline: deadline,
            cancellable: cancellable,
            priority: priority,
            identity: identity,
            allowClosing: allowClosing
        ) {
            libssh2_channel_free($0)
        }
        guard freeResult == 0 else { throw SSHError.channelFailed }
    }

    private func cleanChannel(
        _ channel: OpaquePointer,
        session: OpaquePointer,
        deadline: ContinuousClock.Instant,
        cancellable: Bool,
        yieldingOperation: Bool,
        priority: OperationPriority = .normal
    ) async throws {
        diagnosticStep = "channel close"
        let closeResult = try await repeatUntilComplete(
            deadline: deadline,
            cancellable: cancellable,
            yieldingOperation: yieldingOperation,
            priority: priority
        ) {
            libssh2_channel_close(channel)
        }
        guard closeResult == 0 || closeResult == LIBSSH2_ERROR_CHANNEL_CLOSED else {
            throw SSHError.channelFailed
        }

        diagnosticStep = "channel free"
        let freeResult = try await repeatUntilComplete(
            deadline: deadline,
            cancellable: cancellable,
            yieldingOperation: yieldingOperation,
            priority: priority
        ) {
            libssh2_channel_free(channel)
        }
        guard freeResult == 0 else { throw SSHError.channelFailed }
    }

    private var missingSFTPResource: SSHError {
        valid && session != nil ? .channelFailed : .connectionInvalidated
    }

    private func beginSFTPUse(_ id: UInt64) throws {
        switch stateMachine.beginSFTPUse(id: id, hasSession: session != nil) {
        case .acquired:
            break
        case .rejectChannelFailed:
            throw SSHError.channelFailed
        case .rejectInvalidated:
            throw SSHError.connectionInvalidated
        }
    }

    private func endSFTPUse(_ id: UInt64) {
        resumeSFTPIdleWaiters(stateMachine.endSFTPUse(id: id))
    }

    private func resumeSFTPIdleWaiters(_ ids: [UInt64]) {
        for id in ids {
            guard let waiter = sftpIdleWaiters.removeValue(forKey: id) else { continue }
            waiter.deadlineTask.cancel()
            waiter.continuation.resume(with: .success(()))
        }
    }

    private func waitUntilSFTPIdle(
        id: UInt64,
        deadline: ContinuousClock.Instant,
        cancellable: Bool
    ) async throws {
        let priority = sftpPriority(for: id)
        while true {
            switch stateMachine.requestSFTPIdle(id: id) {
            case .idle:
                return
            case .rejectInvalidated:
                throw SSHError.connectionInvalidated
            case .wait(let waiterID):
                if cancellable {
                    try checkProgress(deadline: deadline)
                } else if ContinuousClock.now >= deadline {
                    throw noteTimedOut()
                }
                do {
                    try await waitForSFTPIdleSignal(
                        id: waiterID,
                        sftpID: id,
                        deadline: deadline,
                        cancellable: cancellable)
                } catch {
                    if error as? SSHError == .timedOut { noteTimedOutOnce() }
                    await acquireOperation(priority: priority)
                    throw error
                }
                await acquireOperation(priority: priority)
                if cancellable {
                    try checkProgress(deadline: deadline)
                } else if ContinuousClock.now >= deadline {
                    throw noteTimedOut()
                }
                guard valid else { throw SSHError.connectionInvalidated }
            }
        }
    }

    private func waitForSFTPIdleSignal(
        id: UInt64,
        sftpID: UInt64,
        deadline: ContinuousClock.Instant,
        cancellable: Bool
    ) async throws {
        if cancellable {
            try await withTaskCancellationHandler {
                try await parkSFTPIdleWaiterUntilDeadline(
                    id: id,
                    sftpID: sftpID,
                    deadline: deadline,
                    cancellable: true)
            } onCancel: {
                Task { await self.resumeSFTPIdleWaiter(id: id, .failure(SSHError.cancelled)) }
            }
        } else {
            try await parkSFTPIdleWaiterUntilDeadline(
                id: id,
                sftpID: sftpID,
                deadline: deadline,
                cancellable: false)
        }
    }

    private func parkSFTPIdleWaiterUntilDeadline(
        id: UInt64,
        sftpID: UInt64,
        deadline: ContinuousClock.Instant,
        cancellable: Bool
    ) async throws {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, any Error>) in
            guard !cancellable || !Task.isCancelled else {
                releaseOperation()
                continuation.resume(throwing: SSHError.cancelled)
                return
            }
            guard stateMachine.registerSFTPIdleWaiter(id: id, sftpID: sftpID) else {
                releaseOperation()
                continuation.resume(returning: ())
                return
            }
            let deadlineTask = Task {
                do {
                    try await Task.sleep(until: deadline, clock: .continuous)
                } catch {
                    return
                }
                self.resumeSFTPIdleWaiter(id: id, .failure(SSHError.timedOut))
            }
            sftpIdleWaiters[id] = DriverWaiter(
                continuation: continuation,
                deadlineTask: deadlineTask)
            releaseOperation()
        }
    }

    private func resumeSFTPIdleWaiter(
        id: UInt64,
        _ result: Result<Void, any Error>
    ) {
        _ = stateMachine.removeSFTPIdleWaiter(id: id)
        guard let waiter = sftpIdleWaiters.removeValue(forKey: id) else { return }
        waiter.deadlineTask.cancel()
        waiter.continuation.resume(with: result)
    }

    private func withSFTPUse<T: Sendable>(
        id: UInt64,
        deadline: ContinuousClock.Instant,
        _ body: () async throws -> T
    ) async throws -> T {
        let priority = sftpPriority(for: id)
        await acquireOperation(priority: priority)
        do {
            try await waitUntilSFTPIdle(
                id: id,
                deadline: deadline,
                cancellable: true)
            try beginSFTPUse(id)
        } catch {
            releaseOperation()
            throw error
        }
        releaseOperation()
        do {
            let result = try await body()
            await acquireOperation(priority: priority)
            endSFTPUse(id)
            releaseOperation()
            return result
        } catch {
            await acquireOperation(priority: priority)
            endSFTPUse(id)
            releaseOperation()
            throw error
        }
    }

    private func holdOwnedLoopTopForTestingIfNeeded(owner: UInt64) async throws {
#if DEBUG
        guard transportSendOwner == owner, let hold = nextOwnedLoopTopHoldForTesting else {
            return
        }
        nextOwnedLoopTopHoldForTesting = nil
        try await hold()
#else
        _ = owner
#endif
    }

    private func checkProgressFinishingOwnedSend(
        owner: UInt64,
        deadline: ContinuousClock.Instant,
        cancellable: Bool,
        drive: () -> Int32?
    ) async throws {
        do {
            try await holdOwnedLoopTopForTestingIfNeeded(owner: owner)
        } catch {
            let normalized = normalize(error)
            await finishOwnedSendIfNeeded(owner: owner, drive: drive)
            throw normalized
        }
        let cancelled = cancellable && Task.isCancelled
        let timedOut = ContinuousClock.now >= deadline
        guard cancelled || timedOut else { return }
        if timedOut && !cancelled { noteTimedOutOnce() }
        await finishOwnedSendIfNeeded(owner: owner, drive: drive)
        if cancelled { throw SSHError.cancelled }
        throw noteTimedOut()
    }

    @discardableResult
    private func repeatUntilCompleteHolding(
        deadline: ContinuousClock.Instant,
        cancellable: Bool = true,
        _ operation: @escaping () -> Int32
    ) async throws -> Int32 {
        let owner = allocateTransportSendOwner()
        while true {
            try await checkProgressFinishingOwnedSend(
                owner: owner,
                deadline: deadline,
                cancellable: cancellable,
                drive: operation)
            let session = try requireSession()
            let result = operation()
            let disposition = notePacketProducingResult(
                result,
                owner: owner,
                session: session,
                drain: { operation() })
            if result != LIBSSH2_ERROR_EAGAIN {
                applyTransportSendOwnerDisposition(disposition)
                return result
            }
            do {
                try await waitForSession(
                    session,
                    deadline: deadline,
                    cancellable: cancellable)
            } catch {
                await finishOwnedSendIfNeeded(owner: owner, drive: operation)
                throw error
            }
        }
    }

    @discardableResult
    private func repeatUntilCompleteHoldingSFTP(
        id: UInt64,
        deadline: ContinuousClock.Instant,
        cancellable: Bool = true,
        _ operation: @escaping (OpaquePointer) -> Int32
    ) async throws -> PacketOperationResult {
        let priority = sftpPriority(for: id)
        try await waitUntilSFTPIdle(
            id: id,
            deadline: deadline,
            cancellable: cancellable)
        try beginSFTPUse(id)
        defer { endSFTPUse(id) }
        let owner = allocateTransportSendOwner()
        var isOnSFTP = false
        var abandonedUntil: ContinuousClock.Instant?
        func abandon() {
            abandonedUntil = min(
                deadline,
                ContinuousClock.now.advanced(by: Self.abandonedChannelOpenBudget))
        }
        func drive() -> Int32? {
            guard let sftp = sftpClients[id]?.handle else { return nil }
            return operation(sftp)
        }
        while true {
            if isOnSFTP, cancellable, abandonedUntil == nil, Task.isCancelled { abandon() }
            if let abandonedUntil {
                if ContinuousClock.now >= abandonedUntil {
                    await finishOwnedSendIfNeeded(owner: owner, drive: drive)
                    await retireDesyncedSFTPClient(id: id)
                    throw SSHError.channelFailed
                }
            } else {
                do {
                    try await checkProgressFinishingOwnedSend(
                        owner: owner,
                        deadline: deadline,
                        cancellable: cancellable,
                        drive: drive)
                } catch {
                    if isOnSFTP {
                        await retireDesyncedSFTPClient(id: id)
                    }
                    throw error
                }
            }
            do {
                try await waitForTransportSendAdmission(
                    owner: owner,
                    deadline: abandonedUntil ?? deadline,
                    cancellable: cancellable && abandonedUntil == nil,
                    priority: priority)
            } catch {
                if isOnSFTP, cancellable, abandonedUntil == nil, error as? SSHError == .cancelled {
                    abandon()
                    continue
                }
                await finishOwnedSendIfNeeded(owner: owner, drive: drive)
                if abandonedUntil != nil {
                    await retireDesyncedSFTPClient(id: id)
                    throw SSHError.channelFailed
                }
                if isOnSFTP {
                    await retireDesyncedSFTPClient(id: id)
                }
                throw error
            }
            guard let sftp = sftpClients[id]?.handle else {
                if transportSendOwner == owner { invalidateResources() }
                throw missingSFTPResource
            }
            let session = try requireSession()
            let result = operation(sftp)
            let disposition = notePacketProducingResult(
                result,
                owner: owner,
                session: session,
                drain: { operation(sftp) })
            if result != LIBSSH2_ERROR_EAGAIN {
                if abandonedUntil != nil {
                    applyTransportSendOwnerDisposition(disposition)
                    if disposition == .invalidate {
                        invalidateResources()
                        throw SSHError.connectionInvalidated
                    }
                    throw SSHError.cancelled
                }
                return PacketOperationResult(
                    code: result,
                    disposition: disposition)
            }
            isOnSFTP = true
            do {
                try await waitForSessionYielding(
                    session,
                    deadline: abandonedUntil ?? deadline,
                    cancellable: cancellable && abandonedUntil == nil,
                    priority: priority)
            } catch {
                if cancellable, abandonedUntil == nil, error as? SSHError == .cancelled {
                    abandon()
                    continue
                }
                await finishOwnedSendIfNeeded(owner: owner, drive: drive)
                await retireDesyncedSFTPClient(id: id)
                if abandonedUntil != nil {
                    throw SSHError.channelFailed
                }
                throw error
            }
        }
    }

    @discardableResult
    private func repeatUntilComplete(
        deadline: ContinuousClock.Instant,
        cancellable: Bool = true,
        yieldingOperation: Bool = false,
        priority: OperationPriority = .normal,
        _ operation: @escaping () -> Int32
    ) async throws -> Int32 {
        let owner = allocateTransportSendOwner()
        while true {
            try await checkProgressFinishingOwnedSend(
                owner: owner,
                deadline: deadline,
                cancellable: cancellable,
                drive: operation)
            do {
                try await waitForTransportSendAdmission(
                    owner: owner,
                    deadline: deadline,
                    cancellable: cancellable,
                    priority: priority)
            } catch {
                await finishOwnedSendIfNeeded(owner: owner, drive: operation)
                throw error
            }
            let session = try requireSession()
            let result = operation()
            let disposition = notePacketProducingResult(
                result,
                owner: owner,
                session: session,
                drain: { operation() })
            if result != LIBSSH2_ERROR_EAGAIN {
                applyTransportSendOwnerDisposition(disposition)
                return result
            }
            do {
                if yieldingOperation {
                    try await waitForSessionYielding(
                        session,
                        deadline: deadline,
                        cancellable: cancellable,
                        priority: priority)
                } else {
                    try await waitForSession(
                        session,
                        deadline: deadline,
                        cancellable: cancellable)
                }
            } catch {
                await finishOwnedSendIfNeeded(owner: owner, drive: operation)
                throw error
            }
        }
    }

    @discardableResult
    private func repeatUntilCompleteYielding(
        deadline: ContinuousClock.Instant,
        cancellable: Bool = true,
        priority: OperationPriority = .normal,
        identity: ChannelIdentity,
        allowClosing: Bool = false,
        _ operation: @escaping (OpaquePointer) -> Int32
    ) async throws -> Int32 {
        let owner = allocateTransportSendOwner()
        func drive() -> Int32? {
            guard let channel = try? resolveChannel(identity, allowClosing: allowClosing) else {
                return nil
            }
            return operation(channel)
        }
        while true {
            try await checkProgressFinishingOwnedSend(
                owner: owner,
                deadline: deadline,
                cancellable: cancellable,
                drive: drive)
            do {
                try await waitForTransportSendAdmission(
                    owner: owner,
                    deadline: deadline,
                    cancellable: cancellable,
                    priority: priority)
            } catch {
                await finishOwnedSendIfNeeded(owner: owner, drive: drive)
                throw error
            }
            let channel = try resolveChannel(identity, allowClosing: allowClosing)
            let session = try requireSession()
            let result = operation(channel)
            let disposition = notePacketProducingResult(
                result,
                owner: owner,
                session: session,
                drain: { operation(channel) })
            if result != LIBSSH2_ERROR_EAGAIN {
                applyTransportSendOwnerDisposition(disposition)
                return result
            }
            let plan = sessionWaitPlan(session)
            releaseOperation()
            do {
                try await awaitSessionProgress(
                    plan,
                    until: deadline,
                    cancellable: cancellable,
                    isInteractive: priority == .interactive)
            } catch {
                await acquireOperation(priority: priority)
                await finishOwnedSendIfNeeded(owner: owner, drive: drive)
                throw error
            }
            await acquireOperation(priority: priority)
        }
    }

    private func repeatCompensationOperation(
        phase: SFTPCompensationPhase,
        deadline: ContinuousClock.Instant,
        cancellable: Bool,
        _ operation: @escaping () -> Int32
    ) async throws -> PacketOperationResult {
        let owner = allocateTransportSendOwner()
        while true {
            try await checkProgressFinishingOwnedSend(
                owner: owner,
                deadline: deadline,
                cancellable: cancellable,
                drive: operation)
            let session = try requireSession()
            let result = operation()
#if DEBUG
            try await runCompensationPhaseHookForTestingIfNeeded(phase)
#endif
            let disposition = notePacketProducingResult(
                result,
                owner: owner,
                session: session,
                drain: { operation() })
            if result != LIBSSH2_ERROR_EAGAIN {
                return PacketOperationResult(
                    code: result,
                    disposition: disposition)
            }
            do {
                try await waitForSession(
                    session,
                    deadline: deadline,
                    cancellable: cancellable)
            } catch {
                await finishOwnedSendIfNeeded(owner: owner, drive: operation)
                throw error
            }
        }
    }

#if DEBUG
    private func holdChannelOpenWaiterRegistrationForTestingIfNeeded() async {
        guard let hold = nextChannelOpenWaiterRegistrationHoldForTesting else { return }
        nextChannelOpenWaiterRegistrationHoldForTesting = nil
        await hold()
    }

    private func holdChannelTeardownForTestingIfNeeded() async {
        guard let hold = nextChannelTeardownHoldForTesting else { return }
        nextChannelTeardownHoldForTesting = nil
        releaseOperation()
        await hold()
        await acquireOperation()
    }

    private func holdChannelCloseSentForTestingIfNeeded() async {
        guard let hold = nextChannelCloseSentHoldForTesting else { return }
        nextChannelCloseSentHoldForTesting = nil
        await hold()
    }

    private func holdExecChannelAllocationForTestingIfNeeded() async throws {
        guard let hold = nextExecChannelAllocatedHoldForTesting else { return }
        nextExecChannelAllocatedHoldForTesting = nil
        try await hold()
    }

    private func holdExecCleanupForTestingIfNeeded() async throws {
        guard let hold = nextExecCleanupHoldForTesting else { return }
        nextExecCleanupHoldForTesting = nil
        try await hold()
    }

    private func runCompensationPhaseHookForTestingIfNeeded(
        _ phase: SFTPCompensationPhase
    ) async throws {
        let hook: (@Sendable () async throws -> Void)?
        switch phase {
        case .unlink:
            hook = nextCompensationUnlinkPhaseHookForTesting
            nextCompensationUnlinkPhaseHookForTesting = nil
        case .stat:
            hook = nextCompensationStatPhaseHookForTesting
            nextCompensationStatPhaseHookForTesting = nil
        }
        try await hook?()
    }
#endif

    private func waitForSession(
        _ session: OpaquePointer,
        deadline: ContinuousClock.Instant,
        cancellable: Bool = true
    ) async throws {
        try await awaitSessionProgress(
            sessionWaitPlan(session),
            until: deadline,
            cancellable: cancellable,
            holdingOperation: true)
    }

    private func waitForSessionYielding(
        _ session: OpaquePointer,
        deadline: ContinuousClock.Instant,
        cancellable: Bool = true,
        priority: OperationPriority = .normal
    ) async throws {
        let plan = sessionWaitPlan(session)
        releaseOperation()
        do {
            try await awaitSessionProgress(
                plan,
                until: deadline,
                cancellable: cancellable,
                isInteractive: priority == .interactive)
            await acquireOperation(priority: priority)
        } catch {
            await acquireOperation(priority: priority)
            throw error
        }
    }

    private func freeSession(
        _ session: OpaquePointer,
        deadline: ContinuousClock.Instant,
        cancellable: Bool
    ) async throws {
        diagnosticStep = "session free"
        let owner = allocateTransportSendOwner()
        while true {
            do {
                try await holdOwnedLoopTopForTestingIfNeeded(owner: owner)
            } catch {
                if transportSendOwner == owner {
                    invalidateResources()
                }
                throw normalize(error)
            }
            let cancelled = cancellable && Task.isCancelled
            let timedOut = ContinuousClock.now >= deadline
            if cancelled || timedOut {
                if timedOut && !cancelled { noteTimedOutOnce() }
                if transportSendOwner == owner {
                    invalidateResources()
                }
                if cancelled { throw SSHError.cancelled }
                throw noteTimedOut()
            }
            do {
                try await waitForTransportSendAdmission(
                    owner: owner,
                    deadline: deadline,
                    cancellable: cancellable)
            } catch {
                if transportSendOwner == owner {
                    invalidateResources()
                }
                throw error
            }
            let currentSession = try requireSession()
            guard currentSession == session else {
                throw SSHError.connectionInvalidated
            }
            let result = libssh2_session_free(session)
            if result == 0 {
                SSHDiagnosticOperation.current?.recordResult(0)
                self.session = nil
                if transportSendOwner == owner {
                    clearTransportSendOwner()
                }
                return
            }
            let disposition = notePacketProducingResult(
                result,
                owner: owner,
                session: session)
            if result != LIBSSH2_ERROR_EAGAIN {
                applyTransportSendOwnerDisposition(disposition)
                throw mapSessionError(result)
            }
            do {
                try await waitForSession(
                    session,
                    deadline: deadline,
                    cancellable: cancellable)
            } catch {
                if transportSendOwner == owner {
                    invalidateResources()
                }
                throw error
            }
        }
    }

    private func checkProgress(deadline: ContinuousClock.Instant) throws {
        if Task.isCancelled { throw SSHError.cancelled }
        if ContinuousClock.now >= deadline { throw noteTimedOut() }
    }

    private func mapAuthenticationError(_ code: Int32) -> SSHError {
        switch code {
        case LIBSSH2_ERROR_AUTHENTICATION_FAILED,
            LIBSSH2_ERROR_PASSWORD_EXPIRED,
            LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED,
            LIBSSH2_ERROR_KEYFILE_AUTH_FAILED:
            noteFailure(code)
            return .authenticationFailed
        default:
            return mapSessionError(code)
        }
    }

    // MARK: - Failure diagnostics (#343)

    private func withDiagnosticPhase<T>(
        _ phase: @autoclosure () -> String,
        budget: Duration? = nil,
        _ operation: () async throws -> T
    ) async rethrows -> T {
        guard SSHDiagnostics.isEnabled else {
            return try await operation()
        }
        let context = SSHDiagnosticOperation(phase: phase(), budget: budget)
        return try await SSHDiagnosticOperation.$current.withValue(context) {
            do {
                return try await operation()
            } catch {
                if error as? SSHError == .timedOut { context.noteTimeout() }
                throw error
            }
        }
    }

    private var diagnosticContext: String {
        SSHDiagnosticOperation.current?.context ?? "SSH operation"
    }

    /// The forwarding pump is the one operation that returns its failure
    /// instead of throwing it, so `withDiagnosticPhase` never observes it and
    /// `noteFailure` was never reached from here (#351). Report at the point
    /// of failure, where the task-local phase and its timings still belong to
    /// this pump; by the time `connectThrough` sees the result it has already
    /// aborted the transport and is in another task's scope.
    private func notePumpFailure(
        _ source: String,
        errnoCode: Int32? = nil,
        libssh2Code: Int32? = nil,
        toHost: Int,
        fromHost: Int
    ) {
        guard SSHDiagnostics.isEnabled else { return }
        var line = "\(diagnosticContext), \(source) failed"
        if let libssh2Code {
            line += ": \(Self.libssh2ErrorName(libssh2Code)) (\(libssh2Code))"
            if let session, let message = Self.lastErrorMessage(session), !message.isEmpty {
                line += ": \(message)"
            }
        } else if let errnoCode {
            let description = strerror(errnoCode).map { String(cString: $0) } ?? "unknown"
            line += ": errno \(errnoCode) (\(description))"
        }
        line += " after \(toHost) bytes to the Host and \(fromHost) bytes from it"
        if let context = SSHDiagnosticOperation.current { line += " \(context.timingDetails)" }
        SSHDiagnostics.note(line)
    }

    /// One line per failure: the phase, the raw libssh2 code by name, and the
    /// message libssh2 attached to it. The coarse `SSHError` the caller gets
    /// is unchanged; this is the detail it deliberately does not carry.
    private func noteFailure(_ code: Int32, includeHandshakeMethods: Bool = false) {
        guard SSHDiagnostics.isEnabled else { return }
        var line = "\(diagnosticContext) failed: \(Self.libssh2ErrorName(code)) (\(code))"
        if let session, let message = Self.lastErrorMessage(session), !message.isEmpty {
            line += ": \(message)"
        }
        if includeHandshakeMethods, let session {
            // Capture the active methods before handshake failure invalidates
            // the native session; an algorithm name contains no credentials.
            let kex = libssh2_session_methods(session, LIBSSH2_METHOD_KEX)
                .map { String(cString: $0) } ?? "none"
            let hostKey = libssh2_session_methods(session, LIBSSH2_METHOD_HOSTKEY)
                .map { String(cString: $0) } ?? "none"
            line += " [negotiated_kex=\(kex); negotiated_hostkey=\(hostKey)]"
        }
        if let context = SSHDiagnosticOperation.current { line += " \(context.timingDetails)" }
        let sinkStarted = includeHandshakeMethods ? ContinuousClock.now : nil
        SSHDiagnostics.note(line)
        if let sinkStarted {
            handshakeFailureDiagnosticDuration = sinkStarted.duration(to: ContinuousClock.now)
        }
    }

    /// A deadline can expire in a progress check, in a readiness timer, or in
    /// a waiter that another task resumes, and the same expiry is normalized
    /// again on the way out of the operation. One line per operation is the
    /// contract, so the first report wins within this operation's task scope.
    private func noteTimedOut() -> SSHError {
        noteTimedOutOnce()
        return .timedOut
    }

    private func noteTimedOutOnce() {
        SSHDiagnosticOperation.current?.noteTimeout()
    }

    private static func lastErrorMessage(_ session: OpaquePointer) -> String? {
        var messagePointer: UnsafeMutablePointer<CChar>?
        var messageLength: Int32 = 0
        _ = libssh2_session_last_error(session, &messagePointer, &messageLength, 0)
        guard let messagePointer, messageLength > 0 else { return nil }
        return String(
            decoding: Data(bytes: messagePointer, count: Int(messageLength)),
            as: UTF8.self)
    }

    private static func libssh2ErrorName(_ code: Int32) -> String {
        switch code {
        case LIBSSH2_ERROR_SOCKET_NONE: "LIBSSH2_ERROR_SOCKET_NONE"
        case LIBSSH2_ERROR_BANNER_RECV: "LIBSSH2_ERROR_BANNER_RECV"
        case LIBSSH2_ERROR_BANNER_SEND: "LIBSSH2_ERROR_BANNER_SEND"
        case LIBSSH2_ERROR_INVALID_MAC: "LIBSSH2_ERROR_INVALID_MAC"
        case LIBSSH2_ERROR_KEX_FAILURE: "LIBSSH2_ERROR_KEX_FAILURE"
        case LIBSSH2_ERROR_ALLOC: "LIBSSH2_ERROR_ALLOC"
        case LIBSSH2_ERROR_SOCKET_SEND: "LIBSSH2_ERROR_SOCKET_SEND"
        case LIBSSH2_ERROR_KEY_EXCHANGE_FAILURE: "LIBSSH2_ERROR_KEY_EXCHANGE_FAILURE"
        case LIBSSH2_ERROR_TIMEOUT: "LIBSSH2_ERROR_TIMEOUT"
        case LIBSSH2_ERROR_HOSTKEY_INIT: "LIBSSH2_ERROR_HOSTKEY_INIT"
        case LIBSSH2_ERROR_HOSTKEY_SIGN: "LIBSSH2_ERROR_HOSTKEY_SIGN"
        case LIBSSH2_ERROR_DECRYPT: "LIBSSH2_ERROR_DECRYPT"
        case LIBSSH2_ERROR_SOCKET_DISCONNECT: "LIBSSH2_ERROR_SOCKET_DISCONNECT"
        case LIBSSH2_ERROR_PROTO: "LIBSSH2_ERROR_PROTO"
        case LIBSSH2_ERROR_PASSWORD_EXPIRED: "LIBSSH2_ERROR_PASSWORD_EXPIRED"
        case LIBSSH2_ERROR_FILE: "LIBSSH2_ERROR_FILE"
        case LIBSSH2_ERROR_METHOD_NONE: "LIBSSH2_ERROR_METHOD_NONE"
        case LIBSSH2_ERROR_AUTHENTICATION_FAILED: "LIBSSH2_ERROR_AUTHENTICATION_FAILED"
        case LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED: "LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED"
        case LIBSSH2_ERROR_CHANNEL_OUTOFORDER: "LIBSSH2_ERROR_CHANNEL_OUTOFORDER"
        case LIBSSH2_ERROR_CHANNEL_FAILURE: "LIBSSH2_ERROR_CHANNEL_FAILURE"
        case LIBSSH2_ERROR_CHANNEL_REQUEST_DENIED: "LIBSSH2_ERROR_CHANNEL_REQUEST_DENIED"
        case LIBSSH2_ERROR_CHANNEL_UNKNOWN: "LIBSSH2_ERROR_CHANNEL_UNKNOWN"
        case LIBSSH2_ERROR_CHANNEL_WINDOW_EXCEEDED: "LIBSSH2_ERROR_CHANNEL_WINDOW_EXCEEDED"
        case LIBSSH2_ERROR_CHANNEL_PACKET_EXCEEDED: "LIBSSH2_ERROR_CHANNEL_PACKET_EXCEEDED"
        case LIBSSH2_ERROR_CHANNEL_CLOSED: "LIBSSH2_ERROR_CHANNEL_CLOSED"
        case LIBSSH2_ERROR_CHANNEL_EOF_SENT: "LIBSSH2_ERROR_CHANNEL_EOF_SENT"
        case LIBSSH2_ERROR_SCP_PROTOCOL: "LIBSSH2_ERROR_SCP_PROTOCOL"
        case LIBSSH2_ERROR_ZLIB: "LIBSSH2_ERROR_ZLIB"
        case LIBSSH2_ERROR_SOCKET_TIMEOUT: "LIBSSH2_ERROR_SOCKET_TIMEOUT"
        case LIBSSH2_ERROR_SFTP_PROTOCOL: "LIBSSH2_ERROR_SFTP_PROTOCOL"
        case LIBSSH2_ERROR_REQUEST_DENIED: "LIBSSH2_ERROR_REQUEST_DENIED"
        case LIBSSH2_ERROR_METHOD_NOT_SUPPORTED: "LIBSSH2_ERROR_METHOD_NOT_SUPPORTED"
        case LIBSSH2_ERROR_INVAL: "LIBSSH2_ERROR_INVAL"
        case LIBSSH2_ERROR_INVALID_POLL_TYPE: "LIBSSH2_ERROR_INVALID_POLL_TYPE"
        case LIBSSH2_ERROR_PUBLICKEY_PROTOCOL: "LIBSSH2_ERROR_PUBLICKEY_PROTOCOL"
        case LIBSSH2_ERROR_EAGAIN: "LIBSSH2_ERROR_EAGAIN"
        case LIBSSH2_ERROR_BUFFER_TOO_SMALL: "LIBSSH2_ERROR_BUFFER_TOO_SMALL"
        case LIBSSH2_ERROR_BAD_USE: "LIBSSH2_ERROR_BAD_USE"
        case LIBSSH2_ERROR_COMPRESS: "LIBSSH2_ERROR_COMPRESS"
        case LIBSSH2_ERROR_OUT_OF_BOUNDARY: "LIBSSH2_ERROR_OUT_OF_BOUNDARY"
        case LIBSSH2_ERROR_AGENT_PROTOCOL: "LIBSSH2_ERROR_AGENT_PROTOCOL"
        case LIBSSH2_ERROR_SOCKET_RECV: "LIBSSH2_ERROR_SOCKET_RECV"
        case LIBSSH2_ERROR_ENCRYPT: "LIBSSH2_ERROR_ENCRYPT"
        case LIBSSH2_ERROR_BAD_SOCKET: "LIBSSH2_ERROR_BAD_SOCKET"
        case LIBSSH2_ERROR_KNOWN_HOSTS: "LIBSSH2_ERROR_KNOWN_HOSTS"
        case LIBSSH2_ERROR_CHANNEL_WINDOW_FULL: "LIBSSH2_ERROR_CHANNEL_WINDOW_FULL"
        case LIBSSH2_ERROR_KEYFILE_AUTH_FAILED: "LIBSSH2_ERROR_KEYFILE_AUTH_FAILED"
        case LIBSSH2_ERROR_RANDGEN: "LIBSSH2_ERROR_RANDGEN"
        case LIBSSH2_ERROR_MISSING_USERAUTH_BANNER: "LIBSSH2_ERROR_MISSING_USERAUTH_BANNER"
        case LIBSSH2_ERROR_ALGO_UNSUPPORTED: "LIBSSH2_ERROR_ALGO_UNSUPPORTED"
        default: "libssh2 error"
        }
    }

    private func mapSessionError(
        _ code: Int32,
        includeHandshakeMethods: Bool = false
    ) -> SSHError {
        noteFailure(code, includeHandshakeMethods: includeHandshakeMethods)
        switch code {
        case LIBSSH2_ERROR_KEX_FAILURE,
            LIBSSH2_ERROR_METHOD_NONE,
            LIBSSH2_ERROR_METHOD_NOT_SUPPORTED,
            LIBSSH2_ERROR_ALGO_UNSUPPORTED:
            return .algorithmNegotiationFailed
        // libssh2 emits KEY_EXCHANGE_FAILURE only after it has selected the
        // algorithms and entered the chosen method's exchange_keys callback.
        // That callback's transport, protocol, or crypto error is wrapped by
        // this code, so it is not evidence that the peers had no common method.
        case LIBSSH2_ERROR_KEY_EXCHANGE_FAILURE:
            return .connectionFailed
        case LIBSSH2_ERROR_AUTHENTICATION_FAILED,
            LIBSSH2_ERROR_PASSWORD_EXPIRED:
            return .authenticationFailed
        default:
            return .connectionFailed
        }
    }

    private func checkSFTPResult(
        _ result: Int32,
        sftp: OpaquePointer,
        session: OpaquePointer
    ) throws {
        guard result == 0 else {
            let error = mappedSFTPError(sftp: sftp, code: result)
            if error == .connectionInvalidated { invalidateResources() }
            throw error
        }
        guard valid, self.session == session else { throw SSHError.connectionInvalidated }
    }

    private func checkSFTPResult(_ result: Int32, sftpID: UInt64) throws {
        guard valid, let session, let sftp = sftpClients[sftpID]?.handle else {
            throw missingSFTPResource
        }
        try checkSFTPResult(result, sftp: sftp, session: session)
    }

    private func checkSFTPResult(
        _ result: PacketOperationResult,
        sftpID: UInt64
    ) throws {
        do {
            try checkSFTPResult(result.code, sftpID: sftpID)
        } catch {
            applyTransportSendOwnerDisposition(result.disposition)
            throw error
        }
        applyTransportSendOwnerDisposition(result.disposition)
    }

    private func mappedSFTPError(sftp: OpaquePointer, code: Int32) -> SSHError {
        if isConnectionLoss(code) { return .connectionInvalidated }
        guard
            let status = Self.serverSFTPStatus(
                code: code, lastError: { UInt64(libssh2_sftp_last_error(sftp)) })
        else { return .channelFailed }
        return .sftpFailure(status: status)
    }

    /// The status the server answered a failed SFTP call with, or nil when
    /// the call failed before any status arrived.
    ///
    /// `libssh2_sftp_last_error` is only meaningful after
    /// `LIBSSH2_ERROR_SFTP_PROTOCOL`. After any other failure, such as a closed
    /// channel, it still reports `SSH_FX_OK` (0), which surfaced as
    /// "SFTP status 0" and as a refusal to check permissions for. That failure
    /// is the channel's, like a desynchronized one, so callers report
    /// `.channelFailed` for nil.
    static func serverSFTPStatus(code: Int32, lastError: () -> UInt64) -> UInt64? {
        guard code == LIBSSH2_ERROR_SFTP_PROTOCOL else { return nil }
        return lastError()
    }

    private func isConnectionLoss(_ code: Int32) -> Bool {
        switch code {
        case LIBSSH2_ERROR_SOCKET_NONE,
            LIBSSH2_ERROR_SOCKET_SEND,
            LIBSSH2_ERROR_SOCKET_DISCONNECT:
            true
        case LIBSSH2_ERROR_SOCKET_RECV:
            activity.transportReceiveFailed
        default:
            false
        }
    }

    private static func isValidSFTPPath(_ path: String) -> Bool {
        !path.isEmpty
            && !path.utf8.contains(0)
            && path.utf8.count <= Int(UInt32.max)
    }

    private static func isValidPermissions(_ permissions: UInt32) -> Bool {
        permissions & ~0o777 == 0
    }

    private func normalize(_ error: any Error) -> SSHError {
        let normalized: SSHError
        if let error = error as? SettledChannelOpenError {
            normalized = error.underlying
        } else if let error = error as? SSHError {
            normalized = error
        } else {
            normalized = .connectionFailed
        }
        if normalized == .timedOut { noteTimedOutOnce() }
        return normalized
    }

    /// The single verdict every `close*` teardown path takes on its own failure:
    /// `closePTY`, `closeStreamLocal`, `closeSFTP`, and `closeSFTPFile`.
    ///
    /// All four run on a budget their caller hands down, and every `deinit` in
    /// the package hands down the same `.seconds(2)` constant regardless of how
    /// fast the link is. Exhausting that budget arrives here as an ordinary
    /// `SSHError.timedOut` from `repeatUntilComplete`, which the shared
    /// `catch { invalidateResources() }` these four used to run could not tell
    /// from a genuine transport failure — so on a slow enough link, tearing down
    /// one abandoned upload took Events, Attach, and every other channel on the
    /// connection with it, and reported it as `.sshUnreachable` on whatever the
    /// user did next (#136).
    ///
    /// Running out of time is not evidence that the session is corrupt, so
    /// expiry spares it: the caller's own handle is already out of its map,
    /// which bounds the loss to the one channel that could not be drained.
    /// Every other failure still invalidates — a close that failed for a reason
    /// other than the clock says the session itself is no longer trustworthy.
    /// `mappedStreamLocalOpenError` and `mappedSFTPError` split their two causes
    /// on one signal the same way.
    private func teardownFailure(_ error: any Error) -> SSHError {
        let normalized = normalize(error)
        if normalized != .timedOut { invalidateResources() }
        return normalized
    }

    private func invalidateResources() {
        activity.keyboardInteractive.withLock { $0 }?.cancelForTask()
        if isRunningOffExecutorLibssh2Call {
            pendingDeferredInvalidation = true
            return
        }
        let pendingDrain = transportSendDrain
        transportSendDrain = nil
        if let session, let pendingDrain {
            heeler_libssh2_prepare_session_abandonment(session)
            _ = pendingDrain()
        }
        let effects = stateMachine.invalidate()
        streamLocalChannels.removeAll()
        ptyChannels.removeAll()
        sftpClients.removeAll()
        currentSocketNotSentLowatBytes = SocketConnector.defaultNotSentLowatBytes
        oneShotChannels.removeAll()
        resumeChannelOpenWaiters(effects.channelOpenWaitersToWake)
        resumePTYTeardownWaiters(effects.ptyTeardownWaitersToWake)
        resumeSFTPIdleWaiters(effects.sftpIdleWaitersToWake)
        activity.releaseAllWaiters()
        InvalidatedSessionTeardown.reclaim(&session)
        resumeTransportSendAdmissionWaiters(effects.transportSendAdmissionWaitersToWake)
        closeDescriptor()
        readScratch.removeAll(keepingCapacity: false)
    }

    private func applyTeardownEffects(_ effects: SessionDriverStateMachine.TeardownEffects) {
        resumeChannelOpenWaiters(effects.channelOpenWaitersToWake)
        resumePTYTeardownWaiters(effects.ptyTeardownWaitersToWake)
        resumeSFTPIdleWaiters(effects.sftpIdleWaitersToWake)
        resumeTransportSendAdmissionWaiters(effects.transportSendAdmissionWaitersToWake)
    }

    private func closeDescriptor() {
        let monitor = socketMonitor
        socketMonitor = nil
        let currentSocket = socket
        socket = nil
        currentSocket?.close()
        monitor?.close()
    }

    func metrics() -> SSHConnectionMetrics {
        SSHConnectionMetrics(
            wireBytesSent: activity.wireBytesSent,
            wireBytesReceived: activity.wireBytesReceived,
            sendCalls: activity.sendCalls,
            receiveCalls: activity.receiveCalls,
            operationMutexWaitCount: operationMutexWaitCount,
            operationMutexWaitNanoseconds: operationMutexWaitNanoseconds,
            operationMutexMaxWaitNanoseconds: operationMutexMaxWaitNanoseconds)
    }

    private func acquireOperation(priority: OperationPriority = .normal) async {
        if !operationInProgress {
            operationInProgress = true
            sampleTransportSendOwnerIfNeeded()
            return
        }
        SSHDiagnosticOperation.current?.recordWait("operation admission")
        let waitStart = ContinuousClock.now
        let waiterID = nextOperationWaiterID
        nextOperationWaiterID &+= 1
        await withCheckedContinuation { continuation in
            operationWaiters.append(
                OperationWaiter(
                    id: waiterID,
                    priority: priority,
                    continuation: .infallible(continuation)))
        }
        recordOperationWait(since: waitStart)
        sampleTransportSendOwnerIfNeeded()
    }

    private func acquireOperation(
        until deadline: ContinuousClock.Instant,
        priority: OperationPriority = .normal,
        cancellable: Bool = true
    ) async throws {
        if !operationInProgress {
            operationInProgress = true
            sampleTransportSendOwnerIfNeeded()
            return
        }
        if cancellable, Task.isCancelled {
            throw SSHError.cancelled
        }
        guard ContinuousClock.now < deadline else {
            throw noteTimedOut()
        }
        SSHDiagnosticOperation.current?.recordWait("operation admission")
        let waitStart = ContinuousClock.now
        let waiterID = nextOperationWaiterID
        nextOperationWaiterID &+= 1
        if cancellable {
            try await withTaskCancellationHandler {
                try await enqueueBoundedOperationWaiter(
                    id: waiterID,
                    until: deadline,
                    priority: priority,
                    cancellable: true)
            } onCancel: {
                Task { [weak self] in
                    await self?.expireOperationWaiter(id: waiterID, error: .cancelled)
                }
            }
        } else {
            try await enqueueBoundedOperationWaiter(
                id: waiterID,
                until: deadline,
                priority: priority,
                cancellable: false)
        }
        recordOperationWait(since: waitStart)
        sampleTransportSendOwnerIfNeeded()
    }

    private func enqueueBoundedOperationWaiter(
        id waiterID: UInt64,
        until deadline: ContinuousClock.Instant,
        priority: OperationPriority,
        cancellable: Bool
    ) async throws {
        try await withCheckedThrowingContinuation { continuation in
            if !operationInProgress {
                operationInProgress = true
                continuation.resume()
                return
            }
            if cancellable, Task.isCancelled {
                continuation.resume(throwing: SSHError.cancelled)
                return
            }
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else {
                continuation.resume(throwing: noteTimedOut())
                return
            }
            let deadlineTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: remaining)
                } catch {
                    return
                }
                await self?.expireOperationWaiter(id: waiterID, error: .timedOut)
            }
            operationWaiters.append(
                OperationWaiter(
                    id: waiterID,
                    priority: priority,
                    continuation: .bounded(continuation, deadlineTask: deadlineTask)))
        }
    }

    private func expireOperationWaiter(id waiterID: UInt64, error: SSHError) {
        guard let index = operationWaiters.firstIndex(where: { $0.id == waiterID }) else {
            return
        }
        let waiter = operationWaiters.remove(at: index)
        switch waiter.continuation {
        case .infallible:
            break
        case .bounded(let continuation, let deadlineTask):
            deadlineTask.cancel()
            if error == .timedOut {
                noteTimedOutOnce()
            }
            continuation.resume(throwing: error)
        }
    }

    private func recordOperationWait(since waitStart: ContinuousClock.Instant) {
        let elapsed = waitStart.duration(to: .now)
        let ns = Self.nanoseconds(of: elapsed)
        operationMutexWaitCount &+= 1
        operationMutexWaitNanoseconds &+= ns
        if ns > operationMutexMaxWaitNanoseconds {
            operationMutexMaxWaitNanoseconds = ns
        }
    }

    private static func nanoseconds(of duration: Duration) -> UInt64 {
        let c = duration.components
        guard c.seconds >= 0 else { return 0 }
        let secNs = UInt64(c.seconds).multipliedReportingOverflow(by: 1_000_000_000)
        let subNs = UInt64(max(0, c.attoseconds / 1_000_000_000))
        return secNs.overflow ? UInt64.max : secNs.partialValue &+ subNs
    }

    private func releaseOperation() {
        let wokeStale = activity.wakeStaleWaiters()
        guard !operationWaiters.isEmpty else {
            operationInProgress = false
            consecutiveInteractiveAdmissions = 0
            if !wokeStale {
                socketMonitor?.rearmIfNeeded()
            }
            return
        }
        let nextIndex: Int
        if let normalIndex = operationWaiters.firstIndex(where: { $0.priority == .normal }),
           consecutiveInteractiveAdmissions >= Self.maxConsecutiveInteractiveAdmissions
        {
            nextIndex = normalIndex
            consecutiveInteractiveAdmissions = 0
        } else if let interactiveIndex = operationWaiters.firstIndex(where: { $0.priority == .interactive }) {
            nextIndex = interactiveIndex
            if operationWaiters.contains(where: { $0.priority == .normal }) {
                consecutiveInteractiveAdmissions += 1
            } else {
                consecutiveInteractiveAdmissions = 0
            }
        } else {
            nextIndex = 0
            consecutiveInteractiveAdmissions = 0
        }
        let waiter = operationWaiters.remove(at: nextIndex)
        switch waiter.continuation {
        case .infallible(let continuation):
            continuation.resume()
        case .bounded(let continuation, let deadlineTask):
            deadlineTask.cancel()
            continuation.resume()
        }
    }
}

private final class SigningContext: Sendable {
    let publicKey: Data
    let signer: SSHSigningClosure
    private let refusal = Mutex(false)

    init(publicKey: Data, signer: @escaping SSHSigningClosure) {
        self.publicKey = publicKey
        self.signer = signer
    }

    var refusedSignatureAlgorithm: Bool {
        refusal.withLock { $0 }
    }

    func noteRefusedSignatureAlgorithm() {
        refusal.withLock { $0 = true }
    }
}

private func signPublicKey(
    _ session: OpaquePointer?,
    _ signaturePointer: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ signatureLength: UnsafeMutablePointer<Int>?,
    _ dataPointer: UnsafePointer<UInt8>?,
    _ dataLength: Int,
    _ abstract: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Int32 {
    guard
        session != nil,
        let signaturePointer,
        let signatureLength,
        let dataPointer,
        dataLength >= 0,
        let contextPointer = abstract?.pointee
    else {
        return LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED
    }

    signaturePointer.pointee = nil
    signatureLength.pointee = 0
    let context = Unmanaged<SigningContext>
        .fromOpaque(contextPointer)
        .takeUnretainedValue()

    let signedData = Data(bytes: dataPointer, count: dataLength)
    guard PublicKeySignaturePolicy.permits(publicKey: context.publicKey, signedData: signedData)
    else {
        context.noteRefusedSignatureAlgorithm()
        // Not LIBSSH2_ERROR_ALGO_UNSUPPORTED: libssh2 answers that code by
        // retrying with the key's default algorithm, which is `ssh-rsa`.
        return LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED
    }

    do {
        let signature = try context.signer(signedData)
        // SessionDriver initializes libssh2 with its default malloc/free
        // allocator. libssh2 takes ownership here and frees this buffer after
        // copying it into the authentication packet.
        guard !signature.isEmpty, let allocation = malloc(signature.count) else {
            return LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED
        }
        signature.copyBytes(
            to: allocation.assumingMemoryBound(to: UInt8.self),
            count: signature.count)
        signaturePointer.pointee = allocation.assumingMemoryBound(to: UInt8.self)
        signatureLength.pointee = signature.count
        return 0
    } catch {
        return LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED
    }
}

private struct SendableSessionPointer: @unchecked Sendable {
    let rawValue: OpaquePointer
}

final class KeyboardInteractiveContext: Sendable {
    enum Outcome: Equatable {
        case none
        case userCancelled
        case taskCancelled
        case timedOut
    }

    private struct State {
        var outcome: Outcome = .none
        var activeTask: Task<Void, Never>?
        var activeSemaphore: DispatchSemaphore?
        var activeAnswers: [String]?
    }

    let responder: SSHKeyboardInteractiveResponder
    let deadline: ContinuousClock.Instant
    private let state = Mutex(State())

    init(responder: @escaping SSHKeyboardInteractiveResponder, deadline: ContinuousClock.Instant) {
        self.responder = responder
        self.deadline = deadline
    }

    var outcome: Outcome {
        state.withLock { $0.outcome }
    }

    func cancelForTask() {
        let (task, semaphore) = state.withLock { state -> (Task<Void, Never>?, DispatchSemaphore?) in
            if state.outcome == .none {
                state.outcome = .taskCancelled
            }
            return (state.activeTask, state.activeSemaphore)
        }
        task?.cancel()
        semaphore?.signal()
    }

    func requestAnswers(for challenge: SSHKeyboardInteractiveChallenge) -> [String]? {
        let remaining = ContinuousClock.now.duration(to: deadline)
        let remainingSeconds = Double(remaining.components.seconds)
            + Double(remaining.components.attoseconds) / 1e18
        guard remainingSeconds > 0 else {
            state.withLock {
                if $0.outcome == .none { $0.outcome = .timedOut }
            }
            return nil
        }

        let semaphore = DispatchSemaphore(value: 0)
        let shouldProceed = state.withLock { state -> Bool in
            guard state.outcome == .none else { return false }
            state.activeSemaphore = semaphore
            state.activeAnswers = nil
            return true
        }
        guard shouldProceed else { return nil }

        let task = Task { [self] in
            let answers = await self.responder(challenge)
            let sem = self.state.withLock { state -> DispatchSemaphore? in
                state.activeAnswers = answers
                if answers == nil, state.outcome == .none {
                    state.outcome = Task.isCancelled ? .taskCancelled : .userCancelled
                }
                return state.activeSemaphore
            }
            sem?.signal()
        }

        let alreadyCancelled = state.withLock { state -> Bool in
            state.activeTask = task
            return state.outcome != .none
        }
        if alreadyCancelled {
            task.cancel()
        }

        let waitResult = semaphore.wait(timeout: .now() + remainingSeconds)
        let (answers, taskToCancel) = state.withLock { state -> ([String]?, Task<Void, Never>?) in
            let currentTask = state.activeTask
            state.activeTask = nil
            state.activeSemaphore = nil
            if waitResult == .timedOut {
                if state.outcome == .none {
                    state.outcome = .timedOut
                }
                return (nil, currentTask)
            }
            if state.outcome != .none {
                return (nil, currentTask)
            }
            let result = state.activeAnswers
            state.activeAnswers = nil
            return (result, nil)
        }
        taskToCancel?.cancel()
        return answers
    }
}

private func answerKeyboardInteractive(
    _ name: UnsafePointer<CChar>?,
    _ nameLength: Int32,
    _ instruction: UnsafePointer<CChar>?,
    _ instructionLength: Int32,
    _ promptCount: Int32,
    _ prompts: UnsafePointer<LIBSSH2_USERAUTH_KBDINT_PROMPT>?,
    _ responses: UnsafeMutablePointer<LIBSSH2_USERAUTH_KBDINT_RESPONSE>?,
    _ abstract: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) {
    guard promptCount > 0, let prompts, let responses else { return }
    func text(_ pointer: UnsafeRawPointer?, _ length: Int) -> String {
        guard let pointer, length > 0 else { return "" }
        return String(decoding: UnsafeRawBufferPointer(start: pointer, count: length), as: UTF8.self)
    }
    guard let activityPointer = abstract?.pointee else { return }
    let activity = Unmanaged<SessionActivity>.fromOpaque(activityPointer).takeUnretainedValue()
    guard let context = activity.keyboardInteractive.withLock({ $0 }) else { return }
    guard context.outcome == .none else {
        activity.abortTransport()
        return
    }

    let challenge = SSHKeyboardInteractiveChallenge(
        name: text(name, Int(nameLength)),
        instruction: text(instruction, Int(instructionLength)),
        prompts: (0..<Int(promptCount)).map { index in
            SSHKeyboardInteractivePrompt(
                text: text(prompts[index].text, prompts[index].length),
                echo: prompts[index].echo != 0)
        })
    guard let answers = context.requestAnswers(for: challenge), answers.count == Int(promptCount) else {
        activity.abortTransport()
        return
    }
    for (index, answer) in answers.enumerated() {
        let bytes = Array(answer.utf8)
        guard let allocation = malloc(max(bytes.count, 1)) else { continue }
        if !bytes.isEmpty {
            bytes.withUnsafeBytes { buffer in
                if let baseAddress = buffer.baseAddress {
                    allocation.copyMemory(from: baseAddress, byteCount: buffer.count)
                }
            }
        }
        responses[index].text = allocation.assumingMemoryBound(to: CChar.self)
        responses[index].length = UInt32(bytes.count)
    }
}

enum InvalidatedSessionTeardown {
    typealias FreeSession = (OpaquePointer) -> Int32

    @discardableResult
    static func reclaim(
        _ session: inout OpaquePointer?,
        using freeSession: FreeSession = heeler_libssh2_abandon_session
    ) -> Int32 {
        guard let ownedSession = session else { return 0 }
        let result = freeSession(ownedSession)
        if result == 0 {
            session = nil
        }
        return result
    }
}

#if DEBUG
struct SessionDriverResourceState: Sendable, Equatable {
    let hasSession: Bool
    let descriptorIsOpen: Bool
    let isValid: Bool
}

struct TransportSendOwnerSample: Sendable, Equatable {
    let hasOwner: Bool
    let isValid: Bool
    let outboundPending: Bool

    var isForbiddenClearWindow: Bool {
        !hasOwner && isValid && outboundPending
    }
}
#endif

enum NativeLibrary {
    static let initializationResult = libssh2_init(0)
}
