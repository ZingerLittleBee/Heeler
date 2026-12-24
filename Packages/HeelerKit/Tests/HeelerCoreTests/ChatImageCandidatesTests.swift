import Foundation
import Testing

@testable import HeelerCore

@Suite("Chat image candidates")
struct ChatImageCandidatesTests {
    private static let home = "/home/dev"

    private func plan(
        _ written: String, directories: [String] = ["/home/dev/proj"], known: ChatImageCandidates.Known = .init()
    ) -> ChatImageCandidates.Plan? {
        ChatImageCandidates.plan(written: written, home: Self.home, directories: directories, known: known)
    }

    @Test func aRootedPathIsTheOnlyCandidateAsWritten() {
        #expect(plan("/tmp/a.png")?.direct == ["/tmp/a.png"])
        #expect(plan("~/a.png")?.direct == ["/home/dev/a.png"])
        #expect(plan("file:///tmp/a.png")?.direct == ["/tmp/a.png"])
        #expect(plan("/tmp/a.png")?.session == [])
    }

    @Test func aHomePathWithoutAHomeHasNoCandidate() {
        #expect(ChatImageCandidates.plan(written: "~/a.png", home: nil, directories: [], known: .init()) == nil)
        #expect(plan("~other/a.png") == nil)
    }

    @Test func aRelativePathTriesEachDirectoryInOrder() {
        let result = plan("shots/a.png", directories: ["/home/dev/proj", "/home/dev/ws"])
        #expect(result?.direct == ["/home/dev/proj/shots/a.png", "/home/dev/ws/shots/a.png"])
    }

    @Test func aDotSlashPathReadsAsTheSamePathWithoutIt() {
        #expect(plan("./a.png")?.direct == plan("a.png")?.direct)
        #expect(plan("././shots/a.png")?.direct == ["/home/dev/proj/shots/a.png"])
    }

    @Test func aPathThatCannotNameAFileHasNoCandidate() {
        #expect(plan("../a.png") == nil)
        #expect(plan("shots/../a.png") == nil)
        #expect(plan("demo_0N-…_x.png") == nil)
        #expect(plan("notes.txt") == nil)
        #expect(plan("") == nil)
        #expect(plan("https://example.com/a.png") == nil)
    }

    @Test func aWindowsDirectoryGivesASFTPPath() {
        let result = plan("a.png", directories: ["C:\\proj"])
        #expect(result?.direct == ["/C:/proj/a.png"])
    }

    @Test func theSessionOffersAKnownFileWhoseEndMatchesTheWrittenPath() {
        var known = ChatImageCandidates.Known()
        known.add(file: "/home/dev/proj/demo/a.png")
        known.add(file: "/home/dev/other/b.png")
        let result = plan("demo/a.png", directories: ["/home/dev/elsewhere"], known: known)
        #expect(result?.direct == ["/home/dev/elsewhere/demo/a.png"])
        #expect(result?.session.first == "/home/dev/proj/demo/a.png")
    }

    @Test func theSessionOffersAKnownDirectoryAndTheFolderOfAKnownFile() {
        var known = ChatImageCandidates.Known()
        known.add(directory: "/home/dev/proj/demo")
        known.add(file: "/home/dev/out/run.mp4")
        let result = plan("a.png", known: known)
        #expect(result?.session == ["/home/dev/proj/demo/a.png", "/home/dev/out/a.png"])
    }

    @Test func aSessionCandidateAlreadyTriedDirectlyIsNotOfferedAgain() {
        var known = ChatImageCandidates.Known()
        known.add(directory: "/home/dev/proj")
        #expect(plan("a.png", known: known)?.session == [])
    }

    @Test func sessionCandidatesStopAtTheCheckLimit() {
        var known = ChatImageCandidates.Known()
        for index in 0..<40 { known.add(directory: "/home/dev/d\(index)") }
        let result = plan("a.png", known: known)
        #expect(result?.session.count == ChatImageCandidates.maximumSessionChecks)
        #expect(result?.session.first == "/home/dev/d0/a.png")
    }

    @Test func knownPathsComeFromTheTextOfACommand() {
        let found = ChatImageCandidates.absolutePaths(
            in: "cd /home/dev/proj/demo && ffmpeg -i in.mov -o /home/dev/proj/demo/a.mp4 \"~/b.png\" /tmp/x/",
            home: Self.home)
        #expect(found.files == ["/home/dev/proj/demo/a.mp4", "/home/dev/b.png"])
        #expect(found.directories == ["/home/dev/proj/demo", "/tmp/x"])
    }

    @Test func knownPathsLeaveOutRelativeWordsEllipsesAndDotComponents() {
        let found = ChatImageCandidates.absolutePaths(
            in: "ls demo/a.png ./b.png /home/dev/…/c.png /home/dev/../d.png https://example.com/e.png",
            home: Self.home)
        #expect(found.files.isEmpty)
        #expect(found.directories.isEmpty)
    }

    @Test func theTriedPathsAreShortenedToTheFirstFew() {
        let tried = (0..<9).map { "/p/\($0).png" }
        #expect(ChatImageCandidates.triedSummary(tried).split(separator: ",").count == ChatImageCandidates.maximumTried)
    }

    @Test func theKnownPathsStopAtTheirLimits() {
        var known = ChatImageCandidates.Known()
        for index in 0..<200 {
            known.add(file: "/home/dev/f\(index)/a.png")
            known.add(directory: "/home/dev/d\(index)")
        }
        #expect(known.files.count == ChatImageCandidates.maximumKnownFiles)
        #expect(known.directories.count == ChatImageCandidates.maximumKnownDirectories)
        #expect(known.isFull)
    }

    @Test func aNameWithAnEllipsisIsNoImagePath() {
        #expect(ChatImageLink.path(written: "file:///tmp/…/x.png") == nil)
        #expect(ChatImageLink.path(written: "demo_0N-…_x.png") == nil)
        #expect(ChatImageLink.path(written: "demo/…/x.png") == nil)
        #expect(ChatImageLink.path(written: "demo_01_x.png") == "demo_01_x.png")
    }
}
