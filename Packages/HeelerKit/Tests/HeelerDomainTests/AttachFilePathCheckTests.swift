import Foundation
import Synchronization
import Testing

import HeelerChatCore
import HeelerChatCoreTestSupport
import HeelerCore
import HeelerDomain
import HeelerTransport

@Suite("Attach file path check")
struct AttachFilePathCheckTests {
    private struct Unreachable: Error {}

    private func hostFiles(_ paths: [String]) async -> ChatHostFiles {
        let files = VirtualHostFiles()
        for path in paths { await files.write(Data([1]), at: path) }
        return files.hostFiles()
    }

    private func wrapped(_ text: String, columns: Int, margin: Int) -> String {
        let width = columns - margin
        var rows: [String] = []
        var rest = Substring(text)
        while rest.count > width {
            rows.append(String(rest.prefix(width)))
            rest = rest.dropFirst(width)
        }
        rows.append(String(rest))
        return rows.joined(separator: "\n")
    }

    @Test func aPathExistsWhenTheHostHasIt() async throws {
        let files = await hostFiles(["/tmp/heeler.X/stage-1/image.jpg", "/home/dev/proj/shots/a.png", "/home/dev/b.png"])
        func exists(_ path: String) async throws -> Bool {
            try await AttachFilePathCheck.check(path, directory: "/home/dev/proj", home: "/home/dev", files: files)
                != .missing
        }
        #expect(try await exists("/tmp/heeler.X/stage-1/image.jpg") == true)
        #expect(try await exists("./shots/a.png") == true)
        #expect(try await exists("~/b.png") == true)
        #expect(try await exists("/tmp/heeler.X/stage-1/ima") == false)
        #expect(try await exists("4a442d99/image.jpg") == false)
    }

    @Test func aPathThatCannotBeResolvedIsNeitherExistingNorMissing() async throws {
        let files = await hostFiles([])
        let none = try await AttachFilePathCheck.check("../a.png", directory: "/home/dev/proj", home: nil, files: files)
        #expect(none == .unresolved)
        let relative = try await AttachFilePathCheck.check("a.png", directory: nil, home: nil, files: files)
        #expect(relative == .unresolved)
    }

    @Test func aHostThatCannotBeAskedThrows() async {
        let base = await hostFiles(["/home/dev/a.png"])
        let files = ChatHostFiles(
            status: { _ in throw Unreachable() }, list: base.list, read: base.read, home: base.home)
        await #expect(throws: Unreachable.self) {
            _ = try await AttachFilePathCheck.check("/home/dev/a.png", directory: nil, home: nil, files: files)
        }
    }

    @Test func aPathIsAPrefixOrSuffixOfAnotherListedPath() {
        let kept = AttachFilePathCheck.droppingFragments(of: [
            "/a/b", "/a/b/c.png", "c.png", "/x/y.png", "/a/bc.png", "/a/bc",
        ])
        #expect(kept == ["/a/b/c.png", "/x/y.png", "/a/bc.png", "/a/bc"])
    }

    @Test func aWrittenPathResolvesAsTheFilePreviewDoes() {
        #expect(AttachFilePathCheck.hostPath("./x.png", directory: "/home/dev/proj", home: nil) == "/home/dev/proj/x.png")
        #expect(AttachFilePathCheck.hostPath("~/x.png", directory: nil, home: "/home/dev") == "/home/dev/x.png")
        #expect(AttachFilePathCheck.hostPath("~/x.png", directory: nil, home: nil) == nil)
        #expect(AttachFilePathCheck.hostPath("../x.png", directory: "/home/dev/proj", home: nil) == nil)
        #expect(AttachFilePathCheck.hostPath("x.png", directory: nil, home: nil) == nil)
    }

    @Test func aWrappedScreenListsNoPathTheHostLacks() async throws {
        let first = "/tmp/heeler.CMaSMrkE/stage-82914102-f799-4be6-909e-fa334a442d99/image.jpg"
        let second = "/tmp/heeler.CMaSMrkE/stage-62e9897e-ed53-4b15-8a40-6d14e13c1176/image.jpg"
        let files = await hostFiles([first, second])
        let real: Set<String> = [
            first, second, "/tmp/heeler.CMaSMrkE",
            "/tmp/heeler.CMaSMrkE/stage-82914102-f799-4be6-909e-fa334a442d99",
            "/tmp/heeler.CMaSMrkE/stage-62e9897e-ed53-4b15-8a40-6d14e13c1176",
        ]
        var checked = 0
        for columns in stride(from: 40, through: 120, by: 5) {
            for margin in 0...8 {
                let screen = wrapped("look at \(first) \(second) now", columns: columns, margin: margin)
                var existing: [String] = []
                for path in TerminalFilePaths.paths(in: screen, columns: columns) {
                    let answer = try await AttachFilePathCheck.check(
                        path, directory: "/home/dev/proj", home: "/home/dev", files: files)
                    if answer != .missing { existing.append(path) }
                }
                let listed = AttachFilePathCheck.droppingFragments(of: existing)
                #expect(real.isSuperset(of: listed), "columns \(columns) margin \(margin): \(listed)")
                checked += 1
            }
        }
        #expect(checked > 100)
    }

    private final class Clock: Sendable {
        private let state = Mutex<ContinuousClock.Instant>(ContinuousClock.now)

        func callAsFunction() -> ContinuousClock.Instant { state.withLock { $0 } }

        func advance(_ duration: Duration) {
            state.withLock { $0 = $0.advanced(by: duration) }
        }
    }

    @MainActor
    private func makeAttachStore(clock: Clock) -> AgentAttachStore {
        AgentAttachStore(
            target: "w1:p1",
            paneTitle: "proj",
            transportGeneration: 1,
            isOnStage: { true },
            runTerminal: { _, _ in },
            closePane: {},
            now: { clock() })
    }

    @MainActor
    @Test func aFileWrittenAfterItsPathAppearedIsFoundOnTheScheduledRecheck() async {
        let clock = Clock()
        let store = makeAttachStore(clock: clock)
        let files = VirtualHostFiles()
        store.viewportTextDidChange("capture --out late/shot.png")

        await store.checkFilePaths(directory: "/home/dev/proj", files: files.hostFiles())
        #expect(store.attachFiles.isEmpty)
        let firstDelay = store.nextFilePathRecheckDelay
        #expect(firstDelay != nil)

        await files.write(Data([1]), at: "/home/dev/proj/late/shot.png")
        clock.advance(.seconds(5))
        await store.checkFilePaths(directory: "/home/dev/proj", files: files.hostFiles())
        #expect(store.attachFiles.isEmpty)
        #expect(store.nextFilePathRecheckDelay != nil)

        clock.advance(.seconds(5))
        await store.checkFilePaths(directory: "/home/dev/proj", files: files.hostFiles())
        #expect(store.attachFiles.map(\.path) == ["late/shot.png"])
        #expect(store.nextFilePathRecheckDelay == nil)
    }

    @MainActor
    @Test func openingLinksForceRechecksUnsettledPathsImmediately() async {
        let clock = Clock()
        let store = makeAttachStore(clock: clock)
        let files = VirtualHostFiles()
        store.viewportTextDidChange("capture --out late/shot.png")

        await store.checkFilePaths(directory: "/home/dev/proj", files: files.hostFiles())
        #expect(store.attachFiles.isEmpty)

        await files.write(Data([1]), at: "/home/dev/proj/late/shot.png")
        await store.checkFilePaths(directory: "/home/dev/proj", files: files.hostFiles(), force: true)
        #expect(store.attachFiles.map(\.path) == ["late/shot.png"])
        #expect(store.nextFilePathRecheckDelay == nil)
    }
}
