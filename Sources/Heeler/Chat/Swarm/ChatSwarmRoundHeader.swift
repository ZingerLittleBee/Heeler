import HeelerChatCore
import HeelerCore
import HeelerDomain
import SwiftUI

struct ChatSwarmOlderRoundLine: View, Equatable {
    let id: Int
    let title: String
    let meta: String
    let isOpen: Bool
    let showsLine: Bool
    let commands: ChatSwarmTaskCommands
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.meta == rhs.meta && lhs.isOpen == rhs.isOpen
            && lhs.showsLine == rhs.showsLine
    }

    var body: some View {
        Button {
            commands.toggleRound(id)
        } label: {
            HStack(spacing: ChatSwarmMetrics.iconGap) {
                ChatSwarmRoundLineLayout(isStacked: dynamicTypeSize.isAccessibilitySize) {
                    Text(verbatim: title)
                        .fontWeight(isOpen ? .semibold : .regular)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: meta)
                        .monospacedDigit()
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
                }
                ChatSwarmChevron(isOpen: isOpen)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.horizontal, ChatSwarmMetrics.layerEdge)
            .frame(minHeight: 40)
            .contentShape(.rect)
        }
        .buttonStyle(ChatSwarmPressStyle())
        .hoverEffect(.highlight)
        .chatRowDivider(showsLine, inset: ChatSwarmMetrics.layerEdge)
        .accessibilityLabel(Text(verbatim: [title, meta].joinedAsPhrases()))
        .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
        .accessibilityIdentifier("chat.swarm.round.\(id)")
    }
}

struct ChatSwarmRoundTitle: View, Equatable {
    let title: String
    let meta: String
    let showsLine: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title && lhs.meta == rhs.meta && lhs.showsLine == rhs.showsLine
    }

    var body: some View {
        let isStacked = dynamicTypeSize.isAccessibilitySize
        ChatSwarmRoundLineLayout(isStacked: isStacked) {
            Text(verbatim: title)
                .fontWeight(.semibold)
                .lineLimit(isStacked ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: isStacked ? spokenMeta : meta)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .multilineTextAlignment(isStacked ? .leading : .trailing)
                .fixedSize(horizontal: !isStacked, vertical: true)
        }
        .font(.subheadline)
        .padding(.top, 10)
        .padding(.horizontal, ChatSwarmMetrics.layerEdge)
        .padding(.bottom, isStacked ? 8 : 4)
        .chatRowDivider(showsLine, inset: ChatSwarmMetrics.layerEdge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [title, spokenMeta].joinedAsPhrases()))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("chat.swarm.current-round")
    }

    private var spokenMeta: String {
        meta.replacingOccurrences(of: "\n", with: " · ")
    }
}

private struct ChatSwarmRoundLineLayout<Content: View>: View {
    let isStacked: Bool
    @ViewBuilder let content: Content

    var body: some View {
        let layout =
            isStacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: ChatSwarmMetrics.iconGap))
        layout { content }
    }
}

struct ChatSwarmRoundConclusion: View {
    let round: AgySwarmRound
    let panel: ChatSwarmPanelState
    let commands: ChatSwarmTaskCommands
    @State private var folds = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if round.isWrappingUp {
                Text(verbatim: ChatSwarmPresentation.conclusion(of: round) ?? "")
                    .font(.body)
            } else if let conclusion = round.conclusion {
                let isOpen = panel.openTexts.contains(key)
                ChatSwarmText(
                    source: conclusion, id: key, isOpen: isOpen, known: [], foldable: { folds = $0 })
                if folds {
                    ChatSwarmFoldButton(isOpen: isOpen) {
                        commands.toggleText(key, row: .conclusion(round.id))
                    }
                    .padding(.bottom, -4)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
        .padding(.horizontal, ChatSwarmMetrics.layerEdge)
        .padding(.bottom, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.swarm.conclusion")
    }

    private var key: String { "conclusion-\(round.id)" }
}

struct ChatSwarmFoldButton: View {
    let isOpen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            (isOpen ? Text("Show less") : Text("Show all"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(minHeight: 30)
                .padding(.trailing, 14)
                .contentShape(.rect)
        }
        .buttonStyle(ChatSwarmPressStyle())
    }
}

struct ChatSwarmRoundNotice: View {
    let text: String
    let reminder: ChatSwarmReminder?
    let commands: ChatSwarmTaskCommands
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let isStacked = dynamicTypeSize.isAccessibilitySize
        let column = ChatSwarmMetrics.scaledIconColumn(at: dynamicTypeSize)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: ChatSwarmMetrics.iconGap) {
                ChatSwarmGlyph(kind: .trouble)
                    .frame(width: column)
                    .accessibilityHidden(true)
                Text(verbatim: text)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(ChatBackgroundWorkPalette.statusInk(.failed))
                    .lineLimit(isStacked ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !isStacked { button }
            }
            .frame(minHeight: 44)
            if isStacked {
                button.padding(.leading, column + ChatSwarmMetrics.iconGap)
            }
        }
        .padding(.horizontal, ChatSwarmMetrics.layerEdge)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.swarm.notice")
    }

    @ViewBuilder
    private var button: some View {
        if let reminder {
            ChatSwarmTaskReminderButton(title: reminder.button) { commands.remind(reminder) }
        }
    }
}

struct ChatSwarmRoundNarration: View, Equatable {
    let round: Int
    let narrator: String
    let text: String
    let isSelected: Bool
    let commands: ChatSwarmTaskCommands
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.round == rhs.round && lhs.narrator == rhs.narrator && lhs.text == rhs.text
            && lhs.isSelected == rhs.isSelected
    }

    var body: some View {
        let column = ChatSwarmMetrics.scaledIconColumn(at: dynamicTypeSize)
        Button {
            commands.openMember(narrator, round: round)
        } label: {
            HStack(spacing: ChatSwarmMetrics.iconGap) {
                Image(systemName: "doc.text")
                    .font(.subheadline)
                    .frame(width: column)
                    .accessibilityHidden(true)
                Text(verbatim: text)
                    .font(.subheadline)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ChatSwarmChevron()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, ChatSwarmMetrics.layerEdge)
            .frame(minHeight: 40)
            .contentShape(.rect)
        }
        .buttonStyle(ChatSwarmPressStyle())
        .hoverEffect(.highlight)
        .background { ChatSwarmSelection(isShown: isSelected) }
        .accessibilityLabel(Text("Narrator: \(text)", comment: "VoiceOver: the newest summary a swarm's narrator wrote."))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("chat.swarm.narration")
    }
}

struct ChatSwarmGroupHeading: View, Equatable {
    let title: String
    let count: String?
    let done: Int
    let total: Int
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title && lhs.count == rhs.count && lhs.done == rhs.done && lhs.total == rhs.total
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ChatSwarmMetrics.iconGap) {
            Text(verbatim: title)
                .fontWeight(.semibold)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let count {
                Text(verbatim: count)
                    .monospacedDigit()
                    .fixedSize()
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .padding(.top, 18)
        .padding(.horizontal, ChatSwarmMetrics.layerEdge)
        .padding(.bottom, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("chat.swarm.group")
    }

    private var spoken: Text {
        count == nil
            ? Text(verbatim: title)
            : Text(
                "\(title), \(done) of \(total) done",
                comment: "VoiceOver: a group of swarm tasks and how many of them are done.")
    }
}

struct ChatSwarmSelection: View {
    let isShown: Bool

    var body: some View {
        if isShown {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(ThemeVeil.strip)
                .padding(.vertical, 2)
                .padding(.horizontal, ChatSwarmMetrics.sideReach + 6)
        }
    }
}
