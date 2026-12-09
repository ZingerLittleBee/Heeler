import Foundation
import UniformTypeIdentifiers
import HeelerCore

package enum PickedMedia: Sendable {
    case image(any ImageSelection)
    case file(any FileSelection)
}

package struct ClipboardImageSelection: ImageSelection {
    package enum Content: Sendable {
        case image(Data)
        case noImage
        case unreadable
    }

    package static let encodedTypes: [UTType] = [.png, .jpeg, .heic, .heif, .gif, .webP, .tiff]

    package let content: Content

    package init(content: Content) {
        self.content = content
    }

    package func loadData() async throws -> Data {
        switch content {
        case let .image(data):
            return data
        case .noImage:
            throw ImagePreparationError.clipboardHasNoImage
        case .unreadable:
            throw ImagePreparationError.clipboardUnreadable
        }
    }
}

package enum ClipboardAttachment: Sendable {
    case image(ClipboardImageSelection)
    case file(any FileSelection)

    private static let preferredVideoTypes: [UTType] = [
        .mpeg4Movie,
        .quickTimeMovie,
        .appleProtectedMPEG4Video,
        .avi,
        .mpeg,
    ]

    package static func canPasteInTextView(
        types: [String],
        hasImages: Bool,
        hasStrings: Bool
    ) -> Bool {
        if preferredVideoType(in: types) != nil { return true }
        return hasImages && !hasStrings
    }

    package static func preferredVideoType(in types: [String]) -> UTType? {
        var matched: [UTType] = []
        for identifier in types {
            guard let type = UTType(identifier),
                type.conforms(to: .movie) || type.conforms(to: .video)
            else { continue }
            matched.append(type)
        }
        guard !matched.isEmpty else { return nil }
        if let firstConcrete = matched.first(where: {
            $0 != .movie && $0 != .video
                && ($0.preferredFilenameExtension.map { !PreparedFile.safeExtension($0).isEmpty } ?? false)
        }) {
            return firstConcrete
        }
        if let known = preferredVideoTypes.first(where: { candidate in
            matched.contains { $0 == candidate }
        }) {
            return known
        }
        return matched.first
    }
}
