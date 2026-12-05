import SwiftUI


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

    /// Returns the Host's assigned Certificate Profile ONLY when the failure is an actionable certificate error
    /// AND the stored certificate for that profile is still missing/expired/corrupt. If a sibling Host
    /// already renewed the shared CA certificate, returns `nil` so the user gets `Retry Now` instead.
    private var actionableCertificateProfile: SSHCertificateProfile? {
        let _ = profileStore.revision
        guard host.authMethod == .deviceKey,
              presentation.failure.isActionableCertificateFailure,
              let profileID = host.certificateProfileID,
              let profile = profileStore.profile(id: profileID)
        else {
            return nil
        }
        if let cert = profileStore.cachedCertificate(for: profile.id), cert.isValid() {
            return nil
        }
        return profile
    }

    var body: some View {
        let certProfile = actionableCertificateProfile
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if certProfile != nil {
                    let isExpired: Bool = {
                        if case .deviceCertificateExpired = presentation.failure { return true }
                        return false
                    }()
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.headline)
                            .foregroundStyle(isExpired ? Color.errorInk : DeviceKeyCertificateStatusStyle.warningInk)
                            .accessibilityHidden(true)
                        Text(presentation.summary)
                            .font(.headline)
                            .foregroundStyle(isExpired ? Color.errorInk : Color.primary)
                        Spacer(minLength: 0)
                    }
                    VStack(alignment: .leading, spacing: 6) {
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
                } else {
                    HStack(spacing: 10) {
                        HostStatusGlyph(tone: presentation.tone)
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
                if let profile = actionableCertificateProfile {
                    renewCertificateButton(profile: profile)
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
    private func renewCertificateButton(profile: SSHCertificateProfile) -> some View {
        let busy = renewal.isRenewing
        let isMissing: Bool = {
            if case .deviceCertificateMissing = presentation.failure { return true }
            return false
        }()
        let title = SSHCertificateActionCopy.buttonTitle(
            profile: profile,
            hasCertificate: !isMissing,
            isBusy: busy)

        Button {
            renewal.startRenewal(for: profile) { _, _ in
                onRetry()
            }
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
