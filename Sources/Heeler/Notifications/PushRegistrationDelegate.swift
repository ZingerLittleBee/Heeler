import Foundation
import UIKit
import UserNotifications
import HeelerDomain
import HeelerExtensionCore

@MainActor
final class PushRegistrationDelegate: NSObject, UIApplicationDelegate {
    let registration = PushRegistrationStore()
    let sceneDirectory: AgentSceneDirectory
    private let notificationCenterDelegate: AgentNotificationCenterDelegate

    private(set) lazy var appModel = HeelerAppModel(
        pushRegistration: registration, sceneDirectory: sceneDirectory)

    override init() {
        let directory = AgentSceneDirectory()
        sceneDirectory = directory
        notificationCenterDelegate = AgentNotificationCenterDelegate(directory: directory)
        super.init()
        notificationCenterDelegate.keepReplyDraft = { [weak self] text, agent in
            self?.appModel.console.keepReplyDraft(text, for: agent)
        }
    }

    func application(
        _ application: UIApplication,
        willFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        notificationCenterDelegate.showsInAppBanners = { [unowned self] in
            appModel.notificationPreferences.choices?.inAppBanners ?? true
        }
        UNUserNotificationCenter.current().delegate = notificationCenterDelegate
        UNUserNotificationCenter.current().setNotificationCategories(AgentNotificationCategory.registered())
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        registration.deviceTokenDidArrive(deviceToken)
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: any Error
    ) {
        registration.registrationDidFail(error)
    }
}
