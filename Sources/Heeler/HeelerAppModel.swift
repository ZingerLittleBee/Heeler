import Observation
import SwiftUI
import UIKit
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore
import HeelerDomain

/// The stores every window shares, and the app-wide wiring between them.
///
/// On iPad each window is its own scene with its own `ContentView`, but there
/// is still one Host catalog, one set of Host connections, one Live Activity
/// per Host, and one app activity: building these per window would open every
/// connection once per window and let two coordinators fight over the same
/// Live Activity. So the composition root lives here, once per process, and a
/// window adds only what is genuinely its own — its navigation router and its
/// restored Agent.
///
/// App activity drives the events sessions' suspend/resume (spec #20): the
/// connections survive a backgrounding for the length of the grace period
/// (see AppActivityCoordinator), then are torn down deliberately. Every
/// return to the foreground re-activates them — and, for a connection the
/// app was still holding, re-proves it, because a link can die while the app
/// is away without anything having noticed (#142). The phase that feeds it
/// is the app's aggregate one, so backgrounding one window while another
/// stays on screen suspends nothing.
@MainActor
final class HeelerAppModel {
    let pushRegistration: PushRegistrationStore
    let sceneDirectory: AgentSceneDirectory
    let hostStore: HostStore
    let console: ConsoleStore
    /// Overlay Networks and their shared runtime (ADR 0021). The Console's
    /// session factory and Host onboarding reach the same runtime.
    let overlayNetworks: OverlayNetworkStore
    let notificationPreferences: NotificationPreferencesStore
    let terminalThemes: TerminalThemeSettings
    let terminalZoom: TerminalZoomSettings
    let terminalFonts: TerminalFontSettings
    let terminalEdgeDock: EdgeDockSettings
    let snippets: SnippetStore
    let appearance: AppAppearanceSettings
    let inputMode: AgentInputModeSettings
    let detailSurface: AgentDetailSurfaceSettings
    let relaySettings: NotificationRelaySettings
    /// The one microphone owner, since the audio session is per process,
    /// and its settings (ADR 0036).
    let voiceInput: VoiceInputSession
    let bannerStore: AgentNotificationBannerStore
    let liveActivities: HostLiveActivityCoordinator
    /// What a confirmed Host removal cleans up beyond the catalog (#414).
    let hostRemoval: HostRemovalDependencies
    let hostOnboarding: HostOnboardingDependencies
    /// Which Hosts hold an older Plugin or Helper than this app carries, and
    /// the updates that bring them up (ADR 0048).
    let hostUpdates: HostUpdatesStore
    let whatsNew = WhatsNewStore()
    let activity: AppActivityCoordinator

    private var isStarted = false
    private var observers: [AnyObject] = []
    private let liveActivityHosts: LiveActivityHostPublisher

    /// `hostStore`, `console`, and `activity` are injectable so a test can
    /// drive the activity wiring and observe that something consumed it:
    /// `AppModelActivityDriverTests` is what turns deleting the task that
    /// runs `ConsoleActivityDriver` red (#167). Defaults are the production
    /// values: `HostStore()` reads the real persisted catalog and the
    /// `ConsoleStore` reaches the real `sshSessionFactory()`, keeps Chat's
    /// cache and the GitHub lists on disk, and writes the widgets' Usage
    /// snapshot.
    init(
        pushRegistration: PushRegistrationStore,
        sceneDirectory: AgentSceneDirectory,
        hostStore: HostStore = HostStore(),
        console: ConsoleStore = ConsoleStore(
            workspaceMemory: ConsoleWorkspaceMemory(defaults: .standard),
            bookmarks: BookmarkedConversationStore(defaults: .standard),
            followRecords: ChatFollowRecordStore(defaults: .standard),
            chatCache: FileChatTranscriptCache(), hostFileCache: HostFileCache(),
            usageWidgets: AgentUsageWidgetPublisher(),
            gitHubCache: FileGitHubListCache(),
            coreHostMemory: HerdrCoreHostMemory(
                defaults: .standard,
                saveDebounce: HerdrCoreHostMemory.defaultSaveDebounce),
            harnessEdits: HarnessConfigEditStore(defaults: .standard),
            doneConversations: ResumeDoneStore(defaults: .standard),
            pendingTitleRenames: PendingAgentTitleRenameStore(defaults: .standard),
            unsentText: UnsentTextStore(file: UnsentTextStore.defaultFile)),
        overlayNetworks: OverlayNetworkStore = OverlayNetworkStore(),
        activity: AppActivityCoordinator = AppActivityCoordinator(),
        liveActivityHosts: LiveActivityHostPublisher = LiveActivityHostPublisher(),
        protectedDataNotificationCenter: NotificationCenter = .default
    ) {
        self.pushRegistration = pushRegistration
        self.sceneDirectory = sceneDirectory
        self.hostStore = hostStore
        self.console = console
        self.overlayNetworks = overlayNetworks
        self.activity = activity
        self.liveActivityHosts = liveActivityHosts
        terminalThemes = TerminalThemeSettings()
        terminalZoom = TerminalZoomSettings()
        terminalFonts = TerminalFontSettings()
        terminalEdgeDock = EdgeDockSettings()
        snippets = SnippetStore()
        appearance = AppAppearanceSettings()
        inputMode = AgentInputModeSettings()
        detailSurface = AgentDetailSurfaceSettings()
        let relaySettings = NotificationRelaySettings()
        self.relaySettings = relaySettings
        voiceInput = VoiceInputSession(settings: VoiceInputSettings())
        // Preference reads/writes borrow the Console's live per-Host SSH
        // connections (#75); the token comes from push bootstrap (#71), and
        // the custom relay URL (#76) rides along into each Host's notify.json.
        // One gate for every registration-file write: Hosts on several herdr
        // sessions of one remote user share that file (#412).
        let registrationGate = GitExecGate()
        let notificationPreferences = NotificationPreferencesStore(
            transports: console,
            deviceToken: { [weak pushRegistration] in pushRegistration?.deviceToken },
            relayBaseURL: { [weak relaySettings] in relaySettings?.relayURL },
            ceremony: NotificationRegistrationCeremony(gate: registrationGate),
            choices: NotificationChoices(defaults: .standard))
        self.notificationPreferences = notificationPreferences
        notificationPreferences.followSeenMarks(of: console)
        let refreshHelperMachine: @MainActor @Sendable (HostMachine.ID, HostHelperReading?) -> Void = {
            [weak hostStore, weak console, weak notificationPreferences] machine, reading in
            let affectedIDs = (hostStore?.hosts ?? [])
                .filter { HostMachine.Connection($0) == machine && $0.serverKind.usesHostHelper }
                .map(\.id)
            Task {
                if let reading {
                    await console?.noteHostHelperReading(reading, for: machine)
                } else {
                    await console?.invalidateHostIntegrationCachesNow(for: machine)
                }
                guard !affectedIDs.isEmpty else { return }
                await notificationPreferences?.refresh(affectedIDs)
            }
        }
        var hostUpdatesWork = HostUpdatesStore.Work.app(
            console: console,
            helperDidChange: refreshHelperMachine)
        let baseUpdatePlugin = hostUpdatesWork.updatePlugin
        hostUpdatesWork.updatePlugin = { [weak console] host in
            let outcome = await baseUpdatePlugin(host)
            await console?.invalidatePluginCacheNow(for: host.id)
            return outcome
        }
        let hostUpdates = HostUpdatesStore(
            hosts: { [weak hostStore] in hostStore?.hosts ?? [] },
            isReachable: { [weak console] in console?.canReachNotificationFiles($0) == true },
            work: hostUpdatesWork,
            yieldBeforePublish: { [weak console] in
                await console?.yieldToActiveAgentListScroll()
            })
        self.hostUpdates = hostUpdates
        notificationPreferences.onHostHelperRead = { [weak hostUpdates] id, reading in
            hostUpdates?.noteHelper(reading, for: id)
        }
        hostOnboarding = HostOnboardingDependencies(
            hostHelperDidChange: { [weak hostUpdates] machine, reading in
                hostUpdates?.helperDidChange(on: machine, reading: reading)
                refreshHelperMachine(machine, reading)
            },
            harnessEdits: console.harnessEdits,
            noteWindowsCore: { [weak console] in console?.noteWindowsCore(on: $0) },
            retryFailedHost: { [weak console] id in
                guard let console, case .failed = console.hostStatuses[id] else { return }
                Task { await console.retryHost(id) }
            },
            coreKernel: { [weak console] in console?.hostCoreKernels[$0] },
            noteTmuxPaths: { [weak hostStore] id, paths in try? hostStore?.noteTmuxPaths(paths, for: id) },
            notePlugin: { [weak console, weak hostUpdates] id, status in
                console?.notePluginStatus(status, for: id)
                hostUpdates?.notePlugin(status, for: id)
            },
            invalidatePluginCache: { [weak console] id in
                console?.invalidatePluginCache(for: id)
            },
            noteRexSocket: { [weak hostStore] id, socket in try? hostStore?.noteRexSocket(socket, for: id) },
            borrowHostHelperConnection: { [weak console] host in
                await console?.liveHostHelperConnection(
                    for: HostMachine.Connection(host), preferring: host.id)
            },
            borrowDetectionConnection: { [weak console] host in
                await console?.liveDetectionConnection(
                    for: HostMachine.Connection(host), preferring: host.id)
            })
        // The in-app foreground banner (#77): presented-Agent suppression
        // reads the key window's Agent at fire time; the preference gate
        // reads the device's opt-in for Rex and the Host's confirmed notify
        // flags for remote delivery.
        let bannerStore = AgentNotificationBannerStore(
            presentedAgent: { [weak sceneDirectory] in sceneDirectory?.keyScenePresentedAgent },
            triggers: { [weak notificationPreferences] in
                notificationPreferences?.confirmedTriggers(for: $0) ?? notificationPreferences?.rexBannerTriggers(for: $0)
            },
            isSoundEnabled: { [weak notificationPreferences] in
                notificationPreferences?.choices?.bannerSound ?? true
            },
            rexRecipient: { [weak console] in console?.rexBannerRecipient(for: $0) },
            verifyRexRecipient: { [weak console] id, captured in
                await console?.verifyRexBannerRecipient(captured, for: id) == true
            },
            bannerStatus: { [weak console] agent in
                console?.bannerStatus(for: agent) ?? AgentBannerStatus(status: agent.agent.status)
            })
        self.bannerStore = bannerStore
        notificationPreferences.onRexBannersChanged = { [weak console, weak bannerStore] id in
            guard let console else { return }
            bannerStore?.rexPreferencesDidChange(for: id, agents: console.agents)
        }
        // One Live Activity per Host: the Console Agent list is the source
        // of truth while foregrounded; the plugin takes over over APNs
        // after the app suspends. Fail closed on a missing opt-in, key, or
        // device token — the same gates the registration write uses.
        let liveActivities = HostLiveActivityCoordinator(
            controller: ActivityKitLiveActivityController(),
            preferences: LiveActivityPreferences(),
            transports: console,
            // Live Activity writes know a Host by id; its herdr session
            // scopes which registration entry is its own (#412).
            ceremony: NotificationRegistrationCeremony(
                gate: registrationGate,
                hostSession: { [weak hostStore] id in
                    hostStore?.hosts.first(where: { $0.id == id })?.notificationSession
                }),
            deviceToken: { [weak pushRegistration] in pushRegistration?.deviceToken },
            knownHostIDs: { [weak hostStore] in Set(hostStore?.hosts.map(\.id) ?? []) },
            hostDisplayName: { [weak hostStore] id in
                hostStore?.hosts.first(where: { $0.id == id })?.displayName ?? ""
            },
            isAwaitingSnapshot: { [weak console] id in
                console?.hostsAwaitingSnapshot.contains(id) ?? true
            },
            connectionStatus: { [weak console] id in
                console?.hostStatuses[id]
            },
            supportsHost: { [weak hostStore] id in
                hostStore?.supportsLiveActivities(for: id) ?? false
            },
            registrationGate: { [weak hostStore, weak notificationPreferences] id in
                switch hostStore?.hosts.first(where: { $0.id == id })?.serverKind {
                case .herdrCore, .tmux, .rex:
                    return notificationPreferences?.liveActivityGate(forCoreHost: id) ?? .unknown
                case .herdrTUI, .unconfirmed, nil:
                    return .open
                }
            },
            pinnedPaneIDs: { [weak console] id in
                console?.pins.pinnedPaneIDs(for: id) ?? []
            },
            rowLayout: { [weak console] id in console?.liveActivityRowLayout(for: id) })
        self.liveActivities = liveActivities
        hostRemoval = HostRemovalDependencies.app(
            console: console, notificationPreferences: notificationPreferences,
            liveActivities: liveActivities)
        // A Live Activity write that found no entry stays dirty; a fresh
        // registration is its cue to retry.
        notificationPreferences.onRegistered = { [weak liveActivities] _ in
            liveActivities?.connectionsDidChange()
        }
        // A window can render before start() runs. Publish the configured
        // Hosts and begin loading saved Chats before that first render;
        // connections still wait for start() to resume the Console.
        console.setHosts(hostStore.hosts, hostsOutOfSight: hostStore.hostsOutOfSight)
        // A connection that resolved a tmux Host's paths again has the catalog
        // keep them (ADR 0044). A catalog that cannot be written asks again.
        console.onTmuxPathsResolved = { [weak hostStore] id, paths in
            try? hostStore?.noteTmuxPaths(paths, for: id)
        }
        if !hostStore.isCatalogUnavailable {
            liveActivityHosts.publish(hostStore.hosts)
        }
        // If this process started before first unlock, reload the Host catalog
        // as soon as protected data becomes available so a background launch
        // never keeps an empty catalog in memory.
        observers.append(
            NotificationObserverToken(
                center: protectedDataNotificationCenter,
                name: UIApplication.protectedDataDidBecomeAvailableNotification
            ) { [weak self] _ in
                self?.protectedDataDidBecomeAvailable()
            }
        )
        observers.append(
            NotificationObserverToken(
                name: SSHCertificateProfileStore.certificateDidChangeNotification,
                object: SSHCertificateProfileStore.shared
            ) { [weak console] userInfo in
                guard let console else { return }
                let profileID = userInfo["profileID"]
                Task { await console.retryHostsWithRenewedCertificates(profileID: profileID) }
            }
        )
    }

    private func protectedDataDidBecomeAvailable() {
        SSHCertificateProfileStore.shared.reloadIfAwaitingProtectedData()
        whatsNew.reloadIfAwaitingProtectedData()
        console.reloadIfAwaitingProtectedData()
        liveActivities.reloadIfAwaitingProtectedData()
        notificationPreferences.choices?.reloadIfAwaitingProtectedData()
        guard hostStore.reloadIfAwaitingProtectedData() else { return }
        if !hostStore.isCatalogUnavailable {
            liveActivityHosts.publish(hostStore.hosts)
        }
        console.setHosts(hostStore.hosts, hostsOutOfSight: hostStore.hostsOutOfSight)
        if isStarted {
            notificationPreferences.setHosts(hostStore.hosts, rexKernels: console.hostCoreKernels)
            applyNotificationChoices()
            liveActivities.layoutsDidChange()
            hostUpdates.catalogDidChange()
            overlayNetworks.prewarmForLaunch(hosts: hostStore.hosts)
        }
    }

    var terminal: TerminalSettings {
        TerminalSettings(
            themes: terminalThemes, zoom: terminalZoom, fonts: terminalFonts,
            snippets: snippets, edgeDock: terminalEdgeDock)
    }

    /// Starts the app-wide work exactly once, however many windows ask. Every
    /// window calls this as it appears; only the first call does anything.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        protectedDataDidBecomeAvailable()

        // The banner store diffs the Agent list for foreground Blocked/Done
        // transitions (#77); both it and the Live Activities take the
        // current list as their baseline before the Hosts connect.
        bannerStore.setRexForeground(UIApplication.shared.applicationState == .active, agents: console.agents)
        bannerStore.agentsDidChange(console.agents)
        liveActivities.agentsDidChange(console.agents)

        overlayNetworks.prewarmForLaunch(hosts: hostStore.hosts)
        Task {
            notificationPreferences.setHosts(hostStore.hosts, rexKernels: console.hostCoreKernels)
            applyNotificationChoices()
            await console.resume()
        }
        // Only a real suspension moves the connections: a backgrounding the
        // grace period absorbed emits no `.suspended`, so a quick trip out of
        // the app leaves the events sessions and Attach terminals untouched.
        // Driven off the coordinator's event stream rather than an observation
        // of its phase — the suspension happens while the app is in the
        // background and rendering nothing, and a consumer that only compares
        // the value it last saw misses both that edge and the resume behind
        // it (#142). The stream has one consumer for the life of the process.
        // Overlay nodes stop with the connections they carried. After the
        // Console resumes, pending browser sign-ins also resume, even when
        // no Host has been added to bring their nodes back up with a dial.
        let overlayNetworks = overlayNetworks
        // A Host keeps the route its connections hold, so one that settled on
        // an Overlay Network or a Jump Host is looked at again when a direct
        // route may have come into reach: on a foreground return, and when
        // the device's network changes (ADR 0058).
        let routeUpgrader = HostRouteUpgrader(
            machines: { [hostStore] in hostStore.machines },
            isConnected: { [console] id in console.hostStatuses[id] == .connected },
            probe: ConsoleStore.sshRouteProbe(),
            redial: { [console] id in await console.retryHost(id) })
        Task {
            await ConsoleActivityDriver(
                activity: activity,
                console: console,
                afterSuspend: { await overlayNetworks.suspend() },
                afterResume: { await overlayNetworks.resumeBrowserSignInAfterActivation() },
                checkRoutes: { await routeUpgrader.check() }
            ).run()
        }
        Task { [console, overlayNetworks] in
            var settleTask: Task<Void, Never>?
            var wasUnsatisfied = false
            for await signature in NetworkPathChanges.stream() {
                settleTask?.cancel()
                settleTask = nil
                guard signature.isSatisfied else {
                    wasUnsatisfied = true
                    await console.networkPathDidChange(isSatisfied: false)
                    continue
                }
                let returningOnline = wasUnsatisfied
                wasUnsatisfied = false
                let defaultInterface = signature.defaultInterface
                settleTask = Task {
                    if !returningOnline {
                        do { try await Task.sleep(for: Self.networkPathSettleDelay) } catch { return }
                    }
                    guard !Task.isCancelled else { return }
                    await overlayNetworks.handleNetworkPathChange(defaultInterface: defaultInterface)
                    guard !Task.isCancelled else { return }
                    async let revalidation: Void = console.networkPathDidChange(isSatisfied: true)
                    async let upgrade: Void = routeUpgrader.check()
                    _ = await (revalidation, upgrade)
                }
            }
            settleTask?.cancel()
        }
        observers.append(
            NotificationObserverToken(name: UIApplication.didReceiveMemoryWarningNotification) { [weak self] _ in
                self?.console.handleMemoryWarning()
                self?.overlayNetworks.handleMemoryWarning()
            }
        )
        observers.append(
            NotificationObserverToken(name: UIApplication.willEnterForegroundNotification) { [weak self] _ in
                guard let self else { return }
                self.console.prepareForForegroundActivation()
                self.overlayNetworks.wakeForForeground(defaultInterface: NetworkPathChanges.currentDefaultInterface)
            }
        )
        Task {
            await Task.yield()
            await pushRegistration.refresh()
        }
        Task.detached(priority: .utility) {
            await Task.yield()
            NotificationKeyStore.appShared.refreshMirror()
        }
        Task {
            await Task.yield()
            liveActivities.start()
        }

        observeStores()
        let initiallyReachable = hostStore.hosts.map(\.id).filter(console.canReachNotificationFiles)
        if !initiallyReachable.isEmpty {
            Task { await hostUpdates.hostsDidConnect(initiallyReachable) }
        }
        Task { await hostUpdates.decidePrompt() }
        sceneDirectory.observeDisconnects { [console] sceneID in
            console.sceneDidEnd(sceneID)
        }
    }

    /// Coalesces rapid `NWPathMonitor` bursts during a Wi-Fi / cellular
    /// transition without adding a full second of idle wait before probing.
    static let networkPathSettleDelay: Duration = .milliseconds(75)

    /// The app's aggregate scene phase: active while any window is.
    func scenePhaseDidChange(_ phase: ScenePhase) {
        bannerStore.setRexForeground(phase == .active, agents: console.agents)
        switch phase {
        case .active:
            HostLatencySampleStore.shared.didBecomeActive()
            protectedDataDidBecomeAvailable()
            SSHCertificateProfileStore.shared.refreshForForeground()
            console.prepareForForegroundActivation()
            overlayNetworks.wakeForForeground(defaultInterface: NetworkPathChanges.currentDefaultInterface)
            activity.didBecomeActive()
            // Re-probes notification permission on every return, grace
            // period or not: the user may have flipped it in the Settings
            // app while we were backgrounded.
            Task { await pushRegistration.refresh() }
        case .inactive:
            console.saveUnsentText()
        case .background:
            HostLatencySampleStore.shared.didEnterBackground()
            console.saveUnsentText()
            console.flushPendingAgentCloseForBackground()
            console.flushCoreHostMemory()
            console.cancelForegroundActivationPreparation()
            activity.didEnterBackground()
            // Heeler has no audio background mode; what was heard is sent.
            voiceInput.stopRecording()
            Task { await scheduleUsageRefresh() }
        default:
            break
        }
    }

    /// The Usage widgets' app refresh task: reads the Hosts whose figures
    /// went stale and asks for the next run.
    func refreshUsageInBackground() async {
        protectedDataDidBecomeAvailable()
        guard await scheduleUsageRefresh(), let publisher = console.usageWidgets else { return }
        await AgentUsageBackgroundRefresh.live().run(
            hosts: hostStore.integratedHosts, publisher: publisher, isUsageEnabled: { console.isUsageEnabled })
    }

    /// Asks for a background Usage read while Usage is on and a widget is installed,
    /// and withdraws the request once none is.
    @discardableResult
    private func scheduleUsageRefresh() async -> Bool {
        guard !hostStore.isCatalogUnavailable else { return false }
        guard console.isUsageEnabled, let publisher = console.usageWidgets, !hostStore.integratedHosts.isEmpty,
            await publisher.widgetsInstalled()
        else {
            AgentUsageBackgroundRefresh.cancel()
            return false
        }
        AgentUsageBackgroundRefresh.schedule()
        return true
    }

    /// Store-to-store wiring that used to hang off the single window's view.
    /// Observed here instead, so it runs once rather than once per window,
    /// and keeps running while no window is rendering.
    private func observeStores() {
        let hostStore = self.hostStore
        let console = self.console
        let activity = self.activity
        let pushRegistration = self.pushRegistration
        let notificationPreferences = self.notificationPreferences
        let hostUpdates = self.hostUpdates

        observe({ hostStore.hosts }) { [weak self] hosts in
            guard let self else { return }
            if !hostStore.isCatalogUnavailable {
                liveActivityHosts.publish(hosts)
            }
            console.setHosts(hosts, hostsOutOfSight: hostStore.hostsOutOfSight)
            notificationPreferences.setHosts(hosts, rexKernels: console.hostCoreKernels)
            applyNotificationChoices()
            liveActivities.layoutsDidChange()
            hostUpdates.catalogDidChange()
        }
        observeChange({ Set(hostStore.hosts.map(\.id).filter(console.canReachNotificationFiles)) }) { old, new in
            let arrived = new.subtracting(old)
            if arrived.isEmpty {
                if console.isAgentListScrollActive {
                    Task {
                        await console.yieldToActiveAgentListScroll()
                        hostUpdates.reachabilityDidChange()
                    }
                } else {
                    hostUpdates.reachabilityDidChange()
                }
                return
            }
            Task {
                for id in arrived {
                    await console.yieldToForegroundChatLoad(on: id)
                }
                try? await Task.sleep(for: Self.hostUpdatesConnectSettleDelay)
                await console.yieldToActiveAgentListScroll()
                hostUpdates.reachabilityDidChange()
                let reachable = arrived.filter { console.canReachNotificationFiles($0) }
                guard !reachable.isEmpty else { return }
                await hostUpdates.hostsDidConnect(Array(reachable))
            }
        }
        observe({ console.hostCoreKernels }) { kernels in
            notificationPreferences.updateRexBannerHosts(hostStore.hosts, kernels: kernels)
        }
        observeChange({ notificationPreferences.choices?.revision }) { [weak self] _, _ in
            guard let self, isStarted else { return }
            applyNotificationChoices()
            let reachable = hostStore.hosts.map(\.id).filter { console.canReachNotificationFiles($0) }
            guard !reachable.isEmpty else { return }
            Task { await notificationPreferences.refresh(reachable) }
        }
        observe({ console.agents }) { [weak self] agents in
            self?.bannerStore.agentsDidChange(agents)
            self?.liveActivities.agentsDidChange(agents)
        }
        observe({ console.claudeRequestBaselineRevision }) { [weak self] _ in
            guard let self else { return }
            self.bannerStore.agentsDidChange(self.console.agents)
        }
        observe({ console.rowLayouts.hostLayouts }) { [weak self] _ in
            self?.liveActivities.layoutsDidChange()
        }
        observe({ console.sidebarSnapshots.loadedSnapshots }) { [weak self] _ in
            self?.liveActivities.layoutsDidChange()
        }
        observe({ console.pins.revision }) { [weak self] _ in
            self?.liveActivities.pinsDidChange()
        }
        observeChange({ console.hostStatuses.mapValues(\.forRegistrationRead) }) { [weak self] old, new in
            guard let self else { return }
            let changed = new.keys.filter { old[$0] != new[$0] && console.canReachNotificationFiles($0) }
            guard !changed.isEmpty else { return }
            Task {
                for id in changed {
                    await console.yieldToForegroundChatLoad(on: id)
                }
                try? await Task.sleep(for: Self.notificationRegistrationConnectSettleDelay)
                await console.yieldToActiveAgentListScroll()
                let reachable = changed.filter { console.canReachNotificationFiles($0) }
                guard !reachable.isEmpty else { return }
                await self.notificationPreferences.refresh(reachable)
            }
        }
        observe({ console.hostStatuses }) { [weak self] _ in
            self?.liveActivities.connectionsDidChange()
        }
        observe({ console.hostsAwaitingSnapshot }) { [weak self] _ in
            self?.liveActivities.connectionsDidChange()
        }
        observe({ notificationPreferences.coreLiveActivityGates }) { [weak self] _ in
            self?.liveActivities.registrationsDidChange()
        }
        observe({ activity.activationCount }) { [weak self] _ in
            self?.liveActivities.reconcile()
        }
        observe({ pushRegistration.deviceToken }) { [weak self] token in
            guard let self, token != nil else { return }
            let reachable = hostStore.hosts.map(\.id).filter { console.canReachNotificationFiles($0) }
            guard !reachable.isEmpty else { return }
            Task {
                for id in reachable {
                    await console.yieldToForegroundChatLoad(on: id)
                }
                let stillReachable = reachable.filter { console.canReachNotificationFiles($0) }
                guard !stillReachable.isEmpty else { return }
                await self.notificationPreferences.refreshForDeviceToken(stillReachable)
            }
        }
    }

    private func applyNotificationChoices() {
        guard !hostStore.isCatalogUnavailable, let choices = notificationPreferences.choices,
            !choices.isAwaitingProtectedData
        else { return }
        let hosts = hostStore.hosts
        let detailedAlerts = AgentNotificationDetailPreferences()
        if !choices.isSettled {
            let ids = hosts.map(\.id)
            choices.settle(
                hosts: hosts,
                legacy: NotificationChoices.Legacy(
                    registeredIDs: Set(ids.filter { notificationPreferences.hasNotificationKey(for: $0) }),
                    rexBannerDone: NotificationPreferencesStore.takeLegacyRexBanners(from: .standard),
                    liveActivityIDs: Set(ids.filter { liveActivities.isEnabled(for: $0) }),
                    detailedAlertIDs: Set(ids.filter { detailedAlerts.isEnabled(forHost: $0) })))
        }
        choices.noteCatalog(hosts)
        for host in hosts where host.serverKind.isConfirmed {
            let wanted = choices.wants(host.id)
            let liveActivity = wanted && choices.liveActivity
            if liveActivities.isEnabled(for: host.id) != liveActivity {
                liveActivities.setEnabled(liveActivity, for: host.id)
            }
            let detailed = wanted && choices.detailedAlerts && host.serverKind == .herdrTUI
            if detailedAlerts.isEnabled(forHost: host.id) != detailed {
                detailedAlerts.setEnabled(detailed, forHost: host.id)
            }
        }
        notificationPreferences.choicesDidChange()
    }

    private static let notificationRegistrationConnectSettleDelay: Duration = .milliseconds(200)
    private static let hostUpdatesConnectSettleDelay: Duration = .milliseconds(600)

    private func observe<Value: Equatable>(
        _ read: @escaping @MainActor () -> Value,
        onChange: @escaping @MainActor (Value) -> Void
    ) {
        observeChange(read) { _, new in onChange(new) }
    }

    /// Like `observe`, with the value it changed from.
    private func observeChange<Value: Equatable>(
        _ read: @escaping @MainActor () -> Value,
        onChange: @escaping @MainActor (_ old: Value, _ new: Value) -> Void
    ) {
        observers.append(StoreChangeObserver(read: read, onChange: onChange))
    }
}

/// Calls `onChange` after each change to an observed value, like a view's
/// `onChange(of:)` but without a view: re-arms `withObservationTracking`
/// after every change and delivers the value on the next main-actor turn,
/// once the mutation that triggered it has finished. Changes that land
/// before that turn coalesce into one call with the latest value.
@MainActor
private final class StoreChangeObserver<Value: Equatable> {
    private let read: @MainActor () -> Value
    private let onChange: @MainActor (Value, Value) -> Void
    private var lastValue: Value?

    init(read: @escaping @MainActor () -> Value, onChange: @escaping @MainActor (Value, Value) -> Void) {
        self.read = read
        self.onChange = onChange
        track()
    }

    private func track() {
        let value = withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        guard let old = lastValue else {
            lastValue = value
            return
        }
        guard value != old else { return }
        lastValue = value
        onChange(old, value)
    }
}

private final class NotificationObserverToken {
    private let center: NotificationCenter
    private let token: any NSObjectProtocol

    init(
        center: NotificationCenter = .default,
        name: Notification.Name,
        object: AnyObject? = nil,
        onReceive: @escaping @MainActor @Sendable ([String: String]) -> Void
    ) {
        self.center = center
        token = center.addObserver(forName: name, object: object, queue: .main) { notification in
            let userInfo = notification.userInfo as? [String: String] ?? [:]
            MainActor.assumeIsolated {
                onReceive(userInfo)
            }
        }
    }

    deinit {
        center.removeObserver(token)
    }
}
