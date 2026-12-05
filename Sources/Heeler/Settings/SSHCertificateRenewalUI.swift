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

extension ActionableSSHCertificateIssue {
    var headline: String {
        let name = profile.displayName
        switch reason {
        case .expired:
            return String(localized: "\(name) certificate expired")
        case .missing:
            return String(localized: "\(name) certificate needed")
        case .corrupt:
            return String(localized: "\(name) certificate is invalid")
        }
    }

    func reconnectExplanation(hostName: String? = nil) -> String {
        let name = profile.displayName
        let isManual = profile.kind == .manual
        if let hostName, !hostName.isEmpty {
            switch reason {
            case .expired:
                return isManual
                    ? String(localized: "Paste a renewed certificate for “\(name)” to reconnect to \(hostName).")
                    : String(localized: "Renew “\(name)” to reconnect to \(hostName).")
            case .missing:
                return isManual
                    ? String(localized: "Paste a certificate for “\(name)” to reconnect to \(hostName).")
                    : String(localized: "Get a certificate for “\(name)” to reconnect to \(hostName).")
            case .corrupt:
                return isManual
                    ? String(localized: "Paste a valid certificate for “\(name)” to reconnect to \(hostName).")
                    : String(localized: "Renew or replace “\(name)” to reconnect to \(hostName).")
            }
        }
        switch reason {
        case .expired:
            return isManual
                ? String(localized: "Paste a renewed certificate for “\(name)” to reconnect.")
                : String(localized: "Renew “\(name)” to reconnect.")
        case .missing:
            return isManual
                ? String(localized: "Paste a certificate for “\(name)” to reconnect.")
                : String(localized: "Get a certificate for “\(name)” to reconnect.")
        case .corrupt:
            return isManual
                ? String(localized: "Paste a valid certificate for “\(name)” to reconnect.")
                : String(localized: "Renew or replace “\(name)” to reconnect.")
        }
    }

    func buttonTitle(isBusy: Bool) -> String {
        SSHCertificateActionCopy.buttonTitle(
            profile: profile,
            hasCertificate: hasCertificate,
            isBusy: isBusy)
    }
}

/// Shared full-screen unavailable view for certificate-blocked surfaces (Chat, Offline Hosts, Missing Agent).
struct SSHCertificateUnavailableView<SecondaryActions: View>: View {
    enum PrimaryButtonStyle {
        case capsule
        case borderedProminent
    }

    let issue: ActionableSSHCertificateIssue
    let controller: SSHCertificateRenewalController
    var hostName: String? = nil
    var style: PrimaryButtonStyle = .capsule
    var sourceID: String? = nil
    var accessibilityID: String = "sshCertificate.renew"
    var onRenewed: ((SSHCertificateProfile, DeviceKeyCertificate) -> Void)? = nil
    @ViewBuilder let secondaryActions: () -> SecondaryActions

    @Environment(\.themeColors) private var themeColors

    init(
        issue: ActionableSSHCertificateIssue,
        controller: SSHCertificateRenewalController,
        hostName: String? = nil,
        style: PrimaryButtonStyle = .capsule,
        sourceID: String? = nil,
        accessibilityID: String = "sshCertificate.renew",
        onRenewed: ((SSHCertificateProfile, DeviceKeyCertificate) -> Void)? = nil,
        @ViewBuilder secondaryActions: @escaping () -> SecondaryActions = { EmptyView() }
    ) {
        self.issue = issue
        self.controller = controller
        self.hostName = hostName
        self.style = style
        self.sourceID = sourceID
        self.accessibilityID = accessibilityID
        self.onRenewed = onRenewed
        self.secondaryActions = secondaryActions
    }

    private var isBusy: Bool {
        controller.isRenewing && (sourceID == nil || controller.renewingSourceID == sourceID)
    }

    var body: some View {
        ContentUnavailableView {
            Label(issue.headline, systemImage: "key.fill")
        } description: {
            VStack(spacing: 6) {
                Text(issue.reconnectExplanation(hostName: hostName))
                if let error = controller.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.errorInk)
                }
            }
        } actions: {
            primaryRenewButton
            secondaryActions()
        }
    }

    @ViewBuilder
    private var primaryRenewButton: some View {
        let label = HStack(spacing: 8) {
            if isBusy {
                ProgressView()
                    .controlSize(.small)
                    .tint(style == .capsule ? themeColors.background : .white)
            }
            Text(issue.buttonTitle(isBusy: isBusy))
        }
        let button = Button {
            controller.startRenewal(for: issue.profile, sourceID: sourceID, onRenewed: onRenewed)
        } label: {
            label
        }
        .allowsHitTesting(!controller.isRenewing)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(isBusy ? .updatesFrequently : [])
        .accessibilityIdentifier(accessibilityID)

        switch style {
        case .capsule:
            button
                .buttonStyle(UnavailableCapsuleStyle(prominence: .primary))
                .fixedSize(horizontal: true, vertical: false)
        case .borderedProminent:
            button
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .frame(minHeight: 44)
        }
    }
}

/// Shared terminal-themed status dialog replacing "Reattach" / "Try Again" when blocked by a certificate issue.
struct SSHCertificateTerminalStatusDialog<SecondaryActions: View>: View {
    let issue: ActionableSSHCertificateIssue
    let controller: SSHCertificateRenewalController
    var hostName: String? = nil
    var palette: TerminalThemePalette = .system
    var dimsBackground: Bool = true
    var sourceID: String? = nil
    var accessibilityID: String = "terminal.renewCertificate"
    var onRenewed: ((SSHCertificateProfile, DeviceKeyCertificate) -> Void)? = nil
    @ViewBuilder let secondaryActions: () -> SecondaryActions

    init(
        issue: ActionableSSHCertificateIssue,
        controller: SSHCertificateRenewalController,
        hostName: String? = nil,
        palette: TerminalThemePalette = .system,
        dimsBackground: Bool = true,
        sourceID: String? = nil,
        accessibilityID: String = "terminal.renewCertificate",
        onRenewed: ((SSHCertificateProfile, DeviceKeyCertificate) -> Void)? = nil,
        @ViewBuilder secondaryActions: @escaping () -> SecondaryActions = { EmptyView() }
    ) {
        self.issue = issue
        self.controller = controller
        self.hostName = hostName
        self.palette = palette
        self.dimsBackground = dimsBackground
        self.sourceID = sourceID
        self.accessibilityID = accessibilityID
        self.onRenewed = onRenewed
        self.secondaryActions = secondaryActions
    }

    private var isBusy: Bool {
        controller.isRenewing && (sourceID == nil || controller.renewingSourceID == sourceID)
    }

    var body: some View {
        TerminalStatusDialog(
            systemImage: "key.fill",
            title: issue.headline,
            message: controller.errorMessage ?? issue.reconnectExplanation(hostName: hostName),
            palette: palette,
            dimsBackground: dimsBackground
        ) {
            Button {
                controller.startRenewal(for: issue.profile, sourceID: sourceID, onRenewed: onRenewed)
            } label: {
                HStack(spacing: 8) {
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .tint(palette.background)
                    }
                    Text(issue.buttonTitle(isBusy: isBusy))
                }
            }
            .buttonStyle(.terminalStatusPrimary)
            .allowsHitTesting(!controller.isRenewing)
            .accessibilityAddTraits(isBusy ? .updatesFrequently : [])
            .accessibilityIdentifier(accessibilityID)

            secondaryActions()
        }
    }
}

/// Defers a terminal/surface retry after certificate renewal until the Host's SSH session finishes
/// reconnecting asynchronously (with a 2-second safety valve if the Host was not connecting).
private struct RetryAfterCertificateReconnectModifier: ViewModifier {
    @Binding var pending: Bool
    let isHostConnected: Bool
    let isHostConnecting: Bool
    let onRetry: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: isHostConnected) { _, connected in
                guard pending, connected else { return }
                pending = false
                onRetry()
            }
            .task(id: pending) {
                guard pending else { return }
                if isHostConnected {
                    pending = false
                    onRetry()
                    return
                }
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, pending, !isHostConnecting else { return }
                pending = false
                onRetry()
            }
    }
}

extension View {
    func retryAfterCertificateReconnect(
        pending: Binding<Bool>,
        isHostConnected: Bool,
        isHostConnecting: Bool,
        onRetry: @escaping () -> Void
    ) -> some View {
        modifier(RetryAfterCertificateReconnectModifier(
            pending: pending,
            isHostConnected: isHostConnected,
            isHostConnecting: isHostConnecting,
            onRetry: onRetry))
    }
}

/// Compact circular key renew button on Host rows and Host Issues rows, visually distinct from `↻` Retry.
struct SSHCertificateRenewDiscButton: View {
    let isBusy: Bool
    let accessibilityLabelText: String
    let action: () -> Void

    @ScaledMetric(relativeTo: .footnote) private var discSize: CGFloat = 28

    var body: some View {
        Button { if !isBusy { action() } } label: {
            Image(systemName: "key.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .opacity(isBusy ? 0 : 1)
                .overlay {
                    if isBusy { ProgressView().controlSize(.small) }
                }
                .frame(width: discSize, height: discSize)
                .background(Color.accentColor.opacity(0.14), in: Circle())
                .frame(width: max(44, discSize), height: max(44, discSize))
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityHidden(isBusy)
    }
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
