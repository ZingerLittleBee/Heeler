import Foundation
import HeelerCore

package struct ChatSwarmShot: Hashable, Sendable {
    package let path: String
    package let caption: String?

    package init(path: String, caption: String? = nil) {
        self.path = path
        self.caption = caption
    }
}

package enum ChatSwarmShotLines {
    package static func split(_ text: String) -> (text: String, shots: [ChatSwarmShot]) {
        guard text.range(of: "screenshot", options: .caseInsensitive) != nil else { return (text, []) }
        var kept: [Substring] = []
        var shots: [ChatSwarmShot] = []
        var fence: Substring?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let content = line.drop { $0 == " " || $0 == "\t" }
            if let mark = fence {
                if content.hasPrefix(mark) { fence = nil }
            } else if content.hasPrefix("```") || content.hasPrefix("~~~") {
                fence = content.prefix(3)
            } else if let shot = shot(on: content) {
                if !shots.contains(where: { $0.path == shot.path }) { shots.append(shot) }
                continue
            }
            kept.append(line)
        }
        guard !shots.isEmpty else { return (text, []) }
        while let last = kept.last, last.allSatisfy(\.isWhitespace) { kept.removeLast() }
        return (kept.joined(separator: "\n"), shots)
    }

    package static func namesFile(_ path: String) -> Bool {
        RemoteHostPath.isAbsolute(path) || path.hasPrefix("~/") || path.lowercased().hasPrefix("file:")
    }

    private static func shot(on line: Substring) -> ChatSwarmShot? {
        var rest = line
        if let mark = rest.first, "-*".contains(mark), rest.dropFirst().first == " " {
            rest = rest.dropFirst(2).drop { $0 == " " }
        }
        guard let colon = rest.firstIndex(of: ":"),
            ["screenshot", "screenshots"].contains(rest[..<colon].lowercased())
        else { return nil }
        let value = rest[rest.index(after: colon)...]
        let divider = value.firstIndex(of: "|")
        let written = value[..<(divider ?? value.endIndex)].trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "`"))
        guard let path = ChatImageLink.path(written: written), namesFile(path),
            ChatImageLink.mediaKind(for: path) == .image
        else { return nil }
        let caption = divider.map { value[value.index(after: $0)...].trimmingCharacters(in: .whitespaces) } ?? ""
        return ChatSwarmShot(path: path, caption: caption.isEmpty ? nil : caption)
    }
}
