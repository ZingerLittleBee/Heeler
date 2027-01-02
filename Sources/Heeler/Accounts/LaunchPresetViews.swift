import SwiftUI
import HeelerCore
import HeelerDomain

/// What a preset starts, in a line or two: its harness, Account, arguments
/// and how many variables it sets.
struct LaunchPresetSummary: View {
    let preset: LaunchPreset

    static func lines(for preset: LaunchPreset) -> [String] {
        var lines = [preset.kind.displayName + (preset.accountDirectory.map { " · \($0)" } ?? "")]
        let arguments = preset.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        var detail: [String] = []
        if !arguments.isEmpty { detail.append(arguments) }
        switch preset.environment.count {
        case 0: break
        case 1: detail.append(String(localized: "1 variable"))
        case let count: detail.append(String(localized: "\(count) variables"))
        }
        if !detail.isEmpty { lines.append(detail.joined(separator: " · ")) }
        return lines
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(Self.lines(for: preset).enumerated()), id: \.offset) { index, line in
                Text(line)
                    .font(index == 0 ? .subheadline : .caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Edits one Launch Preset: its name, harness, Account, arguments and any
/// environment variables. Save stays off while the preset has a problem.
struct LaunchPresetEditor: View {
    private struct EnvironmentRow: Identifiable {
        let id = UUID()
        var variable: LaunchPreset.Variable
    }

    let store: LaunchPresetStore
    let console: ConsoleStore
    let hosts: [Host]
    @State private var draft: LaunchPreset
    @State private var environmentRows: [EnvironmentRow]
    @State private var usesOtherFolder: Bool
    @Environment(\.dismiss) private var dismiss
    private let isNew: Bool

    init(preset: LaunchPreset?, store: LaunchPresetStore, console: ConsoleStore, hosts: [Host]) {
        self.store = store
        self.console = console
        self.hosts = hosts
        isNew = preset == nil
        let draft = preset ?? LaunchPreset(name: "", kind: .claude)
        _draft = State(initialValue: draft)
        _environmentRows = State(initialValue: draft.environment.map { EnvironmentRow(variable: $0) })
        let choices = console.presetAccountChoices(for: draft.kind)
        _usesOtherFolder = State(
            initialValue: draft.accountDirectory.map { directory in
                !choices.contains {
                    $0.directory == directory && (draft.hostID == nil || $0.hostID == draft.hostID)
                }
            } ?? false)
    }

    private var hostGroups: [AgentUsageHost] {
        AgentUsageHost.grouped(hosts)
    }

    private var accountChoices: [ConsoleStore.PresetAccountChoice] {
        let all = console.presetAccountChoices(for: draft.kind)
        guard let hostID = draft.hostID else { return all }
        return all.filter { $0.hostID == hostID }
    }

    private var currentDraft: LaunchPreset {
        var result = draft
        result.environment = environmentRows.map(\.variable)
        return result
    }

    private var problem: String? { Self.problem(with: currentDraft, usesOtherFolder: usesOtherFolder, store: store) }

    /// The store's check, plus one only the form knows: Other Folder… chosen
    /// with no folder typed, which would otherwise save as the Default.
    static func problem(with draft: LaunchPreset, usesOtherFolder: Bool, store: LaunchPresetStore) -> String? {
        if usesOtherFolder, draft.accountDirectory == nil { return String(localized: "Enter the Account’s folder, or choose Default.") }
        return store.problem(with: draft)
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $draft.name)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("preset.name")
                Picker("Host", selection: $draft.hostID) {
                    Text("All Hosts").tag(Optional<Host.ID>.none)
                    ForEach(hostGroups) { host in
                        Text(host.name).tag(Optional<Host.ID>.some(host.id))
                    }
                    if let hostID = draft.hostID, !hostGroups.contains(where: { $0.id == hostID }) {
                        Text("Removed Host").tag(Optional<Host.ID>.some(hostID))
                    }
                }
                .accessibilityIdentifier("preset.host")
                .onChange(of: draft.hostID) {
                    usesOtherFolder = draft.accountDirectory.map { directory in
                        !accountChoices.contains { $0.directory == directory }
                    } ?? false
                }
                Picker("Harness", selection: $draft.kind) {
                    ForEach(SupportedAgentKind.allCases) { kind in
                        AgentKindMenuLabel(kind.displayName, kind: kind).tag(kind)
                    }
                }
                .onChange(of: draft.kind) {
                    draft.accountDirectory = nil
                    usesOtherFolder = false
                }
            } footer: {
                Text("New Agent offers the preset on Hosts where this harness is installed. A Host’s preset appears only on that Host.")
            }

            accountSection

            Section {
                AgentArgumentsField(text: $draft.arguments, placeholder: "--dangerously-skip-permissions")
            } header: {
                Text("Arguments")
            } footer: {
                Text("Placed before any arguments typed in New Agent. Quotes and backslash escapes are supported.")
            }

            Section {
                ForEach(environmentRows) { row in
                    let variable = variableBinding(for: row.id)
                    HStack(spacing: 8) {
                        TextField("NAME", text: variable.name)
                            .font(.body.monospaced())
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                        Text("=").foregroundStyle(.secondary)
                        TextField("value", text: variable.value)
                            .font(.body.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
                .onDelete { environmentRows.remove(atOffsets: $0) }
                Button("Add Variable", systemImage: "plus") {
                    environmentRows.append(EnvironmentRow(variable: .init(name: "", value: "")))
                }
                .accessibilityIdentifier("preset.addVariable")
            } header: {
                Text("Environment")
            } footer: {
                Text("Set in the Agent’s shell. ~ and $HOME are each Host’s home folder. A variable here wins over the Account’s.")
            }

            if let problem, !draft.name.isEmpty {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.errorInk)
                }
            }
        }
        .navigationTitle(isNew ? String(localized: "New Preset") : draft.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if (try? store.save(currentDraft)) != nil { dismiss() }
                }
                .disabled(problem != nil)
                .accessibilityIdentifier("preset.save")
            }
        }
        .task {
            await console.loadAllHostAccounts()
        }
    }

    @ViewBuilder
    private var accountSection: some View {
        let choices = accountChoices
        Section {
            Picker("Account", selection: accountSelection(choices)) {
                Text("Default").tag(AccountChoice.defaultAccount)
                ForEach(choices) { choice in
                    Text("\(choice.hostName) · \(choice.name) · \(choice.directory)")
                        .tag(AccountChoice.folder(hostID: choice.hostID, directory: choice.directory))
                }
                Text("Other Folder…").tag(AccountChoice.other)
            }
            .accessibilityIdentifier("preset.account")
            if usesOtherFolder {
                TextField("~/.\(draft.kind.rawValue)-work", text: otherFolder)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        } header: {
            Text("Account")
        } footer: {
            if let variable = draft.kind.configDirectoryVariable {
                Text("Sets \(variable) to the Account’s folder. Add Accounts in each Host’s Accounts so Usage and Chat find them too.")
            } else {
                Text("Name \(draft.kind.displayName)’s folder variable in a Host’s Accounts to launch one of its Accounts.")
            }
        }
    }

    private enum AccountChoice: Hashable {
        case defaultAccount
        case folder(hostID: Host.ID, directory: String)
        case other
    }

    private func accountSelection(_ choices: [ConsoleStore.PresetAccountChoice]) -> Binding<AccountChoice> {
        Binding(
            get: {
                if usesOtherFolder { return .other }
                guard let directory = draft.accountDirectory else { return .defaultAccount }
                guard let choice = choices.first(where: { $0.directory == directory }) else { return .other }
                return .folder(hostID: choice.hostID, directory: directory)
            },
            set: { choice in
                switch choice {
                case .defaultAccount:
                    usesOtherFolder = false
                    draft.accountDirectory = nil
                case .folder(let hostID, let directory):
                    usesOtherFolder = false
                    draft.accountDirectory = directory
                    if draft.hostID == nil { draft.hostID = hostID }
                case .other:
                    usesOtherFolder = true
                }
            })
    }

    private func variableBinding(for id: UUID) -> Binding<LaunchPreset.Variable> {
        Binding(
            get: {
                environmentRows.first { $0.id == id }?.variable ?? LaunchPreset.Variable(name: "", value: "")
            },
            set: { newValue in
                guard let index = environmentRows.firstIndex(where: { $0.id == id }) else { return }
                environmentRows[index].variable = newValue
            })
    }

    private var otherFolder: Binding<String> {
        Binding(
            get: { draft.accountDirectory ?? "" },
            set: { text in
                let folder = text.trimmingCharacters(in: .whitespacesAndNewlines)
                draft.accountDirectory = folder.isEmpty ? nil : folder
            })
    }
}
