import Foundation

package struct GrokStoreMessage: Sendable {
    package enum Value: Sendable {
        case number(UInt64)
        case bytes(ArraySlice<UInt8>, isCut: Bool)
    }

    package let fields: [(number: Int, value: Value)]

    package init(_ data: Data) {
        self.init(ArraySlice([UInt8](data)))
    }

    package init(_ bytes: ArraySlice<UInt8>) {
        var fields: [(number: Int, value: Value)] = []
        var position = bytes.startIndex
        func varint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while position < bytes.endIndex, shift < 64 {
                let byte = bytes[position]
                position += 1
                value |= UInt64(byte & 0x7F) << shift
                if byte < 0x80 { return value }
                shift += 7
            }
            return nil
        }
        scan: while position < bytes.endIndex, let tag = varint(), let number = Int(exactly: tag >> 3), number > 0 {
            switch tag & 7 {
            case 0:
                guard let value = varint() else { break scan }
                fields.append((number, .number(value)))
            case 1:
                position += 8
            case 2:
                guard let length = varint().flatMap({ Int(exactly: $0) }) else { break scan }
                let rest = bytes.endIndex - position
                let end = position + min(length, rest)
                fields.append((number, .bytes(bytes[position..<end], isCut: length > rest)))
                position = end
            case 5:
                position += 4
            default:
                break scan
            }
        }
        self.fields = fields
    }

    package func has(_ number: Int) -> Bool {
        fields.contains { $0.number == number }
    }

    package func number(_ number: Int) -> Int64? {
        for field in fields where field.number == number {
            if case .number(let value) = field.value { return Int64(bitPattern: value) }
        }
        return nil
    }

    package func bytes(_ number: Int) -> ArraySlice<UInt8>? {
        for field in fields where field.number == number {
            if case .bytes(let value, _) = field.value { return value }
        }
        return nil
    }

    package func string(_ number: Int) -> String? {
        for field in fields where field.number == number {
            if case .bytes(let value, let isCut) = field.value { return Self.text(value, isCut: isCut) }
        }
        return nil
    }

    package func strings(_ number: Int) -> [String] {
        fields.compactMap { field in
            guard field.number == number, case .bytes(let value, let isCut) = field.value else { return nil }
            return Self.text(value, isCut: isCut)
        }
    }

    package func message(_ number: Int) -> GrokStoreMessage? {
        bytes(number).map(GrokStoreMessage.init)
    }

    package func messages(_ number: Int) -> [GrokStoreMessage] {
        fields.compactMap { field in
            guard field.number == number, case .bytes(let value, _) = field.value else { return nil }
            return GrokStoreMessage(value)
        }
    }

    package func isCut(_ number: Int) -> Bool {
        fields.contains { field in
            if field.number == number, case .bytes(_, true) = field.value { true } else { false }
        }
    }

    package func reference(_ number: Int) -> String? {
        guard let bytes = bytes(number), bytes.count == 32 else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    package func numbers(_ number: Int) -> [Int] {
        fields.flatMap { field -> [Int] in
            guard field.number == number else { return [] }
            switch field.value {
            case .number(let value): return [Int(clamping: value)]
            case .bytes(let packed, _):
                var values: [Int] = []
                var value: UInt64 = 0
                var shift: UInt64 = 0
                for byte in packed {
                    guard shift < 64 else { return values }
                    value |= UInt64(byte & 0x7F) << shift
                    shift += 7
                    if byte < 0x80 {
                        values.append(Int(clamping: value))
                        value = 0
                        shift = 0
                    }
                }
                return values
            }
        }
    }

    private static func text(_ bytes: ArraySlice<UInt8>, isCut: Bool) -> String {
        var text = String(decoding: bytes, as: UTF8.self)
        while isCut, text.unicodeScalars.last == "\u{FFFD}" { text.unicodeScalars.removeLast() }
        return text
    }
}
