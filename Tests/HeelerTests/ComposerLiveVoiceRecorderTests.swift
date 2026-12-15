import Foundation
import SwiftUI
import Testing
import UIKit

@testable import Heeler

@MainActor
@Suite("Composer live voice recorder")
struct ComposerLiveVoiceRecorderTests {
    private func rendered(
        draft: String,
        selection: NSRange,
        heard: VoiceHeard
    ) -> String {
        String(
            ComposerLiveVoiceRecorder.attributedDraft(
                draft: draft,
                selection: selection,
                heard: heard,
                caret: AttributedString("|")
            ).characters
        )
    }

    @Test func attributedDraftSplitsAtCaretAndAvoidsDuplicateSpaces() {
        #expect(
            rendered(
                draft: "fix. Then commit",
                selection: NSRange(location: 4, length: 0),
                heard: VoiceHeard(settled: "the ", revising: "use")
            ) == "fix. the use| Then commit"
        )
        #expect(
            rendered(
                draft: "fix. Then commit",
                selection: NSRange(location: 5, length: 0),
                heard: VoiceHeard(settled: "the", revising: "")
            ) == "fix. the| Then commit"
        )
        #expect(
            rendered(
                draft: "fix. Then commit",
                selection: NSRange(location: 4, length: 0),
                heard: VoiceHeard(settled: "the ", revising: "")
            ) == "fix. the | Then commit"
        )
        #expect(
            rendered(
                draft: "fix.",
                selection: NSRange(location: 4, length: 0),
                heard: VoiceHeard(settled: "the ", revising: "")
            ) == "fix. the |"
        )
        #expect(
            rendered(
                draft: "fix.Then",
                selection: NSRange(location: 4, length: 0),
                heard: VoiceHeard(settled: " hello", revising: "")
            ) == "fix. hello| Then"
        )
        #expect(
            rendered(
                draft: "fix. Then commit",
                selection: NSRange(location: 5, length: 4),
                heard: VoiceHeard(settled: "now", revising: "")
            ) == "fix. now| commit"
        )
        #expect(
            rendered(
                draft: "fix.",
                selection: NSRange(location: NSNotFound, length: 3),
                heard: VoiceHeard(settled: "more", revising: "")
            ) == "fix. more|"
        )
        #expect(
            rendered(
                draft: "fix. Then commit",
                selection: NSRange(location: 4, length: 0),
                heard: VoiceHeard()
            ) == "fix.| Then commit"
        )
    }

    @Test func textViewCaretSurvivesLiveRecorderOverlayUpdates() {
        let textView = AgentComposerUITextView(frame: CGRect(x: 0, y: 0, width: 320, height: 60))
        textView.text = "fix. Then commit"
        textView.selectedRange = NSRange(location: 4, length: 0)

        textView.updateVisuallyHidden(true)
        #expect(textView.selectedRange == NSRange(location: 4, length: 0))

        textView.updateVisuallyHidden(false)
        #expect(textView.selectedRange == NSRange(location: 4, length: 0))

        textView.text = "fix. Look at the useEffect hook. Then commit"
        textView.selectedRange = NSRange(location: 32, length: 0)
        #expect(textView.selectedRange == NSRange(location: 32, length: 0))

        textView.updateLineLimit(1)
        textView.updateVisuallyHidden(true)
        textView.updateLineLimit(5)
        textView.updateVisuallyHidden(false)
        #expect(textView.selectedRange == NSRange(location: 32, length: 0))
    }
}
