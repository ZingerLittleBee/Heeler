import Foundation

package enum TerminalFilePaths {
    private static let wrapSlack = 4
    private static let separators = Set("\"'`()[]{}<>|,，。；：、！？（）【】「」『』《》“”‘’")

    package static func paths(in screen: String, columns: Int?) -> [String] {
        guard screen.utf8.contains(0x2F) else { return [] }
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false)
        var rows = lines.map { tokens(in: $0) }
        func reachesEdge(_ row: Int) -> Bool {
            guard let columns, columns > wrapSlack else { return false }
            let length = lines[row].reversed().drop(while: \.isWhitespace).count
            let used = length % columns
            return length > 0 && (used == 0 || used >= columns - wrapSlack)
        }

        var found: [String] = []
        for index in rows.indices {
            guard var last = rows[index].popLast() else { continue }
            found.append(contentsOf: rows[index].compactMap(path))
            var end = index
            while end + 1 < rows.count, last.contains("/"), reachesEdge(end), let head = rows[end + 1].first {
                let alone = rows[end + 1].count == 1
                guard continues(last, with: head, alone: alone) else { break }
                last += head
                rows[end + 1].removeFirst()
                end += 1
                if !alone { break }
            }
            if let path = path(last) { found.append(path) }
        }
        return found
    }

    private static func continues(_ fragment: String, with head: String, alone: Bool) -> Bool {
        let name = fragment.split(separator: "/").last ?? ""
        guard name.dropFirst().contains("."), !name.hasSuffix(".") else { return true }
        return alone && !head.hasPrefix("/") && !head.hasPrefix("~") && (head.contains("/") || head.contains("."))
    }

    private static func tokens(in row: Substring) -> [String] {
        row.split { character in
            character.isWhitespace || separators.contains(character)
                || character.unicodeScalars.first.map { (0x2500...0x259F).contains($0.value) } == true
        }
        .map(String.init)
    }

    private static func path(_ token: String) -> String? {
        guard token.utf8.contains(0x2F) else { return nil }
        var shown = Substring(token)
        if shown.first == "@" { shown = shown.dropFirst() }
        while let last = shown.last, ".:;!?".contains(last) { shown = shown.dropLast() }
        let text = String(shown)
        guard !text.contains("…"), !text.contains("//") else { return nil }
        if let written = ChatFileLink.written(text) { return written }
        guard text.contains("/"), ChatImagePath.hasMediaExtension(text), !text.hasPrefix("-") else { return nil }
        return text
    }
}
