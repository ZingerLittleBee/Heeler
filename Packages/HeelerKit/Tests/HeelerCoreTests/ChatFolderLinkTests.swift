import Foundation
import Testing

@testable import HeelerCore

@Suite("Chat folder links")
struct ChatFolderLinkTests {
    private func filePaths(in text: String) -> [String] {
        var content = AttributedString()
        ChatImageLink.append(text, attributes: AttributeContainer(), to: &content)
        return content.runs.compactMap { $0[ChatFileLink.self] }
    }

    private func shown(in text: String) -> [String] {
        var content = AttributedString()
        ChatImageLink.append(text, attributes: AttributeContainer(), to: &content)
        return content.runs.filter { $0[ChatFileLink.self] != nil }.map { String(content[$0.range].characters) }
    }

    @Test func aFolderWithATrailingSlashLinksWithoutIt() {
        let text = "Drafts are in /home/dev/drafts/ now."
        #expect(filePaths(in: text) == ["/home/dev/drafts"])
        #expect(shown(in: text) == ["/home/dev/drafts/"])
    }

    @Test func aFolderFollowedByAColonInProseLinksWithoutThem() {
        let text = "Files are in /home/dev/drafts/:"
        #expect(filePaths(in: text) == ["/home/dev/drafts"])
        #expect(shown(in: text) == ["/home/dev/drafts/"])
    }

    @Test func aFolderFollowedByOtherSentencePunctuationLinks() {
        for ending in [":", ".", ";", "!", "?", ",", ")"] {
            #expect(filePaths(in: "See /home/dev/drafts/\(ending) Then go.") == ["/home/dev/drafts"], "ending \(ending)")
        }
    }

    @Test func aBareNameUnderAnAnnouncedFolderStaysText() {
        let text = "Files are in /home/dev/drafts/:\n- note.md\n- variants/"
        #expect(filePaths(in: text) == ["/home/dev/drafts"])
    }

    @Test func aFolderWithoutASlashStillLinks() {
        #expect(filePaths(in: "/home/dev/drafts") == ["/home/dev/drafts"])
    }

    @Test func aTopLevelFolderAndWordsWithSlashesStayText() {
        #expect(filePaths(in: "/tmp/").isEmpty)
        #expect(filePaths(in: "and/or/").isEmpty)
        #expect(filePaths(in: "https://example.com/docs/").isEmpty)
    }
}
