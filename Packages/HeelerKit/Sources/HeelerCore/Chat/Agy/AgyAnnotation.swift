import Foundation

package struct AgyAnnotation: Equatable, Sendable {
    package static let maximumAnnotationBytes = 16 * 1024

    package var title: String?
    package var sideQuestionCascadeIDs: [String]
    package var sideQuestionTitles: [String: String]

    package init(
        title: String? = nil,
        sideQuestionCascadeIDs: [String] = [],
        sideQuestionTitles: [String: String] = [:]
    ) {
        self.title = title
        self.sideQuestionCascadeIDs = sideQuestionCascadeIDs
        self.sideQuestionTitles = sideQuestionTitles
    }

    package static func sanitize(_ raw: String) -> String? {
        var normalized = ""
        normalized.reserveCapacity(raw.count)
        let forbidden = CharacterSet.controlCharacters.union(.newlines)
        for scalar in raw.unicodeScalars {
            if scalar == "\r" || scalar == "\n" || scalar == "\t" {
                normalized.append(" ")
            } else if !forbidden.contains(scalar) {
                normalized.unicodeScalars.append(scalar)
            }
        }
        let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    package static func parse(_ data: Data) -> AgyAnnotation? {
        guard data.count <= maximumAnnotationBytes else { return nil }
        var parser = PrototextParser(bytes: Array(data))
        return parser.parseAnnotation(includeSideQuestions: true)
    }

    package static func parseTitle(_ data: Data) -> String? {
        guard data.count <= maximumAnnotationBytes else { return nil }
        var parser = PrototextParser(bytes: Array(data))
        return parser.parseAnnotation(includeSideQuestions: false)?.title
    }

    fileprivate static func canonicalUUID(_ text: String) -> String? {
        guard text.utf8.count == 36, let uuid = UUID(uuidString: text) else { return nil }
        return uuid.uuidString.lowercased()
    }
}

private extension AgyAnnotation {
    struct PrototextParser {
        let bytes: [UInt8]
        var index = 0

        mutating func parseAnnotation(includeSideQuestions: Bool) -> AgyAnnotation? {
            var foundTitle: String?
            var sideQuestionIDs: [String] = []
            var seenSideQuestionIDs: Set<String> = []
            var sideQuestionTitles: [String: String] = [:]

            while true {
                skipTrivia()
                if index >= bytes.count {
                    return AgyAnnotation(
                        title: foundTitle.flatMap(sanitize),
                        sideQuestionCascadeIDs: sideQuestionIDs,
                        sideQuestionTitles: sideQuestionTitles)
                }
                guard let fieldName = readFieldName() else { return nil }
                skipTrivia()
                guard index < bytes.count else { return nil }

                if bytes[index] == 0x7B || bytes[index] == 0x3C {
                    if includeSideQuestions, fieldName == "side_question_titles" {
                        guard parseSideQuestionTitleEntry(into: &sideQuestionTitles) else { return nil }
                    } else if fieldName == "title" || (includeSideQuestions && fieldName == "side_question_cascade_ids") {
                        return nil
                    } else {
                        guard skipBalancedBlock() else { return nil }
                    }
                } else if bytes[index] == 0x3A {
                    index += 1
                    skipTrivia()
                    guard index < bytes.count else { return nil }
                    let byte = bytes[index]
                    switch fieldName {
                    case "title":
                        guard byte == 0x22 || byte == 0x27,
                            let decoded = readStringValue()
                        else { return nil }
                        foundTitle = decoded
                    case "side_question_cascade_ids" where includeSideQuestions:
                        if byte == 0x5B {
                            guard parseStringList(into: &sideQuestionIDs, seen: &seenSideQuestionIDs) else {
                                return nil
                            }
                        } else if byte == 0x22 || byte == 0x27 {
                            guard let decoded = readStringValue(),
                                let canonical = canonicalUUID(decoded)
                            else { return nil }
                            if seenSideQuestionIDs.insert(canonical).inserted {
                                sideQuestionIDs.append(canonical)
                            }
                        } else {
                            return nil
                        }
                    case "side_question_titles" where includeSideQuestions:
                        if byte == 0x5B {
                            guard parseSideQuestionTitleList(into: &sideQuestionTitles) else { return nil }
                        } else if byte == 0x7B || byte == 0x3C {
                            guard parseSideQuestionTitleEntry(into: &sideQuestionTitles) else { return nil }
                        } else {
                            return nil
                        }
                    default:
                        guard skipFieldValue() else { return nil }
                    }
                } else {
                    return nil
                }

                skipTrivia()
                if index < bytes.count, bytes[index] == 0x2C || bytes[index] == 0x3B {
                    index += 1
                }
            }
        }

        private mutating func parseStringList(
            into ids: inout [String], seen: inout Set<String>
        ) -> Bool {
            guard index < bytes.count, bytes[index] == 0x5B else { return false }
            index += 1
            skipTrivia()
            if index < bytes.count, bytes[index] == 0x5D {
                index += 1
                return true
            }
            while true {
                skipTrivia()
                guard index < bytes.count, bytes[index] == 0x22 || bytes[index] == 0x27,
                    let decoded = readStringValue(),
                    let canonical = canonicalUUID(decoded)
                else { return false }
                if seen.insert(canonical).inserted {
                    ids.append(canonical)
                }
                skipTrivia()
                guard index < bytes.count else { return false }
                if bytes[index] == 0x2C {
                    index += 1
                    continue
                }
                if bytes[index] == 0x5D {
                    index += 1
                    return true
                }
                return false
            }
        }

        private mutating func parseSideQuestionTitleList(into titles: inout [String: String]) -> Bool {
            guard index < bytes.count, bytes[index] == 0x5B else { return false }
            index += 1
            skipTrivia()
            if index < bytes.count, bytes[index] == 0x5D {
                index += 1
                return true
            }
            while true {
                skipTrivia()
                guard index < bytes.count, bytes[index] == 0x7B || bytes[index] == 0x3C,
                    parseSideQuestionTitleEntry(into: &titles)
                else { return false }
                skipTrivia()
                guard index < bytes.count else { return false }
                if bytes[index] == 0x2C {
                    index += 1
                    continue
                }
                if bytes[index] == 0x5D {
                    index += 1
                    return true
                }
                return false
            }
        }

        private mutating func parseSideQuestionTitleEntry(into titles: inout [String: String]) -> Bool {
            guard index < bytes.count, bytes[index] == 0x7B || bytes[index] == 0x3C else { return false }
            let closing: UInt8 = bytes[index] == 0x7B ? 0x7D : 0x3E
            index += 1

            var key: String?
            var rawValue: String?

            while true {
                skipTrivia()
                guard index < bytes.count else { return false }
                if bytes[index] == closing {
                    index += 1
                    guard let key else { return false }
                    if let rawValue, let sanitized = sanitize(rawValue) {
                        titles[key] = sanitized
                    } else {
                        titles.removeValue(forKey: key)
                    }
                    return true
                }
                guard let fieldName = readFieldName() else { return false }
                skipTrivia()
                guard index < bytes.count else { return false }

                if bytes[index] == 0x7B || bytes[index] == 0x3C {
                    guard fieldName != "key", fieldName != "value", skipBalancedBlock() else { return false }
                } else if bytes[index] == 0x3A {
                    index += 1
                    skipTrivia()
                    guard index < bytes.count else { return false }
                    let byte = bytes[index]
                    switch fieldName {
                    case "key":
                        guard byte == 0x22 || byte == 0x27,
                            let decoded = readStringValue(),
                            let canonical = canonicalUUID(decoded)
                        else { return false }
                        key = canonical
                    case "value":
                        guard byte == 0x22 || byte == 0x27,
                            let decoded = readStringValue()
                        else { return false }
                        rawValue = decoded
                    default:
                        guard skipFieldValue() else { return false }
                    }
                } else {
                    return false
                }

                skipTrivia()
                if index < bytes.count, bytes[index] == 0x2C || bytes[index] == 0x3B {
                    index += 1
                }
            }
        }

        private mutating func readStringValue() -> String? {
            var buffer: [UInt8]? = []
            guard readAdjacentStringLiterals(into: &buffer), let buffer else { return nil }
            return String(bytes: buffer, encoding: .utf8)
        }

        private mutating func skipFieldValue() -> Bool {
            let byte = bytes[index]
            if byte == 0x7B || byte == 0x3C {
                return skipBalancedBlock()
            } else if byte == 0x5B {
                return skipBalancedList()
            } else if byte == 0x22 || byte == 0x27 {
                var ignored: [UInt8]?
                return readAdjacentStringLiterals(into: &ignored)
            } else {
                return skipScalarToken()
            }
        }

        private mutating func skipTrivia() {
            while index < bytes.count {
                let byte = bytes[index]
                if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0B
                    || byte == 0x0C
                {
                    index += 1
                } else if byte == 0x23 {
                    index += 1
                    while index < bytes.count, bytes[index] != 0x0A {
                        index += 1
                    }
                } else {
                    break
                }
            }
        }

        private mutating func readFieldName() -> String? {
            if bytes[index] == 0x5B {
                guard skipBalancedList() else { return nil }
                return ""
            }
            guard isIdentifierStart(bytes[index]) else { return nil }
            let start = index
            index += 1
            while index < bytes.count, isIdentifierContinue(bytes[index]) {
                index += 1
            }
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }

        private mutating func skipBalancedBlock() -> Bool {
            let open = bytes[index]
            let expectedClose: UInt8 = open == 0x7B ? 0x7D : 0x3E
            return skipBalanced(opening: open, closing: expectedClose)
        }

        private mutating func skipBalancedList() -> Bool {
            skipBalanced(opening: 0x5B, closing: 0x5D)
        }

        private mutating func skipBalanced(opening: UInt8, closing: UInt8) -> Bool {
            guard index < bytes.count, bytes[index] == opening else { return false }
            var stack: [UInt8] = [closing]
            index += 1
            while index < bytes.count {
                let byte = bytes[index]
                if byte == 0x22 || byte == 0x27 {
                    var ignored: [UInt8]?
                    guard consumeStringLiteral(into: &ignored) else { return false }
                } else if byte == 0x23 {
                    index += 1
                    while index < bytes.count, bytes[index] != 0x0A {
                        index += 1
                    }
                } else if byte == 0x7B {
                    stack.append(0x7D)
                    index += 1
                } else if byte == 0x3C {
                    stack.append(0x3E)
                    index += 1
                } else if byte == 0x5B {
                    stack.append(0x5D)
                    index += 1
                } else if byte == 0x7D || byte == 0x3E || byte == 0x5D {
                    guard let top = stack.popLast(), top == byte else { return false }
                    index += 1
                    if stack.isEmpty { return true }
                } else {
                    index += 1
                }
            }
            return false
        }

        private mutating func readAdjacentStringLiterals(into buffer: inout [UInt8]?) -> Bool {
            guard index < bytes.count, bytes[index] == 0x22 || bytes[index] == 0x27 else {
                return false
            }
            while index < bytes.count, bytes[index] == 0x22 || bytes[index] == 0x27 {
                guard consumeStringLiteral(into: &buffer) else { return false }
                let checkpoint = index
                skipTrivia()
                if index >= bytes.count || (bytes[index] != 0x22 && bytes[index] != 0x27) {
                    index = checkpoint
                    break
                }
            }
            return true
        }

        private mutating func consumeStringLiteral(into buffer: inout [UInt8]?) -> Bool {
            guard index < bytes.count else { return false }
            let quote = bytes[index]
            index += 1
            while index < bytes.count {
                let byte = bytes[index]
                if byte == quote {
                    index += 1
                    return true
                }
                if byte == 0x0A || byte == 0x0D || byte == 0x00 {
                    return false
                }
                if byte == 0x5C {
                    guard parseEscape(into: &buffer) else { return false }
                } else {
                    buffer?.append(byte)
                    index += 1
                }
            }
            return false
        }

        private mutating func parseEscape(into buffer: inout [UInt8]?) -> Bool {
            index += 1
            guard index < bytes.count else { return false }
            let escaped = bytes[index]
            switch escaped {
            case 0x61: buffer?.append(0x07); index += 1; return true
            case 0x62: buffer?.append(0x08); index += 1; return true
            case 0x66: buffer?.append(0x0C); index += 1; return true
            case 0x6E: buffer?.append(0x0A); index += 1; return true
            case 0x72: buffer?.append(0x0D); index += 1; return true
            case 0x74: buffer?.append(0x09); index += 1; return true
            case 0x76: buffer?.append(0x0B); index += 1; return true
            case 0x5C: buffer?.append(0x5C); index += 1; return true
            case 0x27: buffer?.append(0x27); index += 1; return true
            case 0x22: buffer?.append(0x22); index += 1; return true
            case 0x3F: buffer?.append(0x3F); index += 1; return true
            case 0x30...0x37:
                var value = 0
                var count = 0
                while index < bytes.count, count < 3, (0x30...0x37).contains(bytes[index]) {
                    value = (value * 8) + Int(bytes[index] - 0x30)
                    index += 1
                    count += 1
                }
                guard value <= 0xFF else { return false }
                buffer?.append(UInt8(value))
                return true
            case 0x78:
                index += 1
                guard let value = readHex(minDigits: 1, maxDigits: 2) else { return false }
                buffer?.append(UInt8(value))
                return true
            case 0x75:
                index += 1
                guard let codeUnit = readHex(exactDigits: 4) else { return false }
                if (0xD800...0xDBFF).contains(codeUnit) {
                    guard index + 1 < bytes.count, bytes[index] == 0x5C, bytes[index + 1] == 0x75 else {
                        return false
                    }
                    index += 2
                    guard let lowUnit = readHex(exactDigits: 4), (0xDC00...0xDFFF).contains(lowUnit) else {
                        return false
                    }
                    let combined = 0x10000 + ((codeUnit - 0xD800) << 10) + (lowUnit - 0xDC00)
                    guard let scalar = UnicodeScalar(combined) else { return false }
                    buffer?.append(contentsOf: String(scalar).utf8)
                    return true
                }
                guard let scalar = UnicodeScalar(codeUnit) else { return false }
                buffer?.append(contentsOf: String(scalar).utf8)
                return true
            case 0x55:
                index += 1
                guard let value = readHex(exactDigits: 8), let scalar = UnicodeScalar(value) else {
                    return false
                }
                buffer?.append(contentsOf: String(scalar).utf8)
                return true
            default:
                return false
            }
        }

        private mutating func readHex(exactDigits count: Int) -> UInt32? {
            readHex(minDigits: count, maxDigits: count)
        }

        private mutating func readHex(minDigits: Int, maxDigits: Int) -> UInt32? {
            var value: UInt32 = 0
            var digits = 0
            while index < bytes.count, digits < maxDigits, let digit = hexValue(bytes[index]) {
                value = (value << 4) | digit
                index += 1
                digits += 1
            }
            guard digits >= minDigits else { return nil }
            return value
        }

        private mutating func skipScalarToken() -> Bool {
            let start = index
            while index < bytes.count, isScalarByte(bytes[index]) {
                index += 1
            }
            return index > start
        }

        private func isIdentifierStart(_ byte: UInt8) -> Bool {
            (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || byte == 0x5F
        }

        private func isIdentifierContinue(_ byte: UInt8) -> Bool {
            isIdentifierStart(byte) || (0x30...0x39).contains(byte)
        }

        private func isScalarByte(_ byte: UInt8) -> Bool {
            isIdentifierContinue(byte) || byte == 0x2E || byte == 0x2B || byte == 0x2D
        }

        private func hexValue(_ byte: UInt8) -> UInt32? {
            switch byte {
            case 0x30...0x39: UInt32(byte - 0x30)
            case 0x41...0x46: UInt32(byte - 0x41 + 10)
            case 0x61...0x66: UInt32(byte - 0x61 + 10)
            default: nil
            }
        }
    }
}
