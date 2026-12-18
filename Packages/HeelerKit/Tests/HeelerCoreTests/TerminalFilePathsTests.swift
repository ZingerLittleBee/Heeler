import Testing

@testable import HeelerCore

@Suite("File paths on a terminal screen")
struct TerminalFilePathsTests {
    @Test func readsPathsChatWouldLinkAndPictures() {
        let screen = """
            ⏺ Read(Sources/App.swift:12-40)
            │ wrote /tmp/out/report.md. │
            see @docs/plan.md and ~/notes/todo.txt, shot /tmp/shots/a.png
            """

        #expect(
            TerminalFilePaths.paths(in: screen, columns: nil) == [
                "Sources/App.swift", "/tmp/out/report.md", "docs/plan.md", "~/notes/todo.txt", "/tmp/shots/a.png",
            ])
    }

    @Test func ignoresWebLinksCommandsAndCutText() {
        let screen = "https://example.com/a/b.html /clear and/or /home/me/long…/name.md"

        #expect(TerminalFilePaths.paths(in: screen, columns: nil).isEmpty)
    }

    @Test func rejoinsAPathCutAtTheRightEdge() {
        let screen = "  /home/me/project/drafts/agent-vi\n  ew-file-links.md\n"

        #expect(
            TerminalFilePaths.paths(in: screen, columns: 36) == ["/home/me/project/drafts/agent-view-file-links.md"])
    }

    @Test func rejoinsAPathCutOverThreeRows() {
        let screen = "/home/me/project\n/drafts/agent-vi\new-file-links.md"

        #expect(
            TerminalFilePaths.paths(in: screen, columns: 16) == ["/home/me/project/drafts/agent-view-file-links.md"])
    }

    @Test func keepsTheNextLineApartFromAWholePath() {
        let screen = "/tmp/out/report.md\nDone"

        #expect(TerminalFilePaths.paths(in: screen, columns: 18) == ["/tmp/out/report.md"])
    }

    @Test func keepsTwoWholePathsApart() {
        let screen = "/tmp/out/one.md\n/tmp/out/two.md"

        #expect(TerminalFilePaths.paths(in: screen, columns: 15) == ["/tmp/out/one.md", "/tmp/out/two.md"])
    }

    @MainActor
    @Test func keepsTheLowestPathFirstAndDropsPartialReads() {
        let index = AttachLinkIndex()

        index.receiveViewportText("/tmp/out/rep")
        index.receiveViewportText("/tmp/out/report.md\n/tmp/out/two.md")

        #expect(index.filePaths == ["/tmp/out/two.md", "/tmp/out/report.md"])
        index.clear()
        #expect(index.filePaths.isEmpty)
    }
}
