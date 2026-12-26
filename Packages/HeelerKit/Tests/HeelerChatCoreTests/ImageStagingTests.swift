import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@Suite("Attachment staging domain")
struct ImageStagingTests {
    @Test func stagedImagesRequireAControlFreeAbsoluteHostPath() throws {
        #expect(throws: AttachmentStagingError.invalidRemotePath) {
            _ = try StagedImage(path: "tmp/image.png")
        }
        #expect(throws: AttachmentStagingError.invalidRemotePath) {
            _ = try StagedImage(path: "/tmp/image\u{0}.png")
        }
        #expect(try StagedImage(path: "/private/tmp/image.png").path == "/private/tmp/image.png")
    }

    @Test func progressReportsRealTransferredBytes() {
        let progress = AttachmentStageProgress(transferredBytes: 32, totalBytes: 128)
        #expect(progress.fractionCompleted == 0.25)
        #expect(
            AttachmentStageProgress(
                transferredBytes: 0,
                totalBytes: 0
            ).fractionCompleted == 0)
    }
}

private actor AttachmentProgressRecorder {
    private(set) var values: [AttachmentStageProgress] = []

    func record(_ progress: AttachmentStageProgress) {
        values.append(progress)
    }
}
