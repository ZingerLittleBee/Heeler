import ImageIO
import UIKit
import HeelerCore

@MainActor
final class ConsoleWorkspaceImages {
    struct Request: Equatable {
        let hostID: Host.ID
        let generation: UInt64
        let range: RemoteFileRange

        init?(hostID: Host.ID, generation: UInt64, directory: String, file: String) {
            guard let range = RemoteFileRange(
                relativePath: file, within: directory, maxBytes: ConsoleWorkspaceImages.maximumBytes + 1)
            else { return nil }
            self.hostID = hostID
            self.generation = generation
            self.range = range
        }

        fileprivate var key: NSString {
            let root = range.containingDirectory ?? ""
            return "\(hostID.uuidString):\(generation):\(root.utf8.count):\(root)\(range.path)" as NSString
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.key.isEqual(rhs.key)
        }
    }

    private final class Entry {
        let image: UIImage?
        let checkedAt = ContinuousClock.now
        init(_ image: UIImage?) { self.image = image }

        var isFresh: Bool { checkedAt.duration(to: ContinuousClock.now) < .seconds(60) }
    }

    static let shared = ConsoleWorkspaceImages()
    nonisolated private static let maximumBytes = 256 << 10
    private let entries = NSCache<NSString, Entry>()
    private var available = 2
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var loads: [NSString: Task<UIImage?, Never>] = [:]

    private init() {
        entries.countLimit = 256
        entries.totalCostLimit = 12 << 20
    }

    func cached(_ request: Request) -> UIImage? {
        entries.object(forKey: request.key)?.image
    }

    private static let samples: [String: UIImage] = [
        WorkspaceRowLayout.RepositoryIcon.defaultFile: sample(symbol: "sparkles", color: .systemIndigo),
        "logo.png": sample(symbol: "mountain.2.fill", color: .systemTeal),
    ]

    static func sample(for file: String = WorkspaceRowLayout.RepositoryIcon.defaultFile) -> UIImage? {
        samples[file]
    }

    private static func sample(symbol: String, color: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: CGSize(width: 48, height: 48), format: format).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 48, height: 48))
            UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(weight: .semibold))?
                .withTintColor(.white, renderingMode: .alwaysOriginal)
                .draw(in: CGRect(x: 11, y: 11, width: 26, height: 26))
        }
    }

    func image(
        for request: Request, read: @escaping SessionFileReader, isCurrent: @escaping @MainActor () -> Bool
    ) async -> UIImage? {
        let key = request.key
        if let entry = entries.object(forKey: key), entry.isFresh { return entry.image }
        if let load = loads[key] { return await load.value }
        await acquire()
        defer { release() }
        guard !Task.isCancelled, isCurrent() else { return nil }
        if let entry = entries.object(forKey: key), entry.isFresh { return entry.image }
        if let load = loads[key] { return await load.value }
        let load = Task(priority: .background) {
            guard isCurrent() else { return nil as UIImage? }
            let previous = entries.object(forKey: key)?.image
            let image: UIImage?
            do {
                image = try await Self.load(request.range, read: read)
            } catch TransportError.timedOut, TransportError.hostFileTimedOut {
                if let previous, isCurrent() { return previous }
                image = nil
            } catch {
                image = nil
            }
            if isCurrent() {
                let pixels = image?.cgImage.map { $0.width * $0.height } ?? 0
                entries.setObject(Entry(image), forKey: key, cost: pixels * 4)
            }
            return image
        }
        loads[key] = load
        let image = await load.value
        loads[key] = nil
        return image
    }

    private func acquire() async {
        if available > 0 {
            available -= 1
        } else {
            await withCheckedContinuation { waiting.append($0) }
        }
    }

    private func release() {
        if waiting.isEmpty {
            available += 1
        } else {
            waiting.removeFirst().resume()
        }
    }

    @concurrent
    private nonisolated static func load(_ range: RemoteFileRange, read: SessionFileReader) async throws -> UIImage? {
        let slice = try await read(range)
        guard let length = slice.length,
            length == UInt64(slice.data.count), length <= UInt64(maximumBytes),
            let source = CGImageSourceCreateWithData(
                slice.data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            CGImageSourceGetStatus(source) == .statusComplete,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...4096).contains(width),
            let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...4096).contains(height),
            let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 128,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
        else { return nil }
        return UIImage(cgImage: thumbnail)
    }
}
