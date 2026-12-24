import HeelerChatCore
import HeelerDomain
import SwiftUI

struct ChatSwarmTaskColumn: View {
    let context: ChatSwarmTaskContext
    let textSize: DynamicTypeSize
    let watch: ChatSwarmPageWatch
    let goBack: () -> Void
    let adopt: (ChatSwarmScroller) -> Void

    var body: some View {
        let page = context.panel.page
        ZStack(alignment: .topLeading) {
            if let selected = context.panel.selectedTask, let round = context.swarm.round(containing: selected),
                let task = round.task(selected)
            {
                ChatSwarmTaskColumnDetail(context: context, task: task, round: round, adopt: adopt)
                    .id(selected)
                    .opacity(page == nil ? 1 : 0)
                    .allowsHitTesting(page == nil)
                    .accessibilityHidden(page != nil)
                    .transition(.opacity)
            }
            if let page {
                VStack(spacing: 0) {
                    ChatSwarmPageTitle(
                        page: page, swarm: context.swarm, approvals: context.approvals, clock: context.clock,
                        goBack: goBack
                    )
                    .padding(.leading, ChatSwarmMetrics.sideReach + 4)
                    .padding(.trailing, ChatSwarmMetrics.sideReach + 8)
                    .frame(maxWidth: .infinity, minHeight: ChatSwarmMetrics.headerHeight, alignment: .leading)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .overlay(alignment: .bottom) { ChatSwarmPageLine(watch: watch) }
                    .zIndex(1)
                    ChatSwarmConversationPage(
                        swarm: context.swarm, panel: context.panel, page: page,
                        isHostConnected: context.isHostConnected, actions: context.actions, textSize: textSize,
                        font: context.font
                    )
                    .background { ChatSwarmPageProbe(page: page, watch: watch) }
                }
                .id(page.member)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.swarm.task-column")
    }
}

private struct ChatSwarmTaskColumnDetail: View {
    let context: ChatSwarmTaskContext
    let task: AgySwarmTask
    let round: AgySwarmRound
    let adopt: (ChatSwarmScroller) -> Void
    @State private var scroller = ChatSwarmScroller()
    @State private var commands = ChatSwarmTaskCommands()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = commands.update(context, scroller: scroller, reduceMotion: reduceMotion)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                heading
                ChatSwarmTaskDetail(
                    swarm: context.swarm, panel: context.panel, task: task, round: round, clock: context.clock,
                    isHostConnected: context.isHostConnected, isKeyboardUp: context.isKeyboardUp,
                    actions: context.actions, font: context.font, commands: commands, scroller: scroller)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: ChatSwarmMetrics.detailMaximumWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            .background { ChatSwarmScrollProbe(scroller: scroller) }
            .coordinateSpace(.named(ChatSwarmSpace.content))
        }
        .scrollBounceBehavior(.basedOnSize)
        .contentMargins(.trailing, ChatSwarmMetrics.sideReach, for: .scrollIndicators)
        .onScrollGeometryChange(for: ChatSwarmScroller.Geometry.self) { geometry in
            ChatSwarmScroller.Geometry(geometry)
        } action: { previous, geometry in
            scroller.scrolled(from: previous, to: geometry)
        }
        .onAppear { adopt(scroller) }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: task.title)
                .font(.title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            ChatSwarmTaskSubtitle(
                text: ChatSwarmPresentation.row(
                    task, in: round, swarm: context.swarm, approvals: context.approvals, isOpen: true,
                    now: max(context.clock, .now)),
                font: .footnote)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, ChatSwarmMetrics.textEdge(at: dynamicTypeSize))
        .padding(.trailing, ChatSwarmMetrics.layerEdge)
        .padding(.bottom, 12)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
