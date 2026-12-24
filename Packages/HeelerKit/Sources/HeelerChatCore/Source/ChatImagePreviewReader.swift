import Foundation
import ImageIO
import HeelerCore


/// A Host file as its status reported it: a file written again at the same
/// path reads again.
package struct ChatImageStamp: Hashable, Sendable {
    package let size: UInt64
    package let modificationTime: UInt32?

    package init(size: UInt64, modificationTime: UInt32?) {
        self.size = size
        self.modificationTime = modificationTime
    }
}

/// Reads only the recorded Host file, on demand. Image bytes never join the
/// transcript cache and reading an image never runs a command on the Host.
/// A file read whole is kept in `HostFileCache` when one is given, and that
/// version of it is read from there the next time.
package enum ChatImagePreviewReader {
    package static let maximumBytes = 20 * 1_024 * 1_024

    /// One Host's part of the file cache, for the Agent (by terminal id)
    /// whose Chat reads.
    package struct Kept: Sendable {
        package let cache: HostFileCache
        package let hostID: HeelerCore.Host.ID
        package let opener: String

        package init(
            cache: HostFileCache,
            hostID: HeelerCore.Host.ID,
            opener: String
        ) {
            self.cache = cache
            self.hostID = hostID
            self.opener = opener
        }
    }

    package static func read(path: String, files: ChatHostFiles, kept: Kept? = nil) async throws -> Data {
        try await read(path: path, stamp: stamp(path: path, files: files), files: files, kept: kept)
    }

    /// The file's status, checked before any of it is read.
    package static func stamp(path: String, files: ChatHostFiles) async throws -> ChatImageStamp {
        guard RemoteFilePath.isAcceptable(path) else { throw ChatImagePreviewError.invalidPath }
        try Task.checkCancellation()
        guard let status = try await files.status(path) else { throw ChatImagePreviewError.missing }
        guard status.kind == .regular, let length = status.size, length > 0 else {
            throw ChatImagePreviewError.invalidImage
        }
        guard length <= maximumBytes else { throw ChatImagePreviewError.tooLarge }
        return ChatImageStamp(size: length, modificationTime: status.modificationTime)
    }

    /// The file `stamp` describes, which fails if its length changes.
    package static func read(
        path: String, stamp: ChatImageStamp, files: ChatHostFiles, kept: Kept? = nil
    ) async throws -> Data {
        guard RemoteFilePath.isAcceptable(path) else { throw ChatImagePreviewError.invalidPath }
        let length = stamp.size
        guard length > 0, length <= maximumBytes else { throw ChatImagePreviewError.tooLarge }
        let key = kept.flatMap {
            HostFileCache.Key(
                hostID: $0.hostID, path: path, size: length, modificationTime: stamp.modificationTime)
        }
        if let kept, let key, let url = await kept.cache.file(for: key, openedBy: kept.opener),
            let data = try? Data(contentsOf: url), UInt64(data.count) == length
        {
            return data
        }
        let data = try await readFromHost(path: path, length: length, files: files)
        if let kept, let key {
            let name = RemoteHostPath.lastComponent(of: path)
            _ = await kept.cache.keep(data, named: name.isEmpty ? "image" : name, for: key, openedBy: kept.opener)
        }
        return data
    }

    private static func readFromHost(path: String, length: UInt64, files: ChatHostFiles) async throws -> Data {
        var data = Data()
        while data.count < length {
            try Task.checkCancellation()
            let count = min(256 * 1_024, Int(length) - data.count)
            let slice = try await files.read(.init(path: path, offset: UInt64(data.count), maxBytes: count))
            guard let currentLength = slice.length else { throw ChatImagePreviewError.missing }
            guard currentLength == length, !slice.data.isEmpty, slice.data.count <= count else {
                throw ChatImagePreviewError.changed
            }
            data.append(slice.data)
        }
        try Task.checkCancellation()
        return data
    }
}

package enum ChatImagePreviewError: Error, LocalizedError {
    case unavailable, invalidPath, missing, tooLarge, invalidImage, changed
    case notFound(tried: [String])
    case ambiguous(matches: [String])

    package var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "Connect to the Host to preview this image.")
        case .invalidPath: String(localized: "This image has no supported absolute path on the Host.")
        case .missing: String(localized: "This image is no longer on the Host.")
        case .notFound(let tried):
            tried.isEmpty
                ? String(localized: "This image is no longer on the Host.")
                : String(localized: "This image is no longer on the Host.") + "\n" + ChatImageCandidates.triedSummary(tried)
        case .ambiguous(let matches):
            matches.isEmpty
                ? String(localized: "More than one file on the Host matches this image.")
                : String(localized: "More than one file on the Host matches this image.") + "\n"
                    + ChatImageCandidates.triedSummary(matches)
        case .tooLarge: String(localized: "This image is too large to preview (20 MB maximum).")
        case .invalidImage: String(localized: "This file cannot be displayed as an image.")
        case .changed: String(localized: "The image changed while loading. Try again.")
        }
    }

    /// The same, in the room a row's thumbnail has.
    package var thumbnailMessage: String {
        switch self {
        case .unavailable: String(localized: "Connect to the Host to show this image")
        case .missing, .notFound: String(localized: "No longer on the Host")
        case .ambiguous: String(localized: "More than one matching image")
        case .tooLarge: String(localized: "Too large to show (20 MB maximum)")
        case .invalidPath, .invalidImage: String(localized: "Can't show this file as an image")
        case .changed: String(localized: "Changed while loading")
        }
    }
}

/// Decode off the main actor, with bounded pixel memory even for compressed
/// images whose dimensions are far larger than their file size suggests.
package actor ChatImagePreviewDecoder {
    package static let shared = ChatImagePreviewDecoder()

    /// `maximumPixelSize` bounds the long edge: the preview's sheet zooms,
    /// a row's thumbnail does not.
    package func decode(_ data: Data, maximumPixelSize: Int = 4_096) throws -> CGImage {
        try Task.checkCancellation()
        guard data.count <= ChatImagePreviewReader.maximumBytes,
            let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
            let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
            width.doubleValue > 0, height.doubleValue > 0,
            width.doubleValue * height.doubleValue <= 200_000_000
        else { throw ChatImagePreviewError.invalidImage }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ChatImagePreviewError.invalidImage
        }
        try Task.checkCancellation()
        return image
    }
}
