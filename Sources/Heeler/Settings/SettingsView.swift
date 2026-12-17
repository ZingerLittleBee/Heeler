import SwiftUI
import HeelerCore
import HeelerDomain

/// Pushed destinations under Settings › About.
///
/// Each case is the route identity *and* the concrete view type the
/// `NavigationLink` constructs. Tests bind the identity to
/// `destinationTypeName` so a decoy `LabeledContent` (or any other view) cannot
/// keep the route green while unlinking `AcknowledgementsView` (#161 / #135).
enum SettingsAboutDestination: String, Equatable, CaseIterable, Sendable {
    case setupGuide = "settings.about.setupGuide"
    case acknowledgements = "settings.about.acknowledgements"

    /// Metatype of the view this route constructs. The only allowed
    /// destination for `.acknowledgements` is `AcknowledgementsView`.
    var destinationTypeName: String {
        switch self {
        case .setupGuide:
            String(reflecting: HostSetupGuideView.self)
        case .acknowledgements:
            String(reflecting: AcknowledgementsView.self)
        }
    }

    @ViewBuilder
    var destinationView: some View {
        switch self {
        case .setupGuide:
            // Reference only: Hosts owns Pairing and the add form.
            HostSetupGuideView()
        case .acknowledgements:
            AcknowledgementsView()
        }
    }
}

/// Uses the same identity/metatype/destination convention as About routes.
enum SettingsAgentListDestination: String, Sendable {
    case fields = "settings.agentList.fields"

    var destinationTypeName: String { String(reflecting: AgentListFieldsSettingsView.self) }

    @MainActor
    func destinationView(console: ConsoleStore, hosts: [Host]) -> AgentListFieldsSettingsView {
        AgentListFieldsSettingsView(console: console, hosts: hosts)
    }
}

/// Settings › Overlay Networks, under the same identity/metatype/destination
/// convention as the other routes.
enum SettingsOverlayNetworksDestination: String, Sendable {
    case networks = "settings.overlayNetworks"

    var destinationTypeName: String { String(reflecting: OverlayNetworksSettingsView.self) }

    @MainActor
    func destinationView(
        store: OverlayNetworkStore, onHostAdded: @escaping (Host.ID) -> Void
    ) -> OverlayNetworksSettingsView {
        OverlayNetworksSettingsView(store: store, onHostAdded: onHostAdded)
    }
}

/// Settings › Connections › SSH Identity, under the same identity/metatype/destination
/// convention as the other Settings routes.
enum SettingsSSHIdentityDestination: String, Sendable {
    case sshIdentity = "settings.sshIdentity"

    var destinationTypeName: String { String(reflecting: SSHIdentitySettingsView.self) }

    @MainActor
    func destinationView() -> SSHIdentitySettingsView {
        SSHIdentitySettingsView()
    }
}

enum SettingsDiagnosticsDestination: String, Sendable {
    case diagnostics = "settings.diagnostics"

    var destinationTypeName: String { String(reflecting: DiagnosticsSettingsView.self) }

    @MainActor
    func destinationView() -> DiagnosticsSettingsView {
        DiagnosticsSettingsView()
    }
}

enum SettingsTransferDestination: String, Sendable {
    case transfer = "settings.transfer"

    var destinationTypeName: String { String(reflecting: ConfigurationTransferSettingsView.self) }

    @MainActor
    func destinationView(
        terminal: TerminalSettings,
        appearance: AppAppearanceSettings,
        relaySettings: NotificationRelaySettings,
        console: ConsoleStore
    ) -> ConfigurationTransferSettingsView {
        ConfigurationTransferSettingsView(
            terminal: terminal,
            appearance: appearance,
            relaySettings: relaySettings,
            console: console)
    }
}

/// The Settings tab's root, on iPad a sheet's, or with both GitHub and Usage
/// on a page the Hosts tab pushes: a shallow menu into Agent fields,
/// notifications and appearance (theme, terminal and Chat).
/// Keeping it a menu means the per-Host notification rows can grow without
/// pushing the appearance controls out of reach, and vice versa.
struct SettingsView: View {
    let terminal: TerminalSettings
    let appearance: AppAppearanceSettings
    let pushRegistration: PushRegistrationStore
    let notificationPreferences: NotificationPreferencesStore
    let relaySettings: NotificationRelaySettings
    let liveActivities: HostLiveActivityCoordinator
    let console: ConsoleStore
    /// The Hosts Agents & Accounts reads (`HostStore.integratedHosts`).
    let hosts: [Host]
    /// The Hosts Agent List Fields lays out (`HostStore.rowLayoutHosts`).
    let rowLayoutHosts: [Host]
    let onHostAdded: (Host.ID) -> Void
    /// Opens a core Host's page in Hosts with its Host Helper sheet up.
    var openHostHelper: (@MainActor (Host.ID) -> Void)? = nil
    /// Closes Settings where it is presented as a sheet, as on iPad; nil
    /// where it is a tab.
    var onDone: (@MainActor () -> Void)? = nil
    /// Pushed on another page's navigation stack, so it brings none of its own.
    var isPushed = false
    /// Injected app-wide by `ContentView`; absent in previews, where the
    /// Overlay Networks row is left out.
    @Environment(OverlayNetworkStore.self) private var overlayNetworks: OverlayNetworkStore?
    /// Injected app-wide by `ContentView`; absent in previews.
    @Environment(VoiceInputSession.self) private var voiceInput: VoiceInputSession?
    @Environment(WhatsNewStore.self) private var whatsNew: WhatsNewStore?
    /// Counts Clear Chat Cache taps, which empty Downloaded Files too.
    @State private var chatCacheClears = 0

    static let agentListDestination = SettingsAgentListDestination.fields
    static let overlayNetworksDestination = SettingsOverlayNetworksDestination.networks
    static let sshIdentityDestination = SettingsSSHIdentityDestination.sshIdentity
    static let transferDestination = SettingsTransferDestination.transfer
    static let diagnosticsDestination = SettingsDiagnosticsDestination.diagnostics

    static let repositoryURL = URL(string: "https://github.com/ZingerLittleBee/Heeler")
    static let documentationURL = URL(string: "https://docs.heelerapp.com")

    /// Semantic identity of the About → Acknowledgements route.
    ///
    /// Equals `SettingsAboutDestination.acknowledgements.rawValue`. Tests assert
    /// the id, the destination mapping, and the source wiring together so a
    /// decoy row cannot stand in for the real screen (#161, same lesson as #135).
    static let acknowledgementsRouteID = SettingsAboutDestination.acknowledgements.rawValue

    /// Rows in the About section, in display order. The body iterates this
    /// list; the Acknowledgements entry is a navigation destination, not a
    /// static label, and its id is `acknowledgementsRouteID`.
    static let gitHubFooter =
        String(localized: "Shows the pull requests and issues that the gh command on your Hosts reads. Turn off to hide the GitHub tab and remove the lists saved on this device.")

    static var aboutRows: [AboutRow] {
        var rows: [AboutRow] = [.version, .setupGuide]
        if documentationURL != nil {
            rows.append(.documentation)
        }
        if repositoryURL != nil {
            rows.append(.starOnGitHub)
        }
        rows.append(.acknowledgements)
        if NotificationPrivacyCopy.privacyPolicyURL != nil {
            rows.append(.privacyPolicy)
        }
        return rows
    }

    /// One About-section row. Enum cases are identity: a decoy string label is
    /// not `.acknowledgements`.
    enum AboutRow: Equatable, Identifiable {
        case version
        case setupGuide
        case documentation
        case starOnGitHub
        case acknowledgements
        case privacyPolicy

        var id: String {
            switch self {
            case .version: "settings.about.version"
            case .setupGuide: SettingsAboutDestination.setupGuide.rawValue
            case .acknowledgements: SettingsView.acknowledgementsRouteID
            case .documentation: "settings.about.documentation"
            case .starOnGitHub: "settings.about.starOnGitHub"
            case .privacyPolicy: "settings.about.privacyPolicy"
            }
        }
    }

    /// Maps an About row to a pushed destination, or `nil` for rows that do
    /// not navigate (version, external links). The Acknowledgements
    /// `NavigationLink` is built only through this mapping.
    static func aboutDestination(for row: AboutRow) -> SettingsAboutDestination? {
        switch row {
        case .setupGuide:
            .setupGuide
        case .acknowledgements:
            .acknowledgements
        case .version, .documentation, .starOnGitHub, .privacyPolicy:
            nil
        }
    }

    var body: some View {
        if isPushed {
            form
        } else {
            NavigationStack { form }
                // Covers every pushed page too.
                .readableColumn()
        }
    }

    private var form: some View {
        Form {
            if let whatsNew, whatsNew.hasUnseen {
                Section {
                    WhatsNewSettingsLink(store: whatsNew)
                }
            }

            Section {
                NavigationLink {
                    Self.agentListDestination.destinationView(console: console, hosts: rowLayoutHosts)
                } label: {
                    Label("Agent List Fields", systemImage: "list.bullet.rectangle")
                }
                .accessibilityIdentifier(Self.agentListDestination.rawValue)
                NavigationLink {
                    ComposerButtonsSettingsView(console: console, hosts: rowLayoutHosts)
                } label: {
                    Label("Composer Buttons", systemImage: "rectangle.and.pencil.and.ellipsis")
                }
                .accessibilityIdentifier("settings.composerButtons")
                NavigationLink {
                    AgentsAndAccountsSettingsView(console: console, hosts: hosts)
                } label: {
                    Label("Agents & Accounts", systemImage: "person.crop.rectangle.stack")
                }
                .accessibilityIdentifier("settings.agentsAndAccounts")
                NavigationLink {
                    NotificationSettingsView(
                        pushRegistration: pushRegistration,
                        notificationPreferences: notificationPreferences,
                        choices: notificationPreferences.choices ?? NotificationChoices(),
                        relaySettings: relaySettings,
                        liveActivities: liveActivities,
                        pluginStatuses: console.pluginStatuses,
                        refreshPluginStatuses: { [console] in
                            await console.refreshPluginStatuses(for: $0)
                        },
                        openHost: { onHostAdded($0) },
                        openHostHelper: openHostHelper)
                } label: {
                    Label("Notifications", systemImage: "bell.badge")
                }
                NavigationLink {
                    AppearanceSettingsView(terminal: terminal, appearance: appearance)
                } label: {
                    Label("Appearance", systemImage: "paintpalette")
                }
                // iOS keeps an app's language in the app's own Settings page.
                if let appSettings = URL(string: UIApplication.openSettingsURLString) {
                    ExternalLinkRow(
                        "Language", systemImage: "globe", destination: appSettings,
                        value: Self.languageName)
                        .accessibilityIdentifier("settings.language")
                }
                if let voiceInput {
                    NavigationLink {
                        VoiceInputSettingsView(settings: voiceInput.settings)
                    } label: {
                        LabeledContent {
                            Text(voiceInput.settings.service?.displayName ?? String(localized: "Off"))
                        } label: {
                            Label("Voice Input", systemImage: "mic")
                        }
                    }
                    .accessibilityIdentifier("settings.voiceInput")
                }
            }

            Section {
                NavigationLink {
                    AgentUsageSettingsView(console: console)
                } label: {
                    LabeledContent {
                        Text(console.isUsageEnabled ? String(localized: "On") : String(localized: "Off"))
                    } label: {
                        Label(ConsoleTab.usage.title, systemImage: "chart.bar.xaxis")
                    }
                }
                .accessibilityIdentifier("settings.usage")
            }

            Section {
                Toggle(isOn: Binding(
                    get: { console.isGitHubEnabled },
                    set: { console.setGitHubEnabled($0) }
                )) {
                    Label(ConsoleTab.github.title, systemImage: ConsoleTab.gitHubSymbol)
                }
                .accessibilityIdentifier("settings.github")
            } footer: {
                Text(Self.gitHubFooter)
            }

            Section {
                if let overlayNetworks {
                    NavigationLink {
                        Self.overlayNetworksDestination.destinationView(
                            store: overlayNetworks, onHostAdded: onHostAdded)
                    } label: {
                        Label("Overlay Networks", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                    .accessibilityIdentifier(Self.overlayNetworksDestination.rawValue)
                }
                NavigationLink {
                    Self.sshIdentityDestination.destinationView()
                } label: {
                    LabeledContent {
                        let count = SSHCertificateProfileStore.shared.profiles.count
                        if count > 0 {
                            Text("\(count)")
                                .foregroundStyle(.secondary)
                        }
                    } label: {
                        Label("SSH Identity", systemImage: "key")
                    }
                }
                .accessibilityIdentifier(Self.sshIdentityDestination.rawValue)
            } header: {
                Text("Connections")
            }

            ChatCacheSettingsSection(
                cache: console.chatCache, alsoClearing: [console.hostFileCache],
                didClear: { chatCacheClears += 1 })
            HostFileCacheSettingsSection(cache: console.hostFileCache, remeasuring: chatCacheClears)

            Section {
                NavigationLink {
                    Self.transferDestination.destinationView(
                        terminal: terminal,
                        appearance: appearance,
                        relaySettings: relaySettings,
                        console: console)
                } label: {
                    Label("Export & Import Settings", systemImage: "arrow.up.arrow.down.circle")
                }
                .accessibilityIdentifier(Self.transferDestination.rawValue)
            }

            Section {
                NavigationLink {
                    Self.diagnosticsDestination.destinationView()
                } label: {
                    Label("Diagnostics", systemImage: "stethoscope")
                }
                .accessibilityIdentifier(Self.diagnosticsDestination.rawValue)
            }

            Section {
                if let whatsNew, !whatsNew.hasUnseen {
                    WhatsNewSettingsLink(store: whatsNew)
                }
                ForEach(Self.aboutRows) { @Sendable row in
                    MainActorContent { aboutRow(row) }
                }
            } header: {
                Text("About")
            } footer: {
                if Self.repositoryURL != nil {
                    Text("Heeler is free and open source. If it helps you, a star on GitHub means a lot.")
                }
            }
        }
        .readableColumnPage()
        .navigationTitle("Settings")
        .toolbar {
            if let onDone {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onDone)
                }
            }
        }
    }

    @ViewBuilder
    private func aboutRow(_ row: AboutRow) -> some View {
        switch row {
        case .version:
            LabeledContent {
                Text(Self.versionString)
            } label: {
                Label("Version", systemImage: "info.circle")
            }
        case .setupGuide:
            if let destination = Self.aboutDestination(for: row) {
                NavigationLink {
                    destination.destinationView
                } label: {
                    Label("Setup Guide", systemImage: "book")
                }
                .accessibilityIdentifier(destination.rawValue)
            }
        case .documentation:
            if let documentationURL = Self.documentationURL {
                ExternalLinkRow("Documentation", systemImage: "text.book.closed", destination: documentationURL)
            }
        case .starOnGitHub:
            if let repositoryURL = Self.repositoryURL {
                ExternalLinkRow("Star on GitHub", systemImage: "star", destination: repositoryURL)
            }
        case .acknowledgements:
            // Destination comes only from `aboutDestination(for:)` so the
            // route identity and `AcknowledgementsView` cannot drift apart.
            if let destination = Self.aboutDestination(for: row) {
                NavigationLink {
                    destination.destinationView
                } label: {
                    Label("Acknowledgements", systemImage: "doc.text")
                }
                .accessibilityIdentifier(destination.rawValue)
            }
        case .privacyPolicy:
            if let privacyURL = NotificationPrivacyCopy.privacyPolicyURL {
                ExternalLinkRow("Privacy Policy", systemImage: "hand.raised", destination: privacyURL)
            }
        }
    }

    /// "0.1.0 (1)": marketing version plus build number, the pair App Store
    /// Connect and TestFlight feedback identify a build by.
    private static var versionString: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(version) (\($0))" } ?? version
    }

    /// The language Heeler shows, named in that language: the localization
    /// iOS chose from the user's preferences and the app's catalog.
    static var languageName: String {
        let identifier = Bundle.main.preferredLocalizations.first ?? "en"
        return Locale(identifier: identifier).localizedString(forIdentifier: identifier) ?? identifier
    }
}

/// A Settings row that leaves the app. The title stays primary like its
/// navigation siblings; a default `Link` would tint the whole row as a button.
/// The trailing arrow says the row opens outside Heeler; a `value` before it
/// says what the setting there is now.
struct ExternalLinkRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    let destination: URL
    let value: String?

    init(_ title: LocalizedStringKey, systemImage: String, destination: URL, value: String? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.destination = destination
        self.value = value
    }

    var body: some View {
        Link(destination: destination) {
            LabeledContent {
                HStack(spacing: 6) {
                    if let value {
                        Text(value).foregroundStyle(Color.secondary)
                    }
                    Image(systemName: "arrow.up.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .tertiaryLabel))
                        .accessibilityHidden(true)
                }
            } label: {
                Label {
                    Text(title).foregroundStyle(Color.primary)
                } icon: {
                    Image(systemName: systemImage)
                }
            }
        }
        .accessibilityAddTraits(.isLink)
    }
}
