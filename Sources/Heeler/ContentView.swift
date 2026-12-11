import Observation
import SwiftUI
import UIKit
import HeelerExtensionCore
import HeelerCore
import HeelerDomain

/// One window's root: the Console (#8), with Host management (#14) behind it.
///
/// The stores behind it are app-wide (`HeelerAppModel`); what a window owns
/// is its navigation. On iPad every window is a scene with its own router,
/// so two windows can show two Agents, and each restores its own Agent after
/// the app is terminated: first from its scene storage, else from the value
/// the window was opened with, else from a dragged row's user activity.
struct ContentView: View {
    let app: HeelerAppModel
    @Binding var windowRoute: AgentRoute?
    @State private var session = ContentViewSession()
    @SceneStorage("dev.bybee.heeler.agentRoute") private var storedRoute: String?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        KeyedContent(
            key: ConsoleKey(
                app: ObjectIdentifier(app),
                router: ObjectIdentifier(session.notificationRouter))
        ) {
            ConsoleView(
                hosts: app.hostStore, console: app.console, terminal: app.terminal,
                inputMode: app.inputMode,
                detailSurface: app.detailSurface,
                appearance: app.appearance,
                pushRegistration: app.pushRegistration,
                notificationPreferences: app.notificationPreferences,
                relaySettings: app.relaySettings,
                notificationRouter: session.notificationRouter,
                bannerStore: app.bannerStore,
                liveActivities: app.liveActivities,
                activity: app.activity
            )
        }
        .equatable()
        .modifier(ContentViewEnvironment(app: app, session: session))
        .sheet(item: Binding(get: { KeyboardInteractivePrompts.shared.current }, set: { _ in })) {
            KeyboardInteractivePromptSheet(request: $0)
        }
        .appAppearance(app.appearance, themes: app.terminal.themes, window: session.window)
        .background {
            ContentViewObservers(
                app: app,
                session: session,
                storedRoute: $storedRoute,
                windowRoute: $windowRoute)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onAppear {
            let draggedRoute = restoreRoute()
            app.console.sceneDidStart(session.sceneID)
            session.notificationRouter.awaitsHostReport = { [console = app.console, hosts = app.hostStore] in
                MissingAgentPresentation(agentID: $0, console: console, hosts: hosts).awaitsHost
            }
            app.sceneDirectory.register(
                sceneID: session.sceneID, router: session.notificationRouter, window: session.window,
                activate: { activateWindow() })
            session.window.observeInteraction { [directory = app.sceneDirectory, sceneID = session.sceneID] in
                directory.sceneDidReceiveInteraction(sceneID: sceneID)
            }
            if scenePhase == .active {
                sceneDidBecomeActive()
            }
            if let draggedRoute {
                app.sceneDirectory.open(draggedRoute.target, preferredSceneID: session.sceneID)
            }
            app.start()
        }
        .onDisappear {
            app.sceneDirectory.unregister(sceneID: session.sceneID)
            app.console.sceneDidEnd(session.sceneID)
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                sceneDidBecomeActive()
            }
        }
        .onOpenURL { url in
            guard let link = AgentActivityLink.target(from: url) else { return }
            app.sceneDirectory.open(
                link.agent(in: app.hostStore.hosts), preferredSceneID: session.sceneID)
        }
        .onContinueUserActivity(AgentRoute.activityType) { activity in
            guard let route = AgentRoute(userActivity: activity) else { return }
            if session.hasRestoredRoute {
                app.sceneDirectory.open(route.target, preferredSceneID: session.sceneID)
            } else {
                session.incomingActivityRoute = route
            }
        }
        .handlesExternalEvents(
            preferring: [Self.linkEventPrefix], allowing: ["*"])
    }

    private static let linkEventPrefix = "\(AgentActivityLink.scheme)://"

    private func sceneDidBecomeActive() {
        guard session.activation.sceneDidBecomeActive() else { return }
        app.sceneDirectory.sceneDidBecomeActive(sceneID: session.sceneID)
    }

    private func restoreRoute() -> AgentRoute? {
        guard !session.hasRestoredRoute else { return nil }
        session.hasRestoredRoute = true
        let incoming = session.incomingActivityRoute
        session.incomingActivityRoute = nil
        let restoration = SceneRouteRestoration.resolve(
            sceneStorage: storedRoute, windowValue: windowRoute, userActivity: incoming)
        session.activation = SceneActivationTracker(isRestored: restoration?.source == .sceneStorage)
        guard let restoration else { return nil }
        switch restoration.source {
        case .sceneStorage, .windowValue:
            session.pendingRestoredAgentID = restoration.route.agentID
            session.notificationRouter.path = [restoration.route.agentID]
            return nil
        case .userActivity:
            return restoration.route
        }
    }

    private func activateWindow() {
        guard let scene = session.window.window?.windowScene,
            scene.activationState != .foregroundActive
        else { return }
        UIApplication.shared.activateSceneSession(
            for: UISceneSessionActivationRequest(session: scene.session),
            errorHandler: nil)
    }
}

@MainActor
@Observable
private final class ContentViewSession {
    @ObservationIgnored let notificationRouter = AgentNotificationRouter()
    @ObservationIgnored let sceneID = UUID()
    @ObservationIgnored let window = WindowReference()
    @ObservationIgnored var incomingActivityRoute: AgentRoute?
    @ObservationIgnored var hasRestoredRoute = false
    @ObservationIgnored var activation = SceneActivationTracker(isRestored: false)
    var pendingRestoredAgentID: ConsoleAgent.ID?
}

private struct ContentViewEnvironment: ViewModifier {
    let app: HeelerAppModel
    let session: ContentViewSession

    func body(content: Content) -> some View {
        content
            .environment(app.overlayNetworks)
            .environment(app.voiceInput)
            .environment(app.hostStore)
            .environment(\.hostRemovalDependencies, app.hostRemoval)
            .environment(\.hostOnboardingDependencies, app.hostOnboarding)
            .environment(app.hostUpdates)
            .environment(app.whatsNew)
            .environment(\.sceneWindow, session.window)
            .environment(
                \.agentSceneRouting,
                AgentSceneRouting(directory: app.sceneDirectory, sceneID: session.sceneID))
    }
}

private struct ContentViewObservers: View {
    let app: HeelerAppModel
    let session: ContentViewSession
    @Binding var storedRoute: String?
    @Binding var windowRoute: AgentRoute?

    var body: some View {
        ZStack {
            Color.clear
                .modifier(ConsoleAgentsFeed(console: app.console) { agents in
                    session.notificationRouter.agentsDidChange(agents)
                    app.sceneDirectory.sceneRouteDidChange(sceneID: session.sceneID)
                })
            Color.clear
                .onChange(of: session.notificationRouter.path) { _, path in
                    let route = path.last.map(AgentRoute.init(agentID:))
                    storedRoute = route?.sceneStorageValue
                    if windowRoute != route {
                        windowRoute = route
                    }
                    app.sceneDirectory.sceneRouteDidChange(sceneID: session.sceneID)
                }
            if session.pendingRestoredAgentID != nil {
                Color.clear
                    .modifier(RestoredAgentReconciler(
                        pendingRestoredAgentID: Binding(
                            get: { session.pendingRestoredAgentID },
                            set: { session.pendingRestoredAgentID = $0 }),
                        console: app.console,
                        hosts: app.hostStore,
                        router: session.notificationRouter))
            }
        }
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

    private var reconciliation: (shouldPop: Bool, shouldClearPending: Bool) {
        guard let id = pendingRestoredAgentID, router.path.last == id else {
            return (false, pendingRestoredAgentID != nil && router.path.last != pendingRestoredAgentID)
        }
        if console.detailAgent(for: id) != nil {
            return (false, true)
        }
        let catalogsClean = !hosts.isAwaitingProtectedData
            && hosts.catalogLoadError == nil
            && hosts.coreCatalogLoadError == nil
            && hosts.tmuxCatalogLoadError == nil
            && hosts.rexCatalogLoadError == nil
        let hostListed = hosts.consoleHosts.contains { $0.id == id.hostID }
        let confirmedAbsent = console.hostStatuses[id.hostID] == .connected
            && !console.hostsAwaitingSnapshot.contains(id.hostID)
            && !console.panesAwaitingForeground.contains(id)
        let hostRemoved = catalogsClean && !hostListed
        let shouldPop = confirmedAbsent || hostRemoved
        return (shouldPop, shouldPop)
    }

    func body(content: Content) -> some View {
        let state = reconciliation
        content
            .onChange(of: state.shouldPop, initial: true) { _, pop in
                guard pop, let id = pendingRestoredAgentID, router.path.last == id else { return }
                pendingRestoredAgentID = nil
                router.path = []
            }
            .onChange(of: state.shouldClearPending, initial: true) { _, clear in
                guard clear, !state.shouldPop else { return }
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

/// A Host's second login step (#1182): the server's own prompt text, such as
/// a Duo menu or a code request, and a field for each answer.
private struct KeyboardInteractivePromptSheet: View {
    let request: KeyboardInteractivePrompts.Request
    @State private var answers: [String]

    init(request: KeyboardInteractivePrompts.Request) {
        self.request = request
        _answers = State(initialValue: Array(repeating: "", count: request.challenge.prompts.count))
    }

    var body: some View {
        NavigationStack {
            Form {
                if !request.challenge.instruction.isEmpty {
                    Section {
                        Text(verbatim: request.challenge.instruction)
                    }
                }
                ForEach(request.challenge.prompts.indices, id: \.self) { index in
                    let prompt = request.challenge.prompts[index]
                    Section {
                        Group {
                            if prompt.echo {
                                TextField("Answer", text: $answers[index])
                            } else {
                                SecureField("Answer", text: $answers[index])
                            }
                        }
                        .textContentType(.oneTimeCode)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(submit)
                    } header: {
                        Text(verbatim: prompt.text)
                            .textCase(nil)
                    }
                }
            }
            .navigationTitle(Text("Sign In to \(request.hostName)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        KeyboardInteractivePrompts.shared.answer(request.id, with: nil)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue", action: submit)
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private func submit() {
        KeyboardInteractivePrompts.shared.answer(request.id, with: answers)
    }
}
