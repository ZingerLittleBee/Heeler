import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerDomain
import HeelerCoreTestSupport

@Suite("Host file preview of a folder")
struct HostFilePreviewFolderTests {
    private static func files(kind: RemoteFileKind) -> ChatHostFiles {
        ChatHostFiles(
            status: { _ in RemoteFileStatus(kind: kind, size: kind == .regular ? 4 : nil, modificationTime: 100) },
            list: { _ in nil }, read: { _ in RemoteFileSlice(data: Data("text".utf8), length: 4) },
            home: { "/home/dev" })
    }

    @MainActor
    private static func preview(
        _ path: String, kind: RemoteFileKind, openFolder: (@MainActor (String) -> Void)?
    ) -> HostFilePreview {
        HostFilePreview(
            path: path, name: "drafts", size: nil, modified: nil, files: files(kind: kind), hostID: UUID(),
            openedBy: "agent",
            cache: HostFileCache(
                root: FileManager.default.temporaryDirectory
                    .appending(path: "HostFilePreviewFolderTests-\(UUID().uuidString)", directoryHint: .isDirectory)),
            pace: HostFilePace(), openFolder: openFolder)
    }

    @MainActor
    private static func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        var budget = PollBudget(.seconds(15))
        while budget.hasTimeLeft {
            if condition() { return }
            try await budget.nextPoll()
        }
    }

    @MainActor
    @Test func aFolderIsHandedToFilesInsteadOfFailing() async throws {
        var opened: [String] = []
        let preview = Self.preview("/home/dev/drafts", kind: .directory) { opened.append($0) }
        preview.open()
        try await Self.waitUntil { !opened.isEmpty }
        #expect(opened == ["/home/dev/drafts"])
        if case .failed = preview.phase { Issue.record("the folder was reported as a failure") }
    }

    @MainActor
    @Test func aFolderStillFailsWhereNothingOpensFolders() async throws {
        let preview = Self.preview("/home/dev/drafts", kind: .directory, openFolder: nil)
        preview.open()
        try await Self.waitUntil {
            if case .failed = preview.phase { return true }
            return false
        }
        guard case .failed = preview.phase else {
            Issue.record("expected a failure")
            return
        }
    }

    @MainActor
    @Test func aFileDoesNotCallTheFolderHandler() async throws {
        var opened: [String] = []
        let preview = Self.preview("/home/dev/note.md", kind: .regular) { opened.append($0) }
        preview.open()
        try await Self.waitUntil {
            if case .text = preview.phase { return true }
            return false
        }
        #expect(opened.isEmpty)
        guard case .text = preview.phase else {
            Issue.record("expected the text")
            return
        }
    }
}
