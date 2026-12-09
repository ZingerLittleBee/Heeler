import SwiftUI
import HeelerCore
import HeelerChatCore
import HeelerDomain










/// In the conversation's place while there is nothing to show.
struct ChatUnavailableView: View {
    let reason: ChatUnavailableReason
    var launchNotice: ChatLaunchNotice?
    /// Check Again is looking, so its capsule spins instead.
    var isChecking = false
    let retry: () -> Void
    let showAgentTerminal: () -> Void
    var chooseConversation: (() -> Void)?
    /// Opens the one configuration edit that can settle this reason.
    var reviewEdit: (() -> Void)?
    /// Opens what writes Heeler's extension, on a native Windows core Host.
    var addExtension: (() -> Void)?
    var installDroidHook: (() -> Void)?
    var installAmp: (() -> Void)?
    var droidStartupStep: String?
    var droidHooksDisabled = false

    private var awaitedDroidStep: String? {
        reason == .cannotTellSession(.droid) ? droidStartupStep : nil
    }

    private var offersDroidHook: Bool {
        installDroidHook != nil && reason == .cannotTellSession(.droid) && awaitedDroidStep == nil && !droidHooksDisabled
    }

    var body: some View {
        ContentUnavailableView {
            Label(
                awaitedDroidStep == nil ? reason.title(launchNotice: launchNotice) : String(localized: "Finish Droid Startup"),
                systemImage: reason.systemImage(launchNotice: launchNotice))
        } description: {
            if let awaitedDroidStep {
                Text(awaitedDroidStep)
            } else if reason == .cannotTellSession(.droid), droidHooksDisabled {
                Text("Factory hooks are disabled in this account’s settings. Enable hooks and resume Droid in this terminal.")
            } else if reason == .cannotTellSession(.droid), installDroidHook == nil {
                Text("Open this Agent’s terminal and check that Herdr’s Droid integration reports the running session.")
            } else {
                reason.unavailableDescription(launchNotice: launchNotice)
            }
        } actions: {
            VStack(spacing: 12) {
                VStack(spacing: 10) {
                    capsuleActions
                }
                .fixedSize(horizontal: true, vertical: false)

                if awaitedDroidStep == nil, let guide = reason.guideURL(launchNotice: launchNotice) {
                    Link(destination: guide) {
                        HStack(spacing: 4) {
                            Text("Learn More")
                                .font(.footnote.weight(.medium))
                            Image(systemName: "arrow.up.right")
                                .font(.caption2.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 8)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("chat.unavailable.learnMore")
                }
            }
        }
        .accessibilityIdentifier("chat.unavailable")
    }

    /// Whether a settling action leads the capsule stack as the primary action.
    private var hasSettlingAction: Bool {
        chooseConversation != nil
            || offersDroidHook
            || (ampInstallTitle != nil && installAmp != nil)
            || (reviewEdit != nil && reason.offersOpenCodePluginEdit)
            || (addExtension != nil && reason.offersHeelersExtension)
    }

    private var ampInstallTitle: String? {
        switch reason {
        case .amp(.missing): String(localized: "Install Amp Plugin")
        case .amp(.update): String(localized: "Update Amp Plugin")
        default: nil
        }
    }

    @ViewBuilder private var capsuleActions: some View {
        if let installDroidHook, offersDroidHook {
            Button("Install Droid Hook…", action: installDroidHook)
                .buttonStyle(UnavailableCapsuleStyle(prominence: .primary))
                .accessibilityIdentifier("chat.droid.install")
        }
        if let ampInstallTitle, let installAmp {
            Button(ampInstallTitle, action: installAmp)
                .buttonStyle(UnavailableCapsuleStyle(prominence: .primary))
                .accessibilityIdentifier("chat.amp.install")
        }
        if let chooseConversation {
            Button(action: chooseConversation) { Text(ChatCandidatePickerView.title) }
                .buttonStyle(UnavailableCapsuleStyle(prominence: .primary))
                .accessibilityIdentifier("chat.chooseConversation")
        }
        if let reviewEdit, reason.offersOpenCodePluginEdit {
            Button(action: reviewEdit) { Text(OpenCodePluginEdit.offerTitle) }
                .buttonStyle(UnavailableCapsuleStyle(prominence: chooseConversation == nil ? .primary : .secondary))
                .accessibilityIdentifier("chat.unavailable.openCodeEdit")
        }
        if let addExtension, reason.offersHeelersExtension {
            Button(action: addExtension) { Text("Add Heeler's Extension…") }
                .buttonStyle(UnavailableCapsuleStyle(prominence: chooseConversation == nil ? .primary : .secondary))
                .accessibilityIdentifier("chat.unavailable.addExtension")
        }
        Button(action: showAgentTerminal) { Text(AgentDetailSurface.terminal.showTitle) }
            .buttonStyle(UnavailableCapsuleStyle(prominence: hasSettlingAction ? .secondary : .primary))
            .accessibilityIdentifier("chat.unavailable.showAgentTerminal")
        if reason.offersRetry {
            Button(action: retry) {
                Text("Check Again")
                    // Hidden rather than gone, so the capsule keeps its width.
                    .opacity(isChecking ? 0 : 1)
                    .overlay {
                        if isChecking { ProgressView() }
                    }
            }
            .buttonStyle(UnavailableCapsuleStyle(prominence: .secondary))
            .allowsHitTesting(!isChecking)
            .accessibilityLabel(isChecking ? Text("Checking") : Text("Check Again"))
            .accessibilityIdentifier("chat.unavailable.checkAgain")
            // A new button rather than new content: draws the active state
            // cleanly when switching between label and spinner.
            .id(isChecking)
        }
    }
}

extension ChatUnavailableReason {
    private static let inlineNoDaemon = "-\u{2060}-\u{2060}no\u{2060}-\u{2060}daemon"
    private static let inlineNoExtensions = "-\u{2060}-\u{2060}no\u{2060}-\u{2060}extensions"

    func unavailableDescription(launchNotice: ChatLaunchNotice?) -> Text {
        if self.launchNotice(launchNotice) == .codexSharedServer {
            let command = Self.inlineCode("codex\u{00A0}\(Self.inlineNoDaemon)\u{00A0}resume")
            return Text(
                "Exit Codex, then run \(command).",
                comment: "In Chat's place when Codex started without --no-daemon: the resume command")
        }
        switch self {
        case .codexSharedDaemon:
            let command = Self.inlineCode("codex\u{00A0}resume\u{00A0}\(Self.inlineNoDaemon)")
            return Text(
                "Exit Codex, run \(command), and pick the conversation in Codex's list.",
                comment: "In Chat's place on herdr-core when Codex started without --no-daemon: the resume command")
        case .multipleSessions(.codex, _):
            let resumeCommand = Self.inlineCode("codex\u{00A0}resume\u{00A0}\(Self.inlineNoDaemon)")
            return Text(
                "This Codex holds multiple conversations. Exit Codex and run \(resumeCommand).",
                comment: "In Chat's place when Codex holds multiple conversations after /new: the resume command")
        case .extensionNotLoaded(let program, true):
            let flag = Self.inlineCode(Self.inlineNoExtensions)
            if program == .omp {
                return Text(
                    "Restart Oh My Pi without \(flag), or send a first message in the terminal.",
                    comment: "In Chat's place when Oh My Pi started with --no-extensions: the flag")
            }
            return Text(
                "Restart \(program.chatName) without \(flag).",
                comment: "In Chat's place when Pi or Oh My Pi started with --no-extensions: program name, then the flag")
        default:
            return Text(explanation(launchNotice: launchNotice))
        }
    }

    private static func inlineCode(_ text: String) -> Text {
        Text(verbatim: text)
            .font(.subheadline.monospaced().weight(.medium))
            .foregroundStyle(Color.primary.opacity(0.88))
    }
}

struct ChatReadTimeoutView: View {
    static let systemImage = "clock.arrow.circlepath"

    let timeoutRetry: ChatTimeoutRetry?
    var isChecking = false
    let retryNow: () -> Void
    let showAgentTerminal: () -> Void

    private var isPersistent: Bool { timeoutRetry?.isPersistent == true }

    var body: some View {
        ContentUnavailableView {
            Label(
                isPersistent
                    ? String(localized: "Host Still Not Answering") : String(localized: "Host Is Slow to Answer"),
                systemImage: Self.systemImage)
        } description: {
            VStack(spacing: 12) {
                Text(
                    isPersistent
                        ? String(localized: "Chat's last few tries timed out. The Host may be under heavy load. The Agent keeps running.")
                        : String(localized: "Reading the conversation timed out. Chat tries again on its own."))
                ChatRetryCountdown(nextAttempt: timeoutRetry?.nextAttempt)
                    .font(.footnote)
            }
        } actions: {
            VStack(spacing: 10) {
                if isPersistent {
                    terminalButton(prominence: .primary)
                    retryButton(prominence: .secondary)
                } else {
                    retryButton(prominence: .primary)
                    terminalButton(prominence: .secondary)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityIdentifier("chat.readTimedOut")
    }

    private func retryButton(prominence: UnavailableCapsuleStyle.Prominence) -> some View {
        Button(action: retryNow) {
            Text("Retry Now")
                .opacity(isChecking ? 0 : 1)
                .overlay {
                    if isChecking { ProgressView() }
                }
        }
        .buttonStyle(UnavailableCapsuleStyle(prominence: prominence))
        .allowsHitTesting(!isChecking)
        .accessibilityLabel(isChecking ? Text("Trying Again") : Text("Retry Now"))
        .accessibilityIdentifier("chat.readTimedOut.retry")
        .id(isChecking)
    }

    private func terminalButton(prominence: UnavailableCapsuleStyle.Prominence) -> some View {
        Button(action: showAgentTerminal) { Text(AgentDetailSurface.terminal.showTitle) }
            .buttonStyle(UnavailableCapsuleStyle(prominence: prominence))
            .accessibilityIdentifier("chat.readTimedOut.showAgentTerminal")
    }
}

struct ChatReadFailedView: View {
    let explanation: String
    var isChecking = false
    let retry: () -> Void
    let showAgentTerminal: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Couldn't Read the Conversation", systemImage: "exclamationmark.triangle")
        } description: {
            Text(explanation)
        } actions: {
            VStack(spacing: 10) {
                Button(action: retry) {
                    Text("Retry")
                        .opacity(isChecking ? 0 : 1)
                        .overlay {
                            if isChecking { ProgressView() }
                        }
                }
                .buttonStyle(UnavailableCapsuleStyle(prominence: .primary))
                .allowsHitTesting(!isChecking)
                .accessibilityLabel(isChecking ? Text("Trying Again") : Text("Retry"))
                .accessibilityIdentifier("chat.readFailed.retry")
                .id(isChecking)
                Button(action: showAgentTerminal) { Text(AgentDetailSurface.terminal.showTitle) }
                    .buttonStyle(UnavailableCapsuleStyle(prominence: .secondary))
                    .accessibilityIdentifier("chat.readFailed.showAgentTerminal")
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityIdentifier("chat.readFailed")
    }
}

struct ChatRetryCountdown: View {
    let nextAttempt: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(Self.text(nextAttempt: nextAttempt, now: context.date))
                .monospacedDigit()
        }
    }

    static func text(nextAttempt: Date?, now: Date) -> String {
        let seconds = nextAttempt.map { Int($0.timeIntervalSince(now).rounded(.up)) } ?? 0
        guard seconds > 0 else { return String(localized: "Trying again…") }
        let wait = Duration.seconds(seconds).formatted(.units(allowed: [.seconds], width: .narrow))
        return String(localized: "Next try in \(wait)")
    }
}

/// Equal-width primary/secondary capsule stack matching the themed surface,
/// for a screen that stands in for content and stacks its ways out. The
/// stack around the buttons takes `fixedSize(horizontal:vertical:)`, so
/// every capsule is as wide as the widest.
struct UnavailableCapsuleStyle: ButtonStyle {
    enum Prominence {
        case primary
        case secondary
    }

    let prominence: Prominence

    func makeBody(configuration: Configuration) -> some View {
        CapsuleLabel(prominence: prominence, configuration: configuration)
    }

    private struct CapsuleLabel: View {
        let prominence: Prominence
        let configuration: Configuration
        @Environment(\.themeColors) private var themeColors
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isEnabled) private var isEnabled
        @ScaledMetric(relativeTo: .callout) private var minimumButtonWidth: CGFloat = 196

        private var labelColor: Color {
            prominence == .primary ? themeColors.background : Color.primary.opacity(0.92)
        }

        var body: some View {
            configuration.label
                .font(prominence == .primary ? .callout.weight(.semibold) : .callout.weight(.medium))
                .foregroundStyle(labelColor)
                .tint(labelColor)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
                .frame(
                    minWidth: minimumButtonWidth,
                    maxWidth: .infinity,
                    minHeight: prominence == .primary ? 44 : 42)
                .background {
                    if prominence == .primary {
                        Capsule().fill(Color.primary)
                    } else {
                        Capsule()
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.06))
                            .overlay {
                                Capsule().strokeBorder(
                                    LinearGradient(
                                        colors: [
                                            Color.primary.opacity(colorScheme == .dark ? 0.26 : 0.16),
                                            Color.primary.opacity(0.08),
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing),
                                    lineWidth: 1)
                            }
                    }
                }
                .contentShape(.capsule)
                .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
        }
    }
}

/// While Chat looks for the transcript and has nothing saved to show.
struct ChatLocatingView: View {
    var body: some View {
        ProgressView {
            Text("Looking for the conversation…")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("chat.locating")
    }
}

/// A conversation with nothing in it yet.
struct ChatEmptyConversationView: View {
    var description = String(localized: "Messages you and the Agent send show here.")

    var body: some View {
        ContentUnavailableView(
            "No Messages Yet", systemImage: "bubble.left.and.bubble.right",
            description: Text(description))
        .accessibilityIdentifier("chat.empty")
    }
}
