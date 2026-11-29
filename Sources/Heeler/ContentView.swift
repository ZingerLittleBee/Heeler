import SwiftUI
import UIKit

/// One window's root: the Console (#8), with Host management (#14) behind it.
///
/// The stores behind it are app-wide (`HeelerAppModel`); what a window owns
/// is its navigation. On iPad every window is a scene with its own router,
/// so two windows can show two Agents, and each restores its own Agent after
/// the app is terminated: first from its scene storage, else from the value
/// the window was opened with, else from a dragged row's user activity.
struct ContentView: View {
    let app: HeelerAppModel
    /// The `WindowGroup` value: the Agent this window was opened on, kept in
    /// step with the window's navigation so opening that Agent again finds
    /// this window.
    @Binding var windowRoute: AgentRoute?
    @State private var notificationRouter = AgentNotificationRouter()
    @State private var sceneID = UUID()
    @State private var window = WindowReference()
    @State private var incomingActivityRoute: AgentRoute?
    @State private var hasRestoredRoute = false
    @State private var pendingRestoredAgentID: ConsoleAgent.ID?
    @State private var activation = SceneActivationTracker(isRestored: false)
    /// `AgentRoute.sceneStorageValue`; nil while the window shows the Console.
    @SceneStorage("dev.bybee.heeler.agentRoute") private var storedRoute: String?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // Every navigation runs this body three times: for the router's
        // path, for `windowRoute` written back, and for the window handing
        // that value in again. The Console is handed the same stores each
        // time, so it is built once; a new one would rebuild every row and
        // the detail on screen.
        KeyedContent(key: ConsoleKey(app: ObjectIdentifier(app), router: ObjectIdentifier(notificationRouter))) {
            ConsoleView(
                hosts: app.hostStore, console: app.console, terminal: app.terminal,
                inputMode: app.inputMode,
                detailSurface: app.detailSurface,
                appearance: app.appearance,
                pushRegistration: app.pushRegistration,
                notificationPreferences: app.notificationPreferences,
                relaySettings: app.relaySettings,
                notificationRouter: notificationRouter,
                bannerStore: app.bannerStore,
                liveActivities: app.liveActivities,
                activity: app.activity
            )
        }
        .equatable()
        // Settings › Overlay Networks and the Host form read the catalog here.
        .environment(app.overlayNetworks)
        // The Composer's mic and Settings › Voice Input.
        .environment(app.voiceInput)
        // Settings › Overlay Networks adds a Host from a network's peer.
        .environment(app.hostStore)
        // The Hosts list's removal reaches app-wide state.
        .environment(\.hostRemovalDependencies, app.hostRemoval)
        // Host detail's Helper actions reach what follows the Helper.
        .environment(\.hostOnboardingDependencies, app.hostOnboarding)
        // The Hosts tab's badge, card and Updates page.
        .environment(app.hostUpdates)
        .environment(\.sceneWindow, window)
        .environment(
            \.agentSceneRouting,
            AgentSceneRouting(directory: app.sceneDirectory, sceneID: sceneID))
        // The one place the app's light or dark is applied: it lands on the
        // window, so sheets, pushed screens, and the UIKit terminal surfaces
        // all resolve against it.
        .appAppearance(app.appearance, themes: app.terminal.themes)
        .background {
            WindowReader { window.attach($0) }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onAppear {
            // Restored first, so a notification tap that launched the app
            // and is waiting for a window lands on top of it when the window
            // registers. A dragged row's Agent needs the registration to
            // route through the single-window rule, so it goes last.
            let draggedRoute = restoreRoute()
            app.console.sceneDidStart(sceneID)
            // Set before registering, which may hand over a waiting tap.
            notificationRouter.awaitsHostReport = { [console = app.console, hosts = app.hostStore] in
                MissingAgentPresentation(agentID: $0, console: console, hosts: hosts).awaitsHost
            }
            app.sceneDirectory.register(
                sceneID: sceneID, router: notificationRouter, window: window,
                activate: { activateWindow() })
            window.observeInteraction { [directory = app.sceneDirectory, sceneID] in
                directory.sceneDidReceiveInteraction(sceneID: sceneID)
            }
            if scenePhase == .active {
                sceneDidBecomeActive()
            }
            if let draggedRoute {
                app.sceneDirectory.open(draggedRoute.target, preferredSceneID: sceneID)
            }
            app.start()
        }
        .onDisappear {
            app.sceneDirectory.unregister(sceneID: sceneID)
            app.console.sceneDidEnd(sceneID)
        }
        // A foreground return is not the user choosing this window; see
        // `SceneActivationTracker`. Moving between windows arrives through
        // `observeInteraction` instead.
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                sceneDidBecomeActive()
            }
        }
        // Feeds the Console's Agent list to this window's router, so a
        // notification tap for a pane its Host does not list yet routes the
        // moment the pane appears.
        .modifier(ConsoleAgentsFeed(console: app.console) { agents in
            notificationRouter.agentsDidChange(agents)
            app.sceneDirectory.sceneRouteDidChange(sceneID: sceneID)
        })
        .modifier(RestoredAgentReconciler(
            pendingRestoredAgentID: $pendingRestoredAgentID,
            console: app.console,
            hosts: app.hostStore,
            router: notificationRouter))
        // Every navigation is written back, so a relaunch restores the Agent
        // this window was last on.
        .onChange(of: notificationRouter.path) { _, path in
            let route = path.last.map(AgentRoute.init(agentID:))
            storedRoute = route?.sceneStorageValue
            if windowRoute != route {
                windowRoute = route
            }
            app.sceneDirectory.sceneRouteDidChange(sceneID: sceneID)
        }
        // Live Activity row links name an Agent; surrounding chrome,
        // compact, and minimal presentations name only the Host and land on
        // the Console. Another app's link names its Host by address or name,
        // which the saved Hosts resolve.
        .onOpenURL { url in
            guard let link = AgentActivityLink.target(from: url) else { return }
            app.sceneDirectory.open(
                link.agent(in: app.hostStore.hosts), preferredSceneID: sceneID)
        }
        .onContinueUserActivity(AgentRoute.activityType) { activity in
            guard let route = AgentRoute(userActivity: activity) else { return }
            if hasRestoredRoute {
                app.sceneDirectory.open(route.target, preferredSceneID: sceneID)
            } else {
                incomingActivityRoute = route
            }
        }
        // An existing window prefers Heeler's own links, so a Live Activity
        // tap lands in a window that is already open instead of spawning
        // one. A dragged row's activity is not a `heeler://` link, so it
        // still gets the new window it was dropped to create.
        .handlesExternalEvents(
            preferring: [Self.linkEventPrefix], allowing: ["*"])
    }

    private static let linkEventPrefix = "\(AgentActivityLink.scheme)://"

    /// Counts only a newly opened window's first activation as the user
    /// working in it.
    private func sceneDidBecomeActive() {
        guard activation.sceneDidBecomeActive() else { return }
        app.sceneDirectory.sceneDidBecomeActive(sceneID: sceneID)
    }

    /// Applies the restoration precedence once, on the window's first
    /// appearance. A stored or window-value route is placed on the path
    /// directly rather than through `open`: the Agent detail then shows the
    /// Host connecting and the Agent loading, and says so if the pane is
    /// gone, instead of quietly falling back to the Console after a grace
    /// period. A dragged row's route is returned for the caller to open once
    /// this window is registered.
    private func restoreRoute() -> AgentRoute? {
        guard !hasRestoredRoute else { return nil }
        hasRestoredRoute = true
        let incoming = incomingActivityRoute
        incomingActivityRoute = nil
        let restoration = SceneRouteRestoration.resolve(
            sceneStorage: storedRoute, windowValue: windowRoute, userActivity: incoming)
        // A window back from its own scene storage is one the system
        // restored, not one the user just opened.
        activation = SceneActivationTracker(isRestored: restoration?.source == .sceneStorage)
        guard let restoration else { return nil }
        switch restoration.source {
        case .sceneStorage, .windowValue:
            pendingRestoredAgentID = restoration.route.agentID
            notificationRouter.path = [restoration.route.agentID]
            return nil
        case .userActivity:
            return restoration.route
        }
    }

    /// Brings this window forward when a deep link picks it. A no-op for the
    /// window the user is already in.
    private func activateWindow() {
        guard let scene = window.window?.windowScene,
            scene.activationState != .foregroundActive
        else { return }
        UIApplication.shared.activateSceneSession(
            for: UISceneSessionActivationRequest(session: scene.session),
            errorHandler: nil)
    }
}

/// What the window hands its Console: the app's stores and its own router,
/// the same objects for as long as the window lives.
private struct ConsoleKey: Equatable, Sendable {
    let app: ObjectIdentifier
    let router: ObjectIdentifier
}

/// Hands the Console's Agents on as they change, from a body of its own.
///
/// Read in `ContentView.body`, the Agents would re-evaluate the window's root
/// on every status change, and each pass builds a `ConsoleView` whose state
/// defaults are new objects: SwiftUI takes that for a changed view and
/// re-evaluates the whole Console.
private struct ConsoleAgentsFeed: ViewModifier {
    let console: ConsoleStore
    let agentsDidChange: @MainActor ([ConsoleAgent]) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: console.agents, initial: true) { _, agents in
            agentsDidChange(agents)
        }
    }
}

private struct RestoredAgentReconciler: ViewModifier {
    @Binding var pendingRestoredAgentID: ConsoleAgent.ID?
    let console: ConsoleStore
    let hosts: HostStore
    let router: AgentNotificationRouter

    func body(content: Content) -> some View {
        let shouldPop: Bool
        let shouldClearPending: Bool
        if let id = pendingRestoredAgentID, router.path.last == id {
            if console.detailAgent(for: id) != nil {
                shouldPop = false
                shouldClearPending = true
            } else {
                let catalogsClean = hosts.catalogLoadError == nil
                    && hosts.coreCatalogLoadError == nil
                    && hosts.tmuxCatalogLoadError == nil
                    && hosts.rexCatalogLoadError == nil
                let hostListed = hosts.consoleHosts.contains { $0.id == id.hostID }
                let confirmedAbsent = console.hostStatuses[id.hostID] == .connected
                    && !console.hostsAwaitingSnapshot.contains(id.hostID)
                    && !console.panesAwaitingForeground.contains(id)
                let hostRemoved = catalogsClean && !hostListed
                shouldPop = confirmedAbsent || hostRemoved
                shouldClearPending = shouldPop
            }
        } else {
            shouldPop = false
            shouldClearPending = pendingRestoredAgentID != nil && router.path.last != pendingRestoredAgentID
        }
        content
            .onChange(of: shouldPop, initial: true) { _, pop in
                guard pop, let id = pendingRestoredAgentID, router.path.last == id else { return }
                pendingRestoredAgentID = nil
                router.path = []
            }
            .onChange(of: shouldClearPending, initial: true) { _, clear in
                guard clear, !shouldPop else { return }
                pendingRestoredAgentID = nil
            }
    }
}

#Preview {
    ContentView(
        app: HeelerAppModel(
            pushRegistration: PushRegistrationStore(), sceneDirectory: AgentSceneDirectory()),
        windowRoute: .constant(nil))
}
