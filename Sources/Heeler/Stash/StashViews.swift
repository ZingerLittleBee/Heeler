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
    @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = 24

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "archivebox")
                    .font(.caption.weight(.semibold))
                Text("\(count)")
                    .font(.subheadline)
                    .monospacedDigit()
            }
            .foregroundStyle(Color.secondary)
            .padding(.leading, 10)
            .padding(.trailing, 9)
            .frame(minHeight: height)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Stash idle Agents"))
        .accessibilityValue(Text("\(count)"))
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
                ToolbarItem(placement: .confirmationAction) {
                    Button("Stash") {
                        if let plan {
                            console.beginStash(plan, title: request.title)
                            dismiss()
                        }
                    }
                    .disabled(plan?.goes.isEmpty ?? true)
                    .accessibilityIdentifier("console.stash.confirm")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task { plan = await console.stashPlan(for: request.agents) }
    }

    private func content(_ plan: StashPlan) -> some View {
        List {
            if !plan.goes.isEmpty {
                Section {
                    ForEach(plan.goes) { row($0) }
                } header: {
                    Text(plan.goes.count == 1 ? String(localized: "Closes 1 Agent") : String(localized: "Closes \(plan.goes.count) Agents"))
                } footer: {
                    Text("They are saved as one Stash. Restore reopens each conversation.")
                }
            }
            if !plan.stays.isEmpty {
                Section {
                    ForEach(plan.stays) { row($0) }
                } header: {
                    Text("Stay open")
                } footer: {
                    Text("Working and blocked Agents, Agents Resume can't list, and a Workspace's last tab stay open.")
                }
            }
        }
    }

    private func row(_ item: StashPlan.Item) -> some View {
        HStack(spacing: 12) {
            if let kind = SupportedAgentKind(rawValue: item.agent.agent.kind) {
                AgentKindBadge(kind: kind, size: 28)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.agent.agent.displayName)
                    .lineLimit(1)
                Group {
                    switch item.stay {
                    case nil:
                        if item.statusIsUnknown {
                            Text("Status unknown")
                        } else {
                            Text("Idle")
                        }
                    case .working: Text("Working")
                    case .blocked: Text("Needs you")
                    case .lastTab: Text("Last tab")
                    case .unsaved: Text("Resume can't list it")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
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
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .disabled(model.restoringID != nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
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
            Button {
                Task { await model.restoreAll(stash) }
            } label: {
                HStack {
                    Label("Restore All", systemImage: "arrow.uturn.backward")
                    Spacer()
                    if restoring { ProgressView() }
                }
            }
            .disabled(model.restoringID != nil)
            .accessibilityIdentifier("console.stashes.restoreAll")
            Button(role: .destructive) {
                model.delete(stash)
            } label: {
                Label("Delete", systemImage: "trash")
                    .foregroundStyle(.red)
            }
            .disabled(model.restoringID != nil)
        } header: {
            VStack(alignment: .leading, spacing: 2) {
                Text(stash.title)
                    .font(.subheadline.weight(.semibold))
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
        } footer: {
            Text("Delete removes only this Stash, not the original sessions. Each session can still be resumed on its own.")
        }
    }

    @ViewBuilder
    private func agentRow(_ agent: StashedAgent) -> some View {
        let outcome = model.outcomes[stash.id]?[agent.id]
        HStack(spacing: 12) {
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
