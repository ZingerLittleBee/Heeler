import HeelerChatCore
import HeelerCore
import HeelerDomain
import SwiftUI

struct ChatSwarmPanelHeader: View {
    let swarm: ChatSwarmModel
    let panel: ChatSwarmPanelState
    let approvals: ChatSwarmApprovalFacts
    let clock: Date
    let isColumns: Bool
    let isFullScreen: Bool
    let goBack: () -> Void
    let setFullScreen: (Bool) -> Void
    let collapse: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .leading) {
                if let page = panel.page, !isColumns {
                    ChatSwarmPageTitle(
                        page: page, swarm: swarm, approvals: approvals, clock: clock, goBack: goBack)
                        .transition(.replacingText)
                } else {
                    tabs
                        .transition(.replacingText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if panel.tab == .messages, panel.page == nil {
                ChatSwarmFilterButton(swarm: swarm, panel: panel)
            }
            ChatPanelHeaderButton(
                systemImage: isFullScreen
                    ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                label: isFullScreen ? "Exit Full Screen" : "Full Screen",
                identifier: "chat.swarm.full-screen",
                action: { setFullScreen(!isFullScreen) })
            ChatPanelHeaderButton(
                systemImage: "chevron.down", label: "Collapse Swarm", identifier: "chat.swarm.collapse",
                action: collapse)
        }
        .padding(.horizontal, 4)
        .frame(minHeight: ChatSwarmMetrics.headerHeight)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .contentShape(.rect)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.swarm.header")
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            tab(.tasks) {
                Text("Tasks", comment: "Tab of a swarm's panel that lists what its members work on.")
            }
            tab(.messages) {
                HStack(spacing: 5) {
                    Text("Messages", comment: "Tab of a swarm's panel that lists what its members wrote.")
                    ChatSwarmMessageCount(swarm: swarm)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
    }

    private func tab(_ tab: ChatSwarmPanelState.Tab, @ViewBuilder label: () -> some View) -> some View {
        let isShown = panel.tab == tab
        return Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { panel.show(tab) }
        } label: {
            label()
                .font(.footnote.weight(isShown ? .semibold : .regular))
                .foregroundStyle(isShown ? .primary : .secondary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 11)
                .frame(minHeight: 28)
                .background(isShown ? ThemeVeil.control : Color.clear, in: .capsule)
                .padding(.horizontal, 3)
                .frame(minHeight: ChatSwarmMetrics.headerHeight)
                .contentShape(.rect)
        }
        .buttonStyle(ChatSwarmPressStyle())
        .hoverEffect(.highlight)
        .accessibilityAddTraits(isShown ? .isSelected : [])
        .accessibilityIdentifier(tab == .tasks ? "chat.swarm.tab.tasks" : "chat.swarm.tab.messages")
    }
}

private struct ChatSwarmMessageCount: View {
    let swarm: ChatSwarmModel

    var body: some View {
        Text(swarm.posts.count, format: .number)
            .fontWeight(.regular)
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }
}

struct ChatSwarmPageTitle: View {
    let page: ChatSwarmPanelState.Page
    let swarm: ChatSwarmModel
    let approvals: ChatSwarmApprovalFacts
    let clock: Date
    let goBack: () -> Void

    var body: some View {
        let parts = self.parts
        HStack(spacing: 0) {
            Button(action: goBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: ChatSwarmMetrics.headerHeight)
                    .padding(.leading, 4)
                    .contentShape(.rect)
            }
            .buttonStyle(ChatSwarmPressStyle())
            .hoverEffect(.highlight)
            .accessibilityLabel(Text("Back"))
            .accessibilityIdentifier("chat.swarm.back")
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: page.member)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if !parts.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        ForEach((1...parts.count).reversed(), id: \.self) { @Sendable count in
                            MainActorContent {
                                Text(verbatim: parts.prefix(count).joined(separator: " · "))
                                    .lineLimit(1)
                            }
                        }
                    }
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: ([page.member] + parts).joinedAsPhrases()))
            .accessibilityAddTraits(.isHeader)
        }
    }

    private var parts: [String] {
        guard let member = swarm.member(page.member) else { return [] }
        return ChatSwarmPresentation.memberSubtitle(
            member, swarm: swarm, approvals: approvals, now: max(clock, .now)
        )
        .filter { !$0.isEmpty }
    }
}

struct ChatSwarmHeaderLine: View {
    let list: ChatSwarmScroller?
    let detail: ChatSwarmScroller?
    let showsDetail: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Divider()
            .opacity(isShown ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isShown)
            .accessibilityHidden(true)
    }

    private var isShown: Bool {
        if let list, list.isUnderHeader, list.pinnedTitle == nil { return true }
        return showsDetail && detail?.isUnderHeader == true
    }
}
