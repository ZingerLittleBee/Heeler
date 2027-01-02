import HeelerCore
import HeelerDomain
import SwiftUI

struct ApprovalSheet: View {
    let store: ApprovalStore
    let item: ApprovalStore.Pending
    let hostName: String
    @Environment(\.dismiss) private var dismiss
    @State private var acceptsTaps = false

    private var isWaiting: Bool { store.pending.contains(item) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(isWaiting || store.delivered.contains(item.id) ? "Approval Needed" : "Request Over")
                            .font(.title2.weight(.bold))
                            .accessibilityAddTraits(.isHeader)
                        Text("\(item.pairing.name) on \(hostName)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Text(verbatim: item.request.text)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14))
                        .accessibilityIdentifier("approval.text")
                    if isWaiting {
                        Label {
                            Text("Expires in \(Text(timerInterval: Date.now...max(.now, item.request.expiresAt), countsDown: true))")
                        } icon: {
                            Image(systemName: "timer")
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(20)
            }
            VStack(spacing: 10) {
                if let message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(isWaiting ? .red : .secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("approval.notice")
                }
                if isWaiting { answers } else { closing }
            }
            .controlSize(.large)
            .padding(20)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task {
            try? await Task.sleep(for: .seconds(1))
            acceptsTaps = true
        }
    }

    private var message: String? {
        store.notice(for: item)?.message
            ?? (isWaiting || store.delivered.contains(item.id)
                ? nil : String(localized: "This request is over. It was answered elsewhere, or the tool has stopped waiting."))
    }

    @ViewBuilder private var answers: some View {
        Button {
            Task { await store.approve(item, reason: String(localized: "Approve a request from \(item.pairing.name)")) }
        } label: {
            Label("Approve", systemImage: "faceid")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .disabled(store.isAnswering || !acceptsTaps)
        .accessibilityIdentifier("approval.approve")
        Button(role: .destructive) {
            Task { await store.deny(item) }
        } label: {
            Text("Deny").frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .disabled(store.isAnswering || !acceptsTaps)
        .accessibilityIdentifier("approval.deny")
    }

    private var closing: some View {
        Button {
            dismiss()
        } label: {
            Text("Close").frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("approval.close")
    }
}

extension ApprovalStore.Notice {
    var message: String {
        switch self {
        case .notDelivered: String(localized: "The answer may not have reached the Host. Try again.")
        case .gone: String(localized: "This request is already over.")
        case .unread: String(localized: "The tool on the Host didn't take the answer. Look there whether it's still waiting.")
        case .severalTools: String(localized: "More than one tool is asking to pair. Start pairing again on the Host.")
        case .expired: String(localized: "This request has expired.")
        case .refused: String(localized: "This request isn't valid, so it wasn't approved.")
        case .biometryUnavailable: String(localized: "Face ID or Touch ID isn't available. Check it in the Settings app.")
        case .pairAgain: String(localized: "This device couldn't approve. Try again. If that doesn't help, pair the tool again.")
        }
    }
}

struct ApprovalCards: View {
    let console: ConsoleStore
    let hosts: HostStore
    @Environment(\.scenePhase) private var scenePhase

    private var connected: [Host] {
        var machines: Set<HostMachine.Connection> = []
        return hosts.hosts.filter {
            console.hostStatuses[$0.id] == .connected && !console.isNativeWindows($0.id)
                && machines.insert(HostMachine.Connection($0)).inserted
        }
    }

    var body: some View {
        ZStack {
            ForEach(connected) { host in
                Color.clear.modifier(ApprovalSheetPresenter(
                    store: console.approvalStore(for: host.id), hostName: host.name,
                    isActive: scenePhase == .active))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct ApprovalSheetPresenter: ViewModifier {
    let store: ApprovalStore
    let hostName: String
    let isActive: Bool
    @Environment(\.sceneWindow) private var sceneWindow
    @State private var shown: ApprovalStore.Pending?
    @State private var appeared: String?
    @State private var putAside: Set<String> = []

    func body(content: Content) -> some View {
        content
            .task(id: [isActive, store.pairings.isEmpty]) {
                guard isActive else { return }
                await store.watch()
            }
            .task(id: isHeldUp) {
                while isHeldUp, !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                    if let shown, shown.id != appeared { self.shown = nil }
                    follow()
                }
            }
            .onChange(of: store.pending) { follow() }
            .onChange(of: store.delivered) { follow() }
            .sheet(item: $shown, onDismiss: follow) { item in
                ApprovalSheet(store: store, item: item, hostName: hostName)
                    .onAppear {
                        appeared = item.id
                        UIApplication.shared.sendAction(
                            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .onDisappear {
                        if store.pending.contains(item) { putAside.insert(item.id) }
                    }
            }
    }

    private var isHeldUp: Bool { isActive && next != nil && (shown == nil || shown?.id != appeared) }

    private var next: ApprovalStore.Pending? { store.pending.first { !putAside.contains($0.id) } }

    private func follow() {
        if let shown {
            let isOver = !store.pending.contains(shown) && next != nil
            if store.delivered.contains(shown.id) || isOver { self.shown = nil }
            return
        }
        guard isActive, !ConsoleView.isPresenting(over: sceneWindow), let next else { return }
        shown = next
    }
}
