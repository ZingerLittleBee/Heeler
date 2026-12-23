import Foundation
import HeelerExtensionCore

package enum AgySwarmSnapshot {
    package struct Channel: Identifiable, Equatable, Sendable {
        package let name: String
        package var topic: String
        package var createdBy: String
        package var isArchived: Bool

        package var id: String { name }

        package init(name: String, topic: String, createdBy: String, isArchived: Bool) {
            self.name = name
            self.topic = topic
            self.createdBy = createdBy
            self.isArchived = isArchived
        }
    }
}

package enum AgySwarmParser {
    package static let mainChannel = "main"
    package static let stuckInterval: TimeInterval = 10 * 60
    package static let stepErrorSettleInterval: TimeInterval = 60

    package struct RawMember: Equatable, Sendable {
        package var conversationID: String
        package var role: String
        package var model: String
        package var workspaceMode: String
        package var isKilled: Bool

        package init(conversationID: String, role: String, model: String, workspaceMode: String, isKilled: Bool) {
            self.conversationID = conversationID
            self.role = role
            self.model = model
            self.workspaceMode = workspaceMode
            self.isKilled = isKilled
        }
    }

    package struct RawRoster: Equatable, Sendable {
        package var members: [String: RawMember]

        package init(members: [String: RawMember]) {
            self.members = members
        }
    }

    package struct RawControl: Equatable, Sendable {
        package var op: String
        package var channel: String
        package var topic: String

        package init(op: String, channel: String, topic: String) {
            self.op = op
            self.channel = channel
            self.topic = topic
        }
    }

    package struct ExtractedBoardTokens: Equatable, Sendable {
        package var mentionTokens: [String] = []
        package var leadingMentionTokens: [String] = []
        package var channelMentions: [String] = []
        package var citedSeqs: [Int] = []

        package init(mentionTokens: [String] = [], leadingMentionTokens: [String] = [], channelMentions: [String] = [], citedSeqs: [Int] = []) {
            self.mentionTokens = mentionTokens
            self.leadingMentionTokens = leadingMentionTokens
            self.channelMentions = channelMentions
            self.citedSeqs = citedSeqs
        }
    }

    package struct RawBoardLine: Equatable, Sendable {
        package var seq: Int
        package var agent: String
        package var text: String
        package var time: String
        package var isBrief: Bool
        package var channel: String
        package var control: RawControl?
        package var tokens: ExtractedBoardTokens

        package init(
            seq: Int, agent: String, text: String, time: String, isBrief: Bool, channel: String, control: RawControl?
        ) {
            self.seq = seq
            self.agent = agent
            self.text = text
            self.time = time
            self.isBrief = isBrief
            self.channel = channel
            self.control = control
            tokens = control == nil ? AgySwarmParser.extractBoardTokens(in: text) : ExtractedBoardTokens()
        }
    }

    private static func matchedRoleWorkerBase(_ name: String) -> String? {
        let bytes = name.utf8
        let base: String
        let rest: String.UTF8View.SubSequence
        if bytes.starts(with: "narrator".utf8) {
            base = "narrator"
            rest = bytes.dropFirst(8)
        } else if bytes.starts(with: "monitor".utf8) {
            base = "monitor"
            rest = bytes.dropFirst(7)
        } else {
            return nil
        }
        guard let first = rest.first else { return base }
        guard first == 0x2D else { return nil }
        let digits = rest.dropFirst()
        guard !digits.isEmpty, digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        return base
    }

    package static func isRoleWorkerName(_ name: String) -> Bool {
        matchedRoleWorkerBase(name) != nil
    }

    package static func effectiveRole(name: String, storedRole: String) -> String {
        if !storedRole.isEmpty, storedRole != "worker" {
            return storedRole
        }
        if let matched = matchedRoleWorkerBase(name) {
            return matched
        }
        return storedRole.isEmpty ? "worker" : storedRole
    }

    package static func parseRoster(_ data: Data) -> RawRoster? {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: data),
            case .object(let rawMembers)? = root["members"]
        else { return nil }
        var members: [String: RawMember] = [:]
        members.reserveCapacity(rawMembers.count)
        for (name, value) in rawMembers {
            guard case .object(let fields) = value else { continue }
            let model =
                fields["model"]?.stringValue
                ?? fields["applied_model"]?.stringValue
                ?? fields["desired_model"]?.stringValue
                ?? ""
            let isKilled =
                fields["killed"] == .bool(true)
                || fields["desired_state"]?.stringValue == "KILLED"
                || fields["phase"]?.stringValue == "KILLED"
            members[name] = RawMember(
                conversationID: fields["conversation_id"]?.stringValue ?? "",
                role: fields["role"]?.stringValue ?? "",
                model: model,
                workspaceMode: fields["workspace_mode"]?.stringValue ?? "inherit",
                isKilled: isKilled)
        }
        return RawRoster(members: members)
    }

    package static func parseBoardLine(_ data: Data, using decoder: JSONDecoder = JSONDecoder()) -> RawBoardLine? {
        guard let root = try? decoder.decode(JSONValue.self, from: data),
            case .object(let fields) = root,
            let seq = intValue(fields["seq"]), seq > 0
        else { return nil }
        var control: RawControl?
        if case .object(let fields)? = fields["control"] {
            control = RawControl(
                op: fields["op"]?.stringValue ?? "",
                channel: fields["channel"]?.stringValue ?? "",
                topic: fields["topic"]?.stringValue ?? "")
        }
        let channel = fields["channel"]?.stringValue ?? ""
        return RawBoardLine(
            seq: seq,
            agent: fields["agent"]?.stringValue ?? "",
            text: fields["text"]?.stringValue ?? "",
            time: fields["time"]?.stringValue ?? "",
            isBrief: fields["kind"]?.stringValue == "brief",
            channel: channel.isEmpty ? mainChannel : channel,
            control: control)
    }

    // MARK: Mentions & Channels

    package static func extractBoardTokens(in text: String) -> ExtractedBoardTokens {
        guard text.utf8.contains(UInt8(ascii: "@")) || text.utf8.contains(UInt8(ascii: "#")) else {
            return ExtractedBoardTokens()
        }
        let reservedChannels: Set<String> = ["main", "all", "here"]
        var result = ExtractedBoardTokens()
        var seenMentions: Set<String> = []
        var seenLeadingMentions: Set<String> = []

        var leadCursor = text.startIndex
        while leadCursor < text.endIndex {
            while leadCursor < text.endIndex, text[leadCursor].isWhitespace {
                leadCursor = text.index(after: leadCursor)
            }
            guard leadCursor < text.endIndex, text[leadCursor] == "@" else { break }
            let afterAt = text.index(after: leadCursor)
            guard afterAt < text.endIndex, text[afterAt] != "#" else { break }
            var nameEnd = afterAt
            while nameEnd < text.endIndex, isNameCharacter(text[nameEnd]) {
                nameEnd = text.index(after: nameEnd)
            }
            guard nameEnd > afterAt else { break }
            var nextCursor = nameEnd
            if nextCursor < text.endIndex, text[nextCursor] == ":" || text[nextCursor] == "," {
                nextCursor = text.index(after: nextCursor)
            }
            guard nextCursor == text.endIndex || text[nextCursor].isWhitespace else { break }
            let token = text[afterAt..<nameEnd].lowercased()
            if seenLeadingMentions.insert(token).inserted {
                result.leadingMentionTokens.append(token)
            }
            leadCursor = nextCursor
        }

        var cursor = text.startIndex
        var foreignNumberEnd: String.Index?
        while let sigil = text[cursor...].firstIndex(where: { $0 == "@" || $0 == "#" }) {
            let ch = text[sigil]
            if ch == "@" {
                let validStart =
                    sigil == text.startIndex || !isNameCharacter(text[text.index(before: sigil)])
                let afterAt = text.index(after: sigil)
                if validStart, afterAt < text.endIndex {
                    if text[afterAt] == "#" {
                        let chanStart = text.index(after: afterAt)
                        var chanEnd = chanStart
                        var count = 0
                        while chanEnd < text.endIndex, count <= 24, isChannelTokenCharacter(text[chanEnd]) {
                            chanEnd = text.index(after: chanEnd)
                            count += 1
                        }
                        if count >= 1, count <= 24,
                            let first = text[chanStart].asciiValue,
                            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(first | 0x20),
                            chanEnd == text.endIndex || !isNameCharacter(text[chanEnd])
                        {
                            let lower = text[chanStart..<chanEnd].lowercased()
                            if !reservedChannels.contains(lower), !result.channelMentions.contains(lower) {
                                result.channelMentions.append(lower)
                            }
                        }
                        cursor = chanEnd
                        continue
                    } else {
                        var nameEnd = afterAt
                        while nameEnd < text.endIndex, isNameCharacter(text[nameEnd]) {
                            nameEnd = text.index(after: nameEnd)
                        }
                        if nameEnd > afterAt {
                            let token = text[afterAt..<nameEnd].lowercased()
                            if seenMentions.insert(token).inserted {
                                result.mentionTokens.append(token)
                            }
                            cursor = nameEnd
                            continue
                        }
                    }
                }
                cursor = afterAt
            } else {
                let validStart =
                    sigil == text.startIndex || !isCitationPrefixCharacter(text[text.index(before: sigil)])
                let afterHash = text.index(after: sigil)
                if validStart, afterHash < text.endIndex {
                    var digitEnd = afterHash
                    var digitCount = 0
                    while digitEnd < text.endIndex, text[digitEnd].isNumber {
                        digitEnd = text.index(after: digitEnd)
                        digitCount += 1
                    }
                    if digitEnd > afterHash {
                        if namesForeignNumber(in: text, at: sigil, continuing: foreignNumberEnd) {
                            foreignNumberEnd = digitEnd
                        } else if digitCount <= 5, let seq = Int(text[afterHash..<digitEnd]),
                            !result.citedSeqs.contains(seq)
                        {
                            result.citedSeqs.append(seq)
                        }
                        cursor = digitEnd
                        continue
                    }
                }
                cursor = afterHash
            }
        }
        return result
    }

    private static let foreignNumberNouns: Set<String> = ["pr", "prs", "issue", "issues", "fix"]
    private static let foreignNumberJoiners: Set<String> = ["", "and", "or"]

    private static func namesForeignNumber(
        in text: String, at sigil: String.Index, continuing previous: String.Index?
    ) -> Bool {
        if let previous {
            let gap = text[previous..<sigil]
            let words = gap.filter { $0 != " " && !",、/&和或".contains($0) }
            if foreignNumberJoiners.contains(words.lowercased()) { return true }
        }
        var end = sigil
        while end > text.startIndex, text[text.index(before: end)] == " " {
            end = text.index(before: end)
        }
        var start = end
        while start > text.startIndex, text.distance(from: start, to: end) <= 6 {
            let before = text.index(before: start)
            guard text[before].isASCII, text[before].isLetter else { break }
            start = before
        }
        return foreignNumberNouns.contains(text[start..<end].lowercased())
    }

    package struct NameIndex: Equatable, Sendable {
        private var exact: [String: String] = [:]
        private var groups: [String: [String]] = [:]
        private var unusual: [String] = []

        package init(_ names: [String]) {
            exact.reserveCapacity(names.count)
            for name in names {
                let lower = name.lowercased()
                guard lower.allSatisfy(AgySwarmParser.isNameCharacter) else {
                    unusual.append(name)
                    continue
                }
                if exact[lower] == nil { exact[lower] = name }
                if let dash = lower.lastIndex(of: "-") {
                    let suffix = lower[lower.index(after: dash)...]
                    let prefix = String(lower[..<dash])
                    if !prefix.isEmpty, !suffix.isEmpty, suffix.allSatisfy({ $0.isASCII && $0.isNumber }) {
                        groups[prefix, default: []].append(name)
                    }
                }
            }
        }

        package func names(for token: String) -> [String] {
            var found: [String] = []
            if let name = exact[token] { found.append(name) }
            for name in groups[token] ?? [] where !found.contains(name) { found.append(name) }
            return found
        }

        fileprivate func unusualNames(in text: String) -> [String] {
            guard !unusual.isEmpty, !text.isEmpty else { return [] }
            let lower = text.lowercased()
            return unusual.filter { AgySwarmParser.matchesNamedToken(in: lower, token: $0.lowercased()) }
        }
    }

    package static func resolveMentions(
        from extracted: [String], in rawText: String, index: NameIndex
    ) -> (mentions: [String], all: Bool) {
        guard !extracted.isEmpty else { return ([], false) }
        var matched: [String] = []
        var seen: Set<String> = []
        for token in extracted {
            for name in index.names(for: token) where seen.insert(name).inserted {
                matched.append(name)
            }
        }
        for name in index.unusualNames(in: rawText) where seen.insert(name).inserted {
            matched.append(name)
        }
        return (matched, extracted.contains("all"))
    }

    fileprivate static func matchesNamedToken(in lowerText: String, token: String) -> Bool {
        guard !token.isEmpty else { return false }
        var searchStart = lowerText.startIndex
        while let atRange = lowerText[searchStart...].range(of: "@") {
            let atIndex = atRange.lowerBound
            defer { searchStart = lowerText.index(after: atIndex) }
            if atIndex > lowerText.startIndex {
                let prev = lowerText[lowerText.index(before: atIndex)]
                if isNameCharacter(prev) { continue }
            }
            let afterAt = lowerText.index(after: atIndex)
            guard lowerText[afterAt...].hasPrefix(token) else { continue }
            let end = lowerText.index(afterAt, offsetBy: token.count)
            if end == lowerText.endIndex || !isNameCharacter(lowerText[end]) {
                return true
            }
        }
        return false
    }

    fileprivate static func isNameCharacter(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_" || ch == "-"
    }

    private static func isChannelTokenCharacter(_ ch: Character) -> Bool {
        guard let ascii = ch.asciiValue else { return false }
        let lower = ascii | 0x20
        return (lower >= UInt8(ascii: "a") && lower <= UInt8(ascii: "z"))
            || (ascii >= UInt8(ascii: "0") && ascii <= UInt8(ascii: "9"))
            || ascii == UInt8(ascii: "-")
    }

    private static func isCitationPrefixCharacter(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_"
    }

    package static func hasLeadingTag(_ tag: String, in text: String) -> Bool {
        var rest = text.drop(while: \.isWhitespace)
        while rest.first == "@" {
            rest = rest.dropFirst().drop { !$0.isWhitespace }
            rest = rest.drop(while: \.isWhitespace)
        }
        return rest.prefix(tag.count).caseInsensitiveCompare(tag) == .orderedSame
    }

    package static func channelRegistry(from rawLines: [RawBoardLine]) -> [AgySwarmSnapshot.Channel] {
        var order: [String] = []
        var byName: [String: AgySwarmSnapshot.Channel] = [:]
        for line in rawLines {
            guard let ctrl = line.control, !ctrl.channel.isEmpty, ctrl.channel != mainChannel else { continue }
            if ctrl.op == "create", byName[ctrl.channel] == nil {
                order.append(ctrl.channel)
                byName[ctrl.channel] = AgySwarmSnapshot.Channel(
                    name: ctrl.channel, topic: ctrl.topic, createdBy: line.agent, isArchived: false)
            } else if ctrl.op == "archive" {
                if byName[ctrl.channel] == nil {
                    order.append(ctrl.channel)
                    byName[ctrl.channel] = AgySwarmSnapshot.Channel(
                        name: ctrl.channel, topic: "", createdBy: "", isArchived: true)
                } else {
                    byName[ctrl.channel]?.isArchived = true
                }
            }
        }
        return order.compactMap { byName[$0] }
    }

    // MARK: Board clock

    package static func boardInstant(_ raw: String) -> Date? {
        guard raw.utf8.count > 19 else { return nil }
        return try? Date(raw.replacingOccurrences(of: " ", with: "T"), strategy: .iso8601)
    }

    package static func boardClock(_ raw: String) -> Int64? {
        let bytes = Array(raw.utf8)
        guard bytes.count == 19,
            bytes[4] == UInt8(ascii: "-"),
            bytes[7] == UInt8(ascii: "-"),
            bytes[10] == UInt8(ascii: " ") || bytes[10] == UInt8(ascii: "T"),
            bytes[13] == UInt8(ascii: ":"),
            bytes[16] == UInt8(ascii: ":")
        else { return nil }
        func digits(_ range: ClosedRange<Int>) -> Int64? {
            var value: Int64 = 0
            for idx in range {
                let b = bytes[idx]
                guard b >= UInt8(ascii: "0"), b <= UInt8(ascii: "9") else { return nil }
                value = value * 10 + Int64(b - UInt8(ascii: "0"))
            }
            return value
        }
        guard let year = digits(0...3),
            let month = digits(5...6), (1...12).contains(month),
            let day = digits(8...9), (1...31).contains(day),
            let hour = digits(11...12), (0...23).contains(hour),
            let minute = digits(14...15), (0...59).contains(minute),
            let second = digits(17...18), (0...60).contains(second)
        else { return nil }
        let shiftedYear = month <= 2 ? year - 1 : year
        let era = shiftedYear / 400
        let yearOfEra = shiftedYear - era * 400
        let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = era * 146_097 + dayOfEra - 719_468
        return days * 86_400 + hour * 3_600 + minute * 60 + second
    }

    private static func intValue(_ value: JSONValue?) -> Int? {
        switch value {
        case .number(let n)?:
            return Int(exactly: n)
        case .string(let s)?:
            return Int(s)
        default:
            return nil
        }
    }
}
