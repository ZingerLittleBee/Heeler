import HeelerCore
import HeelerDomain
import SwiftUI

struct ConsoleWorkspaceGroupRequest: Identifiable {
    enum Subject {
        case new(members: [ConsoleWorkspaceEntry.ID])
        case edit(ConsoleWorkspaceGroup.ID)
    }

    let id = UUID()
    let subject: Subject

    static func new(_ members: ConsoleWorkspaceEntry.ID...) -> Self {
        Self(subject: .new(members: members))
    }

    static func edit(_ group: ConsoleWorkspaceGroup.ID) -> Self {
        Self(subject: .edit(group))
    }
}

struct ConsoleWorkspaceGroupPanel: View {
    private static let iconSide: CGFloat = 28
    private static let iconSpacing: CGFloat = 12

    let request: ConsoleWorkspaceGroupRequest
    let hosts: [Host]
    let console: ConsoleStore
    let presentation: ConsoleListPresentationStore

    @State private var name = ""
    @State private var picked: Set<ConsoleWorkspaceEntry.ID> = []
    @State private var firstMachineID: Host.ID?
    @State private var isReady = false
    @State private var savedBrowser: ConsoleWorkspaceBrowser?
    @FocusState private var isNaming: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var store: ConsoleWorkspaceGroupStore { console.workspaceGroups }

    private var editedGroupID: ConsoleWorkspaceGroup.ID? {
        guard case .edit(let id) = request.subject else { return nil }
        return id
    }

    private var editedGroup: ConsoleWorkspaceGroup? {
        editedGroupID.flatMap { store.group(with: $0) }
    }

    var body: some View {
        let browser = savedBrowser
            ?? ConsoleWorkspaceBrowser(hosts: hosts, console: console, presentation: presentation)
        let machine = machine(in: browser)
        NavigationStack {
            List {
                Section {
                    TextField("Name", text: $name)
                        .focused($isNaming)
                        .submitLabel(.done)
                        .onSubmit { isNaming = false }
                        .accessibilityIdentifier("workspace-group.name")
                }
                ForEach(ordered(browser.machines)) { @Sendable shown in
                    MainActorContent {
                        let isAvailable = machine.map { $0.id == shown.id } ?? true
                        Section(shown.name) {
                            ForEach(shown.entries) { @Sendable entry in
                                MainActorContent {
                                    choice(entry, currentGroup: browser.folder(of: entry.id))
                                        .disabled(!isAvailable)
                                        .opacity(isAvailable ? 1 : 0.35)
                                }
                            }
                        }
                    }
                }
                if editedGroupID != nil {
                    Section {
                        Button("Delete Group", role: .destructive) { delete(browser: browser) }
                            .accessibilityIdentifier("workspace-group.delete")
                    } footer: {
                        Text("Workspaces in this group are kept.")
                    }
                }
            }
            .listSectionSpacing(.compact)
            .scrollDismissesKeyboard(.immediately)
            .overlay {
                if browser.isEmpty { ContentUnavailableView("No Workspaces", systemImage: "folder") }
            }
            .navigationTitle(editedGroupID == nil ? String(localized: "New Group") : String(localized: "Edit Group"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar(browser: browser, machine: machine) }
        }
        .onAppear {
            guard !isReady else { return }
            isReady = true
            prepare(in: browser)
            firstMachineID = self.machine(in: browser)?.id
        }
    }

    private func ordered(_ machines: [ConsoleWorkspaceBrowser.Machine]) -> [ConsoleWorkspaceBrowser.Machine] {
        machines.filter { $0.id == firstMachineID } + machines.filter { $0.id != firstMachineID }
    }

    private func choice(
        _ entry: ConsoleWorkspaceEntry, currentGroup: ConsoleWorkspaceBrowser.Folder?
    ) -> some View {
        let isPicked = picked.contains(entry.id)
        return Button {
            if picked.remove(entry.id) == nil { picked.insert(entry.id) }
        } label: {
            HStack(spacing: Self.iconSpacing) {
                ConsoleRepositoryIconView(entry: entry, side: Self.iconSide, console: console)
                Text(verbatim: entry.title)
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let currentGroup, currentGroup.id != editedGroupID {
                    Text(verbatim: currentGroup.name)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isPicked ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .alignmentGuide(.listRowSeparatorLeading) { _ in Self.iconSide + Self.iconSpacing }
    }

    @ToolbarContentBuilder
    private func toolbar(
        browser: ConsoleWorkspaceBrowser, machine: ConsoleWorkspaceBrowser.Machine?
    ) -> some ToolbarContent {
        let isEmptied = editedGroupID != nil && picked.isEmpty
        let canSave = isEmptied
            || ConsoleWorkspaceGroup.normalizedName(name) != nil && machine != nil && !picked.isEmpty
        ToolbarItem(placement: .cancellationAction) {
            if #available(iOS 26.0, *) {
                Button(role: .close) { dismiss() }
            } else {
                Button("Cancel") { dismiss() }
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            Group {
                if #available(iOS 26.0, *) {
                    Button(role: .confirm) { save(browser: browser, machine: machine) }
                } else {
                    Button("Save") { save(browser: browser, machine: machine) }
                }
            }
            .disabled(!canSave)
            .accessibilityIdentifier("workspace-group.save")
        }
    }

    private func machine(in browser: ConsoleWorkspaceBrowser) -> ConsoleWorkspaceBrowser.Machine? {
        if editedGroupID != nil {
            return browser.machines.first {
                editedGroup?.belongs(to: $0.hostIDs) ?? ($0.id == firstMachineID)
            }
        }
        return picked.first.flatMap { browser.machine(of: $0) }
    }

    private func prepare(in browser: ConsoleWorkspaceBrowser) {
        switch request.subject {
        case .new(let members):
            picked = Set(members.compactMap { browser.entry($0)?.id })
            isNaming = !browser.isEmpty
        case .edit(let id):
            name = editedGroup?.name ?? ""
            picked = Set(browser.machines.flatMap(\.folders).first { $0.id == id }?.storedEntries.map(\.id) ?? [])
        }
    }

    private func delete(browser: ConsoleWorkspaceBrowser) {
        guard let editedGroupID else { return }
        savedBrowser = browser
        withAnimation(reduceMotion ? nil : .snappy) { store.deleteGroup(editedGroupID) }
        dismiss()
    }

    private func save(browser: ConsoleWorkspaceBrowser, machine: ConsoleWorkspaceBrowser.Machine?) {
        guard editedGroupID == nil || !picked.isEmpty else { return delete(browser: browser) }
        guard let machine else { return }
        savedBrowser = browser
        let chosen = machine.entries.filter { picked.contains($0.id) }
        if let editedGroup {
            store.renameGroup(editedGroup.id, to: name)
            let current = machine.folders.first { $0.id == editedGroup.id }?.storedEntries ?? []
            for entry in current where !picked.contains(entry.id) {
                store.remove(entry.memberIDs, fromGroupsOn: machine.hostIDs)
            }
            for entry in chosen where !current.contains(where: { $0.id == entry.id }) {
                store.assign(entry.memberIDs, to: editedGroup.id, hostIDs: machine.hostIDs)
            }
        } else {
            store.createGroup(
                name: name, hostIDs: machine.hostIDs, memberGroups: chosen.map(\.memberIDs))
        }
        store.deleteEmptyGroups()
        dismiss()
    }
}

struct ConsoleWorkspaceGroupMenu: View {
    let id: ConsoleWorkspaceGroup.ID
    let hostIDs: [Host.ID]
    let shownIDs: [ConsoleWorkspaceGroup.ID]
    let store: ConsoleWorkspaceGroupStore
    let onOpen: (ConsoleWorkspaceGroupRequest) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let index = shownIDs.firstIndex(of: id)
        Button("Edit Group…", systemImage: "pencil") { onOpen(.edit(id)) }
        if let index, shownIDs.count > 1 {
            Button("Move Up", systemImage: "arrow.up") { move(past: index - 1, landing: 0) }
                .disabled(index == 0)
            Button("Move Down", systemImage: "arrow.down") { move(past: index + 1, landing: 1) }
                .disabled(index == shownIDs.count - 1)
        }
        Divider()
        Button("Delete Group", systemImage: "trash", role: .destructive) {
            withAnimation(reduceMotion ? nil : .snappy) { store.deleteGroup(id) }
        }
    }

    private func move(past neighbor: Int, landing offset: Int) {
        let stored = store.groups(for: hostIDs).map(\.id)
        guard shownIDs.indices.contains(neighbor), let source = stored.firstIndex(of: id),
            let target = stored.firstIndex(of: shownIDs[neighbor])
        else { return }
        withAnimation(reduceMotion ? nil : .snappy) {
            store.moveGroups(on: hostIDs, fromOffsets: IndexSet(integer: source), toOffset: target + offset)
        }
    }
}

struct ConsoleWorkspaceGroupAssignmentMenu: View {
    let hostIDs: [Host.ID]
    let memberIDs: [ConsoleWorkspaceSection.ID]
    let byLead: ConsoleDisplayedGroup?
    let store: ConsoleWorkspaceGroupStore
    let onOpen: (ConsoleWorkspaceGroupRequest) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let groups = store.groups(for: hostIDs)
        let choice = ConsoleWorkspaceGroupChoice(
            stored: store.group(containing: memberIDs, on: hostIDs), byLead: byLead)
        let current = choice.selected
        if groups.isEmpty {
            newGroupButton
        } else {
            Menu("Move to Group", systemImage: "square.grid.2x2") {
                Picker(
                    "Move to Group",
                    selection: Binding(get: { current?.id }, set: { move(to: $0) })
                ) {
                    ForEach(groups) { @Sendable group in
                        Text(verbatim: group.name).tag(Optional(group.id))
                    }
                    if choice.offersNoGroup {
                        Text("No Group").tag(ConsoleWorkspaceGroup.ID?.none)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                newGroupButton
            }
            if let current {
                Button("Edit \(current.name)…", systemImage: "pencil") { onOpen(.edit(current.id)) }
            }
        }
    }

    private var newGroupButton: some View {
        Button {
            onOpen(ConsoleWorkspaceGroupRequest(subject: .new(members: memberIDs.prefix(1).map { $0 })))
        } label: {
            ConsoleNewGroupLabel()
        }
    }

    private func move(to id: ConsoleWorkspaceGroup.ID?) {
        withAnimation(reduceMotion ? nil : .snappy) {
            store.place(memberIDs, in: id, hostIDs: hostIDs)
        }
    }
}

struct ConsoleNewGroupLabel: View {
    var body: some View {
        Label {
            Text("New Group…")
        } icon: {
            Image(uiImage: Self.glyph)
        }
    }

    private static let side: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 18.5 : 22

    private static let glyph = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
        context.cgContext.scaleBy(x: side / 22, y: side / 22)
        UIColor.black.setStroke()
        for corner in [CGPoint(x: 2, y: 2), CGPoint(x: 12.4, y: 2), CGPoint(x: 2, y: 12.4)] {
            let slot = UIBezierPath(
                roundedRect: CGRect(origin: corner, size: CGSize(width: 7.6, height: 7.6)), cornerRadius: 2)
            slot.lineWidth = 1.6
            slot.stroke()
        }
        let plus = UIBezierPath()
        plus.move(to: CGPoint(x: 16.2, y: 12.8))
        plus.addLine(to: CGPoint(x: 16.2, y: 19.6))
        plus.move(to: CGPoint(x: 12.8, y: 16.2))
        plus.addLine(to: CGPoint(x: 19.6, y: 16.2))
        plus.lineWidth = 1.8
        plus.lineCapStyle = .round
        plus.stroke()
    }
    .withRenderingMode(.alwaysTemplate)
}
