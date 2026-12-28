import Foundation

package enum GrokStoreProbe {
    package static func script(
        _ query: GrokStoreQuery, nonce: String, reader: OpenCodeProbe.Reader = .automatic
    ) -> Data {
        OpenCodeProbe.script(
            statements: statements(query), database: query.database, readsClosedStore: true, listsOtherStores: false,
            nonce: nonce, reader: reader)
    }

    package static func windowsRequest(_ query: GrokStoreQuery, nonce: String) -> Data {
        OpenCodeProbe.windowsRequest(
            statements: statements(query), database: query.database, readsClosedStore: true, listsOtherStores: false,
            nonce: nonce)
    }

    package static func parseWindows(
        _ answer: Data, exitStatus: Int32, nonce: String, query: GrokStoreQuery
    ) throws -> GrokStoreQueryResponse {
        try parse(
            stdout: answer, stderr: OpenCodeProbe.windowsFailure(in: answer, nonce: nonce), exitStatus: exitStatus,
            nonce: nonce, query: query)
    }

    package static func parse(
        stdout: Data, stderr: Data, exitStatus: Int32, nonce: String, query: GrokStoreQuery
    ) throws -> GrokStoreQueryResponse {
        guard let body = OpenCodeProbe.body(of: stdout, nonce: nonce) else {
            throw TransportError.malformedResponse(
                String(localized: "Grok Build's store query stopped before its end (exit status \(exitStatus))"))
        }
        var output = Output()
        for line in body.split(separator: 0x0A) {
            output.read(line)
        }
        switch output.problem {
        case "noreader"?:
            return .unavailable(.noReader)
        case "closed"?:
            return .unavailable(.storeClosed)
        case let problem? where problem.hasPrefix("nodb "):
            return .sessionMissing
        default:
            break
        }
        if let version = output.version, OpenCodeProbe.isBelowFloor(version) {
            return .unavailable(.readerTooOld(version))
        }
        if let exitLine = output.exitLine, exitLine != 0 {
            return .unavailable(
                try OpenCodeProbe.readerFailure(
                    .grok, stderr: stderr, status: exitLine, version: output.version, walPresent: output.walPresent))
        }
        if output.exitLine == nil {
            guard body.count >= OpenCodeProbe.outputCap else {
                throw TransportError.malformedResponse(
                    String(localized: "Grok Build's store query printed no exit status (exit status \(exitStatus))"))
            }
            output.records.overflow = true
        }
        guard !output.records.root.isEmpty else { return .sessionMissing }
        if case .poll(let cursor) = query.kind, cursor.root == output.records.root { return .unchanged }
        output.records.turns.sort { $0.index < $1.index }
        output.records.items.sort { $0.position < $1.position }
        return .records(output.records)
    }

    private struct Output {
        var version: String?
        var problem: String?
        var exitLine: Int32?
        var walPresent: Bool?
        var records = GrokStoreRecords(root: "")

        mutating func read(_ line: Data) {
            guard let tag = line.first, line.count == 1 || line[line.startIndex + 1] == 0x20 else {
                records.ignoredLines += 1
                return
            }
            let fields = line.dropFirst(2).split(separator: 0x20, omittingEmptySubsequences: false)
            if !read(Character(UnicodeScalar(tag)), fields) { records.ignoredLines += 1 }
        }

        private mutating func read(_ tag: Character, _ fields: [Data]) -> Bool {
            func text(_ index: Int) -> String {
                fields.indices.contains(index) ? String(decoding: fields[index], as: UTF8.self) : ""
            }
            switch tag {
            case "V": version = text(0)
            case "P": problem = fields.map { String(decoding: $0, as: UTF8.self) }.joined(separator: " ")
            case "Z": exitLine = Int32(text(0))
            case "W": walPresent = text(0) == "1"
            case "E": records.root = text(0)
            case "X": records.overflow = true
            case "N":
                guard let first = Int(text(0)), let end = Int(text(1)), first <= end else { return false }
                records.turnRange = first..<end
            case "U":
                guard fields.count == 5, let index = Int(text(0)), let count = Int(text(3)),
                    let header = Self.bytes(fields[4])
                else { return false }
                let kind: GrokStoreRecords.Turn.Kind =
                    switch text(1) {
                    case "0A": .agent
                    case "12": .shell
                    default: .other
                    }
                records.turns.append(
                    GrokStoreRecords.Turn(
                        index: index, kind: kind, opensWithPrompt: text(2) == "0A", itemCount: count, header: header))
            case "H":
                guard let turn = Int(text(0)), let item = Int(text(1)) else { return false }
                records.held[GrokStorePosition(turn: turn, item: item)] = text(2)
            case "B":
                guard fields.count == 6, let turn = Int(text(0)), let item = Int(text(1)), let size = Int(text(3)),
                    let head = Self.bytes(fields[4]), let tail = Self.bytes(fields[5])
                else { return false }
                records.items.append(
                    GrokStoreRecords.Item(
                        position: GrokStorePosition(turn: turn, item: item), hash: text(2), size: size, head: head,
                        tail: tail))
            case "G":
                guard fields.count == 2, let value = Self.bytes(fields[1]) else { return false }
                switch text(0) {
                case "4": records.pendingCalls.append(value)
                case "9": records.workspace = String(decoding: value, as: UTF8.self)
                case "1000": records.shellEnds.append(value)
                default: return false
                }
            default: return false
            }
            return true
        }

        private static func bytes(_ hex: Data) -> Data? {
            guard hex.count.isMultiple(of: 2) else { return nil }
            var bytes = [UInt8]()
            bytes.reserveCapacity(hex.count / 2)
            var high: UInt8?
            for digit in [UInt8](hex) {
                let value: UInt8
                switch digit {
                case 0x30...0x39: value = digit - 0x30
                case 0x41...0x46: value = digit - 0x37
                case 0x61...0x66: value = digit - 0x57
                default: return nil
                }
                if let first = high {
                    bytes.append(first << 4 | value)
                    high = nil
                } else {
                    high = value
                }
            }
            return Data(bytes)
        }
    }
}
