import Foundation
import HeelerSSH
import HeelerCore

/// The byte-stream boundary of herdr's non-PTY terminal controller.
package protocol WindowsTerminalExecChannel: Sendable {
    func write(_ data: Data, timeout: Duration) async throws
    func read(maximumBytes: Int, timeout: Duration) async throws -> Data?
    func exitStatus(timeout: Duration) async throws -> Int32
    func close(timeout: Duration) async throws
}

extension SSHExecChannel: WindowsTerminalExecChannel {}

/// Adapts herdr's Windows-compatible terminal session controller to Attach.
/// Its frames are rendered viewports, rather than the pane's original output.
/// The virtual screen advertises SGR mouse input, which this adapter converts
/// to semantic commands so herdr can consult the actual pane's terminal modes.
package actor WindowsTerminalChannel: HeelerSSHAttachChannel {
    // herdr 0.9.3 permits 32 MiB client frames, including inline graphics.
    // Base64 expands that payload by 4/3; the allowance covers JSON metadata.
    package static let maximumRecordBytes = ((32 * 1024 * 1024 + 2) / 3) * 4 + 4_096
    // The controller interprets a complete bracketed paste semantically and
    // encodes it for the actual pane, including panes that do not enable 2004.
    package static let screenStart = Data("\u{1B}[?1049h\u{1B}[?1000h\u{1B}[?1006h\u{1B}[?2004h".utf8)
    package static let screenEnd = Data("\u{1B}[?2004l\u{1B}[?1006l\u{1B}[?1000l\u{1B}[?1049l".utf8)

    private static let readChunkBytes = 64 * 1024

    private let channel: any WindowsTerminalExecChannel
    private let maximumRecordBytes: Int
    private let decoder = JSONDecoder()
    private var pending = Data()
    private var pendingHead = 0
    private var searchedOffset = 0
    private var decoded = Data()
    private var decodedHead = 0
    private var lastSequence: UInt64?
    private var ended = false
    private var reachedEOF = false
    private var failure: TransportError?
    private var closed = false

    package init(
        channel: any WindowsTerminalExecChannel,
        maximumRecordBytes: Int = WindowsTerminalChannel.maximumRecordBytes
    ) {
        self.channel = channel
        self.maximumRecordBytes = max(1, maximumRecordBytes)
    }

    package func write(_ data: Data, timeout: Duration) async throws {
        guard !ended, !closed else { throw SSHError.channelFailed }
        guard !data.isEmpty else { return }
        let commands = try WindowsTerminalCommandCodec.input(data)
        try await channel.write(commands, timeout: timeout)
    }

    package func resize(columns: Int, rows: Int, timeout: Duration) async throws {
        guard !ended, !closed else { throw SSHError.channelFailed }
        guard (1...Int(UInt16.max)).contains(columns),
            (1...Int(UInt16.max)).contains(rows)
        else {
            throw TransportError.channelFailed(detail: String(localized: "invalid terminal controller geometry"))
        }
        try await channel.write(
            try WindowsTerminalCommandCodec.record(
                ["type": "terminal.resize", "cols": columns, "rows": rows]),
            timeout: timeout)
    }

    package func read(maximumBytes: Int, timeout: Duration) async throws -> Data? {
        guard maximumBytes > 0 else { throw SSHError.channelFailed }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while true {
            try Task.checkCancellation()
            if decodedHead < decoded.count {
                let take = min(maximumBytes, decoded.count - decodedHead)
                let start = decoded.startIndex + decodedHead
                let bytes = decoded.subdata(in: start..<(start + take))
                decodedHead += take
                compactDecodedIfNeeded()
                return bytes
            }
            if let failure { throw failure }
            if ended || closed { return nil }

            let searchStart = pending.startIndex + searchedOffset
            if searchStart < pending.endIndex,
                let newline = pending[searchStart..<pending.endIndex].firstIndex(of: 0x0A)
            {
                let lineStart = pending.startIndex + pendingHead
                let lineLength = newline - lineStart
                let line = pending.subdata(in: lineStart..<newline)
                pendingHead = (newline - pending.startIndex) + 1
                searchedOffset = pendingHead
                compactPendingIfNeeded()
                guard lineLength <= maximumRecordBytes else {
                    throw recordFailure(String(localized: "terminal controller record exceeded its size limit"))
                }
                try decode(line)
                continue
            }
            searchedOffset = pending.count
            let pendingCount = pending.count - pendingHead
            guard pendingCount <= maximumRecordBytes else {
                throw recordFailure(String(localized: "terminal controller record exceeded its size limit"))
            }
            let remaining = clock.now.duration(to: deadline)
            guard remaining > .zero else { throw SSHError.timedOut }
            guard let bytes = try await channel.read(
                maximumBytes: min(Self.readChunkBytes, maximumRecordBytes - pendingCount + 1),
                timeout: remaining)
            else {
                guard pendingCount == 0 else {
                    throw recordFailure(String(localized: "terminal controller ended inside a JSON record"))
                }
                ended = true
                reachedEOF = true
                if lastSequence != nil { decoded.append(Self.screenEnd) }
                continue
            }
            if pendingHead > 0, pendingHead >= pending.count {
                pending.removeAll(keepingCapacity: true)
                pendingHead = 0
                searchedOffset = 0
            }
            pending.append(bytes)
        }
    }

    private func compactPendingIfNeeded() {
        guard pendingHead > 0 else { return }
        if pendingHead >= pending.count {
            pending.removeAll(keepingCapacity: true)
            pendingHead = 0
            searchedOffset = 0
        } else if pendingHead >= 65_536 && pendingHead * 2 >= pending.count {
            pending = pending.subdata(in: (pending.startIndex + pendingHead)..<pending.endIndex)
            searchedOffset -= pendingHead
            pendingHead = 0
        }
    }

    private func compactDecodedIfNeeded() {
        guard decodedHead > 0 else { return }
        if decodedHead >= decoded.count {
            decoded.removeAll(keepingCapacity: true)
            decodedHead = 0
        } else if decodedHead >= 65_536 && decodedHead * 2 >= decoded.count {
            decoded = decoded.subdata(in: (decoded.startIndex + decodedHead)..<decoded.endIndex)
            decodedHead = 0
        }
    }

    package func exitStatus(timeout: Duration) async throws -> Int32 {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !reachedEOF {
            try Task.checkCancellation()
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { throw SSHError.timedOut }
            if try await channel.read(maximumBytes: Self.readChunkBytes, timeout: remaining) == nil {
                reachedEOF = true
            }
        }
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { throw SSHError.timedOut }
        let status = try await channel.exitStatus(timeout: remaining)
        return status == 0 && failure != nil ? 1 : status
    }

    package func close(timeout: Duration) async throws {
        guard !closed else { return }
        closed = true
        if !ended {
            try? await channel.write(
                try WindowsTerminalCommandCodec.record(["type": "terminal.release"]),
                timeout: timeout)
        }
        try await channel.close(timeout: timeout)
    }

    private func decode(_ line: Data) throws {
        if line.allSatisfy({ $0 == 0x0D || $0 == 0x20 || $0 == 0x09 }) { return }
        let record: TerminalRecord
        do {
            record = try decoder.decode(TerminalRecord.self, from: line)
        } catch is FrameRecordDecodeError {
            throw recordFailure(String(localized: "invalid terminal controller frame"))
        } catch is ClosedRecordDecodeError {
            throw recordFailure(String(localized: "invalid terminal controller close record"))
        } catch {
            throw recordFailure(String(localized: "invalid terminal controller JSON record"))
        }
        switch record {
        case .frame(let sequence, let encoding, let width, let height, let full, let encoded):
            guard encoding == "ansi", let sequence, sequence > 0,
                let width, (1...Int(UInt16.max)).contains(width),
                let height, (1...Int(UInt16.max)).contains(height),
                let full, let encoded,
                let bytes = Data(base64Encoded: encoded)
            else {
                throw recordFailure(String(localized: "invalid terminal controller frame"))
            }
            if let previous = lastSequence {
                guard sequence > previous, full || sequence - previous == 1 else {
                    throw recordFailure(String(localized: "terminal controller frame sequence is incomplete"))
                }
            } else {
                guard full else {
                    throw recordFailure(String(localized: "terminal controller started with a partial frame"))
                }
                decoded.append(AttachBootstrapHandshake.marker)
                decoded.append(Self.screenStart)
            }
            lastSequence = sequence
            decoded.append(bytes)
        case .closed(let rawReason):
            ended = true
            let reason = rawReason?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let reason, !reason.isEmpty, reason != "detached" {
                failure = .channelFailed(detail: String(localized: "terminal controller: \(reason)"))
            } else if lastSequence == nil {
                failure = .channelFailed(detail: String(localized: "terminal controller closed before its first frame"))
            }
            if lastSequence != nil { decoded.append(Self.screenEnd) }
        case .other:
            break
        }
    }

    private func recordFailure(_ detail: String) -> TransportError {
        let error = TransportError.channelFailed(detail: detail)
        failure = error
        return error
    }

    private struct FrameRecordDecodeError: Error {}
    private struct ClosedRecordDecodeError: Error {}

    private enum TerminalRecord: Decodable {
        case frame(seq: UInt64?, encoding: String?, width: Int?, height: Int?, full: Bool?, bytes: String?)
        case closed(reason: String?)
        case other

        private enum CodingKeys: String, CodingKey {
            case type, seq, encoding, width, height, full, bytes, reason
        }

        package init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let type = try container.decode(String.self, forKey: .type)
            switch type {
            case "terminal.frame":
                do {
                    self = .frame(
                        seq: try container.decodeIfPresent(UInt64.self, forKey: .seq),
                        encoding: try container.decodeIfPresent(String.self, forKey: .encoding),
                        width: try container.decodeIfPresent(Int.self, forKey: .width),
                        height: try container.decodeIfPresent(Int.self, forKey: .height),
                        full: try container.decodeIfPresent(Bool.self, forKey: .full),
                        bytes: try container.decodeIfPresent(String.self, forKey: .bytes))
                } catch {
                    throw FrameRecordDecodeError()
                }
            case "terminal.closed":
                do {
                    self = .closed(reason: try container.decodeIfPresent(String.self, forKey: .reason))
                } catch {
                    throw ClosedRecordDecodeError()
                }
            default:
                self = .other
            }
        }
    }
}

/// Controller records always encode arbitrary terminal bytes as base64.
/// A complete SGR mouse report instead uses herdr's semantic input, so a plain
/// shell never receives an escape sequence merely because this viewport made
/// mouse scrolling available to the client.
package enum WindowsTerminalCommandCodec {
    package static func input(_ bytes: Data) throws -> Data {
        if let reports = mouseReports(bytes) {
            return try reports.reduce(into: Data()) { $0.append(try record($1)) }
        }
        return try record(["type": "terminal.input", "bytes": bytes.base64EncodedString()])
    }

    package static func record(_ value: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
        data.append(0x0A)
        return data
    }

    private static func mouseReports(_ bytes: Data) -> [[String: Any]]? {
        guard let text = String(data: bytes, encoding: .utf8) else { return nil }
        var tail = text[...]
        var commands: [[String: Any]] = []
        while !tail.isEmpty {
            guard tail.hasPrefix("\u{1B}[<") else { return nil }
            tail = tail.dropFirst(3)
            guard let end = tail.firstIndex(where: { $0 == "M" || $0 == "m" }) else { return nil }
            let values = tail[..<end].split(separator: ";", omittingEmptySubsequences: false)
            guard values.count == 3,
                let button = Int(values[0]), (0...127).contains(button),
                let column = Int(values[1]), (1...Int(UInt16.max)).contains(column),
                let row = Int(values[2]), (1...Int(UInt16.max)).contains(row)
            else { return nil }
            let release = tail[end] == "m"
            tail = tail[tail.index(after: end)...]
            let modifiers = (button & 4 != 0 ? 1 : 0)
                | (button & 8 != 0 ? 4 : 0)
                | (button & 16 != 0 ? 2 : 0)
            if button & 64 != 0 {
                guard !release, button & 3 < 2 else { return nil }
                commands.append([
                    "type": "terminal.scroll", "direction": button & 1 == 0 ? "up" : "down",
                    "lines": 1, "source": "wheel", "column": column - 1, "row": row - 1,
                    "modifiers": modifiers,
                ])
            } else {
                let index = button & 3
                guard index < 3 else { return nil }
                let action = release ? "up" : button & 32 != 0 ? "drag" : "down"
                commands.append([
                    "type": "terminal.mouse", "action": action,
                    "button": ["left", "middle", "right"][index],
                    "column": column - 1, "row": row - 1, "modifiers": modifiers,
                ])
            }
        }
        return commands.isEmpty ? nil : commands
    }
}
