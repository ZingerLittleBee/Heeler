import Foundation
import HeelerCore

struct AgySwarmOpening: Equatable, Sendable {
    enum Tag: Equatable, Sendable {
        case done
        case stall
    }

    var names: [String] = []
    var addressesAll = false
    var hasUnknownName = false
    var tag: Tag?
    var body: String
    var report: String?

    init(_ text: String, names index: AgySwarmNames, in post: Int) {
        let end = text.endIndex
        var cursor = Self.skippingSpace(in: text, from: text.startIndex)
        while cursor < end, text[cursor] == "@" {
            let start = text.index(after: cursor)
            var stop = start
            while stop < end, AgySwarmNames.isNameCharacter(text[stop]) { stop = text.index(after: stop) }
            guard stop > start, !Self.continuesWord(in: text, at: stop) else { break }
            let token = text[start..<stop].lowercased()
            if token == "all" {
                addressesAll = true
            } else {
                let found = index.resolved(token, in: post)
                guard !found.isEmpty else {
                    hasUnknownName = true
                    break
                }
                for name in found where !names.contains(name) { names.append(name) }
            }
            cursor = Self.skippingSeparators(in: text, from: stop)
        }
        var tagAt = cursor
        while tagAt < end, text[tagAt] == "@" {
            tagAt = text[tagAt...].firstIndex(where: \.isWhitespace) ?? end
            tagAt = Self.skippingSpace(in: text, from: tagAt)
        }
        if let found = Self.tag(in: text, at: tagAt) {
            tag = found.tag
            body = found.opener + String(text[found.end...])
        } else {
            body = String(text[cursor...])
        }
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    mutating func findReport(names index: AgySwarmNames, in post: Int) {
        guard tag == nil else { return }
        var cursor = body.startIndex
        while let lineEnd = body[cursor...].firstIndex(where: \.isNewline) {
            cursor = body.index(after: lineEnd)
            guard body[cursor...].first == "@" else { continue }
            let part = AgySwarmOpening(String(body[cursor...]), names: index, in: post)
            guard let found = part.tag, part.names.contains(where: index.isAgent), !part.body.isEmpty else { continue }
            tag = found
            report = part.body
            body = body[..<lineEnd].trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + part.body
            for name in part.names where !names.contains(name) { names.append(name) }
            return
        }
    }

    private static func skippingSpace(in text: String, from index: String.Index) -> String.Index {
        text[index...].firstIndex { !$0.isWhitespace } ?? text.endIndex
    }

    private static func continuesWord(in text: String, at index: String.Index) -> Bool {
        guard index < text.endIndex else { return false }
        switch text[index] {
        case "/", "\\", "'", "\u{2019}":
            return true
        case ".":
            let next = text.index(after: index)
            return next < text.endIndex && AgySwarmNames.isNameCharacter(text[next])
        default:
            return false
        }
    }

    private static func skippingSeparators(in text: String, from index: String.Index) -> String.Index {
        var cursor = index
        var crossedLine = false
        while cursor < text.endIndex {
            let character = text[cursor]
            let next = text.index(after: cursor)
            if character.isWhitespace {
                crossedLine = crossedLine || character.isNewline
                cursor = next
            } else if ",:;，：；、".contains(character) {
                cursor = next
            } else if "-–—".contains(character), !crossedLine, next == text.endIndex || text[next].isWhitespace {
                cursor = next
            } else if let mention = nextMention(in: text, afterConnectorAt: cursor) {
                cursor = mention
            } else {
                break
            }
        }
        return cursor
    }

    private static func nextMention(in text: String, afterConnectorAt index: String.Index) -> String.Index? {
        for connector in ["and ", "& ", "&", "和", "与", "跟", "及"] where text[index...].hasPrefix(connector) {
            let after = text.index(index, offsetBy: connector.count)
            let next = skippingSpace(in: text, from: after)
            if next < text.endIndex, text[next] == "@" { return next }
        }
        return nil
    }

    private static func tag(
        in text: String, at index: String.Index
    ) -> (tag: Tag, opener: String, end: String.Index)? {
        let opener = String(text[index...].prefix { "*_`".contains($0) })
        guard opener.count <= 3 else { return nil }
        let rest = text[index...].dropFirst(opener.count)
        for (word, tag) in [("[done]", Tag.done), ("[stall]", Tag.stall)] {
            let head = rest.prefix(word.count)
            guard head.caseInsensitiveCompare(word) == .orderedSame else { continue }
            var end = head.endIndex
            var kept = opener
            if !opener.isEmpty, text[end...].hasPrefix(opener) {
                end = text.index(end, offsetBy: opener.count)
                kept = ""
            }
            return (tag, kept, skippingSeparators(in: text, from: end))
        }
        return nil
    }
}

enum AgySwarmText {
    static let previewLimit = 160
    static let titleLimit = 90
    static let wordsLimit = 200
    static let shortWords = 6

    static func preview(_ body: String) -> String {
        guard let block = firstBlock(of: body, skipsLabels: true) else { return "" }
        return capped(sentence(in: block[...]).text, at: previewLimit)
    }

    static func conclusion(_ reply: String) -> String? {
        firstBlock(of: reply, skipsLabels: false).map(droppingColon).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func title(ofBrief body: String, member: String) -> String {
        guard let block = firstBlock(of: body, skipsLabels: true) else { return member }
        var rest = block[...]
        for _ in 0..<4 {
            let found = sentence(in: rest)
            let title = droppingAddress(found.text, member: member)
            if !title.isEmpty { return capped(capitalized(title), at: titleLimit) }
            rest = found.rest
            if rest.isEmpty { break }
        }
        return member
    }

    static func words(of message: String) -> String {
        var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let command = "/swarm"
        if text.prefix(command.count).lowercased() == command {
            let rest = text.dropFirst(command.count)
            if rest.first.map(\.isWhitespace) ?? true { text = String(rest) }
        }
        guard text.contains("stage-") else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        let kept = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { line in
            line.split(whereSeparator: \.isWhitespace).filter { !isStagedPath($0) }.joined(separator: " ")
        }
        return kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func title(ofWords words: String) -> String? {
        guard words.count > shortWords else { return nil }
        var title = ""
        for line in words.split(whereSeparator: \.isNewline) {
            let line = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !line.isEmpty else { continue }
            title += title.isEmpty ? line : " " + line
            if title.count > shortWords { break }
        }
        return title.isEmpty ? nil : capped(title, at: wordsLimit)
    }

    static func oneLine(_ text: String?) -> String? {
        guard let text else { return nil }
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.isEmpty ? nil : line
    }

    static func plain(_ source: String) -> String {
        guard source.contains(where: { "*_`[<\\&~".contains($0) }) else { return source }
        return ChatMarkdown.plainText(source).split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    static func awaited(in text: String, names: AgySwarmNames) -> [String] {
        for sentence in clauses(of: text) {
            guard let keyword = waitingWord(in: sentence) else { continue }
            let found = mentioned(in: sentence, near: keyword, names: names)
            if !found.isEmpty { return found }
        }
        return []
    }
}

private extension AgySwarmText {
    static func isStagedPath(_ token: Substring) -> Bool {
        let path = token.trimmingCharacters(in: CharacterSet(charactersIn: "@\"'`<>()"))
        if ChatImageLink.isStagedMediaPath(path) { return true }
        let parts = path.split { $0 == "/" || $0 == "\\" }
        guard parts.count >= 3 else { return false }
        let stage = parts[parts.count - 2]
        let owner = parts[parts.count - 3]
        return stage.hasPrefix("stage-") && stage.count > 6 && owner.hasPrefix("heeler")
    }

    static func firstBlock(of source: String, skipsLabels: Bool) -> String? {
        var fence: String?
        var isTable = false
        var block: [Substring] = []
        var label: String?

        func closed() -> String? {
            guard !block.isEmpty else { return nil }
            let source = joined(block)
            block = []
            let text = plain(source).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            guard isLabel(source, text: text, skipsLabels: skipsLabels) else { return text }
            if label == nil { label = text }
            return nil
        }

        var rest: Substring? = source[...]
        while let current = rest {
            let raw: Substring
            if let end = current.firstIndex(where: \.isNewline) {
                raw = current[..<end]
                rest = current[current.index(after: end)...]
            } else {
                raw = current
                rest = nil
            }
            let line = trimmed(raw)
            if let open = fence {
                if line.hasPrefix(open) { fence = nil }
                continue
            }
            if line.isEmpty {
                isTable = false
                if let text = closed() { return text }
                continue
            }
            if isTableRule(line) {
                isTable = true
                if !block.isEmpty { block.removeLast() }
                if let text = closed() { return text }
                continue
            }
            if isTable || line.hasPrefix("|") {
                if let text = closed() { return text }
                continue
            }
            if isRule(line) {
                if line.allSatisfy({ $0 == "-" || $0 == "=" }), !block.isEmpty {
                    if label == nil { label = plain(joined(block)) }
                    block = []
                }
                if let text = closed() { return text }
                continue
            }
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                fence = String(line.prefix(3))
                if let text = closed() { return text }
                continue
            }
            if isHeading(line) {
                if let text = closed() { return text }
                if label == nil { label = plain(String(trimmed(line.drop { $0 == "#" }))) }
                continue
            }
            if line.hasPrefix(">") || isMarkupTag(line) || isPicture(line) {
                if let text = closed() { return text }
                continue
            }
            if let item = listItem(line) {
                if let text = closed() { return text }
                block = [item]
            } else {
                block.append(line)
            }
            if block.reduce(0, { $0 + $1.utf8.count }) > 2_400, let text = closed() { return text }
        }
        return closed() ?? label.flatMap { $0.isEmpty ? nil : $0 }
    }

    static func trimmed(_ text: Substring) -> Substring {
        guard let start = text.firstIndex(where: { !$0.isWhitespace }),
            let end = text.lastIndex(where: { !$0.isWhitespace })
        else { return text.prefix(0) }
        return text[start...end]
    }

    static func joined(_ lines: [Substring]) -> String {
        var result = ""
        for line in lines {
            if let last = result.last, let first = line.first, !(isWide(last) && isWide(first)) { result += " " }
            result += line
        }
        return result
    }

    static func isWide(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        return (0x2E80...0x9FFF).contains(scalar.value) || (0xF900...0xFAFF).contains(scalar.value)
            || (0xFF00...0xFF60).contains(scalar.value) || (0x20000...0x3FFFF).contains(scalar.value)
    }

    static func isHeading(_ line: Substring) -> Bool {
        let marks = line.prefix { $0 == "#" }.count
        guard (1...6).contains(marks) else { return false }
        return line.dropFirst(marks).first.map(\.isWhitespace) ?? true
    }

    static func isRule(_ line: Substring) -> Bool {
        guard let mark = line.first, "-=*_".contains(mark) else { return false }
        var count = 0
        for character in line {
            if character == mark { count += 1 } else if !character.isWhitespace { return false }
        }
        return count >= 3 || mark == "="
    }

    static func isTableRule(_ line: Substring) -> Bool {
        line.contains("|") && line.contains("-") && line.allSatisfy { "|:- ".contains($0) }
    }

    static func isMarkupTag(_ line: Substring) -> Bool {
        guard line.first == "<", let next = line.dropFirst().first else { return false }
        return next.isLetter || next == "/" || next == "!"
    }

    static func isPicture(_ line: Substring) -> Bool {
        if line.hasPrefix("![") { return true }
        let words = line.split(whereSeparator: \.isWhitespace)
        guard words.count <= 3, let last = words.last else { return false }
        let path = last.trimmingCharacters(in: CharacterSet(charactersIn: "`'\"<>()[]"))
        return path.contains("/") && ChatImagePath.hasMediaExtension(path)
    }

    static func listItem(_ line: Substring) -> Substring? {
        var rest: Substring
        if let mark = line.first, "-*+•".contains(mark), line.dropFirst().first?.isWhitespace == true {
            rest = line.dropFirst(2)
        } else {
            let digits = line.prefix { $0.isASCII && $0.isNumber }.count
            guard (1...3).contains(digits) else { return nil }
            let after = line.dropFirst(digits)
            guard let mark = after.first, mark == "." || mark == ")", after.dropFirst().first?.isWhitespace == true
            else { return nil }
            rest = after.dropFirst(2)
        }
        for box in ["[ ] ", "[x] ", "[X] "] where rest.hasPrefix(box) { rest = rest.dropFirst(box.count) }
        return trimmed(rest)
    }

    static func isLabel(_ source: String, text: String, skipsLabels: Bool) -> Bool {
        let isBold =
            source.hasPrefix("**") && source.hasSuffix("**") && source.count > 4
            && !source.dropFirst(2).dropLast(2).contains("**")
        if isBold, text.count <= 40, let last = text.last, !".。!！?？".contains(last) { return true }
        return skipsLabels && text.count <= 16 && (text.hasSuffix(":") || text.hasSuffix("："))
    }

    static func sentence(in text: Substring) -> (text: String, rest: Substring) {
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            if "。！？".contains(character) { return (closing(text[..<next]), trimmed(text[next...])) }
            if ".!?".contains(character), endsSentence(in: text, at: index) {
                return (closing(text[..<next]), trimmed(text[next...]))
            }
            index = next
        }
        return (closing(text), text.suffix(0))
    }

    static let abbreviations: Set<String> = [
        "e.g", "i.e", "vs", "no", "approx", "cf", "fig", "dr", "mr", "ms", "st",
    ]

    static func endsSentence(in text: Substring, at index: Substring.Index) -> Bool {
        let next = text.index(after: index)
        guard next < text.endIndex else { return true }
        guard text[next].isWhitespace else { return false }
        guard let following = text[next...].first(where: { !$0.isWhitespace }) else { return true }
        guard !following.isLowercase else { return false }
        guard text[index] == "." else { return true }
        var short = text[..<index]
        if let space = short.lastIndex(where: { $0.isWhitespace || $0 == "(" }) {
            short = short[short.index(after: space)...]
        }
        if short.count == 1, short.first?.isLetter == true { return false }
        return !abbreviations.contains(short.lowercased())
    }

    static func closing(_ text: Substring) -> String {
        var text = trimmed(text)
        while let last = text.last, ".。".contains(last) { text = text.dropLast() }
        return droppingColon(String(text))
    }

    static func droppingColon(_ text: String) -> String {
        var text = text[...]
        while let last = text.last, last == ":" || last == "：" || last.isWhitespace { text = text.dropLast() }
        return String(text)
    }

    static func droppingAddress(_ sentence: String, member: String) -> String {
        var text = sentence[...]
        for lead in ["you own ", "you are ", "you're ", "you\u{2019}re "]
        where text.prefix(lead.count).lowercased() == lead {
            text = trimmed(text.dropFirst(lead.count))
        }
        if text.prefix(member.count).caseInsensitiveCompare(member) == .orderedSame {
            let rest = text.dropFirst(member.count)
            if rest.isEmpty { return "" }
            if let first = rest.first, ",:;，：；".contains(first) {
                let left = trimmed(rest.drop { ",:;，：； ".contains($0) })
                if !left.isEmpty { return droppingRepeatedAddress(left) }
            }
        }
        return String(text)
    }

    static func droppingRepeatedAddress(_ text: Substring) -> String {
        for lead in ["and you own ", "you own ", "and own "] where text.prefix(lead.count).lowercased() == lead {
            return String(trimmed(text.dropFirst(lead.count)))
        }
        return String(text)
    }

    static func capitalized(_ text: String) -> String {
        guard let first = text.first, first.isLowercase else { return text }
        let word = text.prefix { !$0.isWhitespace }
        guard word.allSatisfy({ $0.isLowercase || ",.;:'\u{2019}".contains($0) }) else { return text }
        return first.uppercased() + String(text.dropFirst())
    }

    static func capped(_ text: String, at limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = text.prefix(limit)
        let cut = head.suffix(20).lastIndex(where: \.isWhitespace) ?? head.endIndex
        return String(trimmed(head[..<cut])) + "…"
    }

    static func clauses(of text: String) -> [Substring] {
        var clauses: [Substring] = []
        var start = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            let ends =
                character.isNewline || "。！？；".contains(character)
                || (".!?;".contains(character) && next < text.endIndex && text[next].isWhitespace)
            if ends {
                if start < index { clauses.append(text[start..<index]) }
                start = next
            }
            index = next
        }
        if start < text.endIndex { clauses.append(text[start...]) }
        return clauses
    }

    static let waitingWords: Set<String> = [
        "wait", "waits", "waiting", "until", "once", "after", "when", "parked", "hold", "holding",
    ]
    static let waitingMarks = ["直到", "完成后", "完成後", "做完", "完成以后", "完成之后", "等"]

    static func waitingWord(in clause: Substring) -> Substring.Index? {
        var best: Substring.Index?
        for mark in waitingMarks {
            if let found = clause.range(of: mark)?.lowerBound, best.map({ found < $0 }) ?? true { best = found }
        }
        var previous = ""
        for word in words(in: clause, from: clause.startIndex) {
            if let best, word.startIndex >= best { break }
            let token = word.lowercased()
            if waitingWords.contains(token) || (token == "start" && (previous == "not" || previous == "t")) {
                return word.startIndex
            }
            previous = token
        }
        return best
    }

    static func words(in clause: Substring, from start: Substring.Index) -> [Substring] {
        var words: [Substring] = []
        var index = start
        while index < clause.endIndex {
            guard AgySwarmNames.isNameCharacter(clause[index]) else {
                index = clause.index(after: index)
                continue
            }
            var stop = index
            while stop < clause.endIndex, AgySwarmNames.isNameCharacter(clause[stop]) { stop = clause.index(after: stop) }
            words.append(clause[index..<stop])
            index = stop
        }
        return words
    }

    static func mentioned(in clause: Substring, near keyword: Substring.Index, names: AgySwarmNames) -> [String] {
        var start = clause.index(keyword, offsetBy: -60, limitedBy: clause.startIndex) ?? clause.startIndex
        while start > clause.startIndex, AgySwarmNames.isNameCharacter(clause[clause.index(before: start)]) {
            start = clause.index(before: start)
        }
        var found: [String] = []
        for word in words(in: clause, from: start) {
            let before: Character =
                word.startIndex > clause.startIndex ? clause[clause.index(before: word.startIndex)] : " "
            guard !"./\\".contains(before) else { continue }
            let after = clause[word.endIndex...]
            if after.first == ".", let next = after.dropFirst().first, AgySwarmNames.isNameCharacter(next) { continue }
            if after.first == "/" { continue }
            var token = word
            while let last = token.last, last == "-" || last == "_" { token = token.dropLast() }
            let matches: [String]
            if before == "@" {
                matches = names.resolved(String(token))
            } else {
                matches = names.named(String(token)).map { [$0] } ?? []
            }
            for name in matches where !found.contains(name) {
                if names.isAgent(name), isReportingLine(clause[..<word.startIndex]) { continue }
                found.append(name)
            }
        }
        return found
    }

    static func isReportingLine(_ text: Substring) -> Bool {
        let tail = text.suffix(48).lowercased()
        return ["post", "report", "tell", "报告", "汇报", "通知", "告诉"].contains { verb in
            guard let found = tail.range(of: verb, options: .backwards) else { return false }
            let between = tail[found.upperBound...]
            return between.count <= 40 && !between.contains(".") && !between.contains("。")
        }
    }
}
