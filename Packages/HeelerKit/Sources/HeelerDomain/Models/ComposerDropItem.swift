import Foundation
import UniformTypeIdentifiers
import HeelerCore

package enum ComposerDropItem: Equatable, Sendable {
    case text(String)
    case image(Data, suggestedName: String?)
    case file(URL, cleanupURL: URL?)
    case oversizedFile
    case unsupported

    package static func textDrop(_ text: String) -> ComposerDropItem {
        text.isEmpty ? .unsupported : .text(text)
    }

    package static func imageDrop(_ data: Data, suggestedName: String?) -> ComposerDropItem {
        data.isEmpty ? .unsupported : .image(data, suggestedName: suggestedName)
    }

    package static func fileDrop(
        from sourceURL: URL,
        fallbackType: UTType,
        maximumByteCount: Int64 = Int64(FilePreparer.maximumByteCount),
        inboxRoot: URL = FilePreparer.defaultDirectory
    ) -> ComposerDropItem {
        do {
            let materialized = try FileInbox.copyToInbox(
                from: sourceURL,
                fallbackType: fallbackType,
                defaultStem: "video",
                maximumByteCount: maximumByteCount,
                inboxRoot: inboxRoot)
            return .file(materialized.url, cleanupURL: materialized.cleanupURL)
        } catch FilePreparationError.sourceTooLarge {
            return .oversizedFile
        } catch {
            return .unsupported
        }
    }
}

