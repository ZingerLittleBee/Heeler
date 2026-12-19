import SwiftUI
import HeelerDomain

struct AgentCloseUndoOverlay: View {
    let console: ConsoleStore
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
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            } else if let stash = console.pendingStash {
                StashUndoBar(pending: stash) {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                        console.undoStash()
                    }
                }
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: console.pendingAgentClose?.id)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: console.pendingStash?.id)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("Closed \(pending.title)")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Button("Undo", action: onUndo)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tint)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("console.closeUndoBar.undo")
            }
            ForEach(Array(detailRows.enumerated()), id: \.offset) { _, row in
                AgentRowText(tokens: row, isSecondary: true)
                    .font(.footnote)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if pending.canMarkDone {
                HStack(spacing: 8) {
                    Button(action: onToggleDone) {
                        Label(
                            pending.isMarkedDone
                                ? String(localized: "Marked Done")
                                : String(localized: "Mark Done"),
                            systemImage: pending.isMarkedDone
                                ? "checkmark.circle.fill"
                                : "checkmark.circle"
                        )
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(pending.isMarkedDone ? Color.green : Color.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            pending.isMarkedDone
                                ? AnyShapeStyle(Color.green.opacity(0.16))
                                : AnyShapeStyle(.fill.tertiary),
                            in: Capsule()
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(pending.isMarkedDone ? .isSelected : [])
                    .accessibilityIdentifier("console.closeUndoBar.markDone")
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(.regularMaterial, in: .rect(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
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
    }
}
