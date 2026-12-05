import Darwin
import Foundation

/// Which end of a connection a codec serves. RFC 6455 has a client mask every
/// frame it sends and a server mask none, and each side fails a frame that
/// breaks the rule for the other.
package enum WebSocketRole: Sendable {
    case client
    case server
}

package enum WebSocketOpcode: UInt8, Sendable {
    case continuation = 0x0
    case text = 0x1
    case binary = 0x2
    case close = 0x8
    case ping = 0x9
    case pong = 0xA

    package var isControl: Bool { rawValue & 0x8 != 0 }
}

/// A close frame's status code (RFC 6455 section 7.4).
package struct WebSocketCloseCode: RawRepresentable, Hashable, Sendable {
    package let rawValue: UInt16

    package init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    package static let normalClosure = Self(rawValue: 1000)
    package static let goingAway = Self(rawValue: 1001)
    package static let protocolError = Self(rawValue: 1002)
    package static let unsupportedData = Self(rawValue: 1003)
    /// Reported for a close frame that carried no code. Never sent.
    package static let noStatusReceived = Self(rawValue: 1005)
    package static let invalidPayload = Self(rawValue: 1007)
    package static let policyViolation = Self(rawValue: 1008)
    package static let messageTooBig = Self(rawValue: 1009)
    package static let internalError = Self(rawValue: 1011)
    package static let tryAgainLater = Self(rawValue: 1013)

    /// Whether a close frame may carry this code: the codes RFC 6455 and the
    /// IANA registry define, and the 3000-4999 range for libraries and
    /// applications. 1005, 1006 and 1015 only ever describe a connection.
    package var mayBeSent: Bool {
        switch rawValue {
        case 1000...1003, 1007...1014, 3000...4999: true
        default: false
        }
    }
}

/// What a peer's close frame said. A frame with no payload reads as
/// `.noStatusReceived` with an empty reason.
package struct WebSocketClose: Sendable, Equatable {
    package let code: WebSocketCloseCode
    package let reason: String

    package init(code: WebSocketCloseCode, reason: String = "") {
        self.code = code
        self.reason = reason
    }

    package init(payload: Data) throws(WebSocketViolation) {
        let bytes = [UInt8](payload)
        guard !bytes.isEmpty else {
            self.init(code: .noStatusReceived)
            return
        }
        guard bytes.count >= 2 else { throw .malformedClosePayload }
        let code = WebSocketCloseCode(rawValue: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        guard code.mayBeSent else { throw .invalidCloseCode }
        guard let reason = String(validating: bytes.dropFirst(2), as: UTF8.self) else { throw .invalidUTF8 }
        self.init(code: code, reason: reason)
    }
}

/// One way a peer broke RFC 6455. Each fails the connection with its close code.
package enum WebSocketViolation: Error, Sendable, Equatable {
    case reservedBitsSet
    case unknownOpcode
    case maskedServerFrame
    case unmaskedClientFrame
    case fragmentedControlFrame
    case oversizedControlFrame
    /// A 64-bit length with its most significant bit set.
    case invalidLength
    /// A continuation frame with no message in progress.
    case unexpectedContinuation
    /// A new text or binary frame while a fragmented message is in progress.
    case expectedContinuation
    /// A close frame with a one-byte payload.
    case malformedClosePayload
    case invalidCloseCode
    case invalidUTF8
    case messageTooBig

    package var closeCode: WebSocketCloseCode {
        switch self {
        case .invalidUTF8: .invalidPayload
        case .messageTooBig: .messageTooBig
        default: .protocolError
        }
    }
}

/// One frame with its payload unmasked.
package struct WebSocketFrame: Sendable, Equatable {
    package static let maximumControlPayloadBytes = 125
    /// A close frame's reason fits beside its two-byte code.
    package static let maximumCloseReasonBytes = maximumControlPayloadBytes - 2

    package var opcode: WebSocketOpcode
    package var payload: Data
    package var isFinal: Bool
    /// The key the payload arrived masked with. Encoding takes its key separately.
    package var maskKey: UInt32?

    package init(opcode: WebSocketOpcode, payload: Data = Data(), isFinal: Bool = true, maskKey: UInt32? = nil) {
        self.opcode = opcode
        self.payload = payload
        self.isFinal = isFinal
        self.maskKey = maskKey
    }

    /// A close frame. With no code it has no payload; a reason too long for
    /// the frame is cut at the last whole character that fits.
    package static func close(_ code: WebSocketCloseCode?, reason: String = "") -> WebSocketFrame {
        guard let code else { return WebSocketFrame(opcode: .close) }
        var payload = Data([UInt8(code.rawValue >> 8), UInt8(code.rawValue & 0xFF)])
        var reasonBytes = 0
        for character in reason {
            let count = character.utf8.count
            guard reasonBytes + count <= maximumCloseReasonBytes else { break }
            payload.append(contentsOf: character.utf8)
            reasonBytes += count
        }
        return WebSocketFrame(opcode: .close, payload: payload)
    }

    package func encoded(maskKey: UInt32?) -> Data {
        let count = payload.count
        let lengthBytes = count < 126 ? 0 : count <= Int(UInt16.max) ? 2 : 8
        let headerBytes = 2 + lengthBytes + (maskKey == nil ? 0 : 4)
        var result = Data(count: headerBytes + count)
        result.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            base[0] = (isFinal ? 0x80 : 0) | opcode.rawValue
            let maskBit: UInt8 = maskKey == nil ? 0 : 0x80
            var cursor = 2
            if count < 126 {
                base[1] = maskBit | UInt8(count)
            } else if count <= Int(UInt16.max) {
                base[1] = maskBit | 126
                base[2] = UInt8(truncatingIfNeeded: count >> 8)
                base[3] = UInt8(truncatingIfNeeded: count)
                cursor = 4
            } else {
                base[1] = maskBit | 127
                let length = UInt64(count)
                base[2] = UInt8(truncatingIfNeeded: length >> 56)
                base[3] = UInt8(truncatingIfNeeded: length >> 48)
                base[4] = UInt8(truncatingIfNeeded: length >> 40)
                base[5] = UInt8(truncatingIfNeeded: length >> 32)
                base[6] = UInt8(truncatingIfNeeded: length >> 24)
                base[7] = UInt8(truncatingIfNeeded: length >> 16)
                base[8] = UInt8(truncatingIfNeeded: length >> 8)
                base[9] = UInt8(truncatingIfNeeded: length)
                cursor = 10
            }
            if let maskKey {
                base[cursor] = UInt8(truncatingIfNeeded: maskKey >> 24)
                base[cursor + 1] = UInt8(truncatingIfNeeded: maskKey >> 16)
                base[cursor + 2] = UInt8(truncatingIfNeeded: maskKey >> 8)
                base[cursor + 3] = UInt8(truncatingIfNeeded: maskKey)
                cursor += 4
            }
            if count > 0 {
                payload.withUnsafeBytes { src in
                    guard let srcBase = src.baseAddress else { return }
                    memcpy(base.advanced(by: cursor), srcBase, count)
                }
                if let maskKey {
                    Self.applyMask(maskKey, to: base.advanced(by: cursor), count: count)
                }
            }
        }
        return result
    }

    fileprivate static func applyMask(_ key: UInt32, to pointer: UnsafeMutablePointer<UInt8>, count: Int) {
        let k0 = UInt8(truncatingIfNeeded: key >> 24)
        let k1 = UInt8(truncatingIfNeeded: key >> 16)
        let k2 = UInt8(truncatingIfNeeded: key >> 8)
        let k3 = UInt8(truncatingIfNeeded: key)
        var mask64: UInt64 = 0
        withUnsafeMutableBytes(of: &mask64) { bytes in
            bytes[0] = k0
            bytes[1] = k1
            bytes[2] = k2
            bytes[3] = k3
            bytes[4] = k0
            bytes[5] = k1
            bytes[6] = k2
            bytes[7] = k3
        }
        var offset = 0
        let raw = UnsafeMutableRawPointer(pointer)
        while offset + 8 <= count {
            var xored = raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self) ^ mask64
            withUnsafeBytes(of: &xored) { src in
                guard let srcBase = src.baseAddress else { return }
                memcpy(raw.advanced(by: offset), srcBase, 8)
            }
            offset += 8
        }
        while offset < count {
            let maskByte: UInt8
            switch offset & 3 {
            case 0: maskByte = k0
            case 1: maskByte = k1
            case 2: maskByte = k2
            default: maskByte = k3
            }
            pointer[offset] ^= maskByte
            offset += 1
        }
    }
}

package struct WebSocketFrameDecoder: Sendable {
    private static let compactThresholdBytes = 4096

    package let role: WebSocketRole
    private var buffer = Data()
    private var start = 0

    package init(role: WebSocketRole) {
        self.role = role
    }

    package var bufferedByteCount: Int { buffer.count - start }

    package mutating func append(_ bytes: Data) {
        guard !bytes.isEmpty else { return }
        if start == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            start = 0
        } else if start >= Self.compactThresholdBytes, start * 2 >= buffer.count {
            let dropEnd = buffer.index(buffer.startIndex, offsetBy: start)
            buffer.removeSubrange(buffer.startIndex..<dropEnd)
            start = 0
        }
        buffer.append(bytes)
    }

    package mutating func next(payloadLimit: Int) throws(WebSocketViolation) -> WebSocketFrame? {
        let available = buffer.count - start
        guard available >= 2 else { return nil }
        let outcome: Result<(frame: WebSocketFrame, total: Int)?, WebSocketViolation> = buffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return .success(nil) }
            let first = base[start]
            let second = base[start + 1]
            guard first & 0x70 == 0 else { return .failure(.reservedBitsSet) }
            guard let opcode = WebSocketOpcode(rawValue: first & 0x0F) else { return .failure(.unknownOpcode) }
            let isFinal = first & 0x80 != 0
            let isMasked = second & 0x80 != 0
            switch role {
            case .client where isMasked: return .failure(.maskedServerFrame)
            case .server where !isMasked: return .failure(.unmaskedClientFrame)
            default: break
            }
            let shortLength = Int(second & 0x7F)
            if opcode.isControl {
                guard isFinal else { return .failure(.fragmentedControlFrame) }
                guard shortLength <= WebSocketFrame.maximumControlPayloadBytes else {
                    return .failure(.oversizedControlFrame)
                }
            }
            let lengthBytes = shortLength == 126 ? 2 : shortLength == 127 ? 8 : 0
            let headerBytes = 2 + lengthBytes + (isMasked ? 4 : 0)
            guard available >= headerBytes else { return .success(nil) }
            var length = UInt64(shortLength)
            if lengthBytes > 0 {
                length = 0
                for offset in 0..<lengthBytes {
                    length = length << 8 | UInt64(base[start + 2 + offset])
                }
                guard length >> 63 == 0 else { return .failure(.invalidLength) }
            }
            if !opcode.isControl, length > UInt64(max(payloadLimit, 0)) { return .failure(.messageTooBig) }
            let payloadLength = Int(length)
            let total = headerBytes + payloadLength
            guard available >= total else { return .success(nil) }
            var payload = payloadLength > 0
                ? Data(bytes: base.advanced(by: start + headerBytes), count: payloadLength)
                : Data()
            var maskKey: UInt32?
            if isMasked {
                let keyStart = start + 2 + lengthBytes
                let key =
                    (UInt32(base[keyStart]) << 24)
                    | (UInt32(base[keyStart + 1]) << 16)
                    | (UInt32(base[keyStart + 2]) << 8)
                    | UInt32(base[keyStart + 3])
                maskKey = key
                if payloadLength > 0 {
                    payload.withUnsafeMutableBytes { dst in
                        guard let dstBase = dst.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                        WebSocketFrame.applyMask(key, to: dstBase, count: payloadLength)
                    }
                }
            }
            return .success((WebSocketFrame(opcode: opcode, payload: payload, isFinal: isFinal, maskKey: maskKey), total))
        }
        let parsed: (frame: WebSocketFrame, total: Int)?
        switch outcome {
        case .success(let value):
            parsed = value
        case .failure(let violation):
            throw violation
        }
        guard let parsed else { return nil }
        start += parsed.total
        if start == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            start = 0
        }
        return parsed.frame
    }
}

/// A whole message: text is valid UTF-8, binary is any bytes.
package enum WebSocketMessage: Sendable, Equatable {
    case text(String)
    case binary(Data)

    package var byteCount: Int {
        switch self {
        case .text(let text): text.utf8.count
        case .binary(let data): data.count
        }
    }
}

/// What a reader hands up: whole messages, and control frames as they arrive,
/// including between the fragments of a message.
package enum WebSocketInbound: Sendable, Equatable {
    case message(WebSocketMessage)
    case ping(Data)
    case pong(Data)
    case close(WebSocketClose)
}

/// Joins frames into messages and checks what RFC 6455 asks of a message:
/// fragments in order, text that is UTF-8 once whole, and at most
/// `maximumMessageBytes` of payload, which fails before the excess is kept.
package struct WebSocketMessageReader: Sendable {
    package let maximumMessageBytes: Int
    private var decoder: WebSocketFrameDecoder
    private var fragmentOpcode: WebSocketOpcode?
    private var fragments = Data()

    package init(role: WebSocketRole = .client, maximumMessageBytes: Int) {
        decoder = WebSocketFrameDecoder(role: role)
        self.maximumMessageBytes = maximumMessageBytes
    }

    package mutating func append(_ bytes: Data) {
        decoder.append(bytes)
    }

    package mutating func next() throws(WebSocketViolation) -> WebSocketInbound? {
        while true {
            let limit = maximumMessageBytes - fragments.count
            guard let frame = try decoder.next(payloadLimit: limit) else { return nil }
            switch frame.opcode {
            case .ping:
                return .ping(frame.payload)
            case .pong:
                return .pong(frame.payload)
            case .close:
                return .close(try WebSocketClose(payload: frame.payload))
            case .text, .binary:
                guard fragmentOpcode == nil else { throw .expectedContinuation }
                if frame.isFinal { return .message(try Self.message(frame.opcode, frame.payload)) }
                fragmentOpcode = frame.opcode
                fragments = frame.payload
            case .continuation:
                guard let opcode = fragmentOpcode else { throw .unexpectedContinuation }
                fragments.append(frame.payload)
                guard frame.isFinal else { continue }
                let payload = fragments
                fragmentOpcode = nil
                fragments = Data()
                return .message(try Self.message(opcode, payload))
            }
        }
    }

    private static func message(_ opcode: WebSocketOpcode, _ payload: Data) throws(WebSocketViolation)
        -> WebSocketMessage
    {
        guard opcode == .text else { return .binary(payload) }
        guard let text = String(validating: payload, as: UTF8.self) else { throw .invalidUTF8 }
        return .text(text)
    }
}
