import Foundation

/// The production Push Relay endpoint shared by Notification Registration and
/// the settings surface. The plugin carries the same value as its runtime
/// default; changing the production endpoint requires updating both sides.
package enum NotificationRelayEndpoint {
    package static let productionBaseURLString = "https://heeler-apns.bybee.dev"

    /// Endpoints that shipped as the production default before. Treat them as
    /// the default rather than a custom override so existing installations
    /// migrate on their next Notification Registration.
    package static let legacyProductionBaseURLStrings = [
        "https://herdr-push-relay.69709991236.workers.dev",
        "https://herdr-apns.bybee.dev",
    ]

    package static var productionBaseURL: URL? {
        URL(string: productionBaseURLString)
    }

    package static func resolve(customBaseURL: URL?) -> URL? {
        guard let customBaseURL else { return productionBaseURL }
        if isLegacyProductionBaseURL(customBaseURL.absoluteString) {
            return productionBaseURL
        }
        return customBaseURL
    }

    package static func isLegacyProductionBaseURL(_ value: String) -> Bool {
        legacyProductionBaseURLStrings.contains(normalized(value))
    }

    private static func normalized(_ value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }
}
