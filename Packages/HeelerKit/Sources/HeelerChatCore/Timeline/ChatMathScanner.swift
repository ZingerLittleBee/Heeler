import Foundation

package struct ChatMathFormula: Sendable, Hashable {
    package enum Kind: Sendable, Hashable {
        case display
        case inline
        case unrendered
    }

    package let kind: Kind
    package let latex: String
    package let source: String
}

package enum ChatMathScanner {
    package struct Scan: Sendable, Equatable {
        package let text: String
        package let formulas: [ChatMathFormula]
    }

    package enum Piece: Sendable, Equatable {
        case text(String)
        case formula(Int)
    }

    package static let maximumFormulaBytes = 4_096
    package static let maximumNesting = 40
    static let maximumDestinationBytes = 2_048

    private static let opening: Unicode.Scalar = "\u{E002}"
    private static let closing: Unicode.Scalar = "\u{E003}"

    package static func placeholder(_ index: Int) -> String {
        "\(opening)\(index)\(closing)"
    }

    package static func scan(_ markdown: String) -> Scan {
        guard markdown.utf8.contains(where: { $0 == Byte.dollar || $0 == Byte.backslash }),
            !markdown.unicodeScalars.contains(where: { $0 == opening || $0 == closing })
        else { return Scan(text: markdown, formulas: []) }
        var scanner = MathSourceScanner(bytes: Array(markdown.utf8))
        scanner.run()
        guard !scanner.formulas.isEmpty else { return Scan(text: markdown, formulas: []) }
        return Scan(text: String(decoding: scanner.output, as: UTF8.self), formulas: scanner.formulas)
    }

    package static func pieces(of text: String) -> [Piece] {
        guard text.unicodeScalars.contains(opening) else { return [.text(text)] }
        var pieces: [Piece] = []
        var rest = text.unicodeScalars[...]
        var literal = String.UnicodeScalarView()
        while let start = rest.firstIndex(of: opening) {
            literal.append(contentsOf: rest[..<start])
            let digits = rest[rest.index(after: start)...].prefix { ("0"..."9").contains($0) }
            guard let index = Int(String(digits)), digits.endIndex < rest.endIndex, rest[digits.endIndex] == closing
            else {
                literal.append(rest[start])
                rest = rest[rest.index(after: start)...]
                continue
            }
            if !literal.isEmpty { pieces.append(.text(String(literal))) }
            literal = String.UnicodeScalarView()
            pieces.append(.formula(index))
            rest = rest[rest.index(after: digits.endIndex)...]
        }
        literal.append(contentsOf: rest)
        if !literal.isEmpty { pieces.append(.text(String(literal))) }
        return pieces
    }

    package static func restoring(_ text: String, formulas: [ChatMathFormula]) -> String {
        guard !formulas.isEmpty else { return text }
        return pieces(of: text).map { piece in
            switch piece {
            case .text(let text): text
            case .formula(let index): formulas.indices.contains(index) ? formulas[index].source : placeholder(index)
            }
        }.joined()
    }
}

private enum Byte {
    static let newline = UInt8(ascii: "\n")
    static let space = UInt8(ascii: " ")
    static let tab = UInt8(ascii: "\t")
    static let dollar = UInt8(ascii: "$")
    static let backslash = UInt8(ascii: "\\")
    static let backtick = UInt8(ascii: "`")
    static let tilde = UInt8(ascii: "~")
    static let quote = UInt8(ascii: ">")
    static let pipe = UInt8(ascii: "|")

    static func isDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    static func isLetter(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte | 0x20)
    }

    static func isSpace(_ byte: UInt8) -> Bool {
        byte == space || byte == tab || byte == newline
    }
}

private struct MathSourceScanner {
    private struct Prefix {
        var content: Int
        var quotes = 0
        var hasMarker = false
        var indent = 0
    }

    private struct Fence {
        let mark: UInt8
        let count: Int
        let quotes: Int
    }

    private struct Delimiter {
        let open: [UInt8]
        let close: [UInt8]

        static let dollar = Delimiter(open: Array("$".utf8), close: Array("$".utf8))
        static let dollars = Delimiter(open: Array("$$".utf8), close: Array("$$".utf8))
        static let parentheses = Delimiter(open: Array("\\(".utf8), close: Array("\\)".utf8))
        static let brackets = Delimiter(open: Array("\\[".utf8), close: Array("\\]".utf8))

        var isBackslashed: Bool { open[0] == Byte.backslash }
        var isDisplay: Bool { self.open == Self.dollars.open || self.open == Self.brackets.open }
    }

    let bytes: [UInt8]
    private(set) var output: [UInt8] = []
    private(set) var formulas: [ChatMathFormula] = []

    init(bytes: [UInt8]) {
        self.bytes = bytes
        output.reserveCapacity(bytes.count)
    }

    mutating func run() {
        var paragraph: Range<Int>?
        var firstListLine: Int?
        var fence: Fence?
        var isInList = false
        var followsBlank = true
        var followsIndentedCode = false
        var start = 0

        func copy(_ line: Range<Int>, into scanner: inout MathSourceScanner) {
            if let pending = paragraph { scanner.scanParagraph(pending, firstListLine: firstListLine) }
            paragraph = nil
            firstListLine = nil
            scanner.output.append(contentsOf: scanner.bytes[line])
        }

        while start < bytes.count {
            let end = bytes[start...].firstIndex(of: Byte.newline) ?? bytes.count
            let next = min(end + 1, bytes.count)
            let line = start..<next
            defer { start = next }

            if let open = fence {
                let bare = prefix(of: start..<end, readsMarkers: false)
                if bare.quotes >= open.quotes {
                    if closes(open, at: bare.content, end: end) { fence = nil }
                    output.append(contentsOf: bytes[line])
                    followsBlank = false
                    continue
                }
                fence = nil
            }

            let prefix = prefix(of: start..<end, readsMarkers: true)
            if prefix.content == end {
                copy(line, into: &self)
                followsBlank = true
                if prefix.hasMarker { isInList = true }
                continue
            }
            if prefix.hasMarker {
                isInList = true
            } else if followsBlank, prefix.indent < 2 {
                isInList = false
            }
            if !isInList, prefix.indent >= 4, followsBlank || followsIndentedCode {
                copy(line, into: &self)
                followsBlank = false
                followsIndentedCode = true
                continue
            }
            followsBlank = false
            followsIndentedCode = false
            if let opened = openingFence(at: prefix.content, end: end, quotes: prefix.quotes) {
                copy(line, into: &self)
                fence = opened
                continue
            }
            if prefix.hasMarker, firstListLine == nil { firstListLine = start }
            paragraph = (paragraph?.lowerBound ?? start)..<next
        }
        if let paragraph { scanParagraph(paragraph, firstListLine: firstListLine) }
    }

    private func prefix(of line: Range<Int>, readsMarkers: Bool) -> Prefix {
        var result = Prefix(content: line.lowerBound)
        var index = line.lowerBound
        while true {
            var indent = 0
            while index < line.upperBound, bytes[index] == Byte.space || bytes[index] == Byte.tab {
                indent += bytes[index] == Byte.tab ? 4 : 1
                index += 1
            }
            result.content = index
            result.indent = indent
            guard index < line.upperBound else { return result }
            if bytes[index] == Byte.quote, indent < 4 || result.hasMarker {
                result.quotes += 1
                index += 1
                if index < line.upperBound, bytes[index] == Byte.space { index += 1 }
                continue
            }
            guard readsMarkers, indent < 4 || result.hasMarker || result.quotes == 0,
                let length = markerLength(at: index, end: line.upperBound)
            else { return result }
            result.hasMarker = true
            index += length
        }
    }

    private func markerLength(at index: Int, end: Int) -> Int? {
        var cursor = index
        if "-*+".utf8.contains(bytes[cursor]) {
            cursor += 1
        } else {
            while cursor < end, cursor - index < 9, Byte.isDigit(bytes[cursor]) { cursor += 1 }
            guard cursor > index, cursor < end, ".)".utf8.contains(bytes[cursor]) else { return nil }
            cursor += 1
        }
        guard cursor == end || bytes[cursor] == Byte.space || bytes[cursor] == Byte.tab else { return nil }
        return cursor - index
    }

    private func openingFence(at index: Int, end: Int, quotes: Int) -> Fence? {
        let mark = bytes[index]
        guard mark == Byte.backtick || mark == Byte.tilde else { return nil }
        let count = runLength(of: mark, at: index, end: end)
        guard count >= 3, mark == Byte.tilde || !bytes[(index + count)..<end].contains(Byte.backtick) else { return nil }
        return Fence(mark: mark, count: count, quotes: quotes)
    }

    private func closes(_ fence: Fence, at index: Int, end: Int) -> Bool {
        let count = runLength(of: fence.mark, at: index, end: end)
        return count >= fence.count && bytes[(index + count)..<end].allSatisfy(Byte.isSpace)
    }

    private func runLength(of byte: UInt8, at index: Int, end: Int) -> Int {
        bytes[index..<end].prefix { $0 == byte }.count
    }

    private mutating func scanParagraph(_ range: Range<Int>, firstListLine: Int?) {
        let isTable = hasDelimiterRow(range)
        let isLast = bytes[range.upperBound...].allSatisfy(Byte.isSpace)
        var backtickRuns: [Int: [Int]]?
        var exhausted: Set<[UInt8]> = []
        var index = range.lowerBound
        while index < range.upperBound {
            let byte = bytes[index]
            var length = 1
            switch byte {
            case Byte.backtick:
                length = runLength(of: byte, at: index, end: range.upperBound)
                let runs = backtickRuns ?? self.backtickRuns(in: range)
                backtickRuns = runs
                if let close = firstRun(in: runs[length] ?? [], from: index + length) {
                    length = close + length - index
                }
            case Byte.backslash, Byte.dollar:
                if let delimiter = delimiter(at: index, end: range.upperBound), !exhausted.contains(delimiter.open) {
                    let close = closingIndex(of: delimiter, from: index + delimiter.open.count, end: range.upperBound)
                    if let close {
                        if let (formula, end) = formula(
                            delimiter, open: index, close: close, in: range, isTable: isTable,
                            inListItem: firstListLine.map { $0 <= index } ?? false)
                        {
                            append(formula)
                            index = end
                            continue
                        }
                    } else {
                        exhausted.insert(delimiter.open)
                        if isLast, !isTable, let end = unfinishedEnd(delimiter, open: index, in: range) {
                            append(
                                ChatMathFormula(
                                    kind: .unrendered, latex: "", source: text(index..<end, quotes: quotes(at: index))))
                            index = end
                            continue
                        }
                    }
                }
                if byte == Byte.backslash {
                    length = min(2, range.upperBound - index)
                } else {
                    length = runLength(of: byte, at: index, end: range.upperBound)
                }
            case UInt8(ascii: "]"):
                length = linkDestinationLength(at: index, end: range.upperBound)
            case UInt8(ascii: "h"):
                length = addressLength(at: index, end: range.upperBound)
            default:
                break
            }
            output.append(contentsOf: bytes[index..<(index + length)])
            index += length
        }
    }

    private mutating func append(_ formula: ChatMathFormula) {
        output.append(contentsOf: ChatMathScanner.placeholder(formulas.count).utf8)
        formulas.append(formula)
    }

    private func delimiter(at index: Int, end: Int) -> Delimiter? {
        let next = index + 1 < end ? bytes[index + 1] : nil
        if bytes[index] == Byte.backslash {
            switch next {
            case UInt8(ascii: "("): return .parentheses
            case UInt8(ascii: "["): return .brackets
            default: return nil
            }
        }
        switch runLength(of: Byte.dollar, at: index, end: end) {
        case 1: return .dollar
        case 2: return .dollars
        default: return nil
        }
    }

    private func closingIndex(of delimiter: Delimiter, from start: Int, end: Int) -> Int? {
        var index = start
        let staysOnLine = delimiter.open == Delimiter.dollar.open
        while index < end {
            if staysOnLine, bytes[index] == Byte.newline { return end }
            if bytes[index...].prefix(delimiter.close.count).elementsEqual(delimiter.close) { return index }
            index += bytes[index] == Byte.backslash ? 2 : 1
        }
        return nil
    }

    private func formula(
        _ delimiter: Delimiter, open: Int, close: Int, in range: Range<Int>, isTable: Bool, inListItem: Bool
    ) -> (ChatMathFormula, Int)? {
        let body = (open + delimiter.open.count)..<max(close, open + delimiter.open.count)
        guard close < range.upperBound, !body.isEmpty else { return nil }
        let content = bytes[body]
        guard !content.allSatisfy(Byte.isSpace), !content.contains(Byte.backtick) else { return nil }
        let spansLines = content.contains(Byte.newline)
        var end = close + delimiter.close.count
        if isTable, spansLines || hasUnescapedPipe(body) { return nil }

        var trailing: UInt8?
        var standsAlone = false
        if delimiter.isDisplay, !isTable {
            let punctuated = end < range.upperBound && ".,;".utf8.contains(bytes[end])
            let lineEnd = bytes[end..<range.upperBound].firstIndex(of: Byte.newline) ?? range.upperBound
            let after = bytes[(punctuated ? end + 1 : end)..<lineEnd]
            let opensLine = startsLine(open)
            let breaksOut = content.first == Byte.newline && startsLine(close)
            standsAlone = (opensLine || breaksOut) && after.allSatisfy(Byte.isSpace)
            if standsAlone, punctuated {
                trailing = bytes[end]
                end += 1
            }
        }
        if spansLines {
            let openLine = line(containing: open)
            let ownLinesDisplay = standsAlone
                && bytes[body.lowerBound..<min(openLine.upperBound, body.upperBound)].allSatisfy(Byte.isSpace)
                && prefix(of: line(containing: close), readsMarkers: false).content == close
            if inListItem || (standsAlone && !ownLinesDisplay) {
                let minimumIndent: Int?
                if ownLinesDisplay {
                    let bareOpen = prefix(of: openLine, readsMarkers: false)
                    minimumIndent = bareOpen.indent + (open - bareOpen.content)
                } else {
                    minimumIndent = nil
                }
                if spansListItem(body, minimumOperatorIndent: minimumIndent) {
                    return nil
                }
            }
        }
        guard standsAlone || readsAsInline(delimiter, open: open, body: body, end: end) else { return nil }
        if delimiter.isBackslashed, readsAsProse(content) { return nil }

        let depth = quotes(at: open)
        var latex = text(body, quotes: depth).trimmingCharacters(in: .whitespacesAndNewlines)
        if isTable { latex = latex.replacingOccurrences(of: "\\|", with: "|") }
        if let trailing { latex.unicodeScalars.append(Unicode.Scalar(trailing)) }
        let source = text(open..<end, quotes: depth)
        guard isDrawable(latex) else {
            return (ChatMathFormula(kind: .unrendered, latex: "", source: source), end)
        }
        return (ChatMathFormula(kind: standsAlone ? .display : .inline, latex: latex, source: source), end)
    }

    private func readsAsInline(_ delimiter: Delimiter, open: Int, body: Range<Int>, end: Int) -> Bool {
        let content = bytes[body]
        if delimiter.isBackslashed {
            guard delimiter.isDisplay else { return true }
            guard hasMathMark(content) else { return false }
            return hasBackslashCommand(content)
                || !content.split { !Byte.isLetter($0) }.contains { $0.count >= 3 }
        }
        guard let first = content.first, let last = content.last, !Byte.isSpace(first), !Byte.isSpace(last),
            !content.contains(UInt8(ascii: "\"")), hasBalancedBrackets(content)
        else { return false }
        let previous = content.dropLast().last
        if last == UInt8(ascii: "/")
            || ("-+*".utf8.contains(last) && previous != UInt8(ascii: "^") && previous != UInt8(ascii: "_"))
        {
            return false
        }
        if open > 0 {
            let before = bytes[open - 1]
            if Byte.isDigit(before) || Byte.isLetter(before) || "=$@#%_\\".utf8.contains(before) { return false }
        }
        if end < bytes.count {
            let after = bytes[end]
            if Byte.isDigit(after) || Byte.isLetter(after) || "$_({".utf8.contains(after) { return false }
        }
        if hasCJKOrFullwidth(content),
            !hasMathMark(content) || (Byte.isDigit(first) && !content.contains(Byte.backslash))
        {
            return false
        }
        guard content.contains(where: Byte.isSpace) else { return true }
        if hasMathMark(content) { return true }
        let spaced = [" - ", " * "].contains { content.contains(Array($0.utf8)) }
        return spaced || (!Byte.isDigit(first) && content.contains { "-*/(),|".utf8.contains($0) })
    }

    private func hasBalancedBrackets(_ content: ArraySlice<UInt8>) -> Bool {
        var depth = 0
        for byte in content {
            if byte == UInt8(ascii: "(") || byte == UInt8(ascii: "[") {
                depth += 1
            } else if byte == UInt8(ascii: ")") || byte == UInt8(ascii: "]") {
                depth -= 1
                if depth < 0 { return false }
            }
        }
        return depth == 0
    }

    private func readsAsProse(_ content: ArraySlice<UInt8>) -> Bool {
        guard !hasMathMark(content) else { return false }
        return content.split { !Byte.isLetter($0) }.contains { $0.count >= 4 }
    }

    private func hasCJKOrFullwidth(_ content: ArraySlice<UInt8>) -> Bool {
        content.contains { (0xE3...0xED).contains($0) || $0 == 0xEF }
    }

    private func hasMathMark(_ content: ArraySlice<UInt8>) -> Bool {
        content.contains { "\\^_=+<>{}".utf8.contains($0) }
    }

    private func isDrawable(_ latex: String) -> Bool {
        let content = Array(latex.utf8)
        guard content.count <= ChatMathScanner.maximumFormulaBytes else { return false }
        var depth = 0
        var chain = 0
        var index = 0
        while index < content.count {
            let byte = content[index]
            index += 1
            switch byte {
            case Byte.backslash:
                let name = content[index...].prefix(while: Byte.isLetter)
                index += max(name.count, 1)
                chain += 1
                switch String(decoding: name, as: UTF8.self) {
                case "left", "begin": depth += 1
                case "right", "end": depth = max(depth - 1, 0)
                case "color", "textcolor", "colorbox":
                    index = skippingHexColor(in: content, from: index)
                default: break
                }
            case UInt8(ascii: "%"), UInt8(ascii: "#"):
                return false
            case UInt8(ascii: "{"):
                depth += 1
            case UInt8(ascii: "}"):
                depth = max(depth - 1, 0)
                chain = 0
            case UInt8(ascii: "^"), UInt8(ascii: "_"):
                chain += 1
            default:
                if !Byte.isSpace(byte) { chain = 0 }
            }
            if depth + chain > ChatMathScanner.maximumNesting { return false }
        }
        return true
    }

    private func skippingHexColor(in content: [UInt8], from start: Int) -> Int {
        var cursor = start
        while cursor < content.count, content[cursor] == Byte.space || content[cursor] == Byte.tab { cursor += 1 }
        guard cursor < content.count, content[cursor] == UInt8(ascii: "{") else { return start }
        cursor += 1
        while cursor < content.count, content[cursor] == Byte.space || content[cursor] == Byte.tab { cursor += 1 }
        guard cursor < content.count, content[cursor] == UInt8(ascii: "#") else { return start }
        cursor += 1
        let digitsStart = cursor
        while cursor < content.count, isHexDigit(content[cursor]) { cursor += 1 }
        guard cursor > digitsStart else { return start }
        while cursor < content.count, content[cursor] == Byte.space || content[cursor] == Byte.tab { cursor += 1 }
        guard cursor < content.count, content[cursor] == UInt8(ascii: "}") else { return start }
        return cursor + 1
    }

    private func isHexDigit(_ byte: UInt8) -> Bool {
        Byte.isDigit(byte) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte | 0x20)
    }

    private func unfinishedEnd(_ delimiter: Delimiter, open: Int, in range: Range<Int>) -> Int? {
        guard delimiter.open != Delimiter.dollar.open else { return nil }
        let openLine = line(containing: open)
        let openPrefix = prefix(of: openLine, readsMarkers: true)
        let afterOpen = open + delimiter.open.count
        let aloneOnLine = openPrefix.content == open && bytes[afterOpen..<openLine.upperBound].allSatisfy(Byte.isSpace)
        let bareOpen = prefix(of: openLine, readsMarkers: false)
        let minimumIndent: Int? = aloneOnLine && !openPrefix.hasMarker ? bareOpen.indent : nil
        let limit = nextListItemStart(after: openLine.upperBound, in: range, minimumOperatorIndent: minimumIndent)
        let body = bytes[afterOpen..<limit]
        guard !body.contains(Byte.backtick) else { return nil }
        guard aloneOnLine || hasBackslashCommand(body) else { return nil }
        let trailing = body.reversed().prefix(while: Byte.isSpace).count
        return limit - trailing
    }

    private func hasBackslashCommand(_ content: ArraySlice<UInt8>) -> Bool {
        var index = content.startIndex
        while index < content.endIndex {
            if content[index] == Byte.backslash {
                let next = content.index(after: index)
                if next < content.endIndex {
                    if Byte.isLetter(content[next]) { return true }
                    index = content.index(after: next)
                    continue
                }
            }
            index = content.index(after: index)
        }
        return false
    }

    private func spansListItem(_ body: Range<Int>, minimumOperatorIndent: Int?) -> Bool {
        var cursor = body.lowerBound
        while let newline = bytes[cursor..<body.upperBound].firstIndex(of: Byte.newline) {
            let lineStart = newline + 1
            let lineEnd = bytes[lineStart..<body.upperBound].firstIndex(of: Byte.newline) ?? body.upperBound
            if prefix(of: lineStart..<lineEnd, readsMarkers: true).hasMarker {
                if let minimumOperatorIndent, isLeadingOperator(lineStart..<lineEnd, minimumIndent: minimumOperatorIndent) {
                    cursor = lineEnd
                    continue
                }
                return true
            }
            cursor = lineEnd
        }
        return false
    }

    private func nextListItemStart(after openLineEnd: Int, in range: Range<Int>, minimumOperatorIndent: Int?) -> Int {
        var cursor = openLineEnd
        while cursor < range.upperBound {
            let lineStart = bytes[cursor] == Byte.newline ? cursor + 1 : cursor
            guard lineStart < range.upperBound else { break }
            let lineEnd = bytes[lineStart..<range.upperBound].firstIndex(of: Byte.newline) ?? range.upperBound
            if prefix(of: lineStart..<lineEnd, readsMarkers: true).hasMarker {
                if let minimumOperatorIndent, isLeadingOperator(lineStart..<lineEnd, minimumIndent: minimumOperatorIndent) {
                    cursor = lineEnd
                    continue
                }
                return lineStart
            }
            cursor = lineEnd
        }
        return range.upperBound
    }

    private func isLeadingOperator(_ line: Range<Int>, minimumIndent: Int) -> Bool {
        let bare = prefix(of: line, readsMarkers: false)
        guard bare.indent >= minimumIndent, bare.content < line.upperBound else { return false }
        let mark = bytes[bare.content]
        guard mark == UInt8(ascii: "-") || mark == UInt8(ascii: "+") else { return false }
        let after = bare.content + 1
        return after < line.upperBound && (bytes[after] == Byte.space || bytes[after] == Byte.tab)
    }

    private func startsLine(_ index: Int) -> Bool {
        prefix(of: line(containing: index), readsMarkers: true).content == index
    }

    private func quotes(at index: Int) -> Int {
        prefix(of: line(containing: index), readsMarkers: true).quotes
    }

    private func line(containing index: Int) -> Range<Int> {
        let start = bytes[..<index].lastIndex(of: Byte.newline).map { $0 + 1 } ?? 0
        return start..<(bytes[index...].firstIndex(of: Byte.newline) ?? bytes.count)
    }

    private func text(_ range: Range<Int>, quotes: Int) -> String {
        guard quotes > 0 else { return String(decoding: bytes[range], as: UTF8.self) }
        var result: [UInt8] = []
        var index = range.lowerBound
        while index < range.upperBound {
            let end = bytes[index..<range.upperBound].firstIndex(of: Byte.newline).map { $0 + 1 } ?? range.upperBound
            if index > range.lowerBound {
                for _ in 0..<quotes {
                    let marked = index + bytes[index..<end].prefix { $0 == Byte.space || $0 == Byte.tab }.count
                    guard marked < end, bytes[marked] == Byte.quote else { break }
                    index = marked + 1
                    if index < end, bytes[index] == Byte.space { index += 1 }
                }
            }
            result.append(contentsOf: bytes[index..<end])
            index = end
        }
        return String(decoding: result, as: UTF8.self)
    }

    private func hasDelimiterRow(_ range: Range<Int>) -> Bool {
        guard bytes[range].contains(Byte.pipe) else { return false }
        return bytes[range].split(separator: Byte.newline).contains { line in
            line.contains(Byte.pipe) && line.contains(UInt8(ascii: "-"))
                && line.allSatisfy { "|-:> \t".utf8.contains($0) }
        }
    }

    private func hasUnescapedPipe(_ range: Range<Int>) -> Bool {
        range.contains { bytes[$0] == Byte.pipe && bytes[$0 - 1] != Byte.backslash }
    }

    private func backtickRuns(in range: Range<Int>) -> [Int: [Int]] {
        var runs: [Int: [Int]] = [:]
        var index = range.lowerBound
        while index < range.upperBound {
            guard bytes[index] == Byte.backtick else {
                index += 1
                continue
            }
            let length = runLength(of: Byte.backtick, at: index, end: range.upperBound)
            runs[length, default: []].append(index)
            index += length
        }
        return runs
    }

    private func firstRun(in starts: [Int], from index: Int) -> Int? {
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] < index { low = middle + 1 } else { high = middle }
        }
        return low < starts.count ? starts[low] : nil
    }

    private func linkDestinationLength(at index: Int, end: Int) -> Int {
        guard index + 1 < end, bytes[index + 1] == UInt8(ascii: "(") else { return 1 }
        var depth = 0
        var cursor = index + 1
        let limit = min(end, index + ChatMathScanner.maximumDestinationBytes)
        while cursor < limit, bytes[cursor] != Byte.newline {
            if bytes[cursor] == UInt8(ascii: "(") { depth += 1 }
            if bytes[cursor] == UInt8(ascii: ")") {
                depth -= 1
                if depth == 0 { return cursor + 1 - index }
            }
            cursor += 1
        }
        return 1
    }

    private func addressLength(at index: Int, end: Int) -> Int {
        let rest = bytes[index..<end]
        guard rest.starts(with: "http://".utf8) || rest.starts(with: "https://".utf8) else { return 1 }
        return rest.prefix { !Byte.isSpace($0) && !"<>)".utf8.contains($0) }.count
    }
}

package struct ChatMathMark: Sendable, Hashable {
    package let index: Int
    package let formula: ChatMathFormula
}

package enum ChatMathAttribute: AttributedStringKey {
    package typealias Value = ChatMathMark
    package static let name = "HeelerChatMath"
}
