import ImageIO
import UIKit
import WebKit

enum ConsoleRepositoryIconArtwork {
    private static let side = 144
    private static let workingSide = 288
    private static let solidShare = 0.91

    static func image(from data: Data, file: String, acceptsAnyShape: Bool) async -> UIImage? {
        let source: CGImage?
        if file.lowercased().hasSuffix(".svg") {
            source = await ConsoleSVGRenderer.shared.image(from: data)
        } else {
            source = await decode(data)
        }
        guard let source, let image = await compose(source, acceptsAnyShape: acceptsAnyShape) else { return nil }
        return UIImage(cgImage: image)
    }

    @concurrent
    private static func decode(_ data: Data) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(
            data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            CGImageSourceGetStatus(source) == .statusComplete
        else { return nil }
        let sizes = (0..<min(CGImageSourceGetCount(source), 32)).compactMap { index -> (index: Int, width: Int)? in
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...4_096).contains(width),
                let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...4_096).contains(height)
            else { return nil }
            return (index, width)
        }
        guard let largest = sizes.max(by: { $0.width < $1.width }) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, largest.index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: workingSide,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    @concurrent
    private static func compose(_ source: CGImage, acceptsAnyShape: Bool) async -> CGImage? {
        guard let artwork = Artwork(source) else { return nil }
        let aspect = Double(artwork.image.width) / Double(artwork.image.height)
        let isSolid = artwork.coverage >= solidShare
        if !acceptsAnyShape, !(isSolid ? 0.75...1.34 : 0.55...1.8).contains(aspect) { return nil }
        guard let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        let canvas = CGRect(x: 0, y: 0, width: side, height: side)
        let fills = isSolid && (0.75...1.34).contains(aspect)
        if !fills {
            context.setFillColor(gray: artwork.isLight ? 0.2 : 1, alpha: 1)
            context.fill(canvas)
        }
        let scale = fills
            ? max(Double(side) / Double(artwork.image.width), Double(side) / Double(artwork.image.height))
            : Double(side) * 0.72 / Double(max(artwork.image.width, artwork.image.height))
        let size = CGSize(width: Double(artwork.image.width) * scale, height: Double(artwork.image.height) * scale)
        context.draw(
            artwork.image,
            in: CGRect(
                x: (canvas.width - size.width) / 2, y: (canvas.height - size.height) / 2,
                width: size.width, height: size.height))
        return context.makeImage()
    }

    private struct Artwork {
        let image: CGImage
        let coverage: Double
        let isLight: Bool

        init?(_ source: CGImage) {
            let scale = min(1, Double(workingSide) / Double(max(source.width, source.height)))
            let width = max(1, Int(Double(source.width) * scale))
            let height = max(1, Int(Double(source.height) * scale))
            guard let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.interpolationQuality = .high
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let drawn = context.makeImage(), let bytes = context.data?.assumingMemoryBound(to: UInt8.self)
            else { return nil }
            var bounds = (left: width, top: height, right: -1, bottom: -1)
            var solid = 0
            var light = 0
            for y in 0..<height {
                for x in 0..<width {
                    let pixel = bytes + (y * width + x) * 4
                    let alpha = Int(pixel[3])
                    guard alpha > 24 else { continue }
                    bounds = (min(bounds.left, x), min(bounds.top, y), max(bounds.right, x), max(bounds.bottom, y))
                    guard alpha >= 128 else { continue }
                    solid += 1
                    let luminance = 2_126 * Int(pixel[0]) + 7_152 * Int(pixel[1]) + 722 * Int(pixel[2])
                    if luminance > 8_200 * alpha { light += 1 }
                }
            }
            guard solid > 0,
                let cropped = drawn.cropping(
                    to: CGRect(
                        x: bounds.left, y: bounds.top, width: bounds.right - bounds.left + 1,
                        height: bounds.bottom - bounds.top + 1))
            else { return nil }
            image = cropped
            coverage = Double(solid) / Double(cropped.width * cropped.height)
            isLight = light * 5 > solid * 3
        }
    }
}

@MainActor
private final class ConsoleSVGRenderer: NSObject, WKNavigationDelegate {
    static let shared = ConsoleSVGRenderer()

    private static let side = 256.0
    private static let loadLimit: Duration = .seconds(8)
    private var view: WKWebView?
    private var loading: CheckedContinuation<Bool, Never>?
    private var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func image(from data: Data) async -> CGImage? {
        if isBusy {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            isBusy = true
        }
        defer {
            if waiting.isEmpty {
                isBusy = false
                view = nil
            } else {
                waiting.removeFirst().resume()
            }
        }
        guard !Task.isCancelled else { return nil }
        let view = view ?? makeView()
        self.view = view
        guard await load(data, in: view) else {
            self.view = nil
            return nil
        }
        let snapshot = WKSnapshotConfiguration()
        snapshot.afterScreenUpdates = true
        return try? await view.takeSnapshot(configuration: snapshot).cgImage
    }

    private func makeView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(
            frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side), configuration: configuration)
        view.navigationDelegate = self
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.overrideUserInterfaceStyle = .light
        return view
    }

    private func load(_ data: Data, in view: WKWebView) async -> Bool {
        let side = Int(Self.side)
        let limit = Task {
            try await Task.sleep(for: Self.loadLimit)
            finish(view, isLoaded: false)
        }
        defer { limit.cancel() }
        return await withCheckedContinuation { continuation in
            loading = continuation
            view.loadHTMLString(
                """
                <!doctype html><meta name="viewport" content="width=\(side)">
                <style>html,body{margin:0;background:transparent}\
                img{display:block;width:\(side)px;height:\(side)px;object-fit:contain}</style>
                <img src="data:image/svg+xml;base64,\(data.base64EncodedString())">
                """, baseURL: nil)
        }
    }

    private func finish(_ view: WKWebView, isLoaded: Bool) {
        guard view === self.view, let loading else { return }
        self.loading = nil
        loading.resume(returning: isLoaded)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(webView, isLoaded: true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finish(webView, isLoaded: false)
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) {
        finish(webView, isLoaded: false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(webView, isLoaded: false)
    }
}
