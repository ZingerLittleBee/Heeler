import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerDomain
import HeelerCoreTestSupport

@MainActor
@Suite("Notification choices")
struct NotificationChoicesTests {
    @Test func launchBeforeFirstUnlockKeepsSavedChoices() throws {
        let saved = InMemoryUserDefaults()
        let host = UUID()
        let first = NotificationChoices(defaults: saved)
        first.settle(hosts: [], legacy: .init())
        first.setOn(true)
        first.setDone(false)
        first.setIncluded(false, for: [host])
        let data = try #require(saved.data(forKey: "notifications.choices"))

        let defaults = InMemoryUserDefaults()
        var isUnlocked = false
        let choices = NotificationChoices(defaults: defaults, isProtectedDataAvailable: { isUnlocked })
        choices.settle(hosts: [], legacy: .init())
        choices.setOn(false)
        #expect(!choices.isSettled)
        #expect(defaults.data(forKey: "notifications.choices") == nil)

        defaults.set(data, forKey: "notifications.choices")
        isUnlocked = true
        #expect(choices.reloadIfAwaitingProtectedData())
        choices.settle(hosts: [], legacy: .init())
        #expect(choices.isOn && !choices.done && !choices.isIncluded(host))
        #expect(defaults.data(forKey: "notifications.choices") == data)
    }

    @Test func bannerSoundDefaultsOnAndPersists() throws {
        let defaults = InMemoryUserDefaults()
        let choices = NotificationChoices(defaults: defaults)
        choices.settle(hosts: [], legacy: .init())
        #expect(choices.bannerSound)

        choices.setBannerSound(false)
        #expect(!choices.bannerSound)
        #expect(!NotificationChoices(defaults: defaults).bannerSound)
    }

    @Test func inAppBannersDefaultOnAndPersist() throws {
        let defaults = InMemoryUserDefaults()
        let choices = NotificationChoices(defaults: defaults)
        choices.settle(hosts: [], legacy: .init())
        #expect(choices.inAppBanners)

        choices.setInAppBanners(false)
        #expect(!choices.inAppBanners)
        #expect(choices.bannerSound)
        #expect(!NotificationChoices(defaults: defaults).inAppBanners)
    }

    @Test func launchBeforeFirstUnlockKeepsEnabledLiveActivities() {
        let defaults = InMemoryUserDefaults()
        let first = UUID(), second = UUID()
        var isUnlocked = false
        let preferences = LiveActivityPreferences(defaults: defaults, isProtectedDataAvailable: { isUnlocked })
        preferences.setEnabled(true, for: second)
        #expect(defaults.stringArray(forKey: "live-activity.enabled-hosts") == nil)

        defaults.set([first.uuidString], forKey: "live-activity.enabled-hosts")
        isUnlocked = true
        preferences.setEnabled(true, for: second)
        #expect(preferences.isEnabled(for: first) && preferences.isEnabled(for: second))
    }
}
