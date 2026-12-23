import HeelerChatCore
import HeelerCore
import HeelerDomain
import SwiftUI

struct ChatSwarmTaskRow: View, Equatable {
    let id: Int
    let title: String
    let text: ChatSwarmRowText
    let isOpen: Bool
    let isSelected: Bool
    let selects: Bool
    let commands: ChatSwarmTaskCommands
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.text == rhs.text && lhs.isOpen == rhs.isOpen
            && lhs.isSelected == rhs.isSelected && lhs.selects == rhs.selects
    }

    var body: some View {
        Group {
            if isStacked {
                VStack(alignment: .leading, spacing: 0) {
                    disclosure
                    reminder
                        .padding(.leading, ChatSwarmMetrics.textEdge(at: dynamicTypeSize))
                        .padding(.bottom, 8)
                }
            } else {
                HStack(spacing: ChatSwarmMetrics.iconGap) {
                    disclosure
                    reminder
                }
            }
        }
        .padding(.trailing, ChatSwarmMetrics.layerEdge)
        .accessibilityElement(children: .contain)
    }

    private var isStacked: Bool { dynamicTypeSize.isAccessibilitySize }

    private var disclosure: some View {
        Button {
            commands.tap(id)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: ChatSwarmMetrics.iconGap) {
                glyph
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(.body.weight(text.isStrong ? .semibold : .regular))
                        .foregroundStyle(text.isQuiet && !isSelected ? .secondary : .primary)
                        .lineLimit(isStacked ? nil : isOpen ? 4 : 2)
                    ChatSwarmTaskSubtitle(text: text)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if text.reminder == nil || isStacked { chevron }
            }
            .padding(.vertical, 11)
            .padding(.leading, ChatSwarmMetrics.layerEdge)
            .contentShape(.rect)
        }
        .buttonStyle(ChatSwarmPressStyle())
        .hoverEffect(.highlight)
        .accessibilityLabel(Text(verbatim: text.spoken))
        .accessibilityValue(spokenState)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("chat.swarm.task.\(id)")
    }

    private var glyph: some View {
        let column = ChatSwarmMetrics.scaledIconColumn(at: dynamicTypeSize)
        let center = titleCenter
        return ChatSwarmGlyph(kind: text.glyph)
            .frame(width: column)
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + center }
            .accessibilityHidden(true)
    }

    private var chevron: some View {
        let center = titleCenter
        return ChatSwarmChevron(isOpen: isOpen && !selects)
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + center }
    }

    private var titleCenter: CGFloat {
        ChatSwarmMetrics.lineCenter(of: .body, at: dynamicTypeSize)
    }

    private var spokenState: Text {
        if selects { return Text(verbatim: "") }
        return isOpen ? Text("Expanded") : Text("Collapsed")
    }

    @ViewBuilder
    private var reminder: some View {
        if let reminder = text.reminder {
            ChatSwarmTaskReminderButton(title: reminder.button) { commands.remind(reminder) }
        }
    }
}

struct ChatSwarmTaskSubtitle: View {
    let text: ChatSwarmRowText
    var font = Font.subheadline
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                Text(verbatim: text.subtitle + (tail ?? ""))
                    .lineLimit(text.isError ? nil : 3)
            } else {
                HStack(spacing: 0) {
                    Text(verbatim: text.subtitle)
                        .lineLimit(1)
                    if let tail {
                        Text(verbatim: tail)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
        }
        .font(font)
        .monospacedDigit()
        .foregroundStyle(
            text.isError
                ? AnyShapeStyle(ChatBackgroundWorkPalette.statusInk(.failed)) : AnyShapeStyle(.secondary))
    }

    private var tail: String? {
        guard let tail = text.subtitleTail, !tail.isEmpty else { return nil }
        return tail.first == " " ? tail : " · " + tail
    }
}

struct ChatSwarmTaskItem: View, Equatable {
    let task: AgySwarmTask
    let round: AgySwarmRound
    let text: ChatSwarmRowText
    let isOpen: Bool
    let isSelected: Bool
    let showsLine: Bool
    let selects: Bool
    let context: ChatSwarmTaskContext
    let commands: ChatSwarmTaskCommands
    let scroller: ChatSwarmScroller
    @State private var isPinned = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.themeColors) private var themeColors

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        !lhs.isOpen && !rhs.isOpen && lhs.task.id == rhs.task.id && lhs.task.title == rhs.task.title
            && lhs.text == rhs.text && lhs.isSelected == rhs.isSelected && lhs.showsLine == rhs.showsLine
            && lhs.selects == rhs.selects
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            title
                .zIndex(1)
            if isOpen {
                ChatSwarmTaskDetail(
                    swarm: context.swarm, panel: context.panel, task: task, round: round, clock: context.clock,
                    isHostConnected: context.isHostConnected, isKeyboardUp: context.isKeyboardUp,
                    actions: context.actions, font: context.font, commands: commands, scroller: scroller)
                    .transition(.opacity)
            }
        }
        .coordinateSpace(.named(ChatSwarmSpace.item))
        .clipped()
        .chatRowDivider(showsLine, inset: ChatSwarmMetrics.textEdge(at: dynamicTypeSize))
        .onDisappear { pin(nil) }
        .onChange(of: isOpen) { _, isOpen in
            if !isOpen { pin(nil) }
        }
    }

    private var title: some View {
        let isOpen = self.isOpen
        let pins = isOpen && !dynamicTypeSize.isAccessibilitySize
        return ChatSwarmTaskRow(
            id: task.id, title: task.title, text: text, isOpen: isOpen, isSelected: isSelected,
            selects: selects, commands: commands
        )
        .equatable()
        .background { ChatSwarmSelection(isShown: isSelected) }
        .background {
            if isOpen { themeColors.background }
        }
        .overlay(alignment: .bottom) {
            Divider()
                .opacity(isPinned ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isPinned)
        }
        .visualEffect { content, proxy in
            content.offset(y: pins ? ChatSwarmPinning.titleOffset(proxy) : 0)
        }
        .onGeometryChange(for: CGFloat?.self) { proxy in
            pins && ChatSwarmPinning.titleOffset(proxy) > 0.5 ? proxy.size.height : nil
        } action: { height in
            pin(height)
        }
    }

    private func pin(_ height: CGFloat?) {
        if isPinned != (height != nil) { isPinned = height != nil }
        scroller.setPinnedTitle(task.id, height: height)
    }
}

enum ChatSwarmPinning {
    static func titleOffset(_ proxy: GeometryProxy) -> CGFloat {
        guard let viewport = proxy.bounds(of: .scrollView(axis: .vertical)),
            viewport.height >= ChatSwarmMetrics.pinningHeight,
            let item = proxy.bounds(of: .named(ChatSwarmSpace.item))
        else { return 0 }
        let room = item.maxY - proxy.size.height - ChatSwarmMetrics.footerHeight
        return min(max(0, viewport.minY), max(0, room))
    }

    static func footerOffset(_ proxy: GeometryProxy) -> CGFloat {
        guard let viewport = proxy.bounds(of: .scrollView(axis: .vertical)),
            viewport.height >= ChatSwarmMetrics.pinningHeight,
            let detail = proxy.bounds(of: .named(ChatSwarmSpace.detail))
        else { return 0 }
        return max(min(0, viewport.maxY - proxy.size.height), min(0, detail.minY))
    }
}
