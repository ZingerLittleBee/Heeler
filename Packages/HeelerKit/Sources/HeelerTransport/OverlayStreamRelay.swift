import Darwin
import Foundation
import Synchronization

enum OverlayStreamRelay {
    private static let connectTimeoutMilliseconds: Int32 = 15_000

    static func start(carrying stream: OverlayStream) -> String? {
        let path = socketPath()
        guard let listener = listen(at: path) else {
            Darwin.close(stream.descriptor)
            stream.release()
            return nil
        }
        Thread.detachNewThread {
            let local = acceptOne(on: listener)
            Darwin.close(listener)
            unlink(path)
            guard let local else {
                Darwin.close(stream.descriptor)
                stream.release()
                return
            }
            carry(local: local, remote: stream)
        }
        return path
    }

    private static func socketPath() -> String {
        let name = "r" + String(UInt32.random(in: .min ... .max), radix: 36)
        let path = NSTemporaryDirectory() + name
        #if targetEnvironment(simulator) || os(macOS)
        guard path.utf8.count < sunPathCapacity else { return "/tmp/heeler-" + name }
        #endif
        return path
    }

    private static var sunPathCapacity: Int { MemoryLayout.size(ofValue: sockaddr_un().sun_path) }

    private static func listen(at path: String) -> Int32? {
        guard path.utf8.count < sunPathCapacity else { return nil }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(descriptor, 1) == 0 else {
            Darwin.close(descriptor)
            unlink(path)
            return nil
        }
        return descriptor
    }

    private static func acceptOne(on listener: Int32) -> Int32? {
        var waiting = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        guard poll(&waiting, 1, connectTimeoutMilliseconds) == 1 else { return nil }
        let descriptor = accept(listener, nil, nil)
        return descriptor >= 0 ? descriptor : nil
    }

    private static func carry(local: Int32, remote: OverlayStream) {
        for descriptor in [local, remote.descriptor] {
            var on: Int32 = 1
            setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            let flags = fcntl(descriptor, F_GETFL, 0)
            if flags >= 0 { _ = fcntl(descriptor, F_SETFL, flags & ~O_NONBLOCK) }
        }
        let carried = Carried(local: local, remote: remote)
        Thread.detachNewThread {
            copy(from: carried.remote.descriptor, to: carried.local)
            shutdown(carried.local, SHUT_WR)
            carried.finishOneDirection()
        }
        copy(from: carried.local, to: carried.remote.descriptor)
        shutdown(carried.remote.descriptor, SHUT_RDWR)
        carried.finishOneDirection()
    }

    private final class Carried: Sendable {
        let local: Int32
        let remote: OverlayStream
        private let openDirections = Mutex(2)

        init(local: Int32, remote: OverlayStream) {
            self.local = local
            self.remote = remote
        }

        func finishOneDirection() {
            let isLast = openDirections.withLock { count in
                count -= 1
                return count == 0
            }
            guard isLast else { return }
            Darwin.close(local)
            Darwin.close(remote.descriptor)
            remote.release()
        }
    }

    private static func copy(from source: Int32, to destination: Int32) {
        withUnsafeTemporaryAllocation(byteCount: 64 * 1024, alignment: 16) { buffer in
            guard let base = buffer.baseAddress else { return }
            while true {
                let count = Darwin.read(source, base, buffer.count)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return }
                var sent = 0
                while sent < count {
                    let written = Darwin.write(destination, base + sent, count - sent)
                    if written < 0, errno == EINTR { continue }
                    guard written > 0 else {
                        shutdown(source, SHUT_RD)
                        return
                    }
                    sent += written
                }
            }
        }
    }
}
