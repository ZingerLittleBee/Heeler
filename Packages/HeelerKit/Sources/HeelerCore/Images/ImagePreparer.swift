import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

package enum PreparedImageFormat: String, Sendable, Equatable {
    case jpeg
    case png

    package var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .png: "png"
        }
    }

    fileprivate var typeIdentifier: CFString {
        switch self {
        case .jpeg: UTType.jpeg.identifier as CFString
        case .png: UTType.png.identifier as CFString
        }
    }
}

/// App-owned normalized image file ready for transport. The random local name
/// carries no Photos filename or metadata.
package struct PreparedImage: Sendable, Equatable {
    package let fileURL: URL
    package let format: PreparedImageFormat
    package let pixelWidth: Int
    package let pixelHeight: Int
    package let byteCount: Int64

    package func remove(fileManager: FileManager = .default) throws {
        guard fileManager.fileExists(atPath: fileURL.path) else { return }
        try fileManager.removeItem(at: fileURL)
    }

    package init(fileURL: URL, format: PreparedImageFormat, pixelWidth: Int, pixelHeight: Int, byteCount: Int64) {
        self.fileURL = fileURL
        self.format = format
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.byteCount = byteCount
    }
}

package protocol ImageSelection: Sendable {
    func loadData() async throws -> Data
}

package struct DataImageSelection: ImageSelection {
    package let data: Data

    package func loadData() async throws -> Data {
        data
    }

    package init(data: Data) {
        self.data = data
    }
}

package final class CapturedImageFile: Sendable {
    package let url: URL

    package init(url: URL) {
        self.url = url
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

package struct CapturedImageSelection: ImageSelection {
    package let file: CapturedImageFile

    package init(file: CapturedImageFile) {
        self.file = file
    }

    package func loadData() async throws -> Data {
        do {
            return try Data(contentsOf: file.url)
        } catch {
            throw ImagePreparationError.selectionUnavailable
        }
    }
}

package protocol ImagePreparing: Sendable {
    func prepare(_ selection: any ImageSelection) async throws -> PreparedImage
}

package enum ImagePreparationError: Error, Sendable, Equatable {
    case selectionUnavailable
    /// Paste Image found no image on the clipboard.
    case clipboardHasNoImage
    /// Paste Image found an image on the clipboard but could not read it.
    case clipboardUnreadable
    case invalidImage
    case sourceTooLarge
    case unableToProduceBoundedOutput
    case localStorageFailed
}

/// Safely decodes into a bounded thumbnail, applies source orientation, strips
/// metadata by re-encoding from pixels, and writes one protected app-owned file.
package actor ImagePreparer: ImagePreparing {
    package struct Configuration: Sendable, Equatable {
        package let maximumLongEdge: Int
        package let maximumEncodedByteCount: Int
        package let maximumSourcePixelCount: Int

        package init(
            maximumLongEdge: Int,
            maximumEncodedByteCount: Int,
            maximumSourcePixelCount: Int
        ) {
            self.maximumLongEdge = maximumLongEdge
            self.maximumEncodedByteCount = maximumEncodedByteCount
            self.maximumSourcePixelCount = maximumSourcePixelCount
        }
    }

    package static let maximumEncodedByteCount = 16 * 1_024 * 1_024
    package static let rootDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("HeelerPreparedImages", isDirectory: true)
    package static let launchDirectoryName = UUID().uuidString.lowercased()
    package static let defaultDirectory = rootDirectory
        .appendingPathComponent(launchDirectoryName, isDirectory: true)

    private static let defaultConfiguration = Configuration(
        maximumLongEdge: 4_096,
        maximumEncodedByteCount: maximumEncodedByteCount,
        maximumSourcePixelCount: 200_000_000)
    private static let jpegQualities: [CGFloat] = [
        0.90, 0.82, 0.74, 0.66, 0.58, 0.50, 0.42, 0.35,
    ]
    private static let minimumDimension = 16

    private let configuration: Configuration
    private let directory: URL
    private let fileManager: FileManager

    package init(
        configuration: Configuration = ImagePreparer.defaultConfiguration,
        directory: URL = ImagePreparer.defaultDirectory,
        fileManager: FileManager = .default
    ) {
        self.configuration = configuration
        self.directory = directory
        self.fileManager = fileManager
    }

    package func prepare(_ selection: any ImageSelection) async throws -> PreparedImage {
        try Task.checkCancellation()
        let sourceData = try await selection.loadData()
        guard !sourceData.isEmpty else { throw ImagePreparationError.selectionUnavailable }
        try Task.checkCancellation()

        do {
            try Self.ensureDirectory(directory, fileManager: fileManager)
        } catch {
            throw ImagePreparationError.localStorageFailed
        }
        let sourceURL = directory.appendingPathComponent(
            "\(UUID().uuidString.lowercased()).source")
        do {
            try Self.writeProtected(sourceData, to: sourceURL, fileManager: fileManager)
        } catch {
            throw ImagePreparationError.localStorageFailed
        }
        defer { try? fileManager.removeItem(at: sourceURL) }

        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard
            let source = CGImageSourceCreateWithURL(sourceURL as CFURL, sourceOptions),
            CGImageSourceGetCount(source) > 0
        else {
            throw ImagePreparationError.invalidImage
        }
        let dimensions = try Self.sourceDimensions(source)
        guard Self.isSafelyBounded(dimensions, configuration: configuration) else {
            throw ImagePreparationError.sourceTooLarge
        }
        try Task.checkCancellation()

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: configuration.maximumLongEdge,
        ]
        guard
            let orientedImage = CGImageSourceCreateThumbnailAtIndex(
                source, 0, thumbnailOptions as CFDictionary)
        else {
            throw ImagePreparationError.invalidImage
        }
        let format: PreparedImageFormat =
            Self.hasAlpha(orientedImage) ? .png : .jpeg
        let encoded = try Self.encodeBounded(
            orientedImage,
            format: format,
            maximumByteCount: configuration.maximumEncodedByteCount)
        try Task.checkCancellation()

        let outputURL = directory.appendingPathComponent(
            "\(UUID().uuidString.lowercased()).\(format.fileExtension)")
        do {
            try Self.writeProtected(encoded.data, to: outputURL, fileManager: fileManager)
        } catch {
            throw ImagePreparationError.localStorageFailed
        }
        return PreparedImage(
            fileURL: outputURL,
            format: format,
            pixelWidth: encoded.image.width,
            pixelHeight: encoded.image.height,
            byteCount: Int64(encoded.data.count))
    }

    package static func cleanupRemnants(
        in directory: URL,
        preserving preservedName: String? = nil,
        fileManager: FileManager = .default
    ) throws {
        guard fileManager.fileExists(atPath: directory.path) else { return }
        for url in try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles])
        {
            if let preservedName, url.lastPathComponent == preservedName { continue }
            try fileManager.removeItem(at: url)
        }
    }

    package static func cleanupRemnants(fileManager: FileManager = .default) throws {
        try cleanupRemnants(
            in: rootDirectory,
            preserving: launchDirectoryName,
            fileManager: fileManager)
    }

    package static func storeCapture(
        _ data: Data,
        in directory: URL = defaultDirectory,
        fileManager: FileManager = .default
    ) throws -> CapturedImageFile {
        guard !data.isEmpty else { throw ImagePreparationError.invalidImage }
        let url = directory.appendingPathComponent("\(UUID().uuidString.lowercased()).capture")
        do {
            try ensureDirectory(directory, fileManager: fileManager)
            try writeProtected(data, to: url, fileManager: fileManager)
        } catch {
            throw ImagePreparationError.localStorageFailed
        }
        return CapturedImageFile(url: url)
    }

    private static func ensureDirectory(_ directory: URL, fileManager: FileManager) throws {
        #if os(iOS)
        let attributes: [FileAttributeKey: Any]? = [.protectionKey: FileProtectionType.complete]
        #else
        let attributes: [FileAttributeKey: Any]? = nil
        #endif
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: attributes)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDirectory = directory
        try mutableDirectory.setResourceValues(values)
    }

    private static func writeProtected(
        _ data: Data,
        to url: URL,
        fileManager: FileManager
    ) throws {
        do {
            try data.write(to: url, options: .atomic)
            #if os(iOS)
            try fileManager.setAttributes(
                [.protectionKey: FileProtectionType.complete],
                ofItemAtPath: url.path)
            #endif
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableURL = url
            try mutableURL.setResourceValues(values)
        } catch {
            try? fileManager.removeItem(at: url)
            throw error
        }
    }

    private static func sourceDimensions(_ source: CGImageSource) throws -> (Int, Int) {
        guard
            let properties = CGImageSourceCopyPropertiesAtIndex(
                source,
                0,
                [kCGImageSourceShouldCache: false] as CFDictionary)
                as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
            width > 0,
            height > 0
        else {
            throw ImagePreparationError.invalidImage
        }
        return (width, height)
    }

    private static func isSafelyBounded(
        _ dimensions: (Int, Int),
        configuration: Configuration
    ) -> Bool {
        let (pixelCount, overflow) = dimensions.0.multipliedReportingOverflow(
            by: dimensions.1)
        return !overflow
            && pixelCount <= configuration.maximumSourcePixelCount
            && dimensions.0 <= 65_535
            && dimensions.1 <= 65_535
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            true
        case .none, .noneSkipFirst, .noneSkipLast:
            false
        @unknown default:
            true
        }
    }

    private struct EncodedImage {
        let image: CGImage
        let data: Data
    }

    private static func encodeBounded(
        _ image: CGImage,
        format: PreparedImageFormat,
        maximumByteCount: Int
    ) throws -> EncodedImage {
        guard maximumByteCount > 0 else {
            throw ImagePreparationError.unableToProduceBoundedOutput
        }
        var candidate = image
        while true {
            try Task.checkCancellation()
            let currentByteCount: Int
            switch format {
            case .jpeg:
                var smallestData: Data?
                for quality in jpegQualities {
                    try Task.checkCancellation()
                    let data = try encode(candidate, format: format, quality: quality)
                    if data.count <= maximumByteCount {
                        return EncodedImage(image: candidate, data: data)
                    }
                    smallestData = data
                }
                guard let smallestData else {
                    throw ImagePreparationError.unableToProduceBoundedOutput
                }
                currentByteCount = smallestData.count
            case .png:
                let data = try encode(candidate, format: format, quality: nil)
                if data.count <= maximumByteCount {
                    return EncodedImage(image: candidate, data: data)
                }
                currentByteCount = data.count
            }
            guard candidate.width > minimumDimension || candidate.height > minimumDimension else {
                throw ImagePreparationError.unableToProduceBoundedOutput
            }
            candidate = try scaledDown(
                candidate,
                currentByteCount: currentByteCount,
                maximumByteCount: maximumByteCount,
                preservesAlpha: format == .png)
        }
    }

    private static func encode(
        _ image: CGImage,
        format: PreparedImageFormat,
        quality: CGFloat?
    ) throws -> Data {
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                data,
                format.typeIdentifier,
                1,
                nil)
        else {
            throw ImagePreparationError.unableToProduceBoundedOutput
        }
        let properties: CFDictionary?
        if let quality {
            properties = [
                kCGImageDestinationLossyCompressionQuality: quality
            ] as CFDictionary
        } else {
            properties = nil
        }
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else {
            throw ImagePreparationError.unableToProduceBoundedOutput
        }
        return data as Data
    }

    private static func scaledDown(
        _ image: CGImage,
        currentByteCount: Int,
        maximumByteCount: Int,
        preservesAlpha: Bool
    ) throws -> CGImage {
        let estimated = sqrt(Double(maximumByteCount) / Double(currentByteCount)) * 0.9
        let scale = min(0.8, max(0.25, estimated))
        let minWidth = min(image.width, minimumDimension)
        let minHeight = min(image.height, minimumDimension)
        let width = max(minWidth, Int((Double(image.width) * scale).rounded(.down)))
        let height = max(minHeight, Int((Double(image.height) * scale).rounded(.down)))
        guard width < image.width || height < image.height else {
            throw ImagePreparationError.unableToProduceBoundedOutput
        }

        let alphaInfo: CGImageAlphaInfo = preservesAlpha ? .premultipliedLast : .noneSkipLast
        guard
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: alphaInfo.rawValue).rawValue)
        else {
            throw ImagePreparationError.unableToProduceBoundedOutput
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else {
            throw ImagePreparationError.unableToProduceBoundedOutput
        }
        return scaled
    }
}
