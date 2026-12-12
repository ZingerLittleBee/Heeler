import CHeelerSSHSupport
import CLibSSH2
import Darwin
import Dispatch
import Foundation
import Synchronization

final class SessionActivity: @unchecked Sendable {
    private struct Registration {
        let id: ObjectIdentifier
        let waiter: DispatchWaiter
        let token: UInt64
        let isInteractive: Bool
    }

    private let lock = NSLock()
    private let _receiveCount = Atomic<UInt64>(0)
    private let _generation = Atomic<UInt64>(0)
    private let _hasRegistrations = Atomic<Bool>(false)
    private let _lastReceiveUptimeNanos = Atomic<UInt64>(0)
    private var registrations: [Registration] = []
    private let _wireBytesReceived = Atomic<UInt64>(0)
    private let _wireBytesSent = Atomic<UInt64>(0)
    private let _receiveCalls = Atomic<UInt64>(0)
    private let _sendCalls = Atomic<UInt64>(0)
    private let _transportReceiveFailed = Atomic<Bool>(false)
    private let _transportAborted = Atomic<Bool>(false)
    let keyboardInteractive = Mutex<KeyboardInteractiveContext?>(nil)

    var wireBytesReceived: UInt64 { _wireBytesReceived.load(ordering: .relaxed) }
    var wireBytesSent: UInt64 { _wireBytesSent.load(ordering: .relaxed) }
    var receiveCalls: UInt64 { _receiveCalls.load(ordering: .relaxed) }
    var sendCalls: UInt64 { _sendCalls.load(ordering: .relaxed) }
    var currentReceiveCount: UInt64 { _receiveCount.load(ordering: .acquiring) }
    var transportReceiveFailed: Bool { _transportReceiveFailed.load(ordering: .acquiring) }
    var isTransportAborted: Bool { _transportAborted.load(ordering: .acquiring) }

    func abortTransport() {
        _transportAborted.store(true, ordering: .releasing)
    }

    var timeSinceLastReceive: Duration? {
        let last = _lastReceiveUptimeNanos.load(ordering: .relaxed)
        guard last > 0 else { return nil }
        let now = DispatchTime.now().uptimeNanoseconds
        guard now >= last else { return .zero }
        return .nanoseconds(Int64(min(now - last, UInt64(Int64.max))))
    }

    func noteInboundActivity() {
        _lastReceiveUptimeNanos.store(DispatchTime.now().uptimeNanoseconds, ordering: .relaxed)
    }

    func watch() -> SessionActivityWatch {
        let generation = _generation.load(ordering: .sequentiallyConsistent)
        let token = _receiveCount.load(ordering: .sequentiallyConsistent)
        return SessionActivityWatch(
            activity: self,
            token: token,
            generation: generation)
    }

    func install(on session: OpaquePointer) {
        guard let abstract = libssh2_session_abstract(session) else { return }
        abstract.pointee = Unmanaged.passUnretained(self).toOpaque()
        heeler_libssh2_set_receive_callback(session, sessionReceive)
        heeler_libssh2_set_send_callback(session, sessionSend)
    }

    func register(
        _ waiter: DispatchWaiter,
        since token: UInt64,
        generation: UInt64,
        isInteractive: Bool = false
    ) -> Bool {
        let id = ObjectIdentifier(waiter)
        return lock.withLock {
            guard _generation.load(ordering: .sequentiallyConsistent) == generation else { return false }
            guard _receiveCount.load(ordering: .sequentiallyConsistent) == token else { return false }
            let registration = Registration(
                id: id,
                waiter: waiter,
                token: token,
                isInteractive: isInteractive)
            if let existingIndex = registrations.firstIndex(where: { $0.id == id }) {
                registrations[existingIndex] = registration
            } else {
                registrations.append(registration)
            }
            _hasRegistrations.store(true, ordering: .sequentiallyConsistent)
            if _generation.load(ordering: .sequentiallyConsistent) != generation
                || _receiveCount.load(ordering: .sequentiallyConsistent) != token
            {
                registrations.removeAll { $0.id == id }
                _hasRegistrations.store(!registrations.isEmpty, ordering: .releasing)
                return false
            }
            return true
        }
    }

    func unregister(_ waiter: DispatchWaiter) {
        let id = ObjectIdentifier(waiter)
        lock.withLock {
            registrations.removeAll { $0.id == id }
            _hasRegistrations.store(!registrations.isEmpty, ordering: .releasing)
        }
    }

    @discardableResult
    func wakeStaleWaiters() -> Bool {
        guard _hasRegistrations.load(ordering: .sequentiallyConsistent) else { return false }
        while true {
            let candidate: DispatchWaiter? = lock.withLock {
                let current = _receiveCount.load(ordering: .acquiring)
                let index =
                    registrations.firstIndex(where: { $0.isInteractive && $0.token != current })
                    ?? registrations.firstIndex(where: { $0.token != current })
                guard let index else { return nil }
                let waiter = registrations.remove(at: index).waiter
                _hasRegistrations.store(!registrations.isEmpty, ordering: .releasing)
                return waiter
            }
            guard let candidate else { return false }
            if candidate.finish(.success(())) {
                return true
            }
        }
    }

    func releaseAllWaiters() {
        let waiters: [DispatchWaiter] = lock.withLock {
            _generation.add(1, ordering: .sequentiallyConsistent)
            let current = registrations.map(\.waiter)
            registrations.removeAll()
            _hasRegistrations.store(false, ordering: .releasing)
            return current
        }
        for waiter in waiters { waiter.finish(.success(())) }
    }

    fileprivate func recordReceive(bytes: Int) {
        _wireBytesReceived.add(UInt64(bytes), ordering: .relaxed)
        _receiveCalls.add(1, ordering: .relaxed)
        _lastReceiveUptimeNanos.store(DispatchTime.now().uptimeNanoseconds, ordering: .relaxed)
        _receiveCount.add(1, ordering: .sequentiallyConsistent)
    }

    fileprivate func recordReceiveFailure() {
        _transportReceiveFailed.store(true, ordering: .releasing)
    }

    fileprivate func recordSend(bytes: Int) {
        _wireBytesSent.add(UInt64(bytes), ordering: .relaxed)
        _sendCalls.add(1, ordering: .relaxed)
    }
}

struct SessionActivityWatch: Sendable {
    let activity: SessionActivity
    let token: UInt64
    let generation: UInt64

    func register(_ waiter: DispatchWaiter, isInteractive: Bool = false) -> Bool {
        activity.register(waiter, since: token, generation: generation, isInteractive: isInteractive)
    }

    func unregister(_ waiter: DispatchWaiter) {
        activity.unregister(waiter)
    }
}

private func sessionReceive(
    _ socket: libssh2_socket_t,
    _ buffer: UnsafeMutableRawPointer?,
    _ length: Int,
    _ flags: Int32,
    _ abstract: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Int {
    let context = abstract?.pointee.map {
        Unmanaged<SessionActivity>.fromOpaque($0).takeUnretainedValue()
    }
    if context?.isTransportAborted == true {
        context?.recordReceiveFailure()
        return -Int(ECONNRESET)
    }
    let received = Darwin.recv(socket, buffer, length, flags)
    let code = errno
    guard received > 0 else {
        if received < 0 {
            if code == EINTR { return -Int(EAGAIN) }
            if code == EAGAIN || code == EWOULDBLOCK { return -Int(EAGAIN) }
        }
        context?.recordReceiveFailure()
        return received < 0 ? -Int(code) : 0
    }
    context?.recordReceive(bytes: received)
    return received
}

private func sessionSend(
    _ socket: libssh2_socket_t,
    _ buffer: UnsafeRawPointer?,
    _ length: Int,
    _ flags: Int32,
    _ abstract: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Int {
    let context = abstract?.pointee.map {
        Unmanaged<SessionActivity>.fromOpaque($0).takeUnretainedValue()
    }
    if context?.isTransportAborted == true {
        return -Int(ECONNRESET)
    }
    let sent = Darwin.send(socket, buffer, length, flags)
    guard sent >= 0 else {
        let code = errno
        if code == EINTR { return -Int(EAGAIN) }
        if code == EAGAIN || code == EWOULDBLOCK { return -Int(EAGAIN) }
        return -Int(code)
    }
    if sent > 0 {
        context?.recordSend(bytes: sent)
    }
    return sent
}
