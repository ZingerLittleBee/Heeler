import Foundation
import SwiftUI
import UserNotifications
import HeelerExtensionCore
import HeelerCore
import HeelerTransport
import HeelerDomain

    enum DemoScreenshotMode {
        static let launchArgument = "--demo-screenshots"
        /// Adds Hosts that reconnect, cannot connect, or cannot sync, so the
        /// Host problem surfaces can be seen without a failing server.
        static let hostProblemsArgument = "--demo-host-problems"
        /// Opens Agent details on Chat instead of the terminal.
        static let chatArgument = "--demo-chat"
        /// Uses Pi and Oh My Pi JSONL samples through the production adapters.
        static let piChatArgument = "--demo-pi-chat"
        static let workspacesArgument = "--demo-workspaces"

        static var showsWorkspaces: Bool {
            ProcessInfo.processInfo.arguments.contains(workspacesArgument)
        }

        static var showsPiChat: Bool {
            ProcessInfo.processInfo.arguments.contains(piChatArgument)
        }

        static var showsHostProblems: Bool {
            ProcessInfo.processInfo.arguments.contains(hostProblemsArgument)
        }

        static var opensChat: Bool {
            ProcessInfo.processInfo.arguments.contains(chatArgument) || showsPiChat
        }

        /// Adds one Host per Heeler plugin state, with notifications already
        /// on, so Host details and Settings show every plugin notice.
        static let pluginStatesArgument = "--demo-plugin-states"

        static var showsPluginStates: Bool {
            ProcessInfo.processInfo.arguments.contains(pluginStatesArgument)
        }

        static var isEnabled: Bool {
            #if DEBUG && targetEnvironment(simulator)
                ProcessInfo.processInfo.arguments.contains(launchArgument)
            #else
                false
            #endif
        }
    }

    /// A safe composition root for screenshot runs. It reuses the production
    /// Console, EventsSession, Transport, and terminal surfaces while keeping
    /// Hosts, secrets, settings, notifications, and SSH fully process-local.
    @MainActor
    struct DemoScreenshotRootView: View {
        let onAddYourHost: (() -> Void)?
        let onExitDemo: (() -> Void)?
        @State private var hosts: HostStore
        @State private var console: ConsoleStore
        @State private var terminalThemes: TerminalThemeSettings
        @State private var terminalZoom: TerminalZoomSettings
        @State private var terminalFonts: TerminalFontSettings
        @State private var snippets: SnippetStore
        @State private var appearance: AppAppearanceSettings
        @State private var inputMode: AgentInputModeSettings
        @State private var detailSurface: AgentDetailSurfaceSettings
        @State private var pushRegistration: PushRegistrationStore
        @State private var notificationPreferences: NotificationPreferencesStore
        @State private var relaySettings: NotificationRelaySettings
        @State private var notificationRouter: AgentNotificationRouter
        @State private var bannerStore: AgentNotificationBannerStore
        @State private var liveActivities: HostLiveActivityCoordinator
        @State private var activity: AppActivityCoordinator
        @State private var hostRemoval: HostRemovalDependencies
        @State private var hostUpdates: HostUpdatesStore
        @State private var listPresentationDefaults = DemoScreenshotFixture.makeDefaults()
        @State private var diffLayout = DiffLayoutSettings(defaults: DemoScreenshotFixture.makeDefaults(), offersSideBySide: UIDevice.current.userInterfaceIdiom == .pad)
        @State private var voiceInput = VoiceInputSession(
            settings: VoiceInputSettings(
                defaults: DemoScreenshotFixture.makeDefaults(), secrets: VolatileSecretStore()))

        init(onAddYourHost: (() -> Void)? = nil, onExitDemo: (() -> Void)? = nil) {
            self.onAddYourHost = onAddYourHost
            self.onExitDemo = onExitDemo
            let composition = DemoScreenshotComposition.make()
            _hosts = State(initialValue: composition.hosts)
            _console = State(initialValue: composition.console)
            _terminalThemes = State(initialValue: composition.terminalThemes)
            _terminalZoom = State(initialValue: composition.terminalZoom)
            _terminalFonts = State(initialValue: composition.terminalFonts)
            _snippets = State(initialValue: composition.snippets)
            _appearance = State(initialValue: composition.appearance)
            _inputMode = State(initialValue: composition.inputMode)
            _detailSurface = State(initialValue: composition.detailSurface)
            _pushRegistration = State(initialValue: composition.pushRegistration)
            _notificationPreferences = State(initialValue: composition.notificationPreferences)
            _relaySettings = State(initialValue: composition.relaySettings)
            _notificationRouter = State(initialValue: composition.notificationRouter)
            _bannerStore = State(initialValue: composition.bannerStore)
            _liveActivities = State(initialValue: composition.liveActivities)
            _activity = State(initialValue: composition.activity)
            _hostRemoval = State(initialValue: composition.hostRemoval)
            _hostUpdates = State(initialValue: composition.hostUpdates)
        }

        private var terminal: TerminalSettings {
            TerminalSettings(
                themes: terminalThemes, zoom: terminalZoom, fonts: terminalFonts,
                snippets: snippets)
        }

        private var reachableHosts: Set<Host.ID> {
            Set(hosts.hosts.map(\.id).filter(console.canReachNotificationFiles))
        }

        var body: some View {
            ConsoleView(
                hosts: hosts,
                console: console,
                terminal: terminal,
                inputMode: inputMode,
                detailSurface: detailSurface,
                appearance: appearance,
                pushRegistration: pushRegistration,
                notificationPreferences: notificationPreferences,
                relaySettings: relaySettings,
                notificationRouter: notificationRouter,
                bannerStore: bannerStore,
                liveActivities: liveActivities,
                activity: activity,
                listPresentationDefaults: listPresentationDefaults
            )
            .appAppearance(appearance, themes: terminalThemes)
            .safeAreaInset(edge: .top, spacing: 0) {
                if onExitDemo != nil || onAddYourHost != nil {
                    DemoModeBanner(onAddYourHost: onAddYourHost, onExitDemo: onExitDemo)
                }
            }
            .environment(\.diffLayoutSettings, diffLayout)
            .environment(\.hostOnboardingDependencies, DemoScreenshotFixture.onboardingDependencies)
            .environment(\.hostRemovalDependencies, hostRemoval)
            .environment(hostUpdates)
            .environment(voiceInput)
            // The app reads a Host's plugin as its connection comes up.
            .task(id: reachableHosts) { await hostUpdates.hostsDidConnect(Array(reachableHosts)) }
            .onChange(of: hosts.hosts) { _, updated in
                console.setHosts(updated)
                notificationPreferences.setHosts(updated)
            }
            .task {
                console.setHosts(hosts.hosts)
                notificationPreferences.setHosts(hosts.hosts)
                await console.resume()
                if DemoScreenshotMode.showsPluginStates {
                    await notificationPreferences.refresh()
                }
            }
        }
    }

    @MainActor
    struct DemoScreenshotComposition {
        let hosts: HostStore
        let console: ConsoleStore
        let terminalThemes: TerminalThemeSettings
        let terminalZoom: TerminalZoomSettings
        let terminalFonts: TerminalFontSettings
        let snippets: SnippetStore
        let appearance: AppAppearanceSettings
        let inputMode: AgentInputModeSettings
        let detailSurface: AgentDetailSurfaceSettings
        let pushRegistration: PushRegistrationStore
        let notificationPreferences: NotificationPreferencesStore
        let relaySettings: NotificationRelaySettings
        let notificationRouter: AgentNotificationRouter
        let bannerStore: AgentNotificationBannerStore
        let liveActivities: HostLiveActivityCoordinator
        let activity: AppActivityCoordinator
        /// The app's removal over the demo stores: its Notification Keys are
        /// volatile, so removing a demo Host never touches the Keychain.
        let hostRemoval: HostRemovalDependencies
        /// The app's updates over the demo Hosts, where nothing is ever run:
        /// an update ends as the Host was. The prompt is left out, since every
        /// launch starts from fresh settings and would raise it.
        let hostUpdates: HostUpdatesStore

        static func make() -> DemoScreenshotComposition {
            let defaults = DemoScreenshotFixture.makeDefaults()
            let console = DemoScreenshotFixture.makeConsoleStore()
            let showsPluginStates = DemoScreenshotMode.showsPluginStates
            let pushRegistration = PushRegistrationStore(
                client: DemoPushRegistrationClient(isAuthorized: showsPluginStates))
            // Plugin states need registered Hosts: an invented push token and
            // Notification Keys that never leave this process.
            if showsPluginStates {
                pushRegistration.deviceTokenDidArrive(Data(repeating: 0x5A, count: 32))
            }
            let relaySettings = NotificationRelaySettings(defaults: defaults)
            let notificationRouter = AgentNotificationRouter()
            let notificationChoices = NotificationChoices()
            if showsPluginStates {
                notificationChoices.setOn(true)
                notificationChoices.setLiveActivity(true)
                let shown = Set(DemoScreenshotFixture.pluginStateHosts.map(\.id))
                notificationChoices.setIncluded(
                    false, for: DemoScreenshotFixture.hosts.map(\.id).filter { !shown.contains($0) })
            }
            let notificationPreferences = NotificationPreferencesStore(
                transports: console,
                deviceToken: { showsPluginStates ? pushRegistration.deviceToken : nil },
                relayBaseURL: { nil },
                ceremony: NotificationRegistrationCeremony(
                    keys: NotificationKeyStore(secrets: VolatileSecretStore(), mirror: nil)),
                choices: notificationChoices)
            let liveActivityPreferences = LiveActivityPreferences(defaults: defaults)
            for id in DemoScreenshotFixture.pluginStateLiveActivityHostIDs {
                liveActivityPreferences.setEnabled(true, for: id)
            }
            let hosts = HostStore(volatileHosts: DemoScreenshotFixture.hosts)
            let liveActivities = HostLiveActivityCoordinator(
                controller: ActivityKitLiveActivityController(),
                preferences: liveActivityPreferences,
                transports: console,
                deviceToken: { nil },
                // The live catalog, so a demo removal leaves it before
                // forgetHost runs, as in the app.
                knownHostIDs: { [weak hosts] in Set(hosts?.hosts.map(\.id) ?? []) },
                hostDisplayName: { [weak hosts] id in
                    hosts?.hosts.first(where: { $0.id == id })?.displayName ?? ""
                },
                isAwaitingSnapshot: { _ in false },
                connectionStatus: { _ in .connected })
            let detailSurface = AgentDetailSurfaceSettings(defaults: defaults)
            if DemoScreenshotMode.opensChat { detailSurface.select(.chat) }
            return DemoScreenshotComposition(
                hosts: hosts,
                console: console,
                terminalThemes: TerminalThemeSettings(defaults: defaults),
                terminalZoom: TerminalZoomSettings(defaults: defaults),
                terminalFonts: TerminalFontSettings(defaults: defaults),
                snippets: SnippetStore(defaults: defaults),
                appearance: AppAppearanceSettings(defaults: defaults),
                inputMode: AgentInputModeSettings(defaults: defaults),
                detailSurface: detailSurface,
                pushRegistration: pushRegistration,
                notificationPreferences: notificationPreferences,
                relaySettings: relaySettings,
                notificationRouter: notificationRouter,
                bannerStore: AgentNotificationBannerStore(
                    presentedAgent: { notificationRouter.path.last },
                    triggers: { _ in nil },
                    playSound: {}),
                liveActivities: liveActivities,
                activity: AppActivityCoordinator(),
                hostRemoval: HostRemovalDependencies.app(
                    console: console, notificationPreferences: notificationPreferences,
                    liveActivities: liveActivities,
                    knownHosts: DemoScreenshotFixture.onboardingDependencies.knownHosts),
                hostUpdates: HostUpdatesStore(
                    hosts: { [weak hosts] in hosts?.hosts ?? [] },
                    isReachable: { [weak console] in console?.canReachNotificationFiles($0) == true },
                    work: .app(console: console, dialing: DemoScreenshotFixture.onboardingDependencies),
                    defaults: defaults))
        }
    }

    enum DemoScreenshotFixture {
        static let studioHostID = UUID(
            uuid: (
                0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x41, 0x11,
                0x81, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11
            ))
        static let buildHostID = UUID(
            uuid: (
                0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x42, 0x22,
                0x82, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22
            ))

        static let stagingHostID = UUID(
            uuid: (
                0x33, 0x33, 0x33, 0x33, 0x33, 0x33, 0x43, 0x33,
                0x83, 0x33, 0x33, 0x33, 0x33, 0x33, 0x33, 0x33
            ))
        static let piHostID = UUID(
            uuid: (
                0x44, 0x44, 0x44, 0x44, 0x44, 0x44, 0x44, 0x44,
                0x84, 0x44, 0x44, 0x44, 0x44, 0x44, 0x44, 0x44
            ))
        static let miniHostID = UUID(
            uuid: (
                0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x45, 0x55,
                0x85, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55
            ))

        static let hosts =
            [
                Host(
                    id: studioHostID,
                    name: "Studio Mac",
                    address: "studio.demo.invalid",
                    username: "developer"),
                Host(
                    id: buildHostID,
                    name: "Build Server",
                    address: "build.demo.invalid",
                    username: "builder"),
            ] + (DemoScreenshotMode.showsHostProblems ? problemHosts : [])
            + (DemoScreenshotMode.showsPluginStates ? pluginStateHosts : [])

        /// Where demo Hosts report the plugin; nothing is ever run there.
        static let pluginRoot = "/demo/herdr/plugins/heeler"

        /// One Host per plugin state, named for it. Only with
        /// `DemoScreenshotMode.pluginStatesArgument`.
        static let pluginStates: [(name: String, plugin: Result<HeelerPluginInstallation?, TransportError>)] = [
            ("Plugin current (0.16.1)", .success(HeelerPluginInstallation(version: "0.16.1"))),
            ("Plugin newer than app (0.17.0)",
             .success(HeelerPluginInstallation(pluginRoot: pluginRoot, version: "0.17.0"))),
            ("Plugin outdated (0.5.0)", .success(HeelerPluginInstallation(version: "0.5.0"))),
            ("Plugin outdated (0.4.0)", .success(HeelerPluginInstallation(version: "0.4.0"))),
            ("Plugin outdated (0.3.0)", .success(HeelerPluginInstallation(version: "0.3.0"))),
            ("Plugin not installed", .success(nil)),
            ("Plugin disabled (0.16.1)", .success(HeelerPluginInstallation(version: "0.16.1", isEnabled: false))),
            ("Plugin disabled + outdated (0.5.0)",
             .success(HeelerPluginInstallation(version: "0.5.0", isEnabled: false))),
            ("Plugin under legacy name + current disabled (0.3.0)",
             .success(HeelerPluginInstallation(
                pluginID: "herdr-mobile.pairing", version: "0.3.0", disabledCurrentIDSource: .github))),
            ("Plugin under legacy name (0.3.0)",
             .success(HeelerPluginInstallation(pluginID: "herdr-mobile.pairing", version: "0.3.0"))),
            ("Plugin with legacy leftover (0.16.1)",
             .success(HeelerPluginInstallation(version: "0.16.1", leftoverLegacyIDs: ["herdr-mobile.pairing"]))),
            ("Plugin linked locally (0.5.0)", .success(HeelerPluginInstallation(version: "0.5.0", source: .local))),
            ("Plugin linked locally (0.16.1)", .success(HeelerPluginInstallation(version: "0.16.1", source: .local))),
            ("Plugin manifest unreadable",
             .success(HeelerPluginInstallation(version: "0.16.1", hasManifestWarning: true))),
            ("Plugin on Windows", .failure(.hostFeatureUnavailable(feature: "The Heeler plugin"))),
            ("Plugin read failed", .failure(.timedOut)),
            // Reads Usage without Claude Code Accounts.
            ("Plugin before Accounts (0.7.1)",
             .success(HeelerPluginInstallation(pluginRoot: pluginRoot, version: "0.7.1"))),
        ]

        static let pluginStateHosts: [Host] = pluginStates.enumerated().map { index, state in
            Host(
                id: pluginStateHostID(index),
                name: state.name,
                address: "plugin-\(index + 1).demo.invalid",
                username: "developer")
        }

        /// The 0.3.0 and 0.4.0 Hosts keep Live Activity on, so its notes show.
        static let pluginStateLiveActivityHostIDs: [Host.ID] =
            DemoScreenshotMode.showsPluginStates ? [pluginStateHostID(3), pluginStateHostID(4)] : []

        private static func pluginStateHostID(_ index: Int) -> Host.ID {
            let byte = UInt8(index + 1)
            return UUID(
                uuid: (
                    0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x46, 0x66,
                    0x86, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, byte
                ))
        }

        private static let pluginStateProfiles: [Host.ID: DemoHostProfile] = Dictionary(
            uniqueKeysWithValues: pluginStates.enumerated().map { index, state in
                (
                    pluginStateHostID(index),
                    DemoHostProfile(
                        snapshot: snapshot(agents: [], workspaces: []),
                        terminalOutputs: [:],
                        plugin: state.plugin)
                )
            })

        /// Host detail preflights reach the same invented Hosts as the
        /// Console, with credentials that never touch the Keychain.
        static let onboardingDependencies = HostOnboardingDependencies(
            connector: DemoPreflightConnector(),
            knownHosts: InMemoryKnownHostsStore(),
            credentials: HostCredentialsProvider(
                deviceKeys: DeviceKeyStore(secrets: VolatileSecretStore()),
                rsaKeys: RSAKeyStore(secrets: VolatileSecretStore()),
                secrets: VolatileSecretStore()))

        static func transport(for host: Host) throws -> any Transport {
            if let failure = connectFailures[host.id] { throw failure }
            guard let profile = profiles[host.id] else {
                throw TransportError.sshUnreachable(detail: "No demo profile for Host.")
            }
            return DemoScreenshotTransport(
                profile: profile, hostID: host.id, routeID: host.routes.last?.id)
        }

        /// Only with `DemoScreenshotMode.hostProblemsArgument`.
        static let problemHosts = [
            Host(
                id: stagingHostID,
                name: "Staging VPS",
                username: "deploy",
                routes: stagingRoutes),
            Host(
                id: piHostID,
                name: "Raspberry Pi",
                address: "pi.demo.invalid",
                username: "pi"),
            Host(
                id: miniHostID,
                name: "Mac mini",
                username: "developer",
                routes: [
                    HostRoute(address: "192.168.1.30"),
                    HostRoute(
                        address: "127.0.0.1", port: 2222, jumpAddress: "mini.demo.invalid"),
                ]),
        ]

        /// Staging's routes, each failing in its own way.
        private static let stagingRoutes = [
            HostRoute(address: "10.0.0.8"),
            HostRoute(address: "staging.demo.invalid", port: 2222),
        ]

        /// How each problem Host fails to connect: Staging keeps retrying,
        /// the Pi stops until the user acts.
        static let connectFailures: [Host.ID: TransportError] = [
            stagingHostID: .noRouteReached([
                RouteFailure(
                    route: "10.0.0.8", mayNameAnotherMachine: true, error: .timedOut,
                    routeID: stagingRoutes[0].id),
                RouteFailure(
                    route: "staging.demo.invalid:2222", mayNameAnotherMachine: false,
                    error: .sshUnreachable(detail: "Connection refused."),
                    routeID: stagingRoutes[1].id),
            ]),
            piHostID: .authenticationFailed,
        ]

        static let profiles = baseProfiles.merging(pluginStateProfiles) { base, _ in base }

        private static let baseProfiles: [Host.ID: DemoHostProfile] = [
            studioHostID: DemoHostProfile(
                snapshot: snapshot(
                    agents: [
                        agent(
                            paneID: "mobile:p1", status: .working,
                            workspaceID: "mobile", kind: "codex",
                            name: "ios-polish", title: "Polish the Attach experience",
                            cwd: "/workspace/heeler"),
                        agent(
                            paneID: "docs:p2", status: .idle,
                            workspaceID: "docs", kind: "claude",
                            name: "docs-review", title: "Refresh the setup guide",
                            cwd: "/workspace/product-docs"),
                        agent(
                            paneID: "mobile:p4", status: .done,
                            workspaceID: "mobile", kind: "gemini",
                            name: "accessibility", title: "Audit VoiceOver labels",
                            cwd: "/workspace/heeler"),
                    ],
                    workspaces: [
                        workspace(
                            id: "mobile", label: "iOS App", repo: "heeler",
                            isLinkedWorktree: true),
                        workspace(id: "docs", label: "Product Docs", repo: "docs-site"),
                    ] + (DemoScreenshotMode.showsWorkspaces ? [
                        workspace(
                            id: "heeler", label: "Heeler", repo: "heeler",
                            checkoutPath: "/source/heeler", number: 3),
                        WorkspaceInfo(
                            activeTabID: "", agentStatus: .unknown, focused: false,
                            label: "Design System", number: 4, paneCount: 0, tabCount: 0,
                            workspaceID: "design-system"),
                    ] : []),
                    shells: [
                        shell(
                            paneID: "mobile:p5", workspaceID: "mobile", tab: 2,
                            label: "landing", title: "npm run dev",
                            cwd: "/Users/developer/workspace/heeler/landing"),
                        shell(
                            paneID: "mobile:p6", workspaceID: "mobile", tab: 3,
                            title: "zsh", cwd: "/Users/developer/workspace/heeler"),
                    ] + (DemoScreenshotMode.showsWorkspaces ? [
                        shell(
                            paneID: "heeler:p1", workspaceID: "heeler", tab: 1,
                            label: "build", title: "zsh", cwd: "/source/heeler"),
                    ] : [])),
                terminalOutputs: [
                    "mobile:p1": DemoPiChatSample.terminalOutput(forPane: "mobile:p1") ?? terminalOutput,
                    "docs:p2": DemoPiChatSample.terminalOutput(forPane: "docs:p2") ?? terminalOutput,
                    "mobile:p4": terminalOutput,
                    "terminal:mobile:p5": devServerOutput,
                    "terminal:mobile:p6": shellPromptOutput,
                    "terminal:heeler:p1": shellPromptOutput,
                ]),
            buildHostID: DemoHostProfile(
                snapshot: snapshot(
                    agents: [
                        agent(
                            paneID: "checkout:p3", status: .blocked,
                            workspaceID: "checkout", kind: "claude",
                            name: "reviewer", title: "Checkout review",
                            cwd: "/workspace/storefront"),
                        agent(
                            paneID: "api:p7", status: .working,
                            workspaceID: "api", kind: "opencode",
                            name: "api-tests", title: "Harden webhook retries",
                            cwd: "/workspace/payments-api"),
                    ] + (DemoScreenshotMode.showsWorkspaces ? [
                        agent(
                            paneID: "checkout:p10", status: .blocked,
                            workspaceID: "checkout", kind: "claude",
                            name: "receipt-tests", title: "Verify receipt totals",
                            cwd: "/workspace/storefront"),
                    ] : []),
                    workspaces: [
                        workspace(id: "checkout", label: "Checkout", repo: "storefront"),
                        workspace(id: "api", label: "Payments API", repo: "payments-api"),
                    ],
                    shells: [
                        shell(
                            paneID: "api:p8", workspaceID: "api", tab: 2,
                            label: "logs", title: "tail -f webhooks.log",
                            cwd: "/var/log/payments"),
                        shell(
                            paneID: "api:p9", workspaceID: "api", tab: 3,
                            title: "htop", cwd: "/home/builder"),
                    ]),
                terminalOutputs: [
                    "checkout:p3": terminalOutput,
                    "api:p7": terminalOutput,
                    "terminal:api:p8": shellPromptOutput,
                    "terminal:api:p9": shellPromptOutput,
                ].merging(
                    DemoScreenshotMode.showsWorkspaces ? ["checkout:p10": receiptTestsOutput] : [:],
                    uniquingKeysWith: { current, _ in current })),
            miniHostID: DemoHostProfile(
                snapshot: snapshot(agents: [], workspaces: []),
                terminalOutputs: [:],
                snapshotFailure: .apiRejected(
                    code: "internal_error", message: "session snapshot unavailable")),
        ]

        static let terminalOutput = """
            \u{001B}[2J\u{001B}[H\u{001B}[1;36mHERDR  •  CLAUDE CODE\u{001B}[0m\r
            \r
            \u{001B}[1mCheckout flow review\u{001B}[0m\r
            \u{001B}[2mstorefront  •  checkout:p3\u{001B}[0m\r
            \r
            \u{001B}[32m●\u{001B}[0m Read CheckoutView.swift\r
              and PaymentCoordinator.swift\r
            \u{001B}[32m●\u{001B}[0m Ran CheckoutFlowTests\r
              \u{001B}[32m✓ 18 tests passed in 4.2s\u{001B}[0m\r
            \u{001B}[32m●\u{001B}[0m Preserved cart on payment retry\r
            \r
            Result:\r
              • cart survives retry\r
              • errors stay inline\r
              • no customer data is logged\r
            \r
            \u{001B}[33m────────────────────────────\u{001B}[0m\r
            \u{001B}[1;33m› Run the UI test before commit?\u{001B}[0m
            """

        static let receiptTestsOutput = """
            \u{001B}[2J\u{001B}[H\u{001B}[1;36mHERDR  •  CLAUDE CODE\u{001B}[0m\r
            \r
            \u{001B}[1mVerify receipt totals\u{001B}[0m\r
            \u{001B}[2mstorefront  •  checkout:p10\u{001B}[0m\r
            \r
            \u{001B}[32m✓\u{001B}[0m Receipt totals match the checkout total\r
            \u{001B}[32m✓\u{001B}[0m Discounts and tax are shown separately\r
            \r
            \u{001B}[1;33m› Include a refund example in the receipt tests?\u{001B}[0m
            """

        static let devServerOutput = """
            \u{001B}[2J\u{001B}[Hdeveloper@studio ~/workspace/heeler/landing % npm run dev\r
            \r
            \u{001B}[2m> heeler-landing@0.0.0 dev\u{001B}[0m\r
            \u{001B}[2m> astro dev\u{001B}[0m\r
            \r
            \u{001B}[32m astro  v5.14.1 ready in 412 ms\u{001B}[0m\r
            \r
            ┃ Local    http://localhost:4321/\r
            ┃ Network  use --host to expose\r
            \r
            \u{001B}[2m14:02:11 watching for file changes...\u{001B}[0m\r
            \u{001B}[2m14:02:38 [200] / 18ms\u{001B}[0m
            """

        static let shellPromptOutput = """
            \u{001B}[2J\u{001B}[H\u{001B}[32m➜\u{001B}[0m  \u{001B}[36m~\u{001B}[0m\u{0020}
            """

        static func makeDefaults() -> UserDefaults {
            let suiteName = "dev.bybee.heeler.demo-screenshots.\(UUID().uuidString)"
            return UserDefaults(suiteName: suiteName) ?? UserDefaults()
        }

        static let sidebarLayoutData = Data(
            #"{"v":1,"agent_panel_sort":"priority","sidebar":{"agents":{"rows":[[{"token":"workspace"}],[{"token":"terminal_title_stripped"}],[{"token":"agent"}]]}}}"#.utf8)

        @MainActor
        static func makeConsoleStore() -> ConsoleStore {
            let defaults = makeDefaults()
            // The demo's Hosts have no SSH for gh to run over, so the GitHub
            // tab starts off and the tab bar keeps its screenshot layout.
            defaults.set(false, forKey: GitHubSettings.enabledKey)
            return ConsoleStore(
                snapshotRetryDelay: .seconds(30),
                pins: PinnedAgentsStore(defaults: defaults),
                workspacePins: PinnedWorkspacesStore(defaults: defaults),
                workspaceGroups: ConsoleWorkspaceGroupStore(defaults: defaults),
                rowLayouts: AgentRowLayoutStore(defaults: defaults),
                composerButtons: ComposerButtonLayoutStore(defaults: defaults),
                usageSettings: AgentUsageSettings(defaults: defaults),
                gitHubSettings: GitHubSettings(defaults: defaults),
                makeSession: { host, subscriptions in
                    EventsSession(
                        subscriptions: subscriptions,
                        connect: { try transport(for: host) },
                        reconnectPolicy: ReconnectPolicy(
                            initialDelay: .seconds(30), multiplier: 1, maxDelay: .seconds(30)),
                        keepalive: nil)
                },
                // The demo's Hosts have no SSH for a preview to dial.
                connectPortPreview: nil)
        }

        private static func snapshot(
            agents: [AgentInfo], workspaces: [WorkspaceInfo],
            shells: [(pane: PaneInfo, tab: TabInfo)] = []
        ) -> SessionSnapshot {
            SessionSnapshot(
                agents: agents,
                layouts: Dictionary(grouping: agents, by: \.tabID).map { layout(tabID: $0.key, agents: $0.value) },
                panes: agents.map { agent in
                    PaneInfo(
                        agentStatus: agent.agentStatus,
                        focused: false,
                        paneID: agent.paneID,
                        revision: 1,
                        tabID: agent.tabID,
                        terminalID: agent.terminalID,
                        workspaceID: agent.workspaceID,
                        agent: agent.agent,
                        cwd: agent.cwd,
                        terminalTitleStripped: agent.terminalTitleStripped)
                } + shells.map(\.pane),
                protocolVersion: 17,
                tabs: shells.map(\.tab),
                version: "0.7.5-demo",
                workspaces: workspaces)
        }

        private static func layout(tabID: String, agents: [AgentInfo]) -> PaneLayoutSnapshot {
            let height = 40
            let width = 60
            return PaneLayoutSnapshot(
                area: PaneLayoutRect(height: height, width: width * agents.count, x: 0, y: 0),
                focusedPaneID: agents.first?.paneID ?? "",
                panes: agents.enumerated().map { index, agent in
                    PaneLayoutPane(
                        focused: index == 0, paneID: agent.paneID,
                        rect: PaneLayoutRect(height: height, width: width, x: index * width, y: 0))
                },
                splits: [], tabID: tabID, workspaceID: agents.first?.workspaceID ?? "", zoomed: false)
        }

        private static func agent(
            paneID: String,
            status: AgentStatus,
            workspaceID: String,
            kind: String,
            name: String,
            title: String,
            cwd: String
        ) -> AgentInfo {
            let sample = DemoScreenshotMode.showsPiChat ? DemoPiChatSample.identity(forPane: paneID) : nil
            return AgentInfo(
                agentStatus: status,
                focused: false,
                paneID: paneID,
                revision: 1,
                tabID: "\(workspaceID):t1",
                terminalID: "terminal:\(paneID)",
                workspaceID: workspaceID,
                agent: sample?.kind ?? kind,
                agentSession: DemoChatSample.session(forPane: paneID),
                cwd: cwd,
                name: sample?.name ?? name,
                terminalTitleStripped: sample?.title ?? title)
        }

        /// A plain shell pane alone in its own tab, as `tab.create` leaves it.
        private static func shell(
            paneID: String,
            workspaceID: String,
            tab: Int,
            label: String? = nil,
            title: String,
            cwd: String
        ) -> (pane: PaneInfo, tab: TabInfo) {
            let tabID = "\(workspaceID):t\(tab)"
            return (
                PaneInfo(
                    agentStatus: .unknown,
                    focused: false,
                    paneID: paneID,
                    revision: 1,
                    tabID: tabID,
                    terminalID: "terminal:\(paneID)",
                    workspaceID: workspaceID,
                    cwd: cwd,
                    foregroundCwd: cwd,
                    terminalTitleStripped: title),
                TabInfo(
                    agentStatus: .unknown,
                    focused: false,
                    label: label ?? String(tab),
                    number: tab,
                    paneCount: 1,
                    tabID: tabID,
                    workspaceID: workspaceID)
            )
        }

        private static func workspace(
            id: String,
            label: String,
            repo: String,
            isLinkedWorktree: Bool = false,
            checkoutPath: String? = nil,
            number: Int = 1
        ) -> WorkspaceInfo {
            let checkoutPath = checkoutPath ?? "/workspace/\(repo)"
            let repoRoot = isLinkedWorktree ? "/source/\(repo)" : checkoutPath
            return WorkspaceInfo(
                activeTabID: "\(id):t1",
                agentStatus: .unknown,
                focused: false,
                label: label,
                number: number,
                paneCount: 1,
                tabCount: 1,
                workspaceID: id,
                worktree: WorkspaceWorktreeInfo(
                    checkoutPath: checkoutPath,
                    isLinkedWorktree: isLinkedWorktree,
                    repoKey: "\(repoRoot)/.git",
                    repoName: repo,
                    repoRoot: repoRoot))
        }
    }

    struct DemoHostProfile: Sendable {
        let snapshot: SessionSnapshot
        let terminalOutputs: [String: String]
        /// Connects, then fails every snapshot: a Host out of sync.
        var snapshotFailure: TransportError?
        /// What `plugin.list` reports for the Heeler plugin.
        var plugin: Result<HeelerPluginInstallation?, TransportError> = .success(
            HeelerPluginInstallation(
                pluginRoot: DemoScreenshotFixture.pluginRoot,
                version: HeelerPluginCompatibility.bundled.description))
    }

    /// Preflight for screenshot Hosts: the Host detail's own connection,
    /// served like the Console's.
    private struct DemoPreflightConnector: TransportConnector {
        func connect(settings: SSHTransportSettings) async throws -> any Transport {
            guard
                let host = DemoScreenshotFixture.hosts.first(where: {
                    $0.answers(toAddress: settings.host)
                })
            else {
                throw TransportError.sshUnreachable(detail: "No demo Host at this address.")
            }
            return try DemoScreenshotFixture.transport(for: host)
        }
    }

    /// Each demo Host's plugin config files, shared by every connection to
    /// it and gone when the process ends.
    private actor DemoPluginFiles {
        static let shared = DemoPluginFiles()
        private var files: [String: Data] = [:]

        func read(_ name: String, hostID: Host.ID) -> Data? {
            files["\(hostID.uuidString)/\(name)"]
        }

        func write(_ data: Data, to name: String, hostID: Host.ID) {
            files["\(hostID.uuidString)/\(name)"] = data
        }
    }

    /// Invented Changes for screenshot mode, one Checkout per demo Agent
    /// directory. Each patch is git-diff text parsed by `GitProbe`. Counts
    /// and header totals are counted from those parsed lines, so the list
    /// and the diff stay in step.
    enum DemoChangesSample {
        private static let missingFileMessage = "No sample diff for this file."
        private static let missingDirectoryMessage = "No sample listing for this directory."
        private static let longReceiptLine =
            "let receiptFooter = \"A declined payment keeps the cart, the chosen "
            + "shipping method, and any applied store credit so the customer can "
            + "retry without starting over.\""

        private static let checkouts: [String: SampleCheckout] = {
            var samples: [String: SampleCheckout] = [:]
            for sample in [storefront(), paymentsAPI(), linkedWorktree(), productDocs()] {
                samples[sample.topLevel] = sample
            }
            return samples
        }()

        static func read(_ request: ChangesReadRequest) throws -> CheckoutChangesRead {
            guard let checkout = checkouts[request.directory] else {
                throw ChangesReadError.notAGitWorkingTree
            }
            return makeRead(checkout)
        }

        static func patch(_ request: FilePatchRequest) throws -> FilePatch {
            guard let checkout = checkout(topLevel: request.topLevel),
                let file = sampleFile(in: checkout, path: request.path)
            else {
                throw ChangesReadError.gitFailed(missingFileMessage)
            }
            return parsedPatch(for: file)
        }

        static func listUntrackedDirectory(
            _ request: UntrackedDirectoryRequest
        ) throws -> UntrackedDirectoryListing {
            guard let checkout = checkout(topLevel: request.topLevel),
                let directory = checkout.directories.first(where: {
                    Data($0.path.utf8) == request.directory
                })
            else {
                throw ChangesReadError.gitFailed(missingDirectoryMessage)
            }
            let entries = directory.children.map { child in
                ChangedFile(
                    path: Data(child.path.utf8), originalPath: nil, kind: .untracked, staging: nil)
            }.sorted { $0.path.lexicographicallyPrecedes($1.path) }
            return UntrackedDirectoryListing(
                entries: entries,
                total: entries.count,
                isTruncated: false,
                isSeparateRepository: false,
                limitNotice: nil)
        }

        /// The blocked reviewer Agent. One modified file carries the
        /// side-by-side screenshot shape.
        private static func storefront() -> SampleCheckout {
            SampleCheckout(
                topLevel: "/workspace/storefront",
                branch: "checkout-retry",
                commit: "4f1a9c2e8b7d6a5031e4f8c9b2a7d6e5f0c1b3a4",
                upstream: "origin/checkout-retry",
                ahead: 2,
                behind: 0,
                subject: "Keep the cart when a payment retry fails",
                committedAgo: 40 * 60,
                files: [
                    SampleFile(
                        path: "Resources/checkout-hero.png",
                        kind: .modified,
                        staging: .unstaged,
                        body: .binary),
                    SampleFile(
                        path: "Sources/Checkout/CartStore.swift",
                        kind: .modified,
                        staging: .unstaged,
                        body: .hunks([
                            hunk(9, 9, "func applyRetry()",
                                context("guard let saved = savedCart else { return }"),
                                removed("saved.clear()"),
                                added("items = saved.items"),
                                context("shipping = saved.shipping")),
                        ])),
                    SampleFile(
                        path: "Sources/Checkout/CheckoutView.swift",
                        kind: .modified,
                        staging: .both,
                        body: .hunks([
                            hunk(18, 18, "struct CheckoutView",
                                context("var cart: Cart"),
                                removed("Text(cart.totalText)"),
                                added("CartTotal(cart)"),
                                context("RetryBanner(cart: cart)")),
                        ])),
                    SampleFile(
                        path: "Sources/Checkout/PaymentCoordinator.swift",
                        kind: .modified,
                        staging: .unstaged,
                        body: .hunks([
                            hunk(12, 12, "func retryPayment()",
                                context("let cart = loadSavedCart()"),
                                removed("discardCart()"),
                                removed("clearShippingMethod()"),
                                removed("resetStoreCredit()"),
                                added("keepCartForRetry()"),
                                context("return cart")),
                            hunk(40, 38, "func showRetryBanner()",
                                added("showBanner(beside: cart.total)"),
                                added("rememberShippingMethod()"),
                                added(longReceiptLine, missingNewline: true)),
                        ])),
                    SampleFile(
                        path: "Sources/Checkout/PaymentSheet.swift",
                        originalPath: "Sources/Checkout/LegacyPaymentSheet.swift",
                        kind: .renamed,
                        staging: .staged,
                        body: .hunks([
                            hunk(8, 8, "struct PaymentSheet",
                                context("let title: String"),
                                removed("var showsLegacyTotal: Bool"),
                                added("var showsCartTotal: Bool"),
                                context("let currencyCode: String")),
                        ])),
                    SampleFile(
                        path: "Sources/Checkout/RetryBanner.swift",
                        kind: .added,
                        staging: .staged,
                        body: .hunks([
                            hunk(0, 1, "struct RetryBanner",
                                added("struct RetryBanner {"),
                                added("    let message: String"),
                                added("    var canRetry: Bool { !message.isEmpty }"),
                                added("}")),
                        ])),
                    SampleFile(
                        path: "Tests/CheckoutTests/CheckoutFlowTests.swift",
                        kind: .modified,
                        staging: .unstaged,
                        body: .hunks([
                            hunk(14, 14, "func testRetryKeepsItems()",
                                context("let cart = CartStore()"),
                                removed("cart.apply(.decline)"),
                                added("cart.apply(.retry)"),
                                context("check(cart.items.count == 2)")),
                        ])),
                    SampleFile(
                        path: "Tests/CheckoutTests/PaymentRetryTests.swift",
                        kind: .untracked,
                        body: .hunks([
                            hunk(0, 1, "func testDeclinedPaymentKeepsTheCart()",
                                added("func testDeclinedPaymentKeepsTheCart() {"),
                                added("    let cart = CartStore()"),
                                added("    cart.apply(.retry)"),
                                added("    check(cart.items.isEmpty == false)"),
                                added("}")),
                        ])),
                ],
                directories: [
                    SampleDirectory(
                        path: "Fixtures/receipts/",
                        children: [
                            SampleFile(
                                path: "Fixtures/receipts/sample-approved.txt",
                                kind: .untracked,
                                body: .hunks([
                                    hunk(0, 1, "approved receipt",
                                        added("status: approved"),
                                        added("cart: kept"),
                                        added("retry: allowed")),
                                ])),
                            SampleFile(
                                path: "Fixtures/receipts/sample-declined.txt",
                                kind: .untracked,
                                body: .hunks([
                                    hunk(0, 1, "declined receipt",
                                        added("status: declined"),
                                        added("cart: kept"),
                                        added("retry: offered")),
                                ])),
                        ]),
                ])
        }

        private static func paymentsAPI() -> SampleCheckout {
            SampleCheckout(
                topLevel: "/workspace/payments-api",
                branch: "webhook-retries",
                commit: "91ab34cd78ef12a0b6c5d4e3f2019abc8def7654",
                upstream: "origin/webhook-retries",
                ahead: 1,
                behind: 0,
                subject: "Retry a declined webhook without dropping the event",
                committedAgo: 2 * 60 * 60,
                files: [
                    SampleFile(
                        path: "Sources/Webhooks/EventLedger.swift",
                        kind: .added,
                        staging: .staged,
                        body: .hunks([
                            hunk(0, 1, "struct EventLedger",
                                added("struct EventLedger {"),
                                added("    var pending: [String] = []"),
                                added("    mutating func keep(_ event: String) { pending.append(event) }"),
                                added("}")),
                        ])),
                    SampleFile(
                        path: "Sources/Webhooks/RetryPolicy.swift",
                        kind: .modified,
                        staging: .unstaged,
                        body: .hunks([
                            hunk(6, 6, "func nextDelay(after attempt: Int)",
                                context("if attempt > 4 { return nil }"),
                                removed("return 1"),
                                added("return min(30, attempt * 2)"),
                                context("return nil")),
                        ])),
                    SampleFile(
                        path: "Tests/WebhookTests/RetryPolicyTests.swift",
                        kind: .untracked,
                        body: .hunks([
                            hunk(0, 1, "func testSecondAttemptWaitsLonger()",
                                added("func testSecondAttemptWaitsLonger() {"),
                                added("    check(RetryPolicy().nextDelay(after: 2) == 4)"),
                                added("}")),
                        ])),
                ])
        }

        /// Linked Worktree. The path is the one the demo fixture already uses.
        private static func linkedWorktree() -> SampleCheckout {
            SampleCheckout(
                topLevel: "/workspace/heeler",
                isLinkedWorktree: true,
                branch: "attach-polish",
                commit: "0a1b2c3d4e5f60718293a4b5c6d7e8f901234567",
                upstream: "origin/attach-polish",
                ahead: 3,
                behind: 1,
                subject: "Name the attach controls for spoken review",
                committedAgo: 3 * 60 * 60,
                files: [
                    SampleFile(
                        path: "Sources/Attach/AttachChrome.swift",
                        kind: .modified,
                        staging: .unstaged,
                        body: .hunks([
                            hunk(4, 4, "struct AttachChrome",
                                context("var title: String"),
                                removed("var subtitle: String"),
                                added("var spokenTitle: String"),
                                context("var isLive: Bool")),
                        ])),
                    SampleFile(
                        path: "Sources/Attach/SpokenLabels.swift",
                        kind: .modified,
                        staging: .unstaged,
                        body: .hunks([
                            hunk(2, 2, "func label(for control: AttachControl)",
                                context("switch control {"),
                                removed("case .send: return \"Send\""),
                                added("case .send: return \"Send message\""),
                                context("}")),
                        ])),
                ])
        }

        private static func productDocs() -> SampleCheckout {
            SampleCheckout(
                topLevel: "/workspace/product-docs",
                branch: "setup-guide",
                commit: "aabbccddeeff00112233445566778899abcdef01",
                upstream: "origin/setup-guide",
                ahead: 1,
                behind: 2,
                subject: "Rewrite the first-run setup steps",
                committedAgo: 26 * 60 * 60,
                files: [
                    SampleFile(
                        path: "guide/first-run.md",
                        kind: .modified,
                        staging: .unstaged,
                        body: .hunks([
                            hunk(3, 3, "First run",
                                context("Open the app and add a machine."),
                                removed("Paste a key into the terminal."),
                                added("Create a key on the device, then confirm the fingerprint."),
                                context("The machine stays reachable after the app closes.")),
                        ])),
                    SampleFile(
                        path: "guide/troubleshooting.md",
                        kind: .untracked,
                        body: .hunks([
                            hunk(0, 1, "When a connection stops",
                                added("# When a connection stops"),
                                added("Check the address, then try again."),
                                added("A refused connection leaves the previous notes on screen.")),
                        ])),
                ])
        }

        private static func makeRead(_ checkout: SampleCheckout) -> CheckoutChangesRead {
            let files = sortedForList(
                checkout.files.map(changedFile)
                    + checkout.directories.map { directory in
                        ChangedFile(
                            path: Data(directory.path.utf8), originalPath: nil,
                            kind: .untracked, staging: nil)
                    })
            return CheckoutChangesRead(
                changes: CheckoutChanges(
                    checkout: CheckoutLocation(
                        topLevel: Data(checkout.topLevel.utf8),
                        isLinkedWorktree: checkout.isLinkedWorktree,
                        displayPath: checkout.topLevel),
                    head: CheckoutHead(
                        branch: .named(checkout.branch),
                        commit: checkout.commit,
                        latestCommit: LatestCommit(
                            subject: checkout.subject,
                            committedAt: Date().addingTimeInterval(-checkout.committedAgo)),
                        upstream: CheckoutUpstream(
                            name: checkout.upstream,
                            state: .tracking(ahead: checkout.ahead, behind: checkout.behind))),
                    files: files,
                    totals: totals(for: files)),
                directoryPrefix: Data())
        }

        private static func changedFile(_ file: SampleFile) -> ChangedFile {
            ChangedFile(
                path: Data(file.path.utf8),
                originalPath: file.originalPath.map { Data($0.utf8) },
                kind: file.kind,
                staging: file.staging,
                lineCounts: lineCounts(kind: file.kind, patch: parsedPatch(for: file)))
        }

        private static func lineCounts(kind: ChangedFile.Kind, patch: FilePatch) -> LineCounts? {
            guard kind != .untracked else { return nil }
            if patch.files.contains(where: \.isBinary) { return .binary }
            var added = 0
            var removed = 0
            for diff in patch.files {
                for hunk in diff.hunks {
                    for line in hunk.lines {
                        switch line.kind {
                        case .added: added += 1
                        case .removed: removed += 1
                        case .context: break
                        }
                    }
                }
            }
            return .lines(added: added, removed: removed)
        }

        private static func totals(for files: [ChangedFile]) -> ChangesTotals {
            var totals = ChangesTotals()
            for file in files {
                if file.kind == .untracked {
                    totals.untrackedItems += 1
                } else {
                    totals.trackedFiles += 1
                }
                if case .lines(let added, let removed) = file.lineCounts {
                    totals.added += added
                    totals.removed += removed
                }
            }
            return totals
        }

        private static func sortedForList(_ files: [ChangedFile]) -> [ChangedFile] {
            files.sorted { lhs, rhs in
                let lhsConflicted = lhs.kind == .conflicted
                let rhsConflicted = rhs.kind == .conflicted
                if lhsConflicted != rhsConflicted { return lhsConflicted }
                return lhs.path.lexicographicallyPrecedes(rhs.path)
            }
        }

        private static func parsedPatch(for file: SampleFile) -> FilePatch {
            let text = patchLines(for: file).joined(separator: "\n") + "\n"
            return FilePatch(
                files: GitProbe.parsePatchFiles(Data(text.utf8), isTruncated: false),
                isTruncated: false)
        }

        private static func patchLines(for file: SampleFile) -> [String] {
            let oldHeader = file.originalPath ?? file.path
            var lines = ["diff --git a/\(oldHeader) b/\(file.path)"]
            switch file.body {
            case .binary:
                lines.append("index a1b2c3d..e4f5a6b 100644")
                lines.append("Binary files a/\(file.path) and b/\(file.path) differ")
            case .hunks(let hunks):
                if file.kind == .renamed, let original = file.originalPath {
                    lines.append("similarity index 86%")
                    lines.append("rename from \(original)")
                    lines.append("rename to \(file.path)")
                }
                if file.kind == .added || file.kind == .untracked {
                    lines.append("new file mode 100644")
                }
                lines.append("index a1b2c3d..e4f5a6b 100644")
                let oldBody: String? =
                    (file.kind == .added || file.kind == .untracked)
                    ? nil : (file.originalPath ?? file.path)
                let newBody: String? = file.kind == .deleted ? nil : file.path
                lines.append("--- \(prefixed(oldBody, prefix: "a"))")
                lines.append("+++ \(prefixed(newBody, prefix: "b"))")
                for hunk in hunks {
                    lines.append(contentsOf: hunkLines(hunk))
                }
            }
            return lines
        }

        private static func prefixed(_ path: String?, prefix: String) -> String {
            guard let path else { return "/dev/null" }
            return "\(prefix)/\(path)"
        }

        private static func hunkLines(_ hunk: SampleHunk) -> [String] {
            let oldCount = hunk.lines.filter { $0.kind != .added }.count
            let newCount = hunk.lines.filter { $0.kind != .removed }.count
            var lines = [
                "@@ -\(hunk.oldStart),\(oldCount) +\(hunk.newStart),\(newCount) @@ \(hunk.section)"
            ]
            for line in hunk.lines {
                let prefix =
                    switch line.kind {
                    case .context: " "
                    case .added: "+"
                    case .removed: "-"
                    }
                lines.append(prefix + line.text)
                if line.missingNewline {
                    lines.append("\\ No newline at end of file")
                }
            }
            return lines
        }

        private static func hunk(
            _ oldStart: Int, _ newStart: Int, _ section: String, _ lines: SampleLine...
        ) -> SampleHunk {
            SampleHunk(oldStart: oldStart, newStart: newStart, section: section, lines: lines)
        }

        private static func context(_ text: String) -> SampleLine {
            SampleLine(kind: .context, text: text)
        }

        private static func added(_ text: String, missingNewline: Bool = false) -> SampleLine {
            SampleLine(kind: .added, text: text, missingNewline: missingNewline)
        }

        private static func removed(_ text: String) -> SampleLine {
            SampleLine(kind: .removed, text: text)
        }

        private static func checkout(topLevel: Data) -> SampleCheckout? {
            checkouts.values.first { Data($0.topLevel.utf8) == topLevel }
        }

        private static func sampleFile(in checkout: SampleCheckout, path: Data) -> SampleFile? {
            if let file = checkout.files.first(where: { Data($0.path.utf8) == path }) {
                return file
            }
            for directory in checkout.directories {
                if let child = directory.children.first(where: { Data($0.path.utf8) == path }) {
                    return child
                }
            }
            return nil
        }

        private struct SampleCheckout: Sendable {
            var topLevel: String
            var isLinkedWorktree = false
            var branch: String
            var commit: String
            var upstream: String
            var ahead: Int
            var behind: Int
            var subject: String
            var committedAgo: TimeInterval
            var files: [SampleFile]
            var directories: [SampleDirectory] = []
        }

        private struct SampleDirectory: Sendable {
            var path: String
            var children: [SampleFile]
        }

        private struct SampleFile: Sendable {
            var path: String
            var originalPath: String? = nil
            var kind: ChangedFile.Kind
            var staging: ChangedFile.Staging? = nil
            var body: SampleBody
        }

        private enum SampleBody: Sendable {
            case hunks([SampleHunk])
            case binary
        }

        private struct SampleHunk: Sendable {
            var oldStart: Int
            var newStart: Int
            var section: String
            var lines: [SampleLine]
        }

        private struct SampleLine: Sendable {
            enum Kind: Equatable, Sendable {
                case context
                case added
                case removed
            }

            var kind: Kind
            var text: String
            var missingNewline = false
        }
    }

    /// Invented Usage for screenshot Hosts: both programs over 30 days that
    /// end today in the requested time zone, with Usage Limits that reset
    /// in the future so no demo window reads as expired. The build Host
    /// reports its own figures, so All Hosts visibly adds two Hosts up.
    ///
    /// Claude Code Accounts follow the demo Host's Account file, which the
    /// Accounts sheet edits in memory. The studio Host starts with the
    /// Default Account, `claude-2` and a `work` Account on an unmounted
    /// volume, and suggests two more; the build Host keeps one Account.
    enum DemoUsageSample {
        private struct Profile {
            let claudeDays: [Int]
            let codexDays: [Int]
            let agyDays: [Int]
            let ompDays: [Int]
            let piDays: [Int]
            let claudeModels: [String]
            let codexModels: [String]
            let agyModels: [String]
            let ompModels: [String]
            let piModels: [String]
            let claudeDirectories: [String]
            let codexDirectories: [String]
            let agyDirectories: [String]
            let ompDirectories: [String]
            let piDirectories: [String]
            let claudePercents: (Double, Double)
            let codexPercents: (Double, Double)
            let agyPercents: (Double, Double)
            let home: String
        }

        /// A Claude Code directory the demo Host holds, besides the
        /// Default Account's: its days and its own limits.
        private struct AccountProfile {
            let days: [Int]
            let percents: (Double, Double)
        }

        private static let studio = Profile(
            claudeDays: [
                41, 0, 0, 63, 72, 58, 80, 35, 0, 66, 91, 77, 84, 52, 12, 0, 70, 88, 95, 61,
                74, 30, 0, 82, 99, 76, 90, 68, 85, 47,
            ],
            codexDays: [
                12, 0, 0, 18, 25, 9, 31, 14, 0, 22, 27, 35, 19, 16, 4, 0, 26, 30, 21, 33,
                24, 8, 0, 29, 38, 27, 34, 22, 31, 17,
            ],
            agyDays: [
                8, 0, 0, 11, 15, 7, 19, 10, 0, 14, 18, 21, 13, 9, 3, 0, 16, 20, 14, 22,
                15, 6, 0, 18, 24, 17, 21, 14, 19, 12,
            ],
            ompDays: [
                10, 0, 0, 14, 19, 12, 23, 11, 0, 16, 22, 18, 20, 13, 5, 0, 18, 25, 21, 17,
                19, 9, 0, 22, 28, 20, 24, 16, 23, 15,
            ],
            piDays: [
                4, 0, 0, 6, 8, 5, 9, 4, 0, 7, 10, 8, 9, 6, 2, 0, 8, 11, 9, 7,
                8, 4, 0, 9, 12, 8, 10, 7, 9, 6,
            ],
            claudeModels: ["claude-opus-4-5", "claude-sonnet-4-5"],
            codexModels: ["gpt-5.3-codex"],
            agyModels: ["gemini-4-carbon-high", "gemini-4-hydrogen-medium"],
            ompModels: ["gpt-6-astra", "claude-sonnet-4-5"],
            piModels: ["claude-opus-4-5"],
            claudeDirectories: ["/Users/demo/src/storefront", "/Users/demo/src/payments-api"],
            codexDirectories: ["/Users/demo/src/payments-api", "/Users/demo/src/product-docs"],
            agyDirectories: ["/Users/demo/src/storefront", "/Users/demo/src/product-docs"],
            ompDirectories: ["/Users/demo/src/product-docs", "/Users/demo/src/storefront"],
            piDirectories: ["/Users/demo/src/storefront"],
            claudePercents: (34, 61), codexPercents: (22, 47), agyPercents: (18, 36),
            home: DemoChatSample.home)

        private static let build = Profile(
            claudeDays: [
                18, 22, 9, 25, 30, 14, 11, 20, 27, 52, 64, 38, 17, 9, 21, 26, 19, 23, 12, 8,
                24, 31, 46, 58, 33, 20, 15, 28, 22, 26,
            ],
            codexDays: [
                30, 41, 58, 47, 26, 19, 22, 35, 29, 24, 31, 27, 18, 33, 61, 72, 49, 30, 21, 25,
                28, 34, 26, 19, 23, 38, 55, 63, 42, 36,
            ],
            agyDays: [
                9, 12, 16, 14, 8, 6, 7, 11, 9, 8, 10, 9, 6, 11, 18, 22, 15, 9, 7, 8,
                9, 11, 8, 6, 7, 12, 17, 19, 13, 11,
            ],
            ompDays: [
                6, 9, 12, 11, 7, 5, 6, 9, 8, 7, 9, 8, 5, 10, 14, 16, 12, 8, 6, 7,
                8, 10, 7, 5, 6, 10, 14, 15, 11, 9,
            ],
            piDays: [
                3, 4, 6, 5, 3, 2, 3, 4, 3, 3, 4, 3, 2, 4, 6, 7, 5, 3, 2, 3,
                3, 4, 3, 2, 3, 4, 6, 7, 5, 4,
            ],
            claudeModels: ["claude-sonnet-4-5", "claude-haiku-4-5"],
            codexModels: ["gpt-5.3-codex", "gpt-5.2"],
            agyModels: ["gemini-4-carbon-high", "gemini-4-hydrogen-medium"],
            ompModels: ["gpt-6-astra"],
            piModels: ["claude-sonnet-4-5"],
            claudeDirectories: ["/home/builder/ci/infra", "/srv/builds/mobile"],
            codexDirectories: ["/home/builder/ci/api-gateway", "/srv/builds/mobile"],
            agyDirectories: ["/home/builder/ci/infra", "/srv/builds/mobile"],
            ompDirectories: ["/home/builder/ci/infra"],
            piDirectories: ["/srv/builds/mobile"],
            claudePercents: (48, 39), codexPercents: (26, 48), agyPercents: (31, 44),
            home: "/home/builder")

        /// The studio Host's other Claude Code directories. `claude-2` runs
        /// closer to its limits than the Default Account.
        private static let studioAccounts: [String: AccountProfile] = [
            "\(DemoChatSample.home)/.claude-2": AccountProfile(
                days: [
                    22, 0, 0, 31, 40, 18, 52, 26, 0, 35, 48, 41, 57, 29, 8, 0, 44, 61, 70, 38,
                    49, 17, 0, 55, 72, 50, 63, 41, 58, 33,
                ],
                percents: (84, 52)),
            "\(DemoChatSample.home)/.claude-team": AccountProfile(
                days: [
                    0, 0, 0, 0, 0, 0, 0, 10, 12, 9, 0, 0, 14, 18, 11, 0, 0, 16, 20, 13,
                    0, 0, 9, 15, 17, 12, 0, 0, 19, 14,
                ],
                percents: (21, 38)),
            "\(DemoChatSample.home)/.claude-work": AccountProfile(
                days: [
                    5, 0, 0, 6, 8, 4, 7, 3, 0, 6, 9, 5, 7, 4, 2, 0, 6, 8, 9, 5,
                    7, 3, 0, 8, 9, 6, 8, 5, 7, 4,
                ],
                percents: (9, 17)),
        ]

        /// What the studio Host's plugin suggests while the directories are
        /// neither added nor ignored.
        private static let studioSuggestions: [(directory: String, name: String, source: String)] = [
            ("\(DemoChatSample.home)/.claude-team", "claude-team", "agent"),
            ("\(DemoChatSample.home)/.claude-work", "claude-work", "home"),
        ]

        /// The studio Host's Account file before the user changes it; other
        /// demo Hosts start without one.
        static func initialAccountFile(for hostID: Host.ID) -> Data? {
            guard hostID == DemoScreenshotFixture.studioHostID else { return nil }
            let file: [String: Any] = [
                "version": 1,
                "claude": [
                    "defaultName": NSNull(),
                    "accounts": [
                        ["id": "c2d7a1f0", "directory": "\(DemoChatSample.home)/.claude-2", "name": "claude-2"],
                        ["id": "9be41c07", "directory": "/Volumes/T7/.claude", "name": "work"],
                    ],
                    "ignored": [String](),
                ],
            ]
            return try? JSONSerialization.data(withJSONObject: file)
        }

        /// The demo home's symbolic link, to the directory it resolves to.
        private static let homeLinks = [
            "\(DemoChatSample.home)/claude-shared": "\(DemoChatSample.home)/.claude-team",
        ]

        /// Plain folders the demo home holds beside Claude Code's.
        private static let homeFolders = ["Documents", "Projects"].map { "\(DemoChatSample.home)/\($0)" }

        /// `path` with a demo link in it replaced by its target, as a
        /// following stat sees it.
        private static func resolvingLinks(_ path: String) -> String {
            for (link, target) in homeLinks {
                if path == link { return target }
                if path.hasPrefix(link + "/") { return target + path.dropFirst(link.count) }
            }
            return path
        }

        /// The demo Host paths that hold Claude Code's files, for the check
        /// a chosen directory must pass, and the home folders the directory
        /// browser lists. A stat follows the home's link.
        static func accountFileStatus(atPath path: String) -> RemoteFileStatus? {
            let path = resolvingLinks(path)
            if homeFolders.contains(path) { return RemoteFileStatus(kind: .directory, size: nil) }
            for directory in studioAccounts.keys {
                if path == directory { return RemoteFileStatus(kind: .directory, size: nil) }
                if path == directory + "/projects" { return RemoteFileStatus(kind: .directory, size: nil) }
                if path == directory + "/.claude.json" { return RemoteFileStatus(kind: .regular, size: 2_048) }
            }
            return nil
        }

        /// The folders the Accounts directory browser finds in the demo
        /// home and in each Claude Code directory, added to what Chat's
        /// samples list there; nil leaves `chat` alone.
        static func accountListing(
            _ request: RemoteFileListingRequest, adding chat: RemoteFileListing?
        ) -> RemoteFileListing? {
            let directory = resolvingLinks(request.directory)
            var added: [RemoteFileEntry] = []
            if directory == DemoChatSample.home {
                let folders = studioAccounts.keys.map { ($0 as NSString).lastPathComponent }
                    + homeFolders.map { ($0 as NSString).lastPathComponent }
                added = folders.map { RemoteFileEntry(name: $0, status: RemoteFileStatus(kind: .directory, size: nil)) }
                    + homeLinks.keys.map {
                        RemoteFileEntry(
                            name: ($0 as NSString).lastPathComponent, status: RemoteFileStatus(kind: .symlink, size: nil))
                    }
            } else if studioAccounts[directory] != nil {
                added = [RemoteFileEntry(name: "projects", status: RemoteFileStatus(kind: .directory, size: nil))]
            } else if homeFolders.contains(directory) {
                return chat ?? RemoteFileListing(entries: [])
            }
            added = added.filter { request.kinds.isEmpty || request.kinds.contains($0.status.kind ?? .other) }
            guard !added.isEmpty else { return chat }
            let entries = ((chat?.entries ?? []) + added).sorted { $0.name < $1.name }
            return RemoteFileListing(entries: entries)
        }

        /// `accounts` nil reports as a plugin before Accounts would.
        static func report(
            timeZone identifier: String, claudeLimits: Bool, codexLimits: Bool = true,
            agyLimits: Bool = true, includesAgy: Bool = true, hostID: Host.ID? = nil,
            accounts: UsageAccountFile? = UsageAccountFile(), now: Date = Date()
        ) throws -> AgentUsageReport {
            let profile = hostID == DemoScreenshotFixture.buildHostID ? build : studio
            let isStudio = hostID == DemoScreenshotFixture.studioHostID
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: identifier) ?? .gmt
            let timestamp = ISO8601DateFormatter()
            func day(_ index: Int) -> String {
                let date = calendar.date(byAdding: .day, value: index - 29, to: now) ?? now
                let parts = calendar.dateComponents([.year, .month, .day], from: date)
                return String(
                    format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            }
            let limits: (String, [[String: Any]]) -> [String: Any] = { source, windows in
                [
                    "state": "ok", "source": source, "plan": "max",
                    "observedAt": timestamp.string(from: now.addingTimeInterval(-90)),
                    "windows": windows,
                ]
            }
            let window: (String, Int, Double, TimeInterval) -> [String: Any] = {
                id, minutes, percent, reset in
                [
                    "id": id, "durationMinutes": minutes, "usedPercent": percent,
                    "resetsAt": timestamp.string(from: now.addingTimeInterval(reset)),
                    "expired": false,
                ]
            }
            let claudeLimitsOf: ((Double, Double)) -> [String: Any] = { percents in
                claudeLimits
                    ? limits("service", [
                        window("fiveHour", 300, percents.0, 2 * 3_600),
                        window("sevenDay", 10_080, percents.1, 3 * 86_400),
                    ])
                    : ["state": "disabled"]
            }
            let claudeUnit = 9_500
            let claudeCost = 0.000_001_1
            let claudeUsage: ([Int]) -> [String: Any] = { totals in
                tokenUsage(
                    totals: totals, costPerToken: claudeCost, day: day, models: profile.claudeModels,
                    directories: profile.claudeDirectories)
            }
            let defaultTotals = profile.claudeDays.map { $0 * claudeUnit }
            var counted = [defaultTotals]
            var claude: [String: Any] = ["program": "claude", "usageLimits": claudeLimitsOf(profile.claudePercents)]
            if let accounts {
                let defaultDirectory = profile.home + "/.claude"
                var entries: [[String: Any]] = [[
                    "id": UsageAccountFile.defaultAccountID, "isDefault": true,
                    "name": accounts.defaultName.map { $0 as Any } ?? NSNull(),
                    "directory": defaultDirectory, "state": "ok",
                    "tokenUsage": claudeUsage(defaultTotals),
                    "usageLimits": claudeLimitsOf(profile.claudePercents),
                ]]
                var seen: Set<String> = [defaultDirectory]
                for account in accounts.accounts {
                    var entry: [String: Any] = [
                        "id": account.id, "isDefault": false, "name": account.name, "directory": account.directory,
                    ]
                    // The plugin compares real paths: the home's link is
                    // the directory it points to.
                    let resolved = resolvingLinks(account.directory)
                    let accountProfile = isStudio ? studioAccounts[resolved] : nil
                    if let accountProfile, !seen.contains(resolved) {
                        seen.insert(resolved)
                        let totals = accountProfile.days.map { $0 * claudeUnit }
                        counted.append(totals)
                        entry["state"] = "ok"
                        entry["tokenUsage"] = claudeUsage(totals)
                        entry["usageLimits"] = claudeLimitsOf(accountProfile.percents)
                    } else {
                        entry["state"] = accountProfile == nil ? "missing" : "duplicate"
                    }
                    entries.append(entry)
                }
                claude["accounts"] = entries
                claude["accountSuggestions"] = (isStudio ? studioSuggestions : []).filter { suggestion in
                    !seen.contains(suggestion.directory)
                        && !accounts.accounts.contains { $0.directory == suggestion.directory }
                        && !accounts.ignored.contains(suggestion.directory)
                }.map { ["directory": $0.directory, "name": $0.name, "source": $0.source] }
            }
            // The program's own Token Usage adds up its counted Accounts.
            claude["tokenUsage"] = claudeUsage(defaultTotals.indices.map { index in
                counted.reduce(0) { $0 + $1[index] }
            })
            let codex: [String: Any] = [
                "program": "codex",
                "usageLimits": limits("service", [
                    window("primary", 300, profile.codexPercents.0, 3 * 3_600),
                    window("secondary", 10_080, profile.codexPercents.1, 4 * 86_400),
                ]),
                "tokenUsage": tokenUsage(
                    totals: profile.codexDays.map { $0 * 7_000 }, costPerToken: 0.000_000_9, day: day,
                    models: profile.codexModels, directories: profile.codexDirectories),
            ]
            var programs: [[String: Any]] = [claude, codex]
            if includesAgy {
                let agyTokenUsage = tokenUsage(
                    totals: profile.agyDays.map { $0 * 6_000 }, costPerToken: 0.000_000_7, day: day,
                    models: profile.agyModels, directories: profile.agyDirectories)
                let agyUsageLimits: [String: Any] = agyLimits
                    ? [
                        "state": "ok", "source": "service",
                        "observedAt": timestamp.string(from: now.addingTimeInterval(-90)),
                        "windows": [
                            [
                                "id": "gemini_5h", "label": "Gemini · 5-hour", "group": "Gemini",
                                "durationMinutes": 300,
                                "usedPercent": profile.agyPercents.0,
                                "resetsAt": timestamp.string(from: now.addingTimeInterval(2.5 * 3_600)),
                                "expired": false,
                            ],
                            [
                                "id": "claude_weekly", "label": "Claude & GPT · Weekly", "group": "Claude & GPT",
                                "durationMinutes": 10_080,
                                "usedPercent": profile.agyPercents.1,
                                "resetsAt": timestamp.string(from: now.addingTimeInterval(5 * 86_400)),
                                "expired": false,
                            ],
                        ],
                    ]
                    : ["state": "disabled"]
                var agy: [String: Any] = [
                    "program": "agy",
                    "usageLimits": agyUsageLimits,
                    "tokenUsage": agyTokenUsage,
                ]
                if accounts != nil {
                    agy["accounts"] = [[
                        "id": UsageAccountFile.defaultAccountID, "isDefault": true,
                        "name": NSNull(), "directory": profile.home + "/.gemini/antigravity-cli",
                        "state": "ok", "tokenUsage": agyTokenUsage, "usageLimits": agyUsageLimits,
                    ]]
                    agy["accountSuggestions"] = [[String: Any]]()
                }
                programs.append(agy)
                let omp: [String: Any] = [
                    "program": "omp",
                    "displayName": "Oh My Pi",
                    "capabilities": ["tokenUsage": true, "accounts": false, "usageLimits": false],
                    "usageLimits": ["state": "disabled"],
                    "tokenUsage": tokenUsage(
                        totals: profile.ompDays.map { $0 * 6_500 }, costPerToken: 0.000_000_85, day: day,
                        models: profile.ompModels, directories: profile.ompDirectories),
                ]
                let pi: [String: Any] = [
                    "program": "pi",
                    "displayName": "Pi",
                    "capabilities": ["tokenUsage": true, "accounts": false, "usageLimits": false],
                    "usageLimits": ["state": "disabled"],
                    "tokenUsage": tokenUsage(
                        totals: profile.piDays.map { $0 * 5_000 }, costPerToken: 0.000_000_75, day: day,
                        models: profile.piModels, directories: profile.piDirectories),
                ]
                programs.append(omp)
                programs.append(pi)
            }
            let object: [String: Any] = [
                "version": 1, "runtime": "recorded",
                "generatedAt": timestamp.string(from: now),
                "timeZone": calendar.timeZone.identifier, "refreshing": false,
                "pricingVersion": day(29),
                "scan": [
                    "state": "complete", "coveredFrom": day(0),
                    "coveredThrough": timestamp.string(from: now.addingTimeInterval(-60)),
                    "skippedArchives": 0, "unreadableFiles": 0,
                ],
                "programs": programs,
            ]
            let decoded = try AgentUsageReport.decode(JSONSerialization.data(withJSONObject: object))
            return codexLimits ? decoded : decoded.hidingCodexLimits()
        }

        private static func tokenUsage(
            totals: [Int], costPerToken: Double, day: (Int) -> String, models: [String],
            directories: [String]
        ) -> [String: Any] {
            func tokens(_ total: Int) -> [String: Any] {
                let input = total / 20
                let output = total / 25
                let cacheRead = total * 4 / 5
                return [
                    "input": input, "cacheRead": cacheRead,
                    "cacheWrite": total - input - output - cacheRead, "output": output,
                    "reasoning": 0, "total": total,
                ]
            }
            func summary(_ total: Int) -> [String: Any] {
                [
                    "tokens": tokens(total), "estimatedCostUSD": Double(total) * costPerToken,
                    "unpricedTokens": 0,
                ]
            }
            let last30 = totals.reduce(0, +)
            let dailyParts = totals.enumerated().map { index, total in
                let first = total * [7, 6, 8, 5][index % 4] / 10
                return [first, total - first]
            }
            func parts(_ days: ArraySlice<[Int]>) -> [Int] {
                days.reduce([0, 0]) { [$0[0] + $1[0], $0[1] + $1[1]] }
            }
            func list(_ names: [String], key: String, _ shares: [Int]) -> [[String: Any]] {
                zip(names, shares).filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.map { name, total in
                    [
                        key: name, "totalTokens": total, "estimatedCostUSD": Double(total) * costPerToken,
                        "unpricedTokens": 0,
                    ]
                }
            }
            func period(_ total: Int, _ shares: [Int]) -> [String: Any] {
                var entry = summary(total)
                entry["models"] = list(models, key: "model", shares)
                entry["directories"] = list(directories, key: "path", shares)
                return entry
            }
            let monthParts = parts(dailyParts[...])
            func split(_ names: [String], key: String) -> [[String: Any]] {
                zip(names, monthParts).sorted { $0.1 > $1.1 }.map { name, total in
                    var entry = summary(total)
                    entry[key] = name
                    if key == "model" { entry["priced"] = true }
                    return entry
                }
            }
            return [
                "state": "ok",
                "totals": [
                    "today": period(totals[29], dailyParts[29]),
                    "last7Days": period(totals.suffix(7).reduce(0, +), parts(dailyParts.suffix(7))),
                    "last30Days": period(last30, monthParts),
                ],
                "daily": totals.enumerated().map { index, total in
                    var entry = period(total, dailyParts[index])
                    entry["date"] = day(index)
                    return entry
                },
                "models": split(models, key: "model"),
                "directories": split(directories, key: "path"),
            ]
        }
    }

    private enum DemoRepositoryImages {
        private struct Sample {
            let symbol: String
            let color: UIColor
        }

        private static let samples: [String: Sample] = [
            "/source/heeler/public/apple-touch-icon.png": Sample(symbol: "sparkles", color: .systemIndigo),
            "/source/heeler/docs/logo.png": Sample(symbol: "mountain.2.fill", color: .systemTeal),
            "/workspace/heeler/public/apple-touch-icon.png": Sample(symbol: "sparkles", color: .systemIndigo),
            "/workspace/storefront/public/apple-touch-icon.png": Sample(symbol: "bag.fill", color: .systemOrange),
        ]

        static func list(_ request: RemoteFileListingRequest) -> RemoteFileListing? {
            let prefix = request.directory + "/"
            let children = samples.keys.filter { $0.hasPrefix(prefix) }
                .map { $0.dropFirst(prefix.count).split(separator: "/") }
            guard !children.isEmpty else { return nil }
            let files = Set(children.filter { $0.count == 1 }.map { String($0[0]) }).sorted().map {
                RemoteFileEntry(name: $0, status: RemoteFileStatus(kind: .regular, size: 4_096))
            }
            let folders = Set(children.filter { $0.count > 1 }.map { String($0[0]) }).sorted().map {
                RemoteFileEntry(name: $0, status: RemoteFileStatus(kind: .directory, size: nil))
            }
            return RemoteFileListing(
                entries: (folders + files).filter { entry in
                    request.kinds.isEmpty || entry.status.kind.map(request.kinds.contains) == true
                })
        }

        @MainActor
        static func data(atPath path: String) -> Data? {
            guard let sample = samples[path] else { return nil }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            return UIGraphicsImageRenderer(size: CGSize(width: 48, height: 48), format: format).image { context in
                sample.color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 48, height: 48))
                UIImage(
                    systemName: sample.symbol,
                    withConfiguration: UIImage.SymbolConfiguration(weight: .semibold))?
                    .withTintColor(.white, renderingMode: .alwaysOriginal)
                    .draw(in: CGRect(x: 11, y: 11, width: 26, height: 26))
            }.pngData()
        }
    }

    private actor DemoScreenshotTransport: Transport {
        private let profile: DemoHostProfile
        private let hostID: Host.ID
        /// The demo always reaches a Host over its last route, so a Host
        /// with several shows a route other than the primary in use.
        nonisolated let routeID: UUID?
        private var isClosed = false
        private var eventContinuation: AsyncThrowingStream<HerdrEvent, any Error>.Continuation?
        /// Like the SSH transport, each target admits one live channel.
        private var terminalContinuations: [
            TerminalAttachTarget: AsyncThrowingStream<Data, any Error>.Continuation
        ] = [:]

        init(profile: DemoHostProfile, hostID: Host.ID, routeID: UUID?) {
            self.profile = profile
            self.hostID = hostID
            self.routeID = routeID
        }

        func ping() async throws -> ServerInfo {
            ServerInfo(version: profile.snapshot.version, protocolVersion: 17)
        }

        func listAgents() async throws -> [Agent] {
            profile.snapshot.agents.map(Agent.init)
        }

        func availableAgentKinds() async throws -> [SupportedAgentKind] {
            [.claude, .codex, .gemini, .opencode]
        }

        func readSidebarLayout() async throws -> Data? {
            DemoScreenshotFixture.sidebarLayoutData
        }

        func readFileSlice(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
            if range.path.hasSuffix("/.git/HEAD") {
                let head = Data("ref: refs/heads/main\n".utf8)
                return RemoteFileSlice(data: head, length: UInt64(head.count))
            }
            guard let data = await DemoRepositoryImages.data(atPath: range.path)
            else { return RemoteFileSlice(data: Data(), length: nil) }
            return RemoteFileSlice(data: Data(data.prefix(range.maxBytes)), length: UInt64(data.count))
        }

        func readHeelerPlugin() async throws -> HeelerPluginInstallation? {
            try profile.plugin.get()
        }

        func readAgentUsage(
            timeZone: String, claudeLimits: Bool, codexLimits: Bool = true,
            agyLimits: Bool = true, pluginRoot: String
        ) async throws -> AgentUsageReport {
            let version = try profile.plugin.get()?.parsedVersion
            var accounts: UsageAccountFile?
            if version.map(HeelerPluginFeature.claudeAccounts.isSupported) ?? true {
                let data = await usageAccountFileData()
                accounts = (try? UsageAccountFile.decode(data)) ?? UsageAccountFile()
            }
            let includesAgy = version.map(HeelerPluginFeature.antigravityUsage.isSupported) ?? true
            return try DemoUsageSample.report(
                timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits,
                agyLimits: agyLimits, includesAgy: includesAgy, hostID: hostID, accounts: accounts)
        }

        private func usageAccountFileData() async -> Data? {
            await DemoPluginFiles.shared.read(UsageAccountFile.fileName, hostID: hostID)
                ?? DemoUsageSample.initialAccountFile(for: hostID)
        }

        func readUsageAccountFile() async throws -> Data? {
            try requireEnabledPlugin()
            return await usageAccountFileData()
        }

        func replaceUsageAccountFile(_ contents: Data) async throws {
            try requireEnabledPlugin()
            await DemoPluginFiles.shared.write(contents, to: UsageAccountFile.fileName, hostID: hostID)
        }

        /// Plugin config files exist only where an enabled plugin would
        /// serve them, as the real registration probe requires.
        private func requireEnabledPlugin() throws {
            guard try profile.plugin.get()?.isEnabled == true else {
                throw NotificationRegistrationError.pluginNotInstalled
            }
        }

        func readNotificationRegistration() async throws -> Data? {
            try requireEnabledPlugin()
            return await DemoPluginFiles.shared.read("notifications.json", hostID: hostID)
        }

        func replaceNotificationRegistration(_ contents: Data) async throws {
            try requireEnabledPlugin()
            await DemoPluginFiles.shared.write(contents, to: "notifications.json", hostID: hostID)
        }

        func readNotificationConfig() async throws -> Data? {
            try requireEnabledPlugin()
            return await DemoPluginFiles.shared.read("notify.json", hostID: hostID)
        }

        func replaceNotificationConfig(_ contents: Data) async throws {
            try requireEnabledPlugin()
            await DemoPluginFiles.shared.write(contents, to: "notify.json", hostID: hostID)
        }

        func sessionSnapshot() async throws -> SessionSnapshot {
            if let failure = profile.snapshotFailure { throw failure }
            return profile.snapshot
        }

        func readPane(_ params: PaneReadParams) async throws -> PaneReadResult {
            let agent = profile.snapshot.agents.first(where: { $0.paneID == params.paneID })
            return PaneReadResult(
                format: .text,
                paneID: params.paneID,
                revision: 1,
                source: params.source,
                tabID: agent?.tabID ?? "demo:t1",
                text: "Ready.",
                truncated: false,
                workspaceID: agent?.workspaceID ?? "demo")
        }

        func readAgent(_ params: AgentReadParams) async throws -> PaneReadResult {
            let agent = profile.snapshot.agents.first(where: { $0.paneID == params.target })
            return PaneReadResult(
                format: params.format ?? .text,
                paneID: params.target,
                revision: 1,
                source: params.source,
                tabID: agent?.tabID ?? "demo:t1",
                text: (params.format == .ansi ? DemoChatSample.screen(forPane: params.target) : nil)
                    ?? profile.terminalOutputs[params.target]
                    ?? DemoScreenshotFixture.terminalOutput,
                truncated: false,
                workspaceID: agent?.workspaceID ?? "demo")
        }

        func promptAgent(_ params: AgentPromptParams) async throws -> Agent {
            guard let agent = profile.snapshot.agents.first(where: { $0.paneID == params.target })
            else {
                throw TransportError.malformedResponse("Demo profile has no matching Agent.")
            }
            return Agent(agent)
        }

        func sendAgentKeys(_ params: AgentSendKeysParams) async throws {}

        func startAgent(_ request: AgentLaunchRequest) async throws -> Agent {
            guard let first = profile.snapshot.agents.first else {
                throw TransportError.malformedResponse("Demo profile has no Agents.")
            }
            return Agent(first)
        }

        func startAgentInNewWorktree(
            _ request: AgentLaunchRequest, worktree: WorktreeSpec
        ) async throws -> Agent {
            try await startAgent(request)
        }

        func startAgentInNewWorkspace(
            _ request: AgentLaunchRequest, workspace: NewWorkspaceSpec
        ) async throws -> Agent {
            try await startAgent(request)
        }

        func closePane(_ params: PaneTarget) async throws {}
        func closeTab(_ params: TabTarget) async throws {}
        func focusAgent(_ target: AgentTarget) async throws {}
        func renameAgent(_ params: AgentRenameParams) async throws {}
        func renameWorkspace(_ params: WorkspaceRenameParams) async throws {}

        /// Screenshot Changes. Served in-process: no Host and no SSH.
        func readChanges(_ request: ChangesReadRequest) async throws -> CheckoutChangesRead {
            try DemoChangesSample.read(request)
        }

        func readFilePatch(_ request: FilePatchRequest) async throws -> FilePatch {
            try DemoChangesSample.patch(request)
        }

        func listUntrackedDirectory(
            _ request: UntrackedDirectoryRequest
        ) async throws -> UntrackedDirectoryListing {
            try DemoChangesSample.listUntrackedDirectory(request)
        }

        /// Screenshot Chat transcripts, served in-process like Changes.
        func hostHomeDirectory() async throws -> String {
            DemoChatSample.home
        }

        func fileStatus(atPath path: String) async throws -> RemoteFileStatus? {
            guard holdsAccountDirectories else {
                // Chat's sample transcripts sit in a `.claude` this Host's
                // report does not count either. Chat reads only the files
                // under its `projects/`, so the markers can be refused.
                let chatClaude = DemoChatSample.home + "/.claude"
                guard path != chatClaude + "/projects", path != chatClaude + "/.claude.json" else { return nil }
                return DemoChatSample.status(atPath: path)
            }
            return DemoUsageSample.accountFileStatus(atPath: path) ?? DemoChatSample.status(atPath: path)
        }

        func listFiles(_ request: RemoteFileListingRequest) async throws -> RemoteFileListing? {
            if let images = DemoRepositoryImages.list(request) { return images }
            let chat = DemoChatSample.list(request)
            return holdsAccountDirectories ? DemoUsageSample.accountListing(request, adding: chat) : chat
        }

        /// The demo's other Claude Code directories are the studio Host's,
        /// the only one whose report counts them.
        private var holdsAccountDirectories: Bool { hostID == DemoScreenshotFixture.studioHostID }

        func readHostFileRange(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
            DemoChatSample.read(range)
        }

        func queryOpenCode(_ query: OpenCodeQuery) async throws -> OpenCodeQueryResponse {
            DemoOpenCodeChatSample.response(query)
        }

        func agentInfo(_ target: AgentTarget) async throws -> Agent {
            guard let agent = profile.snapshot.agents.first(where: { $0.paneID == target.target })
            else {
                throw TransportError.malformedResponse("Demo profile has no matching Agent.")
            }
            return Agent(agent)
        }

        func subscribeToEvents(
            _ subscriptions: [EventSubscription]
        ) async throws -> HerdrEventStream {
            guard eventContinuation == nil else {
                throw TransportError.eventsChannelAlreadyOpen
            }
            let (events, continuation) = AsyncThrowingStream<HerdrEvent, any Error>.makeStream()
            eventContinuation = continuation
            return HerdrEventStream(events: events) { await self.endEvents() }
        }

        func attachTerminal(
            _ request: TerminalAttachRequest
        ) async throws -> TerminalAttachSession {
            let target = request.target
            guard terminalContinuations[target] == nil else {
                throw TransportError.terminalChannelAlreadyOpen
            }
            let (output, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
            let input = TerminalAttachInputQueue()
            terminalContinuations[target] = continuation
            continuation.yield(
                Data(
                    (profile.terminalOutputs[target.identifier]
                        ?? DemoScreenshotFixture.terminalOutput)
                        .utf8)
            )
            return TerminalAttachSession(output: { output }, input: input) {
                await self.endTerminal(target)
            }
        }

        var isConnected: Bool { !isClosed }

        func close() async throws {
            isClosed = true
            endEvents()
            for continuation in terminalContinuations.values {
                continuation.finish()
            }
            terminalContinuations.removeAll()
        }

        private func endEvents() {
            eventContinuation?.finish()
            eventContinuation = nil
        }

        private func endTerminal(_ target: TerminalAttachTarget) {
            terminalContinuations.removeValue(forKey: target)?.finish()
        }
    }

    private struct DemoPushRegistrationClient: PushRegistrationClient {
        let isAuthorized: Bool

        func authorizationStatus() async -> UNAuthorizationStatus {
            isAuthorized ? .authorized : .denied
        }

        func requestAuthorization() async throws -> Bool { isAuthorized }
        @MainActor func registerForRemoteNotifications() {}
    }

    private struct DemoModeBanner: View {
        let onAddYourHost: (() -> Void)?
        let onExitDemo: (() -> Void)?

        var body: some View {
            HStack(spacing: 10) {
                Label("Demo Mode", systemImage: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let onAddYourHost {
                    Button("Add Your Host", action: onAddYourHost)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.mini)
                        .accessibilityIdentifier("demo.banner.addHost")
                }
                if let onExitDemo {
                    Button("Exit Demo", action: onExitDemo)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.mini)
                        .accessibilityIdentifier("demo.banner.exit")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial)
            .overlay(alignment: .bottom) {
                Divider()
            }
        }
    }
