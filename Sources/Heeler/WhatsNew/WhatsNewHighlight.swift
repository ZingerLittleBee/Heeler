import Foundation

struct WhatsNewContext: Equatable, Sendable {
    var resumesConversations = false
    var switchesChatConversations = false
    var showsLiveActivities = false
}

enum WhatsNewMedia: Equatable, Sendable {
    case video(String)
    case image(String)

    var posterName: String {
        switch self {
        case .video(let name): "\(name)-poster"
        case .image(let name): name
        }
    }
}

enum WhatsNewAction: Equatable, Sendable {
    case resumeConversation
    case openURL(URL)

    var title: String {
        switch self {
        case .resumeConversation: String(localized: "Try It", comment: "What's New: opens the feature a highlight describes")
        case .openURL: String(localized: "Learn More")
        }
    }
}

struct WhatsNewHighlight: Identifiable, Equatable, Sendable {
    enum Relevance: Equatable, Sendable {
        case always
        case resumesConversations
        case switchesChatConversations
        case showsLiveActivities
    }

    let id: String
    let version: String
    let title: String
    let summary: String
    let steps: [String]
    let media: WhatsNewMedia
    let action: WhatsNewAction?
    let relevance: Relevance

    func isRelevant(in context: WhatsNewContext) -> Bool {
        switch relevance {
        case .always: true
        case .resumesConversations: context.resumesConversations
        case .switchesChatConversations: context.switchesChatConversations
        case .showsLiveActivities: context.showsLiveActivities
        }
    }

    static let chatResumeCommandID = "0.1.26.chat-resume-command"

    static var catalog: [WhatsNewHighlight] {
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
}
