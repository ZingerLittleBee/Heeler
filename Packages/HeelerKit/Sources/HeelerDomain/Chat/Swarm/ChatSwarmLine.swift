import Foundation

package enum ChatSwarmGlyphKind: Equatable, Sendable {
    case working
    case waiting
    case stopped
    case done
    case trouble
    case command
    case file
    case reading
    case offline
}

package enum ChatSwarmRestingForm: Equatable, Sendable {
    case none
    case line
    case button
}

package struct ChatSwarmRowText: Equatable, Sendable {
    package var subtitle: String
    package var subtitleTail: String?
    package var glyph: ChatSwarmGlyphKind
    package var isError: Bool
    package var isStrong: Bool
    package var isQuiet: Bool
    package var reminder: ChatSwarmReminder?
    package var spoken: String

    package init(
        subtitle: String, subtitleTail: String? = nil, glyph: ChatSwarmGlyphKind, isError: Bool = false,
        isStrong: Bool = false, isQuiet: Bool = false, reminder: ChatSwarmReminder? = nil, spoken: String
    ) {
        self.subtitle = subtitle
        self.subtitleTail = subtitleTail
        self.glyph = glyph
        self.isError = isError
        self.isStrong = isStrong
        self.isQuiet = isQuiet
        self.reminder = reminder
        self.spoken = spoken
    }
}

package struct ChatSwarmLine: Equatable, Sendable {
    package var roundID: Int
    package var title: String
    package var detail: String
    package var detailTail: String?
    package var glyph: ChatSwarmGlyphKind
    package var spins: Bool
    package var isError: Bool
    package var isAlert: Bool
    package var reminder: ChatSwarmReminder?
    package var offersShow: Bool
    package var focusTask: Int?
    package var compactText: String
    package var compactCount: String?
    package var spoken: String

    package init(
        roundID: Int, title: String, detail: String, detailTail: String? = nil, glyph: ChatSwarmGlyphKind,
        spins: Bool = false, isError: Bool = false, isAlert: Bool = false, reminder: ChatSwarmReminder? = nil,
        offersShow: Bool = false, focusTask: Int? = nil, compactText: String, compactCount: String? = nil,
        spoken: String
    ) {
        self.roundID = roundID
        self.title = title
        self.detail = detail
        self.detailTail = detailTail
        self.glyph = glyph
        self.spins = spins
        self.isError = isError
        self.isAlert = isAlert
        self.reminder = reminder
        self.offersShow = offersShow
        self.focusTask = focusTask
        self.compactText = compactText
        self.compactCount = compactCount
        self.spoken = spoken
    }
}
