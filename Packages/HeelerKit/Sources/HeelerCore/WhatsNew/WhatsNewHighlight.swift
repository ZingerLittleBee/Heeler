import Foundation

package struct WhatsNewContext: Equatable, Sendable {
    package var resumesConversations = false
    package var switchesChatConversations = false
    package var showsLiveActivities = false

    package init(
        resumesConversations: Bool = false,
        switchesChatConversations: Bool = false,
        showsLiveActivities: Bool = false
    ) {
        self.resumesConversations = resumesConversations
        self.switchesChatConversations = switchesChatConversations
        self.showsLiveActivities = showsLiveActivities
    }
}

package enum WhatsNewMedia: Equatable, Sendable {
    case video(String)
    case image(String)

    package var posterName: String {
        switch self {
        case .video(let name): "\(name)-poster"
        case .image(let name): name
        }
    }
}

package enum WhatsNewAction: Equatable, Sendable {
    case resumeConversation
    case openURL(URL)

    package var title: String {
        switch self {
        case .resumeConversation: String(localized: "Try It", comment: "What's New: opens the feature a highlight describes")
        case .openURL: String(localized: "Learn More")
        }
    }
}

package struct WhatsNewHighlight: Identifiable, Equatable, Sendable {
    package enum Relevance: Equatable, Sendable {
        case always
        case resumesConversations
        case switchesChatConversations
        case showsLiveActivities
    }

    package let id: String
    package let version: String
    package let title: String
    package let summary: String
    package let steps: [String]
    package let media: WhatsNewMedia
    package let action: WhatsNewAction?
    package let relevance: Relevance

    package func isRelevant(in context: WhatsNewContext) -> Bool {
        switch relevance {
        case .always: true
        case .resumesConversations: context.resumesConversations
        case .switchesChatConversations: context.switchesChatConversations
        case .showsLiveActivities: context.showsLiveActivities
        }
    }

    package static let chatResumeCommandID = "0.1.26.chat-resume-command"

    package static var catalog: [WhatsNewHighlight] {
        [
            WhatsNewHighlight(
                id: "0.1.26.resume-conversation",
                version: "0.1.26",
                title: String(localized: "Resume a Conversation", comment: "What's New highlight title"),
                summary: String(
                    localized: "See the Claude Code, Codex and Antigravity CLI conversations a Host saved in the last 30 days, read one, and pick it up where it left off.",
                    comment: "What's New highlight for Resume"),
                steps: [
                    String(localized: "On the Agents tab, tap + and choose Resume.", comment: "What's New step"),
                    String(localized: "Pick a conversation and read it.", comment: "What's New step"),
                    String(localized: "Resume it in its Workspace or in a new one.", comment: "What's New step"),
                ],
                media: .video("resume-conversation"),
                action: .resumeConversation,
                relevance: .resumesConversations),
            WhatsNewHighlight(
                id: chatResumeCommandID,
                version: "0.1.26",
                title: String(localized: "Switch Conversations in Chat", comment: "What's New highlight title"),
                summary: String(
                    localized: "Type /resume in an Agent's Chat to switch it to another of its conversations. Read it first, then switch, and Chat follows.",
                    comment: "What's New highlight for the /resume command"),
                steps: [
                    String(localized: "Open a Claude Code, Codex or Antigravity CLI Agent's Chat.", comment: "What's New step"),
                    String(localized: "Type /resume and pick a conversation.", comment: "What's New step"),
                    String(localized: "Read it, then switch.", comment: "What's New step"),
                ],
                media: .video("chat-resume-command"),
                action: nil,
                relevance: .switchesChatConversations),
            WhatsNewHighlight(
                id: "0.1.26.live-activity",
                version: "0.1.26",
                title: String(localized: "Your Agents at a Glance", comment: "What's New highlight title"),
                summary: String(
                    localized: "The Dynamic Island counts your Agents by status, and a Host's Lock Screen Live Activity lists up to two of their tasks. Tap a task to open its Agent.",
                    comment: "What's New highlight for the Dynamic Island and Live Activity"),
                steps: [],
                media: .image("live-activity"),
                action: URL(string: "https://docs.heelerapp.com/notifications").map(WhatsNewAction.openURL),
                relevance: .showsLiveActivities),
        ]
    }

    package init(id: String, version: String, title: String, summary: String, steps: [String], media: WhatsNewMedia, action: WhatsNewAction?, relevance: Relevance) {
        self.id = id
        self.version = version
        self.title = title
        self.summary = summary
        self.steps = steps
        self.media = media
        self.action = action
        self.relevance = relevance
    }
}
