import Foundation
import Testing
import UserNotifications

import HeelerExtensionCore

@Suite("Agent notification actions")
struct AgentNotificationActionsTests {
    @Test func blockedAndDoneStatusesGetACategory() {
        #expect(AgentNotificationCategory(status: .blocked) == .blocked)
        #expect(AgentNotificationCategory(status: .done) == .done)
    }

    @Test(arguments: ["working", "idle", "error", "unknown", "paused"])
    func everyOtherStatusGetsNoCategory(rawValue: String) {
        #expect(AgentNotificationCategory(status: AgentStatus(rawValue: rawValue)) == nil)
    }

    @Test func blockedOffersApproveAndDenyAndDoneOffersReply() {
        #expect(AgentNotificationCategory.blocked.actions == [.approve, .deny])
        #expect(AgentNotificationCategory.done.actions == [.reply])
    }

    @Test func registersOneCategoryPerKindWithItsActions() throws {
        let categories = AgentNotificationCategory.registered()
        let byID = Dictionary(uniqueKeysWithValues: categories.map { ($0.identifier, $0) })

        #expect(Set(byID.keys) == Set(AgentNotificationCategory.allCases.map(\.rawValue)))
        let blocked = try #require(byID[AgentNotificationCategory.blocked.rawValue])
        let done = try #require(byID[AgentNotificationCategory.done.rawValue])
        #expect(blocked.actions.map(\.identifier) == [
            AgentNotificationAction.approve.rawValue, AgentNotificationAction.deny.rawValue,
        ])
        #expect(done.actions.map(\.identifier) == [AgentNotificationAction.reply.rawValue])
    }

    @Test func everyActionAsksForUnlockAndOpensTheApp() {
        for category in AgentNotificationCategory.registered() {
            for action in category.actions {
                #expect(action.options.contains(.authenticationRequired), "\(action.identifier)")
                #expect(action.options.contains(.foreground), "\(action.identifier)")
                #expect(!action.title.isEmpty, "\(action.identifier)")
            }
        }
    }

    @Test func replyTakesText() throws {
        let done = try #require(
            AgentNotificationCategory.registered().first { $0.identifier == AgentNotificationCategory.done.rawValue })
        #expect(done.actions.first is UNTextInputNotificationAction)
    }

    @Test func actionIdentifiersAreDistinctFromTheSystemOnes() {
        let identifiers = [
            AgentNotificationAction.approve.rawValue, AgentNotificationAction.deny.rawValue,
            AgentNotificationAction.reply.rawValue,
        ]
        #expect(Set(identifiers).count == 3)
        #expect(!identifiers.contains(UNNotificationDefaultActionIdentifier))
        #expect(!identifiers.contains(UNNotificationDismissActionIdentifier))
    }

    @Test(arguments: [
        UNNotificationDefaultActionIdentifier,
        AgentNotificationAction.approve.rawValue,
        AgentNotificationAction.deny.rawValue,
    ])
    func aTapApproveOrDenyOpensTheAgent(identifier: String) {
        let response = AgentNotificationResponse(actionIdentifier: identifier, userText: nil)

        #expect(response == .open)
        #expect(response.opensAgent)
        #expect(response.replyDraft == nil)
    }

    @Test func approveAndDenyIgnoreAnyTextTheyCarry() {
        let response = AgentNotificationResponse(
            actionIdentifier: AgentNotificationAction.approve.rawValue, userText: "yes")

        #expect(response == .open)
    }

    @Test func aReplyOpensTheAgentWithItsTextAsTheDraft() {
        let response = AgentNotificationResponse(
            actionIdentifier: AgentNotificationAction.reply.rawValue, userText: "ship it")

        #expect(response == .openWithReplyDraft("ship it"))
        #expect(response.opensAgent)
        #expect(response.replyDraft == "ship it")
    }

    @Test func aReplyKeepsItsTextAsTyped() {
        let response = AgentNotificationResponse(
            actionIdentifier: AgentNotificationAction.reply.rawValue, userText: "  two words\n")

        #expect(response.replyDraft == "  two words\n")
    }

    @Test(arguments: [nil, "", "   ", "\n\t "])
    func aReplyWithNoTextJustOpensTheAgent(text: String?) {
        let response = AgentNotificationResponse(
            actionIdentifier: AgentNotificationAction.reply.rawValue, userText: text)

        #expect(response == .open)
        #expect(response.replyDraft == nil)
    }

    @Test func dismissalAndUnknownActionsRouteNowhere() {
        for identifier in [UNNotificationDismissActionIdentifier, "dev.bybee.heeler.something-else", ""] {
            let response = AgentNotificationResponse(actionIdentifier: identifier, userText: "text")

            #expect(response == .ignored, "\(identifier)")
            #expect(!response.opensAgent)
            #expect(response.replyDraft == nil)
        }
    }
}
