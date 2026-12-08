import CLibSSH2

struct SessionDriverStateMachine: Sendable {
    enum LifecyclePhase: Equatable, Sendable {
        case idle
        case handshaking
        case connected
        case authenticated
        case forwarding
        case closing
        case closed
        case invalidated
    }

    enum ChannelKind: Hashable, Sendable {
        case oneShot
        case pty
        case streamLocal
        case sftp
    }

    struct ChannelKey: Hashable, Sendable {
        let kind: ChannelKind
        let id: UInt64
    }

    enum ChannelPhase: Equatable, Sendable {
        case open
        case eof
        case closingForExitStatus
        case closedAwaitingFree
        case closing(alreadyClosed: Bool)

        var acceptsIO: Bool {
            switch self {
            case .open, .eof:
                true
            case .closingForExitStatus, .closedAwaitingFree, .closing:
                false
            }
        }

        var isTeardownInProgress: Bool {
            switch self {
            case .closingForExitStatus, .closing:
                true
            case .open, .eof, .closedAwaitingFree:
                false
            }
        }

        var reachedEOF: Bool {
            switch self {
            case .open:
                false
            case .eof, .closingForExitStatus, .closedAwaitingFree:
                true
            case .closing(let alreadyClosed):
                alreadyClosed
            }
        }

        var isClosed: Bool {
            switch self {
            case .closedAwaitingFree:
                true
            case .closing(let alreadyClosed):
                alreadyClosed
            case .open, .eof, .closingForExitStatus:
                false
            }
        }
    }

    struct ChannelRecord: Equatable, Sendable {
        let key: ChannelKey
        let priority: SessionDriver.OperationPriority
        var phase: ChannelPhase
    }

    enum ChannelOpenPhase: Equatable, Sendable {
        case pending
        case inFlight
        case abandoned
    }

    struct ActiveChannelOpen: Equatable, Sendable {
        let id: UInt64
        let priority: SessionDriver.OperationPriority
        var phase: ChannelOpenPhase
    }

    struct ChannelOpenWaiterRecord: Equatable, Sendable {
        let id: UInt64
        let priority: SessionDriver.OperationPriority
    }

    struct PTYTeardownWaiterRecord: Equatable, Sendable {
        let id: UInt64
        let ptyID: UInt64
    }

    struct SFTPIdleWaiterRecord: Equatable, Sendable {
        let id: UInt64
        let sftpID: UInt64
    }

    enum HandshakeStartDecision: Equatable, Sendable {
        case proceed
        case rejectInvalidated
    }

    enum CloseDecision: Equatable, Sendable {
        case proceed(wakeChannelOpenWaiters: [UInt64])
        case rejectForwarding
        case alreadyClosing
        case alreadyClosed
        case invalidateAndReturn(TeardownEffects)
    }

    enum DrainUpdate: Equatable, Sendable {
        case none
        case set
        case clear
    }

    struct PacketResultEffects: Equatable, Sendable {
        let disposition: SessionDriver.TransportSendOwnerDisposition
        let drainUpdate: DrainUpdate
        let admissionWaitersToWake: [UInt64]
    }

    enum TransportSendAdmissionDecision: Equatable, Sendable {
        case admitted
        case wait(waiterID: UInt64)
        case rejectInvalidated
    }

    enum ChannelOpenSlotDecision: Equatable, Sendable {
        case acquired(openID: UInt64)
        case wait(waiterID: UInt64)
        case rejectInvalidated
    }

    enum PTYExitStatusCloseDecision: Equatable, Sendable {
        case proceed
        case rejectInvalidated
        case rejectChannelFailed
    }

    enum PTYCloseDecision: Equatable, Sendable {
        case missing
        case removeImmediately(wakeTeardownWaiters: [UInt64])
        case waitForTeardown(waiterID: UInt64)
        case cleanAndRemove
        case freeAndRemove
    }

    enum StreamLocalCloseDecision: Equatable, Sendable {
        case missing
        case removeImmediately
        case alreadyClosing
        case cleanAndRemove
    }

    enum SFTPIdleWaitDecision: Equatable, Sendable {
        case idle
        case wait(waiterID: UInt64)
        case rejectInvalidated
    }

    enum SFTPUseStartDecision: Equatable, Sendable {
        case acquired
        case rejectChannelFailed
        case rejectInvalidated
    }

    struct TeardownEffects: Equatable, Sendable {
        let channelOpenWaitersToWake: [UInt64]
        let ptyTeardownWaitersToWake: [UInt64]
        let sftpIdleWaitersToWake: [UInt64]
        let transportSendAdmissionWaitersToWake: [UInt64]
        let drainedChannelKeys: [ChannelKey]
    }

    private(set) var lifecycle: LifecyclePhase = .idle
    private(set) var channels: [ChannelKey: ChannelRecord] = [:]
    private(set) var transportSendOwner: UInt64?
    private(set) var activeChannelOpen: ActiveChannelOpen?
    private(set) var channelOpenWaiters: [ChannelOpenWaiterRecord] = []
    private(set) var transportSendAdmissionWaiters: [UInt64] = []
    private(set) var ptyTeardownWaiters: [PTYTeardownWaiterRecord] = []
    private(set) var sftpUses: [UInt64: Int] = [:]
    private(set) var sftpIdleWaiters: [SFTPIdleWaiterRecord] = []

    private var nextOneShotID: UInt64 = 0
    private var nextPTYChannelID: UInt64 = 0
    private var nextStreamLocalChannelID: UInt64 = 0
    private var nextSFTPID: UInt64 = 0
    private var nextTransportSendIdentity: UInt64 = 0
    private var nextChannelOpenID: UInt64 = 0
    private var nextChannelOpenWaiterID: UInt64 = 0
    private var nextTransportSendAdmissionWaiterID: UInt64 = 0
    private var nextPTYTeardownWaiterID: UInt64 = 0
    private var nextSFTPIdleWaiterID: UInt64 = 0

    var isValid: Bool {
        lifecycle != .closed && lifecycle != .invalidated
    }

    var isTerminal: Bool {
        lifecycle == .closed || lifecycle == .invalidated
    }

    var isTearingDown: Bool {
        lifecycle == .closing || lifecycle == .closed || lifecycle == .invalidated
    }

    var isAuthenticated: Bool {
        lifecycle == .authenticated || lifecycle == .forwarding
    }

    var isForwarding: Bool {
        lifecycle == .forwarding
    }

    var canBeginHandshake: Bool {
        lifecycle == .idle
    }

    var canAuthenticate: Bool {
        lifecycle == .connected
    }

    var canStartSessionOperation: Bool {
        lifecycle == .authenticated
    }

    var canOpenChannel: Bool {
        lifecycle == .authenticated
    }

    var channelOpenInProgress: Bool {
        activeChannelOpen != nil
    }

    var sftpUseCount: Int {
        sftpUses.values.reduce(0, +)
    }

    var hasActiveInteractiveChannel: Bool {
        channels.values.contains { record in
            (record.key.kind == .pty || record.key.kind == .streamLocal)
                && record.priority == .interactive
                && record.phase.acceptsIO
        }
    }

    func channelCount(of kind: ChannelKind) -> Int {
        channels.values.reduce(into: 0) { count, record in
            if record.key.kind == kind { count += 1 }
        }
    }

    func channelPriority(for key: ChannelKey) -> SessionDriver.OperationPriority? {
        channels[key]?.priority
    }

    func channelPhase(for key: ChannelKey) -> ChannelPhase? {
        channels[key]?.phase
    }

    func canAccessChannel(_ key: ChannelKey, allowClosing: Bool = false) -> Bool {
        guard isValid, let record = channels[key] else { return false }
        switch key.kind {
        case .oneShot, .sftp:
            return true
        case .pty, .streamLocal:
            return allowClosing || record.phase.acceptsIO
        }
    }

    func ptyAcceptsIO(id: UInt64) -> Bool {
        channels[ChannelKey(kind: .pty, id: id)]?.phase.acceptsIO == true
    }

    func ptyIsTeardownInProgress(id: UInt64) -> Bool {
        channels[ChannelKey(kind: .pty, id: id)]?.phase.isTeardownInProgress == true
    }

    func activeChannelOpenPhase(id: UInt64) -> ChannelOpenPhase? {
        guard let active = activeChannelOpen, active.id == id else { return nil }
        return active.phase
    }

    func isChannelOpenAbandoned(id: UInt64) -> Bool {
        activeChannelOpenPhase(id: id) == .abandoned
    }

    func isSFTPInUse(id: UInt64) -> Bool {
        (sftpUses[id] ?? 0) > 0
    }

    mutating func beginHandshake() -> HandshakeStartDecision {
        guard lifecycle == .idle else { return .rejectInvalidated }
        lifecycle = .handshaking
        assertInvariants()
        return .proceed
    }

    mutating func completeHandshake() -> Bool {
        guard lifecycle == .handshaking else { return false }
        lifecycle = .connected
        assertInvariants()
        return true
    }

    mutating func completeAuthentication() -> Bool {
        guard lifecycle == .connected else { return false }
        lifecycle = .authenticated
        assertInvariants()
        return true
    }

    mutating func beginForwarding() -> [UInt64]? {
        guard lifecycle == .authenticated else { return nil }
        lifecycle = .forwarding
        let wokenOpenWaiters = drainChannelOpenWaiters()
        assertInvariants()
        return wokenOpenWaiters
    }

    mutating func endForwarding() {
        if lifecycle == .forwarding {
            lifecycle = .authenticated
        }
        assertInvariants()
    }

    mutating func beginClose(hasSession: Bool) -> CloseDecision {
        switch lifecycle {
        case .forwarding:
            return .rejectForwarding
        case .closing:
            return .alreadyClosing
        case .closed, .invalidated:
            return .alreadyClosed
        case .idle, .handshaking:
            let effects = invalidate()
            return .invalidateAndReturn(effects)
        case .connected, .authenticated:
            guard hasSession else {
                let effects = invalidate()
                return .invalidateAndReturn(effects)
            }
            lifecycle = .closing
            let wokenOpenWaiters = drainChannelOpenWaiters()
            assertInvariants()
            return .proceed(wakeChannelOpenWaiters: wokenOpenWaiters)
        }
    }

    mutating func completeClose() -> TeardownEffects {
        if lifecycle != .invalidated {
            lifecycle = .closed
        }
        let effects = drainAllState()
        assertInvariants()
        return effects
    }

    mutating func invalidate() -> TeardownEffects {
        lifecycle = .invalidated
        let effects = drainAllState()
        assertInvariants()
        return effects
    }

    mutating func allocateTransportSendOwner() -> UInt64 {
        nextTransportSendIdentity &+= 1
        if nextTransportSendIdentity == 0 {
            nextTransportSendIdentity = 1
        }
        return nextTransportSendIdentity
    }

    static func transportSendOwnerDisposition(
        result: Int32,
        isCurrentOwner: Bool,
        hasOutbound: Bool
    ) -> SessionDriver.TransportSendOwnerDisposition {
        guard isCurrentOwner else { return .unchanged }
        if result < 0, hasOutbound { return .invalidate }
        return .clear
    }

    mutating func recordPacketResult(
        code: Int32,
        owner: UInt64,
        hasOutbound: Bool,
        clearOnEAGAINWithoutOutbound: Bool = false
    ) -> PacketResultEffects {
        precondition(owner != 0)
        if code == LIBSSH2_ERROR_EAGAIN {
            if hasOutbound {
                if !isValid {
                    assertInvariants()
                    return PacketResultEffects(
                        disposition: .unchanged,
                        drainUpdate: .none,
                        admissionWaitersToWake: [])
                }
                if transportSendOwner == nil {
                    transportSendOwner = owner
                    assertInvariants()
                    return PacketResultEffects(
                        disposition: .unchanged,
                        drainUpdate: .set,
                        admissionWaitersToWake: [])
                }
                if transportSendOwner == owner {
                    assertInvariants()
                    return PacketResultEffects(
                        disposition: .unchanged,
                        drainUpdate: .set,
                        admissionWaitersToWake: [])
                }
                assertInvariants()
                return PacketResultEffects(
                    disposition: .unchanged,
                    drainUpdate: .none,
                    admissionWaitersToWake: [])
            }
            if clearOnEAGAINWithoutOutbound, transportSendOwner == owner {
                let woken = clearTransportSendOwner()
                return PacketResultEffects(
                    disposition: .clear,
                    drainUpdate: .clear,
                    admissionWaitersToWake: woken)
            }
            assertInvariants()
            return PacketResultEffects(
                disposition: .unchanged,
                drainUpdate: .none,
                admissionWaitersToWake: [])
        }

        let isOwner = transportSendOwner == owner
        let disposition = Self.transportSendOwnerDisposition(
            result: code,
            isCurrentOwner: isOwner,
            hasOutbound: hasOutbound)
        if disposition == .clear {
            let woken = clearTransportSendOwner()
            return PacketResultEffects(
                disposition: .clear,
                drainUpdate: .clear,
                admissionWaitersToWake: woken)
        }
        assertInvariants()
        return PacketResultEffects(
            disposition: disposition,
            drainUpdate: .none,
            admissionWaitersToWake: [])
    }

    mutating func clearTransportSendOwner() -> [UInt64] {
        transportSendOwner = nil
        let woken = transportSendAdmissionWaiters
        transportSendAdmissionWaiters.removeAll()
        assertInvariants()
        return woken
    }

    mutating func requestTransportSendAdmission(owner: UInt64) -> TransportSendAdmissionDecision {
        precondition(owner != 0)
        if let existing = transportSendOwner, existing != owner {
            guard isValid else { return .rejectInvalidated }
            nextTransportSendAdmissionWaiterID &+= 1
            if nextTransportSendAdmissionWaiterID == 0 {
                nextTransportSendAdmissionWaiterID = 1
            }
            return .wait(waiterID: nextTransportSendAdmissionWaiterID)
        }
        return .admitted
    }

    mutating func registerTransportSendAdmissionWaiter(id: UInt64, owner: UInt64) -> Bool {
        guard isValid, let existing = transportSendOwner, existing != owner else {
            return false
        }
        precondition(!transportSendAdmissionWaiters.contains(id))
        transportSendAdmissionWaiters.append(id)
        assertInvariants()
        return true
    }

    mutating func removeTransportSendAdmissionWaiter(id: UInt64) -> Bool {
        guard let index = transportSendAdmissionWaiters.firstIndex(of: id) else {
            return false
        }
        transportSendAdmissionWaiters.remove(at: index)
        assertInvariants()
        return true
    }

    mutating func requestChannelOpenSlot(
        priority: SessionDriver.OperationPriority
    ) -> ChannelOpenSlotDecision {
        guard canOpenChannel else { return .rejectInvalidated }
        if activeChannelOpen == nil {
            nextChannelOpenID &+= 1
            if nextChannelOpenID == 0 {
                nextChannelOpenID = 1
            }
            let openID = nextChannelOpenID
            activeChannelOpen = ActiveChannelOpen(
                id: openID,
                priority: priority,
                phase: .pending)
            assertInvariants()
            return .acquired(openID: openID)
        }
        nextChannelOpenWaiterID &+= 1
        if nextChannelOpenWaiterID == 0 {
            nextChannelOpenWaiterID = 1
        }
        return .wait(waiterID: nextChannelOpenWaiterID)
    }

    mutating func registerChannelOpenWaiter(
        id: UInt64,
        priority: SessionDriver.OperationPriority
    ) -> Bool {
        guard canOpenChannel, activeChannelOpen != nil else {
            return false
        }
        precondition(!channelOpenWaiters.contains(where: { $0.id == id }))
        channelOpenWaiters.append(ChannelOpenWaiterRecord(id: id, priority: priority))
        assertInvariants()
        return true
    }

    mutating func removeChannelOpenWaiter(id: UInt64) -> Bool {
        guard let index = channelOpenWaiters.firstIndex(where: { $0.id == id }) else {
            return false
        }
        channelOpenWaiters.remove(at: index)
        assertInvariants()
        return true
    }

    mutating func popNextChannelOpenWaiterIfIdle() -> UInt64? {
        guard activeChannelOpen == nil, !channelOpenWaiters.isEmpty else { return nil }
        let index = channelOpenWaiters.firstIndex(where: { $0.priority == .interactive }) ?? 0
        let entry = channelOpenWaiters.remove(at: index)
        assertInvariants()
        return entry.id
    }

    mutating func markChannelOpenInFlight(id: UInt64) {
        guard var active = activeChannelOpen else {
            precondition(isTerminal)
            return
        }
        precondition(active.id == id)
        if active.phase == .pending {
            active.phase = .inFlight
            activeChannelOpen = active
        }
        assertInvariants()
    }

    mutating func abandonChannelOpen(id: UInt64) -> Bool {
        guard var active = activeChannelOpen else {
            precondition(isTerminal)
            return false
        }
        precondition(active.id == id)
        guard active.phase == .inFlight else { return false }
        active.phase = .abandoned
        activeChannelOpen = active
        assertInvariants()
        return true
    }

    mutating func releaseChannelOpenSlot(id: UInt64) -> UInt64? {
        guard let active = activeChannelOpen else {
            precondition(isTerminal)
            return nil
        }
        precondition(active.id == id)
        activeChannelOpen = nil
        let nextWaiter = canOpenChannel ? popNextChannelOpenWaiterIfIdle() : nil
        assertInvariants()
        return nextWaiter
    }

    mutating func registerOneShotChannel() -> UInt64? {
        guard canOpenChannel else { return nil }
        nextOneShotID &+= 1
        if nextOneShotID == 0 {
            nextOneShotID = 1
        }
        let id = nextOneShotID
        let key = ChannelKey(kind: .oneShot, id: id)
        precondition(channels[key] == nil)
        channels[key] = ChannelRecord(key: key, priority: .normal, phase: .open)
        assertInvariants()
        return id
    }

    mutating func removeOneShotChannel(id: UInt64) {
        channels.removeValue(forKey: ChannelKey(kind: .oneShot, id: id))
        assertInvariants()
    }

    mutating func registerPTYChannel(priority: SessionDriver.OperationPriority) -> UInt64? {
        guard canOpenChannel else { return nil }
        nextPTYChannelID &+= 1
        if nextPTYChannelID == 0 {
            nextPTYChannelID = 1
        }
        let id = nextPTYChannelID
        let key = ChannelKey(kind: .pty, id: id)
        precondition(channels[key] == nil)
        channels[key] = ChannelRecord(key: key, priority: priority, phase: .open)
        assertInvariants()
        return id
    }

    mutating func markPTYReachedEOF(id: UInt64) {
        let key = ChannelKey(kind: .pty, id: id)
        guard var record = channels[key], record.phase == .open else { return }
        record.phase = .eof
        channels[key] = record
        assertInvariants()
    }

    mutating func beginPTYExitStatusClose(id: UInt64) -> PTYExitStatusCloseDecision {
        guard isValid else { return .rejectInvalidated }
        let key = ChannelKey(kind: .pty, id: id)
        guard var record = channels[key], record.phase == .eof else {
            return .rejectChannelFailed
        }
        record.phase = .closingForExitStatus
        channels[key] = record
        assertInvariants()
        return .proceed
    }

    mutating func completePTYExitStatusClose(id: UInt64) -> [UInt64] {
        let key = ChannelKey(kind: .pty, id: id)
        if var record = channels[key], record.phase == .closingForExitStatus {
            record.phase = .closedAwaitingFree
            channels[key] = record
        }
        let woken = drainPTYTeardownWaiters(for: id)
        assertInvariants()
        return woken
    }

    mutating func abortPTYExitStatusClose(id: UInt64) -> [UInt64] {
        let key = ChannelKey(kind: .pty, id: id)
        if var record = channels[key], record.phase == .closingForExitStatus {
            record.phase = .eof
            channels[key] = record
        }
        let woken = drainPTYTeardownWaiters(for: id)
        assertInvariants()
        return woken
    }

    mutating func beginPTYClose(id: UInt64, hasSession: Bool) -> PTYCloseDecision {
        let key = ChannelKey(kind: .pty, id: id)
        guard var record = channels[key] else { return .missing }
        guard isValid, hasSession else {
            channels.removeValue(forKey: key)
            let woken = drainPTYTeardownWaiters(for: id)
            assertInvariants()
            return .removeImmediately(wakeTeardownWaiters: woken)
        }
        switch record.phase {
        case .closingForExitStatus, .closing:
            nextPTYTeardownWaiterID &+= 1
            if nextPTYTeardownWaiterID == 0 {
                nextPTYTeardownWaiterID = 1
            }
            return .waitForTeardown(waiterID: nextPTYTeardownWaiterID)
        case .open, .eof:
            record.phase = .closing(alreadyClosed: false)
            channels[key] = record
            assertInvariants()
            return .cleanAndRemove
        case .closedAwaitingFree:
            record.phase = .closing(alreadyClosed: true)
            channels[key] = record
            assertInvariants()
            return .freeAndRemove
        }
    }

    mutating func registerPTYTeardownWaiter(id: UInt64, ptyID: UInt64) -> Bool {
        guard isValid, ptyIsTeardownInProgress(id: ptyID) else {
            return false
        }
        precondition(!ptyTeardownWaiters.contains(where: { $0.id == id }))
        ptyTeardownWaiters.append(PTYTeardownWaiterRecord(id: id, ptyID: ptyID))
        assertInvariants()
        return true
    }

    mutating func removePTYTeardownWaiter(id: UInt64) -> Bool {
        guard let index = ptyTeardownWaiters.firstIndex(where: { $0.id == id }) else {
            return false
        }
        ptyTeardownWaiters.remove(at: index)
        assertInvariants()
        return true
    }

    mutating func finishPTYClose(id: UInt64) -> [UInt64] {
        channels.removeValue(forKey: ChannelKey(kind: .pty, id: id))
        let woken = drainPTYTeardownWaiters(for: id)
        assertInvariants()
        return woken
    }

    mutating func registerStreamLocalChannel(priority: SessionDriver.OperationPriority) -> UInt64? {
        guard canOpenChannel else { return nil }
        nextStreamLocalChannelID &+= 1
        if nextStreamLocalChannelID == 0 {
            nextStreamLocalChannelID = 1
        }
        let id = nextStreamLocalChannelID
        let key = ChannelKey(kind: .streamLocal, id: id)
        precondition(channels[key] == nil)
        channels[key] = ChannelRecord(key: key, priority: priority, phase: .open)
        assertInvariants()
        return id
    }

    mutating func beginStreamLocalClose(id: UInt64, hasSession: Bool) -> StreamLocalCloseDecision {
        let key = ChannelKey(kind: .streamLocal, id: id)
        guard var record = channels[key] else { return .missing }
        guard isValid, hasSession else {
            channels.removeValue(forKey: key)
            assertInvariants()
            return .removeImmediately
        }
        guard !record.phase.isTeardownInProgress else {
            return .alreadyClosing
        }
        record.phase = .closing(alreadyClosed: false)
        channels[key] = record
        assertInvariants()
        return .cleanAndRemove
    }

    mutating func finishStreamLocalClose(id: UInt64) {
        channels.removeValue(forKey: ChannelKey(kind: .streamLocal, id: id))
        assertInvariants()
    }

    mutating func registerSFTPChannel(priority: SessionDriver.OperationPriority) -> UInt64? {
        guard canOpenChannel else { return nil }
        nextSFTPID &+= 1
        if nextSFTPID == 0 {
            nextSFTPID = 1
        }
        let id = nextSFTPID
        let key = ChannelKey(kind: .sftp, id: id)
        precondition(channels[key] == nil)
        channels[key] = ChannelRecord(key: key, priority: priority, phase: .open)
        assertInvariants()
        return id
    }

    mutating func removeSFTPChannel(id: UInt64) -> Bool {
        let removed = channels.removeValue(forKey: ChannelKey(kind: .sftp, id: id)) != nil
        assertInvariants()
        return removed
    }

    mutating func requestSFTPIdle(id: UInt64) -> SFTPIdleWaitDecision {
        if (sftpUses[id] ?? 0) > 0 {
            guard isValid else { return .rejectInvalidated }
            nextSFTPIdleWaiterID &+= 1
            if nextSFTPIdleWaiterID == 0 {
                nextSFTPIdleWaiterID = 1
            }
            return .wait(waiterID: nextSFTPIdleWaiterID)
        }
        return .idle
    }

    mutating func registerSFTPIdleWaiter(id: UInt64, sftpID: UInt64) -> Bool {
        guard isValid, (sftpUses[sftpID] ?? 0) > 0 else {
            return false
        }
        precondition(!sftpIdleWaiters.contains(where: { $0.id == id }))
        sftpIdleWaiters.append(SFTPIdleWaiterRecord(id: id, sftpID: sftpID))
        assertInvariants()
        return true
    }

    mutating func removeSFTPIdleWaiter(id: UInt64) -> Bool {
        guard let index = sftpIdleWaiters.firstIndex(where: { $0.id == id }) else {
            return false
        }
        sftpIdleWaiters.remove(at: index)
        assertInvariants()
        return true
    }

    mutating func beginSFTPUse(id: UInt64, hasSession: Bool) -> SFTPUseStartDecision {
        guard isValid, hasSession else { return .rejectInvalidated }
        guard channels[ChannelKey(kind: .sftp, id: id)] != nil else {
            return .rejectChannelFailed
        }
        sftpUses[id, default: 0] += 1
        assertInvariants()
        return .acquired
    }

    mutating func endSFTPUse(id: UInt64) -> [UInt64] {
        guard let count = sftpUses[id] else { return [] }
        if count <= 1 {
            sftpUses.removeValue(forKey: id)
            let woken = drainSFTPIdleWaiters(for: id)
            assertInvariants()
            return woken
        }
        sftpUses[id] = count - 1
        assertInvariants()
        return []
    }

#if DEBUG
    mutating func forceTransportSendOwnerForTesting(_ owner: UInt64) {
        precondition(owner != 0)
        precondition(isValid)
        precondition(transportSendOwner == nil || transportSendOwner == owner)
        transportSendOwner = owner
        assertInvariants()
    }
#endif

    func assertInvariants() {
        if let owner = transportSendOwner {
            precondition(owner != 0)
            precondition(isValid)
        } else {
            precondition(transportSendAdmissionWaiters.isEmpty)
        }

        precondition(Set(transportSendAdmissionWaiters).count == transportSendAdmissionWaiters.count)
        precondition(Set(channelOpenWaiters.map(\.id)).count == channelOpenWaiters.count)
        precondition(Set(ptyTeardownWaiters.map(\.id)).count == ptyTeardownWaiters.count)
        precondition(Set(sftpIdleWaiters.map(\.id)).count == sftpIdleWaiters.count)

        if let active = activeChannelOpen {
            precondition(active.id != 0)
            precondition(lifecycle == .authenticated || lifecycle == .forwarding || lifecycle == .closing)
        }

        if lifecycle != .authenticated {
            precondition(channelOpenWaiters.isEmpty)
        }

        if isTerminal {
            precondition(transportSendOwner == nil)
            precondition(activeChannelOpen == nil)
            precondition(channels.isEmpty)
            precondition(sftpUses.isEmpty)
            precondition(channelOpenWaiters.isEmpty)
            precondition(transportSendAdmissionWaiters.isEmpty)
            precondition(ptyTeardownWaiters.isEmpty)
            precondition(sftpIdleWaiters.isEmpty)
        }

        if lifecycle == .idle || lifecycle == .handshaking || lifecycle == .connected {
            precondition(activeChannelOpen == nil)
            precondition(channels.isEmpty)
            precondition(sftpUses.isEmpty)
            precondition(ptyTeardownWaiters.isEmpty)
            precondition(sftpIdleWaiters.isEmpty)
        }

        for (key, record) in channels {
            precondition(record.key == key)
            switch key.kind {
            case .oneShot, .sftp:
                precondition(record.phase == .open)
            case .streamLocal:
                switch record.phase {
                case .open, .closing(alreadyClosed: false):
                    break
                default:
                    preconditionFailure("invalid stream-local channel phase")
                }
            case .pty:
                break
            }
        }

        for waiter in ptyTeardownWaiters {
            let key = ChannelKey(kind: .pty, id: waiter.ptyID)
            precondition(channels[key]?.phase.isTeardownInProgress == true)
        }

        for (_, count) in sftpUses {
            precondition(count > 0)
        }

        for waiter in sftpIdleWaiters {
            precondition((sftpUses[waiter.sftpID] ?? 0) > 0)
        }
    }

    private mutating func drainChannelOpenWaiters() -> [UInt64] {
        let ids = channelOpenWaiters.map(\.id)
        channelOpenWaiters.removeAll()
        return ids
    }

    private mutating func drainPTYTeardownWaiters(for ptyID: UInt64) -> [UInt64] {
        var woken: [UInt64] = []
        ptyTeardownWaiters.removeAll { record in
            if record.ptyID == ptyID {
                woken.append(record.id)
                return true
            }
            return false
        }
        return woken
    }

    private mutating func drainSFTPIdleWaiters(for sftpID: UInt64) -> [UInt64] {
        var woken: [UInt64] = []
        sftpIdleWaiters.removeAll { record in
            if record.sftpID == sftpID {
                woken.append(record.id)
                return true
            }
            return false
        }
        return woken
    }

    private mutating func drainAllState() -> TeardownEffects {
        let drainedChannelKeys = channels.keys.sorted { lhs, rhs in
            if lhs.kind != rhs.kind {
                return Self.channelKindOrder(lhs.kind) < Self.channelKindOrder(rhs.kind)
            }
            return lhs.id < rhs.id
        }
        channels.removeAll()
        sftpUses.removeAll()
        activeChannelOpen = nil
        transportSendOwner = nil
        let openWaiters = drainChannelOpenWaiters()
        let ptyWaiters = ptyTeardownWaiters.map(\.id)
        ptyTeardownWaiters.removeAll()
        let sftpWaiters = sftpIdleWaiters.map(\.id)
        sftpIdleWaiters.removeAll()
        let sendWaiters = transportSendAdmissionWaiters
        transportSendAdmissionWaiters.removeAll()
        return TeardownEffects(
            channelOpenWaitersToWake: openWaiters,
            ptyTeardownWaitersToWake: ptyWaiters,
            sftpIdleWaitersToWake: sftpWaiters,
            transportSendAdmissionWaitersToWake: sendWaiters,
            drainedChannelKeys: drainedChannelKeys)
    }

    private static func channelKindOrder(_ kind: ChannelKind) -> Int {
        switch kind {
        case .oneShot: 0
        case .pty: 1
        case .streamLocal: 2
        case .sftp: 3
        }
    }
}
