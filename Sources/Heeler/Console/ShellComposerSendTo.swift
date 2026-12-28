import SwiftUI
import HeelerCore
import HeelerDomain

@MainActor
@Observable
final class ShellComposerSendToModel {
    private(set) var sendingTo: SendToTarget?
    private(set) var notice: AgentComposerSendToNotice?
    private(set) var noticeSerial = 0
    var isPickerShown = false
    var pickerPresentation: SendToPickerPresentation?
    var returnsFocusFromPicker = false
    @ObservationIgnored private var noticeShownAt: ContinuousClock.Instant?
    @ObservationIgnored private var noticeDraft = ""

    func line(for draft: ShellComposerDraft) -> (phase: ComposerSendToLine.Phase, target: SendToTarget)? {
        if let sendingTo { return (.sending, sendingTo) }
        if case .failed(let target, _) = notice { return (.failed, target) }
        if let target = draft.recipient { return (.chosen, target) }
        guard let notice else { return nil }
        return (notice.kind == .held ? .held : .sent, notice.target)
    }

    func dismissLine(of draft: ShellComposerDraft) {
        draft.recipient = nil
        clearNotice()
    }

    func picked(_ target: SendToTarget, for draft: ShellComposerDraft) {
        draft.recipient = target
        retireNotice(on: .pickedTarget)
        isPickerShown = false
    }

    func send(_ draft: ShellComposerDraft, via sendTo: AgentComposerSendTo, to target: SendToTarget) async {
        guard sendingTo == nil, draft.recipientForSend != nil else { return }
        let text: String
        switch ShellTerminalStore.agentMessage(from: draft.text, isLockedForPassword: draft.isLockedForPassword) {
        case .success(let message):
            text = message
        case .failure(let refusal):
            if let message = refusal.message { show(.failed(target, message), draft: draft) }
            return
        }
        sendingTo = target
        defer { sendingTo = nil }
        retireNotice(on: .sentMessage)
        do {
            let delivery = try await sendTo.send(text, target)
            draft.didSend(text, to: target)
            show(delivery == .held ? .held(target) : .sent(target), draft: draft)
        } catch {
            show(
                .failed(target, (error as? TransportError)?.presentation.message ?? error.localizedDescription),
                draft: draft)
        }
    }

    func draftDidChange(_ text: String) {
        if !text.isEmpty, text != noticeDraft { retireNotice(on: .draftEdited) }
    }

    func lifetimeEnded(serial: Int) {
        guard noticeSerial == serial else { return }
        clearNotice()
    }

    var noticeLifetime: Duration? {
        notice.flatMap { SendToNoticeLifetime.lifetime(of: $0.kind) }
    }

    private func show(_ notice: AgentComposerSendToNotice, draft: ShellComposerDraft) {
        self.notice = notice
        noticeShownAt = ContinuousClock.now
        noticeDraft = draft.text
        noticeSerial += 1
    }

    func clearNotice() {
        notice = nil
        noticeShownAt = nil
        noticeSerial += 1
    }

    private func retireNotice(on event: SendToNoticeEvent) {
        guard let notice, let clearing = SendToNoticeLifetime.clearing(notice.kind, on: event) else { return }
        guard clearing == .afterDwell, let shownAt = noticeShownAt else {
            clearNotice()
            return
        }
        let wait = SendToNoticeLifetime.remainingDwell(shownFor: ContinuousClock.now - shownAt)
        guard wait > .zero else {
            clearNotice()
            return
        }
        let serial = noticeSerial
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            self?.lifetimeEnded(serial: serial)
        }
    }
}

struct ShellComposerSendToButton: View {
    let isActive: Bool
    let recipientName: String?
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrowshape.turn.up.right")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isActive ? Color.white : ComposerControlStyle.secondaryTint)
                .frame(width: 32, height: 32)
                .background(
                    isActive ? Color.accentColor : ComposerControlStyle.secondaryTint.opacity(0.14),
                    in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.38)
        .disabled(!isEnabled)
        .accessibilityLabel("Send To")
        .accessibilityValue(recipientName.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
        .accessibilityIdentifier("shellTerminal.composerSendTo")
    }
}
