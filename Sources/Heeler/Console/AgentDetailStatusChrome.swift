import SwiftUI
import HeelerExtensionCore
import HeelerCore
import HeelerDomain

/// Shared Agent Status + Tide git item + Checkout totals + Host telemetry
/// caption used by Composer and Direct Input. One presentation keeps
/// accessibility and visual treatment aligned.
struct AgentDetailStatusChrome: View {
    let status: AgentStatus
    let hostTelemetry: HostTelemetryPresentation?
    /// The Agent's Checkout, as a Tide git item and the totals its Agents
    /// list row shows.
    var changes: AgentDetailChanges? = nil
    /// The conversation's permission mode, from Chat's transcript.
    var session: AgentSessionSettings? = nil
    var sessionControls: AgentSessionControls? = nil
    let chromeColorScheme: ColorScheme
    @Environment(\.showAgentStatusExplanation) private var showStatusExplanation
    @Environment(\.chatDepartureStatus) private var departureStatus

    private var largeContentSummary: String {
        var parts: [String] = []
        if let departureStatus {
            parts.append(departureStatus.departure.title)
        } else if let title = status.displayTitle {
            parts.append(title)
        } else if showStatusExplanation != nil {
            parts.append(String(localized: "Unknown"))
        }
        if let session,
            let mode = session.notablePermissionMode
                ?? (sessionControls?.setPermissionMode == nil ? nil : session.permissionMode ?? "")
        {
            parts.append(AgentSessionSettings.permissionTitle(mode))
        }
        if let hostTelemetry {
            parts.append(hostTelemetry.title)
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let _ = PerfTrace.count("AgentDetailStatusChrome.body")
        let store = changes?.store
        let showsGit = store.map {
            TideGitItem(phase: $0.phase, timedOutKeepingContent: $0.timedOutKeepingContent) != nil
        } ?? false
        let showsTotals = store.map {
            ChangesBadge(phase: $0.phase, timedOutKeepingContent: $0.timedOutKeepingContent) != nil
        } ?? false
        let open = showsGit || showsTotals ? changes?.open : nil
        let showsSession = session?.notablePermissionMode != nil
            || (session != nil && sessionControls?.setPermissionMode != nil)
        let summary = largeContentSummary
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if let departureStatus {
                explainedStatusButton(
                    departureStatus.departure.title,
                    showsProgress: departureStatus.departure == .restarting,
                    identifier: "agent-status-departure",
                    show: departureStatus.show)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(2)
                if showsGit || showsSession { StatusLineDivider() }
            } else if let title = status.displayTitle {
                statusLabel(title)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(2)
                if showsGit || showsSession { StatusLineDivider() }
            } else if let showStatusExplanation {
                explainedStatusButton(
                    String(localized: "Unknown"), identifier: "agent-status-explanation", show: showStatusExplanation)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(2)
                if showsGit || showsSession { StatusLineDivider() }
            } else {
                Text(verbatim: "\u{200B}")
                    .font(.caption2.weight(.medium))
                    .accessibilityHidden(true)
            }
            if let session, showsSession {
                AgentPermissionModeLabel(settings: session, controls: sessionControls)
                    .layoutPriority(1)
                if showsGit { StatusLineDivider() }
            }
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                if let store {
                    TideGitPrompt(store: store)
                        .modifier(OpensChanges(open: open))
                        .layoutPriority(-1)
                }
                Spacer(minLength: 8)
                if let store {
                    ChangesRowTotals(
                        source: .store(store), font: .caption2,
                        identifier: "agent-status-changes")
                    .modifier(OpensChanges(open: open))
                }
            }
            if let hostTelemetry {
                if showsTotals { StatusLineDivider() }
                hostTelemetryLabel(hostTelemetry)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(1)
            }
        }
        .dynamicTypeSize(.xSmall ... .xxLarge)
        .padding(.horizontal, 16)
        .environment(\.colorScheme, chromeColorScheme)
        .modifier(AgentDetailChangesVisibility(changes: changes))
        .accessibilityShowsLargeContentViewer {
            if !summary.isEmpty {
                Text(verbatim: summary)
            }
        }
    }

    private func statusLabel(_ title: String) -> some View {
        HStack(spacing: 4) {
            if status == .working {
                SolvingOrbView(size: 10)
                    .accessibilityHidden(true)
            } else {
                Circle()
                    .fill(Color(status.inkUIColor))
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            }
            Text(title)
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(Color(status.inkUIColor))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Agent status")
        .accessibilityValue(title)
    }

    /// Reads as the status line's status, with room around it for a finger.
    private func explainedStatusButton(
        _ title: String, showsProgress: Bool = false, identifier: String,
        show: @escaping @MainActor @Sendable () -> Void
    ) -> some View {
        Button(action: show) {
            HStack(spacing: 4) {
                if showsProgress {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(verbatim: title)
                Image(systemName: "info.circle")
            }
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .padding(.vertical, -10)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Agent status")
        .accessibilityValue(Text(verbatim: title))
        .accessibilityHint("Explains why")
        .accessibilityIdentifier(identifier)
    }

    /// Deliberately quieter than Agent Status: it never changes color with the
    /// value and never animates, so a number that moves on its own cadence
    /// cannot pull attention away from the Agent the user came here for.
    private func hostTelemetryLabel(
        _ telemetry: HostTelemetryPresentation
    ) -> some View {
        Text(telemetry.title)
            .font(.caption2)
            .monospacedDigit()
            // One step brighter on dark themes: tertiary gray recedes into a
            // near-black surface faster than it does into a light one.
            .foregroundStyle(
                chromeColorScheme == .dark
                    ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(telemetry.accessibilityLabel)
            .accessibilityValue(telemetry.accessibilityValue)
    }
}

struct ChatDepartureStatus: Equatable, Sendable {
    let departure: ChatAgentDeparture
    let show: @MainActor @Sendable () -> Void

    static func == (lhs: ChatDepartureStatus, rhs: ChatDepartureStatus) -> Bool {
        lhs.departure == rhs.departure
    }
}

extension EnvironmentValues {
    @Entry var chatDepartureStatus: ChatDepartureStatus? = nil
}

/// A hairline between two of the status line's groups, about as tall as
/// its capitals and centered on them, so adjacent groups read apart
/// without spending the width a separator glyph would.
private struct StatusLineDivider: View {
    @ScaledMetric(relativeTo: .caption2) private var height: CGFloat = 10

    var body: some View {
        Rectangle()
            .fill(Color(uiColor: .separator))
            .frame(width: 1, height: height)
            .padding(.horizontal, 5)
            // Its bottom would sit on the baseline; lower it to the text's middle.
            .alignmentGuide(.firstTextBaseline) { $0.height * 0.85 }
            .accessibilityHidden(true)
    }
}

/// The Tide git item and the totals each open Changes, for a touch and for
/// VoiceOver. The touch target is as wide as the text and a few points
/// taller, without taking more room: the text alone is too short to hit,
/// and a touch already reaches it from about a finger's width to either
/// side. Unconditional, so the line keeps its identity when a read lands
/// and the line starts opening Changes.
private struct OpensChanges: ViewModifier {
    let open: (() -> Void)?
    private static let slop: CGFloat = 6

    func body(content: Content) -> some View {
        content
            .accessibilityAddTraits(open == nil ? [] : .isButton)
            .accessibilityHint(open == nil ? "" : "Opens Changes")
            .accessibilityAction { open?() }
            .padding(.vertical, Self.slop)
            .contentShape(.rect)
            .onTapGesture { open?() }
            .allowsHitTesting(open != nil)
            .padding(.vertical, -Self.slop)
    }
}

/// The status line counts as a row showing its Agent while it is on screen,
/// so an exit from Working rereads the totals it shows even with the Agents
/// list off screen, as on iPhone.
private struct AgentDetailChangesVisibility: ViewModifier {
    let changes: AgentDetailChanges?
    @State private var shown: AgentDetailChanges?

    func body(content: Content) -> some View {
        content
            .onAppear { show(changes) }
            .onDisappear { show(nil) }
            .onChange(of: changes?.agent.id) { _, _ in show(changes) }
            .onChange(of: changes?.agent.directory == nil) { _, lacksDirectory in
                if !lacksDirectory, let changes {
                    changes.rows.agentReportedDirectory(changes.agent)
                }
            }
    }

    private func show(_ next: AgentDetailChanges?) {
        if let shown { shown.rows.rowDisappeared(shown.agent.id) }
        if let next { next.rows.rowAppeared(next.agent) }
        shown = next
    }
}


/// What tapping the permission mode or the model does in Chat. Nil where
/// nothing can switch them (the terminal's status line, another program).
struct AgentSessionControls {
    /// Off while the Agent works: keys and `/model` would land in its turn.
    var isEnabled: Bool
    var isModelControlsEnabled = true
    var hasQueuedModelOrEffort = false
    /// Includes the preflight reads and waiting for terminal confirmation.
    var isSwitchingPermissionMode = false
    /// A launch opt-in or current live bypass, not a recorded transcript mode.
    var allowsBypassPermissions = false
    var modelChoices: [(id: String, title: String)] = AgentSessionSettings.modelChoices
    var effortChoices: [String] = AgentSessionSettings.effortChoices
    var modelMatches: (String?, String) -> Bool = AgentSessionSettings.model(_:is:)
    var setPermissionMode: (@MainActor (String) -> Void)? = nil
    var setModel: @MainActor (String) -> Void
    var setEffort: @MainActor (String) -> Void
}

struct AgentPermissionModeLabel: View {
    let settings: AgentSessionSettings
    var controls: AgentSessionControls? = nil
    @State private var confirmsBypass = false
    @Environment(\.colorScheme) private var colorScheme
    private static let touchSlop: CGFloat = 15

    var body: some View {
        Group {
            if let mode = settings.notablePermissionMode
                ?? (controls?.setPermissionMode == nil ? nil : settings.permissionMode ?? "")
            {
                permission(mode)
            }
        }
        .confirmationDialog("Skip every permission prompt?", isPresented: $confirmsBypass, titleVisibility: .visible) {
            Button("Bypass Permissions", role: .destructive) { controls?.setPermissionMode?("bypassPermissions") }
        } message: {
            Text("The Agent runs every tool without asking until you switch back.")
        }
    }

    @ViewBuilder
    private func permission(_ mode: String) -> some View {
        let isSwitching = controls?.isSwitchingPermissionMode == true
        let prefix = mode.isEmpty && !isSwitching ? "" : (mode == "plan" ? "⏸\u{FE0E} " : "⏵⏵ ")
        let text = HStack(alignment: .firstTextBaseline, spacing: 0) {
            if !prefix.isEmpty {
                Text(verbatim: prefix)
                    .opacity(isSwitching ? 0 : 1)
                    .overlay {
                        if isSwitching {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(permissionInk(mode))
                                .scaleEffect(0.65)
                                .accessibilityHidden(true)
                        }
                    }
            }
            Text(verbatim: AgentSessionSettings.permissionTitle(mode))
        }
            .font(.caption2.weight(.medium))
            .foregroundStyle(permissionInk(mode))
            .lineLimit(1)
            .fixedSize()
            .dynamicTypeSize(.xSmall ... .xxLarge)
        if let controls, let setPermissionMode = controls.setPermissionMode {
            Menu {
                Picker("Permission mode", selection: Binding(
                    get: { mode },
                    set: { choice in
                        if choice == "bypassPermissions" { confirmsBypass = true } else { setPermissionMode(choice) }
                    })
                ) {
                    ForEach(AgentSessionSettings.permissionChoices.filter {
                        $0 != "bypassPermissions" || controls.allowsBypassPermissions
                    }, id: \.self) { choice in
                        Text(AgentSessionSettings.permissionTitle(choice)).tag(choice)
                    }
                }
                .labelsHidden()
            } label: {
                text
                    .padding(.vertical, Self.touchSlop)
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .padding(.vertical, -Self.touchSlop)
            .disabled(!controls.isEnabled)
            .accessibilityLabel("Permission mode")
            .accessibilityValue(isSwitching
                ? String(localized: "Switching from \(AgentSessionSettings.permissionTitle(mode))")
                : AgentSessionSettings.permissionTitle(mode))
            .accessibilityIdentifier("agent-status-permission")
        } else {
            text
                .accessibilityLabel("Permission mode")
                .accessibilityValue(AgentSessionSettings.permissionTitle(mode))
                .accessibilityIdentifier("agent-status-permission")
        }
    }

    private func permissionInk(_ mode: String) -> Color {
        let dark = colorScheme == .dark
        let rgb: UInt32
        switch mode {
        case "default": rgb = dark ? 0x999999 : 0x666666
        case "acceptEdits": rgb = dark ? 0xAF87FF : 0x8700FF
        case "plan": rgb = dark ? 0x48968C : 0x006666
        case "auto": rgb = dark ? 0xFFC107 : 0x966C1E
        case "bypassPermissions", "dontAsk": rgb = dark ? 0xFF6B80 : 0xAB2B3F
        default: return .secondary
        }
        return Color(
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255)
    }
}
