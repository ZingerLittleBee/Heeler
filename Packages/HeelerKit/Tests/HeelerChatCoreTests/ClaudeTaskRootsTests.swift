import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerChatCoreTestSupport

@Suite("Claude task roots")
struct ClaudeTaskRootsTests {
    private static func transcript(_ session: String) -> String {
        "/home/dev/.claude/projects/-work/\(session).jsonl"
    }

    private static func host(roots: [String], sessions: [String]) async -> VirtualHostFiles {
        let host = VirtualHostFiles()
        for root in roots {
            for session in sessions { await host.makeDirectory("/tmp/\(root)/-work/\(session)/tasks") }
        }
        return host
    }

    @Test("Two conversations on one Host list /tmp once")
    func listsOncePerHost() async throws {
        let host = await Self.host(roots: ["claude-1000"], sessions: ["a", "b"])
        let files = host.hostFiles()
        let roots = ClaudeTaskRoots()
        let first = try await roots.folder(transcriptPath: Self.transcript("a"), files: files)
        let second = try await roots.folder(transcriptPath: Self.transcript("b"), files: files)
        #expect(first == "/tmp/claude-1000/-work/a/tasks")
        #expect(second == "/tmp/claude-1000/-work/b/tasks")
        #expect(await host.listings.count == 1)
    }

    @Test("Names that no longer exist fall back to a fresh listing")
    func relistsWhenTheFolderMoved() async throws {
        let host = await Self.host(roots: ["claude-1000"], sessions: ["a"])
        let files = host.hostFiles()
        let roots = ClaudeTaskRoots()
        _ = try await roots.folder(transcriptPath: Self.transcript("a"), files: files)
        await host.remove("/tmp/claude-1000")
        await host.makeDirectory("/tmp/claude-1001/-work/b/tasks")
        let moved = try await roots.folder(transcriptPath: Self.transcript("b"), files: files)
        #expect(moved == "/tmp/claude-1001/-work/b/tasks")
        #expect(await host.listings.count == 2)
    }

    @Test("A conversation with no task folder finds nothing without another listing")
    func noFolder() async throws {
        let host = await Self.host(roots: ["claude-1000"], sessions: ["a"])
        let files = host.hostFiles()
        let roots = ClaudeTaskRoots()
        _ = try await roots.folder(transcriptPath: Self.transcript("a"), files: files)
        let none = try await roots.folder(transcriptPath: Self.transcript("c"), files: files)
        #expect(none == nil)
        #expect(await host.listings.count == 1)
    }
}
