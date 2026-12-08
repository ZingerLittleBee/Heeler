import SwiftUI
import HeelerCore
import HeelerDomain

/// Picks one field for one side of a row slot and saves it at once. On a Host
/// following a plugin every side offers herdr fields, Heeler fields, and custom
/// `$` plugin fields; on any other Host, its fields and its Terminals' labels.
/// Neither offers a field already on either side of the slot, and only the
/// right offers the Status Badge and the Changes totals.
struct AgentListFieldsAddFieldSheet: View {
    let editor: AgentListFieldsEditor
    let destination: AgentListFieldsEditorDestination
    var hostName: String = ""
    var followsPlugin = true
    var labelKeys: [String] = []
    @Environment(\.dismiss) private var dismiss
    @State private var customName = ""
    @State private var labelName = ""

    private var layout: AgentRowLayout { editor.layout(for: destination.hostID) }
    private var rows: [AgentRow] { AgentLayoutTokensEditing.rows(destination.side, of: layout) }
    private var tokens: AgentRow { AgentLayoutTokensEditing.row(destination.rowIndex, in: rows) }
    /// Both sides: a field sits on one side of a slot at most.
    private var slotFields: AgentRow { AgentLayoutTokensEditing.slotFields(destination.rowIndex, of: layout) }
    private var canAddField: Bool {
        editor.syncStates[destination.hostID] != .syncing
            && AgentLayoutTokensEditing.canAddField(to: tokens, rows: rows, rowIndex: destination.rowIndex)
    }
    private var offer: AgentLayoutFieldOffer {
        AgentLayoutFieldOffer(
            row: slotFields, side: destination.side, followsPlugin: followsPlugin, labelKeys: labelKeys)
    }
    private var subtitle: String {
        AgentLayoutTokensEditing.navigationSubtitle(
            hostName: hostName, rowIndex: destination.rowIndex, side: destination.side,
            followsPlugin: followsPlugin)
    }

    var body: some View {
        NavigationStack {
            List {
                let offer = self.offer
                if !offer.hasBuiltins {
                    Section {
                        Text("Every built-in field is already in this row.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    if !offer.herdrFields.isEmpty {
                        Section {
                            ForEach(offer.herdrFields, id: \.self) { @Sendable token in
                                MainActorContent { fieldButton(for: token) }
                            }
                        } header: {
                            Text("Herdr fields")
                        }
                    }
                    if !offer.heelerFields.isEmpty {
                        Section {
                            ForEach(offer.heelerFields, id: \.self) { @Sendable token in
                                MainActorContent { fieldButton(for: token) }
                            }
                        } header: {
                            Text("Heeler fields")
                        } footer: {
                            Text("These fields exist only in Heeler.")
                        }
                    }
                    if !offer.hostFields.isEmpty {
                        Section {
                            ForEach(offer.hostFields, id: \.self) { @Sendable token in
                                MainActorContent { fieldButton(for: token) }
                            }
                        }
                    }
                }
                if offer.acceptsPluginFields {
                    Section {
                        TextField("$custom_name", text: $customName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .fontDesign(.monospaced)
                        Button("Add Custom Field") {
                            guard let token = AgentLayoutTokensEditing.customToken(
                                from: customName, alreadyIn: slotFields)
                            else { return }
                            add(token)
                        }
                        .disabled(
                            AgentLayoutTokensEditing.customToken(from: customName, alreadyIn: slotFields) == nil
                                || !canAddField)
                    } header: {
                        Text("Custom field")
                    } footer: {
                        Text("Custom names start with $ and contain 1–32 letters, digits, underscores or hyphens. Values come from Herdr plugins and display as plain text.")
                    }
                    Section {
                        EmptyView()
                    } footer: {
                        Text(AgentLayoutTokensEditing.addFieldFooter(
                            rowIndex: destination.rowIndex, side: destination.side))
                    }
                } else {
                    Section {
                        ForEach(offer.labelFields, id: \.self) { @Sendable token in
                            MainActorContent { fieldButton(for: token) }
                        }
                        TextField("Label name", text: $labelName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .fontDesign(.monospaced)
                        Button("Add Label") {
                            guard let token = AgentLayoutTokensEditing.labelToken(
                                from: labelName, alreadyIn: slotFields)
                            else { return }
                            add(token)
                        }
                        .disabled(
                            AgentLayoutTokensEditing.labelToken(from: labelName, alreadyIn: slotFields) == nil
                                || !canAddField)
                    } header: {
                        Text("Terminal labels")
                    } footer: {
                        Text("Values come from each Terminal's labels and display as plain text.")
                    }
                }
            }
            .listSectionSpacing(.compact)
            .navigationTitle("Add to Row \(destination.rowIndex + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                // Host and slot context under the title, not as a list section
                // that would push the fields down the page.
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text("Add to Row \(destination.rowIndex + 1)")
                            .font(.headline)
                        if !subtitle.isEmpty {
                            Text(verbatim: subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .disabled(!canAddField)
        }
    }

    /// Plain, not tinted: the row reads as content with one blue affordance.
    private func fieldButton(for token: AgentRowToken) -> some View {
        Button {
            add(token)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: token.rawValue)
                        .fontDesign(.monospaced)
                        .foregroundStyle(Color.primary)
                    Text(AgentLayoutTokensEditing.description(for: token))
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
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
        .accessibilityLabel(
            String(localized: "\(token.rawValue), \(AgentLayoutTokensEditing.description(for: token))"))
        .accessibilityAddTraits(.isButton)
    }

    /// Closes after a saved change and after a refused one, whose message
    /// waits on the page behind the sheet; a no-op keeps the sheet open.
    private func add(_ token: AgentRowToken) {
        let added = AgentLayoutTokensEditing.add(
            token, editor: editor, hostID: destination.hostID, rowIndex: destination.rowIndex,
            side: destination.side)
        if added || editor.errorMessage != nil {
            dismiss()
        }
    }
}
