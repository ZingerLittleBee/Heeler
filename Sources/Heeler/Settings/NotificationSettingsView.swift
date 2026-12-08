import SwiftUI
import UIKit
import HeelerCore
import HeelerDomain

/// Notification settings: push registration, per-Host delivery preferences,
/// the privacy disclosure, and the self-builder relay override. Pushed from
/// the settings root, which owns the NavigationStack.
struct NotificationSettingsView: View {
    let pushRegistration: PushRegistrationStore
    let notificationPreferences: NotificationPreferencesStore
    @Bindable var relaySettings: NotificationRelaySettings
    let liveActivities: HostLiveActivityCoordinator
    let pluginStatuses: HeelerPluginStatusStore
    let refreshPluginStatuses: @MainActor ([Host.ID]) async -> Void
    /// Opens a core Host's page in Hosts with its Host Helper sheet up; nil
    /// leaves the Host pages without that row.
    var openHostHelper: (@MainActor (Host.ID) -> Void)? = nil
    @Environment(\.openURL) private var openURL
    @State private var isShowingExplainer = false

    var body: some View {
        Form {
            Section {
                notificationRow
            } header: {
                Text("Agent Notifications")
            } footer: {
                Text("Get notified when an Agent is waiting for your input or finishes.")
            }

            // Per-Host preferences (#75): registration on/off plus the
            // separate Done flag, once this device holds a push token. One
            // steady row per Host; its page has the rest.
            if pushRegistration.deviceToken != nil, !notificationPreferences.hosts.isEmpty {
                Section("Hosts") {
                    ForEach(notificationPreferences.hosts) { @Sendable host in
                        MainActorContent { HostNotificationRow(model: settings(for: host)) }
                    }
                }
            }

            if !notificationPreferences.rexBannerHosts.isEmpty {
                Section {
                    ForEach(notificationPreferences.rexBannerHosts) { @Sendable host in
                        MainActorContent { rexBannerToggles(for: host) }
                    }
                } header: {
                    Text("Rex In-App Banners")
                } footer: {
                    Text("While Heeler is open, show a banner when an Agent is blocked or reports an error.")
                }
            }

            // The persistent privacy disclosure (#76): the same story as
            // the pre-permission explainer, reachable any time, linking to
            // PRIVACY.md.
            privacySection

            // Custom Push Relay base URL (#76): only meaningful to a
            // self-builder; empty leaves every Host's plugin config alone.
            // Last on purpose — it is the one section most users never touch.
            customRelaySection
        }
        .readableColumnPage()
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .task { await notificationPreferences.refresh() }
        .task { await refreshPluginStatuses(notificationPreferences.hosts.map(\.id)) }
        // The user can finish push bootstrap on this very screen; the
        // per-Host rows appear the moment the token lands.
        .onChange(of: pushRegistration.deviceToken) { _, token in
            guard token != nil else { return }
            Task { await notificationPreferences.refresh() }
        }
        // The disclosure gate (#76): the iOS permission prompt only fires
        // after the user reads the explainer and taps Continue.
        .sheet(isPresented: $isShowingExplainer) {
            NotificationExplainerSheet {
                Task { await pushRegistration.enable() }
            }
        }
    }

    @ViewBuilder
    private var notificationRow: some View {
        switch pushRegistration.state {
        case .unknown:
            HStack {
                Text("Checking notification status")
                    .foregroundStyle(.secondary)
                Spacer()
                ProgressView()
            }
        case .needsPermission:
            Button("Enable Notifications") {
                isShowingExplainer = true
            }
        case .waitingForToken:
            HStack {
                Text("Registering with Apple")
                Spacer()
                ProgressView()
            }
        case .registered(let token):
            HStack {
                Text("Ready to configure Host notifications")
                Spacer()
                if token.environment == .sandbox {
                    Text("Sandbox")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
            }
        case .denied:
            VStack(alignment: .leading, spacing: 6) {
                Text("Notifications are turned off for Heeler.")
                Button("Open Heeler Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Text("Could not register for push notifications. \(message)")
                    .foregroundStyle(.secondary)
                Button("Try Again") {
                    Task { await pushRegistration.enable() }
                }
            }
        }
    }

    private func settings(for host: Host) -> HostNotificationSettings {
        HostNotificationSettings(
            host: host, preferences: notificationPreferences, liveActivities: liveActivities,
            pluginStatuses: pluginStatuses, openHostHelper: openHostHelper)
    }

    @ViewBuilder
    private func rexBannerToggles(for host: Host) -> some View {
        let triggers = notificationPreferences.rexBannerTriggers(for: host.id)
        Toggle(host.displayName, isOn: Binding(
            get: { triggers != nil },
            set: { notificationPreferences.setRexBannersEnabled($0, for: host.id) }))
            .accessibilityIdentifier("settings.notifications.rexBanners.\(host.id.uuidString)")
        if let triggers {
            Toggle("Include Done", isOn: Binding(
                get: { triggers.done },
                set: { notificationPreferences.setRexDoneEnabled($0, for: host.id) }))
                .accessibilityIdentifier("settings.notifications.rexDone.\(host.id.uuidString)")
        }
    }

    @ViewBuilder
    private var privacySection: some View {
        Section {
            NavigationLink {
                NotificationPrivacyDetailView()
            } label: {
                Label("How notifications stay private", systemImage: "lock.shield")
            }
        } header: {
            Text("Privacy")
        } footer: {
            Text(NotificationPrivacyCopy.summary)
        }
    }

    @ViewBuilder
    private var customRelaySection: some View {
        Section {
            TextField(
                NotificationRelayEndpoint.productionBaseURLString,
                text: $relaySettings.rawValue)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .textContentType(.URL)
            if relaySettings.hasInvalidEntry {
                Text("Enter a valid HTTP or HTTPS URL.")
                    .font(.caption)
                    .foregroundStyle(.errorInk)
            } else if relaySettings.hasInsecureHTTPEntry {
                Text(
                    String(localized: "HTTP exposes the device token and notification metadata. Use HTTPS except for local development.")
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }
        } header: {
            Text("Custom Push Relay")
        } footer: {
            Text(
                "Leave blank to use \(NotificationRelayEndpoint.productionBaseURLString). \(NotificationPrivacyCopy.customRelayCaveat)")
        }
    }
}
