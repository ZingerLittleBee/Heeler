import SwiftUI
import HeelerCore
import HeelerDomain

extension ComposerButton {
    var title: String {
        switch self {
        case .add: String(localized: "Add")
        case .commandMode: String(localized: "Command Mode")
        case .links: String(localized: "Attach Links")
        case .sendTo: String(localized: "Send To")
        case .model: String(localized: "Model")
        case .effort: String(localized: "Effort")
        case .voice: String(localized: "Voice Input")
        }
    }

    var systemImage: String {
        switch self {
        case .add: "plus"
        case .commandMode: "exclamationmark"
        case .links: "link"
        case .sendTo: "arrowshape.turn.up.right"
        case .model: "cpu"
        case .effort: "brain"
        case .voice: "mic"
        }
    }
}

private enum ComposerButtonsCopy {
    static let noHosts = String(localized: "Add a Host to choose its Composer Buttons.")
    static let listIntro =
        String(localized: "Each Host decides which buttons sit around the Composer in Chat and where. Open a Host to change them.")
    static let detailIntro =
        String(localized: "Tap a button to move it, hide it or show it. Changes save right away.")
    static let unfolded =
        String(localized: "The Composer shows only Add and Voice Input while its text is folded. A button an Agent's program does not support stays hidden for that Agent.")
    static let keysNote =
        String(localized: "Optional. Key buttons sit beside Send and press keys in the Agent's program, such as Shift+Tab or Esc. They are hidden while the text is folded and are not in Side Chat. Apply to All Hosts copies them too.")
    static let keyInvalid = String(localized: "These keys are not valid, so the key button was not saved.")
    static func keysFull(_ limit: Int) -> String {
        String(localized: "A Host keeps at most \(limit) key buttons.")
    }
    static let unreadableTitle = String(localized: "Saved buttons can’t be read")
    static let unreadable =
        String(localized: "Heeler kept the saved data untouched. Every Host shows the standard buttons, and editing is paused until you reset.")
    static let unreadableEdit =
        String(localized: "The saved Composer Buttons could not be read. Nothing was changed. Reset Saved Buttons to start over.")
    static let notSaved = String(localized: "These buttons could not be saved.")
    static let resetConfirmation =
        String(localized: "The unreadable saved buttons are deleted. Every Host returns to the standard buttons and can be edited again.")

    static func applyConfirmation(hostName: String, otherHosts: Int) -> String {
        otherHosts == 1
            ? String(localized: "The other Host's buttons are replaced with \(hostName)'s and saved right away. Changes you make here later stay on \(hostName).")
            : String(localized: "The other \(otherHosts) Hosts' buttons are replaced with \(hostName)'s and saved right away. Changes you make here later stay on \(hostName).")
    }

    static func applied(_ changed: Int) -> String {
        switch changed {
        case 0: String(localized: "Every other Host already uses these buttons.")
        case 1: String(localized: "Applied to 1 other Host.")
        default: String(localized: "Applied to \(changed) other Hosts.")
        }
    }
}

struct ComposerButtonsSettingsView: View {
    let console: ConsoleStore
    let hosts: [Host]

    var body: some View {
        Group {
            if hosts.isEmpty {
                ContentUnavailableView {
                    Label("No Hosts", systemImage: "desktopcomputer")
                } description: {
                    Text(ComposerButtonsCopy.noHosts)
                }
            } else {
                hostList
            }
        }
        .navigationTitle("Composer Buttons")
        .navigationBarTitleDisplayMode(.large)
    }

    private var hostList: some View {
        List {
            Section {
                Text(ComposerButtonsCopy.listIntro)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 0, trailing: 4))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listSectionSeparator(.hidden)
            ForEach(hosts) { @Sendable host in
                MainActorContent { hostRow(host) }
            }
            ComposerButtonsErrorView(store: console.composerButtons)
        }
        .composerButtonsPage()
    }

    private func hostRow(_ host: Host) -> some View {
        Section {
            NavigationLink {
                ComposerButtonsHostDetailView(host: host, console: console, hosts: hosts)
            } label: {
                Text(verbatim: host.displayName)
                    .font(.body)
                    .foregroundStyle(.primary)
            }
            .listRowInsets(AgentListFieldsChrome.headerInsets)
            .agentListHostSurface(isFirst: true, isLast: true)
            .accessibilityIdentifier("settings.composerButtons.host.\(host.id.uuidString)")
        }
        .listSectionSeparator(.hidden)
    }
}

private extension View {
    func composerButtonsPage() -> some View {
        listStyle(.plain)
            .listSectionSpacing(AgentListFieldsChrome.hostSpacing)
            .contentMargins(.horizontal, AgentListFieldsChrome.pageInset, for: .scrollContent)
            .readableColumnPage(contentMargin: AgentListFieldsChrome.pageInset)
            .scrollContentBackground(.hidden)
            .background(Color(uiColor: .systemGroupedBackground))
            .listRowSeparatorTint(Color(uiColor: .separator))
    }
}

struct ComposerButtonsHostDetailView: View {
    let host: Host
    let console: ConsoleStore
    let hosts: [Host]
    @State private var confirmingApply = false
    @State private var appliedMessage: String?
    @State private var errorMessage: String?
    @State private var keySheet: KeySheetDestination?

    private enum KeySheetDestination: Identifiable {
        case add
        case edit(ComposerKeyButton)

        var id: String {
            switch self {
            case .add: "add"
            case .edit(let button): button.id.uuidString
            }
        }
    }

    private var store: ComposerButtonLayoutStore { console.composerButtons }
    private var layout: ComposerButtonLayout { store.layout(for: host.id) }
    private var isEnabled: Bool { store.catalogLoadError == nil }

    var body: some View {
        List {
            Section {
                Text(ComposerButtonsCopy.detailIntro)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 0, trailing: 4))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listSectionSeparator(.hidden)
            Section {
                preview
                chipRow(title: "Left of the Text", buttons: layout.left, side: .left)
                chipRow(title: "Beside Send", buttons: layout.right, side: .right)
                chipRow(title: "Hidden", buttons: layout.hidden, side: nil)
                keyButtonsRow
                note
                if hosts.count > 1 { applyRow }
            }
            .listSectionSeparator(.hidden)
            if let errorMessage {
                Section {
                    Text(verbatim: errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.errorInk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            ComposerButtonsErrorView(store: store)
        }
        .composerButtonsPage()
        .navigationTitle(host.displayName)
        .navigationBarTitleDisplayMode(.large)
        .sheet(item: $keySheet) { destination in
            switch destination {
            case .add:
                ComposerKeyButtonSheet(editing: nil) { saveKey($0, isEdit: false) }
            case .edit(let button):
                ComposerKeyButtonSheet(editing: button) { saveKey($0, isEdit: true) }
            }
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Composer Preview")
                .font(.caption2.weight(.semibold))
                .tracking(0.5)
                .foregroundStyle(.tertiary)
                .textCase(.uppercase)
            ComposerButtonsPreview(layout: layout)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowInsets(AgentListFieldsChrome.previewInsets)
        .agentListHostSurface(isFirst: true, isLast: false, fill: AgentListFieldsChrome.previewFill)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Composer Preview")
    }

    private func chipRow(title: LocalizedStringKey, buttons: [ComposerButton], side: ComposerButtonSide?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.callout)
                .foregroundStyle(.primary)
            if buttons.isEmpty {
                Text("None")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            } else {
                ChipWrap(spacing: 5) {
                    ForEach(buttons, id: \.self) { button in
                        chip(button, in: side)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .listRowInsets(AgentListFieldsChrome.rowInsets)
        .agentListHostSurface(isFirst: false, isLast: false)
    }

    private var keyButtonsRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Key Buttons")
                    .font(.callout)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                Menu {
                    Button("Add Key Button", systemImage: "plus") { keySheet = .add }
                    Button("Add Common Keys", systemImage: "keyboard") {
                        commit { $0.addingKeys(from: ComposerKeyPreset.common) }
                    }
                } label: {
                    Label("Add", systemImage: "plus")
                        .font(.footnote.weight(.medium))
                        .frame(minHeight: 32)
                }
                .disabled(!isEnabled || !layout.canAddKey)
                .accessibilityIdentifier("settings.composerButtons.keys.add.\(host.id.uuidString)")
            }
            if layout.keys.isEmpty {
                Text("None")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            } else {
                ChipWrap(spacing: 5) {
                    ForEach(layout.keys) { @Sendable key in
                        MainActorContent { keyChip(key) }
                    }
                }
            }
            Text(ComposerButtonsCopy.keysNote)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .listRowInsets(AgentListFieldsChrome.rowInsets)
        .agentListHostSurface(isFirst: false, isLast: false)
    }

    private func keyChip(_ key: ComposerKeyButton) -> some View {
        Menu {
            Text(verbatim: key.chordsDescription)
            Button("Edit", systemImage: "pencil") { keySheet = .edit(key) }
            if layout.keys.first?.id != key.id {
                Button("Move Left", systemImage: "arrow.left") { commit { $0.shiftedKey(id: key.id, by: -1) } }
            }
            if layout.keys.last?.id != key.id {
                Button("Move Right", systemImage: "arrow.right") { commit { $0.shiftedKey(id: key.id, by: 1) } }
            }
            Button("Delete", systemImage: "trash", role: .destructive) { commit { $0.removingKey(id: key.id) } }
        } label: {
            Text(verbatim: key.displayLabel)
                .font(.caption)
                .foregroundStyle(AgentListFieldsChrome.chipInk)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .frame(minWidth: 26, minHeight: 26)
                .background(
                    RoundedRectangle(cornerRadius: AgentListFieldsChrome.chipRadius, style: .continuous)
                        .fill(AgentListFieldsChrome.chipFill))
                .overlay {
                    RoundedRectangle(cornerRadius: AgentListFieldsChrome.chipRadius, style: .continuous)
                        .strokeBorder(AgentListFieldsChrome.chipStroke, lineWidth: 0.5)
                }
        }
        .disabled(!isEnabled)
        .accessibilityLabel(Text(verbatim: key.accessibilityDescription))
        .accessibilityHint("Opens key button actions")
        .accessibilityIdentifier("settings.composerButtons.keys.chip.\(key.id.uuidString)")
    }

    private func saveKey(_ key: ComposerKeyButton, isEdit: Bool) -> String? {
        guard key.isValid else { return ComposerButtonsCopy.keyInvalid }
        if !isEdit, !layout.canAddKey { return ComposerButtonsCopy.keysFull(ComposerKeyButton.maxCount) }
        let next = isEdit ? layout.replacingKey(key) : layout.addingKey(key)
        do {
            try store.setLayout(next, for: host.id)
            errorMessage = nil
            appliedMessage = nil
            return nil
        } catch {
            return Self.message(for: error)
        }
    }

    private func chip(_ button: ComposerButton, in side: ComposerButtonSide?) -> some View {
        Menu {
            if let side {
                let siblings = layout.buttons(on: side)
                if siblings.first != button {
                    Button("Move Left", systemImage: "arrow.left") { commit { $0.shifted(button, by: -1) } }
                }
                if siblings.last != button {
                    Button("Move Right", systemImage: "arrow.right") { commit { $0.shifted(button, by: 1) } }
                }
                if button.canMoveAcross {
                    if side == .left {
                        Button("Move Beside Send", systemImage: "arrow.right.to.line") {
                            commit { $0.movedAcross(button) }
                        }
                    } else {
                        Button("Move to Left of the Text", systemImage: "arrow.left.to.line") {
                            commit { $0.movedAcross(button) }
                        }
                    }
                }
                Button("Hide", systemImage: "eye.slash") { commit { $0.hiding(button) } }
            } else {
                if button.canMoveAcross {
                    Button("Show Left of the Text", systemImage: "arrow.left.to.line") {
                        commit { $0.showing(button, on: .left) }
                    }
                }
                Button("Show Beside Send", systemImage: "arrow.right.to.line") {
                    commit { $0.showing(button, on: .right) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: button.systemImage)
                    .font(.system(.caption2).weight(.semibold))
                Text(verbatim: button.title)
                    .font(.caption)
            }
            .foregroundStyle(side == nil ? AgentListFieldsChrome.chipInkSecondary : AgentListFieldsChrome.chipInk)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .frame(minHeight: 26)
            .background(
                RoundedRectangle(cornerRadius: AgentListFieldsChrome.chipRadius, style: .continuous)
                    .fill(AgentListFieldsChrome.chipFill))
            .overlay {
                RoundedRectangle(cornerRadius: AgentListFieldsChrome.chipRadius, style: .continuous)
                    .strokeBorder(AgentListFieldsChrome.chipStroke, lineWidth: 0.5)
            }
        }
        .disabled(!isEnabled)
        .accessibilityHint("Opens button actions")
    }

    private var note: some View {
        Text(ComposerButtonsCopy.unfolded)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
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
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.composerButtons.appliedTip.\(host.id.uuidString)")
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
            }
            .buttonStyle(.borderless)
            .disabled(!isEnabled)
            .accessibilityIdentifier("settings.composerButtons.applyToAll.\(host.id.uuidString)")
            .confirmationDialog(
                "Apply these buttons to all Hosts?", isPresented: $confirmingApply, titleVisibility: .visible
            ) {
                Button(others == 1 ? "Apply to 1 Host" : "Apply to \(others) Hosts") { applyToAllHosts() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(verbatim: ComposerButtonsCopy.applyConfirmation(hostName: host.displayName, otherHosts: others))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowInsets(AgentListFieldsChrome.syncInsets)
        .listRowSeparator(.hidden)
        .agentListHostSurface(isFirst: false, isLast: true)
    }

    private func commit(_ change: (ComposerButtonLayout) -> ComposerButtonLayout) {
        let next = change(layout)
        guard next != layout else { return }
        do {
            try store.setLayout(next, for: host.id)
            errorMessage = nil
            appliedMessage = nil
        } catch {
            errorMessage = Self.message(for: error)
        }
    }

    private func applyToAllHosts() {
        do {
            let changed = try store.apply(from: host.id, to: hosts.map(\.id))
            appliedMessage = ComposerButtonsCopy.applied(changed)
            errorMessage = nil
        } catch {
            errorMessage = Self.message(for: error)
        }
    }

    private static func message(for error: any Error) -> String {
        error as? ComposerButtonLayoutStoreError == .catalogUnreadable
            ? ComposerButtonsCopy.unreadableEdit
            : ComposerButtonsCopy.notSaved
    }
}

private struct ComposerButtonsPreview: View {
    let layout: ComposerButtonLayout

    var body: some View {
        HStack(spacing: 6) {
            ForEach(layout.left, id: \.self) { glyph($0) }
            Text("Message Agent")
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(layout.keys.prefix(3)) { keyGlyph($0) }
            ForEach(layout.right, id: \.self) { glyph($0) }
            Image(systemName: "arrow.up")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color(uiColor: .systemBackground))
                .frame(width: 28, height: 28)
                .background(Color(uiColor: .label), in: Circle())
        }
    }

    private func keyGlyph(_ key: ComposerKeyButton) -> some View {
        Text(verbatim: key.displayLabel)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color(uiColor: .label).opacity(0.72))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(minWidth: 28, minHeight: 28)
            .background(Color(uiColor: .label).opacity(0.14), in: Capsule())
    }

    @ViewBuilder
    private func glyph(_ button: ComposerButton) -> some View {
        if button == .links {
            HStack(spacing: 3) {
                Image(systemName: button.systemImage)
                Text(verbatim: "2").monospacedDigit()
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color(uiColor: .label).opacity(0.72))
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(Color(uiColor: .label).opacity(0.14), in: Capsule())
        } else {
            Image(systemName: button.systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(uiColor: .label).opacity(0.72))
                .frame(width: 28, height: 28)
                .background(Color(uiColor: .label).opacity(0.14), in: Circle())
        }
    }
}

private struct ComposerButtonsErrorView: View {
    let store: ComposerButtonLayoutStore
    @State private var confirmingReset = false

    var body: some View {
        if store.catalogLoadError != nil {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text(ComposerButtonsCopy.unreadableTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    Text(ComposerButtonsCopy.unreadable)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Reset Saved Buttons", role: .destructive) {
                        confirmingReset = true
                    }
                    .buttonStyle(.bordered)
                    .font(.subheadline.weight(.medium))
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowInsets(AgentListFieldsChrome.noticeInsets)
                .listRowSeparator(.hidden)
                .agentListHostSurface(isFirst: true, isLast: true)
            }
            .listSectionSeparator(.hidden)
            .confirmationDialog(
                "Reset saved Composer Buttons?", isPresented: $confirmingReset, titleVisibility: .visible
            ) {
                Button("Reset Saved Buttons", role: .destructive) { store.resetUnreadableCatalog() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(ComposerButtonsCopy.resetConfirmation)
            }
        }
    }
}

struct ComposerKeyButtonSheet: View {
    let editing: ComposerKeyButton?
    let onSave: (ComposerKeyButton) -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var keysText: String
    @State private var label: String
    @State private var saveFailure: String?

    init(editing: ComposerKeyButton?, onSave: @escaping (ComposerKeyButton) -> String?) {
        self.editing = editing
        self.onSave = onSave
        _keysText = State(initialValue: editing?.names.joined(separator: " ") ?? "")
        _label = State(initialValue: editing?.label ?? "")
    }

    private var chords: [String]? { ComposerKeyButton.chords(from: keysText) }

    private var trimmedLabel: String? {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var body: some View {
        NavigationStack {
            List {
                presetSections
                customSection
                if let saveFailure {
                    Section {
                        Text(verbatim: saveFailure)
                            .font(.footnote)
                            .foregroundStyle(.errorInk)
                            .accessibilityIdentifier("settings.composerButtons.keySheet.failure")
                    }
                }
            }
            .listSectionSpacing(.compact)
            .navigationTitle(editing == nil ? Text("Add Key Button") : Text("Edit Key Button"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                if editing != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { saveCustom() }
                            .disabled(chords == nil)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var presetSections: some View {
        ForEach(ComposerKeyPreset.Group.allCases, id: \.self) { @Sendable group in
            MainActorContent {
                Section {
                    ChipWrap(spacing: 8, lineSpacing: 8) {
                        ForEach(ComposerKeyPreset.presets(in: group)) { @Sendable preset in
                            MainActorContent { presetChip(preset) }
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text(verbatim: Self.title(of: group))
                } footer: {
                    if group == .control {
                        Text("Ctrl+C and Ctrl+D interrupt or end the program they reach.")
                    }
                }
            }
        }
    }

    private func presetChip(_ preset: ComposerKeyPreset) -> some View {
        Button {
            choose(preset)
        } label: {
            Text(verbatim: preset.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: preset.title))
        .accessibilityHint(editing == nil ? Text("Adds this key button") : Text("Fills in the keys"))
        .accessibilityIdentifier("settings.composerButtons.keySheet.preset.\(preset.id)")
    }

    private var customSection: some View {
        Section {
            TextField("ctrl+enter, or several: esc esc", text: $keysText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .fontDesign(.monospaced)
                .submitLabel(.done)
                .accessibilityLabel("Keys")
                .accessibilityIdentifier("settings.composerButtons.keySheet.keys")
            TextField("Label (optional)", text: $label)
                .autocorrectionDisabled()
                .onChange(of: label) { _, next in
                    if next.count > ComposerKeyButton.maxLabelLength {
                        label = String(next.prefix(ComposerKeyButton.maxLabelLength))
                    }
                }
                .accessibilityIdentifier("settings.composerButtons.keySheet.label")
            if editing == nil {
                Button("Add Custom Key Button") { saveCustom() }
                    .disabled(chords == nil)
                    .accessibilityIdentifier("settings.composerButtons.keySheet.addCustom")
            }
        } header: {
            Text("Custom")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let problem = keysProblem {
                    Text(verbatim: problem)
                        .foregroundStyle(.errorInk)
                        .accessibilityIdentifier("settings.composerButtons.keySheet.problem")
                }
                Text("Chords look like ctrl+enter, shift+tab, alt+x or f5. Separate several chords with spaces; they are pressed in order, one to eight of them.")
                if let chords {
                    Text("Shown as \(ComposerKeyButton(keys: chords).autoLabel) when the label is empty.")
                }
                Text("Home, End, Page Up, Page Down, Insert and Delete do not work on a Host that uses herdr directly.")
            }
        }
    }

    private var keysProblem: String? {
        guard !keysText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, chords == nil else { return nil }
        if let word = ComposerKeyButton.firstInvalidChord(in: keysText) {
            return String(localized: "“\(word)” is not a key.")
        }
        return String(localized: "A key button presses at most \(ComposerKeyButton.maxChords) keys.")
    }

    private func choose(_ preset: ComposerKeyPreset) {
        if editing == nil {
            var button = preset.button()
            button.label = trimmedLabel
            finish(button)
        } else {
            keysText = preset.keys.joined(separator: " ")
        }
    }

    private func saveCustom() {
        guard let chords else { return }
        finish(ComposerKeyButton(id: editing?.id ?? UUID(), label: trimmedLabel, keys: chords))
    }

    private func finish(_ button: ComposerKeyButton) {
        if let failure = onSave(button) {
            saveFailure = failure
        } else {
            dismiss()
        }
    }

    private static func title(of group: ComposerKeyPreset.Group) -> String {
        switch group {
        case .enter: String(localized: "Enter")
        case .navigation: String(localized: "Tab, Esc and Arrows")
        case .control: String(localized: "Control")
        case .function: String(localized: "Function Keys")
        case .other: String(localized: "Other")
        }
    }
}
