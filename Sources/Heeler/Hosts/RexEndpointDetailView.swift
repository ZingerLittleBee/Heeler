import SwiftUI
import HeelerCore
import HeelerDomain

struct RexEndpointDetailView: View {
    let catalog: HostStore
    let id: Host.ID
    let removal: HostRemovalStore
    let console: HostConsoleLink

    @State private var isEditing = false
    @Environment(\.hostRemovalDependencies) private var removalDependencies

    var body: some View {
        if let host = catalog.hosts.first(where: { $0.id == id }),
            let machine = catalog.machine(containing: id)
        {
            page(host, on: machine)
        } else {
            ContentUnavailableView("Host removed", systemImage: "server.rack")
        }
    }

    private func page(_ host: Host, on machine: HostMachine) -> some View {
        List {
            HostRoutesSection(
                routes: host.routes,
                presentation: console.routes(of: machine),
                reconnect: action(console.reconnect, on: machine),
                stopConnecting: action(console.stopConnecting, on: machine),
                address: host.rexEndpoint?.authority)
            serverSection(host)
            Section {
                ForEach(Limit.allCases, id: \.self) { limit in
                    Label {
                        Text(limit.title)
                    } icon: {
                        Image(systemName: limit.systemImage)
                    }
                    .foregroundStyle(.secondary)
                }
            } header: {
                Text("Needs SSH")
            } footer: {
                Text("Heeler reaches this Host through Rex only. Add the machine with its SSH login to use these too.")
            }
            Section {
                Button("Remove Host", role: .destructive) {
                    removal.requestRemoval(machine.members.map(\.id), dependencies: removalDependencies)
                }
                .accessibilityIdentifier("hosts.host.remove")
            }
        }
        .readableColumnPage()
        .navigationTitle(machine.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { isEditing = true }
            }
        }
        .sheet(isPresented: $isEditing) {
            HostEditView(store: catalog, editing: machine.formRecord)
        }
    }

    private func serverSection(_ host: Host) -> some View {
        let state = console.stateLine(of: host, found: nil)
        return Section {
            VStack(alignment: .leading, spacing: 2) {
                Text(ServerKind.rex.displayName)
                if let text = state.text {
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(state.isProblem ? Color.errorInk : Color.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("hosts.host.rexServer")
        } header: {
            Text("Server")
        } footer: {
            if let issue = console.syncIssues[host.id] {
                Text(issue)
            } else if state.isProblem, let failure = console.statuses[host.id]?.failure {
                Text(failure.presentation.recoverySuggestion ?? "")
            }
        }
    }

    private func action(
        _ run: (@MainActor @Sendable (HostMachine) async -> Void)?, on machine: HostMachine
    ) -> (@MainActor () -> Void)? {
        guard let run else { return nil }
        return { Task { await run(machine) } }
    }
}

private enum Limit: CaseIterable {
    case chat
    case files
    case worktrees
    case usage
    case notifications

    var title: String {
        switch self {
        case .chat: String(localized: "Chat and New Agent")
        case .files: String(localized: "Files, uploads and Port Preview")
        case .worktrees: String(localized: "Worktrees and GitHub")
        case .usage: String(localized: "Usage and Live Activities")
        case .notifications: String(localized: "Push notifications")
        }
    }

    var systemImage: String {
        switch self {
        case .chat: "bubble.left.and.bubble.right"
        case .files: "folder"
        case .worktrees: "arrow.triangle.branch"
        case .usage: "chart.bar"
        case .notifications: "bell"
        }
    }
}
