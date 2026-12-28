import SwiftUI
import UIKit
import HeelerCore
import HeelerChatCore
import HeelerDomain

/// What runs beside the conversation, over the Composer: an Antigravity CLI
/// Swarm's row when the Agent runs one, then Chat's Background Work
/// (ADR 0024), up to three rows, running work first, then "+N more". Two
/// rows or more stand under a line that counts them by state and folds
/// them into itself, which the user's choice keeps. Each is one line while
/// the Composer is open or a Blocked card stands in its place, whatever
/// that choice. Every row opens its sheet; nothing here stops work. Empty
/// when there is nothing to list, so its height drops to zero.
struct ChatBackgroundWorkStrip: View {
    let work: ChatBackgroundWork
    let isHostConnected: Bool
    let isCondensed: Bool
    /// Whether finished rows still show once no unfinished Background Work
    /// remains (for example while the foreground turn is still running).
    var showsFinishedWork = true
    /// Whether the user folded the rows into the line that counts them.
    var isFolded = false
    var toggleFold: () -> Void = {}
    /// Opens the sheet at a row's id, or at no row.
    let open: (String?) -> Void
    /// The Agent's Swarm, which leads the strip.
    var swarm: ChatSwarmStrip? = nil
    var steps: ChatStepList? = nil
    var isStepsRunning = false
    var isStepsFolded = false
    var toggleStepsFold: () -> Void = {}
    var openSteps: () -> Void = {}
    var conversationStatus: ChatStripConversationStatus? = nil
    var sideNote: SideNote? = nil
    var isAnsweringSideNote = false
    var answerSideNote: @MainActor (SideNote.Choice) -> Void = { _ in }

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.themeColors) private var themeColors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState(resetTransaction: Transaction(animation: ChatPanelMotion.spring)) private var linePull: CGFloat = 0

    private var showsLine: Bool { swarm?.showsLine ?? false }

    private var standsApart: Bool { swarm?.isPanelShown ?? false }

    private var showsOtherRows: Bool {
        guard showsSteps || showsWork || conversationStatus != nil || sideNote != nil else { return false }
        return !(standsApart && isCondensed)
    }

    private var showsSteps: Bool {
        steps.map { !$0.steps.isEmpty } ?? false
    }

    private var showsWork: Bool {
        !work.rows.isEmpty && (showsFinishedWork || work.hasUnfinished)
    }

    /// A lone row has no line to fold into.
    private var isFoldable: Bool { showsWork && work.rows.count > 1 }

    var body: some View {
        VStack(spacing: 0) {
            if let swarm, swarm.isPanelShown {
                Color.clear
                    .frame(height: swarm.stage.clearance(isCondensed: isCondensed))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                if swarm.stage.showsNote {
                    ChatSwarmNote(strip: swarm)
                        .padding(.horizontal, 12)
                        .padding(.top, 4)
                        .transition(.opacity)
                }
            }
            if showsLine || showsOtherRows {
                card
                    .padding(.horizontal, 12)
                    .padding(.top, standsApart ? swarm?.stage.otherRowsMargin ?? 4 : 4)
                    .offset(y: linePull)
                    .transition(.opacity)
            }
        }
        .onChange(of: swarm.map { _ in showsOtherRows }, initial: true) { _, shows in
            guard let shows, let stage = swarm?.stage, stage.showsOtherRows != shows else { return }
            withAnimation(standsApart && !reduceMotion ? ChatPanelMotion.spring : nil) {
                stage.showsOtherRows = shows
            }
        }
    }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: isCondensed ? 14 : 16, style: .continuous)
        return VStack(spacing: 0) {
            if let swarm, showsLine {
                ChatSwarmLineRow(strip: swarm, isCondensed: isCondensed)
                    .highPriorityGesture(pullUp(swarm))
                    .transition(.opacity)
            }
            if showsOtherRows {
                otherRows
            }
        }
        .clipShape(shape)
        // Glass in the theme's background, as the Composer's card under
        // it is: the conversation scrolling beneath shows through both.
        .themeGlass(in: shape, theme: themeColors)
        // The strip grows up from the Composer, so what it holds keeps
        // to its top edge: a row that comes or goes rides under the
        // line over it, not across it.
        .geometryGroup()
        // A row is a finger tall at least, and never squeezed to that.
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var otherRows: some View {
        if let steps, showsSteps {
            ChatStepsSection(
                steps: steps,
                isActivelyRunning: isStepsRunning,
                isLed: showsLine,
                isCondensed: isCondensed,
                isFolded: isStepsFolded,
                toggleFold: toggleStepsFold,
                openSheet: openSteps)
        }
        if showsWork {
            // Only a running row's time moves, so only then does it tick.
            if presentation(at: .now).ticks {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    content(presentation(at: context.date))
                }
            } else {
                content(presentation(at: .now))
            }
        }
        if let conversationStatus {
            ChatConversationStatusRow(
                status: conversationStatus, isCondensed: isCondensed,
                isDivided: showsLine || showsSteps || showsWork)
        }
        if let sideNote {
            ChatSideNoteRow(
                note: sideNote, isCondensed: isCondensed,
                isDivided: showsLine || showsSteps || showsWork || conversationStatus != nil,
                isAnswering: isAnsweringSideNote, answer: answerSideNote)
        }
    }

    private func pullUp(_ swarm: ChatSwarmStrip) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .updating($linePull) { value, pull, _ in
                pull = min(4, max(-26, value.translation.height * 0.3))
            }
            .onEnded { value in
                if value.translation.height + value.velocity.height * 0.16 < -40 { swarm.open() }
            }
    }

    private func presentation(at now: Date) -> ChatBackgroundWorkPresentation {
        ChatBackgroundWorkPresentation(
            work: work, isHostConnected: isHostConnected, now: now, locale: locale, calendar: calendar)
    }

    /// The counting line in whichever part it plays, then the rows unless
    /// it stands for them. The line keeps its place across the fold, so
    /// folding moves the rows and not the line.
    private func content(_ presentation: ChatBackgroundWorkPresentation) -> some View {
        let isLed = showsLine || showsSteps
        let role: ChatBackgroundWorkSummaryLine.Role? =
            isCondensed ? .opensSheet : !isFoldable ? nil : isFolded ? .unfolds : .folds
        return VStack(spacing: 0) {
            if let role, let summary = presentation.summary {
                ChatBackgroundWorkSummaryLine(summary: summary, role: role, isLed: isLed) {
                    if role == .opensSheet { open(nil) } else { toggleFold() }
                }
            }
            if role == nil || role == .folds {
                ChatBackgroundWorkRows(presentation: presentation, isLed: isLed || role != nil, open: open)
                    .transition(.opacity)
            }
        }
    }
}

enum ChatBackgroundWorkStyle {
    /// Where the user's choice to fold the strip's rows is kept, for every
    /// Agent's Chat.
    static let foldedDefaultsKey = "chat.background-work-folded"
    static let hint = String(localized: "Shows all background work.")
    /// How far a strip row stands in from the strip's edge.
    static let rowInset: CGFloat = 18
    /// Between a row's glyph and its text.
    static let glyphSpacing: CGFloat = 10
    /// A strip row's glyph column, before Dynamic Type scales it.
    static let glyphColumn: CGFloat = 16
}

/// Catppuccin Mocha/Latte tokens for Background Work, built on
/// `AgentStatusPalette` so working/done/failed mean the same thing here as
/// in the Console's Agent switcher.
enum ChatBackgroundWorkPalette {
    private static let blueInkUI = UIColor { traits in
        let rgb: UInt32 = traits.userInterfaceStyle == .dark ? 0x89B4FA : 0x1450C8
        return UIColor(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1)
    }

    static let workflowTint = Color(uiColor: blueInkUI)

    static func statusInk(_ status: ChatBackgroundWorkPresentation.Status) -> Color {
        switch status {
        case .running: Color(uiColor: AgentStatusPalette.yellowInk)
        case .completed: Color(uiColor: AgentStatusPalette.greenInk)
        case .failed: Color(uiColor: AgentStatusPalette.redInk)
        case .ended, .stopped, .unconfirmed, .quiet: Color(uiColor: AgentStatusPalette.mutedInk)
        }
    }

    static func statusMark(_ status: ChatBackgroundWorkPresentation.Status) -> Color {
        status == .running ? Color(uiColor: AgentStatusPalette.yellowMark) : statusInk(status)
    }
}

/// A row of the strip over the Composer: a finger tall, and under a
/// hairline that starts where its text does unless it leads the strip.
struct ChatStripRow: ViewModifier {
    let glyphColumn: CGFloat
    let isDivided: Bool
    var minHeight: CGFloat = 44

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, ChatBackgroundWorkStyle.rowInset)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .contentShape(.rect)
            .chatRowDivider(
                isDivided,
                inset: ChatBackgroundWorkStyle.rowInset + glyphColumn + ChatBackgroundWorkStyle.glyphSpacing)
    }
}

struct ChatStripNoteLabel<Glyph: View, Trailing: View>: View {
    let title: String
    let detail: String?
    let isCondensed: Bool
    let glyphColumn: CGFloat
    @ViewBuilder let glyph: Glyph
    @ViewBuilder let trailing: Trailing
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if isCondensed {
            condensedLabel
        } else {
            restingLabel
        }
    }

    private var restingLabel: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center, spacing: ChatBackgroundWorkStyle.glyphSpacing) {
                glyph
                    .frame(width: glyphColumn)
                Text(verbatim: title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                trailing
            }
            if let detail {
                Text(verbatim: detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)
                    .padding(.leading, glyphColumn + ChatBackgroundWorkStyle.glyphSpacing)
            }
        }
        .padding(.vertical, 10)
    }

    private var condensedLabel: some View {
        HStack(spacing: ChatBackgroundWorkStyle.glyphSpacing) {
            glyph
                .frame(width: glyphColumn)
            Text(verbatim: detail.map { "\(title) · \($0)" } ?? title)
                .font(.footnote)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
    }
}

struct ChatStripConversationStatus {
    let reason: ChatUnavailableReason
    let showingSavedMessages: Bool
    let launchNotice: ChatLaunchNotice?
    let open: () -> Void
}

struct ChatConversationStatusRow: View {
    let status: ChatStripConversationStatus
    let isCondensed: Bool
    let isDivided: Bool
    @ScaledMetric(relativeTo: .subheadline) private var glyphColumn = ChatBackgroundWorkStyle.glyphColumn

    private var hasLaunchNotice: Bool { status.reason.launchNotice(status.launchNotice) != nil }
    private var title: String { status.reason.title(launchNotice: status.launchNotice) }

    private var detail: String {
        hasLaunchNotice
            ? status.reason.explanation(launchNotice: status.launchNotice)
            : status.reason.summary(showingSavedMessages: status.showingSavedMessages)
    }

    var body: some View {
        Button(action: status.open) {
            ChatStripNoteLabel(title: title, detail: detail, isCondensed: isCondensed, glyphColumn: glyphColumn) {
                if status.reason.isWaiting, !hasLaunchNotice {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: status.reason.systemImage(launchNotice: status.launchNotice))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            } trailing: {
                ChatStripChevron()
            }
            .modifier(ChatStripRow(glyphColumn: glyphColumn, isDivided: isDivided))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: detail))
        .accessibilityHint("Explains why")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("chat.conversationStatus")
    }
}

struct ChatSideNoteRow: View {
    let note: SideNote
    let isCondensed: Bool
    let isDivided: Bool
    let isAnswering: Bool
    let answer: @MainActor (SideNote.Choice) -> Void
    @State private var showsChoices = false
    @ScaledMetric(relativeTo: .subheadline) private var glyphColumn = ChatBackgroundWorkStyle.glyphColumn

    private static let hint = String(
        localized: "Shows the note's choices.",
        comment: "Accessibility hint of the Chat row for a note or survey an Agent shows in its terminal, such as Claude Code's side-agent note or Antigravity CLI's feedback survey.")

    private var title: String { note.title ?? note.text }
    private var detail: String? { note.title == nil || note.text.isEmpty ? nil : note.text }

    var body: some View {
        Button { showsChoices = true } label: {
            ChatStripNoteLabel(title: title, detail: detail, isCondensed: isCondensed, glyphColumn: glyphColumn) {
                glyph
            } trailing: {
                trailing
            }
            .modifier(ChatStripRow(glyphColumn: glyphColumn, isDivided: isDivided))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .disabled(isAnswering)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: detail ?? ""))
        .accessibilityHint(Self.hint)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("chat.sideNote")
        .confirmationDialog(title, isPresented: $showsChoices, titleVisibility: .visible) {
            ForEach(note.choices, id: \.self) { choice in
                MainActorContent {
                    Button(choice.label) { answer(choice) }
                }
            }
        } message: {
            if let detail {
                Text(verbatim: detail)
            }
        }
    }

    private var glyph: some View {
        Image(systemName: "lightbulb")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var trailing: some View {
        if isAnswering {
            ProgressView()
                .controlSize(.mini)
        } else {
            ChatStripChevron()
        }
    }
}

/// What ends a strip row that opens a sheet.
struct ChatStripChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color(uiColor: .tertiaryLabel))
            .accessibilityHidden(true)
    }
}

private struct ChatBackgroundWorkRows: View {
    let presentation: ChatBackgroundWorkPresentation
    let isLed: Bool
    let open: (String?) -> Void

    @ScaledMetric(relativeTo: .subheadline) private var glyphColumn = ChatBackgroundWorkStyle.glyphColumn

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(presentation.stripRows.enumerated()), id: \.element.id) { index, row in
                MainActorContent {
                    Button { open(row.id) } label: {
                        ChatBackgroundWorkRowLabel(row: row, glyphColumn: glyphColumn)
                            .modifier(ChatStripRow(glyphColumn: glyphColumn, isDivided: isLed || index > 0))
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.accessibilityLabel)
                    .accessibilityHint(ChatBackgroundWorkStyle.hint)
                    .accessibilityAddTraits(row.status == .running ? [.isButton, .updatesFrequently] : .isButton)
                    .accessibilityIdentifier("chat.background-work.\(row.id)")
                }
            }
            if presentation.overflow > 0 {
                Button { open(nil) } label: {
                    HStack(spacing: 4) {
                        Text("+\(presentation.overflow) more")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tint)
                        Spacer(minLength: 0)
                        ChatStripChevron()
                    }
                    .padding(.leading, glyphColumn + ChatBackgroundWorkStyle.glyphSpacing)
                    .modifier(ChatStripRow(glyphColumn: glyphColumn, isDivided: true))
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel("\(presentation.overflow) more")
                .accessibilityHint(ChatBackgroundWorkStyle.hint)
                .accessibilityIdentifier("chat.background-work.more")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Background work")
        .accessibilityIdentifier("chat.background-work")
    }
}

/// One row of the strip: its state as a glyph, what it is, its kind when
/// room allows, and its time, which moves in place.
private struct ChatBackgroundWorkRowLabel: View {
    let row: ChatBackgroundWorkPresentation.Row
    let glyphColumn: CGFloat

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var barWidth: CGFloat = 30

    var body: some View {
        HStack(alignment: .center, spacing: ChatBackgroundWorkStyle.glyphSpacing) {
            ChatBackgroundWorkGlyph(status: row.status, size: .regular)
                .frame(width: glyphColumn)
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 3) {
                    title
                    HStack(spacing: 8) {
                        kind
                        meta
                    }
                }
                .padding(.vertical, 8)
                Spacer(minLength: 0)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: ChatBackgroundWorkStyle.glyphSpacing) {
                        title
                        Spacer(minLength: 0)
                        kind
                    }
                    title
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                meta
            }
        }
    }

    private var title: some View {
        Text(verbatim: row.stripHeadline)
            .font(.subheadline)
            .foregroundStyle([.completed, .ended, .stopped].contains(row.status) ? .secondary : .primary)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
    }

    private var kind: some View {
        Text(verbatim: row.stripKind)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    /// Never wraps and keeps its digits' width, so a tick can't move the
    /// row or the conversation above it.
    private var meta: some View {
        HStack(spacing: 6) {
            if let fraction = row.fraction {
                if row.status == .running {
                    ProgressView(
                        value: Double(min(fraction.done, fraction.total)),
                        total: Double(max(fraction.total, 1)))
                        .progressViewStyle(.linear)
                        .tint(ChatBackgroundWorkPalette.workflowTint)
                        .frame(width: barWidth)
                }
                Text(verbatim: "\(fraction.done)/\(fraction.total)")
                    .foregroundStyle(.secondary)
            }
            if let time = row.time {
                Text(verbatim: time)
                    .foregroundStyle(
                        row.status == .running ? ChatBackgroundWorkPalette.statusInk(.running) : .secondary)
            } else if let note = row.shortNote {
                Text(verbatim: note)
                    .font(.caption)
                    .foregroundStyle(ChatBackgroundWorkPalette.statusInk(row.status))
            }
        }
        .font(.system(.caption, design: .monospaced))
        .lineLimit(1)
        .fixedSize()
    }
}

/// The line that counts the rows by state. Over them it is their heading
/// and folds them; in their place it shows their state as one glyph, and
/// either brings them back or, with no room for them, opens the sheet.
private struct ChatBackgroundWorkSummaryLine: View {
    enum Role {
        /// Over the rows, which it folds.
        case folds
        /// In the rows' place by the user's choice, which it undoes.
        case unfolds
        /// In the rows' place while the Composer is open or a Blocked card
        /// stands in its place.
        case opensSheet
    }

    let summary: ChatBackgroundWorkPresentation.Summary
    let role: Role
    let isLed: Bool
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var glyphColumn = ChatBackgroundWorkStyle.glyphColumn

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                // The rows under a heading each show their own. It shrinks
                // into the line's edge as the counts take its place, so
                // the two never cross.
                if role != .folds {
                    ChatBackgroundWorkGlyph(status: summary.status, size: .regular)
                        .frame(width: glyphColumn)
                        .padding(.trailing, ChatBackgroundWorkStyle.glyphSpacing)
                        .transition(.scale(scale: 0.01, anchor: .leading).combined(with: .opacity))
                }
                Text(counts)
                    .font(.footnote.monospacedDigit())
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 8 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Down where it unfolds, up where it folds, as every
                // disclosure here; right where it leaves for the sheet.
                ChatStripChevron()
                    .rotationEffect(.degrees(role == .unfolds ? 90 : role == .folds ? -90 : 0))
                    .padding(.leading, ChatBackgroundWorkStyle.glyphSpacing)
            }
            .modifier(ChatStripRow(glyphColumn: glyphColumn, isDivided: isLed, minHeight: role == .folds ? 36 : 44))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Background work")
        .accessibilityValue(spokenValue)
        .accessibilityHint(role == .opensSheet ? ChatBackgroundWorkStyle.hint : "")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(role == .opensSheet ? "chat.background-work.summary" : "chat.background-work.fold")
    }

    /// Each count in its state's ink: a failure red wherever the line
    /// stands, what runs read first while the line stands alone.
    private var counts: AttributedString {
        var line = AttributedString()
        for count in summary.counts {
            if !line.characters.isEmpty {
                var separator = AttributedString(" · ")
                separator.swiftUI.foregroundColor = .secondary
                line += separator
            }
            var part = AttributedString(count.text)
            part.swiftUI.foregroundColor =
                switch count.status {
                case .failed: ChatBackgroundWorkPalette.statusInk(.failed)
                case .running where role != .folds: .primary
                default: .secondary
                }
            line += part
        }
        return line
    }

    private var spokenValue: String {
        switch role {
        case .folds: [summary.accessibilityValue, String(localized: "Expanded")].joinedAsPhrases()
        case .unfolds: [summary.accessibilityValue, String(localized: "Collapsed")].joinedAsPhrases()
        case .opensSheet: summary.accessibilityValue
        }
    }
}

/// Continuously turning status arc driven by Core Animation on the render
/// server (`0` `@MainActor` wakeups per second), `Equatable` so 1-second strip
/// timer ticks never rebuild or reset the rotation.
struct ChatBackgroundWorkSpinningArc: View, Equatable {
    var size: CGFloat = 13
    var lineWidth: CGFloat = 2
    let ink: UIColor

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.size == rhs.size && lhs.lineWidth == rhs.lineWidth && lhs.ink == rhs.ink
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isSidebarListShown) private var isSidebarListShown

    var body: some View {
        ZStack {
            Circle()
                .stroke(lineWidth: lineWidth)
                .opacity(0.24)
            if reduceMotion {
                Circle()
                    .trim(from: 0, to: 0.28)
                    .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-45))
            } else {
                Color.clear.overlay {
                    SpinningArcLayerView(
                        lineWidth: lineWidth,
                        strokeColor: ink,
                        startAngle: 0,
                        trimFraction: 0.28,
                        period: 1.1,
                        isSpinning: scenePhase == .active && isSidebarListShown)
                        .frame(width: size + lineWidth, height: size + lineWidth)
                }
            }
        }
        .frame(width: size, height: size)
        .geometryGroup()
        .accessibilityHidden(true)
    }
}

/// A piece of work's state as one glyph, in `AgentStatusPalette`: an arc
/// that turns while it runs, then a tick, a cross, a stop, or a clock for
/// work no read vouches for.
struct ChatBackgroundWorkGlyph: View {
    enum Size {
        /// A Workflow's agent.
        case small
        /// A strip row.
        case regular
        /// A sheet row.
        case large

        var font: Font {
            switch self {
            case .small: .caption
            case .regular: .subheadline
            case .large: .callout
            }
        }

        var arc: CGFloat {
            switch self {
            case .small: 13
            case .regular: 15
            case .large: 17
            }
        }
    }

    let status: ChatBackgroundWorkPresentation.Status
    var size: Size = .small

    var body: some View {
        Group {
            switch status {
            case .running:
                ChatBackgroundWorkSpinningArc(size: size.arc, lineWidth: 2, ink: AgentStatusPalette.yellowMark)
                    .equatable()
                    // Sits on the line as a symbol does, not on its foot.
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - size.arc * 0.16 }
            case .unconfirmed, .quiet:
                Image(systemName: "clock")
            case .completed, .ended:
                Image(systemName: "checkmark")
                    .fontWeight(.bold)
            case .failed:
                Image(systemName: "xmark")
                    .fontWeight(.bold)
            case .stopped:
                Image(systemName: "stop.circle")
            }
        }
        .font(size.font)
        .foregroundStyle(ChatBackgroundWorkPalette.statusMark(status))
        .accessibilityHidden(true)
    }
}
