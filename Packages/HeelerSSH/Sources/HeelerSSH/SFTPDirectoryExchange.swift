import CLibSSH2
import Foundation

struct SFTPDirectoryExchange {
    enum Step {
        case entry(SSHSFTPEntry, isDirectory: Bool, isSymbolicLink: Bool)
        case undecodableBatch
        case restart
    }

    private enum PacketType {
        static let close: UInt8 = 4
        static let openDirectory: UInt8 = 11
        static let readDirectory: UInt8 = 12
        static let status: UInt8 = 101
        static let handle: UInt8 = 102
        static let names: UInt8 = 104
    }

    private enum End {
        case claimed
        case certain
    }

    private struct Request {
        let type: UInt8
        let id: UInt32
        let sentAt: ContinuousClock.Instant
        let depth: Int
        var reply: (type: UInt8, body: Fields)?
    }

    private static let firstID: UInt32 = 0x8000_0000
    private static let maximumPacketBytes = 16 * 1_024 * 1_024
    private static let maximumHandleBytes = 256
    private static let queueTime: Duration = .milliseconds(50)

    private(set) var outbound = Data()
    private(set) var refusal: UInt64?
    private(set) var failure: (any Error)?
    private(set) var isClosing = false
    private(set) var isFinished = false

    private let path: String
    private let nameLimit: Int
    private let longNameLimit: Int
    private let maximumEntries: Int
    private let maximumInFlight: Int
    private var inbound: [UInt8] = []
    private var inFlight: [Request] = []
    private var nextID = Self.firstID
    private var handle: [UInt8]?
    private var end: End?
    private var mustRestart = false
    private var window: Int
    private var roundTrip: Duration?
    private var entriesRead = 0
    private var entriesPerBatch = 0

    init(
        path: String, nameLimit: Int, longNameLimit: Int = .max, maximumEntries: Int = .max,
        maximumInFlight: Int = 32, now: ContinuousClock.Instant
    ) {
        self.path = path
        self.nameLimit = nameLimit
        self.longNameLimit = longNameLimit
        self.maximumEntries = maximumEntries
        self.maximumInFlight = maximumInFlight
        window = min(2, maximumInFlight)
        send(PacketType.openDirectory, Array(path.utf8), now: now)
    }

    mutating func didWrite(_ count: Int) {
        outbound = Data(outbound.dropFirst(count))
    }

    mutating func stop(_ error: any Error, now: ContinuousClock.Instant) {
        failure = error
        end = .certain
        advance(now: now)
    }

    mutating func receive(
        _ data: Data, now: ContinuousClock.Instant, _ visit: (Step) throws -> Bool
    ) throws {
        inbound.append(contentsOf: data)
        var consumed = 0
        defer { inbound.removeFirst(consumed) }
        while true {
            var unread = Fields(inbound[consumed...])
            guard let length = unread.uint32() else { return }
            guard length >= 5, length <= Self.maximumPacketBytes else { throw SSHError.channelFailed }
            guard var packet = unread.take(Int(length)).map(Fields.init) else { return }
            consumed += 4 + Int(length)
            guard
                let type = packet.uint8(), let id = packet.uint32(),
                let index = inFlight.firstIndex(where: { $0.id == id })
            else { continue }
            try accept(type, packet, at: index, now: now)
            while let request = inFlight.first, let (type, body) = request.reply {
                inFlight.removeFirst()
                do {
                    try apply(type, body, to: request, visit)
                    advance(now: now)
                } catch {
                    stop(error, now: now)
                }
            }
            if mustRestart, isClosing, inFlight.isEmpty {
                _ = try visit(.restart)
                restart(now: now)
            }
        }
    }

    private mutating func accept(
        _ type: UInt8, _ body: Fields, at index: Int, now: ContinuousClock.Instant
    ) throws {
        let request = inFlight[index]
        let payload: UInt8? =
            switch request.type {
            case PacketType.openDirectory: PacketType.handle
            case PacketType.readDirectory: PacketType.names
            default: nil
            }
        guard request.reply == nil, type == PacketType.status || type == payload else {
            throw SSHError.channelFailed
        }
        var status = body
        if request.type == PacketType.openDirectory, type == PacketType.status, status.uint32() == 0 { return }
        inFlight[index].reply = (type, body)
        guard type == payload else { return }
        let elapsed = request.sentAt.duration(to: now)
        let shortest = min(roundTrip ?? elapsed, elapsed)
        let allowed = shortest + Self.queueTime
        roundTrip = shortest
        if elapsed > allowed {
            window = max(1, Int(Double(request.depth) * (allowed / elapsed)))
        } else if request.type == PacketType.readDirectory {
            window = min(window + 1, maximumInFlight)
        }
    }

    private mutating func apply(
        _ type: UInt8, _ body: Fields, to request: Request, _ visit: (Step) throws -> Bool
    ) throws {
        var body = body
        switch (request.type, type) {
        case (PacketType.openDirectory, PacketType.status):
            refusal = UInt64(body.uint32() ?? 0)
        case (PacketType.openDirectory, _):
            guard let bytes = body.string(), (1...Self.maximumHandleBytes).contains(bytes.count) else {
                throw SSHError.channelFailed
            }
            handle = Array(bytes)
        case (PacketType.readDirectory, PacketType.status) where end == nil:
            let status = body.uint32() ?? 0
            let isShared = request.depth > 1
            if status == UInt32(LIBSSH2_FX_EOF) {
                end = isShared ? .claimed : .certain
            } else if isShared {
                end = .certain
                mustRestart = true
            } else {
                throw SSHError.sftpFailure(status: UInt64(status))
            }
        case (PacketType.readDirectory, PacketType.names) where end == nil:
            if try !readNames(&body, visit) { end = .certain }
        case (PacketType.readDirectory, PacketType.names) where end == .claimed:
            if body.uint32() != 0 { mustRestart = true }
        default:
            break
        }
    }

    private mutating func advance(now: ContinuousClock.Instant) {
        guard let handle else {
            isFinished = inFlight.isEmpty
            return
        }
        if isClosing {
            mustRestart = mustRestart && failure == nil
            isFinished = inFlight.isEmpty && !mustRestart
        } else if let end {
            if end == .claimed { send(PacketType.readDirectory, handle, now: now) }
            send(PacketType.close, handle, now: now)
            isClosing = true
        } else {
            while inFlight.count < window,
                inFlight.count * entriesPerBatch < maximumEntries - entriesRead
            {
                send(PacketType.readDirectory, handle, now: now)
            }
        }
    }

    private mutating func restart(now: ContinuousClock.Instant) {
        var next = Self(
            path: path, nameLimit: nameLimit, longNameLimit: longNameLimit,
            maximumEntries: maximumEntries, maximumInFlight: 1, now: now)
        next.outbound = outbound + next.outbound
        next.inbound = inbound
        self = next
    }

    private mutating func readNames(
        _ packet: inout Fields, _ visit: (Step) throws -> Bool
    ) throws -> Bool {
        guard let count = packet.uint32(), count <= packet.count / 8 else {
            throw SSHError.sftpFailure(status: 0)
        }
        entriesPerBatch = Int(count)
        for _ in 0..<count {
            guard
                let name = packet.string(), name.count < nameLimit,
                let longName = packet.string(), longName.count < longNameLimit,
                let status = packet.fileStatus()
            else {
                return try visit(.undecodableBatch)
            }
            if name.isEmpty { return false }
            entriesRead += 1
            let entry = SSHSFTPEntry(
                name: String(data: Data(name), encoding: .utf8) ?? String(decoding: name, as: UTF8.self),
                status: status)
            let isDirectory = status.kind.map { $0 == .directory } ?? (longName.first == UInt8(ascii: "d"))
            let isSymbolicLink = status.kind.map { $0 == .symlink } ?? (longName.first == UInt8(ascii: "l"))
            guard try visit(.entry(entry, isDirectory: isDirectory, isSymbolicLink: isSymbolicLink)) else {
                return false
            }
        }
        return count > 0
    }

    private mutating func send(_ type: UInt8, _ string: [UInt8], now: ContinuousClock.Instant) {
        inFlight.append(Request(type: type, id: nextID, sentAt: now, depth: inFlight.count + 1))
        withUnsafeBytes(of: UInt32(9 + string.count).bigEndian) { outbound.append(contentsOf: $0) }
        outbound.append(type)
        withUnsafeBytes(of: nextID.bigEndian) { outbound.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(string.count).bigEndian) { outbound.append(contentsOf: $0) }
        outbound.append(contentsOf: string)
        nextID += 1
    }

    private struct Fields {
        private var bytes: ArraySlice<UInt8>

        init(_ bytes: ArraySlice<UInt8>) {
            self.bytes = bytes
        }

        var count: Int { bytes.count }

        mutating func take(_ count: Int) -> ArraySlice<UInt8>? {
            guard count <= bytes.count else { return nil }
            defer { bytes = bytes.dropFirst(count) }
            return bytes.prefix(count)
        }

        mutating func uint8() -> UInt8? {
            take(1)?.first
        }

        mutating func uint32() -> UInt32? {
            take(4)?.reduce(0) { $0 << 8 | UInt32($1) }
        }

        mutating func string() -> ArraySlice<UInt8>? {
            uint32().flatMap { take(Int($0)) }
        }

        mutating func fileStatus() -> SSHSFTPFileStatus? {
            guard let flags = uint32() else { return nil }
            var size: UInt64?
            var permissions: UInt?
            var modificationTime: UInt?
            if flags & UInt32(LIBSSH2_SFTP_ATTR_SIZE) != 0 {
                guard let high = uint32(), let low = uint32() else { return nil }
                size = UInt64(high) << 32 | UInt64(low)
            }
            if flags & UInt32(LIBSSH2_SFTP_ATTR_UIDGID) != 0 {
                guard take(8) != nil else { return nil }
            }
            if flags & UInt32(LIBSSH2_SFTP_ATTR_PERMISSIONS) != 0 {
                guard let value = uint32() else { return nil }
                permissions = UInt(value)
            }
            if flags & UInt32(LIBSSH2_SFTP_ATTR_ACMODTIME) != 0 {
                guard uint32() != nil, let value = uint32() else { return nil }
                modificationTime = UInt(value)
            }
            if flags & UInt32(LIBSSH2_SFTP_ATTR_EXTENDED) != 0 {
                guard let count = uint32() else { return nil }
                for _ in 0..<count {
                    guard string() != nil, string() != nil else { return nil }
                }
            }
            return SSHSFTPFileStatus(
                permissions: permissions, size: size, modificationTime: modificationTime)
        }
    }
}
