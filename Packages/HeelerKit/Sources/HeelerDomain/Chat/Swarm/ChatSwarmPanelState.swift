import Foundation
import HeelerChatCore
import Observation

@MainActor
@Observable
package final class ChatSwarmPanelState {
    package enum Tab: Hashable, Sendable {
        case tasks
        case messages
    }

    package enum Filter: Hashable, Sendable {
        case reports
        case stalls
        case channel(String)
        case member(String)
    }

    package struct Page: Hashable, Sendable {
        package var member: String
        package var roundID: Int?

        package init(member: String, roundID: Int?) {
            self.member = member
            self.roundID = roundID
        }
    }

    package enum Target: Equatable, Sendable {
        case line
        case button
        case round(Int)
        case member(String, roundID: Int?)
        case members([String], roundID: Int?)
        case messages
    }

    package struct Place: Equatable, Sendable {
        package var item: Int?
        package var offset: Double
        package var isAtEnd: Bool
        package var lastSeq: Int?

        package init(item: Int?, offset: Double, isAtEnd: Bool, lastSeq: Int?) {
            self.item = item
            self.offset = offset
            self.isAtEnd = isAtEnd
            self.lastSeq = lastSeq
        }
    }

    package enum Reveal: Equatable, Sendable {
        case top
        case round(Int)
        case task(Int)
        case newest
    }

    package struct RevealRequest: Equatable, Sendable {
        package var nonce: Int
        package var reveal: Reveal
    }

    package struct Notice: Hashable, Sendable {
        package var roundID: Int
        package var kind: String

        package init(roundID: Int, kind: String) {
            self.roundID = roundID
            self.kind = kind
        }
    }

    package var tab = Tab.tasks
    package var page: Page?
    package var selectedTask: Int?
    package var openTasks: Set<Int> = []
    package var openRounds: Set<Int> = []
    package var openTexts: Set<String> = []
    package var openQuotes: Set<String> = []
    package var heldReports: [Int: Int] = [:]
    package var filter: Filter?
    package var tasksPlace: Place?
    package var messagesPlace: Place?
    package var filteredPlace: Place?
    package var acknowledged: Set<Notice> = []
    package var lastVisitedRound: Int?
    package internal(set) var showsColumns = false
    var sawFinishedRound = false
    var pageTakesMessages = true
    var heldSections: [Int: [AgySwarmRound.Section]] = [:]
    package private(set) var revealRequest: RevealRequest?
    package private(set) var conversationFollowRequest = 0
    package let messages = ChatSwarmMessagesModel()

    package init() {}

    package func reveal(_ reveal: Reveal) {
        revealRequest = RevealRequest(nonce: (revealRequest?.nonce ?? 0) + 1, reveal: reveal)
    }

    package func followConversation() {
        conversationFollowRequest += 1
    }

    package func reset() {
        tab = .tasks
        page = nil
        selectedTask = nil
        openTasks = []
        openRounds = []
        openTexts = []
        openQuotes = []
        heldReports = [:]
        filter = nil
        tasksPlace = nil
        messagesPlace = nil
        filteredPlace = nil
        acknowledged = []
        lastVisitedRound = nil
        showsColumns = false
        sawFinishedRound = false
        pageTakesMessages = true
        heldSections = [:]
        revealRequest = nil
    }
}
