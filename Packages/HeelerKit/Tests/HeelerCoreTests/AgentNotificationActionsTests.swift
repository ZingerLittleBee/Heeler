import Foundation
import Testing
import UserNotifications

import HeelerExtensionCore

@Suite("Agent notification actions")
struct AgentNotificationActionsTests {
    @Test func onlyDoneGetsACategory() {
        #expect(AgentNotificationCategory(status: .done) == .done)
        #expect(AgentNotificationCategory(status: .blocked) == nil)
    }

    @Test(arguments: ["working", "idle", "error", "unknown", "paused", "blocked"])
    func everyOtherStatusGetsNoCategory(rawValue: String) {
        #expect(AgentNotificationCategory(status: AgentStatus(rawValue: rawValue)) == nil)
    }

    @Test func doneOffersReplyOnly() {
        #expect(AgentNotificationCategory.done.actions == [.reply])
    }

    @Test func registersTheDoneCategoryWithItsAction() throws {
        let categories = AgentNotificationCategory.registered()

        #expect(categories.map(\.identifier) == [AgentNotificationCategory.done.rawValue])
        let done = try #require(categories.first)
        #expect(done.actions.map(\.identifier) == [AgentNotificationAction.reply.rawValue])
    }

    @Test func replyAsksForUnlockOpensTheAppAndTakesText() throws {
        let done = try #require(AgentNotificationCategory.registered().first)
        let reply = try #require(done.actions.first)

        #expect(reply is UNTextInputNotificationAction)
        #expect(reply.options.contains(.authenticationRequired))
        #expect(reply.options.contains(.foreground))
        #expect(!reply.title.isEmpty)
    }

    @Test func theActionIdentifierIsDistinctFromTheSystemOnes() {
        let identifier = AgentNotificationAction.reply.rawValue

        #expect(identifier != UNNotificationDefaultActionIdentifier)
        #expect(identifier != UNNotificationDismissActionIdentifier)
    }

    @Test func aTapOpensTheAgent() {
        let response = AgentNotificationResponse(
            actionIdentifier: UNNotificationDefaultActionIdentifier, userText: nil)

        #expect(response == .open)
        #expect(response.opensAgent)
        #expect(response.replyDraft == nil)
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
        for identifier in [
            UNNotificationDismissActionIdentifier, "dev.bybee.heeler.alert.approve",
            "dev.bybee.heeler.alert.deny", "dev.bybee.heeler.something-else", "",
        ] {
            let response = AgentNotificationResponse(actionIdentifier: identifier, userText: "text")

            #expect(response == .ignored, "\(identifier)")
            #expect(!response.opensAgent)
            #expect(response.replyDraft == nil)
        }
    }
}
