import SwiftUI
import HeelerCore
import HeelerDomain


/// The sheet a failing Host opens instead of expanding.
struct HostConnectionDetailView: View {
    let presentation: HostConnectionDetailPresentation
    let host: Host
    let catalog: HostStore
    /// The presenting Console's: inside the sheet, the size class describes
    /// the sheet, not the screen.
    let sheetPresentation: ConsoleSheetPresentation
    let isRetryInFlight: Bool
    /// Stops the Host's attempt; nil where stopping is not offered.
    var onStop: (() -> Void)? = nil
    let onRetry: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HostConnectionDetailContent(
                presentation: presentation, host: host, catalog: catalog,
                sheetPresentation: sheetPresentation,
                isRetryInFlight: isRetryInFlight, onStop: onStop, onRetry: onRetry
            )
            .toolbar {
                // A form sheet has no grabber to pull down.
                if sheetPresentation == .form {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
        }
        .modifier(ConsoleStatusSheetPresentationModifier(presentation: sheetPresentation))
    }
}

/// One failing Host's failure and Retry Now, inside a navigation stack: its
/// own sheet's root, or pushed from the sheet listing several Hosts.
struct HostConnectionDetailContent: View {
    let presentation: HostConnectionDetailPresentation
    let host: Host
    let catalog: HostStore
    let sheetPresentation: ConsoleSheetPresentation
    let isRetryInFlight: Bool
    var onStop: (() -> Void)? = nil
    let onRetry: () -> Void

    @State private var isEditing = false
    @State private var profileStore = SSHCertificateProfileStore.shared
    @State private var renewal = SSHCertificateRenewalController()

    /// Returns the Host's actionable certificate issue whenever its assigned Certificate Profile's
    /// stored certificate is currently missing, expired, or corrupt — even if the last recorded
    /// failure predated expiry. Once renewed, returns `nil` so the user gets `Retry Now` instead.
    private var actionableCertificateIssue: ActionableSSHCertificateIssue? {
        profileStore.actionableIssue(for: host)
    }

    var body: some View {
        let certIssue = actionableCertificateIssue
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let certIssue {
                    let isAlertTone = certIssue.isExpired || certIssue.reason == .corrupt
                    HStack(spacing: 10) {
                        Image(systemName: isAlertTone ? "exclamationmark.triangle.fill" : "key.fill")
                            .font(.headline)
                            .foregroundStyle(isAlertTone ? Color.errorInk : DeviceKeyCertificateStatusStyle.warningInk)
                            .accessibilityHidden(true)
                        Text(certIssue.headline)
                            .font(.headline)
                            .foregroundStyle(isAlertTone ? Color.errorInk : Color.primary)
                        Spacer(minLength: 0)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        if presentation.failure.isActionableCertificateFailure,
                           let detail = presentation.detail
                        {
                            Text(detail)
                                .font(.footnote.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        } else if case .expired(let expiredAt) = certIssue.reason {
                            Text(String(localized: "Valid until \(DeviceKeyCertificate.formatTimestamp(expiredAt))."))
                                .font(.footnote.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        Text(certIssue.reconnectExplanation(hostName: presentation.hostName))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    HStack(spacing: 10) {
                        HostStatusGlyph(tone: presentation.tone, icon: presentation.icon)
                        Text(presentation.title)
                            .font(.headline)
                        if let attempt = presentation.attempt {
                            Text(attempt)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    Text(
                        presentation.isDialing
                            ? String(localized: "Connecting to \(presentation.address)…") : presentation.address
                    )
                    .font(.subheadline.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    VStack(alignment: .leading, spacing: 6) {
                        if presentation.isDialing {
                            Text("Previous attempt")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .textCase(.uppercase)
                        }
                        Text(presentation.summary)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(presentation.isDialing ? .secondary : .primary)
                        if let detail = presentation.detail {
                            Text(detail)
                                .font(.footnote.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        if let suggestion = presentation.recoverySuggestion {
                            Text(suggestion)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .consoleSheetPage()
        // Pinned: however long the failure's detail, the one action
        // stays in reach.
        .sshCertificateRenewalSheets(controller: renewal)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if let error = renewal.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.errorInk)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: sheetPresentation == .form ? 360 : .infinity)
                }
                if let certIssue {
                    renewCertificateButton(issue: certIssue)
                } else {
                    retryButton
                }
                if presentation.canStop, let onStop {
                    Button("Stop Connecting", role: .cancel, action: onStop)
                        .controlSize(.large)
                        .accessibilityHint(
                            String(localized: "Stops trying to connect without waiting for a timeout. The Host stays paused until you retry."))
                }
            }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                // A form has no home indicator below it: the button sits as
                // far from the sheet's bottom edge as from its sides.
                .padding(.bottom, sheetPresentation == .form ? 20 : 12)
        }
        .navigationTitle(presentation.hostName)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(StatusFormPageBackground(presentation: sheetPresentation))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { isEditing = true }
            }
        }
        .sheet(isPresented: $isEditing) {
            // A full form over the shorter one, so the stack reads as one
            // card rather than two sheet styles layered.
            HostFormView(store: catalog, editing: catalog.machine(containing: host.id)?.formRecord ?? host)
                .modifier(ConsoleSheetPresentationModifier(presentation: sheetPresentation))
        }
    }

    @ViewBuilder
    private func renewCertificateButton(issue: ActionableSSHCertificateIssue) -> some View {
        let busy = renewal.isRenewing
        let title = issue.buttonTitle(isBusy: busy)

        Button {
            renewal.startRenewal(for: issue.profile)
        } label: {
            Text(title)
                .overlay(alignment: .leading) {
                    if busy {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                            .offset(x: -26)
                    }
                }
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .frame(maxWidth: sheetPresentation == .form ? 360 : .infinity)
        .allowsHitTesting(!busy)
        .accessibilityAddTraits(busy ? .updatesFrequently : [])
        .accessibilityIdentifier("console.connectionDetail.renewCertificate")
    }

    @ViewBuilder
    private var retryButton: some View {
        let busy = isRetryInFlight || presentation.isDialing
        Button(action: onRetry) {
            Text(busy ? "Connecting…" : "Retry Now")
                // An overlay, not a sibling: the spinner is taller than the
                // label and would grow the button.
                .overlay(alignment: .leading) {
                    if busy {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                            .offset(x: -26)
                    }
                }
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        // Across a whole form the bar would outweigh the failure it answers.
        .frame(maxWidth: sheetPresentation == .form ? 360 : .infinity)
        // Busy keeps the prominent look rather than a disabled gray, so the
        // spinner reads as work under way.
        .allowsHitTesting(!busy)
        .accessibilityAddTraits(busy ? .updatesFrequently : [])
    }
}

/// A regular-width status sheet's page ground, the same whether the page is
/// the sheet's root or pushed from its list, where navigation would
/// otherwise back the pushed page with its own.
private struct StatusFormPageBackground: ViewModifier {
    let presentation: ConsoleSheetPresentation

    @ViewBuilder
    func body(content: Content) -> some View {
        switch presentation {
        case .form:
            content.containerBackground(
                ConsoleStatusSheetPresentationModifier.formBackground, for: .navigation)
        case .inheritedSheet:
            content
        }
    }
}
