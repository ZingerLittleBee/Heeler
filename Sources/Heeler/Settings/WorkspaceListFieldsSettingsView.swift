import SwiftUI
import HeelerCore
import HeelerDomain

struct WorkspaceListFieldsSettingsView: View {
    let store: WorkspaceRowLayoutStore
    let hosts: [Host]

    var body: some View {
        Group {
            if hosts.isEmpty {
                ContentUnavailableView {
                    Label("No Hosts", systemImage: "desktopcomputer")
                } description: {
                    Text("Add a Host to configure its Workspace rows.")
                }
            } else {
                List {
                    Section {
                        Text("Each Host decides which fields appear on its Workspace rows in Console. Open a Host to change them.")
                            .workspaceFieldsIntro()
                    }
                    .listSectionSeparator(.hidden)
                    ForEach(hosts) { @Sendable host in
                        MainActorContent {
                            Section {
                                NavigationLink {
                                    WorkspaceListFieldsHostDetailView(host: host, store: store, hosts: hosts)
                                } label: {
                                    Text(verbatim: host.displayName)
                                        .foregroundStyle(.primary)
                                }
                                .listRowInsets(AgentListFieldsChrome.headerInsets)
                                .agentListHostSurface(isFirst: true, isLast: true)
                                .accessibilityIdentifier("settings.workspaceList.host.\(host.id.uuidString)")
                            }
                            .listSectionSeparator(.hidden)
                        }
                    }
                    WorkspaceListFieldsCatalogNotice(store: store)
                }
                .workspaceFieldsPage()
            }
        }
        .navigationTitle("Workspace List Fields")
        .navigationBarTitleDisplayMode(.large)
    }
}

private struct WorkspaceListFieldsHostDetailView: View {
    let host: Host
    let store: WorkspaceRowLayoutStore
    let hosts: [Host]
    @State private var addingField: FieldSlot?
    @State private var confirmingApply = false
    @State private var appliedMessage: String?
    @State private var errorMessage: String?
    @State private var iconFile: String?
    @FocusState private var isIconFileFocused: Bool

    private var layout: WorkspaceRowLayout { store.layout(for: host.id) }
    private var icon: WorkspaceRowLayout.RepositoryIcon { layout.repositoryIcon ?? .init() }
    private var isEnabled: Bool { !store.catalogUnreadable && !store.isAwaitingProtectedData }
    private func availableFields(in slot: FieldSlot) -> [WorkspaceRowField] {
        let row = layout.rows[slot.index]
        let used = Set(row.leading + row.trailing)
        return WorkspaceRowField.allCases.filter { !used.contains($0) }
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Heeler's fields")
                    Text("Tap a field to remove it. Tap + to add one. Changes save right away.")
                }
                .workspaceFieldsIntro()
            }
            .listSectionSeparator(.hidden)
            Section {
                preview
                iconEditor
                ForEach(layout.rows.indices, id: \.self) { @Sendable index in
                    MainActorContent { rowEditor(index) }
                }
                note
                if hosts.count > 1 { applyRow }
            }
            .listSectionSeparator(.hidden)
            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.errorInk)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityIdentifier("settings.workspaceList.saveError")
            }
            WorkspaceListFieldsCatalogNotice(store: store)
        }
        .workspaceFieldsPage()
        .navigationTitle(host.displayName)
        .navigationBarTitleDisplayMode(.large)
        .sheet(item: $addingField) { slot in addFieldSheet(slot) }
        .onChange(of: layout) { appliedMessage = nil }
        .onChange(of: isIconFileFocused) { if !isIconFileFocused { saveIconFile() } }
        .onDisappear { saveIconFile() }
    }

    private var preview: some View {
        let machine = HostMachine.grouped(hosts).first { $0.contains(host.id) }
        let name = ConsoleWorkspaceListProjection.hostFieldName(
            for: host, hasMultipleServers: (machine?.servers.count ?? 0) > 1)
        return VStack(alignment: .leading, spacing: 7) {
            Text("Console Preview")
                .font(.caption2.weight(.semibold))
                .tracking(0.5)
                .foregroundStyle(.tertiary)
                .textCase(.uppercase)
            ConsoleWorkspaceListRow(
                previewHostName: name, layout: layout,
                image: icon.isEnabled ? ConsoleWorkspaceImages.sample(for: icon.file) : nil)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowInsets(AgentListFieldsChrome.previewInsets)
        .agentListHostSurface(isFirst: true, isLast: false, fill: AgentListFieldsChrome.previewFill)
        .allowsHitTesting(false)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.workspaceList.preview")
    }

    private var iconEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Icon")
                .font(.callout)
                .accessibilityAddTraits(.isHeader)
            iconOption("Letter", image: nil, enabled: false)
            iconOption("Image from Repository", image: ConsoleWorkspaceImages.sample(), enabled: true)
            if icon.isEnabled {
                LabeledContent {
                    TextField(text: Binding(get: { iconFile ?? icon.file }, set: { iconFile = $0 })) {
                        Text("File")
                    }
                    .multilineTextAlignment(.trailing)
                    .font(.system(.callout, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($isIconFileFocused)
                    .onSubmit {
                        saveIconFile()
                        isIconFileFocused = false
                    }
                    .accessibilityIdentifier("settings.workspaceList.icon.file")
                } label: {
                    Text("File")
                }
                Text("Path inside the repository. A Workspace without this file shows its letter.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(!isEnabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowInsets(AgentListFieldsChrome.rowInsets)
        .agentListHostSurface(isFirst: false, isLast: false)
    }

    private func iconOption(_ title: LocalizedStringKey, image: UIImage?, enabled: Bool) -> some View {
        Button {
            guard icon.isEnabled != enabled else { return }
            commit { $0.repositoryIcon = .init(isEnabled: enabled, file: normalizedIconFile) }
            iconFile = nil
        } label: {
            HStack(spacing: 8) {
                ConsoleWorkspaceListIcon(glyph: "H", color: 0x1B8A7E, size: 26, image: image)
                Text(title).foregroundStyle(.primary)
                Spacer()
                if icon.isEnabled == enabled {
                    Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(icon.isEnabled == enabled ? .isSelected : [])
        .accessibilityIdentifier(enabled ? "settings.workspaceList.icon.image" : "settings.workspaceList.icon.letter")
    }

    private var normalizedIconFile: String {
        let file = (iconFile ?? icon.file).trimmingCharacters(in: .whitespacesAndNewlines)
        return file.isEmpty ? WorkspaceRowLayout.RepositoryIcon.defaultFile : file
    }

    private func saveIconFile() {
        guard iconFile != nil, icon.isEnabled, isEnabled else { return }
        let file = normalizedIconFile
        if file != icon.file { commit { $0.repositoryIcon?.file = file } }
        iconFile = nil
    }

    private func rowEditor(_ index: Int) -> some View {
        let leading = FieldSlot(index: index, side: .leading)
        let trailing = FieldSlot(index: index, side: .trailing)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Row \(index + 1)")
                .font(.callout)
                .accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    chips(leading).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    chips(trailing).fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 5) {
                    chips(leading)
                    ViewThatFits(in: .horizontal) {
                        chips(trailing).fixedSize(horizontal: true, vertical: false)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        chips(trailing)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowInsets(AgentListFieldsChrome.rowInsets)
        .agentListHostSurface(isFirst: false, isLast: false)
        .accessibilityElement(children: .contain)
    }

    private func chips(_ slot: FieldSlot) -> some View {
        let fields = layout.rows[slot.index][keyPath: slot.fields]
        let canAdd = isEnabled && !availableFields(in: slot).isEmpty
        return ChipWrap(spacing: 5) {
            ForEach(fields) { field in
                Menu {
                    Button("Remove", systemImage: "trash", role: .destructive) {
                        commit { $0.rows[slot.index][keyPath: slot.fields].removeAll { $0 == field } }
                    }
                    .accessibilityIdentifier("settings.workspaceList.remove.\(field.rawValue)")
                } label: {
                    Text(verbatim: field.rawValue)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(AgentListFieldsChrome.chipInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .frame(minHeight: AgentListFieldsChrome.chipMinHeight)
                        .background(AgentListFieldsChrome.chipFill, in: chipShape)
                        .overlay { chipShape.strokeBorder(AgentListFieldsChrome.chipStroke, lineWidth: 0.5) }
                }
                .disabled(!isEnabled)
                .accessibilityHint("Opens field actions")
                .accessibilityIdentifier("settings.workspaceList.field.\(slot.id).\(field.rawValue)")
            }
            Button {
                addingField = slot
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "plus")
                        .font(.system(.caption2, design: .rounded).weight(.semibold))
                    if fields.isEmpty {
                        Text(slot.side == .leading ? String(localized: "Add field") : String(localized: "Right side"))
                            .font(.caption2)
                    }
                }
                .foregroundStyle(canAdd ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .frame(minHeight: AgentListFieldsChrome.chipMinHeight)
                .background(
                    chipShape.strokeBorder(
                        AgentListFieldsChrome.chipStroke, style: StrokeStyle(lineWidth: 0.5, dash: [3, 2])))
            }
            .buttonStyle(.plain)
            .disabled(!canAdd)
            .accessibilityLabel(
                slot.side == .leading
                    ? String(localized: "Add field to Row \(slot.index + 1)")
                    : String(localized: "Add field to the right of Row \(slot.index + 1)"))
            .accessibilityIdentifier("settings.workspaceList.add.\(slot.id)")
        }
    }

    private var chipShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: AgentListFieldsChrome.chipRadius, style: .continuous)
    }

    private func addFieldSheet(_ slot: FieldSlot) -> some View {
        NavigationStack {
            List {
                Section {
                    ForEach(availableFields(in: slot)) { field in
                        Button {
                            guard availableFields(in: slot).contains(field) else { return }
                            commit { $0.rows[slot.index][keyPath: slot.fields].append(field) }
                            addingField = nil
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: field.rawValue)
                                        .fontDesign(.monospaced)
                                        .foregroundStyle(.primary)
                                    Text(verbatim: description(for: field))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(.tint)
                                    .imageScale(.large)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!isEnabled)
                        .accessibilityIdentifier("settings.workspaceList.pick.\(field.rawValue)")
                    }
                } header: {
                    Text("Workspace fields")
                }
            }
            .navigationTitle("Add to Row \(slot.index + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { addingField = nil }
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text("Add to Row \(slot.index + 1)")
                            .font(.headline)
                        let name = host.displayName
                        Text(slot.side == .leading
                             ? String(localized: "\(name) · Left side")
                             : String(localized: "\(name) · Right side"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func description(for field: WorkspaceRowField) -> String {
        switch field {
        case .workspace: String(localized: "Workspace name")
        case .host: String(localized: "Host name")
        case .statusBadge: String(localized: "Number of blocked Agents")
        case .agentCount: String(localized: "Number of Agents")
        case .agents: String(localized: "Agent marks and status rings")
        case .path: String(localized: "Folder on the Host")
        }
    }

    private var note: some View {
        Text("Fields on a row's right side end its line. A field stays hidden when it has no data.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowInsets(AgentListFieldsChrome.slotsNoteInsets)
            .listRowSeparator(.hidden)
            .agentListHostSurface(isFirst: false, isLast: hosts.count <= 1)
    }

    private var applyRow: some View {
        let others = hosts.count - 1
        return VStack(alignment: .leading, spacing: 5) {
            if let appliedMessage {
                Text(verbatim: appliedMessage)
                    .font(.footnote)
                    .foregroundStyle(AgentListFieldsChrome.success)
                    .accessibilityIdentifier("settings.workspaceList.appliedTip.\(host.id.uuidString)")
            }
            Button {
                confirmingApply = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.on.square")
                        .font(.subheadline.weight(.medium))
                    Text("Apply to All Hosts")
                }
                .foregroundStyle(isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(!isEnabled)
            .accessibilityIdentifier("settings.workspaceList.applyToAll.\(host.id.uuidString)")
            .confirmationDialog(
                "Apply these fields to all Hosts?", isPresented: $confirmingApply, titleVisibility: .visible
            ) {
                Button {
                    applyToAllHosts()
                } label: {
                    Text(others == 1 ? String(localized: "Apply to 1 Host") : String(localized: "Apply to \(others) Hosts"))
                }
                .accessibilityIdentifier("settings.workspaceList.confirmApply")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(verbatim: AgentListFieldsCopy.applyConfirmation(hostName: host.displayName, otherHosts: others))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowInsets(AgentListFieldsChrome.syncInsets)
        .listRowSeparator(.hidden)
        .agentListHostSurface(isFirst: false, isLast: true)
    }

    private func commit(_ change: (inout WorkspaceRowLayout) -> Void) {
        var next = layout
        change(&next)
        do {
            try store.setLayout(next, for: host.id)
            errorMessage = nil
            appliedMessage = nil
        } catch {
            errorMessage = String(localized: "These fields could not be saved.")
        }
    }

    private func applyToAllHosts() {
        do {
            let changed = try store.apply(from: host.id, to: hosts.map(\.id))
            appliedMessage = AgentListFieldsCopy.applied(changed)
            errorMessage = nil
        } catch {
            appliedMessage = nil
            errorMessage = String(localized: "These fields could not be saved.")
        }
    }

    private struct FieldSlot: Identifiable {
        let index: Int
        let side: AgentRowSide

        var id: String { "\(index + 1).\(side == .leading ? "leading" : "trailing")" }
        var fields: WritableKeyPath<WorkspaceRowLayout.Row, [WorkspaceRowField]> {
            side == .leading ? \.leading : \.trailing
        }
    }
}

private struct WorkspaceListFieldsCatalogNotice: View {
    let store: WorkspaceRowLayoutStore
    @State private var confirmingReset = false

    var body: some View {
        if store.catalogUnreadable || store.isAwaitingProtectedData {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    if store.catalogUnreadable {
                        Label("Saved fields can’t be read", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                        Text("Heeler kept the saved data untouched. Every Host shows the standard Workspace fields until you reset.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button("Reset Saved Fields", role: .destructive) { confirmingReset = true }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("settings.workspaceList.resetSavedFields")
                    } else {
                        Text("Saved Workspace fields are unavailable until you unlock this device.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowInsets(AgentListFieldsChrome.noticeInsets)
                .listRowSeparator(.hidden)
                .agentListHostSurface(isFirst: true, isLast: true)
            }
            .listSectionSeparator(.hidden)
            .confirmationDialog(
                "Reset saved Workspace fields?", isPresented: $confirmingReset, titleVisibility: .visible
            ) {
                Button("Reset Saved Fields", role: .destructive) { store.resetUnreadableCatalog() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The unreadable saved fields are deleted. Every Host returns to the standard Workspace fields.")
            }
        }
    }
}

private extension View {
    func workspaceFieldsPage() -> some View {
        listStyle(.plain)
            .listSectionSpacing(AgentListFieldsChrome.hostSpacing)
            .contentMargins(.horizontal, AgentListFieldsChrome.pageInset, for: .scrollContent)
            .readableColumnPage(contentMargin: AgentListFieldsChrome.pageInset)
            .scrollContentBackground(.hidden)
            .background(Color(uiColor: .systemGroupedBackground))
            .listRowSeparatorTint(Color(uiColor: .separator))
    }

    func workspaceFieldsIntro() -> some View {
        font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 0, trailing: 4))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}
