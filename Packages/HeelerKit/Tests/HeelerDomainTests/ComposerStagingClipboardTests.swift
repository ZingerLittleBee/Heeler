import Foundation
import Testing

import HeelerCore
import HeelerCoreTestSupport
import HeelerTransport
import HeelerDomain

@MainActor
private final class RecordingClipboard: AttachmentClipboard {
    private(set) var copied: [String] = []

    func copy(_ path: String) throws {
        copied.append(path)
    }
}

private struct StubFilePreparer: FilePreparing {
    func prepare(_ sourceURL: URL) async throws -> PreparedFile {
        PreparedFile(fileURL: sourceURL, fileExtension: "txt", byteCount: 5)
    }
}

@MainActor
@Suite("Attaching leaves the clipboard alone")
struct ComposerStagingClipboardTests {
    nonisolated private static let hostPath = "/tmp/heeler/notes.txt"

    private func makeStore(
        clipboard: RecordingClipboard
    ) -> ComposerStagingStore {
        let composer = AgentComposerStore(target: "fixture") { _ in throw TransportError.cancelled }
        return ComposerStagingStore(
            filePreparer: StubFilePreparer(),
            stageImage: { _, _ in throw TransportError.cancelled },
            stageFile: { _, _ in try StagedFile(path: Self.hostPath) },
            clipboard: clipboard,
            composer: composer)
    }

    private func attach(_ staging: ComposerStagingStore) async {
        await staging.beginAll([.file(URL(fileURLWithPath: "/tmp/notes.txt"))])
    }

    @Test func aFinishedUploadDoesNotWriteTheClipboard() async {
        let clipboard = RecordingClipboard()
        let staging = makeStore(clipboard: clipboard)

        await attach(staging)

        #expect(clipboard.copied.isEmpty)
        #expect(staging.state == .completed(.init(medium: .file, path: Self.hostPath, copied: false)))
    }

    @Test func theStatusLineOffersCopyPathInsteadOfClaimingACopy() async {
        let staging = makeStore(clipboard: RecordingClipboard())

        await attach(staging)

        let presentation = staging.presentation
        #expect(presentation?.title == "File path inserted.")
        #expect(presentation?.commands == [.copyPath, .dismiss])
    }

    @Test func copyPathWritesTheClipboardOnRequest() async {
        let clipboard = RecordingClipboard()
        let staging = makeStore(clipboard: clipboard)
        await attach(staging)

        staging.perform(.copyPath)

        #expect(clipboard.copied == [Self.hostPath])
        #expect(staging.presentation?.title == "File path inserted and copied.")
        #expect(staging.presentation?.commands == [.dismiss])
    }

    @Test func theStatusLineStillGoesByItself() async throws {
        let staging = makeStore(clipboard: RecordingClipboard())

        await attach(staging)
        #expect(staging.presentation != nil)

        var budget = PollBudget(.seconds(10))
        while staging.state != .idle, budget.hasTimeLeft {
            try await budget.nextPoll()
        }
        #expect(staging.state == .idle)
    }
}
