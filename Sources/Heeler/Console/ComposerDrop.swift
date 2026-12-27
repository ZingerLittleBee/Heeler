import Foundation
import SwiftUI
import UniformTypeIdentifiers
import HeelerCore
import HeelerDomain

/// Import-only `Transferable` adapter for Notes/Files text and Photos/Files
/// videos and images. Video representations precede images so dragging a video
/// from Photos receives the video file rather than its poster thumbnail.
struct ComposerDropTransfer: Transferable, Equatable, Sendable {
    let item: ComposerDropItem

    init(_ item: ComposerDropItem) {
        self.item = item
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            ComposerDropTransfer(.fileDrop(from: received.file, fallbackType: .movie))
        }
        FileRepresentation(importedContentType: .video) { received in
            ComposerDropTransfer(.fileDrop(from: received.file, fallbackType: .video))
        }
        FileRepresentation(importedContentType: .image) { received in
            let url = received.file
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            let data = try Data(contentsOf: url)
            return ComposerDropTransfer(.imageDrop(data, suggestedName: url.lastPathComponent))
        }
        DataRepresentation(importedContentType: .image) { data in
            ComposerDropTransfer(.imageDrop(data, suggestedName: nil))
        }
        DataRepresentation(importedContentType: .utf8PlainText) { data in
            ComposerDropTransfer(.textDrop(String(decoding: data, as: UTF8.self)))
        }
        DataRepresentation(importedContentType: .plainText) { data in
            ComposerDropTransfer(.textDrop(String(decoding: data, as: UTF8.self)))
        }
        ProxyRepresentation(importing: { (text: String) in
            ComposerDropTransfer(.textDrop(text))
        })
    }
}

extension View {
    /// Drop is a no-op when `isEnabled` is false (Direct Input / shell).
    func composerDropDestination(
        isEnabled: Bool,
        isTargeted: Binding<Bool>,
        accept: @escaping ([ComposerDropItem]) -> Void
    ) -> some View {
        modifier(
            ComposerDropDestinationModifier(
                isEnabled: isEnabled,
                isTargeted: isTargeted,
                accept: accept))
    }
}

private struct ComposerDropDestinationModifier: ViewModifier {
    let isEnabled: Bool
    @Binding var isTargeted: Bool
    let accept: ([ComposerDropItem]) -> Void

    func body(content: Content) -> some View {
        content
            .dropDestination(for: ComposerDropTransfer.self) { transfers, _ in
                guard isEnabled else { return false }
                accept(transfers.map(\.item))
                return true
            } isTargeted: { targeted in
                isTargeted = isEnabled && targeted
            }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled, isTargeted {
                    isTargeted = false
                }
            }
    }
}
