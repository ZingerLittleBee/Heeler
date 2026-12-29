import SwiftUI
import HeelerDomain

struct AgentCloseUndoOverlay: View {
    let console: ConsoleStore
    var bottomRoom: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let pending = console.pendingAgentClose {
                AgentCloseUndoBar(
                    pending: pending,
                    detailRows: pending.detailRows(layout: console.rowLayout(for: pending.agent.hostID)),
                    onToggleDone: {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                            console.toggleDeferredCloseMarkedDone()
                        }
                    },
                    onUndo: {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                            console.undoDeferredClose()
                        }
                    },
                    onDismiss: {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                            console.commitPendingAgentCloseNow()
                        }
                    }
                )
                .padding(.bottom, bottomRoom)
                .id(pending.id)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: console.pendingAgentClose?.id)
    }
}

private struct AgentCloseUndoBar: View {
    let pending: PendingAgentClose
    let detailRows: [[RenderedToken]]
    let onToggleDone: () -> Void
    let onUndo: () -> Void
    let onDismiss: () -> Void

    @State private var dragOffset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.themeColors) private var themeColors

    private static let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    AgentKindBadge(mark: AgentKindMark(kind: pending.agent.agent.kind), size: 34)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(pending.title)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        ForEach(Array(detailRows.enumerated()), id: \.offset) { _, row in
                            AgentRowText(tokens: row, isSecondary: true)
                                .font(.footnote)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Text("Agent Closed")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(accessibilityDescription))
                Spacer(minLength: 8)
                Button(action: onUndo) {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                        .font(.subheadline.weight(.semibold))
                        .labelStyle(AgentCloseUndoLabelStyle())
                        .padding(.horizontal, 14)
                        .frame(minHeight: 36)
                        .background(.tint.opacity(0.15), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .hoverEffect(.highlight)
                .accessibilityIdentifier("console.closeUndoBar.undo")
            }
            if pending.canMarkDone {
                Toggle(isOn: Binding(get: { pending.isMarkedDone }, set: { _ in onToggleDone() })) {
                    Label {
                        Text(pending.isMarkedDone ? "Marked Done" : "Mark Done")
                    } icon: {
                        Image(systemName: pending.isMarkedDone ? "checkmark.circle.fill" : "checkmark.circle")
                            .foregroundStyle(pending.isMarkedDone ? Color.green : Color.secondary)
                            .accessibilityHidden(true)
                    }
                    .font(.subheadline.weight(.medium))
                    .labelStyle(AgentCloseUndoLabelStyle())
                    .foregroundStyle(pending.isMarkedDone ? Color.green : Color.primary)
                    .padding(.leading, 9)
                    .padding(.trailing, 12)
                    .frame(minHeight: 32)
                    .background(
                        pending.isMarkedDone
                            ? AnyShapeStyle(Color.green.opacity(0.16))
                            : AnyShapeStyle(.fill.tertiary),
                        in: Capsule()
                    )
                    .contentShape(Capsule())
                }
                .toggleStyle(.button)
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel(Text("Mark Done"))
                .accessibilityHint(Text("Marks this Agent's conversation Done in Resume Conversation."))
                .accessibilityIdentifier("console.closeUndoBar.markDone")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 12)
        .overlay(alignment: .bottomLeading) {
            if let deadline = pending.undoDeadline {
                AgentCloseUndoCountdown(deadline: deadline, window: pending.undoWindow)
            }
        }
        .clipShape(Self.shape)
        .themeGlass(in: Self.shape, theme: themeColors)
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .frame(maxWidth: 520)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .offset(y: max(0, dragOffset))
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in
                    dragOffset = max(0, value.translation.height)
                }
                .onEnded { value in
                    if value.translation.height > 24 || value.predictedEndTranslation.height > 48 {
                        onDismiss()
                    } else {
                        withAnimation(reduceMotion ? nil : .snappy) {
                            dragOffset = 0
                        }
                    }
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("console.closeUndoBar")
        .onAppear {
            AccessibilityNotification.Announcement(
                String(localized: "Closed \(pending.title). Undo available.")
            ).post()
        }
    }

    private var accessibilityDescription: String {
        let rows = detailRows.map { $0.map(\.text).joined() }
        return ([String(localized: "Closed \(pending.title)")] + rows).joined(separator: ", ")
    }
}

private struct AgentCloseUndoLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            configuration.title
        }
    }
}

private struct AgentCloseUndoCountdown: View {
    let deadline: Date
    let window: TimeInterval
    @State private var remaining: Double = 1

    var body: some View {
        GeometryReader { proxy in
            Rectangle()
                .fill(.tint.opacity(0.7))
                .frame(width: proxy.size.width * remaining, height: 3)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: deadline) {
            let left = max(0, deadline.timeIntervalSinceNow)
            var start = Transaction()
            start.disablesAnimations = true
            withTransaction(start) {
                remaining = window > 0 ? min(1, left / window) : 0
            }
            withAnimation(.linear(duration: left)) {
                remaining = 0
            }
        }
    }
}
