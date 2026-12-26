import Foundation

/// One command's reply on a tmux control-mode client: the lines between its
/// `%begin` and its `%end` or `%error` (ADR 0045).
package struct TmuxControlReply: Equatable, Sendable {
    /// tmux's number for the command. It counts every command the server ran,
    /// so it says nothing about which of this client's commands it was.
    package var number: UInt64
    /// The command was one this client wrote. The commands the client was
    /// started with, one block each, and commands from elsewhere say false.
    package var fromClient: Bool
    /// `%end` rather than `%error`.
    package var succeeded: Bool
    /// What the command printed, a line each without its newline, with the
    /// bytes tmux wrote: `capture-pane -e` lines keep their escape sequences.
    package var lines: [Data]

    package init(number: UInt64, fromClient: Bool, succeeded: Bool, lines: [Data]) {
        self.number = number
        self.fromClient = fromClient
        self.succeeded = succeeded
        self.lines = lines
    }
}

/// The notifications an Attach acts on. Every other one is `.other`.
package enum TmuxControlNotification: Equatable, Sendable {
    /// `pause-after` paused the pane: tmux drops its output until it continues.
    case paused(pane: String)
    case continued(pane: String)
    case sessionsChanged
    /// A window left the client's session: closed, or unlinked from it.
    case windowClosed(window: String)
    /// A window outside the client's session closed or left its last session.
    case unlinkedWindowClosed(window: String)
    case layoutChanged(window: String)
    case clientSessionChanged
    case clientDetached
    case sessionWindowChanged
    /// The client was moved to another session, as tmux does when the one it
    /// was attached to ends and `detach-on-destroy` is off.
    case sessionChanged(session: String)
    /// Any other notification, by its name with the `%`.
    case other(name: String)
}

/// Reads what a tmux control-mode client prints (ADR 0045), in whatever pieces
/// the channel delivers it. Between a `%begin` and the `%end` or `%error` with
/// the same time and number every line belongs to the block, so a captured
/// pane that shows `%end` lines cannot end one early. Outside a block, a line
/// is pane output or a notification; anything else (a shell's message, an
/// empty line) is dropped.
package struct TmuxControlReader: Sendable {
    package enum Event: Equatable, Sendable {
        case reply(TmuxControlReply)
        /// Bytes the pane wrote, its octal escapes decoded. `%output` and the
        /// `%extended-output` that `pause-after` turns it into read the same.
        case output(pane: String, bytes: Data)
        case notification(TmuxControlNotification)
        /// The client is ending. tmux gives a reason for some endings.
        case exit(reason: String?)
    }

    /// A line or a block grew past the reader's limit: either this is not a
    /// control client's stream, or it is more than Heeler holds in memory.
    package struct Overflow: Error, Equatable {}

    private struct Block: Sendable {
        /// What follows `%begin` on its line; the closing line repeats it.
        var guardFields: Data
        var number: UInt64
        var fromClient: Bool
        var lines: [Data] = []
        var size = 0
    }

    private let lineLimit: Int
    private let blockLimit: Int
    private var pending = Data()
    private var head = 0
    private var searched = 0
    private var block: Block?

    package init(lineLimit: Int = 16 << 20, blockLimit: Int = 64 << 20) {
        self.lineLimit = lineLimit
        self.blockLimit = blockLimit
    }

    package mutating func read(_ bytes: Data) throws -> [Event] {
        if !bytes.isEmpty {
            pending.append(bytes)
        }
        var events: [Event] = []
        let base = pending.startIndex
        var lineStart = base + head
        var searchFrom = lineStart + searched
        let end = pending.endIndex
        while searchFrom < end, let newline = pending[searchFrom..<end].firstIndex(of: 0x0A) {
            let lineLength = newline - lineStart
            guard lineLength <= lineLimit else { throw Overflow() }
            if let event = try take(pending[lineStart..<newline]) {
                events.append(event)
            }
            lineStart = newline + 1
            searchFrom = lineStart
        }
        head = lineStart - base
        let remaining = pending.count - head
        if remaining == 0 {
            pending.removeAll(keepingCapacity: true)
            head = 0
        } else if head >= 65536, head * 2 >= pending.count {
            pending.removeSubrange(base..<(base + head))
            head = 0
        }
        searched = remaining
        guard remaining <= lineLimit else { throw Overflow() }
        return events
    }

    private mutating func take(_ line: Data.SubSequence) throws -> Event? {
        if var open = block {
            if let succeeded = Self.closes(open, line) {
                block = nil
                return .reply(
                    TmuxControlReply(
                        number: open.number, fromClient: open.fromClient, succeeded: succeeded, lines: open.lines))
            }
            open.size += line.count + 1
            guard open.size <= blockLimit else { throw Overflow() }
            block = nil
            open.lines.append(Data(line))
            block = open
            return nil
        }
        guard line.first == UInt8(ascii: "%") else { return nil }
        let (nameBytes, arguments) = Self.firstWord(of: line)
        if nameBytes.elementsEqual(Self.outputTag) {
            guard let arguments else { return .notification(.other(name: "%output")) }
            let (pane, data) = Self.firstWord(of: arguments)
            return .output(pane: String(decoding: pane, as: UTF8.self), bytes: data.map(Self.unescaped) ?? Data())
        }
        if nameBytes.elementsEqual(Self.extendedOutputTag) {
            guard let arguments else { return .notification(.other(name: "%extended-output")) }
            let (pane, rest) = Self.firstWord(of: arguments)
            return .output(
                pane: String(decoding: pane, as: UTF8.self),
                bytes: rest.map { Self.unescaped(Self.extendedOutputValue($0)) } ?? Data())
        }
        if nameBytes.elementsEqual(Self.beginTag) {
            guard let opened = Self.begins(arguments) else { return .notification(.other(name: "%begin")) }
            block = opened
            return nil
        }
        if nameBytes.elementsEqual(Self.exitTag) {
            guard let arguments, !arguments.isEmpty else { return .exit(reason: nil) }
            return .exit(reason: String(decoding: arguments, as: UTF8.self))
        }
        if nameBytes.elementsEqual(Self.sessionsChangedTag) {
            return .notification(.sessionsChanged)
        }
        if nameBytes.elementsEqual(Self.clientSessionChangedTag) {
            return .notification(.clientSessionChanged)
        }
        if nameBytes.elementsEqual(Self.clientDetachedTag) {
            return .notification(.clientDetached)
        }
        if nameBytes.elementsEqual(Self.sessionWindowChangedTag) {
            return .notification(.sessionWindowChanged)
        }
        return .notification(Self.notification(nameBytes, about: arguments))
    }

    private static func notification(_ nameBytes: Data.SubSequence, about arguments: Data.SubSequence?) -> TmuxControlNotification {
        guard let arguments else { return .other(name: String(decoding: nameBytes, as: UTF8.self)) }
        let subject = String(decoding: firstWord(of: arguments).word, as: UTF8.self)
        if nameBytes.elementsEqual(pauseTag) { return .paused(pane: subject) }
        if nameBytes.elementsEqual(continueTag) { return .continued(pane: subject) }
        if nameBytes.elementsEqual(windowCloseTag) { return .windowClosed(window: subject) }
        if nameBytes.elementsEqual(unlinkedWindowCloseTag) { return .unlinkedWindowClosed(window: subject) }
        if nameBytes.elementsEqual(layoutChangeTag) { return .layoutChanged(window: subject) }
        if nameBytes.elementsEqual(sessionChangedTag) { return .sessionChanged(session: subject) }
        return .other(name: String(decoding: nameBytes, as: UTF8.self))
    }

    private static func begins(_ arguments: Data.SubSequence?) -> Block? {
        guard let arguments else { return nil }
        let fields = arguments.split(separator: 0x20, omittingEmptySubsequences: false)
        guard fields.count == 3,
            let number = parseUInt64(fields[1]),
            let flags = parseInt(fields[2])
        else { return nil }
        var guardFields = Data(capacity: arguments.count + 1)
        guardFields.append(0x20)
        guardFields.append(contentsOf: arguments)
        return Block(guardFields: guardFields, number: number, fromClient: flags & 1 != 0)
    }

    private static func parseUInt64(_ bytes: Data.SubSequence) -> UInt64? {
        guard !bytes.isEmpty else { return nil }
        var value: UInt64 = 0
        for byte in bytes {
            guard byte >= 0x30, byte <= 0x39 else { return nil }
            let (multiplied, overflow1) = value.multipliedReportingOverflow(by: 10)
            let (added, overflow2) = multiplied.addingReportingOverflow(UInt64(byte - 0x30))
            guard !overflow1, !overflow2 else { return nil }
            value = added
        }
        return value
    }

    private static func parseInt(_ bytes: Data.SubSequence) -> Int? {
        guard !bytes.isEmpty else { return nil }
        var index = bytes.startIndex
        var negative = false
        if bytes[index] == UInt8(ascii: "-") {
            negative = true
            index += 1
            guard index < bytes.endIndex else { return nil }
        }
        var value = 0
        while index < bytes.endIndex {
            let byte = bytes[index]
            guard byte >= 0x30, byte <= 0x39 else { return nil }
            let (multiplied, overflow1) = value.multipliedReportingOverflow(by: 10)
            let (added, overflow2) = multiplied.addingReportingOverflow(Int(byte - 0x30))
            guard !overflow1, !overflow2 else { return nil }
            value = added
            index += 1
        }
        return negative ? -value : value
    }

    private static func closes(_ block: Block, _ line: Data.SubSequence) -> Bool? {
        let guardCount = block.guardFields.count
        if line.count == endPrefix.count + guardCount,
            line.starts(with: endPrefix),
            line[(line.startIndex + endPrefix.count)...].elementsEqual(block.guardFields)
        {
            return true
        }
        if line.count == errorPrefix.count + guardCount,
            line.starts(with: errorPrefix),
            line[(line.startIndex + errorPrefix.count)...].elementsEqual(block.guardFields)
        {
            return false
        }
        return nil
    }

    private static let endPrefix = Array("%end".utf8)
    private static let errorPrefix = Array("%error".utf8)
    private static let beginTag = Array("%begin".utf8)
    private static let outputTag = Array("%output".utf8)
    private static let extendedOutputTag = Array("%extended-output".utf8)
    private static let exitTag = Array("%exit".utf8)
    private static let sessionsChangedTag = Array("%sessions-changed".utf8)
    private static let clientSessionChangedTag = Array("%client-session-changed".utf8)
    private static let clientDetachedTag = Array("%client-detached".utf8)
    private static let sessionWindowChangedTag = Array("%session-window-changed".utf8)
    private static let pauseTag = Array("%pause".utf8)
    private static let continueTag = Array("%continue".utf8)
    private static let windowCloseTag = Array("%window-close".utf8)
    private static let unlinkedWindowCloseTag = Array("%unlinked-window-close".utf8)
    private static let layoutChangeTag = Array("%layout-change".utf8)
    private static let sessionChangedTag = Array("%session-changed".utf8)
    private static let extendedSeparator = Data(" : ".utf8)

    private static func firstWord(of data: Data.SubSequence) -> (word: Data.SubSequence, rest: Data.SubSequence?) {
        guard let space = data.firstIndex(of: 0x20) else { return (data, nil) }
        return (data[data.startIndex..<space], data[(space + 1)...])
    }

    private static func extendedOutputValue(_ fields: Data.SubSequence) -> Data.SubSequence {
        if let separator = fields.range(of: extendedSeparator) {
            return fields[separator.upperBound...]
        }
        return fields[fields.endIndex...]
    }

    package static func unescaped(_ data: Data) -> Data {
        guard !data.isEmpty else { return Data() }
        return data.withUnsafeBytes { rawBuffer in
            guard let rawBase = rawBuffer.baseAddress else { return Data() }
            let base = rawBase.assumingMemoryBound(to: UInt8.self)
            let count = rawBuffer.count
            guard let firstSlash = memchr(rawBase, 0x5C, count) else {
                return Data(bytes: rawBase, count: count)
            }
            var decoded = Data(capacity: count)
            var spanStart = 0
            var index = UnsafeRawPointer(firstSlash) - rawBase
            while index < count {
                if index + 3 < count,
                    let value = octalByte(base[index + 1], base[index + 2], base[index + 3])
                {
                    if index > spanStart {
                        decoded.append(base + spanStart, count: index - spanStart)
                    }
                    decoded.append(value)
                    index += 4
                    spanStart = index
                } else {
                    index += 1
                }
                guard index < count else { break }
                if let nextSlash = memchr(rawBase + index, 0x5C, count - index) {
                    index = UnsafeRawPointer(nextSlash) - rawBase
                } else {
                    break
                }
            }
            if spanStart < count {
                decoded.append(base + spanStart, count: count - spanStart)
            }
            return decoded
        }
    }

    private static func octalByte(_ high: UInt8, _ middle: UInt8, _ low: UInt8) -> UInt8? {
        let zero = UInt8(ascii: "0")
        guard high >= zero && high <= zero + 3,
            middle >= zero && middle <= zero + 7,
            low >= zero && low <= zero + 7
        else { return nil }
        return (high - zero) << 6 | (middle - zero) << 3 | (low - zero)
    }
}
