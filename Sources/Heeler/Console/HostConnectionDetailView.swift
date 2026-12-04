import SwiftUI

/// Why one Host cannot connect, for the Console's connection sheet. Exists
/// only while the Host is reconnecting, stopped on a failure, or dialing a
/// retry after one; its inventory is empty then, so the sheet replaces
/// expanding the Host.
struct HostConnectionDetailPresentation: Equatable {
    /// The Server whose failure is shown, by its catalog record.
    let hostID: Host.ID
    let hostName: String
    let address: String
    let title: String
    let tone: HostConnectionTone
    /// "Attempt 3" while automatic recovery runs.
    let attempt: String?
    /// The failure shown; while dialing, the one the retry answers.
    let failure: TransportError
    let summary: String
    let detail: String?
    /// Only once nothing but the user can change the outcome; see Transport
    /// Error Presentation in `CONTEXT.md`.
    let recoverySuggestion: String?
    /// A connection attempt is dialing right now. Automatic recovery instead
    /// spends most of its time waiting out a backoff, which Retry Now cuts
    /// short.
    let isDialing: Bool
    /// The Host is still trying (dialing, or reconnecting on its own), so
    /// the user can stop it instead of waiting for a timeout.
    private(set) var canStop: Bool

    /// Why a Host cannot connect, from the Servers it has on: the connection
    /// is the Host's (ADR 0058). Nil while any Server is connected, since
    /// the Host then is. Otherwise the Server the Host's condition reads as
    /// (`ConsoleHostStatusPresentation.ranked`) explains it, or the next one
    /// with a failure to show, under the Host's name alone. Stop Connecting
    /// reaches every Server, so it is offered while any of them is still
    /// trying, whichever one explains the Host.
    init?(
        group: ConsoleHostSectionGroup,
        statuses: [Host.ID: EventsSessionStatus],
        standingFailures: [Host.ID: TransportError],
        lastFailure: TransportError? = nil
    ) {
        guard !group.servers.contains(where: { statuses[$0.id] == .connected }) else { return nil }
        let explained = ConsoleHostStatusPresentation.ranked(
            group, statuses: statuses, standingFailures: standingFailures
        ).lazy.compactMap { condition -> Self? in
            guard let server = group.servers.first(where: { $0.id == condition.serverID }) else {
                return nil
            }
            return Self(
                host: server, named: group.name, status: statuses[server.id],
                standingFailure: standingFailures[server.id], lastFailure: lastFailure)
        }.first
        guard var explained else { return nil }
        explained.canStop = group.servers.contains { server in
            switch statuses[server.id] {
            case .connecting, .reconnecting: true
            default: false
            }
        }
        self = explained
    }

    /// `lastFailure` is what the sheet saw before its own Retry Now: a
    /// reconnecting Host's retry dials without a standing failure, and the
    /// sheet must stay to show it. `name` is the Host's, where the sheet
    /// speaks for the Host and not this one Server of it.
    init?(
        host: Host, named name: String? = nil, status: EventsSessionStatus?,
        standingFailure: TransportError?, lastFailure: TransportError? = nil
    ) {
        let failure: TransportError
        switch status {
        case .reconnecting(let attempt, _, let retrying):
            failure = retrying
            title = String(localized: "Reconnecting")
            tone = .reconnecting
            self.attempt = String(localized: "Attempt \(attempt)")
            isDialing = false
            canStop = true
        case .failed(let stopped):
            failure = stopped
            title = String(localized: "Can't Connect")
            tone = .unavailable
            attempt = nil
            isDialing = false
            canStop = false
        case .connecting:
            guard let previous = standingFailure ?? lastFailure else { return nil }
            failure = previous
            title = String(localized: "Connecting…")
            tone = .pending
            attempt = nil
            isDialing = true
            canStop = true
        default:
            return nil
        }
        hostID = host.id
        hostName = name ?? host.displayName
        address = host.connectionSummary
        self.failure = failure
        let presentation = failure.presentation(usesHerdrEndpoint: host.herdrEndpoint != nil)
        summary = presentation.summary
        detail = presentation.detail
        let isStopped = if case .failed = status { true } else { false }
        recoverySuggestion = isStopped ? presentation.recoverySuggestion : nil
    }
}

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
