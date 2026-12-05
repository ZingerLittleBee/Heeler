import SwiftUI
import UIKit

/// Shared WCAG AA status styling for OpenSSH certificates across Settings, Host Detail, and Connection sheets.
enum DeviceKeyCertificateStatusStyle {
    /// High-contrast green ink (>4.8:1 on white in Light Mode, `.systemGreen` in Dark Mode).
    static let validInk = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? .systemGreen
            : UIColor(red: 0.08, green: 0.48, blue: 0.20, alpha: 1.0)
    })

    /// High-contrast amber ink (>5.2:1 on white in Light Mode, `.systemOrange` in Dark Mode).
    static let warningInk = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? .systemOrange
            : UIColor(red: 0.68, green: 0.34, blue: 0.0, alpha: 1.0)
    })

    static func symbolName(for cert: DeviceKeyCertificate, at date: Date = Date()) -> String {
        switch cert.validity(at: date) {
        case .valid:
            return cert.isExpiringSoon(at: date)
                ? "clock.badge.exclamationmark"
                : "checkmark.seal.fill"
        case .notYetValid:
            return "clock.badge.exclamationmark"
        case .expired:
            return "exclamationmark.triangle.fill"
        }
    }

    static func color(for cert: DeviceKeyCertificate, at date: Date = Date()) -> Color {
        switch cert.validity(at: date) {
        case .valid:
            return cert.isExpiringSoon(at: date) ? warningInk : validInk
        case .notYetValid:
            return warningInk
        case .expired:
            return .errorInk
        }
    }

    static func title(for cert: DeviceKeyCertificate, at date: Date = Date()) -> String {
        switch cert.validity(at: date) {
        case .valid:
            return cert.isExpiringSoon(at: date)
                ? String(localized: "Expiring Soon")
                : String(localized: "Active Certificate")
        case .notYetValid:
            return String(localized: "Not Yet Valid")
        case .expired:
            return String(localized: "Expired Certificate")
        }
    }

    static func isExpired(_ cert: DeviceKeyCertificate, at date: Date = Date()) -> Bool {
        if case .expired = cert.validity(at: date) { return true }
        return false
    }
}

/// Unified declarative SwiftUI coordinator for renewing or pasting certificates from ANY surface
/// (`SSHIdentitySettingsView`, `HostMachineDetailView`, `HostConnectionDetailView`).
/// Replaces any imperative `UIAlertController` prompts.
@MainActor
@Observable
final class SSHCertificateRenewalController {
    struct PendingManualPaste: Identifiable {
        let id = UUID()
        let profile: SSHCertificateProfile
    }

    private let renewer: DeviceKeyCertificateRenewer
    private let credentials: HostCredentialsProvider
    private let profileStore: SSHCertificateProfileStore

    private(set) var isRenewing = false
    private(set) var renewingProfileID: String?
    private(set) var renewingSourceID: String?
    var errorMessage: String?
    var pendingManualPaste: PendingManualPaste?

    private var activeTask: Task<Void, Never>?
    private var activeRenewalID: UUID?
    private var onRenewedCallback: ((SSHCertificateProfile, DeviceKeyCertificate) -> Void)?
    private var onFailureCallback: ((Error) -> Void)?
    private var onCancelCallback: (() -> Void)?

    init(
        profileStore: SSHCertificateProfileStore? = nil,
        credentials: HostCredentialsProvider = HostCredentialsProvider(),
        renewer: DeviceKeyCertificateRenewer? = nil
    ) {
        let store = profileStore ?? .shared
        self.profileStore = store
        self.credentials = credentials
        self.renewer = renewer ?? DeviceKeyCertificateRenewer(profileStore: store, webAuthProvider: ASWebAuthSessionProvider())
    }

    private func clearCallbacks() {
        onRenewedCallback = nil
        onFailureCallback = nil
        onCancelCallback = nil
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        activeRenewalID = nil
        isRenewing = false
        renewingProfileID = nil
        renewingSourceID = nil
        clearCallbacks()
    }

    /// Starts renewal (or opens the manual paste sheet for `.manual` profiles).
    func startRenewal(
        for profile: SSHCertificateProfile,
        sourceID: String? = nil,
        onRenewed: ((SSHCertificateProfile, DeviceKeyCertificate) -> Void)? = nil,
        onFailure: ((Error) -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        guard !isRenewing else { return }
        errorMessage = nil
        onRenewedCallback = onRenewed
        onFailureCallback = onFailure
        onCancelCallback = onCancel

        if profile.kind == .manual {
            pendingManualPaste = PendingManualPaste(profile: profile)
            return
        }

        let renewalID = UUID()
        activeRenewalID = renewalID
        isRenewing = true
        renewingProfileID = profile.id
        renewingSourceID = sourceID ?? profile.id
        activeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.activeRenewalID == renewalID {
                    self.isRenewing = false
                    self.renewingProfileID = nil
                    self.renewingSourceID = nil
                    self.activeTask = nil
                    self.activeRenewalID = nil
                }
            }
            do {
                let prepared = try await self.renewer.prepareRenewal(for: profile)
                guard !Task.isCancelled, self.activeRenewalID == renewalID else { return }
                switch prepared {
                case .manual:
                    self.pendingManualPaste = PendingManualPaste(profile: profile)
                case .oidc(let provisioner, let updatedProfile):
                    let cert = try await self.renewer.completeOIDCRenewal(
                        profile: updatedProfile,
                        provisioner: provisioner,
                        credentials: self.credentials)
                    guard !Task.isCancelled, self.activeRenewalID == renewalID else { return }
                    let cb = self.onRenewedCallback
                    self.clearCallbacks()
                    cb?(updatedProfile, cert)
                }
            } catch DeviceKeyCertificateRenewalError.cancelled {
                guard self.activeRenewalID == renewalID else { return }
                let cb = self.onCancelCallback
                self.clearCallbacks()
                cb?()
            } catch is CancellationError {
                // View dismissed — ignore silently.
            } catch {
                guard self.activeRenewalID == renewalID else { return }
                self.errorMessage = error.localizedDescription
                let cb = self.onFailureCallback
                self.clearCallbacks()
                cb?(error)
            }
        }
    }

    func openManualPaste(
        for profile: SSHCertificateProfile,
        onRenewed: ((SSHCertificateProfile, DeviceKeyCertificate) -> Void)? = nil
    ) {
        guard !isRenewing else { return }
        errorMessage = nil
        clearCallbacks()
        onRenewedCallback = onRenewed
        pendingManualPaste = PendingManualPaste(profile: profile)
    }

    func finishManualPaste(
        pending: PendingManualPaste,
        openSSHLine: String
    ) throws {
        let cert = try credentials.saveDeviceCertificate(openSSHLine: openSSHLine, for: pending.profile.id)
        profileStore.notifyCertificateChanged(profileID: pending.profile.id)
        pendingManualPaste = nil
        let cb = onRenewedCallback
        clearCallbacks()
        cb?(pending.profile, cert)
    }
}

/// Attaches the shared manual certificate paste sheet to any view using `SSHCertificateRenewalController`.
private struct SSHCertificateRenewalSheetsModifier: ViewModifier {
    @Bindable var controller: SSHCertificateRenewalController

    func body(content: Content) -> some View {
        content
            .sheet(item: $controller.pendingManualPaste) { pending in
                ManualCertificatePasteSheet(profile: pending.profile) { openSSHLine in
                    try controller.finishManualPaste(pending: pending, openSSHLine: openSSHLine)
                }
            }
            .onDisappear {
                controller.cancel()
            }
    }
}

extension View {
    func sshCertificateRenewalSheets(controller: SSHCertificateRenewalController) -> some View {
        modifier(SSHCertificateRenewalSheetsModifier(controller: controller))
    }
}

/// Shared renew/get/paste action text so Settings, Host detail, Preflight, and Console sheets stay consistent.
enum SSHCertificateActionCopy {
    static func buttonTitle(
        profile: SSHCertificateProfile,
        hasCertificate: Bool,
        isBusy: Bool
    ) -> String {
        if isBusy {
            return hasCertificate
                ? String(localized: "Renewing Certificate…")
                : String(localized: "Requesting Certificate…")
        }
        if profile.kind == .manual {
            return hasCertificate
                ? String(localized: "Paste Renewed Certificate")
                : String(localized: "Paste Certificate")
        }
        return hasCertificate
            ? String(localized: "Renew Certificate")
            : String(localized: "Get Certificate")
    }
}

/// Compact circular `↻` renew button matching `HostRetryButton` on Host rows.
struct SSHCertificateRenewDiscButton: View {
    let isBusy: Bool
    let accessibilityLabelText: String
    let action: () -> Void

    @ScaledMetric(relativeTo: .footnote) private var discSize: CGFloat = 28

    var body: some View {
        Button { if !isBusy { action() } } label: {
            Image(systemName: "arrow.clockwise")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Self.glyph)
                .opacity(isBusy ? 0 : 1)
                .overlay {
                    if isBusy { ProgressView().controlSize(.small) }
                }
                .frame(width: discSize, height: discSize)
                .background(Self.disc, in: Circle())
                .frame(width: max(44, discSize), height: max(44, discSize))
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityHidden(isBusy)
    }

    private static let glyph = Color(uiColor: UIColor {
        $0.userInterfaceStyle == .dark ? .secondaryLabel : UIColor.label.withAlphaComponent(0.6)
    })
    private static let disc = Color(uiColor: UIColor {
        $0.userInterfaceStyle == .dark ? .tertiarySystemFill : .quaternarySystemFill
    })
}

/// First-class paste sheet for `.manual` profiles (Vault, Teleport, `ssh-keygen -s`)
/// and manual certificate override on `step-ca` profiles.
struct ManualCertificatePasteSheet: View {
    let profile: SSHCertificateProfile
    let onSave: (String) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var certificateText = ""
    @State private var errorMessage: String?

    private var canSave: Bool {
        !certificateText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        if let clip = UIPasteboard.general.string {
                            certificateText = clip
                            save(clip)
                        } else {
                            errorMessage = String(localized: "Clipboard is empty.")
                        }
                    } label: {
                        Text("Paste from Clipboard")
                    }
                    .accessibilityIdentifier("sshIdentity.manual.pasteClipboard")
                } footer: {
                    Text(verbatim: String(localized: "Paste an OpenSSH user certificate line (ssh-ed25519-cert-v01@openssh.com …) signed for this Device Key."))
                }

                Section("Or Enter Manually") {
                    TextEditor(text: $certificateText)
                        .font(.caption.monospaced())
                        .frame(minHeight: 100)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel(String(localized: "OpenSSH certificate line"))
                        .accessibilityIdentifier("sshIdentity.manual.editor")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.errorInk)
                    }
                }
            }
            .navigationTitle(profile.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(certificateText) }
                        .disabled(!canSave)
                        .accessibilityIdentifier("sshIdentity.manual.save")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save(_ raw: String) {
        errorMessage = nil
        do {
            try onSave(raw)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
