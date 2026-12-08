import SwiftUI
import UIKit
import HeelerCore
import HeelerDomain

/// Detail screen for a single Certificate Profile (`.stepCA` or `.manual`).
struct SSHCertificateProfileDetailView: View {
    @State private var profile: SSHCertificateProfile
    @State private var profileStore = SSHCertificateProfileStore.shared
    @State private var renewal = SSHCertificateRenewalController()

    @Environment(HostStore.self) private var hostStore: HostStore?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    private let credentials = HostCredentialsProvider()

    @State private var certificateStatus: DeviceKeyCertificateStore.LoadResult = .missing
    @State private var showAdvanced = false
    @State private var showClearCertConfirmation = false
    @State private var showRemoveConfirmation = false
    @State private var didDelete = false
    @State private var didCopyRedirectURI = false
    @State private var validationError: String?

    init(profile: SSHCertificateProfile) {
        _profile = State(initialValue: profile)
    }

    private var certificate: DeviceKeyCertificate? {
        if case .valid(let cert) = certificateStatus { return cert }
        return nil
    }

    var body: some View {
        List {
            statusSection
            primaryActionSection
            settingsSection
            destructiveSection
        }
        .readableColumnPage()
        .navigationTitle(profile.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .sshCertificateRenewalSheets(controller: renewal)
        .task {
            reloadCertificate()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                reloadCertificate()
            }
        }
        .onChange(of: profile.caURL) { _, _ in
            validationError = validationMessage(for: profile)
        }
        .onChange(of: profile.rootFingerprintSHA256) { _, _ in
            validationError = validationMessage(for: profile)
        }
        .onDisappear {
            _ = saveProfileEdits()
        }
    }

    // MARK: - 1. Certificate Status

    private var statusSection: some View {
        Section {
            if let cert = certificate {
                SSHIdentityCertificateCard(certificate: cert)
                let missing = (profileStore.profile(id: profile.id) ?? profile).principalsMissing(from: cert)
                if !missing.isEmpty {
                    Text(
                        "This certificate is not valid for “\(missing.joined(separator: ", "))”. If renewing does not add it, the Certificate Authority does not allow it for your account."
                    )
                    .font(.caption)
                    .foregroundStyle(DeviceKeyCertificateStatusStyle.warningInk)
                    .accessibilityIdentifier("sshIdentity.detail.principalsMissing")
                }
            } else if certificateStatus == .corrupt {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title3)
                        .foregroundStyle(.errorInk)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Certificate Corrupted")
                            .font(.headline)
                            .foregroundStyle(.errorInk)
                        Text("The stored certificate could not be read. Request or paste a new certificate.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            } else {
                HStack(spacing: 12) {
                    Image(systemName: profile.kind == .manual ? "doc.text" : "key.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("No Active Certificate")
                            .font(.headline)
                        Text(
                            profile.kind == .manual
                                ? String(localized: "Paste an OpenSSH user certificate signed for this Device Key.")
                                : String(localized: "Sign in to \(profile.displayName) to request a short-lived SSH certificate.")
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Certificate Status")
        }
    }

    // MARK: - 2. Primary Action

    @ViewBuilder
    private var primaryActionSection: some View {
        if case .unknown = profile.kind {
            Section {
                Text("This certificate profile was created by a newer version of Heeler.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else {
            Section {
                let buttonTitle = SSHCertificateActionCopy.buttonTitle(
                    profile: profile,
                    hasCertificate: certificate != nil,
                    isBusy: renewal.isRenewing)
                if profile.kind == .manual {
                    Button {
                        renewal.openManualPaste(for: profile) { _, newCert in
                            certificateStatus = .valid(newCert)
                        }
                    } label: {
                        Text(buttonTitle)
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("sshIdentity.detail.pastePrimary")
                } else {
                    Button {
                        guard saveProfileEdits() else { return }
                        renewal.startRenewal(for: profile) { updatedProfile, newCert in
                            profile = updatedProfile
                            certificateStatus = .valid(newCert)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Spacer()
                            if renewal.isRenewing {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(buttonTitle)
                            Spacer()
                        }
                    }
                    .disabled(renewal.isRenewing)
                    .accessibilityIdentifier("sshIdentity.detail.renewPrimary")
                }
            } footer: {
                if let error = renewal.errorMessage ?? validationError {
                    Text(error)
                        .foregroundStyle(.errorInk)
                }
            }
        }
    }

    // MARK: - 3. Settings

    private var settingsSection: some View {
        Section {
            DisclosureGroup("Settings", isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Name")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Profile Name", text: $profile.name)
                        .onSubmit { _ = saveProfileEdits() }
                        .accessibilityLabel(Text("Name"))
                        .accessibilityIdentifier("sshIdentity.detail.name")
                }

                if profile.kind == .stepCA {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("CA URL")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        TextField("ca.example.com", text: $profile.caURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onSubmit { _ = saveProfileEdits() }
                            .accessibilityLabel(Text("CA URL"))
                            .accessibilityIdentifier("sshIdentity.detail.caURL")
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Provisioner (optional)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        TextField("Automatic", text: $profile.provisioner)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onSubmit { _ = saveProfileEdits() }
                            .accessibilityLabel(Text("Provisioner (optional)"))
                            .accessibilityIdentifier("sshIdentity.detail.provisioner")
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("SSH Principal(s) (optional)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        let principalPlaceholder = certificate.flatMap { cert in
                            cert.validPrincipals.isEmpty ? nil : cert.validPrincipals.joined(separator: ", ")
                        } ?? String(localized: "Automatic (e.g. alice, dev)")
                        TextField(principalPlaceholder, text: $profile.principal)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onSubmit { _ = saveProfileEdits() }
                            .accessibilityLabel(Text("SSH Principal(s) (optional)"))
                            .accessibilityIdentifier("sshIdentity.detail.principal")
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Root CA SHA-256 Fingerprint (optional)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        TextField("64-character hex fingerprint", text: $profile.rootFingerprintSHA256)
                            .font(.caption.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onSubmit { _ = saveProfileEdits() }
                            .accessibilityLabel(Text("Root CA SHA-256 Fingerprint (optional)"))
                            .accessibilityIdentifier("sshIdentity.detail.fingerprint")
                    }

                    Toggle("Private Sign-In Session", isOn: $profile.prefersEphemeralWebAuth)
                        .onChange(of: profile.prefersEphemeralWebAuth) { _, _ in
                            _ = saveProfileEdits()
                        }
                        .accessibilityIdentifier("sshIdentity.detail.ephemeral")

                    Button {
                        UIPasteboard.general.string = StepCAOIDCClient.redirectURI
                        didCopyRedirectURI = true
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("OIDC Redirect URI")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(StepCAOIDCClient.redirectURI)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.primary)
                            }
                            Spacer()
                            Image(systemName: didCopyRedirectURI ? "checkmark" : "doc.on.doc")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        renewal.openManualPaste(for: profile) { _, newCert in
                            certificateStatus = .valid(newCert)
                        }
                    } label: {
                        Text("Paste Certificate Manually")
                    }
                }
            }
        }
    }

    // MARK: - 4. Destructive Action

    private var destructiveSection: some View {
        Section {
            if certificateStatus != .missing {
                Button("Clear Certificate", role: .destructive) {
                    showClearCertConfirmation = true
                }
                .accessibilityIdentifier("sshIdentity.detail.clearCertificate")
                .confirmationDialog(
                    String(localized: "Clear Stored Certificate?"),
                    isPresented: $showClearCertConfirmation,
                    titleVisibility: .visible
                ) {
                    Button("Clear Certificate", role: .destructive) {
                        try? credentials.clearDeviceCertificate(for: profile.id)
                        certificateStatus = .missing
                        profileStore.notifyCertificateChanged(profileID: profile.id)
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This removes the stored SSH certificate from this device while keeping the profile settings. Hosts using this profile will need a new certificate to connect.")
                }
            }

            Button("Delete Profile", role: .destructive) {
                showRemoveConfirmation = true
            }
            .accessibilityIdentifier("sshIdentity.detail.removeProfile")
            .confirmationDialog(
                String(localized: "Delete Certificate Profile?"),
                isPresented: $showRemoveConfirmation,
                titleVisibility: .visible
            ) {
                Button(String(localized: "Delete “\(profile.displayName)”"), role: .destructive) {
                    didDelete = true
                    renewal.cancel()
                    profileStore.delete(id: profile.id, hostStore: hostStore)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The stored certificate for this profile will be deleted and any Hosts assigned to it will return to your Device Key.")
            }
        }
    }

    private func reloadCertificate() {
        certificateStatus = (try? credentials.deviceCertificateStatus(for: profile.id)) ?? .missing
    }

    private func validationMessage(for candidate: SSHCertificateProfile) -> String? {
        guard candidate.kind == .stepCA else { return nil }
        if (try? StepCAClient.validatedCAURL(candidate.caURL)) == nil {
            return DeviceKeyCertificateRenewalError.invalidCAURL.localizedDescription
        }
        let trimmedFP = candidate.rootFingerprintSHA256.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedFP.isEmpty, StepCACryptoUtil.normalizedSHA256Fingerprint(trimmedFP) == nil {
            return DeviceKeyCertificateRenewalError.invalidRootFingerprint.localizedDescription
        }
        return nil
    }

    @discardableResult
    private func saveProfileEdits() -> Bool {
        guard !didDelete, let existing = profileStore.profile(id: profile.id) else {
            return true
        }
        validationError = validationMessage(for: profile)
        var updated = profile
        if updated.kind == .stepCA {
            if let validURL = try? StepCAClient.validatedCAURL(updated.caURL) {
                updated.caURL = validURL.absoluteString
            } else {
                updated.caURL = existing.caURL
            }
            let trimmedFP = updated.rootFingerprintSHA256.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedFP.isEmpty {
                updated.rootFingerprintSHA256 = ""
                updated.pinnedRootDERBase64 = nil
            } else if let normalizedFP = StepCACryptoUtil.normalizedSHA256Fingerprint(trimmedFP) {
                if normalizedFP != existing.rootFingerprintSHA256 {
                    updated.pinnedRootDERBase64 = nil
                }
                updated.rootFingerprintSHA256 = normalizedFP
            } else {
                updated.rootFingerprintSHA256 = existing.rootFingerprintSHA256
                updated.pinnedRootDERBase64 = existing.pinnedRootDERBase64
            }
        }
        if validationError == nil {
            profile = updated
        }
        if updated != existing {
            profileStore.upsert(updated)
        }
        return validationError == nil
    }
}

/// Live certificate detail card with WCAG AA contrast, VoiceOver support, and AX Dynamic Type layout.
struct SSHIdentityCertificateCard: View {
    let certificate: DeviceKeyCertificate
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            let statusColor = DeviceKeyCertificateStatusStyle.color(for: certificate, at: now)
            let statusIcon = DeviceKeyCertificateStatusStyle.symbolName(for: certificate, at: now)
            let statusTitle = DeviceKeyCertificateStatusStyle.title(for: certificate, at: now)

            VStack(alignment: .leading, spacing: 8) {
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(statusTitle, systemImage: statusIcon)
                                .font(.headline)
                                .foregroundStyle(statusColor)
                            Text(certificate.expirySummary(at: now))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(statusColor)
                        }
                    } else {
                        HStack(spacing: 8) {
                            Image(systemName: statusIcon)
                                .foregroundStyle(statusColor)
                                .accessibilityHidden(true)
                            Text(statusTitle)
                                .font(.headline)
                                .foregroundStyle(statusColor)
                            Spacer()
                            Text(certificate.expirySummary(at: now))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(statusColor)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(statusTitle), \(certificate.expiryAccessibilitySummary(at: now))")

                if !certificate.validPrincipals.isEmpty {
                    LabeledContent("Principals") {
                        Text(certificate.validPrincipals.joined(separator: ", "))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                }

                if !certificate.keyID.isEmpty {
                    LabeledContent("Key ID") {
                        Text(certificate.keyID)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .font(.caption)
                }

                if let expiresAt = certificate.expiresAt {
                    LabeledContent("Expires") {
                        Text(DeviceKeyCertificate.formatTimestamp(expiresAt))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                }
            }
            .padding(.vertical, 4)
        }
    }
}
