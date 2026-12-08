import Foundation
import HeelerCore

package struct FileDiffPreparedDocument: Sendable {
    package enum Row: Identifiable, Sendable {
        package enum ID: Hashable, Sendable {
            case file(Int)
            case hunk(Int)
            case line(Int)
        }

        case file(DiffFile)
        case hunk(DiffHunk, unchangedBefore: Int?)
        case line(DiffLine)
        case pair(SideBySideRow)

        package var id: ID {
            switch self {
            case .file(let file): .file(file.id)
            case .hunk(let hunk, _): .hunk(hunk.id)
            case .line(let line): .line(line.id)
            case .pair(let pair): .line(pair.id)
            }
        }
        package var lineID: Int? {
            switch self {
            case .line(let line): line.id
            case .pair(let pair): pair.id
            case .file, .hunk: nil
            }
        }
    }

    package let rows: [Row]
    package let pairedRows: [Row]
    package let pairRowIDByLineID: [Int: Int]
    package let unifiedOrderByID: [Row.ID: Int]
    package let pairedOrderByID: [Row.ID: Int]
    package let unifiedLastLineID: Row.ID?
    package let pairedLastLineID: Row.ID?
    package let wordChanges: [Int: [Range<Int>]]
    package let numberDigits: Int
    package let includesSideBySide: Bool

    package nonisolated init(patch: FilePatch, includesSideBySide: Bool = true) {
        var rows: [Row] = []
        var maximumNumber = 1
        var wordChanges: [Int: [Range<Int>]] = [:]
        var paired: [Row] = []
        var lineMap: [Int: Int] = [:]
        var unifiedOrder: [Row.ID: Int] = [:]
        var pairedOrder: [Row.ID: Int] = [:]
        var unifiedLastLine: Row.ID?
        var pairedLastLine: Row.ID?
        for file in patch.files {
            let fileRow = Row.file(file)
            unifiedOrder[fileRow.id] = rows.count
            rows.append(fileRow)
            if includesSideBySide {
                pairedOrder[fileRow.id] = paired.count
                paired.append(fileRow)
            }
            for (index, hunk) in file.hunks.enumerated() {
                let unchangedBefore = file.unchangedLinesBefore(hunkAt: index)
                let hunkRow = Row.hunk(hunk, unchangedBefore: unchangedBefore)
                unifiedOrder[hunkRow.id] = rows.count
                rows.append(hunkRow)
                if includesSideBySide {
                    pairedOrder[hunkRow.id] = paired.count
                    paired.append(hunkRow)
                }
                wordChanges.merge(DiffWordChanges.ranges(in: hunk)) { _, new in new }
                for line in hunk.lines {
                    let lineRow = Row.line(line)
                    unifiedOrder[lineRow.id] = rows.count
                    rows.append(lineRow)
                    unifiedLastLine = lineRow.id
                    maximumNumber = max(maximumNumber, max(line.oldNumber ?? 0, line.newNumber ?? 0))
                }
                if includesSideBySide {
                    for side in SideBySideDiff.rows(for: hunk) {
                        let pairRow = Row.pair(side)
                        pairedOrder[pairRow.id] = paired.count
                        paired.append(pairRow)
                        pairedLastLine = pairRow.id
                        if let left = side.left { lineMap[left.id] = side.id }
                        if let right = side.right { lineMap[right.id] = side.id }
                    }
                }
            }
        }
        self.rows = rows
        self.wordChanges = wordChanges
        self.numberDigits = String(maximumNumber).count
        self.pairedRows = paired
        self.pairRowIDByLineID = lineMap
        self.unifiedOrderByID = unifiedOrder
        self.pairedOrderByID = pairedOrder
        self.unifiedLastLineID = unifiedLastLine
        self.pairedLastLineID = pairedLastLine
        self.includesSideBySide = includesSideBySide
    }
}

