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

    private static let shortWords = VoiceHeard(settled: "Please keep the ", revising: "header")
    private static let longWords = VoiceHeard(
        settled: String(repeating: "Please keep the invoice header taller and make the table rows compact. ", count: 6),
        revising: "then")

    private func liveWordsHeight(of heard: VoiceHeard, fillsHeight: Bool, inBoxOf height: CGFloat) async -> CGFloat {
        let host = UIHostingController(
            rootView: ComposerLiveVoiceText(
                draft: "", selection: NSRange(location: NSNotFound, length: 0), heard: heard,
                placeholder: nil, showsCaret: false, fillsHeight: fillsHeight))
        host.safeAreaRegions = []
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(400))
        host.view.layoutIfNeeded()
        return host.sizeThatFits(in: CGSize(width: 320, height: height)).height
    }

    @Test func liveWordsBoxKeepsItsHeightAsWordsArrive() async {
        let box: CGFloat = 90
        let empty = await liveWordsHeight(of: VoiceHeard(), fillsHeight: true, inBoxOf: box)
        let few = await liveWordsHeight(of: Self.shortWords, fillsHeight: true, inBoxOf: box)
        let many = await liveWordsHeight(of: Self.longWords, fillsHeight: true, inBoxOf: box)
        #expect(empty == box)
        #expect(few == box)
        #expect(many == box)
    }

    @Test func longWordsStayInsideTheBoxAndScroll() async {
        let box: CGFloat = 40
        let many = await liveWordsHeight(of: Self.longWords, fillsHeight: true, inBoxOf: box)
        #expect(many <= box)
    }

    @Test func theSideChatRecorderStillGrowsToItsPeak() async {
        let empty = await liveWordsHeight(of: VoiceHeard(), fillsHeight: false, inBoxOf: 90)
        let many = await liveWordsHeight(of: Self.longWords, fillsHeight: false, inBoxOf: 90)
        #expect(many > empty)
    }
}
