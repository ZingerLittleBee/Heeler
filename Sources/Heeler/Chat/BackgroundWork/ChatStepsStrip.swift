import SwiftUI
import UIKit

enum ChatStepsStyle {
    static let foldedDefaultsKey = "chat.steps-folded"
    static let maxInlineRows = 6
    static let hint = String(localized: "Shows all steps.")
}

struct ChatStepsSection: View {
    let steps: ChatStepList
    let isActivelyRunning: Bool
    let isLed: Bool
    let isCondensed: Bool
    let isFolded: Bool
    let toggleFold: () -> Void
    let openSheet: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var glyphColumn = ChatBackgroundWorkStyle.glyphColumn
    @ScaledMetric(relativeTo: .caption) private var barWidth: CGFloat = 34

    private var totalCount: Int { steps.steps.count }
    private var completedCount: Int { steps.completedCount }
    private var hasInProgress: Bool { !steps.inProgressSteps.isEmpty }
    private var hasFailed: Bool { steps.failedCount > 0 }

    var body: some View {
        if isCondensed {
            condensedButton
        } else if isFolded {
            foldedButton
        } else {
            expandedSection
        }
    }

    private var condensedButton: some View {
        Button(action: openSheet) {
            HStack(spacing: ChatBackgroundWorkStyle.glyphSpacing) {
                ChatStepsHeaderGlyph(steps: steps, isActivelyRunning: isActivelyRunning)
                    .frame(width: glyphColumn)
                Text(compactSummary)
                    .font(.footnote.monospacedDigit())
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ChatStripChevron()
            }
            .modifier(ChatStripRow(glyphColumn: glyphColumn, isDivided: isLed, minHeight: 44))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Steps"))
        .accessibilityValue(accessibilitySummary)
        .accessibilityHint(ChatStepsStyle.hint)
        .accessibilityAddTraits(hasInProgress && isActivelyRunning ? [.isButton, .updatesFrequently] : .isButton)
        .accessibilityIdentifier("chat.steps.summary")
    }

    private var foldedButton: some View {
        Button(action: toggleFold) {
            HStack(spacing: ChatBackgroundWorkStyle.glyphSpacing) {
                ChatStepsHeaderGlyph(steps: steps, isActivelyRunning: isActivelyRunning)
                    .frame(width: glyphColumn)
                Text(compactSummary)
                    .font(.footnote.monospacedDigit())
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 8 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ChatStripChevron()
                    .rotationEffect(.degrees(90))
            }
            .modifier(ChatStripRow(glyphColumn: glyphColumn, isDivided: isLed, minHeight: 44))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Steps"))
        .accessibilityValue([accessibilitySummary, String(localized: "Collapsed")].joinedAsPhrases())
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("chat.steps.fold")
    }

    private var expandedSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggleFold) {
                HStack(spacing: ChatBackgroundWorkStyle.glyphSpacing) {
                    ChatStepsHeaderGlyph(steps: steps, isActivelyRunning: isActivelyRunning)
                        .frame(width: glyphColumn)
                    Text(verbatim: countText)
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(headerTitleColor)
                    if totalCount > 0 {
                        ProgressView(value: Double(min(completedCount, totalCount)), total: Double(totalCount))
                            .progressViewStyle(.linear)
                            .tint(progressTint)
                            .frame(width: barWidth)
                    }
                    Spacer(minLength: 0)
                    ChatStripChevron()
                        .rotationEffect(.degrees(-90))
                }
                .modifier(ChatStripRow(glyphColumn: glyphColumn, isDivided: isLed, minHeight: 36))
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "Steps"))
            .accessibilityValue([accessibilitySummary, String(localized: "Expanded")].joinedAsPhrases())
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("chat.steps.fold")

            if totalCount > ChatStepsStyle.maxInlineRows {
                ScrollView {
                    stepRows
                }
                .frame(maxHeight: 168)
                .scrollIndicators(.hidden)
            } else {
                stepRows
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Steps"))
        .accessibilityIdentifier("chat.steps")
    }

    private var stepRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.steps.enumerated()), id: \.offset) { index, step in
                Button(action: openSheet) {
                    HStack(alignment: .firstTextBaseline, spacing: ChatBackgroundWorkStyle.glyphSpacing) {
                        ChatStepStatusGlyph(status: step.status, size: .compact)
                            .frame(width: glyphColumn)
                        Text(verbatim: step.title)
                            .font(.footnote.weight(step.status == .inProgress ? .medium : .regular))
                            .foregroundStyle(Self.titleColor(for: step.status))
                            .strikethrough(step.status == .skipped, color: Color(uiColor: .tertiaryLabel))
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, ChatBackgroundWorkStyle.rowInset)
                    .padding(.vertical, 3.5)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(step.title)
                .accessibilityValue(Self.statusText(for: step.status))
                .accessibilityHint(ChatStepsStyle.hint)
                .accessibilityIdentifier("chat.steps.row.\(index)")
            }
        }
        .padding(.bottom, 8)
    }

    private var countText: String {
        totalCount == 1
            ? String(localized: "\(completedCount)/\(totalCount) step")
            : String(localized: "\(completedCount)/\(totalCount) steps")
    }

    private var headerTitleColor: Color {
        if hasFailed, !hasInProgress {
            return ChatBackgroundWorkPalette.statusInk(.failed)
        }
        if steps.allFinished, !hasFailed {
            return .secondary
        }
        return .primary
    }

    private var progressTint: Color {
        if hasFailed, !hasInProgress {
            return ChatBackgroundWorkPalette.statusInk(.failed)
        }
        if steps.allFinished {
            return ChatBackgroundWorkPalette.statusInk(.completed)
        }
        return ChatBackgroundWorkPalette.statusInk(.running)
    }

    private var compactSummary: AttributedString {
        var line = AttributedString(countText)
        line.swiftUI.font = .footnote.weight(.semibold).monospacedDigit()
        line.swiftUI.foregroundColor = headerTitleColor
        if let active = steps.activeStep {
            var separator = AttributedString(" · ")
            separator.swiftUI.foregroundColor = .secondary
            var title = AttributedString(active.title)
            title.swiftUI.foregroundColor = active.status == .inProgress ? .primary : .secondary
            line += separator + title
        } else if hasFailed {
            var separator = AttributedString(" · ")
            separator.swiftUI.foregroundColor = .secondary
            var failed = AttributedString(String(localized: "\(steps.failedCount) failed"))
            failed.swiftUI.foregroundColor = ChatBackgroundWorkPalette.statusInk(.failed)
            line += separator + failed
        } else if steps.allFinished {
            var separator = AttributedString(" · ")
            separator.swiftUI.foregroundColor = .secondary
            var done = AttributedString(String(localized: "All done"))
            done.swiftUI.foregroundColor = .secondary
            line += separator + done
        }
        return line
    }

    private var accessibilitySummary: String {
        var parts = [countText]
        if let active = steps.activeStep {
            parts.append(active.title)
        } else if hasFailed {
            parts.append(String(localized: "\(steps.failedCount) failed"))
        } else if steps.allFinished {
            parts.append(String(localized: "All done"))
        }
        return parts.joined(separator: ", ")
    }

    static func titleColor(for status: ChatStep.Status) -> Color {
        switch status {
        case .inProgress: .primary
        case .failed: ChatBackgroundWorkPalette.statusInk(.failed)
        case .done, .pending: .secondary
        case .skipped: Color(uiColor: .tertiaryLabel)
        }
    }

    static func statusText(for status: ChatStep.Status) -> String {
        switch status {
        case .pending: String(localized: "Pending")
        case .inProgress: String(localized: "In progress")
        case .done: String(localized: "Done")
        case .skipped: String(localized: "Skipped")
        case .failed: String(localized: "Failed")
        }
    }
}

private struct ChatStepsHeaderGlyph: View {
    let steps: ChatStepList
    let isActivelyRunning: Bool

    var body: some View {
        let hasInProgress = !steps.inProgressSteps.isEmpty
        let hasFailed = steps.failedCount > 0
        Group {
            if hasInProgress {
                if isActivelyRunning {
                    ChatBackgroundWorkSpinningArc(size: 15, lineWidth: 2)
                        .equatable()
                        .foregroundStyle(ChatBackgroundWorkPalette.statusInk(.running))
                } else {
                    Circle()
                        .fill(ChatBackgroundWorkPalette.statusInk(.running))
                        .frame(width: 8, height: 8)
                }
            } else if hasFailed {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(ChatBackgroundWorkPalette.statusInk(.failed))
            } else if steps.allFinished {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(ChatBackgroundWorkPalette.statusInk(.completed))
            } else {
                Image(systemName: "checklist")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityHidden(true)
    }
}

struct ChatStepStatusGlyph: View {
    enum Size {
        case compact
        case sheet
    }

    let status: ChatStep.Status
    var size: Size = .compact

    var body: some View {
        let dotSize: CGFloat = size == .compact ? 7 : 9
        let symbolFont: Font = size == .compact ? .caption2.weight(.bold) : .subheadline.weight(.bold)
        Group {
            switch status {
            case .done:
                Image(systemName: "checkmark")
                    .font(symbolFont)
                    .foregroundStyle(ChatBackgroundWorkPalette.statusInk(.completed))
            case .inProgress:
                Circle()
                    .fill(ChatBackgroundWorkPalette.statusInk(.running))
                    .frame(width: dotSize, height: dotSize)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - dotSize * 0.1 }
            case .pending:
                Circle()
                    .strokeBorder(Color(uiColor: AgentStatusPalette.mutedInk).opacity(0.65), lineWidth: 1.4)
                    .frame(width: dotSize, height: dotSize)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - dotSize * 0.1 }
            case .failed:
                Image(systemName: "xmark")
                    .font(symbolFont)
                    .foregroundStyle(ChatBackgroundWorkPalette.statusInk(.failed))
            case .skipped:
                Image(systemName: "minus")
                    .font(symbolFont)
                    .foregroundStyle(Color(uiColor: AgentStatusPalette.mutedInk))
            }
        }
        .accessibilityHidden(true)
    }
}

struct ChatStepsSheet: View {
    let chat: AgentChatStore
    let sheetPresentation: ConsoleSheetPresentation

    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .subheadline) private var glyphColumn: CGFloat = 18

    private var stepList: ChatStepList? {
        guard let list = chat.conversation.transcript.steps, !list.steps.isEmpty else { return nil }
        return list
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let stepList {
                    let countTitle =
                        stepList.steps.count == 1
                        ? String(localized: "\(stepList.completedCount)/\(stepList.steps.count) step")
                        : String(localized: "\(stepList.completedCount)/\(stepList.steps.count) steps")
                    VStack(alignment: .leading, spacing: 20) {
                        ChatSheetSection(title: countTitle) {
                            ForEach(Array(stepList.steps.enumerated()), id: \.offset) { index, step in
                                HStack(alignment: .firstTextBaseline, spacing: ChatSheetStyle.glyphSpacing) {
                                    ChatStepStatusGlyph(status: step.status, size: .sheet)
                                        .frame(width: glyphColumn)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: step.title)
                                            .font(.subheadline.weight(step.status == .inProgress ? .semibold : .regular))
                                            .foregroundStyle(ChatStepsSection.titleColor(for: step.status))
                                            .strikethrough(
                                                step.status == .skipped,
                                                color: Color(uiColor: .tertiaryLabel))
                                            .fixedSize(horizontal: false, vertical: true)
                                        Text(verbatim: ChatStepsSection.statusText(for: step.status))
                                            .font(.caption)
                                            .foregroundStyle(Self.statusCaptionColor(for: step.status))
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.horizontal, ChatSheetStyle.rowInset)
                                .padding(.vertical, 11)
                                .chatRowDivider(
                                    index > 0,
                                    inset: ChatSheetStyle.rowInset + glyphColumn + ChatSheetStyle.glyphSpacing)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(step.title)
                                .accessibilityValue(ChatStepsSection.statusText(for: step.status))
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 20)
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .consoleSheetPage()
            .navigationTitle("Steps")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .modifier(ConsoleStatusSheetPresentationModifier(presentation: sheetPresentation))
        .accessibilityIdentifier("chat.steps.sheet")
        .onChange(of: stepList == nil) { _, isEmpty in
            if isEmpty { dismiss() }
        }
    }

    private static func statusCaptionColor(for status: ChatStep.Status) -> Color {
        switch status {
        case .inProgress: ChatBackgroundWorkPalette.statusInk(.running)
        case .failed: ChatBackgroundWorkPalette.statusInk(.failed)
        case .done: ChatBackgroundWorkPalette.statusInk(.completed)
        case .pending, .skipped: .secondary
        }
    }
}
