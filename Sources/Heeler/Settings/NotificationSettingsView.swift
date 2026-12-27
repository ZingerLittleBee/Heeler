import SwiftUI
import UIKit
import HeelerExtensionCore
import HeelerCore
import HeelerDomain

struct NotificationSettingsView: View {
    let pushRegistration: PushRegistrationStore
    let notificationPreferences: NotificationPreferencesStore
    let choices: NotificationChoices
    @Bindable var relaySettings: NotificationRelaySettings
    let liveActivities: HostLiveActivityCoordinator
    let pluginStatuses: HeelerPluginStatusStore
    let refreshPluginStatuses: @MainActor ([Host.ID]) async -> Void
    var openHost: (@MainActor (Host.ID) -> Void)? = nil
    var openHostHelper: (@MainActor (Host.ID) -> Void)? = nil
    @Environment(\.openURL) private var openURL
    @State private var isShowingExplainer = false
    @State private var explainerContinued = false

    var body: some View {
        Form {
            Section {
                Toggle("Agent Notifications", isOn: switchBinding)
                    .accessibilityIdentifier("settings.notifications.switch")
                if choices.isOn {
                    deviceRow
                }
            } footer: {
                Text("Get notified when an Agent is waiting for your input or finishes.")
            }

            if choices.isOn {
                Section("Notify Me When") {
                    LabeledContent("Blocked or Error", value: String(localized: "Always"))
                    Toggle("Done", isOn: Binding(get: { choices.done }, set: { choices.setDone($0) }))
                        .accessibilityIdentifier("settings.notifications.done")
                }

                Section {
                    Toggle(
                        "Live Activity",
                        isOn: Binding(get: { choices.liveActivity }, set: { choices.setLiveActivity($0) }))
                        .accessibilityIdentifier("settings.notifications.liveActivity")
                    Toggle(
                        "In-App Banners",
                        isOn: Binding(get: { choices.inAppBanners }, set: { choices.setInAppBanners($0) }))
                        .accessibilityIdentifier("settings.notifications.inAppBanners")
                    if choices.inAppBanners {
                        Toggle(
                            "In-App Banner Sound",
                            isOn: Binding(get: { choices.bannerSound }, set: { choices.setBannerSound($0) }))
                            .accessibilityIdentifier("settings.notifications.bannerSound")
                    }
                    if offersDetailedAlerts {
                        Toggle(
                            "Detailed Alerts",
                            isOn: Binding(get: { choices.detailedAlerts }, set: { choices.setDetailedAlerts($0) }))
                            .accessibilityIdentifier("settings.notifications.detailedAlerts")
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(NotificationPrivacyCopy.liveActivityFooter)
                        if !choices.inAppBanners {
                            Text("With In-App Banners off, Heeler shows no alert while it is open. Live Activity and alerts in the background are unchanged.")
                        }
                        if choices.liveActivity, !liveActivities.areActivitiesEnabled {
                            Text(NotificationPrivacyCopy.liveActivityDisabledHint)
                        }
                        if offersDetailedAlerts {
                            Text(NotificationPrivacyCopy.detailedAlertsFooter)
                        }
                    }
                }

                Section {
                    NavigationLink {
                        NotificationHostsView(
                            notificationPreferences: notificationPreferences,
                            choices: choices,
                            pluginStatuses: pluginStatuses,
                            refreshPluginStatuses: refreshPluginStatuses,
                            openHost: openHost,
                            openHostHelper: openHostHelper)
                    } label: {
                        LabeledContent("Hosts", value: hostsSummary)
                    }
                    .accessibilityIdentifier("settings.notifications.hosts")
                } footer: {
                    Text("Every Host you add is turned on. Heeler applies changes to each Host the next time it connects.")
                }
            }

            Section {
                NavigationLink {
                    NotificationPrivacyDetailView()
                } label: {
                    Label("How notifications stay private", systemImage: "lock.shield")
                }
                NavigationLink {
                    NotificationRelaySettingsView(relaySettings: relaySettings)
                } label: {
                    LabeledContent(
                        "Push Relay",
                        value: relaySettings.rawValue.trimmingCharacters(in: .whitespaces).isEmpty
                            ? String(localized: "Default") : String(localized: "Custom"))
                }
            }
        }
        .readableColumnPage()
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .task { await notificationPreferences.refresh() }
        .onChange(of: pushRegistration.deviceToken) { _, token in
            guard token != nil else { return }
            Task { await notificationPreferences.refresh() }
        }
        .sheet(
            isPresented: $isShowingExplainer,
            onDismiss: {
                if !explainerContinued, pushRegistration.state == .needsPermission {
                    choices.setOn(false)
                }
            }
        ) {
            NotificationExplainerSheet {
                explainerContinued = true
                Task { await pushRegistration.enable() }
            }
        }
    }

    private var switchBinding: Binding<Bool> {
        Binding(
            get: { choices.isOn },
            set: { on in
                choices.setOn(on)
                if on, pushRegistration.state == .needsPermission {
                    askPermission()
                }
            })
    }

    private func askPermission() {
        explainerContinued = false
        isShowingExplainer = true
    }

    @ViewBuilder
    private var deviceRow: some View {
        switch pushRegistration.state {
        case .unknown, .registered:
            EmptyView()
        case .needsPermission:
            Button("Allow Notifications", action: askPermission)
        case .waitingForToken:
            HStack {
                Text("Registering with Apple")
                Spacer()
                ProgressView()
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

    private var offersDetailedAlerts: Bool {
        notificationPreferences.hosts.contains { $0.serverKind == .herdrTUI }
    }

    private var hostsSummary: String {
        let machines = HostMachine.grouped(notificationPreferences.hosts)
        let on = machines.filter { machine in machine.members.contains { choices.isIncluded($0.id) } }.count
        return String(
            localized: "Notification Hosts summary",
            defaultValue: "\(on) of \(machines.count)",
            comment: "Notifications: Hosts that notify, then all Hosts")
    }
}

struct NotificationHostsView: View {
    let notificationPreferences: NotificationPreferencesStore
    let choices: NotificationChoices
    let pluginStatuses: HeelerPluginStatusStore
    let refreshPluginStatuses: @MainActor ([Host.ID]) async -> Void
    var openHost: (@MainActor (Host.ID) -> Void)?
    var openHostHelper: (@MainActor (Host.ID) -> Void)?
    @State private var hasAppeared = false

    var body: some View {
        let rows = NotificationHostRows(
            preferences: notificationPreferences, choices: choices, pluginStatuses: pluginStatuses)
        Form {
            Section {
                ForEach(rows.machines) { row in
                    Toggle(isOn: Binding(
                        get: { row.isOn },
                        set: { choices.setIncluded($0, for: row.memberIDs) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name)
                                .lineLimit(1)
                            HStack(spacing: 4) {
                                if row.needsAttention {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                        .imageScale(.small)
                                        .accessibilityHidden(true)
                                }
                                Text(row.detail)
                                    .lineLimit(1)
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("settings.notifications.machine.\(row.id)")
                }
            } footer: {
                Text("A Host with several Servers notifies from each of them.")
            }

            if !rows.setup.isEmpty {
                Section("Needs Setup") {
                    ForEach(rows.setup) { item in
                        Button {
                            if item.opensHostHelper, let openHostHelper {
                                openHostHelper(item.hostID)
                            } else {
                                openHost?(item.hostID)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .foregroundStyle(Color.primary)
                                Text(item.message)
                                    .font(.subheadline)
                                    .foregroundStyle(Color.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .accessibilityIdentifier("settings.notifications.setup.\(item.hostID.uuidString)")
                    }
                }
            }
        }
        .readableColumnPage()
        .navigationTitle("Hosts")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if hasAppeared {
                await notificationPreferences.refresh()
            }
            hasAppeared = true
            await refreshPluginStatuses(notificationPreferences.hosts.map(\.id))
        }
    }
}

@MainActor
struct NotificationHostRows {
    struct Machine: Identifiable {
        let id: String
        let name: String
        let memberIDs: [Host.ID]
        let isOn: Bool
        let detail: String
        let needsAttention: Bool
    }

    struct Setup: Identifiable {
        var id: String { "\(hostID.uuidString)-\(message)" }
        let hostID: Host.ID
        let title: String
        let message: String
        let opensHostHelper: Bool
    }

    let machines: [Machine]
    let setup: [Setup]

    init(
        preferences: NotificationPreferencesStore, choices: NotificationChoices, pluginStatuses: HeelerPluginStatusStore
    ) {
        var machines: [Machine] = []
        var setup: [Setup] = []
        let rexBannerIDs = Set(preferences.rexBannerHosts.map(\.id))
        for machine in HostMachine.grouped(preferences.hosts) {
            let servers = machine.servers
            let isOn = machine.members.contains { choices.isIncluded($0.id) }
            let wanted = isOn ? servers.filter { choices.isIncluded($0.id) } : []
            var issues: [Setup] = []
            for server in wanted {
                let title = "\(machine.name) · \(Self.label(of: server))"
                let note =
                    preferences.setupIssues[server.id]
                    ?? preferences.helperRequirement(for: server.id)
                    ?? Self.pluginNote(for: server, statuses: pluginStatuses, liveActivity: choices.liveActivity)
                if let note {
                    issues.append(
                        Setup(
                            hostID: server.id, title: title, message: note,
                            opensHostHelper: server.serverKind.usesHostHelper))
                }
            }
            let delivering = wanted.filter { preferences.isKnownRegistered($0.id) }
            let inAppOnly = wanted.contains {
                rexBannerIDs.contains($0.id) && preferences.setupIssues[$0.id] != nil
            }
            let detail: String =
                if !isOn {
                    String(localized: "Off")
                } else if !delivering.isEmpty {
                    delivering.map(Self.label(of:)).formatted(.list(type: .and))
                } else if inAppOnly {
                    String(localized: "Only while Heeler is open")
                } else if !issues.isEmpty {
                    String(localized: "Needs setup")
                } else {
                    String(localized: "Applies when connected")
                }
            machines.append(
                Machine(
                    id: machine.members.first?.id.uuidString ?? machine.name,
                    name: machine.name,
                    memberIDs: machine.members.map(\.id),
                    isOn: isOn,
                    detail: detail,
                    needsAttention: !issues.isEmpty))
            setup.append(contentsOf: issues)
        }
        self.machines = machines
        self.setup = setup
    }

    private static func label(of server: Host) -> String {
        server.serverKey?.badgeLabel ?? server.serverKind.displayName
    }

    private static func pluginNote(
        for server: Host, statuses: HeelerPluginStatusStore, liveActivity: Bool
    ) -> String? {
        guard server.serverKind == .herdrTUI else { return nil }
        return statuses.status(for: server.id)?.notificationRequirements(liveActivityEnabled: liveActivity).first?.note
    }
}

struct NotificationRelaySettingsView: View {
    @Bindable var relaySettings: NotificationRelaySettings

    var body: some View {
        Form {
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
        .readableColumnPage()
        .navigationTitle("Push Relay")
        .navigationBarTitleDisplayMode(.inline)
    }
}
