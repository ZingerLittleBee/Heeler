import SwiftUI

/// The Authentication section of a Host form: the method, then the public key
/// to register on the Host or the password field. Device Key and RSA Key show
/// a copyable line generated on this device, whose private half never leaves
/// it.
struct HostAuthenticationSection: View {
    @Binding var authMethod: Host.AuthMethod
    @Binding var password: String
    let passwordPrompt: String
    var isPasswordFocused: FocusState<Bool>.Binding? = nil
    var passwordSubmitLabel: SubmitLabel? = nil
    var onPasswordSubmit: (() -> Void)? = nil
    var credentials = HostCredentialsProvider()

    @State private var authorizedKeysLine: String?
    @State private var deviceCertificate: DeviceKeyCertificate?
    @State private var certificateError: String?
    @State private var rsaPublicKeyLine: String?
    @State private var didCopyKeyLine = false
    @State private var deviceKeyIsCorrupt = false
    @State private var rsaKeyIsCorrupt = false
    @State private var isConfirmingDeviceKeyReplacement = false
    @State private var isConfirmingRSAKeyReplacement = false
    @State private var deviceKeyReplacementError: String?
    @State private var rsaKeyReplacementError: String?

    var body: some View {
        Section {
            methodPicker
            switch authMethod {
            case .deviceKey:
                deviceKeyRows
            case .rsaKey:
                rsaKeyRows
            case .password:
                passwordField
            }
        } header: {
            Text("Authentication")
        } footer: {
            switch authMethod {
            case .deviceKey:
                Text(
                    String(localized: "Add this line to ~/.ssh/authorized_keys on the Host, or sign it with an SSH CA and paste the user certificate above. For an administrator account on Windows, add it to C:\\ProgramData\\ssh\\administrators_authorized_keys instead, which only Administrators and SYSTEM may access. The private key never leaves this device."))
            case .rsaKey:
                Text(
                    String(localized: "Register this public key wherever the Host accepts SSH identities. The private key never leaves this device."))
            case .password:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var passwordField: some View {
        let field = SecureField(passwordPrompt, text: $password)
            .submitLabel(passwordSubmitLabel ?? .return)
            .onSubmit { onPasswordSubmit?() }
        if let isPasswordFocused {
            field.focused(isPasswordFocused)
        } else {
            field
        }
    }

    private var methodPicker: some View {
        Picker("Method", selection: $authMethod) {
            Text("Device Key").tag(Host.AuthMethod.deviceKey)
            Text("RSA Key").tag(Host.AuthMethod.rsaKey)
            Text("Password").tag(Host.AuthMethod.password)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .onChange(of: authMethod) {
            didCopyKeyLine = false
            if authMethod == .rsaKey, rsaPublicKeyLine == nil, !rsaKeyIsCorrupt {
                loadRSAKey()
            }
        }
        .task {
            loadDeviceKey()
            if authMethod == .rsaKey { loadRSAKey() }
        }
        .modifier(
            KeyReplacementDialogs(
                isConfirmingDeviceKey: $isConfirmingDeviceKeyReplacement,
                isConfirmingRSAKey: $isConfirmingRSAKeyReplacement,
                deviceKeyError: $deviceKeyReplacementError,
                rsaKeyError: $rsaKeyReplacementError,
                replaceDeviceKey: replaceDeviceKey,
                replaceRSAKey: replaceRSAKey))
    }

    @ViewBuilder
    private var deviceKeyRows: some View {
        if let authorizedKeysLine {
            Text(authorizedKeysLine)
                .font(.caption.monospaced())
                .lineLimit(3)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Button {
                UIPasteboard.general.string = authorizedKeysLine
                didCopyKeyLine = true
            } label: {
                Label {
                    Text(didCopyKeyLine ? "Copied" : "Copy authorized_keys Line")
                } icon: {
                    // The tall two-page glyph otherwise outgrows the text.
                    Image(systemName: didCopyKeyLine ? "checkmark" : "doc.on.doc")
                        .font(.footnote)
                }
            }
            deviceCertificateRows
        } else {
            Label(
                deviceKeyIsCorrupt ? "Device key is corrupted" : "Device key unavailable",
                systemImage: "exclamationmark.triangle")
                .foregroundStyle(.errorInk)
            if deviceKeyIsCorrupt {
                Button("Replace Device Key", role: .destructive) {
                    isConfirmingDeviceKeyReplacement = true
                }
            } else {
                Button("Try Again") { loadDeviceKey() }
            }
        }
    }

    @ViewBuilder
    private var rsaKeyRows: some View {
        if let rsaPublicKeyLine {
            Text(rsaPublicKeyLine)
                .font(.caption.monospaced())
                .lineLimit(3)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Button {
                UIPasteboard.general.string = rsaPublicKeyLine
                didCopyKeyLine = true
            } label: {
                Label {
                    Text(didCopyKeyLine ? "Copied" : "Copy RSA Public Key")
                } icon: {
                    // The tall two-page glyph otherwise outgrows the text.
                    Image(systemName: didCopyKeyLine ? "checkmark" : "doc.on.doc")
                        .font(.footnote)
                }
            }
        } else {
            Label(
                rsaKeyIsCorrupt ? "RSA Key is corrupted" : "RSA Key unavailable",
                systemImage: "exclamationmark.triangle")
                .foregroundStyle(.errorInk)
            if !rsaKeyIsCorrupt {
                Button("Try Again") { loadRSAKey() }
            } else {
                Button("Replace RSA Key", role: .destructive) {
                    isConfirmingRSAKeyReplacement = true
                }
            }
        }
    }

    @ViewBuilder
    private var deviceCertificateRows: some View {
        if let cert = deviceCertificate {
            DeviceKeyCertificateDetailCard(certificate: cert)
            Button {
                pasteDeviceCertificate()
            } label: {
                Label {
                    Text(
                        cert.isValid() && !cert.isExpiringSoon()
                            ? String(localized: "Replace OpenSSH Certificate")
                            : String(localized: "Paste Renewed Certificate"))
                } icon: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.footnote)
                }
            }
            Button("Remove OpenSSH Certificate", role: .destructive) {
                clearDeviceCertificate()
            }
        } else {
            Button {
                pasteDeviceCertificate()
            } label: {
                Label {
                    Text("Paste OpenSSH Certificate")
                } icon: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.footnote)
                }
            }
        }
        if let certificateError {
            Text(certificateError)
                .font(.caption)
                .foregroundStyle(.errorInk)
        }
    }

    private func loadDeviceKey() {
        do {
            let key = try credentials.deviceKey()
            authorizedKeysLine = key.authorizedKeysLine(comment: "heeler")
            deviceCertificate = try? credentials.deviceCertificate()
            deviceKeyIsCorrupt = false
        } catch DeviceKeyStoreError.storedKeyCorrupt {
            authorizedKeysLine = nil
            deviceCertificate = nil
            deviceKeyIsCorrupt = true
        } catch {
            authorizedKeysLine = nil
            deviceCertificate = nil
            deviceKeyIsCorrupt = false
        }
    }

    private func pasteDeviceCertificate() {
        certificateError = nil
        guard
            let pasted = UIPasteboard.general.string?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !pasted.isEmpty
        else {
            certificateError = String(localized: "Clipboard is empty.")
            return
        }
        do {
            let key = try credentials.deviceKey()
            let parsed = try DeviceKeyCertificate(openSSHLine: pasted, matching: key)
            if case .expired(let expiredAt) = parsed.validity() {
                certificateError = String(
                    localized: "This certificate expired on \(DeviceKeyCertificate.formatTimestamp(expiredAt)). Paste a renewed certificate.")
                return
            }
            deviceCertificate = try credentials.saveDeviceCertificate(openSSHLine: pasted)
        } catch DeviceKeyCertificateError.publicKeyMismatch {
            certificateError = String(localized: "Certificate does not match this device's Ed25519 key.")
        } catch DeviceKeyCertificateError.notUserCertificate {
            certificateError = String(localized: "Expected an OpenSSH user certificate, not a host certificate.")
        } catch {
            certificateError = String(localized: "Clipboard does not contain a valid ssh-ed25519-cert-v01@openssh.com certificate.")
        }
    }

    private func clearDeviceCertificate() {
        certificateError = nil
        do {
            try credentials.clearDeviceCertificate()
            deviceCertificate = nil
        } catch {
            certificateError = String(localized: "Could not remove certificate from Keychain.")
        }
    }

    private func loadRSAKey() {
        do {
            let key = try credentials.rsaKey()
            rsaPublicKeyLine = key.authorizedKeysLine(comment: "heeler rsa")
            rsaKeyIsCorrupt = false
        } catch RSAKeyStoreError.storedKeyCorrupt {
            rsaPublicKeyLine = nil
            rsaKeyIsCorrupt = true
        } catch {
            rsaPublicKeyLine = nil
            rsaKeyIsCorrupt = false
        }
    }

    private func replaceDeviceKey() {
        do {
            let key = try credentials.replaceDeviceKey()
            authorizedKeysLine = key.authorizedKeysLine(comment: "heeler")
            deviceCertificate = nil
            certificateError = nil
            deviceKeyIsCorrupt = false
            didCopyKeyLine = false
        } catch {
            deviceKeyReplacementError = String(localized: "The replacement could not be saved to the Keychain.")
        }
    }

    private func replaceRSAKey() {
        do {
            let key = try credentials.replaceRSAKey()
            rsaPublicKeyLine = key.authorizedKeysLine(comment: "heeler rsa")
            rsaKeyIsCorrupt = false
            didCopyKeyLine = false
        } catch {
            rsaKeyReplacementError = String(localized: "The replacement could not be saved to the Keychain.")
        }
    }
}

/// Full certificate status block in Authentication settings, updating live so
/// short-lived CA certificate expiry stays prominent.
private struct DeviceKeyCertificateDetailCard: View {
    let certificate: DeviceKeyCertificate

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let date = context.date
            let validity = certificate.validity(at: date)
            let expiringSoon = certificate.isExpiringSoon(at: date)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: icon(for: validity, expiringSoon: expiringSoon))
                            .font(.footnote)
                        Text(title(for: validity, expiringSoon: expiringSoon))
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(tint(for: validity, expiringSoon: expiringSoon))
                    Spacer(minLength: 8)
                    Text(certificate.expirySummary(at: date))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tint(for: validity, expiringSoon: expiringSoon))
                }
                switch validity {
                case .valid:
                    if let expiresAt = certificate.expiresAt {
                        Text(String(localized: "Valid until \(DeviceKeyCertificate.formatTimestamp(expiresAt))"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                case .notYetValid(let validAfter):
                    Text(String(localized: "Valid from \(DeviceKeyCertificate.formatTimestamp(validAfter))"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .expired(let expiredAt):
                    Text(
                        String(localized: "Expired \(DeviceKeyCertificate.formatTimestamp(expiredAt)). Device Key connections will fail until you paste a renewed certificate or remove this one."))
                        .font(.caption)
                        .foregroundStyle(.errorInk)
                }
                if !certificate.keyID.isEmpty {
                    Text(String(localized: "ID: \(certificate.keyID)"))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                if !certificate.validPrincipals.isEmpty {
                    Text(String(localized: "Principals: \(certificate.validPrincipals.joined(separator: ", "))"))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func title(for validity: DeviceKeyCertificate.Validity, expiringSoon: Bool) -> String {
        switch validity {
        case .valid:
            expiringSoon
                ? String(localized: "Certificate Expiring Soon")
                : String(localized: "OpenSSH Certificate")
        case .notYetValid:
            String(localized: "Certificate Not Valid Yet")
        case .expired:
            String(localized: "Certificate Expired")
        }
    }

    private func icon(for validity: DeviceKeyCertificate.Validity, expiringSoon: Bool) -> String {
        switch validity {
        case .valid:
            expiringSoon ? "clock.badge.exclamationmark" : "checkmark.seal.fill"
        case .notYetValid:
            "clock"
        case .expired:
            "exclamationmark.triangle.fill"
        }
    }

    private func tint(for validity: DeviceKeyCertificate.Validity, expiringSoon: Bool) -> Color {
        switch validity {
        case .valid:
            expiringSoon ? .orange : .green
        case .notYetValid:
            .orange
        case .expired:
            .errorInk
        }
    }
}

/// Compact certificate expiry row for Host detail's Account section.
struct DeviceKeyCertificateAccountRow: View {
    let certificate: DeviceKeyCertificate

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let date = context.date
            let validity = certificate.validity(at: date)
            let expiringSoon = certificate.isExpiringSoon(at: date)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Certificate")
                    Spacer(minLength: 8)
                    HStack(spacing: 4) {
                        Image(systemName: icon(for: validity, expiringSoon: expiringSoon))
                            .font(.footnote)
                        Text(certificate.expirySummary(at: date))
                            .font(.subheadline.weight(validity == .valid && !expiringSoon ? .regular : .medium))
                    }
                    .foregroundStyle(tint(for: validity, expiringSoon: expiringSoon))
                }
                if let detail = detailLine(for: validity) {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(isExpired(validity) ? AnyShapeStyle(.errorInk) : AnyShapeStyle(.secondary))
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func isExpired(_ validity: DeviceKeyCertificate.Validity) -> Bool {
        if case .expired = validity { return true }
        return false
    }

    private func detailLine(for validity: DeviceKeyCertificate.Validity) -> String? {
        switch validity {
        case .valid:
            guard let expiresAt = certificate.expiresAt else { return nil }
            return String(localized: "Valid until \(DeviceKeyCertificate.formatTimestamp(expiresAt))")
        case .notYetValid(let validAfter):
            return String(localized: "Valid from \(DeviceKeyCertificate.formatTimestamp(validAfter))")
        case .expired(let expiredAt):
            return String(localized: "Expired \(DeviceKeyCertificate.formatTimestamp(expiredAt)). Edit Host to renew or remove.")
        }
    }

    private func icon(for validity: DeviceKeyCertificate.Validity, expiringSoon: Bool) -> String {
        switch validity {
        case .valid:
            expiringSoon ? "clock.badge.exclamationmark" : "checkmark.seal"
        case .notYetValid:
            "clock"
        case .expired:
            "exclamationmark.triangle.fill"
        }
    }

    private func tint(for validity: DeviceKeyCertificate.Validity, expiringSoon: Bool) -> Color {
        switch validity {
        case .valid:
            expiringSoon ? .orange : .green
        case .notYetValid:
            .orange
        case .expired:
            .errorInk
        }
    }
}

/// The confirmations and failures of replacing a corrupt key, in a chain of
/// their own: joined to a form's, the chain exceeds Xcode 26.6's type-checking
/// limit.
private struct KeyReplacementDialogs: ViewModifier {
    @Binding var isConfirmingDeviceKey: Bool
    @Binding var isConfirmingRSAKey: Bool
    @Binding var deviceKeyError: String?
    @Binding var rsaKeyError: String?
    let replaceDeviceKey: () -> Void
    let replaceRSAKey: () -> Void

    func body(content: Content) -> some View {
        content
            .alert(
                "Could not replace the Device Key",
                isPresented: Binding(
                    get: { deviceKeyError != nil },
                    set: { if !$0 { deviceKeyError = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(deviceKeyError ?? "")
            }
            .alert(
                "Could not replace the RSA Key",
                isPresented: Binding(
                    get: { rsaKeyError != nil },
                    set: { if !$0 { rsaKeyError = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(rsaKeyError ?? "")
            }
            .confirmationDialog(
                String(localized: "Replace the Device Key?"),
                isPresented: $isConfirmingDeviceKey,
                titleVisibility: .visible
            ) {
                Button("Replace Device Key", role: .destructive) { replaceDeviceKey() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    String(localized: "Every Host using Device Key authentication will reject the replacement until you add its new public key to ~/.ssh/authorized_keys, or for an administrator account on Windows to C:\\ProgramData\\ssh\\administrators_authorized_keys."))
            }
            .confirmationDialog(
                String(localized: "Replace the RSA Key?"),
                isPresented: $isConfirmingRSAKey,
                titleVisibility: .visible
            ) {
                Button("Replace RSA Key", role: .destructive) { replaceRSAKey() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    String(localized: "Every Host using RSA Key authentication will reject the replacement until you register its new public key on that Host."))
            }
    }
}
