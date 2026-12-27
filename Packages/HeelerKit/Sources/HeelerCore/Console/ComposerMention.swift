import Foundation

package struct ComposerMention: Codable, Hashable, Sendable {
    package let label: String
    package let name: String
    package let address: String

    package init(label: String, name: String, address: String) {
        self.label = label
        self.name = name
        self.address = address
    }

    package var token: String { "@" + label }
}

package struct ComposerMentionMatch: Equatable, Sendable {
    package let mention: ComposerMention
    package let range: NSRange
}

extension [ComposerMention] {
    package func matches(in text: String) -> [ComposerMentionMatch] {
        guard !isEmpty, text.contains("@") else { return [] }
        let characters = text as NSString
        var found: [ComposerMentionMatch] = []
        for mention in sorted(by: { $0.token.utf16.count > $1.token.utf16.count }) {
            var rest = NSRange(location: 0, length: characters.length)
            while rest.length > 0 {
                let range = characters.range(of: mention.token, options: .literal, range: rest)
                guard range.location != NSNotFound else { break }
                let end = NSMaxRange(range)
                rest = NSRange(location: end, length: characters.length - end)
                guard !found.contains(where: { NSIntersectionRange($0.range, range).length > 0 }),
                    !Self.continuesWord(at: end, in: characters)
                else { continue }
                found.append(ComposerMentionMatch(mention: mention, range: range))
            }
        }
        return found.sorted { $0.range.location < $1.range.location }
    }

    package func present(in text: String) -> [ComposerMention] {
        let shown = Set(matches(in: text).map(\.mention))
        return filter(shown.contains)
    }

    package func expanded(in text: String) -> String {
        let result = NSMutableString(string: text)
        for match in matches(in: text).reversed() {
            result.replaceCharacters(in: match.range, with: "\(match.mention.name) (\(match.mention.address))")
        }
        return result as String
    }

    package func wholeMentions(touching range: NSRange, in text: String) -> NSRange {
        matches(in: text).reduce(range) { whole, match in
            NSIntersectionRange(match.range, range).length > 0 ? NSUnionRange(whole, match.range) : whole
        }
    }

    private static func continuesWord(at index: Int, in characters: NSString) -> Bool {
        guard index > 0, index < characters.length else { return false }
        return isWordUnit(characters.character(at: index - 1)) && isWordUnit(characters.character(at: index))
    }

    private static func isWordUnit(_ unit: unichar) -> Bool {
        switch unit {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F: true
        default: false
        }
    }
}
