import Observation
import SwiftUI
import HeelerCore
import HeelerChatCore
import HeelerDomain

struct ChatConversationFeed: Equatable {
    var revision: Int
    var older: ChatOlderHistory
    var signals: ChatTurnSignals
    var isReady: Bool
}

@MainActor
@Observable
private final class ChatConversationControls {
    var isFollowing = true
    var canJumpToPreviousMessage = false
    var canCollapseTrajectory = false
}

struct ChatConversationTimeline: View {
    let feed: ChatConversationFeed
    let entries: @MainActor () -> [ChatEntry]
    let isCovered: Bool
    let bottomEdge: ChatTimelineBottomEdge
    var followRequest = 0
    var extendsUnderBottom = false
    var restsAtTop = false
    var controlsBottomPadding: CGFloat = 0
    let textSize: DynamicTypeSize?
    let font: ChatFontOption
    let actions: ChatTimelineActions

    @State private var timeline = ChatTimelineModel()
    @State private var controls = ChatConversationControls()
    @State private var jumpRequest = 0
    @State private var previousMessageRequest = 0
    @State private var nextMessageRequest = 0
    @State private var topJumpRequest = 0
    @State private var isHoldingTopJump = false
    @State private var collapseRequest = 0
    @State private var collapseControlHeight: CGFloat = 0

    var body: some View {
        ZStack {
            list
                .ignoresSafeArea(.container, edges: extendsUnderBottom ? .bottom : [])
                .opacity(isCovered ? 0 : 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            ChatConversationFloatingControls(
                controls: controls,
                isReady: timeline.state.isReady && !isCovered,
                isHoldingTopJump: isHoldingTopJump,
                onCollapseHeightChange: { collapseControlHeight = $0 },
                collapse: { collapseRequest += 1 },
                jumpPrevious: { previousMessageRequest += 1 },
                jumpTop: { topJumpRequest += 1 },
                jumpTopHoldingChanged: { isHoldingTopJump = $0 },
                jumpNext: { nextMessageRequest += 1 },
                jumpLatest: { jumpRequest += 1 }
            )
            .padding(.bottom, controlsBottomPadding)
        }
        .onChange(of: feed, initial: true) { _, feed in
            show(feed)
        }
    }

    private var list: some View {
        ChatTimelineView(
            state: timeline.state,
            timelineModel: timeline,
            jumpRequest: jumpRequest,
            previousMessageRequest: previousMessageRequest,
            nextMessageRequest: nextMessageRequest,
            topJumpRequest: topJumpRequest,
            isHoldingTopJump: isHoldingTopJump,
            followRequest: followRequest,
            collapseRequest: collapseRequest,
            bottomEdge: bottomEdge,
            collapseControlClearance: collapseControlHeight,
            jumpControlClearance: AgentDetailHeader.controlSize,
            restsAtTop: restsAtTop,
            textSize: textSize,
            font: font,
            hidesFromAccessibility: isCovered,
            actions: timelineActions)
    }

    private var timelineActions: ChatTimelineActions {
        let controls = controls
        var merged = actions
        merged.followingChanged = { controls.isFollowing = $0 }
        merged.collapseAvailabilityChanged = { controls.canCollapseTrajectory = $0 }
        merged.previousMessageAvailabilityChanged = { controls.canJumpToPreviousMessage = $0 }
        return merged
    }

    private func show(_ feed: ChatConversationFeed) {
        timeline.updateIfNeeded(
            conversation: 0,
            input: ChatTimelineInput(entries: entries(), older: feed.older, entriesRevision: feed.revision),
            signals: feed.signals,
            isReady: feed.isReady)
    }
}

private struct ChatConversationFloatingControls: View {
    let controls: ChatConversationControls
    let isReady: Bool
    let isHoldingTopJump: Bool
    let onCollapseHeightChange: (CGFloat) -> Void
    let collapse: () -> Void
    let jumpPrevious: () -> Void
    let jumpTop: () -> Void
    let jumpTopHoldingChanged: (Bool) -> Void
    let jumpNext: () -> Void
    let jumpLatest: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            Spacer(minLength: 0)
            ChatCollapseTrajectoryButton(
                isVisible: isReady && controls.canCollapseTrajectory,
                action: collapse)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onCollapseHeightChange($0) }
            ChatMessageJumpControl(
                showsPrevious: isReady && (controls.canJumpToPreviousMessage || isHoldingTopJump),
                showsLatest: isReady && !controls.isFollowing,
                jumpPrevious: jumpPrevious,
                jumpTop: jumpTop,
                jumpTopHoldingChanged: jumpTopHoldingChanged,
                jumpNext: jumpNext,
                jumpLatest: jumpLatest)
        }
        .padding(.leading, ChatTimelineMetrics.horizontalPadding)
        .padding(.trailing, max(0, ChatTimelineMetrics.horizontalPadding - ChatMessageJumpControl.hitInset))
        .frame(maxWidth: ChatTimelineMetrics.maximumContentWidth)
        .frame(maxWidth: .infinity)
    }
}
