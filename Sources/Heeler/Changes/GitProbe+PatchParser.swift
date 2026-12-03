import Foundation

private enum PatchMarker {
    static let diffGit = Data("diff --git ".utf8)
    static let noNewline = Data("\\ No newline at end of file".utf8)
    static let hunkStart = Data("@@ -".utf8)
    static let hunkClose = Data(" @@".utf8)
    static let headerSeparators = [Data(" b/".utf8), Data(" \"b/".utf8)]
    static let devNull = Data("/dev/null".utf8)
    static let prefixA = Data("a/".utf8)
    static let prefixB = Data("b/".utf8)
    static let oldFile = Data("--- ".utf8)
    static let newFile = Data("+++ ".utf8)
    static let renameFrom = Data("rename from ".utf8)
    static let renameTo = Data("rename to ".utf8)
    static let oldMode = Data("old mode ".utf8)
    static let newMode = Data("new mode ".utf8)
    static let newFileMode = Data("new file mode ".utf8)
    static let deletedFileMode = Data("deleted file mode ".utf8)
    static let binaryFiles = Data("Binary files ".utf8)
    static let gitBinaryPatch = Data("GIT binary patch".utf8)
}

extension GitProbe {
    static func parsePatchFiles(_ body: Data, isTruncated: Bool) -> [DiffFile] {
        var files: [DiffFile] = []
        var current: PatchFileBuilder?
        var nextHunkID = 0
        var nextLineID = 0
        for bytes in body.split(separator: 0x0A, omittingEmptySubsequences: false) {
            var line = bytes
            if line.last == 0x0D { line = line.dropLast() }
            let first = line.first
            if first == UInt8(ascii: "d"), line.starts(with: PatchMarker.diffGit) {
                if let current { files.append(current.document(id: files.count)) }
                let paths = patchHeaderPaths(line.dropFirst(PatchMarker.diffGit.count))
                current = PatchFileBuilder(oldPath: paths.0, newPath: paths.1)
                continue
            }
            guard current != nil else { continue }
            if first == UInt8(ascii: "@"), let hunk = patchHunk(line, id: nextHunkID) {
                current?.begin(hunk)
                nextHunkID += 1
                continue
            }
            if first == UInt8(ascii: "\\"), line.elementsEqual(PatchMarker.noNewline) {
                current?.markMissingNewline()
                continue
            }
            if current?.append(line, id: nextLineID) == true {
                nextLineID += 1
                continue
            }
            current?.readMetadata(line)
        }
        if let current {
            files.append(current.document(id: files.count, isComplete: !isTruncated))
        }
        return files
    }

    private static func patchHunk(_ line: Data.SubSequence, id: Int) -> DiffHunk? {
        guard line.starts(with: PatchMarker.hunkStart) else { return nil }
        let searchStart = line.index(line.startIndex, offsetBy: 3)
        guard let close = line.range(of: PatchMarker.hunkClose, in: searchStart..<line.endIndex)
        else { return nil }
        let ranges = line[searchStart..<close.lowerBound].split(separator: 0x20)
        guard ranges.count == 2,
            ranges[0].first == UInt8(ascii: "-"), ranges[1].first == UInt8(ascii: "+"),
            let old = patchRange(ranges[0].dropFirst()),
            let new = patchRange(ranges[1].dropFirst())
        else { return nil }
        var section = line[close.upperBound...]
        if section.first == 0x20 { section = section.dropFirst() }
        return DiffHunk(
            id: id, oldStart: old.0, oldCount: old.1, newStart: new.0, newCount: new.1,
            section: String(decoding: section, as: UTF8.self), lines: [])
    }

    private static func patchRange(_ bytes: Data.SubSequence) -> (Int, Int)? {
        let parts = bytes.split(separator: UInt8(ascii: ","), omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2,
            let start = Int(String(decoding: parts[0], as: UTF8.self)), start >= 0
        else { return nil }
        let count = parts.count == 1 ? 1 : Int(String(decoding: parts[1], as: UTF8.self))
        guard let count, count >= 0, start <= Int.max - count else { return nil }
        return (start, count)
    }

    private static func patchHeaderPaths(_ bytes: Data.SubSequence) -> (Data?, Data?) {
        if bytes.first == UInt8(ascii: "\"") {
            let old = patchUnquote(bytes)
            let remainder = bytes.dropFirst(old.consumed).drop(while: { $0 == 0x20 })
            return (patchPath(old.bytes), patchPath(patchUnquote(remainder).bytes))
        }
        var candidates: [(Data?, Data?)] = []
        for separator in PatchMarker.headerSeparators {
            var start = bytes.startIndex
            while start < bytes.endIndex,
                let split = bytes.range(of: separator, in: start..<bytes.endIndex)
            {
                let old = patchPath(bytes[bytes.startIndex..<split.lowerBound])
                let newStart = bytes.index(after: split.lowerBound)
                let new = patchPath(patchUnquote(bytes[newStart...]).bytes)
                if old == new { return (old, new) }
                candidates.append((old, new))
                start = split.upperBound
            }
        }
        return candidates.first ?? (nil, nil)
    }

    fileprivate static func patchPath(_ bytes: Data.SubSequence) -> Data? {
        if bytes.elementsEqual(PatchMarker.devNull) { return nil }
        if bytes.starts(with: PatchMarker.prefixA) || bytes.starts(with: PatchMarker.prefixB) {
            return Data(bytes.dropFirst(2))
        }
        return Data(bytes)
    }

    fileprivate static func patchUnquote(_ data: Data.SubSequence) -> (bytes: Data, consumed: Int) {
        guard data.first == UInt8(ascii: "\"") else { return (Data(data), data.count) }
        let bytes = Array(data)
        var output = Data()
        var index = 1
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if byte == UInt8(ascii: "\"") { return (output, index) }
            guard byte == UInt8(ascii: "\\"), index < bytes.count else {
                output.append(byte)
                continue
            }
            let escape = bytes[index]
            index += 1
            if (0x30...0x37).contains(escape) {
                var value = Int(escape - 0x30)
                var digits = 1
                while digits < 3, index < bytes.count, (0x30...0x37).contains(bytes[index]) {
                    value = value * 8 + Int(bytes[index] - 0x30)
                    index += 1
                    digits += 1
                }
                output.append(UInt8(truncatingIfNeeded: value))
            } else {
                switch escape {
                case 0x61: output.append(0x07)
                case 0x62: output.append(0x08)
                case 0x74: output.append(0x09)
                case 0x6E: output.append(0x0A)
                case 0x76: output.append(0x0B)
                case 0x66: output.append(0x0C)
                case 0x72: output.append(0x0D)
                default: output.append(escape)
                }
            }
        }
        return (output, index)
    }
}

private struct PatchFileBuilder {
    var oldPath: Data?
    var newPath: Data?
    var hunks: [DiffHunk] = []
    var isBinary = false
    var isNew = false
    var isDeleted = false
    var isRename = false
    var oldMode: String?
    var newMode: String?
    var oldLine = 0
    var newLine = 0
    var oldRemaining = 0
    var newRemaining = 0

    mutating func begin(_ hunk: DiffHunk) {
        hunks.append(hunk)
        oldLine = hunk.oldStart
        newLine = hunk.newStart
        oldRemaining = hunk.oldCount
        newRemaining = hunk.newCount
    }

    mutating func append(_ bytes: Data.SubSequence, id: Int) -> Bool {
        guard !hunks.isEmpty else { return false }
        let kind: DiffLine.Kind
        let oldNumber: Int?
        let newNumber: Int?
        switch bytes.first {
        case UInt8(ascii: "+") where newRemaining > 0:
            kind = .added; oldNumber = nil; newNumber = newLine
            newLine += 1; newRemaining -= 1
        case UInt8(ascii: "-") where oldRemaining > 0:
            kind = .removed; oldNumber = oldLine; newNumber = nil
            oldLine += 1; oldRemaining -= 1
        case UInt8(ascii: " ") where oldRemaining > 0 && newRemaining > 0,
            nil where oldRemaining > 0 && newRemaining > 0:
            kind = .context; oldNumber = oldLine; newNumber = newLine
            oldLine += 1; oldRemaining -= 1
            newLine += 1; newRemaining -= 1
        default: return false
        }
        hunks[hunks.count - 1].lines.append(DiffLine(
            id: id, kind: kind, oldNumber: oldNumber, newNumber: newNumber,
            text: String(decoding: bytes.dropFirst(), as: UTF8.self)))
        return true
    }

    mutating func markMissingNewline() {
        guard let hunk = hunks.indices.last, let line = hunks[hunk].lines.indices.last else { return }
        hunks[hunk].lines[line].missingNewline = true
    }

    mutating func readMetadata(_ line: Data.SubSequence) {
        switch line.first {
        case UInt8(ascii: "-"):
            if line.starts(with: PatchMarker.oldFile) {
                var path = line.dropFirst(PatchMarker.oldFile.count)
                if path.last == 0x09 { path = path.dropLast() }
                oldPath = GitProbe.patchPath(GitProbe.patchUnquote(path).bytes)
            }
        case UInt8(ascii: "+"):
            if line.starts(with: PatchMarker.newFile) {
                var path = line.dropFirst(PatchMarker.newFile.count)
                if path.last == 0x09 { path = path.dropLast() }
                newPath = GitProbe.patchPath(GitProbe.patchUnquote(path).bytes)
            }
        case UInt8(ascii: "r"):
            if line.starts(with: PatchMarker.renameFrom) {
                oldPath = GitProbe.patchUnquote(line.dropFirst(PatchMarker.renameFrom.count)).bytes
                isRename = true
            } else if line.starts(with: PatchMarker.renameTo) {
                newPath = GitProbe.patchUnquote(line.dropFirst(PatchMarker.renameTo.count)).bytes
                isRename = true
            }
        case UInt8(ascii: "o"):
            if line.starts(with: PatchMarker.oldMode) {
                oldMode = String(decoding: line.dropFirst(PatchMarker.oldMode.count), as: UTF8.self)
            }
        case UInt8(ascii: "n"):
            if line.starts(with: PatchMarker.newMode) {
                newMode = String(decoding: line.dropFirst(PatchMarker.newMode.count), as: UTF8.self)
            } else if line.starts(with: PatchMarker.newFileMode) {
                oldPath = nil
                isNew = true
            }
        case UInt8(ascii: "d"):
            if line.starts(with: PatchMarker.deletedFileMode) {
                newPath = nil
                isDeleted = true
            }
        case UInt8(ascii: "B"):
            if line.starts(with: PatchMarker.binaryFiles) {
                isBinary = true
            }
        case UInt8(ascii: "G"):
            if line.elementsEqual(PatchMarker.gitBinaryPatch) {
                isBinary = true
            }
        default:
            break
        }
    }

    func document(id: Int, isComplete: Bool = true) -> DiffFile {
        var notes: [String] = []
        if isBinary { notes.append(String(localized: "Binary file.")) }
        if isRename, let oldPath, let newPath {
            let old = ChangedFile.displayText(oldPath)
            let new = ChangedFile.displayText(newPath)
            notes.append(String(localized: "Renamed from \(old) to \(new)."))
        }
        if let oldMode, let newMode {
            notes.append(String(localized: "File mode changed from \(oldMode) to \(newMode)."))
        }
        if isComplete && hunks.isEmpty && !isBinary {
            if isNew { notes.append(String(localized: "New empty file.")) }
            if isDeleted { notes.append(String(localized: "Deleted empty file.")) }
        }
        return DiffFile(
            id: id, oldPath: oldPath.map { String(decoding: $0, as: UTF8.self) },
            newPath: newPath.map { String(decoding: $0, as: UTF8.self) },
            summary: notes.isEmpty ? nil : notes.joined(separator: " "),
            isBinary: isBinary, hunks: hunks)
    }
}
