import HeelerChatCore
import HeelerCore
import HeelerDomain
import SwiftUI

struct ChatSwarmStrip {
    let model: ChatSwarmModel
    let panel: ChatSwarmPanelState
    let stage: ChatSwarmStage
    let approvals: ChatSwarmApprovalFacts
    let isPanelShown: Bool
    let offersActions: Bool
    let open: () -> Void
    let remind: (ChatSwarmReminder) -> Void
    let showApproval: () -> Void

    @MainActor
    var showsLine: Bool { !isPanelShown && (stage.restsAsLine || stage.isTight) }

    @MainActor
    func line(at date: Date) -> ChatSwarmLine? {
        ChatSwarmPresentation.line(
            model, approvals: approvals, acknowledged: panel.acknowledged, now: max(date, .now))
    }

    func isAlert(_ line: ChatSwarmLine) -> Bool {
        line.isError || line.offersShow || line.reminder != nil || approvals.sendingTo != nil
    }

    func action(for line: ChatSwarmLine) -> ChatSwarmLineAction? {
        guard offersActions, approvals.sendingTo == nil else { return nil }
        if line.offersShow {
            return ChatSwarmLineAction(title: String(localized: "Show"), perform: showApproval)
        }
        guard let reminder = line.reminder else { return nil }
        return ChatSwarmLineAction(title: reminder.button) { remind(reminder) }
    }
}

struct ChatSwarmLineAction {
    let title: String
    let perform: () -> Void
}

struct ChatSwarmLineRow: View {
    let strip: ChatSwarmStrip
    let isCondensed: Bool

    var body: some View {
        TimelineView(.everyMinute) { context in
            ChatSwarmLineContent(strip: strip, isCondensed: isCondensed, date: context.date)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [stage = strip.stage] height in
            stage.lineDidMeasure(height, isCondensed: isCondensed)
        }
    }
}

private struct ChatSwarmLineContent: View {
    let strip: ChatSwarmStrip
    let isCondensed: Bool
    let date: Date
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var glyphColumn = ChatSwarmMetrics.iconColumn

    private static let restingHeight: CGFloat = 60
    private static let condensedHeight: CGFloat = 44

    private var isStacked: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        if let line = strip.line(at: date) {
            let action = strip.action(for: line)
            Group {
                if isStacked {
                    VStack(alignment: .leading, spacing: 0) {
                        opener(line, showsChevron: action == nil)
                        if let action {
                            ChatSwarmLinePill(action: action)
                                .padding(.leading, ChatSwarmMetrics.edge + glyphColumn + ChatSwarmMetrics.iconGap)
                                .padding(.bottom, 8)
                        }
                    }
                } else {
                    HStack(spacing: ChatSwarmMetrics.iconGap) {
                        opener(line, showsChevron: action == nil)
                        if let action {
                            ChatSwarmLinePill(action: action)
                                .transition(.opacity)
                        }
                    }
                }
            }
            .padding(.trailing, ChatSwarmMetrics.edge)
            .accessibilityElement(children: .contain)
        }
    }

    private func opener(_ line: ChatSwarmLine, showsChevron: Bool) -> some View {
        Button(action: strip.open) {
            HStack(spacing: ChatSwarmMetrics.iconGap) {
                ChatSwarmGlyph(kind: line.glyph, spins: line.spins)
                    .frame(width: glyphColumn)
                Group {
                    if isCondensed {
                        condensedText(line)
                    } else {
                        restingText(line)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if showsChevron {
                    Image(systemName: "chevron.up")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .tertiaryLabel))
                        .frame(width: 12)
                }
            }
            .padding(.vertical, isStacked ? 10 : 0)
            .padding(.leading, ChatSwarmMetrics.edge)
            .frame(minHeight: isCondensed ? Self.condensedHeight : Self.restingHeight)
            .contentShape(.rect)
        }
        .buttonStyle(ChatSwarmLinePressStyle())
        .hoverEffect(.highlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: line.spoken))
        .accessibilityHint(Text("Opens the panel"))
        .accessibilityAddTraits(line.spins ? [.isButton, .updatesFrequently] : .isButton)
        .accessibilityIdentifier("chat.swarm.line")
    }

    private func restingText(_ line: ChatSwarmLine) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: line.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(isStacked ? nil : 1)
            ChatSwarmLineDetail(line: line)
        }
        .multilineTextAlignment(.leading)
    }

    @ViewBuilder
    private func condensedText(_ line: ChatSwarmLine) -> some View {
        let round = strip.model.round(line.roundID)
        Group {
            if strip.isAlert(line) || line.glyph == .reading {
                ChatSwarmLineDetail(line: line, isProminent: true)
            } else if round?.isWrappingUp == true {
                Text("Agent is wrapping up…")
            } else if round?.isFinished == true {
                Text("All done")
            } else {
                HStack(spacing: ChatSwarmMetrics.iconGap) {
                    Text(verbatim: line.title)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let round, round.total > 1 {
                        Text(verbatim: "\(round.done)/\(round.total)")
                            .fontWeight(.regular)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                }
            }
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.primary)
        .lineLimit(1)
    }
}

private struct ChatSwarmLineDetail: View {
    let line: ChatSwarmLine
    var isProminent = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var tail: String? {
        guard let tail = line.detailTail, !tail.isEmpty else { return nil }
        return tail.first == " " ? tail : " · " + tail
    }

    private var ink: Color {
        if line.isError { return ChatBackgroundWorkPalette.statusInk(.failed) }
        return isProminent ? .primary : .secondary
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                Text(verbatim: line.detail + (tail ?? ""))
                    .lineLimit(3)
            } else {
                HStack(spacing: 0) {
                    Text(verbatim: line.detail)
                        .lineLimit(1)
                    if let tail {
                        Text(verbatim: tail)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
        }
        .font(.footnote.weight(isProminent ? .medium : .regular))
        .monospacedDigit()
        .foregroundStyle(ink)
    }
}

struct ChatSwarmLinePill: View {
    let action: ChatSwarmLineAction

    var body: some View {
        Button(action: action.perform) {
            Text(verbatim: action.title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(ThemeVeil.control, in: .capsule)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(.rect)
        }
        .buttonStyle(ChatSwarmLinePressStyle())
        .hoverEffect(.highlight)
        .fixedSize()
        .accessibilityIdentifier("chat.swarm.line.action")
    }
}

private struct ChatSwarmLinePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

struct ChatSwarmNote: View {
    let strip: ChatSwarmStrip
    @Environment(\.themeColors) private var themeColors

    private static let cornerRadius: CGFloat = 16

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        TimelineView(.everyMinute) { context in
            ChatSwarmNoteContent(strip: strip, date: context.date)
        }
        .clipShape(shape)
        .themeGlass(in: shape, theme: themeColors)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [stage = strip.stage] height in
            if height > 0, stage.noteHeight != height { stage.noteHeight = height }
        }
    }
}

private struct ChatSwarmNoteContent: View {
    let strip: ChatSwarmStrip
    let date: Date
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var glyphColumn = ChatSwarmMetrics.iconColumn

    var body: some View {
        if let line = strip.line(at: date), strip.isAlert(line) {
            let action = strip.action(for: line)
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(spacing: ChatSwarmMetrics.iconGap))
            layout {
                HStack(spacing: ChatSwarmMetrics.iconGap) {
                    ChatSwarmGlyph(kind: line.glyph, spins: line.spins)
                        .frame(width: glyphColumn)
                    ChatSwarmLineDetail(line: line, isProminent: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 10 : 0)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: line.spoken))
                .accessibilityIdentifier("chat.swarm.note")
                if let action {
                    ChatSwarmLinePill(action: action)
                }
            }
            .padding(.horizontal, ChatSwarmMetrics.edge)
            .frame(minHeight: 44)
            .accessibilityElement(children: .contain)
        }
    }
}
