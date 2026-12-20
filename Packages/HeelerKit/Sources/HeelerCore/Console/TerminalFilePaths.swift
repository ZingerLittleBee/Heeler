import Foundation

package enum TerminalFilePaths {
    private static let wrapSlack = 4

    package static func paths(in screen: String, columns: Int?) -> [String] {
        guard screen.utf8.contains(0x2F) else { return [] }
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false)
        var rows = lines.map { tokens(in: $0) }
        let lengths = lines.map { $0.reversed().drop(while: \.isWhitespace).count }
        func reachesEdge(_ row: Int) -> Bool {
            guard let columns, columns > wrapSlack, lengths[row] > 0 else { return false }
            let used = lengths[row] % columns
            return used == 0 || used >= columns - wrapSlack
        }

        var found: [String] = []
        for index in rows.indices {
            guard var last = rows[index].popLast() else { continue }
            found.append(contentsOf: rows[index].compactMap(path))
            var end = index
            while end + 1 < rows.count, reachesEdge(end), last.contains("/"), let head = rows[end + 1].first {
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
            character.isWhitespace || "\"'`()[]{}<>|,，。；：、！？（）【】「」『』《》“”‘’".contains(character)
                || character.unicodeScalars.first.map { (0x2500...0x259F).contains($0.value) } == true
        }
        .map(String.init)
    }

    private static func path(_ token: String) -> String? {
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
