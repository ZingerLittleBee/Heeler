import HeelerChatCore
import HeelerDomain
import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
final class ChatSwarmStage {
    nonisolated static let space = "chat.surface"
    nonisolated static let minimumRoom: CGFloat = 160

    private static let lingerTime: Duration = .milliseconds(1700)
    private static let cardMargin: CGFloat = 4
    private static let gap: CGFloat = 8

    private(set) var form = ChatSwarmRestingForm.none
    private(set) var isLingering = false
    private(set) var holdsLine = false
    private(set) var growsFromLine = false
    private(set) var fadesAway = false
    var isTight = false
    var isShort = false
    var showsNote = false
    var showsOtherRows = false
    var coversPinnedPrompt = false
    var showsColumns = false
    var noteHeight: CGFloat = 44
    private var restingLineHeight: CGFloat = 60
    private var condensedLineHeight: CGFloat = 44

    @ObservationIgnored var isCramped = false
    @ObservationIgnored private var swarmID: String?
    @ObservationIgnored private var lingerTask: Task<Void, Never>?

    var restsAsLine: Bool { !isShort && (form == .line || isLingering || isTight) }
    var restsAsButton: Bool { isShort ? form != .none : form == .button && !isLingering && !isTight }

    func lineHeight(isCondensed: Bool) -> CGFloat {
        isCondensed ? condensedLineHeight : restingLineHeight
    }

    func lineDidMeasure(_ height: CGFloat, isCondensed: Bool) {
        guard height > 0, height != lineHeight(isCondensed: isCondensed) else { return }
        if isCondensed {
            condensedLineHeight = height
        } else {
            restingLineHeight = height
        }
    }

    func clearance(isCondensed: Bool) -> CGFloat {
        guard holdsLine else { return 0 }
        let note = showsNote ? Self.cardMargin + noteHeight : 0
        let others = showsOtherRows ? otherRowsMargin : 0
        return max(0, Self.cardMargin + lineHeight(isCondensed: isCondensed) - note - others)
    }

    func panelDrop(isCondensed: Bool) -> CGFloat {
        clearance(isCondensed: isCondensed) - (showsNote || showsOtherRows ? Self.gap - Self.cardMargin : 0)
    }

    var otherRowsMargin: CGFloat { showsNote ? Self.gap : Self.cardMargin }

    func settle(_ next: ChatSwarmRestingForm, of swarmID: String?, hasFinished: Bool, isOpen: Bool) {
        let isSame = self.swarmID == swarmID
        let previous = form
        self.swarmID = swarmID
        if previous != next { form = next }
        if isOpen {
            stopLingering()
            if next == .line, !holdsLine { holdsLine = true }
            return
        }
        if isSame, previous == .line, next == .button, hasFinished {
            linger()
        } else if !isSame || next != .button {
            stopLingering()
        }
    }

    func open(fromLine: Bool) {
        stopLingering()
        holdsLine = fromLine || form == .line
        growsFromLine = fromLine
        fadesAway = false
    }

    func close(into next: ChatSwarmRestingForm, fadesAway: Bool) {
        stopLingering()
        if form != next { form = next }
        growsFromLine = next == .line
        self.fadesAway = fadesAway && next == .line
        holdsLine = false
        isTight = false
        coversPinnedPrompt = false
    }

    func squeeze(_ isTight: Bool) {
        growsFromLine = true
        fadesAway = false
        self.isTight = isTight
    }

    private func linger() {
        lingerTask?.cancel()
        isLingering = true
        lingerTask = Task { [weak self] in
            try? await Task.sleep(for: Self.lingerTime)
            guard !Task.isCancelled, let self else { return }
            self.lingerTask = nil
            withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : ChatPanelMotion.spring) {
                self.isLingering = false
            }
        }
    }

    private func stopLingering() {
        lingerTask?.cancel()
        lingerTask = nil
        if isLingering { isLingering = false }
    }
}
