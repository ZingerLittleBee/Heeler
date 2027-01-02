import CoreGraphics
import Testing

@testable import Heeler

@MainActor
@Suite("Agent Detail header layout")
struct AgentDetailHeaderLayoutTests {
    @Test(arguments: [CGFloat(0), CGFloat(59), CGFloat(75)])
    func floatingHeaderReservesClearanceBelowFloatingControls(baseTopInset: CGFloat) {
        let headerTop = AgentDetailHeader.top(outputTop: baseTopInset, barRow: nil)
        let terminalTop = AgentDetailHeader.terminalTopInset(
            baseTopInset: baseTopInset, barRow: nil, controlPlacement: .floating)

        #expect(headerTop == baseTopInset + AgentDetailHeader.floatingPadding)
        #expect(
            terminalTop
                == headerTop + AgentDetailHeader.controlSize + AgentDetailHeader.floatingPadding)
        #expect(terminalTop >= headerTop + AgentDetailHeader.controlSize)
    }

    @Test func shallowBarRowResolvesFloatingAndReservesClearance() {
        let shallowBar = NavigationBarBand(top: 24, bottom: 50)
        let placement = AgentDetailHeaderControlPlacement(
            headerSharesBar: AgentDetailHeader.levelsWithBar(shallowBar),
            usesVerticalToolbar: false)

        #expect(placement == .floating)
        #expect(
            AgentDetailHeader.terminalTopInset(
                baseTopInset: 59, barRow: shallowBar, controlPlacement: placement)
                == 59 + AgentDetailHeader.floatingPadding + AgentDetailHeader.controlSize
                    + AgentDetailHeader.floatingPadding)
    }

    @Test func horizontalToolbarKeepsBaseTopInset() {
        let barRow = NavigationBarBand(top: 24, bottom: 74)
        let placement = AgentDetailHeaderControlPlacement(
            headerSharesBar: AgentDetailHeader.levelsWithBar(barRow),
            usesVerticalToolbar: false)

        #expect(placement == .horizontalToolbar)
        #expect(
            AgentDetailHeader.terminalTopInset(
                baseTopInset: barRow.bottom, barRow: barRow, controlPlacement: placement)
                == barRow.bottom)
        #expect(
            AgentDetailHeader.terminalTopInset(
                baseTopInset: barRow.top, barRow: barRow, controlPlacement: placement)
                == barRow.top)
    }

    @Test func verticalToolbarKeepsBaseTopInset() {
        let placement = AgentDetailHeaderControlPlacement(
            headerSharesBar: false, usesVerticalToolbar: true)

        #expect(placement == .verticalToolbar)
        #expect(
            AgentDetailHeader.terminalTopInset(
                baseTopInset: 59, barRow: nil, controlPlacement: placement) == 59)
    }
}
