import SwiftUI
import UIKit
import HeelerCore
import HeelerDomain

/// Dedicated sheet for adding a `step-ca` or `Manual` Certificate Profile.
/// Uses an Apple Mail-style optimistic flow: `step-ca` starts with just CA URL + optional Name,
/// signs in immediately, and auto-expands Advanced settings only if TLS/provisioner/OIDC fails.
/// `Manual` validates and saves the pasted OpenSSH certificate atomically in one step.
struct AddSSHCertificateProfileSheet: View {
    let onCreated: (SSHCertificateProfile) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var kind: SSHCertificateProfile.Kind = .stepCA
    @State private var name = ""
    @State private var caURL = ""
    @State private var rootFingerprint = ""
    @State private var provisioner = ""
    @State private var principal = ""
    @State private var manualCertText = ""
    @State private var manualError: String?
    @State private var showAdvanced = false
    @State private var prefersEphemeralWebAuth = false
    @State private var didCopyRedirectURI = false
    @State private var renewal = SSHCertificateRenewalController()
    private let credentials = HostCredentialsProvider()

    private var validatedStepCAURL: URL? {
        try? StepCAClient.validatedCAURL(caURL)
    }

    private var isFingerprintValid: Bool {
        let trimmed = rootFingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || StepCACryptoUtil.normalizedSHA256Fingerprint(trimmed) != nil
    }

    private var canSubmit: Bool {
        switch kind {
        case .stepCA:
            return !renewal.isRenewing && validatedStepCAURL != nil && isFingerprintValid
        case .manual:
            return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !manualCertText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .unknown:
            return false
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Type", selection: $kind) {
                        Text("step-ca").tag(SSHCertificateProfile.Kind.stepCA)
                        Text("Manual").tag(SSHCertificateProfile.Kind.manual)
                    }
                    .pickerStyle(.segmented)
                    .disabled(renewal.isRenewing)
                    .accessibilityIdentifier("sshIdentity.add.kind")
                }

                if kind == .stepCA {
                    stepCASections
                } else {
                    manualSections
                }
            }
            .navigationTitle("Add Certificate")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(renewal.isRenewing)
            .sshCertificateRenewalSheets(controller: renewal)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        renewal.cancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if kind == .stepCA {
                        if renewal.isRenewing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Button("Sign In") { signInStepCA() }
                                .disabled(!canSubmit)
                                .accessibilityIdentifier("sshIdentity.add.confirm")
                        }
                    } else {
                        Button("Add") { createManualProfile() }
                            .disabled(!canSubmit)
                            .accessibilityIdentifier("sshIdentity.add.confirm")
                    }
                }
            }
        }
        .readableColumn()
    }

    @ViewBuilder
    private var stepCASections: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("CA URL")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("ca.example.com", text: $caURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.continue)
                    .onSubmit {
                        if canSubmit { signInStepCA() }
                    }
                    .accessibilityLabel(Text("CA URL"))
                    .accessibilityIdentifier("sshIdentity.add.caURL")
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Name (optional)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Defaults to hostname", text: $name)
                    .submitLabel(.continue)
                    .onSubmit {
                        if canSubmit { signInStepCA() }
                    }
                    .accessibilityLabel(Text("Name (optional)"))
                    .accessibilityIdentifier("sshIdentity.add.name")
            }
        } footer: {
            if let error = renewal.errorMessage {
                Text(error)
                    .foregroundStyle(.errorInk)
            } else if !caURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && validatedStepCAURL == nil {
                Text("Enter a valid CA hostname or HTTPS URL (for example, ca.example.com). Plain HTTP is not allowed.")
                    .foregroundStyle(.errorInk)
            } else if !isFingerprintValid {
                Text("Root CA fingerprint must be 64 hexadecimal characters (colons and spaces are ignored).")
                    .foregroundStyle(.errorInk)
            } else {
                Text("Heeler discovers your CA's OIDC provisioner automatically and requests a short-lived SSH certificate.")
            }
        }

        Section {
            DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Root CA SHA-256 Fingerprint (optional)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("64-character hex fingerprint", text: $rootFingerprint)
                        .font(.caption.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel(Text("Root CA SHA-256 Fingerprint (optional)"))
                        .accessibilityIdentifier("sshIdentity.add.fingerprint")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Provisioner (optional)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Automatic", text: $provisioner)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel(Text("Provisioner (optional)"))
                        .accessibilityIdentifier("sshIdentity.add.provisioner")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("SSH Principal(s) (optional)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("e.g. alice, dev", text: $principal)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel(Text("SSH Principal(s) (optional)"))
                        .accessibilityIdentifier("sshIdentity.add.principal")
                }

                Toggle("Private Sign-In Session", isOn: $prefersEphemeralWebAuth)
                    .accessibilityIdentifier("sshIdentity.add.ephemeral")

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
                .accessibilityIdentifier("sshIdentity.add.copyRedirectURI")
            }
        } footer: {
            if showAdvanced {
                Text("For private-CA step-ca servers not trusted by iOS, paste the fingerprint from `step certificate fingerprint root_ca.crt`. Register `heeler://oidc-callback` if using OIDC.")
            }
        }
    }

    @ViewBuilder
    private var manualSections: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Profile Name")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("e.g. Work Vault CA", text: $name)
                    .accessibilityLabel(Text("Profile Name"))
                    .accessibilityIdentifier("sshIdentity.add.manualName")
            }
        }

        Section {
            Button("Paste from Clipboard") {
                manualError = nil
                if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !clip.isEmpty
                {
                    manualCertText = clip
                } else {
                    manualError = String(localized: "Clipboard is empty.")
                }
            }
            .accessibilityIdentifier("sshIdentity.add.manualPasteClipboard")

            TextEditor(text: $manualCertText)
                .font(.caption.monospaced())
                .frame(minHeight: 100)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel(String(localized: "OpenSSH certificate line"))
                .accessibilityIdentifier("sshIdentity.add.manualEditor")
        } header: {
            Text("OpenSSH Certificate")
        } footer: {
            if let manualError {
                Text(manualError)
                    .foregroundStyle(.errorInk)
            } else {
                Text(verbatim: String(localized: "Paste an OpenSSH user certificate line (ssh-ed25519-cert-v01@openssh.com …) signed for this Device Key."))
            }
        }
    }

    private func signInStepCA() {
        guard let url = validatedStepCAURL else { return }
        let normalizedFP = StepCACryptoUtil.normalizedSHA256Fingerprint(rootFingerprint) ?? ""
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = SSHCertificateProfile(
            name: trimmedName,
            kind: .stepCA,
            caURL: url.absoluteString,
            provisioner: provisioner.trimmingCharacters(in: .whitespacesAndNewlines),
            principal: principal.trimmingCharacters(in: .whitespacesAndNewlines),
            rootFingerprintSHA256: normalizedFP,
            prefersEphemeralWebAuth: prefersEphemeralWebAuth)

        renewal.startRenewal(
            for: draft,
            onRenewed: { updatedProfile, _ in
                onCreated(updatedProfile)
                dismiss()
            },
            onFailure: { _ in
                withAnimation {
                    showAdvanced = true
                }
            },
            onCancel: {
                withAnimation {
                    showAdvanced = true
                }
            })
    }

    private func createManualProfile() {
        manualError = nil
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        let profile = SSHCertificateProfile(name: trimmedName, kind: .manual, caURL: "")
        do {
            _ = try credentials.saveDeviceCertificate(openSSHLine: manualCertText, for: profile.id)
            onCreated(profile)
            dismiss()
        } catch {
            manualError = error.localizedDescription
        }
    }
}
