import SwiftUI
import HeelerCore
import HeelerDomain

struct StashRequest: Identifiable {
    let id = UUID()
    let title: String
    let agents: [ConsoleAgent]
}

struct StashPill: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Stash (\(count))")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.orange.opacity(0.18), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("console.workspace.stash")
    }
}

struct StashConfirmSheet: View {
    let request: StashRequest
    let console: ConsoleStore
    @Environment(\.dismiss) private var dismiss
    @State private var plan: StashPlan?

    var body: some View {
        NavigationStack {
            Group {
                if let plan {
                    content(plan)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("Stash \(request.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task { plan = await console.stashPlan(for: request.agents) }
    }

    private func content(_ plan: StashPlan) -> some View {
        let goes = plan.goes
        return VStack(spacing: 0) {
            List {
                Section {
                    ForEach(plan.items) { item in
                        row(item)
                    }
                } header: {
                    Text("Closes these Agents and saves them as one Stash. Restore reopens each conversation.")
                        .textCase(nil)
                }
                Section {
                } footer: {
                    Text("Working and blocked Agents, Agents Resume can't list, and a Workspace's last tab stay open.")
                }
            }
            Button {
                console.beginStash(plan, title: request.title)
                dismiss()
            } label: {
                Text(goes.count == 1 ? String(localized: "Stash 1 Agent") : String(localized: "Stash \(goes.count) Agents"))
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(goes.isEmpty)
            .padding()
            .accessibilityIdentifier("console.stash.confirm")
        }
    }

    private func row(_ item: StashPlan.Item) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.stay == nil ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(item.stay == nil ? Color.accentColor : Color.secondary)
            if let kind = SupportedAgentKind(rawValue: item.agent.agent.kind) {
                AgentKindBadge(kind: kind, size: 28)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.agent.agent.displayName)
                    .foregroundStyle(item.stay == nil ? .primary : .secondary)
                    .lineLimit(1)
                switch item.stay {
                case nil: Text("Idle").foregroundStyle(.secondary)
                case .working: Text("Working · stays open").foregroundStyle(.orange)
                case .blocked: Text("Needs you · stays open").foregroundStyle(.orange)
                case .lastTab: Text("Last tab · stays open").foregroundStyle(.orange)
                case .unsaved: Text("Resume can't list it · stays open").foregroundStyle(.orange)
                }
            }
            .font(.subheadline)
        }
    }
}

struct StashUndoBar: View {
    let pending: PendingStash
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Stashed \(pending.closes.count) from \(pending.title)")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if pending.stayingCount > 0 {
                    Text("\(pending.stayingCount) left open")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button("Undo", action: onUndo)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .accessibilityIdentifier("console.stashUndoBar.undo")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(.regularMaterial, in: .rect(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .frame(maxWidth: 520)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("console.stashUndoBar")
    }
}

struct StashesView: View {
    let hosts: [Host]
    let console: ConsoleStore
    @State private var model: StashRestoreModel
    @Environment(\.dismiss) private var dismiss

    init(hosts: [Host], console: ConsoleStore) {
        self.hosts = hosts
        self.console = console
        _model = State(initialValue: StashRestoreModel(hosts: hosts, console: console))
    }

    var body: some View {
        let choices = LaunchHostChoice.grouped(hosts)
        let sections = choices.map { ($0, console.stashes.stashes(on: $0.id)) }.filter { !$0.1.isEmpty }
        NavigationStack {
            List {
                ForEach(sections, id: \.0.id) { choice, stashes in
                    ForEach(stashes) { stash in
                        StashCard(stash: stash, hostName: choice.name, model: model)
                    }
                }
                if !sections.isEmpty {
                    Section {
                    } footer: {
                        Text("Restored Agents get a new name and pane. Custom names, splits and running background work don't come back. A Stash is kept on this device.")
                    }
                }
            }
            .overlay {
                if sections.isEmpty {
                    ContentUnavailableView(
                        "No Stashes", systemImage: "tray",
                        description: Text("Stash a Workspace's idle Agents from its card, and they are saved here."))
                }
            }
            .navigationTitle("Stashes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(model.restoringID != nil)
                }
            }
        }
        .interactiveDismissDisabled(model.restoringID != nil)
        .task { await model.readTitles(of: sections.flatMap(\.1)) }
    }
}

private struct StashCard: View {
    let stash: Stash
    let hostName: String
    let model: StashRestoreModel

    var body: some View {
        let restoring = model.restoringID == stash.id
        Section {
            ForEach(stash.agents) { agent in
                agentRow(agent)
            }
            HStack {
                Button {
                    Task { await model.restoreAll(stash) }
                } label: {
                    if restoring {
                        ProgressView()
                    } else {
                        Text("Restore All")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.restoringID != nil)
                .accessibilityIdentifier("console.stashes.restoreAll")
                Spacer()
                Button("Delete", role: .destructive) { model.delete(stash) }
                    .buttonStyle(.borderless)
                    .disabled(model.restoringID != nil)
            }
        } header: {
            VStack(alignment: .leading, spacing: 2) {
                Text(stash.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                if model.attempted(stash) {
                    Text("\(model.restoredCount(in: stash)) of \(stash.agents.count) restored")
                        .foregroundStyle(.orange)
                } else {
                    Text(
                        "\(hostName) · \(stash.createdAt.formatted(.relative(presentation: .named)))"
                    )
                }
            }
            .font(.subheadline)
            .textCase(nil)
        }
    }

    @ViewBuilder
    private func agentRow(_ agent: StashedAgent) -> some View {
        let outcome = model.outcomes[stash.id]?[agent.id]
        HStack(alignment: .top, spacing: 12) {
            if let program = ResumableProgram(rawValue: agent.program) {
                AgentKindBadge(kind: program.agentKind, size: 28)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(agent.displayTitle)
                    .lineLimit(1)
                switch outcome {
                case nil:
                    if let directory = agent.directory {
                        Text(RemoteHostPath.lastComponent(of: directory))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                case .restoring:
                    Text("Restoring…").font(.footnote).foregroundStyle(.secondary)
                case .restored(let workspace):
                    if let workspace {
                        Text("Back in \(workspace)").font(.footnote).foregroundStyle(.green)
                    } else {
                        Text("Restored").font(.footnote).foregroundStyle(.green)
                    }
                case .alreadyOpen:
                    Text("Already open").font(.footnote).foregroundStyle(.green)
                case .missing:
                    Text("No longer on \(hostName). Resume can't find it.")
                        .font(.footnote).foregroundStyle(.errorInk)
                    Button("Remove") { model.remove(agent, from: stash) }
                        .font(.footnote)
                        .buttonStyle(.borderless)
                case .failed(let message):
                    Text(message).font(.footnote).foregroundStyle(.errorInk)
                }
            }
            Spacer(minLength: 0)
            if case .restored = outcome {
                Image(systemName: "checkmark").foregroundStyle(.green)
            }
        }
    }
}
