import HeelerOverlay
import SwiftUI

@MainActor
@Observable
final class OverlaySignIn {
    private(set) var isStarting = false
    private(set) var isShowingPage = false
    @ObservationIgnored private let browser = ASWebAuthSessionProvider()
    @ObservationIgnored private var task: Task<Void, Never>?

    private static let callbackScheme = "heeler-overlay-sign-in"

    func start(
        _ id: OverlayNetwork.ID, in store: OverlayNetworkStore,
        onFailure: @escaping @MainActor () -> Void = {}
    ) {
        task?.cancel()
        isStarting = true
        task = Task {
            let url = await store.signIn(id)
            guard !Task.isCancelled else { return }
            isStarting = false
            if let url {
                await showPage(url, for: id, in: store)
            } else if store.statuses[id]?.isOnline != true {
                onFailure()
            }
        }
    }

    func cancelStart() {
        guard isStarting else { return }
        task?.cancel()
        isStarting = false
    }

    func close() async {
        task?.cancel()
        await task?.value
        task = nil
        isStarting = false
    }

    private func showPage(
        _ url: URL, for id: OverlayNetwork.ID, in store: OverlayNetworkStore
    ) async {
        let browser = browser
        isShowingPage = true
        defer { isShowingPage = false }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                _ = try? await browser.authenticate(
                    url: url, callbackScheme: Self.callbackScheme, prefersEphemeralSession: false)
            }
            group.addTask { await store.followSignIn(id, openedAt: url) }
            await group.next()
            group.cancelAll()
        }
    }
}

struct OverlaySignInButton: View {
    let networkIDs: [OverlayNetwork.ID]
    let onFinished: @MainActor () -> Void

    @State private var signIn = OverlaySignIn()
    @Environment(OverlayNetworkStore.self) private var store: OverlayNetworkStore?

    var body: some View {
        Button(action: start) {
            Label {
                Text("Sign In")
            } icon: {
                if signIn.isStarting {
                    ProgressView()
                } else {
                    Image(systemName: "person.badge.key")
                }
            }
        }
        .disabled(signIn.isStarting)
        .accessibilityIdentifier("overlay.signIn")
        .task(id: networkIDs) {
            guard let store, let id = await store.networkAwaitingSignIn(among: networkIDs) else { return }
            await store.followSignIn(id)
            guard !Task.isCancelled else { return }
            await signIn.close()
            onFinished()
        }
        .onDisappear { signIn.cancelStart() }
    }

    private func start() {
        guard let store else { return }
        Task {
            guard let id = await store.networkAwaitingSignIn(among: networkIDs) else { return }
            signIn.start(id, in: store, onFailure: onFinished)
        }
    }
}
