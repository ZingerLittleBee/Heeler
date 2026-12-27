import Foundation
import Testing

@testable import HeelerCore
import HeelerCoreTestSupport

@MainActor
@Suite("Notification relay settings")
struct NotificationRelaySettingsTests {
    @Test func emptyByDefaultMeansNoCustomURL() {
        let settings = NotificationRelaySettings(defaults: InMemoryUserDefaults())
        #expect(settings.rawValue.isEmpty)
        #expect(settings.relayURL == nil)
        #expect(!settings.hasInvalidEntry)
        #expect(
            NotificationRelayEndpoint.productionBaseURL?.absoluteString
                == "https://heeler-apns.bybee.dev")
    }

    @Test func acceptsAnHTTPSBaseURL() {
        let settings = NotificationRelaySettings(defaults: InMemoryUserDefaults())
        settings.rawValue = "https://relay.example.com"
        #expect(settings.relayURL?.absoluteString == "https://relay.example.com")
        #expect(!settings.hasInvalidEntry)
        #expect(!settings.hasInsecureHTTPEntry)
    }

    @Test func acceptsButFlagsAnHTTPBaseURLAsInsecure() {
        let settings = NotificationRelaySettings(defaults: InMemoryUserDefaults())
        settings.rawValue = "http://relay.example.com"
        #expect(settings.relayURL?.absoluteString == "http://relay.example.com")
        #expect(!settings.hasInvalidEntry)
        #expect(settings.hasInsecureHTTPEntry)
    }

    @Test func acceptsAPathPrefixAndTrimsSurroundingWhitespace() {
        let settings = NotificationRelaySettings(defaults: InMemoryUserDefaults())
        settings.rawValue = "  https://example.com/herdr-relay  "
        #expect(settings.relayURL?.absoluteString == "https://example.com/herdr-relay")
    }

    @Test func rejectsMalformedOrNonHTTPURLs() {
        #expect(NotificationRelaySettings.validate("relay.example.com") == nil)
        #expect(NotificationRelaySettings.validate("ftp://relay.example.com") == nil)
        #expect(NotificationRelaySettings.validate("https://") == nil)
        #expect(NotificationRelaySettings.validate("https://relay.example.com?x=1") == nil)
        #expect(NotificationRelaySettings.validate("not a url at all") == nil)
    }

    @Test func flagsANonEmptyButInvalidEntry() {
        let settings = NotificationRelaySettings(defaults: InMemoryUserDefaults())
        settings.rawValue = "relay.example.com"
        #expect(settings.relayURL == nil)
        #expect(settings.hasInvalidEntry)
        #expect(!settings.hasInsecureHTTPEntry)
    }

    @Test func persistsAndReloadsTheRawValue() {
        let defaults = InMemoryUserDefaults()
        let first = NotificationRelaySettings(defaults: defaults)
        first.rawValue = "https://relay.example.com"

        let second = NotificationRelaySettings(defaults: defaults)
        #expect(second.rawValue == "https://relay.example.com")
    }

    @Test func clearingTheFieldRemovesThePersistedValue() {
        let defaults = InMemoryUserDefaults()
        let first = NotificationRelaySettings(defaults: defaults)
        first.rawValue = "https://relay.example.com"
        first.rawValue = ""

        let second = NotificationRelaySettings(defaults: defaults)
        #expect(second.rawValue.isEmpty)
        #expect(second.relayURL == nil)
    }

    @Test func migratesThePreviousProductionRelayToTheCurrentDefault() {
        let defaults = InMemoryUserDefaults()
        defaults.set(
            "https://herdr-push-relay.69709991236.workers.dev/",
            forKey: "notification-relay-url")

        let settings = NotificationRelaySettings(defaults: defaults)

        #expect(settings.rawValue.isEmpty)
        #expect(settings.relayURL == nil)
        #expect(defaults.string(forKey: "notification-relay-url") == nil)
        #expect(
            NotificationRelayEndpoint.resolve(customBaseURL: settings.relayURL)?
                .absoluteString == "https://heeler-apns.bybee.dev")
    }
}
