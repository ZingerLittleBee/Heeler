import Foundation

package enum ChatSwarmPostLinks {
    private static let scheme = "heeler-chat-post"
    private static let contextLength = 24
    private static let foreignWords: Set<String> = ["pr", "prs", "issue", "issues", "fix", "fixes", "fixed"]
    private static let foreignPhrases = ["pull request", "pull requests"]
    private static let joiningWords: Set<String> = [
        "", ",", "/", "&", "+", "-", "and", "or", ", and", ", or", "、", "，", "和", "及", "与", "與", "或", "と",
    ]

    private struct Reference {
        let range: Range<AttributedString.Index>
        let post: Int
    }

    package static func url(for post: Int) -> URL? {
        URL(string: "\(scheme):\(post)")
    }

    package static func post(in url: URL) -> Int? {
        guard url.scheme == scheme else { return nil }
        return Int(url.absoluteString.dropFirst(scheme.count + 1))
    }

    package static func numbers(in blocks: [ChatMarkdownBlock]) -> Set<Int> {
        var found: Set<Int> = []
        for block in blocks {
            switch block.kind {
            case .paragraph, .heading, .listItem:
                found.formUnion(references(in: block.content).map(\.post))
            case .table:
                for row in block.table?.rows ?? [] {
                    for cell in row {
                        found.formUnion(references(in: cell).map(\.post))
                    }
                }
            case .code, .math, .thematicBreak, .html:
                continue
            }
        }
        return found
    }

    package static func marking(_ blocks: [ChatMarkdownBlock], known: Set<Int>) -> [ChatMarkdownBlock] {
        guard !known.isEmpty else { return blocks }
        return blocks.map { marking($0, known: known) }
    }

    private static func marking(_ block: ChatMarkdownBlock, known: Set<Int>) -> ChatMarkdownBlock {
        switch block.kind {
        case .paragraph, .heading, .listItem:
            guard let content = linking(block.content, known: known) else { return block }
            return rebuilding(block, content: content, table: block.table)
        case .table:
            guard let table = block.table else { return block }
            var changed = false
            let rows = table.rows.map { row in
                row.map { cell in
                    guard let linked = linking(cell, known: known) else { return cell }
                    changed = true
                    return linked
                }
            }
            guard changed else { return block }
            return rebuilding(
                block, content: block.content,
                table: ChatMarkdownBlock.Table(columns: table.columns, rows: rows))
        case .code, .math, .thematicBreak, .html:
            return block
        }
    }

    private static func rebuilding(
        _ block: ChatMarkdownBlock, content: AttributedString, table: ChatMarkdownBlock.Table?
    ) -> ChatMarkdownBlock {
        ChatMarkdownBlock(
            kind: block.kind, content: content, text: block.text, listDepth: block.listDepth,
            quoteDepth: block.quoteDepth, blankLineBefore: block.blankLineBefore, table: table)
    }

    private static func linking(_ content: AttributedString, known: Set<Int>) -> AttributedString? {
        let targets = references(in: content).filter { known.contains($0.post) }
        guard !targets.isEmpty else { return nil }
        var linked = content
        for target in targets {
            linked[target.range].link = url(for: target.post)
        }
        return linked
    }

    private static func references(in content: AttributedString) -> [Reference] {
        let characters = content.characters
        var found: [Reference] = []
        var foreignEnd: AttributedString.Index?
        var index = characters.startIndex
        while let mark = characters[index...].firstIndex(of: "#") {
            let afterMark = characters.index(after: mark)
            index = afterMark
            if mark > characters.startIndex {
                let previous = characters[characters.index(before: mark)]
                if isWordPart(previous) || previous == "#" || previous == "&" { continue }
            }
            var end = afterMark
            var digits = ""
            while end < characters.endIndex, characters[end].isASCII, characters[end].isNumber, digits.count < 6 {
                digits.append(characters[end])
                end = characters.index(after: end)
            }
            guard (1...5).contains(digits.count), let post = Int(digits), post > 0 else { continue }
            if end < characters.endIndex, isWordPart(characters[end]) { continue }
            index = end
            if let last = foreignEnd, joins(String(characters[last..<mark])) {
                foreignEnd = end
                continue
            }
            if followsForeignWord(characters, before: mark) {
                foreignEnd = end
                continue
            }
            foreignEnd = nil
            let range = mark..<end
            let isTaken = content[range].runs.contains { run in
                run.link != nil || run.inlinePresentationIntent?.contains(.code) == true
            }
            if !isTaken { found.append(Reference(range: range, post: post)) }
        }
        return found
    }

    private static func joins(_ text: String) -> Bool {
        text.count <= 8 && joiningWords.contains(text.trimmingCharacters(in: .whitespaces).lowercased())
    }

    private static func followsForeignWord(
        _ characters: AttributedString.CharacterView, before mark: AttributedString.Index
    ) -> Bool {
        let start = characters.index(mark, offsetBy: -contextLength, limitedBy: characters.startIndex)
            ?? characters.startIndex
        let context = String(characters[start..<mark]).trimmingCharacters(in: .whitespaces).lowercased()
        if foreignPhrases.contains(where: { context.hasSuffix($0) }) { return true }
        let word = context.reversed().prefix { $0.isASCII && $0.isLetter }
        return foreignWords.contains(String(word.reversed()))
    }

    private static func isWordPart(_ character: Character) -> Bool {
        if character == "_" { return true }
        guard character.isLetter || character.isNumber else { return false }
        guard let scalar = character.unicodeScalars.first else { return false }
        return scalar.value < 0x2E80
    }
}
