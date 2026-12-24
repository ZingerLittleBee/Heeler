import HeelerCore
import HeelerDomain
import SwiftUI

struct ChatSwarmFilterButton: View {
    let swarm: ChatSwarmModel
    let panel: ChatSwarmPanelState
    @State private var isOpen = false

    var body: some View {
        Button {
            isOpen = true
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(panel.filter == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))
                .frame(width: 40, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(Text("Filter Messages"))
        .accessibilityValue(value)
        .accessibilityIdentifier("chat.swarm.filter")
        .popover(isPresented: $isOpen, arrowEdge: .top) {
            ChatSwarmFilterChoices(panel: panel) { isOpen = false }
                .presentationCompactAdaptation(.popover)
        }
    }

    private var value: Text {
        switch panel.filter {
        case nil: Text("All")
        case .reports: Text("Reports")
        case .stalls: Text("Stuck")
        case .channel(let name): Text(verbatim: "#\(name)")
        case .member(let name): Text(verbatim: ChatSwarmNames.shown(name))
        }
    }
}

private struct ChatSwarmFilterChoices: View {
    let panel: ChatSwarmPanelState
    let close: () -> Void
    @State private var contentHeight: CGFloat = 220
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 236

    private static let maximumHeight: CGFloat = 520

    var body: some View {
        let choices = panel.messages.choices
        ScrollView {
            VStack(spacing: 0) {
                ChatSwarmFilterChoice(
                    title: Text("All"), topic: nil, count: choices.total, isArchived: false,
                    isSelected: panel.filter == nil
                ) { pick(nil) }
                rows(choices.kinds)
                section(choices.channels)
                section(choices.members)
                section(choices.others)
            }
            .padding(.vertical, 6)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                contentHeight = height
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: min(width, 320))
        .frame(
            minHeight: 44, idealHeight: min(contentHeight, Self.maximumHeight),
            maxHeight: min(contentHeight, Self.maximumHeight))
        .accessibilityIdentifier("chat.swarm.filter.choices")
    }

    @ViewBuilder
    private func section(_ choices: [ChatSwarmMessageChoices.Choice]) -> some View {
        if !choices.isEmpty {
            Divider().padding(.vertical, 6)
            rows(choices)
        }
    }

    private func rows(_ choices: [ChatSwarmMessageChoices.Choice]) -> some View {
        ForEach(choices) { @Sendable choice in
            MainActorContent {
                ChatSwarmFilterChoice(
                    title: title(choice.filter), topic: choice.topic, count: choice.count,
                    isArchived: choice.isArchived, isSelected: panel.filter == choice.filter
                ) { pick(choice.filter) }
            }
        }
    }

    private func title(_ filter: ChatSwarmPanelState.Filter) -> Text {
        switch filter {
        case .reports: Text("Reports")
        case .stalls: Text("Stuck")
        case .channel(let name): Text(verbatim: "#\(name)")
        case .member(let name): Text(verbatim: ChatSwarmNames.shown(name))
        }
    }

    private func pick(_ filter: ChatSwarmPanelState.Filter?) {
        if panel.filter != filter { panel.pick(filter) }
        close()
    }
}

private struct ChatSwarmFilterChoice: View {
    let title: Text
    let topic: String?
    let count: Int
    let isArchived: Bool
    let isSelected: Bool
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.semibold))
                    .frame(width: 16)
                    .opacity(isSelected ? 1 : 0)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    title
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    if let topic {
                        Text(verbatim: topic)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .opacity(isArchived ? 0.5 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(count, format: .number)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(
                        Text("\(count) messages", comment: "How many messages of the Swarm the filter leaves."))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .frame(minHeight: 40)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
