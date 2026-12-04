import Foundation

package struct TerminalPasswordPrompt: Equatable, Sendable {
    package let line: String

    package static let maximumLength = 160

    package static let passwordWords = [
        "password", "passphrase", "passcode", "passwort", "mot de passe",
        "contraseña", "senha", "пароль", "密码", "密碼", "口令", "パスワード",
        "비밀번호", "암호",
    ]

    package init?(viewport text: String) {
        guard let lastLine = Self.lastNonEmptyLine(of: text), Self.asksForPassword(lastLine) else {
            return nil
        }
        line = lastLine
    }

    package static func textLines(of viewport: String) -> [String] {
        viewport
            .split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)
            .map { trimHorizontalWhitespace($0) }
            .filter { !$0.isEmpty }
    }

    package static func asksForPassword(_ line: String) -> Bool {
        guard line.hasSuffix(":") || line.hasSuffix("："), line.count <= maximumLength else {
            return false
        }
        let lowercased = line.lowercased()
        return passwordWords.contains { lowercased.contains($0) }
            || containsWholeWordPIN(in: lowercased)
    }

    private static func lastNonEmptyLine(of viewport: String) -> String? {
        var lineEnd = viewport.endIndex
        while lineEnd > viewport.startIndex {
            while lineEnd > viewport.startIndex {
                let previous = viewport.index(before: lineEnd)
                if viewport[previous].isNewline {
                    lineEnd = previous
                } else {
                    break
                }
            }
            guard lineEnd > viewport.startIndex else { return nil }
            var lineStart = lineEnd
            while lineStart > viewport.startIndex {
                let previous = viewport.index(before: lineStart)
                if viewport[previous].isNewline {
                    break
                }
                lineStart = previous
            }
            let trimmed = trimHorizontalWhitespace(viewport[lineStart..<lineEnd])
            if !trimmed.isEmpty {
                return trimmed
            }
            lineEnd = lineStart
        }
        return nil
    }

    private static func isHorizontalWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 0x20 || scalar.value == 0x09
            || (scalar.value >= 0xA0 && CharacterSet.whitespaces.contains(scalar))
    }

    private static func trimHorizontalWhitespace(_ slice: Substring) -> String {
        let scalars = slice.unicodeScalars
        var start = scalars.startIndex
        let end = scalars.endIndex
        while start < end && isHorizontalWhitespace(scalars[start]) {
            start = scalars.index(after: start)
        }
        var stop = end
        while stop > start {
            let previous = scalars.index(before: stop)
            if isHorizontalWhitespace(scalars[previous]) {
                stop = previous
            } else {
                break
            }
        }
        return String(scalars[start..<stop])
    }

    private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        if (value >= 0x61 && value <= 0x7A)
            || (value >= 0x30 && value <= 0x39)
            || value == 0x5F
            || (value >= 0x41 && value <= 0x5A)
        {
            return true
        }
        if value < 0x80 {
            return false
        }
        if scalar.properties.isAlphabetic {
            return true
        }
        switch scalar.properties.generalCategory {
        case .decimalNumber, .nonspacingMark, .spacingMark, .enclosingMark, .connectorPunctuation:
            return true
        default:
            return false
        }
    }

    private static func containsWholeWordPIN(in lowercased: String) -> Bool {
        let scalars = lowercased.unicodeScalars
        var index = scalars.startIndex
        let end = scalars.endIndex
        while index < end {
            if scalars[index].value == 0x70 {
                let i1 = scalars.index(after: index)
                if i1 < end, scalars[i1].value == 0x69 {
                    let i2 = scalars.index(after: i1)
                    if i2 < end, scalars[i2].value == 0x6E {
                        let beforeOK = index == scalars.startIndex
                            || !isWordScalar(scalars[scalars.index(before: index)])
                        let afterIndex = scalars.index(after: i2)
                        let afterOK = afterIndex == end || !isWordScalar(scalars[afterIndex])
                        if beforeOK && afterOK {
                            return true
                        }
                    }
                }
            }
            index = scalars.index(after: index)
        }
        return false
    }
}
