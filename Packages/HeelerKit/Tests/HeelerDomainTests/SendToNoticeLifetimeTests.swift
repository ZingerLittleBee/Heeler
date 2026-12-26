import Testing

import HeelerDomain

@Suite("Send To notice lifetime")
struct SendToNoticeLifetimeTests {
    @Test func aConfirmationExpiresQuicklyAndAHeldMessageWhenClaudeCodeDropsIt() {
        #expect(SendToNoticeLifetime.lifetime(of: .sent) == .seconds(4))
        #expect(SendToNoticeLifetime.lifetime(of: .held) == .seconds(300))
    }

    @Test func aFailureStaysUntilDismissed() {
        #expect(SendToNoticeLifetime.lifetime(of: .failed) == nil)
    }

    @Test func somethingThePersonDoesClearsEveryKindAtOnce() {
        for kind in [SendToNoticeKind.sent, .held, .failed] {
            #expect(SendToNoticeLifetime.clearing(kind, on: .sentMessage) == .now)
            #expect(SendToNoticeLifetime.clearing(kind, on: .pickedTarget) == .now)
        }
    }

    @Test func aConfirmationYieldsToWhatArrivesOrIsTypedAfterItsMinimumTime() {
        #expect(SendToNoticeLifetime.clearing(.sent, on: .incomingActivity) == .afterDwell)
        #expect(SendToNoticeLifetime.clearing(.sent, on: .draftEdited) == .afterDwell)
    }

    @Test func aHeldMessageAndAFailureOutlastIncomingActivityAndTyping() {
        for kind in [SendToNoticeKind.held, .failed] {
            #expect(SendToNoticeLifetime.clearing(kind, on: .incomingActivity) == nil)
            #expect(SendToNoticeLifetime.clearing(kind, on: .draftEdited) == nil)
        }
    }

    @Test func theMinimumTimeCountsDownAndStopsAtZero() {
        #expect(SendToNoticeLifetime.remainingDwell(shownFor: .zero) == SendToNoticeLifetime.minimumDwell)
        #expect(SendToNoticeLifetime.remainingDwell(shownFor: .milliseconds(500)) == .milliseconds(1000))
        #expect(SendToNoticeLifetime.remainingDwell(shownFor: SendToNoticeLifetime.minimumDwell) == .zero)
        #expect(SendToNoticeLifetime.remainingDwell(shownFor: .seconds(10)) == .zero)
    }

    @Test func theMinimumTimeIsShorterThanTheConfirmationItProtects() {
        #expect(SendToNoticeLifetime.minimumDwell < SendToNoticeLifetime.sentLifetime)
    }
}
