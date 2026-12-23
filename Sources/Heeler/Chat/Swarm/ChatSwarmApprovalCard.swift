import HeelerChatCore
import HeelerDomain
import SwiftUI

struct ChatSwarmApprovalCard: View {
    let store: AgyMemberApprovalStore
    let maxHeight: CGFloat
    let openMember: (String) -> Void
    var openTerminal: (() -> Void)? = nil

    var body: some View {
        if let item = store.current {
            ChatSwarmApprovalRequestCard(
                item: item, store: store, maxHeight: maxHeight, openMember: openMember, openTerminal: openTerminal)
                .id(item.id)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("chat.swarm.approval-card")
        }
    }
}

private struct ChatSwarmApprovalRequestCard: View {
    let item: AgyMemberApprovalStore.Item
    let store: AgyMemberApprovalStore
    let maxHeight: CGFloat
    let openMember: (String) -> Void
    let openTerminal: (() -> Void)?
    @State private var buttonsHeight: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var subject: AgyMemberApproval.Subject { item.request.subject }
    private var offersAnswer: Bool { store.offersAnswer(to: item) }
    private var offersTerminal: Bool { !offersAnswer || item.request.changesAreMissing }
    private var isReady: Bool { store.phase == .ready && store.isLive }

    private var isSending: Bool {
        if case .sending = store.phase { return true }
        return false
    }

    private var position: String? {
        store.items.count > 1 ? "1/\(store.items.count)" : nil
    }

    private var notice: String? {
        offersAnswer
            ? store.notice : String(localized: "Heeler can't answer this request. Answer it in the terminal.")
    }

    private var contentMaxHeight: CGFloat {
        offersAnswer ? max(maxHeight - buttonsHeight - 10, 96) : maxHeight
    }

    var body: some View {
        let isLarge = dynamicTypeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                BlockedCardHeader(
                    symbol: subject.symbol, title: subject.title, detail: position, isActing: isSending,
                    collapse: { store.putAside() })
                member
                    .padding(.top, isLarge ? 0 : -6)
            }
            .padding(.bottom, isLarge ? 0 : -4)
            if !subject.target.isEmpty || !item.request.changes.isEmpty || item.request.changesAreMissing {
                BlockedScrollingContent(maxHeight: contentMaxHeight) {
                    VStack(alignment: .leading, spacing: 10) {
                        content
                    }
                }
            }
            if offersAnswer {
                buttons
                    .disabled(!isReady)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { buttonsHeight = $0 }
            }
            BlockedCardFooter(
                notice: notice, isReady: isReady, openTerminal: offersTerminal ? openTerminal : nil)
        }
        .onAppear { store.cardDidAppear() }
    }

    private var member: some View {
        Button {
            openMember(item.member)
        } label: {
            underTitle {
                HStack(spacing: 6) {
                    Text(verbatim: item.member)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 28)
            .padding(.vertical, 8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.vertical, -8)
        .accessibilityHint("Opens the member's conversation")
        .accessibilityIdentifier("chat.swarm.approval-card.member")
    }

    @ViewBuilder
    private var content: some View {
        switch subject {
        case .command:
            ChatTerminalText(text: item.request.shownTarget, isCommand: true)
        case .editFile, .createFile:
            underTitle {
                Text(verbatim: item.request.shownTarget)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, -4)
            .padding(.bottom, -2)
            if !item.request.changes.isEmpty {
                BlockedChangeBox(lines: item.request.changes, marksChanges: true)
                if item.request.changesAreCut {
                    Text("Diff excerpt")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if item.request.changesAreMissing {
                underTitle {
                    Text("Heeler can't show this change.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .other:
            ChatTerminalText(text: item.request.shownTarget)
        case .question(let question):
            BlockedCardText(question)
        }
    }

    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                answerButton(allow: false, isStacked: false)
                answerButton(allow: true, isStacked: false)
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                answerButton(allow: true, isStacked: true)
                answerButton(allow: false, isStacked: true)
            }
        }
    }

    private func answerButton(allow: Bool, isStacked: Bool) -> some View {
        Button {
            Task { await store.answer(allow: allow, id: item.id) }
        } label: {
            Text(allow ? "Approve" : "Decline")
                .frame(maxWidth: allow || isStacked ? .infinity : nil)
                .padding(.horizontal, allow || isStacked ? 0 : 4)
        }
        .buttonStyle(BlockedButtonStyle(tone: allow ? .filled : .destructive))
        .accessibilityIdentifier(allow ? "chat.swarm.approval-card.approve" : "chat.swarm.approval-card.decline")
    }

    private func underTitle<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            BlockedCardSymbol(name: subject.symbol)
                .hidden()
            content()
        }
    }
}

private extension AgyMemberApproval.Subject {
    var title: String {
        switch self {
        case .command: String(localized: "Wants to run a command")
        case .editFile: String(localized: "Wants to edit a file")
        case .createFile: String(localized: "Wants to create a file")
        case .other(let tool, _):
            tool.isEmpty ? String(localized: "Wants to use a tool") : String(localized: "Wants to use \(tool)")
        case .question: String(localized: "Has a question")
        }
    }

    var symbol: String {
        switch self {
        case .command: "terminal"
        case .editFile, .createFile: "pencil"
        case .other: "hand.raised"
        case .question: "questionmark.circle"
        }
    }
}
