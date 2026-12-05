import Foundation

package enum APNSEnvironment: String, Sendable, Codable {
    case sandbox
    case production

    package static var current: APNSEnvironment {
        #if DEBUG
            .sandbox
        #else
            .production
        #endif
    }
}

package struct APNSDeviceToken: Sendable, Equatable {
    package let hex: String
    package let environment: APNSEnvironment

    package init(hex: String, environment: APNSEnvironment) {
        self.hex = hex
        self.environment = environment
    }

    package init(tokenData: Data, environment: APNSEnvironment) {
        self.init(
            hex: tokenData.map { String(format: "%02x", $0) }.joined(),
            environment: environment)
    }
}
