import Foundation
import SwiftUI
import HeelerCore

package struct TerminalSizeNotice: Equatable {
    package enum Phase: Equatable {
        case offered
        case taking
        case failed(String)
    }

    package var server: TerminalSizeReport.Grid
    package var phase: Phase

    package static func edge(forViewport viewport: String) -> VerticalEdge {
        var totalRows = 1
        var lastTextRow = -1
        var rowIndex = 0
        var hasNonWhitespace = false
        for character in viewport {
            if character == "\n" {
                if hasNonWhitespace { lastTextRow = rowIndex }
                rowIndex += 1
                totalRows += 1
                hasNonWhitespace = false
            } else if !hasNonWhitespace, !character.isWhitespace {
                hasNonWhitespace = true
            }
        }
        if hasNonWhitespace { lastTextRow = rowIndex }
        return lastTextRow < totalRows / 2 ? .bottom : .top
    }

    package init(
        server: TerminalSizeReport.Grid,
        phase: Phase
    ) {
        self.server = server
        self.phase = phase
    }
}

