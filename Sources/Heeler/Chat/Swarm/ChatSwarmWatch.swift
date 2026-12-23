import HeelerChatCore
import HeelerDomain
import SwiftUI

struct ChatSwarmWatch: ViewModifier {
    let strip: ChatSwarmStrip
    let pending: ChatSwarmReminder?
    let swarmDidChange: (String?) -> Void
    let reminderDidEnd: () -> Void
    let pageDidClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Rest: Equatable {
        let form: ChatSwarmRestingForm
        let swarmID: String?
        let finishedRound: Int?
    }

    private struct Pending: Equatable {
        let reminder: ChatSwarmReminder?
        let isDue: Bool
    }

    private var rest: Rest {
        let current = strip.model.current
        return Rest(
            form: ChatSwarmPresentation.restingForm(
                strip.model, approvals: strip.approvals, acknowledged: strip.panel.acknowledged),
            swarmID: strip.model.id,
            finishedRound: current?.isFinished == true ? current?.id : nil)
    }

    private var showsNote: Bool {
        guard strip.isPanelShown, strip.offersActions, let line = strip.line(at: .now), line.isAlert
        else { return false }
        if line.offersShow || strip.approvals.sendingTo != nil { return true }
        return strip.panel.tab != .tasks || (strip.panel.page != nil && !strip.stage.showsColumns)
    }

    private var pendingReminder: Pending {
        Pending(
            reminder: pending, isDue: pending?.isDue(in: strip.model, approvals: strip.approvals) ?? false)
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: strip.model.id, initial: true) { _, id in swarmDidChange(id) }
            .onChange(of: rest, initial: true) { previous, rest in
                let animates = previous.form != .none && previous != rest && !reduceMotion
                withAnimation(animates ? ChatPanelMotion.spring : nil) {
                    strip.stage.settle(
                        rest.form, of: rest.swarmID, hasFinished: rest.finishedRound != nil,
                        isOpen: strip.isPanelShown)
                }
                if strip.isPanelShown, rest.finishedRound != nil {
                    ChatSwarmSeenStore.shared.markSeen(strip.model)
                }
            }
            .onChange(of: showsNote, initial: true) { _, shows in
                guard strip.stage.showsNote != shows else { return }
                withAnimation(reduceMotion ? nil : ChatPanelMotion.spring) { strip.stage.showsNote = shows }
            }
            .onChange(of: pendingReminder) { previous, pending in
                if previous.reminder == pending.reminder, previous.isDue, !pending.isDue { reminderDidEnd() }
            }
            .onChange(of: strip.panel.page) { previous, page in
                if previous != nil, page == nil { pageDidClose() }
            }
    }
}

extension ChatSwarmReminder {
    @MainActor
    func isDue(in swarm: ChatSwarmModel, approvals: ChatSwarmApprovalFacts) -> Bool {
        guard let member else {
            guard let round = swarm.current, !round.isFinished else { return false }
            switch (kind, round.notice) {
            case (.limit, .limit?), (.restarted, .restarted?), (.idle, .idle?): return true
            case (.limit, _), (.restarted, _), (.idle, _): return false
            case (.model, _), (.stuck, _), (.unanswered, _): return true
            }
        }
        if kind == .unanswered { return approvals.unanswered.contains { $0.member == member } }
        return swarm.rounds.contains { round in
            round.tasks.contains { task in
                guard task.member == member, case .trouble = task.state else { return false }
                return true
            }
        }
    }
}

extension ChatSwarmSeenStore {
    static let shared = ChatSwarmSeenStore(defaults: UserDefaults.standard)
}
