import CoreGraphics
import HeelerChatCore
import Observation

enum ChatSideChatPlacement {
    case closed
    case card
    case expanding
    case sheet

    var isOpen: Bool { self != .closed }
    var showsCard: Bool { self == .card || self == .expanding }
    var showsSheet: Bool { self == .expanding || self == .sheet }
}

@MainActor
@Observable
final class ChatSideChatReading {
    var disclosures: [ChatSideChat.Entry.ID: Bool] = [:]
    @ObservationIgnored var progress: CGFloat?
    @ObservationIgnored var returnsFromSheet = false
}
