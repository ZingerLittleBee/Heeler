import Foundation
import UserNotifications
import HeelerExtensionCore
import HeelerCore

/// Thin UNUserNotificationCenter delegate (#74). Every decision is pure and
/// unit-tested — `AgentNotificationRouting` resolves the push,
/// `AgentDeepLinkPolicy` picks the window, and each window's MainActor
/// `AgentNotificationRouter` holds its navigation state — because real iOS
/// notification presentation is not automatable (spec #68).
///
/// The completion-handler forms are deliberate: UIKit invokes these callbacks
/// on a background queue, and the tap completion drives main-thread-only
/// UIKit state restoration (SIGABRT otherwise). The async forms hand the
/// completion to whatever executor the continuation resumes on, so only the
/// handler forms let us pin it to the main thread. The push is resolved on
/// the callback queue; only the Sendable target crosses.
final class AgentNotificationCenterDelegate: NSObject, UNUserNotificationCenterDelegate,
    @unchecked Sendable
{
    private let directory: AgentSceneDirectory
    @MainActor var showsInAppBanners: @MainActor () -> Bool = { true }
    var keepReplyDraft: (@MainActor (String, ConsoleAgent.ID) -> Void)?

    init(directory: AgentSceneDirectory) {
        self.directory = directory
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions)
            -> Void
    ) {
        let target = AgentNotificationRouting.target(
            userInfo: notification.request.content.userInfo,
            keys: (try? NotificationKeyStore.appShared.allRecords()) ?? [])
        let complete = UncheckedSendable(completionHandler)
        Task { @MainActor [directory] in
            let presentation = AgentNotificationRouting.foregroundPresentation(
                inAppBannersOn: showsInAppBanners(), target: target,
                presentedAgent: directory.keyScenePresentedAgent)
            complete.value(presentation == .systemBanner ? [.banner, .list, .sound] : [])
        }
    }

    /// A tap (the default action) deep-links to the Agent's Attach through
    /// the single-window rule; explicit dismissal routes nowhere.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let action = AgentNotificationResponse(
            actionIdentifier: response.actionIdentifier,
            userText: (response as? UNTextInputNotificationResponse)?.userText)
        let target: AgentNotificationTarget? =
            action.opensAgent
            ? AgentNotificationRouting.target(
                userInfo: response.notification.request.content.userInfo,
                keys: (try? NotificationKeyStore.appShared.allRecords()) ?? [])
            : nil
        let keepReplyDraft = keepReplyDraft
        let complete = UncheckedSendable(completionHandler)
        Task { @MainActor [directory] in
            if let draft = action.replyDraft, let target {
                keepReplyDraft?(draft, target.agentID)
            }
            if action.opensAgent { directory.open(target) }
            complete.value()
        }
    }
}

/// Carries UIKit's non-Sendable completion handlers to the main actor; each
/// is invoked exactly once there.
private struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
