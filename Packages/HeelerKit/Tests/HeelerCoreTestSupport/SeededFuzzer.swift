import Foundation

package struct SeededPRNG: RandomNumberGenerator, Sendable {
    package private(set) var state: UInt64

    package init(seed: UInt64) {
        self.state = seed
    }

    package mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    package mutating func split() -> SeededPRNG {
        SeededPRNG(seed: next())
    }

    package mutating func nextBool(numerator: Int = 1, denominator: Int = 2) -> Bool {
        guard denominator > 0, numerator > 0 else { return false }
        guard numerator < denominator else { return true }
        return nextInt(in: 0...(denominator - 1)) < numerator
    }

    package mutating func nextUInt8() -> UInt8 {
        UInt8(truncatingIfNeeded: next())
    }

    package mutating func nextUInt16() -> UInt16 {
        UInt16(truncatingIfNeeded: next())
    }

    package mutating func nextUInt32() -> UInt32 {
        UInt32(truncatingIfNeeded: next())
    }

    package mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(bitPattern: Int64(range.upperBound) &- Int64(range.lowerBound))
        if span == UInt64.max {
            return Int(truncatingIfNeeded: next())
        }
        let offset = next() % (span &+ 1)
        return range.lowerBound + Int(offset)
    }

    package mutating func pick<Element>(from values: [Element]) -> Element? {
        guard !values.isEmpty else { return nil }
        return values[nextInt(in: 0...(values.count - 1))]
    }

    package mutating func nextBytes(count: Int) -> Data {
        guard count > 0 else { return Data() }
        var bytes = [UInt8]()
        bytes.reserveCapacity(count)
        var remaining = count
        while remaining >= 8 {
            var word = next()
            for _ in 0..<8 {
                bytes.append(UInt8(truncatingIfNeeded: word))
                word >>= 8
            }
            remaining -= 8
        }
        if remaining > 0 {
            var word = next()
            for _ in 0..<remaining {
                bytes.append(UInt8(truncatingIfNeeded: word))
                word >>= 8
            }
        }
        return Data(bytes)
    }

    package mutating func nextBytes(countRange: ClosedRange<Int>) -> Data {
        nextBytes(count: nextInt(in: countRange))
    }

    package mutating func chunkSplits(of data: Data, maxChunks: Int = 12) -> [Data] {
        guard !data.isEmpty else { return [Data()] }
        let targetChunks = nextInt(in: 1...max(1, min(maxChunks, data.count + 2)))
        var chunks: [Data] = []
        chunks.reserveCapacity(targetChunks)
        var cursor = data.startIndex
        for step in 0..<targetChunks {
            if step == targetChunks - 1 {
                chunks.append(Data(data[cursor..<data.endIndex]))
                break
            }
            let remaining = data.distance(from: cursor, to: data.endIndex)
            if remaining == 0 {
                chunks.append(Data())
                continue
            }
            let take = nextInt(in: 0...remaining)
            let nextIndex = data.index(cursor, offsetBy: take)
            chunks.append(Data(data[cursor..<nextIndex]))
            cursor = nextIndex
        }
        return chunks
    }
}

package enum ByteMutator {
    private static let interestingControlBytes: [UInt8] = [
        0x00, 0x01, 0x07, 0x08, 0x09, 0x0A, 0x0D, 0x1B, 0x1E, 0x1F, 0x22, 0x27, 0x5C, 0x7F, 0x80, 0xC0, 0xFE, 0xFF,
    ]

    package static func flipBit(_ data: Data, rng: inout SeededPRNG) -> Data {
        guard !data.isEmpty else { return Data([rng.nextUInt8()]) }
        var bytes = [UInt8](data)
        let index = rng.nextInt(in: 0...(bytes.count - 1))
        let bit = UInt8(1 << rng.nextInt(in: 0...7))
        bytes[index] ^= bit
        return Data(bytes)
    }

    package static func flipByte(_ data: Data, rng: inout SeededPRNG) -> Data {
        guard !data.isEmpty else { return Data([rng.nextUInt8()]) }
        var bytes = [UInt8](data)
        let index = rng.nextInt(in: 0...(bytes.count - 1))
        bytes[index] = rng.nextUInt8()
        return Data(bytes)
    }

    package static func truncate(_ data: Data, rng: inout SeededPRNG) -> Data {
        guard !data.isEmpty else { return Data() }
        let newCount = rng.nextInt(in: 0...(data.count - 1))
        return Data(data.prefix(newCount))
    }

    package static func duplicateSlice(_ data: Data, rng: inout SeededPRNG) -> Data {
        guard !data.isEmpty else { return Data([rng.nextUInt8()]) }
        var bytes = [UInt8](data)
        let start = rng.nextInt(in: 0...(bytes.count - 1))
        let maxLen = min(32, bytes.count - start)
        let length = rng.nextInt(in: 1...max(1, maxLen))
        let slice = Array(bytes[start..<(start + length)])
        let insertAt = rng.nextInt(in: 0...bytes.count)
        bytes.insert(contentsOf: slice, at: insertAt)
        return Data(bytes)
    }

    package static func deleteSlice(_ data: Data, rng: inout SeededPRNG) -> Data {
        guard !data.isEmpty else { return Data() }
        var bytes = [UInt8](data)
        let start = rng.nextInt(in: 0...(bytes.count - 1))
        let maxLen = min(32, bytes.count - start)
        let length = rng.nextInt(in: 1...max(1, maxLen))
        bytes.removeSubrange(start..<(start + length))
        return Data(bytes)
    }

    package static func splice(_ lhs: Data, with rhs: Data, rng: inout SeededPRNG) -> Data {
        let leftCut = lhs.isEmpty ? 0 : rng.nextInt(in: 0...lhs.count)
        let rightCut = rhs.isEmpty ? 0 : rng.nextInt(in: 0...rhs.count)
        var result = Data()
        result.reserveCapacity(leftCut + (rhs.count - rightCut))
        result.append(lhs.prefix(leftCut))
        result.append(rhs.dropFirst(rightCut))
        return result
    }

    package static func injectControlBytes(_ data: Data, rng: inout SeededPRNG) -> Data {
        var bytes = [UInt8](data)
        let count = rng.nextInt(in: 1...4)
        for _ in 0..<count {
            let byte = rng.pick(from: interestingControlBytes) ?? 0x00
            let position = rng.nextInt(in: 0...bytes.count)
            bytes.insert(byte, at: position)
        }
        return Data(bytes)
    }

    package static func mutate(
        _ data: Data,
        steps: Int = 1,
        donor: Data? = nil,
        rng: inout SeededPRNG
    ) -> Data {
        var current = data
        let count = max(1, steps)
        for _ in 0..<count {
            switch rng.nextInt(in: 0...6) {
            case 0:
                current = flipBit(current, rng: &rng)
            case 1:
                current = flipByte(current, rng: &rng)
            case 2:
                current = truncate(current, rng: &rng)
            case 3:
                current = duplicateSlice(current, rng: &rng)
            case 4:
                current = deleteSlice(current, rng: &rng)
            case 5:
                let other = donor ?? rng.nextBytes(countRange: 1...32)
                current = splice(current, with: other, rng: &rng)
            default:
                current = injectControlBytes(current, rng: &rng)
            }
        }
        return current
    }

    package static func mutateUTF8(_ text: String, steps: Int = 1, rng: inout SeededPRNG) -> String {
        let mutated = mutate(Data(text.utf8), steps: steps, rng: &rng)
        return String(decoding: mutated, as: UTF8.self)
    }
}

package enum FuzzGenerators {
    private static let identifierAlphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-:")
    private static let unicodePool: [String] = [
        "a", "Z", "0", " ", "/", ".", "-", "_", ":", "~", "\"", "\\", "'", "\t",
        "中", "文", "测", "试", "日", "本", "語", "한", "글", "é", "e\u{0301}",
        "🚀", "⚙\u{FE0F}", "👨\u{200D}💻", "\u{00A0}", "─", "┃", "╭", "╮", "╰", "╯",
        "❯", "›", "»", "△", "●", "⎿", "?", "!", "1.", "2.", "3.",
    ]

    package static func interestingBytes(
        rng: inout SeededPRNG,
        countRange: ClosedRange<Int> = 0...256
    ) -> Data {
        switch rng.nextInt(in: 0...3) {
        case 0:
            return rng.nextBytes(countRange: countRange)
        case 1:
            let count = rng.nextInt(in: countRange)
            return Data(repeating: rng.nextUInt8(), count: count)
        case 2:
            let raw = rng.nextBytes(countRange: countRange)
            return ByteMutator.injectControlBytes(raw, rng: &rng)
        default:
            let text = utf8String(rng: &rng, tokenCountRange: 0...max(1, countRange.upperBound / 2))
            return ByteMutator.mutate(Data(text.utf8), steps: rng.nextInt(in: 1...3), rng: &rng)
        }
    }

    package static func safeIdentifier(
        rng: inout SeededPRNG,
        lengthRange: ClosedRange<Int> = 1...24
    ) -> String {
        let length = rng.nextInt(in: lengthRange)
        var chars: [Character] = []
        chars.reserveCapacity(length)
        for _ in 0..<length {
            chars.append(rng.pick(from: identifierAlphabet) ?? "a")
        }
        return String(chars)
    }

    package static func utf8String(
        rng: inout SeededPRNG,
        tokenCountRange: ClosedRange<Int> = 0...64
    ) -> String {
        let count = rng.nextInt(in: tokenCountRange)
        var out = ""
        out.reserveCapacity(count * 2)
        for _ in 0..<count {
            switch rng.nextInt(in: 0...9) {
            case 0:
                out.append("\n")
            case 1:
                out.append("\r\n")
            case 2:
                out.append("\u{1B}[38;5;\(rng.nextInt(in: 0...255))m")
            default:
                out.append(rng.pick(from: unicodePool) ?? "x")
            }
        }
        return out
    }

    package static func displayText(
        rng: inout SeededPRNG,
        tokenCountRange: ClosedRange<Int> = 1...32
    ) -> String {
        let safePool: [String] = [
            "build", "fix", "test", "pane", "main", "src/app.swift", "heeler", " ", "-", "_",
            "中", "文", "한", "글", "日", "本", "語", "é", "🚀", "⚙\u{FE0F}", "/", ":", ".",
        ]
        let count = rng.nextInt(in: tokenCountRange)
        var out = ""
        for _ in 0..<count {
            out.append(rng.pick(from: safePool) ?? "a")
        }
        return out
    }

    package static func jsonString(rng: inout SeededPRNG, maxDepth: Int = 4) -> String {
        let value = randomJSONValue(rng: &rng, depth: 0, maxDepth: maxDepth)
        return value
    }

    package static func jsonObjectString(rng: inout SeededPRNG, maxDepth: Int = 3) -> String {
        randomJSONObject(rng: &rng, depth: 0, maxDepth: maxDepth)
    }

    private static func randomJSONValue(
        rng: inout SeededPRNG,
        depth: Int,
        maxDepth: Int
    ) -> String {
        let upper = depth >= maxDepth ? 3 : 5
        switch rng.nextInt(in: 0...upper) {
        case 0:
            return "null"
        case 1:
            return rng.nextBool() ? "true" : "false"
        case 2:
            if rng.nextBool(numerator: 1, denominator: 3) {
                let whole = rng.nextInt(in: -100_000...100_000)
                let frac = rng.nextInt(in: 0...9999)
                return "\(whole).\(frac)"
            }
            return "\(rng.nextInt(in: -1_000_000...1_000_000))"
        case 3:
            return escapedJSONString(displayText(rng: &rng, tokenCountRange: 0...10))
        case 4:
            let count = rng.nextInt(in: 0...4)
            let items = (0..<count).map { _ in
                randomJSONValue(rng: &rng, depth: depth + 1, maxDepth: maxDepth)
            }
            return "[" + items.joined(separator: ",") + "]"
        default:
            return randomJSONObject(rng: &rng, depth: depth + 1, maxDepth: maxDepth)
        }
    }

    private static func randomJSONObject(
        rng: inout SeededPRNG,
        depth: Int,
        maxDepth: Int
    ) -> String {
        let count = rng.nextInt(in: 0...5)
        var pairs: [String] = []
        pairs.reserveCapacity(count)
        let keys = ["type", "id", "uuid", "parentUuid", "status", "name", "pane_id", "content", "payload", "ts", "v", "extra"]
        for _ in 0..<count {
            let key = rng.nextBool()
                ? (rng.pick(from: keys) ?? "k")
                : safeIdentifier(rng: &rng, lengthRange: 1...8)
            let val = randomJSONValue(rng: &rng, depth: depth + 1, maxDepth: maxDepth)
            pairs.append("\(escapedJSONString(key)):\(val)")
        }
        return "{" + pairs.joined(separator: ",") + "}"
    }

    package static func escapedJSONString(_ raw: String) -> String {
        var out = "\""
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0x22: out.append("\\\"")
            case 0x5C: out.append("\\\\")
            case 0x08: out.append("\\b")
            case 0x0C: out.append("\\f")
            case 0x0A: out.append("\\n")
            case 0x0D: out.append("\\r")
            case 0x09: out.append("\\t")
            case 0x00..<0x20:
                let hex = String(scalar.value, radix: 16, uppercase: false)
                out.append("\\u" + String(repeating: "0", count: max(0, 4 - hex.count)) + hex)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out.append("\"")
        return out
    }

    package static func ansiScreen(
        rng: inout SeededPRNG,
        rowCountRange: ClosedRange<Int> = 1...30
    ) -> String {
        let rowCount = rng.nextInt(in: rowCountRange)
        var lines: [String] = []
        lines.reserveCapacity(rowCount)
        let sgrSamples = [
            "\u{1B}[0m", "\u{1B}[1m", "\u{1B}[2m", "\u{1B}[3m", "\u{1B}[7m",
            "\u{1B}[22m", "\u{1B}[31m", "\u{1B}[38;5;244m", "\u{1B}[38;2;120;200;255m",
            "\u{1B}[38:2::255:128:0m", "\u{1B}[48;5;236m", "\u{1B}[58;2;1;2;3m",
            "\u{1B}[999;38;2;999;-5;0m", "\u{1B}]0;title\u{07}", "\u{1B}]10;rgb:ff/ff/ff\u{1B}\\",
            "\u{1B}[2K", "\u{1B}(B", "\u{1B}[", "\u{1B}",
        ]
        for rowIndex in 0..<rowCount {
            var line = ""
            let parts = rng.nextInt(in: 0...8)
            for _ in 0..<parts {
                if rng.nextBool(numerator: 2, denominator: 5) {
                    line.append(rng.pick(from: sgrSamples) ?? "\u{1B}[0m")
                } else if rng.nextBool(numerator: 1, denominator: 6) {
                    line.append(String(repeating: "─", count: rng.nextInt(in: 4...40)))
                } else if rng.nextBool(numerator: 1, denominator: 6) {
                    line.append("\(rng.nextInt(in: 1...5)). \(displayText(rng: &rng, tokenCountRange: 1...4))")
                } else {
                    line.append(utf8String(rng: &rng, tokenCountRange: 0...6).replacingOccurrences(of: "\n", with: ""))
                }
            }
            if rowIndex == rowCount - 1, rng.nextBool(numerator: 1, denominator: 3) {
                let footers = [
                    "Press enter to confirm or esc to cancel",
                    "enter submit · esc skip",
                    "ctrl+q approve · esc deny",
                    "Allow once  Always allow  Reject",
                    "❯ ",
                    "› ",
                ]
                line = rng.pick(from: footers) ?? line
            }
            lines.append(line)
        }
        let separator = rng.nextBool() ? "\r\n" : "\n"
        let trailing = rng.nextBool() ? separator : ""
        return lines.joined(separator: separator) + trailing
    }

    package static func tmuxControlStream(
        rng: inout SeededPRNG,
        lineCountRange: ClosedRange<Int> = 1...20
    ) -> Data {
        let count = rng.nextInt(in: lineCountRange)
        var out = Data()
        var blockCounter: UInt64 = 1
        for _ in 0..<count {
            switch rng.nextInt(in: 0...6) {
            case 0:
                let pane = "%\(rng.nextInt(in: 0...99))"
                let payload = tmuxOctalEncoded(rng.nextBytes(countRange: 0...32))
                out.append(Data("%output \(pane) ".utf8))
                out.append(payload)
                out.append(0x0A)
            case 1:
                let pane = "%\(rng.nextInt(in: 0...99))"
                let payload = tmuxOctalEncoded(rng.nextBytes(countRange: 0...32))
                out.append(Data("%extended-output \(pane) \(rng.nextInt(in: 0...50)) : ".utf8))
                out.append(payload)
                out.append(0x0A)
            case 2:
                let ts = 1_700_000_000 + rng.nextInt(in: 0...10_000)
                let num = blockCounter
                blockCounter += 1
                let flags = rng.nextBool() ? 1 : 0
                out.append(Data("%begin \(ts) \(num) \(flags)\n".utf8))
                let innerLines = rng.nextInt(in: 0...4)
                for _ in 0..<innerLines {
                    let body = rng.nextBool(numerator: 1, denominator: 4)
                        ? "%end \(ts) \(num + 1) \(flags)"
                        : displayText(rng: &rng, tokenCountRange: 0...6)
                    out.append(Data("\(body)\n".utf8))
                }
                let closer = rng.nextBool() ? "%end" : "%error"
                out.append(Data("\(closer) \(ts) \(num) \(flags)\n".utf8))
            case 3:
                let notifications = [
                    "%sessions-changed",
                    "%client-session-changed",
                    "%client-detached",
                    "%session-window-changed",
                    "%pause %1",
                    "%continue %1",
                    "%window-close @2",
                    "%unlinked-window-close @3",
                    "%layout-change @1 abc",
                    "%session-changed $4 main",
                    "%custom-notice foo bar",
                ]
                let note = rng.pick(from: notifications) ?? "%sessions-changed"
                out.append(Data("\(note)\n".utf8))
            case 4:
                out.append(Data("%exit \(safeIdentifier(rng: &rng, lengthRange: 0...12))\n".utf8))
            case 5:
                out.append(Data("plain shell line \(displayText(rng: &rng, tokenCountRange: 0...5))\n".utf8))
            default:
                var garbage = rng.nextBytes(countRange: 0...40)
                garbage = Data(garbage.filter { $0 != 0x0A })
                out.append(garbage)
                out.append(0x0A)
            }
        }
        return out
    }

    package static func tmuxOctalEncoded(_ data: Data) -> Data {
        var out = Data()
        out.reserveCapacity(data.count * 2)
        for byte in data {
            if byte < 0x20 || byte == 0x5C || byte >= 0x7F {
                let d2 = (byte >> 6) & 7
                let d1 = (byte >> 3) & 7
                let d0 = byte & 7
                out.append(0x5C)
                out.append(0x30 + d2)
                out.append(0x30 + d1)
                out.append(0x30 + d0)
            } else {
                out.append(byte)
            }
        }
        return out
    }

    package static func unifiedDiff(
        rng: inout SeededPRNG,
        fileCountRange: ClosedRange<Int> = 1...5
    ) -> Data {
        let fileCount = rng.nextInt(in: fileCountRange)
        var lines: [String] = []
        for _ in 0..<fileCount {
            let oldName = "dir/\(safeIdentifier(rng: &rng, lengthRange: 1...10)).swift"
            let newName = rng.nextBool(numerator: 3, denominator: 4)
                ? oldName
                : "dir/\(safeIdentifier(rng: &rng, lengthRange: 1...10)).swift"
            lines.append("diff --git a/\(oldName) b/\(newName)")
            if oldName != newName {
                lines.append("rename from \(oldName)")
                lines.append("rename to \(newName)")
            }
            if rng.nextBool(numerator: 1, denominator: 5) {
                lines.append("Binary files a/\(oldName) and b/\(newName) differ")
                continue
            }
            lines.append("--- a/\(oldName)")
            lines.append("+++ b/\(newName)")
            let hunkCount = rng.nextInt(in: 0...3)
            for _ in 0..<hunkCount {
                let oldStart = rng.nextInt(in: 0...200)
                let newStart = rng.nextInt(in: 0...200)
                let opCount = rng.nextInt(in: 1...8)
                var body: [String] = []
                var oldCount = 0
                var newCount = 0
                for _ in 0..<opCount {
                    let content = displayText(rng: &rng, tokenCountRange: 0...6)
                    switch rng.nextInt(in: 0...2) {
                    case 0:
                        body.append(" \(content)")
                        oldCount += 1
                        newCount += 1
                    case 1:
                        body.append("-\(content)")
                        oldCount += 1
                    default:
                        body.append("+\(content)")
                        newCount += 1
                    }
                }
                lines.append("@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@ func test()")
                lines.append(contentsOf: body)
                if rng.nextBool(numerator: 1, denominator: 4) {
                    lines.append("\\ No newline at end of file")
                }
            }
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    package static func gitStatusPorcelainV2Z(
        rng: inout SeededPRNG,
        entryCountRange: ClosedRange<Int> = 0...15
    ) -> Data {
        var out = Data()
        func appendRecord(_ text: String) {
            out.append(Data(text.utf8))
            out.append(0x00)
        }
        if rng.nextBool() {
            appendRecord("# branch.oid " + (rng.nextBool(numerator: 1, denominator: 5) ? "(initial)" : String(repeating: "a", count: 40)))
            appendRecord("# branch.head " + (rng.nextBool(numerator: 1, denominator: 4) ? "(detached)" : safeIdentifier(rng: &rng, lengthRange: 1...12)))
            if rng.nextBool() {
                appendRecord("# branch.upstream origin/\(safeIdentifier(rng: &rng, lengthRange: 1...8))")
                appendRecord("# branch.ab +\(rng.nextInt(in: 0...99)) -\(rng.nextInt(in: 0...99))")
            }
        }
        let statusChars = ["M", "A", "D", "."]
        let count = rng.nextInt(in: entryCountRange)
        for index in 0..<count {
            let path = "src/f\(index)_\(safeIdentifier(rng: &rng, lengthRange: 1...8)).swift"
            switch rng.nextInt(in: 0...3) {
            case 0:
                let x = rng.pick(from: statusChars) ?? "M"
                let y = rng.pick(from: statusChars) ?? "."
                appendRecord("1 \(x)\(y) N... 100644 100644 100644 deadbeef deadbeef \(path)")
            case 1:
                let orig = "old/f\(index)_\(safeIdentifier(rng: &rng, lengthRange: 1...6)).swift"
                let xy = rng.nextBool() ? "R." : ".R"
                appendRecord("2 \(xy) N... 100644 100644 100644 deadbeef deadbeef R100 \(path)")
                appendRecord(orig)
            case 2:
                appendRecord("u UU N... 100644 100644 100644 100644 deadbeef deadbeef deadbeef \(path)")
            default:
                appendRecord("? \(path)")
            }
        }
        return out
    }

    package static func gitNumstatZ(
        rng: inout SeededPRNG,
        entryCountRange: ClosedRange<Int> = 0...15
    ) -> Data {
        var out = Data()
        let count = rng.nextInt(in: entryCountRange)
        for index in 0..<count {
            let path = "src/f\(index)_\(safeIdentifier(rng: &rng, lengthRange: 1...8)).swift"
            let counts = rng.nextBool(numerator: 1, denominator: 5)
                ? "-\t-"
                : "\(rng.nextInt(in: 0...500))\t\(rng.nextInt(in: 0...500))"
            if rng.nextBool(numerator: 1, denominator: 4) {
                let orig = "old/f\(index).swift"
                out.append(Data("\(counts)\t".utf8))
                out.append(0x00)
                out.append(Data(orig.utf8))
                out.append(0x00)
                out.append(Data(path.utf8))
                out.append(0x00)
            } else {
                out.append(Data("\(counts)\t\(path)".utf8))
                out.append(0x00)
            }
        }
        return out
    }

    package static func base64URLString(rng: inout SeededPRNG, byteCount: Int) -> String {
        rng.nextBytes(count: byteCount)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

package enum FuzzShrinker {
    package static func shrinkBytes(
        _ input: Data,
        maxAttempts: Int = 256,
        fails: (Data) -> Bool
    ) -> Data {
        var best = input
        var attempts = 0
        if best.isEmpty { return best }
        if fails(Data()) { return Data() }
        var granularity = 2
        while best.count > 1 && attempts < maxAttempts {
            let chunkSize = max(1, best.count / granularity)
            var reduced = false
            var start = 0
            while start < best.count && attempts < maxAttempts {
                let end = min(best.count, start + chunkSize)
                var candidate = Data()
                candidate.reserveCapacity(best.count - (end - start))
                candidate.append(best.prefix(start))
                candidate.append(best.dropFirst(end))
                attempts += 1
                if candidate.count < best.count && fails(candidate) {
                    best = candidate
                    reduced = true
                    break
                }
                start = end
            }
            if reduced {
                granularity = max(2, granularity - 1)
            } else if granularity < best.count {
                granularity = min(best.count, granularity * 2)
            } else {
                break
            }
        }
        return best
    }

    package static func shrinkString(
        _ input: String,
        maxAttempts: Int = 256,
        fails: (String) -> Bool
    ) -> String {
        var best = Array(input)
        var attempts = 0
        if best.isEmpty { return input }
        if fails("") { return "" }
        var granularity = 2
        while best.count > 1 && attempts < maxAttempts {
            let chunkSize = max(1, best.count / granularity)
            var reduced = false
            var start = 0
            while start < best.count && attempts < maxAttempts {
                let end = min(best.count, start + chunkSize)
                var candidate = best
                candidate.removeSubrange(start..<end)
                let text = String(candidate)
                attempts += 1
                if candidate.count < best.count && fails(text) {
                    best = candidate
                    reduced = true
                    break
                }
                start = end
            }
            if reduced {
                granularity = max(2, granularity - 1)
            } else if granularity < best.count {
                granularity = min(best.count, granularity * 2)
            } else {
                break
            }
        }
        return String(best)
    }

    package static func shrinkArray<Element>(
        _ input: [Element],
        maxAttempts: Int = 256,
        fails: ([Element]) -> Bool
    ) -> [Element] {
        var best = input
        var attempts = 0
        if best.isEmpty { return best }
        if fails([]) { return [] }
        var granularity = 2
        while best.count > 1 && attempts < maxAttempts {
            let chunkSize = max(1, best.count / granularity)
            var reduced = false
            var start = 0
            while start < best.count && attempts < maxAttempts {
                let end = min(best.count, start + chunkSize)
                var candidate = best
                candidate.removeSubrange(start..<end)
                attempts += 1
                if candidate.count < best.count && fails(candidate) {
                    best = candidate
                    reduced = true
                    break
                }
                start = end
            }
            if reduced {
                granularity = max(2, granularity - 1)
            } else if granularity < best.count {
                granularity = min(best.count, granularity * 2)
            } else {
                break
            }
        }
        return best
    }
}

package struct FuzzFailure: Error, CustomStringConvertible, Sendable {
    package let label: String
    package let baseSeed: UInt64
    package let iteration: Int
    package let caseSeed: UInt64
    package let reason: String
    package let originalSummary: String
    package let shrunkSummary: String?

    package init(
        label: String,
        baseSeed: UInt64,
        iteration: Int,
        caseSeed: UInt64,
        reason: String,
        originalSummary: String,
        shrunkSummary: String? = nil
    ) {
        self.label = label
        self.baseSeed = baseSeed
        self.iteration = iteration
        self.caseSeed = caseSeed
        self.reason = reason
        self.originalSummary = originalSummary
        self.shrunkSummary = shrunkSummary
    }

    package var description: String {
        let baseHex = String(format: "0x%016llX", baseSeed)
        let caseHex = String(format: "0x%016llX", caseSeed)
        var lines = [
            "Fuzz property failed [\(label)]",
            "reproduce: baseSeed=\(baseHex) iteration=\(iteration) caseSeed=\(caseHex)",
            "reason: \(reason)",
            "original: \(originalSummary)",
        ]
        if let shrunkSummary {
            lines.append("shrunk: \(shrunkSummary)")
        }
        return lines.joined(separator: "\n")
    }
}

package struct FuzzInvariantViolation: Error, CustomStringConvertible, Sendable {
    package let message: String

    package init(_ message: String) {
        self.message = message
    }

    package var description: String { message }
}

package enum FuzzRunner {
    package static func check<Input>(
        label: String,
        baseSeed: UInt64,
        iterations: Int,
        generate: (inout SeededPRNG) -> Input,
        shrink: ((Input, (Input) -> Bool) -> Input)? = nil,
        describe: (Input) -> String = { String(describing: $0) },
        property: (Input) throws -> Void
    ) throws {
        var master = SeededPRNG(seed: baseSeed)
        for iteration in 0..<iterations {
            let caseSeed = master.next()
            var caseRNG = SeededPRNG(seed: caseSeed)
            let input = generate(&caseRNG)
            do {
                try property(input)
            } catch {
                let shrunkSummary: String?
                if let shrink {
                    let shrunk = shrink(input) { candidate in
                        do {
                            try property(candidate)
                            return false
                        } catch {
                            return true
                        }
                    }
                    shrunkSummary = describe(shrunk)
                } else {
                    shrunkSummary = nil
                }
                throw FuzzFailure(
                    label: label,
                    baseSeed: baseSeed,
                    iteration: iteration,
                    caseSeed: caseSeed,
                    reason: String(describing: error),
                    originalSummary: describe(input),
                    shrunkSummary: shrunkSummary
                )
            }
        }
    }

    package static func preview(_ data: Data, limit: Int = 64) -> String {
        let slice = data.prefix(limit)
        let hex = slice.map { String(format: "%02x", $0) }.joined()
        return "Data(count=\(data.count), hex=\(hex)\(data.count > limit ? "..." : ""))"
    }

    package static func preview(_ text: String, limit: Int = 120) -> String {
        let escaped = FuzzGenerators.escapedJSONString(String(text.prefix(limit)))
        return "String(utf8=\(text.utf8.count), preview=\(escaped)\(text.count > limit ? "..." : ""))"
    }
}
