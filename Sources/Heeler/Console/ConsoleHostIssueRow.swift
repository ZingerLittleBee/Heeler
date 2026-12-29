import SwiftUI
import UIKit
import HeelerCore
import HeelerDomain

private let iconGap: CGFloat = 12

/// The Hosts behind the flat lists' summary, in a sheet, each once whatever
/// Servers it has on (ADR 0058). A Host that cannot connect pushes the
/// connection detail its own row would open; any other navigable condition
/// opens the Server it is of in the Hosts tab.
struct ConsoleHostIssuesSheet<Detail: View & SendableMetatype>: View {
    let issues: [ConsoleHostStatusPresentation]
    /// Hosts the connection detail explains, which push it, by the record
    /// their conditions are keyed by.
    let explained: Set<Host.ID>
    /// The presenting Console's: inside the sheet, the size class describes
    /// the sheet, not the screen.
    let sheetPresentation: ConsoleSheetPresentation
    let onOpenHost: (Host.ID) -> Void
    @ViewBuilder let detail: (Host.ID) -> Detail

    @State private var path: [Host.ID] = []
    @State private var profileStore = SSHCertificateProfileStore.shared
    @State private var certRenewal = SSHCertificateRenewalController()
    @Environment(\.dismiss) private var dismiss

    private func actionableCertificateIssue(
        for issue: ConsoleHostStatusPresentation
    ) -> ActionableSSHCertificateIssue? {
        profileStore.actionableIssue(forProfileID: issue.certificateProfileID)
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(issues) { @Sendable issue in
                        MainActorContent {
                            if let certIssue = actionableCertificateIssue(for: issue) {
                                certificateIssueRow(issue, certIssue: certIssue)
                            } else if explained.contains(issue.hostID) {
                                NavigationLink(value: issue.hostID) { row(issue) }
                            } else if issue.navigates {
                                Button { onOpenHost(issue.serverID) } label: {
                                    HStack {
                                        row(issue)
                                        // Drawn as the list draws the pushing rows' own,
                                        // so every row in the sheet discloses alike, and
                                        // theirs sits this far in from the row's edge.
                                        Image(systemName: "chevron.forward")
                                            .font(.body.weight(.semibold))
                                            .imageScale(.small)
                                            .foregroundStyle(disclosureInk)
                                            .padding(.trailing, 1.5)
                                            .accessibilityHidden(true)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .hoverEffect(.highlight)
                                .accessibilityHint("Opens this Host in the Hosts tab.")
                            } else {
                                row(issue)
                            }
                        }
                    }
                } footer: {
                    if let error = certRenewal.errorMessage {
                        Text(error)
                            .foregroundStyle(.errorInk)
                    }
                }
            }
            // Rows start under the title, not a section header's gap below.
            .contentMargins(.top, 4, for: .scrollContent)
            .consoleSheetPage()
            .navigationTitle(ConsoleHostIssueSummary(issues: issues)?.title ?? String(localized: "Hosts"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // A form sheet has no grabber to pull down.
                if sheetPresentation == .form {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
            .navigationDestination(for: Host.ID.self) { detail($0) }
            .sshCertificateRenewalSheets(controller: certRenewal)
        }
        .modifier(ConsoleStatusSheetPresentationModifier(presentation: sheetPresentation))
        // A Host that connects again has nothing left to explain.
        .onChange(of: explained) { _, explained in
            path.removeAll { !explained.contains($0) }
        }
    }

    private func certificateIssueRow(
        _ issue: ConsoleHostStatusPresentation,
        certIssue: ActionableSSHCertificateIssue
    ) -> some View {
        let profile = certIssue.profile
        let subtitle = certIssue.headline
        let sourceID = "issue.\(issue.hostID.uuidString)"
        let busy = certRenewal.renewingSourceID == sourceID
        let renewAction = {
            certRenewal.startRenewal(for: profile, sourceID: sourceID)
        }
        return HStack(spacing: iconGap) {
            Button(action: renewAction) {
                HStack(spacing: iconGap) {
                    HostStatusGlyph(tone: issue.tone, icon: issue.icon)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(issue.hostName)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .disabled(certRenewal.isRenewing)

            SSHCertificateRenewDiscButton(
                isBusy: busy,
                accessibilityLabelText: certIssue.buttonTitle(isBusy: false),
                action: renewAction
            )
            .fixedSize()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(issue.hostName), \(subtitle)")
        .accessibilityHint(
            profile.kind == .manual
                ? String(localized: "Opens the certificate paste sheet.")
                : String(localized: "Signs in to renew the certificate.")
        )
    }

    /// The ink of the list's own disclosure chevrons, measured against
    /// them. The list draws `tertiaryLabel`, which an opaque form sheet
    /// shows as is; a glass sheet renders it vibrant, darker in light mode
    /// than any plain label style, so there a translucent label matches.
    private var disclosureInk: Color {
        guard sheetPresentation != .form else { return Color(uiColor: .tertiaryLabel) }
        return Color(
            uiColor: UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(white: 1, alpha: 0.28) : UIColor(white: 0, alpha: 0.36)
            })
    }

    private func row(_ issue: ConsoleHostStatusPresentation) -> some View {
        HStack(spacing: iconGap) {
            HostStatusGlyph(tone: issue.tone, icon: issue.icon)
            VStack(alignment: .leading, spacing: 2) {
                // Full strength: every Host here has a problem, so the
                // list's dimming of not-ready names would only gray them all.
                Text(issue.hostName)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text(issue.status)
                    .font(.subheadline)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(issue.message)
    }
}

/// Bottom-trailing floating Host status tile for the Agents and Terminals
/// lists: expands briefly when a Host enters an issue state (or escalates to a
/// failure), then settles into a compact squircle tile with a linear bottom
/// status bar so it never collides with circular Agent Status Rings or
/// displaces list rows.
struct ConsoleHostIssueCornerBadge: View {
    let issues: [ConsoleHostStatusPresentation]
    let onOpenHost: (Host.ID) -> Void
    let onShowAll: () -> Void
    var accessibilityID: String
    var scrollActivity: ConsoleScrollActivity? = nil

    @State private var isExpanded: Bool
    @State private var seenAttentionKeys: Set<ConsoleHostIssueCornerPresentation.AttentionKey> = []
    @State private var collapseGeneration = 0
    @State private var profileStore = SSHCertificateProfileStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let cornerRadius: CGFloat = 12
    private static let tileSide: CGFloat = 38
    private static let hitTargetOutset: CGFloat = 3
    private static let expandIdleKey = "console.hostIssueBadge.expand"
    private static let collapseIdleKey = "console.hostIssueBadge.collapse"

    init(
        issues: [ConsoleHostStatusPresentation],
        onOpenHost: @escaping (Host.ID) -> Void,
        onShowAll: @escaping () -> Void,
        accessibilityID: String = "agents.hostIssues.badge",
        scrollActivity: ConsoleScrollActivity? = nil
    ) {
        self.issues = issues
        self.onOpenHost = onOpenHost
        self.onShowAll = onShowAll
        self.accessibilityID = accessibilityID
        self.scrollActivity = scrollActivity
        _isExpanded = State(initialValue: !issues.isEmpty)
    }

    private var presentation: ConsoleHostIssueCornerPresentation? {
        ConsoleHostIssueCornerPresentation(issues: issues)
    }

    private var soleCertificateIssue: ActionableSSHCertificateIssue? {
        guard issues.count == 1, let issue = issues.first, !issue.isConnected else { return nil }
        return profileStore.actionableIssue(forProfileID: issue.certificateProfileID)
    }

    var body: some View {
        let current = presentation
        let attentionKeys = current?.attentionKeys ?? []
        Group {
            if let current {
                button(for: current)
                    .transition(
                        .scale(scale: 0.86, anchor: .bottomTrailing).combined(with: .opacity))
            }
        }
        .onChange(of: attentionKeys, initial: true) { _, next in
            guard !next.isEmpty else {
                scrollActivity?.cancelIdle(key: Self.expandIdleKey)
                scrollActivity?.cancelIdle(key: Self.collapseIdleKey)
                seenAttentionKeys = []
                isExpanded = false
                collapseGeneration += 1
                return
            }
            let hasNewAttention = !next.subtracting(seenAttentionKeys).isEmpty
            seenAttentionKeys = next
            if hasNewAttention {
                expandTemporarily(deferWhileScrolling: true)
            }
        }
        .task(id: collapseGeneration) {
            let generation = collapseGeneration
            guard isExpanded, generation > 0 else { return }
            do {
                try await Task.sleep(for: .seconds(3))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            if let scrollActivity, scrollActivity.isScrolling {
                scrollActivity.runWhenIdle(key: Self.collapseIdleKey) {
                    guard collapseGeneration == generation, isExpanded else { return }
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) {
                        isExpanded = false
                    }
                }
            } else {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) {
                    isExpanded = false
                }
            }
        }
        .onDisappear {
            scrollActivity?.cancelIdle(key: Self.expandIdleKey)
            scrollActivity?.cancelIdle(key: Self.collapseIdleKey)
        }
    }

    private func button(for current: ConsoleHostIssueCornerPresentation) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        return Button {
            handleTap(current.action)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "server.rack")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(iconColor(for: current.tone))
                    .frame(width: 18, height: 18)
                if isExpanded {
                    expandedLabel(for: current)
                        .transition(.opacity)
                }
            }
            .offset(y: -1)
            .padding(.leading, 10)
            .padding(.trailing, isExpanded ? 12 : 10)
            .padding(.vertical, isExpanded ? 8 : 0)
            .frame(minWidth: Self.tileSide, minHeight: Self.tileSide)
            .frame(maxWidth: isExpanded ? 260 : nil)
            .overlay(alignment: .bottom) {
                ConsoleHostIssueBottomBar(tone: current.tone, animates: current.animatesBar)
                    .padding(.horizontal, 5)
                    .padding(.bottom, 3)
            }
            .background(.regularMaterial, in: shape)
            .overlay {
                shape.strokeBorder(.primary.opacity(0.14), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.2), radius: 10, x: 0, y: 4)
            .overlay(alignment: .topTrailing) {
                if let badge = current.badgeText(isExpanded: isExpanded) {
                    Text(verbatim: badge)
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(badgeColor(for: current.tone), in: Capsule())
                        .offset(x: 5, y: -5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(Self.hitTargetOutset)
            .contentShape(Rectangle())
        }
        .buttonStyle(ConsoleHostIssueCornerButtonStyle())
        .hoverEffect(.highlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            soleCertificateIssue.map { "\(current.expandedTitle): \($0.headline)" }
                ?? current.accessibilityLabel
        )
        .accessibilityHint(current.accessibilityHint ?? "")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(accessibilityID)
    }

    private func expandedLabel(for current: ConsoleHostIssueCornerPresentation) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(verbatim: current.expandedTitle)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            if let status = soleCertificateIssue?.shortStatus ?? current.expandedStatus {
                Text(verbatim: "· \(status)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
    }

    private func handleTap(_ action: ConsoleHostIssueCornerPresentation.Action) {
        switch action {
        case .showAll:
            onShowAll()
        case .openHost(let hostID):
            onOpenHost(hostID)
        case .toggleExpanded:
            scrollActivity?.cancelIdle(key: Self.expandIdleKey)
            scrollActivity?.cancelIdle(key: Self.collapseIdleKey)
            if isExpanded {
                collapseGeneration += 1
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                    isExpanded = false
                }
            } else {
                expandTemporarily(deferWhileScrolling: false)
            }
        }
    }

    private func expandTemporarily(deferWhileScrolling: Bool) {
        scrollActivity?.cancelIdle(key: Self.collapseIdleKey)
        if deferWhileScrolling, !isExpanded, let scrollActivity, scrollActivity.isScrolling {
            scrollActivity.runWhenIdle(key: Self.expandIdleKey) {
                guard !seenAttentionKeys.isEmpty else { return }
                collapseGeneration += 1
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) {
                    isExpanded = true
                }
            }
            return
        }
        scrollActivity?.cancelIdle(key: Self.expandIdleKey)
        collapseGeneration += 1
        if !isExpanded {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) {
                isExpanded = true
            }
        }
    }

    private func iconColor(for tone: HostConnectionTone) -> Color {
        switch tone {
        case .unavailable: .red
        case .paused: .secondary
        case .connected, .pending, .reconnecting, .warning: .primary
        }
    }

    private func badgeColor(for tone: HostConnectionTone) -> Color {
        switch tone {
        case .unavailable: .red
        case .paused: .secondary
        case .connected, .pending, .reconnecting, .warning: .orange
        }
    }
}

private struct ConsoleHostIssueCornerButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}

private struct ConsoleHostIssueBottomBar: View {
    let tone: HostConnectionTone
    let animates: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isSidebarListShown) private var isSidebarListShown

    private static let height: CGFloat = 2.5

    private var barUIColor: UIColor {
        switch tone {
        case .unavailable: UIColor.systemRed.withAlphaComponent(0.9)
        case .paused, .connected: UIColor.secondaryLabel.withAlphaComponent(0.55)
        case .pending, .reconnecting, .warning: UIColor.systemOrange.withAlphaComponent(0.9)
        }
    }

    private var trackUIColor: UIColor {
        switch tone {
        case .unavailable: UIColor.systemRed.withAlphaComponent(0.9 * 0.22)
        case .paused, .connected: UIColor.secondaryLabel.withAlphaComponent(0.55 * 0.22)
        case .pending, .reconnecting, .warning: UIColor.systemOrange.withAlphaComponent(0.9 * 0.22)
        }
    }

    var body: some View {
        if animates && !reduceMotion {
            ConsoleHostIssueIndeterminateBar(
                fillColor: barUIColor,
                trackColor: trackUIColor,
                isAnimating: scenePhase == .active && isSidebarListShown)
                .frame(height: Self.height)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else {
            Capsule()
                .fill(Color(uiColor: barUIColor))
                .frame(height: Self.height)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct ConsoleHostIssueIndeterminateBar: UIViewRepresentable {
    let fillColor: UIColor
    let trackColor: UIColor
    let isAnimating: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    func makeUIView(context: Context) -> BarView {
        BarView(
            fillColor: fillColor,
            trackColor: trackColor,
            isAnimating: isAnimating,
            colorScheme: colorScheme,
            colorSchemeContrast: colorSchemeContrast)
    }

    func updateUIView(_ view: BarView, context: Context) {
        view.configure(
            fillColor: fillColor,
            trackColor: trackColor,
            isAnimating: isAnimating,
            colorScheme: colorScheme,
            colorSchemeContrast: colorSchemeContrast)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize, uiView: BarView, context: Context
    ) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 0, height: 2.5))
    }

    final class BarView: UIView {
        private static let animationKey = "heeler.hostIssueBar.slide"
        private static let cycleSeconds: CFTimeInterval = 1.6

        private let trackLayer = CALayer()
        private let thumbLayer = CALayer()
        private var fillColor: UIColor
        private var trackColor: UIColor
        private var isAnimating: Bool
        private var colorScheme: ColorScheme
        private var colorSchemeContrast: ColorSchemeContrast
        private var hasResolvedColorForWindow = false
        private var lastBoundsSize: CGSize = .zero

        init(
            fillColor: UIColor,
            trackColor: UIColor,
            isAnimating: Bool,
            colorScheme: ColorScheme,
            colorSchemeContrast: ColorSchemeContrast
        ) {
            self.fillColor = fillColor
            self.trackColor = trackColor
            self.isAnimating = isAnimating
            self.colorScheme = colorScheme
            self.colorSchemeContrast = colorSchemeContrast
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            isOpaque = false
            clearsContextBeforeDrawing = false
            backgroundColor = .clear
            clipsToBounds = true
            layer.addSublayer(trackLayer)
            layer.addSublayer(thumbLayer)
            updateColors()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        func configure(
            fillColor: UIColor,
            trackColor: UIColor,
            isAnimating: Bool,
            colorScheme: ColorScheme,
            colorSchemeContrast: ColorSchemeContrast
        ) {
            let appearanceChanged =
                self.colorScheme != colorScheme || self.colorSchemeContrast != colorSchemeContrast
            let fillChanged = self.fillColor !== fillColor && !self.fillColor.isEqual(fillColor)
            let trackChanged = self.trackColor !== trackColor && !self.trackColor.isEqual(trackColor)
            if fillChanged || trackChanged || appearanceChanged {
                self.fillColor = fillColor
                self.trackColor = trackColor
                self.colorScheme = colorScheme
                self.colorSchemeContrast = colorSchemeContrast
                updateColors()
            }
            if self.isAnimating != isAnimating {
                self.isAnimating = isAnimating
                syncAnimation(forceRestart: false)
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                if !hasResolvedColorForWindow {
                    hasResolvedColorForWindow = true
                    updateColors()
                }
                if bounds.width > 0, bounds.height > 0 {
                    syncAnimation(forceRestart: false)
                }
            } else {
                hasResolvedColorForWindow = false
                if thumbLayer.animation(forKey: Self.animationKey) != nil {
                    thumbLayer.removeAnimation(forKey: Self.animationKey)
                }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != lastBoundsSize else { return }
            lastBoundsSize = bounds.size
            let width = bounds.width
            let height = bounds.height
            let radius = height / 2
            let thumbWidth = max(width * 0.52, min(width, 10))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.cornerRadius = radius
            trackLayer.frame = bounds
            trackLayer.cornerRadius = radius
            thumbLayer.bounds = CGRect(x: 0, y: 0, width: thumbWidth, height: height)
            thumbLayer.position = CGPoint(x: thumbWidth / 2, y: height / 2)
            thumbLayer.cornerRadius = radius
            CATransaction.commit()
            syncAnimation(forceRestart: true)
        }

        private func updateColors() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            trackLayer.backgroundColor = trackColor.resolvedColor(with: traitCollection).cgColor
            thumbLayer.backgroundColor = fillColor.resolvedColor(with: traitCollection).cgColor
            CATransaction.commit()
        }

        private func syncAnimation(forceRestart: Bool) {
            let width = bounds.width
            let thumbWidth = max(width * 0.52, min(width, 10))
            let travel = max(width - thumbWidth, 0)
            let shouldAnimate =
                isAnimating && window != nil && width > 0 && bounds.height > 0 && travel > 0
            if shouldAnimate {
                if forceRestart {
                    thumbLayer.removeAnimation(forKey: Self.animationKey)
                }
                guard thumbLayer.animation(forKey: Self.animationKey) == nil else { return }
                let slide = CABasicAnimation(keyPath: "position.x")
                slide.fromValue = thumbWidth / 2
                slide.toValue = thumbWidth / 2 + travel
                slide.duration = Self.cycleSeconds / 2
                slide.autoreverses = true
                slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                slide.repeatCount = .infinity
                slide.isRemovedOnCompletion = false
                let mediaNow = CACurrentMediaTime()
                let layerNow = thumbLayer.convertTime(mediaNow, from: nil)
                let phase = mediaNow.truncatingRemainder(dividingBy: Self.cycleSeconds)
                slide.beginTime = layerNow - phase
                thumbLayer.add(slide, forKey: Self.animationKey)
            } else if thumbLayer.animation(forKey: Self.animationKey) != nil {
                thumbLayer.removeAnimation(forKey: Self.animationKey)
            }
        }
    }
}
