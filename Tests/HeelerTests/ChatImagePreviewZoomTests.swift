import Testing
import UIKit
@testable import Heeler

@Suite("Chat image preview zoom")
@MainActor
struct ChatImagePreviewZoomTests {
    private struct Preview {
        let controller: ChatImagePreviewController
        let scroll: UIScrollView
        let picture: UIView
    }

    private func preview(of size: CGSize) throws -> Preview {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let controller = ChatImagePreviewController(path: "/demo/screen.png", placeholder: image) { _ in
            throw CancellationError()
        }
        controller.view.frame = CGRect(x: 0, y: 0, width: 400, height: 600)
        controller.view.layoutIfNeeded()
        let scroll = try #require(controller.view.subviews.compactMap { $0 as? UIScrollView }.first)
        let picture = try #require(controller.viewForZooming(in: scroll))
        return Preview(controller: controller, scroll: scroll, picture: picture)
    }

    private func resize(_ preview: Preview, to size: CGSize) {
        preview.controller.view.frame.size = size
        preview.controller.view.setNeedsLayout()
        preview.controller.view.layoutIfNeeded()
    }

    @Test func aPictureFillsItsScrollAreaWithNoBlankMargins() throws {
        let preview = try preview(of: CGSize(width: 1_600, height: 1_000))

        #expect(preview.picture.frame.size == CGSize(width: 400, height: 250))
        #expect(preview.scroll.contentSize == CGSize(width: 400, height: 250))
        #expect(preview.scroll.contentInset.top == 175)
        #expect(preview.scroll.contentOffset == CGPoint(x: 0, y: -175))
    }

    @Test func aZoomedPictureKeepsItsZoomAndCenterWhenTheSpaceChanges() throws {
        let preview = try preview(of: CGSize(width: 1_000, height: 1_500))
        preview.scroll.zoomScale = 3
        preview.scroll.contentOffset = CGPoint(x: 500, y: 900)
        let before = CGPoint(
            x: preview.scroll.bounds.midX / preview.scroll.contentSize.width,
            y: preview.scroll.bounds.midY / preview.scroll.contentSize.height)

        resize(preview, to: CGSize(width: 400, height: 540))

        #expect(preview.scroll.zoomScale == 3)
        let after = CGPoint(
            x: preview.scroll.bounds.midX / preview.scroll.contentSize.width,
            y: preview.scroll.bounds.midY / preview.scroll.contentSize.height)
        #expect(abs(after.x - before.x) < 0.01)
        #expect(abs(after.y - before.y) < 0.01)
    }

    @Test func aPictureAtItsOriginalSizeFitsTheNewSpace() throws {
        let preview = try preview(of: CGSize(width: 1_000, height: 1_500))

        resize(preview, to: CGSize(width: 300, height: 600))

        #expect(preview.scroll.zoomScale == 1)
        #expect(preview.picture.frame.size == CGSize(width: 300, height: 450))
        #expect(preview.scroll.contentOffset == CGPoint(x: 0, y: -75))
    }
}
