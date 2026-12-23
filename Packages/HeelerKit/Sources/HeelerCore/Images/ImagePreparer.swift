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

package struct PreparedImageResult: @unchecked Sendable {
    package let image: PreparedImage
    package let thumbnail: CGImage?

    package init(image: PreparedImage, thumbnail: CGImage?) {
        self.image = image
        self.thumbnail = thumbnail
    }
}

package protocol ImagePreparing: Sendable {
    func prepare(_ selection: any ImageSelection) async throws -> PreparedImage
    func prepareWithThumbnail(
        _ selection: any ImageSelection,
        maximumThumbnailPixelSize: Int
    ) async throws -> PreparedImageResult
}

package extension ImagePreparing {
    func prepareWithThumbnail(
        _ selection: any ImageSelection,
        maximumThumbnailPixelSize: Int
    ) async throws -> PreparedImageResult {
        PreparedImageResult(image: try await prepare(selection), thumbnail: nil)
    }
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
        0.85, 0.78, 0.70, 0.62, 0.54, 0.46, 0.38, 0.32,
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
        try await prepareImage(selection, maximumThumbnailPixelSize: nil).image
    }

    package func prepareWithThumbnail(
        _ selection: any ImageSelection,
        maximumThumbnailPixelSize: Int
    ) async throws -> PreparedImageResult {
        try await prepareImage(selection, maximumThumbnailPixelSize: maximumThumbnailPixelSize)
    }

    private func prepareImage(
        _ selection: any ImageSelection,
        maximumThumbnailPixelSize: Int?
    ) async throws -> PreparedImageResult {
        try Task.checkCancellation()
        let sourceData = try await selection.loadData()
        guard !sourceData.isEmpty else { throw ImagePreparationError.selectionUnavailable }
        try Task.checkCancellation()

        let configuration = self.configuration
        let worker = Task.detached(priority: .userInitiated) {
            try Self.processSourceData(
                sourceData,
                configuration: configuration,
                maximumThumbnailPixelSize: maximumThumbnailPixelSize)
        }
        let processed = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
        try Task.checkCancellation()

        do {
            try Self.ensureDirectory(directory, fileManager: fileManager)
        } catch {
            throw ImagePreparationError.localStorageFailed
        }
        let outputURL = directory.appendingPathComponent(
            "\(UUID().uuidString.lowercased()).\(processed.format.fileExtension)")
        do {
            try Self.writeProtected(processed.data, to: outputURL, fileManager: fileManager)
        } catch {
            throw ImagePreparationError.localStorageFailed
        }
        let prepared = PreparedImage(
            fileURL: outputURL,
            format: processed.format,
            pixelWidth: processed.pixelWidth,
            pixelHeight: processed.pixelHeight,
            byteCount: Int64(processed.data.count))
        return PreparedImageResult(image: prepared, thumbnail: processed.thumbnail)
    }

    private struct ProcessedImage: @unchecked Sendable {
        let data: Data
        let format: PreparedImageFormat
        let pixelWidth: Int
        let pixelHeight: Int
        let thumbnail: CGImage?
    }

    private static func processSourceData(
        _ sourceData: Data,
        configuration: Configuration,
        maximumThumbnailPixelSize: Int?
    ) throws -> ProcessedImage {
        try Task.checkCancellation()
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard
            let source = CGImageSourceCreateWithData(sourceData as CFData, sourceOptions),
            CGImageSourceGetCount(source) > 0
        else {
            throw ImagePreparationError.invalidImage
        }
        guard
            let properties = CGImageSourceCopyPropertiesAtIndex(
                source,
                0,
                [kCGImageSourceShouldCache: false] as CFDictionary)
                as? [CFString: Any]
        else {
            throw ImagePreparationError.invalidImage
        }
        let dimensions = try Self.sourceDimensions(from: properties)
        guard Self.isSafelyBounded(dimensions, configuration: configuration) else {
            throw ImagePreparationError.sourceTooLarge
        }
        try Task.checkCancellation()

        let sourceType = CGImageSourceGetType(source) as String?
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let fitsBounds =
            orientation == 1
            && dimensions.0 <= configuration.maximumLongEdge
            && dimensions.1 <= configuration.maximumLongEdge
            && sourceData.count <= configuration.maximumEncodedByteCount
        let metadataFree = fitsBounds && !Self.hasMetadata(source: source, properties: properties)

        if metadataFree, sourceType == UTType.jpeg.identifier {
            let thumbnail = maximumThumbnailPixelSize.flatMap {
                Self.makeThumbnail(from: source, maxPixelSize: $0)
            }
            return ProcessedImage(
                data: sourceData,
                format: .jpeg,
                pixelWidth: dimensions.0,
                pixelHeight: dimensions.1,
                thumbnail: thumbnail)
        }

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
        try Task.checkCancellation()

        let transparent = Self.hasTransparentPixels(orientedImage)
        if transparent, metadataFree, sourceType == UTType.png.identifier {
            let thumbnail = maximumThumbnailPixelSize.flatMap {
                Self.makeThumbnail(from: orientedImage, maxPixelSize: $0)
            }
            return ProcessedImage(
                data: sourceData,
                format: .png,
                pixelWidth: orientedImage.width,
                pixelHeight: orientedImage.height,
                thumbnail: thumbnail)
        }

        let format: PreparedImageFormat = transparent ? .png : .jpeg
        let encoded = try Self.encodeBounded(
            orientedImage,
            format: format,
            maximumByteCount: configuration.maximumEncodedByteCount)
        try Task.checkCancellation()

        let thumbnail = maximumThumbnailPixelSize.flatMap {
            Self.makeThumbnail(from: encoded.image, maxPixelSize: $0)
        }
        return ProcessedImage(
            data: encoded.data,
            format: format,
            pixelWidth: encoded.image.width,
            pixelHeight: encoded.image.height,
            thumbnail: thumbnail)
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

    private static func sourceDimensions(from properties: [CFString: Any]) throws -> (Int, Int) {
        guard
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
            width > 0,
            height > 0
        else {
            throw ImagePreparationError.invalidImage
        }
        return (width, height)
    }

    private static func hasMetadata(source: CGImageSource, properties: [CFString: Any]) -> Bool {
        let keys: [CFString] = [
            kCGImagePropertyExifDictionary,
            kCGImagePropertyGPSDictionary,
            kCGImagePropertyIPTCDictionary,
            kCGImagePropertyTIFFDictionary,
            kCGImagePropertyExifAuxDictionary,
            kCGImagePropertyMakerAppleDictionary,
            kCGImagePropertyMakerCanonDictionary,
            kCGImagePropertyMakerNikonDictionary,
            kCGImagePropertyMakerMinoltaDictionary,
            kCGImagePropertyMakerFujiDictionary,
            kCGImagePropertyMakerOlympusDictionary,
            kCGImagePropertyMakerPentaxDictionary,
            kCGImageProperty8BIMDictionary,
            kCGImagePropertyDNGDictionary,
            kCGImagePropertyCIFFDictionary,
            kCGImagePropertyRawDictionary,
        ]
        for key in keys {
            if let dictionary = properties[key] as? [CFString: Any], !dictionary.isEmpty {
                return true
            }
            if properties[key] != nil, !(properties[key] is [CFString: Any]) {
                return true
            }
        }
        if let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
            let tags = CGImageMetadataCopyTags(metadata) as? [Any],
            !tags.isEmpty
        {
            return true
        }
        return false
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

    package static func hasTransparentPixels(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            break
        @unknown default:
            return true
        }

        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return false }

        if image.bitsPerComponent == 8,
            image.bitsPerPixel == 32,
            !image.bitmapInfo.contains(.floatComponents),
            let alphaOffset = alphaByteOffset(alphaInfo: image.alphaInfo, bitmapInfo: image.bitmapInfo),
            let cfData = image.dataProvider?.data,
            let basePtr = CFDataGetBytePtr(cfData)
        {
            let bytesPerRow = image.bytesPerRow
            let totalLength = CFDataGetLength(cfData)
            if bytesPerRow >= width * 4,
                totalLength >= (height - 1) * bytesPerRow + width * 4
            {
                let rawPtr = UnsafeRawPointer(basePtr)
                let alphaMask64: UInt64 =
                    alphaOffset == 0 ? 0x0000_00FF_0000_00FF : 0xFF00_0000_FF00_0000
                let pairCount = width / 2
                let hasOddTail = (width & 1) != 0
                let tailOffset = pairCount * 8 + alphaOffset
                for row in 0..<height {
                    let rowStart = row * bytesPerRow
                    var byteOffset = rowStart
                    for _ in 0..<pairCount {
                        let pair = rawPtr.loadUnaligned(fromByteOffset: byteOffset, as: UInt64.self)
                        if (pair & alphaMask64) != alphaMask64 {
                            return true
                        }
                        byteOffset += 8
                    }
                    if hasOddTail, basePtr[rowStart + tailOffset] != 255 {
                        return true
                    }
                }
                return false
            }
        }

        let fallbackBytesPerRow = width * 4
        guard
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: fallbackBytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue).rawValue),
            let rawData = context.data
        else {
            return true
        }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let totalPixels = width * height
        let pairCount = totalPixels / 2
        let alphaMask64: UInt64 = 0xFF00_0000_FF00_0000
        var offset = 0
        for _ in 0..<pairCount {
            if (rawData.loadUnaligned(fromByteOffset: offset, as: UInt64.self) & alphaMask64) != alphaMask64 {
                return true
            }
            offset += 8
        }
        if (totalPixels & 1) != 0 {
            let bytes = rawData.assumingMemoryBound(to: UInt8.self)
            if bytes[offset + 3] != 255 {
                return true
            }
        }
        return false
    }

    private static func alphaByteOffset(
        alphaInfo: CGImageAlphaInfo,
        bitmapInfo: CGBitmapInfo
    ) -> Int? {
        let byteOrder = bitmapInfo.intersection(.byteOrderMask)
        if byteOrder.isEmpty || byteOrder == .byteOrder32Big {
            switch alphaInfo {
            case .first, .premultipliedFirst:
                return 0
            case .last, .premultipliedLast:
                return 3
            default:
                return nil
            }
        }
        if byteOrder == .byteOrder32Little {
            switch alphaInfo {
            case .first, .premultipliedFirst:
                return 3
            case .last, .premultipliedLast:
                return 0
            default:
                return nil
            }
        }
        return nil
    }

    private static func makeThumbnail(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        guard maxPixelSize > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func makeThumbnail(from image: CGImage, maxPixelSize: Int) -> CGImage? {
        guard maxPixelSize > 0, image.width > 0, image.height > 0 else { return nil }
        let longEdge = max(image.width, image.height)
        if longEdge <= maxPixelSize {
            return image
        }
        let scale = Double(maxPixelSize) / Double(longEdge)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        let preservesAlpha =
            switch image.alphaInfo {
            case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
                true
            default:
                false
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
            return nil
        }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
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
