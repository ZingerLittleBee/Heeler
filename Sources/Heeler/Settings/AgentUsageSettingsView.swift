import SwiftUI
import HeelerCore
import HeelerDomain

enum AgentUsageSettingsRoute: Hashable {
    case usage
    case host(Host.ID)
}

extension EnvironmentValues {
    @Entry var usageConsole: ConsoleStore?
}

struct AgentUsageSettingsDestinations: ViewModifier {
    @Environment(\.usageConsole) private var console

    func body(content: Content) -> some View {
        content.navigationDestination(for: AgentUsageSettingsRoute.self) { route in
            if let console {
                switch route {
                case .usage: AgentUsageSettingsView(console: console)
                case .host(let id): AgentUsageHostSettingsView(console: console, hostID: id)
                }
            }
        }
    }
}

struct AgentUsageSettingsButton: View {
    var body: some View {
        NavigationLink(value: AgentUsageSettingsRoute.usage) {
            Label("Usage Settings", systemImage: "gearshape")
        }
        .accessibilityIdentifier("usage.settings")
    }
}

struct AgentUsageSettingsView: View {
    let console: ConsoleStore

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(
                    get: { console.isUsageEnabled },
                    set: { console.setUsageEnabled($0) }
                )) {
                    Label(ConsoleTab.usage.title, systemImage: "chart.bar.xaxis")
                }
                .accessibilityIdentifier("settings.usage.enabled")
            } footer: {
                Text("Turn off to hide the Usage tab and stop reading usage from your Hosts. Usage widgets clear their figures.")
            }
            let hosts = console.usageHosts
            if console.isUsageEnabled, !hosts.isEmpty {
                Section {
                    ForEach(hosts) { host in
                        NavigationLink {
                            AgentUsageHostSettingsView(console: console, hostID: host.id)
                        } label: {
                            row(host)
                        }
                    }
                } header: {
                    Text("Hosts")
                } footer: {
                    Text("Heeler reads usage only from the Hosts that are on. A Host that is off is left out of the Usage tab and the widgets. Saved on this device.")
                }
            }
        }
        .readableColumnPage()
        .navigationTitle(ConsoleTab.usage.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ host: AgentUsageHost) -> some View {
        let choice = console.usageChoice(for: host)
        return LabeledContent {
            Text(choice.readsUsage ? String(localized: "On") : String(localized: "Off"))
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(host.name)
                    if choice.readsUsage {
                        Text(Self.limitsSummary(choice.limits))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: "desktopcomputer")
            }
        }
    }

    static func limitsSummary(_ limits: AgentUsageLimitsChoice) -> String {
        let names = [("claude", limits.claude), ("codex", limits.codex), ("agy", limits.agy)]
            .filter(\.1)
            .map { AgentUsageReport.Program.displayName(for: $0.0) }
        switch names.count {
        case 0: return String(localized: "Usage Limits are off.")
        case 3: return String(localized: "All limits")
        default:
            let list = names.formatted(.list(type: .and, width: .narrow))
            return String(localized: "\(list) limits")
        }
    }
}

struct AgentUsageHostSettingsView: View {
    let console: ConsoleStore
    let hostID: Host.ID

    var body: some View {
        if let host = console.usageHosts.first(where: { $0.records.contains { $0.id == hostID } }) {
            form(host)
        } else {
            Form {}
                .readableColumnPage()
        }
    }

    private func form(_ host: AgentUsageHost) -> some View {
        let choice = console.usageChoice(for: host)
        let readsOverHostHelper = console.readsUsageOverHostHelper(host)
        return Form {
            Section {
                Toggle("Read Usage", isOn: binding(\.readsUsage, host))
                    .accessibilityIdentifier("usage.host.reads")
            } footer: {
                Text("Turn off to stop reading Token Usage and Usage Limits from \(host.name) on this device. It leaves the Usage tab and the widgets.")
            }
            if choice.readsUsage {
                Section {
                    AgentUsageLimitsToggle(program: "claude", isOn: binding(\.limits.claude, host))
                    if let note = console.claudeAccountsRequirement(for: host) {
                        ClaudeAccountsRequirementNote(note: note)
                    }
                    AgentUsageLimitsToggle(program: "codex", isOn: binding(\.limits.codex, host))
                    AgentUsageLimitsToggle(program: "agy", isOn: binding(\.limits.agy, host))
                } header: {
                    Text("Usage Limits")
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        ClaudeUsageLimitsNote(readsOverHostHelper: readsOverHostHelper)
                        AgyUsageLimitsNote(readsOverHostHelper: readsOverHostHelper)
                        CodexUsageLimitsNote()
                    }
                }
            }
        }
        .readableColumnPage()
        .navigationTitle(host.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func binding(_ field: WritableKeyPath<AgentUsageHostChoice, Bool>, _ host: AgentUsageHost) -> Binding<Bool> {
        Binding(
            get: { console.usageChoice(for: host)[keyPath: field] },
            set: { isOn in
                var choice = console.usageChoice(for: host)
                choice[keyPath: field] = isOn
                console.setUsageChoice(choice, for: host)
            })
    }
}
