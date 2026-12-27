import CoreGraphics
import Foundation
#if canImport(UIKit)
import UIKit

package typealias HeelerPlatformImage = UIImage
#else
package final class HeelerPlatformImage: NSObject, @unchecked Sendable {
    package let cgImage: CGImage?
    package let size: CGSize

    package init(cgImage: CGImage) {
        self.cgImage = cgImage
        self.size = CGSize(width: cgImage.width, height: cgImage.height)
    }
}
#endif
