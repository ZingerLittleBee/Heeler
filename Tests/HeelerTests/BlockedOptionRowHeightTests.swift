import SwiftUI
import Testing
import UIKit

@testable import Heeler

@MainActor
@Suite("Blocked card answer rows")
struct BlockedOptionRowHeightTests {
    private struct Answers: View {
        var body: some View {
            BlockedOptionGroup {
                BlockedOptionRow(
                    label: "Yes, and don't ask again for: ssh *",
                    emphasis: .caution("Saves a rule, so this isn't asked again."), action: {})
                BlockedOptionRow(
                    label: "Yes, and switch to auto mode", detail: "auto mode handles these prompts for you",
                    emphasis: .caution("Switches the permission mode."), action: {}
                )
                .divided(true)
                BlockedOptionRow(label: "Yes", action: {})
                    .divided(true)
            }
        }
    }

    private func height(proposing proposed: CGFloat?) throws -> CGFloat {
        let renderer = ImageRenderer(content: Answers())
        renderer.scale = 1
        renderer.proposedSize = ProposedViewSize(width: 354, height: proposed)
        return try #require(renderer.uiImage).size.height
    }

    @Test("A list of answers is as tall as their text when nothing squeezes it")
    func naturalHeight() throws {
        #expect(try height(proposing: nil) > 160)
    }

    @Test("A list of answers keeps the height of its text when the room offered is short")
    func shortRoom() throws {
        #expect(try height(proposing: 100) == height(proposing: nil))
    }
}
