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
        KeyboardInteractivePromptPresenter.shared.sync()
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
            .environment(app.inputMode)
            .environment(app.detailSurface)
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
            Color.clear
                .onChange(of: KeyboardInteractivePrompts.shared.current?.id, initial: true) { _, _ in
                    KeyboardInteractivePromptPresenter.shared.sync()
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

@MainActor
private final class KeyboardInteractivePromptPresenter {
    static let shared = KeyboardInteractivePromptPresenter()

    private enum Phase {
        case idle
        case presenting(requestID: KeyboardInteractivePrompts.Request.ID)
        case dismissing
    }

    private weak var activeController: KeyboardInteractiveHostingController?
    private var phase: Phase = .idle
    private var retryTask: Task<Void, Never>?

    func sync() {
        retryTask?.cancel()
        retryTask = nil

        let target = KeyboardInteractivePrompts.shared.current

        if activeController == nil {
            phase = .idle
        }

        switch phase {
        case .dismissing:
            if let controller = activeController,
                controller.presentingViewController != nil || controller.isBeingDismissed
            {
                return
            }
            activeController = nil
            phase = .idle

        case .presenting(let requestID):
            guard let controller = activeController else {
                phase = .idle
                break
            }
            if controller.presentingViewController == nil && !controller.isBeingPresented {
                activeController = nil
                phase = .idle
                break
            }
            if requestID == target?.id {
                return
            }
            if controller.isBeingPresented {
                scheduleRetry()
                return
            }
            guard let presentingVC = controller.presentingViewController else {
                activeController = nil
                phase = .idle
                break
            }
            if presentingVC.isBeingDismissed {
                scheduleRetry()
                return
            }
            phase = .dismissing
            presentingVC.dismiss(animated: true) { [weak self, weak controller] in
                guard let self else { return }
                if self.activeController === controller || self.activeController == nil {
                    self.activeController = nil
                    self.phase = .idle
                }
                self.sync()
            }
            return

        case .idle:
            break
        }

        guard let target else { return }
        guard let presenter = Self.topmostPresenter() else {
            scheduleRetry()
            return
        }
        if presenter.isBeingPresented || presenter.isBeingDismissed {
            scheduleRetry()
            return
        }

        let controller = KeyboardInteractiveHostingController(
            rootView: KeyboardInteractivePromptSheet(request: target),
            onDisappear: { [weak self] disappeared in
                self?.controllerDidDisappear(disappeared)
            })
        controller.modalPresentationStyle = .pageSheet
        controller.isModalInPresentation = true
        activeController = controller
        phase = .presenting(requestID: target.id)
        presenter.present(controller, animated: true) { [weak self] in
            self?.sync()
        }
        if controller.presentingViewController == nil && !controller.isBeingPresented {
            activeController = nil
            phase = .idle
            scheduleRetry()
        }
    }

    private func controllerDidDisappear(_ controller: KeyboardInteractiveHostingController) {
        guard activeController === controller, case .presenting = phase else { return }
        activeController = nil
        phase = .idle
        sync()
    }

    private func scheduleRetry() {
        retryTask?.cancel()
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            self?.sync()
        }
    }

    private static func topmostPresenter() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let orderedScenes = scenes.sorted { lhs, rhs in
            priority(lhs.activationState) < priority(rhs.activationState)
        }
        for scene in orderedScenes {
            let windows = scene.windows.filter { !$0.isHidden && $0.rootViewController != nil }
            let candidateWindow = windows.first(where: \.isKeyWindow) ?? windows.first
            guard let root = candidateWindow?.rootViewController else { continue }
            var current = root
            while let next = current.presentedViewController {
                if next.isBeingDismissed {
                    return nil
                }
                current = next
            }
            return current
        }
        return nil
    }

    private static func priority(_ state: UIScene.ActivationState) -> Int {
        switch state {
        case .foregroundActive: 0
        case .foregroundInactive: 1
        case .background: 2
        case .unattached: 3
        @unknown default: 4
        }
    }
}

private final class KeyboardInteractiveHostingController: UIHostingController<KeyboardInteractivePromptSheet> {
    private let onDisappear: (KeyboardInteractiveHostingController) -> Void

    init(
        rootView: KeyboardInteractivePromptSheet,
        onDisappear: @escaping (KeyboardInteractiveHostingController) -> Void
    ) {
        self.onDisappear = onDisappear
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if presentingViewController == nil {
            onDisappear(self)
        }
    }
}

private struct KeyboardInteractivePromptSheet: View {
    let request: KeyboardInteractivePrompts.Request
    @State private var answers: [String]
    @State private var remembersAnswer = false
    @State private var hasResponded = false
    @FocusState private var focusedPrompt: Int?

    init(request: KeyboardInteractivePrompts.Request) {
        self.request = request
        _answers = State(initialValue: Array(repeating: "", count: request.challenge.prompts.count))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        if let jumpHost = request.challenge.jumpHost {
                            Text("Jump Host \(jumpHost)")
                                .font(.headline)
                        } else {
                            Text(verbatim: request.hostName)
                                .font(.headline)
                        }
                        if !request.challenge.name.isEmpty {
                            Text(verbatim: request.challenge.name)
                                .font(.subheadline)
                        }
                        if !request.challenge.instruction.isEmpty,
                            request.challenge.instruction != request.challenge.name
                        {
                            Text(verbatim: request.challenge.instruction)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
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
                        .focused($focusedPrompt, equals: index)
                        .textContentType(.oneTimeCode)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit {
                            if index + 1 < request.challenge.prompts.count {
                                focusedPrompt = index + 1
                            } else {
                                submit()
                            }
                        }
                    } header: {
                        Text(verbatim: prompt.text)
                            .textCase(nil)
                    }
                }
                if request.canRemember {
                    Section {
                        Toggle("Remember Answer", isOn: $remembersAnswer)
                            .accessibilityIdentifier("signIn.rememberAnswer")
                    } footer: {
                        Text(
                            "Heeler answers for you the next time this question is asked. An answer that doesn't sign you in is forgotten, and you can forget it on the Host's page.")
                    }
                }
            }
            .navigationTitle("Sign In")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue", action: submit)
                }
            }
        }
        .interactiveDismissDisabled()
        .onAppear {
            if !request.challenge.prompts.isEmpty {
                focusedPrompt = 0
            }
        }
    }

    private func cancel() {
        respond(with: nil)
    }

    private func submit() {
        respond(with: answers, remembering: remembersAnswer)
    }

    private func respond(with response: [String]?, remembering: Bool = false) {
        guard !hasResponded else { return }
        hasResponded = true
        KeyboardInteractivePrompts.shared.answer(request.id, with: response, remembering: remembering)
        KeyboardInteractivePromptPresenter.shared.sync()
    }
}
