import SwiftUI
import HeelerCore
import HeelerTransport
import HeelerDomain

@main
struct HeelerApp: App {
    @UIApplicationDelegateAdaptor(PushRegistrationDelegate.self)
    private var pushDelegate
    @Environment(\.scenePhase) private var scenePhase

    private nonisolated static let isRunningTests =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    init() {
        OverlayRouteDefaults.register(OverlayNetworkRuntime.shared)
        GitHubStore.registerClearLayoutCache { GitHubBodyView.clearLayoutCache() }
        guard !Self.isRunningTests else { return }
        SSHDiagnosticsBridge.install()
        #if canImport(MetricKit)
            MetricKitDiagnosticsSubscriber.shared.start()
        #endif
        PerfTrace.startIfEnabled()
        Task.detached(priority: .background) {
            try? await Task.sleep(for: .seconds(2))
            try? ImagePreparer.cleanupRemnants()
            try? FilePreparer.cleanupRemnants()
        }
    }

    var body: some Scene {
        WindowGroup(for: AgentRoute.self) { $route in
            if Self.isRunningTests {
                EmptyView()
            } else {
                #if DEBUG && targetEnvironment(simulator)
                    if DemoScreenshotMode.isEnabled {
                        DemoScreenshotRootView()
                    } else {
                        productionContent(route: $route)
                    }
                #else
                    productionContent(route: $route)
                #endif
            }
        }
        .commands {
            if !Self.isRunningTests {
                ConsoleCommands()
            }
        }
        .backgroundTask(.appRefresh(AgentUsageBackgroundRefresh.identifier)) { [pushDelegate] in
            guard !Self.isRunningTests else { return }
            #if DEBUG && targetEnvironment(simulator)
                guard !DemoScreenshotMode.isEnabled else { return }
            #endif
            await pushDelegate.appModel.refreshUsageInBackground()
        }
        .onChange(of: scenePhase) {
            guard !Self.isRunningTests else { return }
            #if DEBUG && targetEnvironment(simulator)
                guard !DemoScreenshotMode.isEnabled else { return }
            #endif
            pushDelegate.appModel.scenePhaseDidChange(scenePhase)
        }
    }

    private func productionContent(route: Binding<AgentRoute?>) -> some View {
        ContentView(app: pushDelegate.appModel, windowRoute: route)
    }
}
