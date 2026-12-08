import SwiftUI
import UIKit
import HeelerCore
import HeelerDomain

/// Settings › Connections › SSH Identity:
/// Progressive-disclosure view showing the Device Key first (expanded) when no
/// Certificate Profiles exist, and promoting Certificate Profiles to the top once opted in.
struct SSHIdentitySettingsView: View {
    private let credentials = HostCredentialsProvider()
    @State private var profileStore = SSHCertificateProfileStore.shared
    @Environment(HostStore.self) private var hostStore: HostStore?
    @Environment(\.scenePhase) private var scenePhase

    @State private var publicKeyLine: String?
    @State private var didCopyKey = false
    @State private var showAddProfileSheet = false
    @State private var profilePendingDeletion: SSHCertificateProfile?
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        List {
            if profileStore.profiles.isEmpty {
                devicePublicKeySection
                emptyCertificatesSection
            } else {
                certificateProfilesSection
                devicePublicKeySection
            }
        }
        .readableColumnPage()
        .navigationTitle("SSH Identity")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showAddProfileSheet) {
            AddSSHCertificateProfileSheet { created in
                profileStore.upsert(created)
            }
        }
        .confirmationDialog(
            String(localized: "Delete Certificate Profile?"),
            isPresented: Binding(
                get: { profilePendingDeletion != nil },
                set: { if !$0 { profilePendingDeletion = nil } }),
            titleVisibility: .visible
        ) {
            if let target = profilePendingDeletion {
                Button(String(localized: "Delete “\(target.displayName)”"), role: .destructive) {
                    profileStore.delete(id: target.id, hostStore: hostStore)
                    profilePendingDeletion = nil
                }
            }
            Button("Cancel", role: .cancel) {
                profilePendingDeletion = nil
            }
        } message: {
            Text("The stored certificate for this profile will be deleted and any Hosts assigned to it will return to your Device Key.")
        }
        .task {
            loadPublicKey()
            profileStore.refreshCertificates()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                profileStore.reload()
            }
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
    }

    // MARK: - Device Key

    private var devicePublicKeySection: some View {
        Section {
            if let line = publicKeyLine {
                Text(line)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .padding(.vertical, 4)

                Button {
                    UIPasteboard.general.string = line
                    didCopyKey = true
                    UIAccessibility.post(
                        notification: .announcement,
                        argument: String(localized: "Copied public key"))
                    copyResetTask?.cancel()
                    copyResetTask = Task {
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled else { return }
                        didCopyKey = false
                    }
                } label: {
                    Label {
                        Text(
                            didCopyKey
                                ? String(localized: "Copied Public Key")
                                : String(localized: "Copy authorized_keys Line"))
                    } icon: {
                        Image(systemName: didCopyKey ? "checkmark" : "doc.on.doc")
                            .font(.footnote)
                    }
                }
                .accessibilityIdentifier("sshIdentity.copyPublicKey")
            } else {
                Text("Could not load Device Key.")
                    .font(.caption)
                    .foregroundStyle(.errorInk)
            }
        } header: {
            Text("Device Key")
        } footer: {
            Text("Stored in Keychain. The private key never leaves this device. Add this line to ~/.ssh/authorized_keys on Linux/macOS, or C:\\ProgramData\\ssh\\administrators_authorized_keys for an administrator account on Windows.")
        }
    }

    // MARK: - Empty Certificates (0 profiles)

    private var emptyCertificatesSection: some View {
        Section {
            Button("Add Certificate Profile") {
                showAddProfileSheet = true
            }
            .accessibilityIdentifier("sshIdentity.addProfile")
        } header: {
            Text("SSH Certificates")
        } footer: {
            Text("Use short-lived OpenSSH user certificates from a step-ca server or an external CA instead of authorized_keys.")
        }
    }

    // MARK: - Active Certificate Profiles (>= 1 profile)

    private var certificateProfilesSection: some View {
        Section {
            let _ = profileStore.revision
            ForEach(profileStore.profiles) { @Sendable profile in
                MainActorContent {
                    NavigationLink {
                        SSHCertificateProfileDetailView(profile: profile)
                    } label: {
                        TimelineView(.periodic(from: .now, by: 60)) { context in
                            profileRow(profile, now: context.date)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            profilePendingDeletion = profile
                        } label: {
                            Text("Delete")
                        }
                    }
                }
            }

            Button {
                showAddProfileSheet = true
            } label: {
                Text("Add Certificate Profile")
            }
            .accessibilityIdentifier("sshIdentity.addProfile")
        } header: {
            Text("Certificate Profiles")
        } footer: {
            Text("Hosts continue using your Device Key unless you assign them a Certificate Profile in Host detail or Edit Host.")
        }
    }

    @ViewBuilder
    private func profileRow(_ profile: SSHCertificateProfile, now: Date) -> some View {
        let certStatus = profileStore.cachedCertificateStatus(for: profile.id)
        let cert: DeviceKeyCertificate? = {
            if case .valid(let loaded) = certStatus { return loaded }
            return nil
        }()
        let subtitle: String = {
            if let cert {
                return cert.expirySummary(at: now)
            }
            if certStatus == .corrupt {
                return String(localized: "Certificate Corrupted")
            }
            return profile.kind == .manual
                ? String(localized: "No Certificate — Tap to Paste")
                : String(localized: "No Active Certificate")
        }()
        let spokenSubtitle: String = {
            if let cert {
                return cert.expiryAccessibilitySummary(at: now)
            }
            return subtitle
        }()
        let subtitleStyle: AnyShapeStyle = {
            if let cert {
                return AnyShapeStyle(DeviceKeyCertificateStatusStyle.color(for: cert, at: now))
            }
            if certStatus == .corrupt {
                return AnyShapeStyle(Color.errorInk)
            }
            return AnyShapeStyle(.secondary)
        }()

        HStack(spacing: 12) {
            if let cert {
                Image(systemName: DeviceKeyCertificateStatusStyle.symbolName(for: cert, at: now))
                    .foregroundStyle(DeviceKeyCertificateStatusStyle.color(for: cert, at: now))
                    .accessibilityHidden(true)
            } else if certStatus == .corrupt {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.errorInk)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: profile.kind == .manual ? "doc.text" : "key.fill")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(profile.displayName)
                    .font(.body)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(subtitleStyle)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(profile.displayName), \(spokenSubtitle)")
    }

    private func loadPublicKey() {
        publicKeyLine = try? credentials.deviceKey().authorizedKeysLine(comment: "heeler")
    }
}
