import Foundation

package enum ChatWindowsPath {
    package static func belowDrive(_ path: String) -> String? {
        let prefix = Array(path.prefix(3))
        guard prefix.count == 3, prefix[0].isASCII, prefix[0].isLetter, prefix[1] == ":",
            prefix[2] == "\\" || prefix[2] == "/"
        else { return nil }
        let below = path.dropFirst(2).replacingOccurrences(of: "\\", with: "/")
        return below.contains("//") || below.contains(":") ? nil : below
    }

    package static func relative(_ path: String) -> String? {
        guard path.contains("\\"), path.rangeOfCharacter(from: relativeExclusions) == nil else { return nil }
        let components = path.split(separator: "\\", omittingEmptySubsequences: false)
        let isAnchored = components.first.map { $0 == "." || $0 == ".." || $0 == "~" } ?? false
        for (index, component) in components.enumerated() {
            guard let first = component.first, !first.isWhitespace, !isRegistryRoot(component) else { return nil }
            guard index > 0 else { continue }
            if first == ".", !isAnchored { return nil }
            if escapeLetters.contains(first), component.dropFirst().first.map({ $0 == "." }) ?? true { return nil }
        }
        return components.joined(separator: "/")
    }

    private static let relativeExclusions = CharacterSet(charactersIn: "/:%+^")
    private static let escapeLetters: Set<Character> = ["b", "B", "d", "D", "n", "r", "s", "S", "t", "w", "W"]

    private static func isRegistryRoot(_ component: Substring) -> Bool {
        let name = component.uppercased()
        return name.hasPrefix("HKEY_") || ["HKLM", "HKCU", "HKCR", "HKU", "HKCC"].contains(name)
    }
}
