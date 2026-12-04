import CoreGraphics
import Foundation
#if canImport(UIKit)
import UIKit

package typealias HeelerPlatformImage = UIImage

package enum HeelerPlatformImageFactory {
    package static func make(cgImage: CGImage) -> HeelerPlatformImage {
        UIImage(cgImage: cgImage)
    }
}
#else
package final class HeelerPlatformImage: NSObject, @unchecked Sendable {
    package let cgImage: CGImage?
    package let size: CGSize

    package init(cgImage: CGImage) {
        self.cgImage = cgImage
        self.size = CGSize(width: cgImage.width, height: cgImage.height)
    }
}

package enum HeelerPlatformImageFactory {
    package static func make(cgImage: CGImage) -> HeelerPlatformImage {
        HeelerPlatformImage(cgImage: cgImage)
    }
}
#endif
