#if canImport(UIKit)
import UIKit
#endif

package enum ProtectedData {
    @MainActor
    package static var isAvailable: Bool {
        #if canImport(UIKit)
        UIApplication.shared.isProtectedDataAvailable
        #else
        true
        #endif
    }
}
