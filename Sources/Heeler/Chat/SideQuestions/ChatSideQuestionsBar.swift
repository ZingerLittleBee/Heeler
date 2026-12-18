import SwiftUI
import HeelerCore

/// Compact strip row inside `ChatBackgroundWorkStrip` for active
/// Antigravity CLI `/btw` side-question threads.
struct ChatSideQuestionsBar: View {
    let sideQuestions: AgySideQuestionSnapshot
    let isDivided: Bool
    let isCondensed: Bool
    let open: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var glyphColumn = ChatBackgroundWorkStyle.glyphColumn

    private static let hint = String(localized: "Opens side questions.")

    private var items: [AgySideQuestionSnapshot.Item] { sideQuestions.items }
    private var singleItem: AgySideQuestionSnapshot.Item? { items.count == 1 ? items[0] : nil }
    private var activeCount: Int { sideQuestions.activeCount }
    private var hasWorking: Bool { sideQuestions.hasWorking }

    private var featuredItem: AgySideQuestionSnapshot.Item? {
        items.first { $0.status == .working } ?? items.first
    }

    var body: some View {
        Button(action: open) {
            Group {
                if isCondensed {
                    condensedLabel
                } else {
                    restingLabel
                }
            }
            .modifier(ChatStripRow(glyphColumn: glyphColumn, isDivided: isDivided))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(Self.hint)
        .accessibilityAddTraits(hasWorking ? [.isButton, .updatesFrequently] : .isButton)
        .accessibilityAction(.default, open)
        .accessibilityIdentifier(isCondensed ? "chat.side-questions.summary" : "chat.side-questions.bar")
    }

    @ViewBuilder
    private var restingLabel: some View {
        if let item = singleItem {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: ChatBackgroundWorkStyle.glyphSpacing) {
                    leadingGlyph
                        .frame(width: glyphColumn)
                    Text(verbatim: item.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(verbatim: "/btw")
                        .font(.system(.caption2, design: .monospaced).weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                        .fixedSize()
                    Spacer(minLength: 0)
                    ChatStripChevron()
                }
                if let preview = item.previewText, !preview.isEmpty {
                    Text(verbatim: preview)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .padding(.leading, glyphColumn + ChatBackgroundWorkStyle.glyphSpacing)
                }
            }
            .padding(.vertical, 10)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: ChatBackgroundWorkStyle.glyphSpacing) {
                    leadingGlyph
                        .frame(width: glyphColumn)
                    Text("Side Questions")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    HStack(spacing: 8) {
                        ChatSideQuestionStatusDots(statuses: items.map(\.status))
                        Text(verbatim: "\(items.count)")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                        ChatStripChevron()
                    }
                    .lineLimit(1)
                    .fixedSize()
                }
                if let featured = featuredItem {
                    Text(verbatim: featured.title)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .padding(.leading, glyphColumn + ChatBackgroundWorkStyle.glyphSpacing)
                }
            }
            .padding(.vertical, 10)
        }
    }

    private var condensedLabel: some View {
        HStack(spacing: ChatBackgroundWorkStyle.glyphSpacing) {
            leadingGlyph
                .frame(width: glyphColumn)
            Text(verbatim: condensedSummaryText)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(hasWorking ? .primary : .secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if singleItem == nil {
                ChatSideQuestionStatusDots(statuses: items.map(\.status))
            }
            ChatStripChevron()
        }
    }

    @ViewBuilder
    private var leadingGlyph: some View {
        if hasWorking {
            ChatBackgroundWorkGlyph(status: .running, size: .regular)
        } else {
            Image(systemName: "arrow.turn.down.right")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    private var condensedSummaryText: String {
        if let item = singleItem {
            return "\(item.title) · /btw"
        }
        var parts: [String] = [String(localized: "Side Questions")]
        if activeCount > 0 {
            parts.append(String(localized: "\(activeCount) active"))
        }
        parts.append("\(items.count)")
        return parts.joined(separator: " · ")
    }

    private var accessibilityLabel: String {
        if let item = singleItem {
            return String(localized: "Side question: \(item.title)")
        }
        return String(localized: "Side Questions")
    }

    private var accessibilityValue: String {
        var clauses: [String] = []
        if let item = singleItem {
            clauses.append(item.status == .working ? String(localized: "Working") : String(localized: "Idle"))
            if let preview = item.previewText, !preview.isEmpty {
                clauses.append(preview)
            }
        } else {
            clauses.append("\(items.count)")
            if activeCount > 0 {
                clauses.append(String(localized: "\(activeCount) active"))
            }
            if let featured = featuredItem {
                clauses.append(featured.title)
            }
        }
        return clauses.joined(separator: ", ")
    }
}

struct ChatSideQuestionStatusDots: View, Equatable {
    let statuses: [AgySideQuestionSnapshot.Status]

    var body: some View {
        let shown = Array(statuses.prefix(6))
        let overflow = max(0, statuses.count - shown.count)
        if !shown.isEmpty {
            HStack(spacing: 4) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, status in
                    switch status {
                    case .working:
                        Circle()
                            .fill(Color(uiColor: AgentStatusPalette.yellow))
                            .frame(width: 7, height: 7)
                    case .idle:
                        Circle()
                            .strokeBorder(Color(uiColor: AgentStatusPalette.mutedInk).opacity(0.75), lineWidth: 1.5)
                            .frame(width: 7, height: 7)
                    }
                }
                if overflow > 0 {
                    Text(verbatim: "+\(overflow)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityHidden(true)
        }
    }
}
