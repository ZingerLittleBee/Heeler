import SwiftUI
import HeelerCore

/// The full Snippets surface, presented as a sheet from Attach. Presenting it
/// resigns the terminal's first responder and takes the keyboard down; it
/// comes back on dismiss, which is what `allowsKeyboardActivation` in
/// `HeelerTerminalView` exists to guarantee.
struct SnippetsManagementView: View {
    let store: SnippetStore
    let onInsert: ((Snippet) -> Void)?
    @State private var query = ""
    @State private var editing: SnippetEditorTarget?
    @State private var editMode: EditMode = .inactive
    @Environment(\.dismiss) private var dismiss

    init(store: SnippetStore, onInsert: ((Snippet) -> Void)? = nil) {
        self.store = store
        self.onInsert = onInsert
    }

    var body: some View {
        NavigationStack {
            list
                .environment(\.editMode, $editMode)
                .navigationTitle("Snippets")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $query, prompt: String(localized: "Search Snippets"))
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("New Snippet", systemImage: "plus") {
                            editing = .new
                        }
                    }
                }
                .navigationDestination(item: $editing) { target in
                    SnippetEditorView(store: store, target: target)
                }
                .onChange(of: query.isEmpty) { _, isEmpty in
                    if !isEmpty, editMode.isEditing {
                        editMode = .inactive
                    }
                }
                .onChange(of: store.snippets.isEmpty) { _, isEmpty in
                    if isEmpty, editMode.isEditing {
                        editMode = .inactive
                    }
                }
        }
    }

    @ViewBuilder
    private var list: some View {
        let results = store.matching(query)
        if store.catalogLoadError != nil {
            ContentUnavailableView {
                Label("Snippets Unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text(
                    String(localized: "The saved Snippets could not be read. They have been left untouched rather than overwritten, so nothing is lost."))
            }
        } else if store.snippets.isEmpty {
            ContentUnavailableView {
                Label("No Snippets", systemImage: "quote.bubble")
            } description: {
                Text("Keep the phrases you send an Agent over and over, one tap away.")
            } actions: {
                Button("New Snippet") { editing = .new }
                    .buttonStyle(.borderedProminent)
            }
        } else if results.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            List {
                ForEach(results) { @Sendable snippet in
                    MainActorContent {
                        Button {
                            if editMode.isEditing {
                                editing = .existing(snippet)
                            } else if let onInsert {
                                onInsert(snippet)
                                dismiss()
                            } else {
                                editing = .existing(snippet)
                            }
                        } label: {
                            SnippetRow(snippet: snippet)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(snippet.displayTitle)
                        .accessibilityHint(
                            onInsert != nil && !editMode.isEditing
                                ? String(localized: "Inserts this Snippet without sending it")
                                : ""
                        )
                        .contextMenu {
                            Button("Edit", systemImage: "pencil") {
                                editing = .existing(snippet)
                            }
                            Button("Delete", systemImage: "trash", role: .destructive) {
                                try? store.remove(snippet.id)
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    for snippet in offsets.map({ results[$0] }) {
                        try? store.remove(snippet.id)
                    }
                }
                .onMove { source, destination in
                    // Reordering a filtered list would move the wrong rows, so
                    // it is offered only on the unfiltered one.
                    guard query.isEmpty else { return }
                    try? store.move(fromOffsets: source, toOffset: destination)
                }
            }
            .toolbar {
                if query.isEmpty {
                    ToolbarItem(placement: .topBarLeading) { EditButton() }
                }
            }
        }
    }
}

private struct SnippetRow: View {
    let snippet: Snippet

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(snippet.displayTitle)
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(snippet.displaySubtitle == nil ? 3 : 1)
                .multilineTextAlignment(.leading)
            if let subtitle = snippet.displaySubtitle {
                Text(subtitle)
                    .font(.caption)
                    .fontDesign(.monospaced)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }
}

enum SnippetEditorTarget: Hashable, Identifiable {
    case new
    case existing(Snippet)

    var id: Snippet.ID? {
        switch self {
        case .new: nil
        case .existing(let snippet): snippet.id
        }
    }
}

struct SnippetEditorView: View {
    let store: SnippetStore
    let target: SnippetEditorTarget

    @State private var title = ""
    @State private var body_ = ""
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isBodyFocused: Bool

    var body: some View {
        Form {
            Section {
                TextField("Optional", text: $title)
            } header: {
                Text("Title")
            } footer: {
                Text("A short name. Leave it empty and the Snippet's own text is its name.")
            }

            Section {
                TextField("What you want to say", text: $body_, axis: .vertical)
                    .lineLimit(4...12)
                    .fontDesign(.monospaced)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($isBodyFocused)
            } header: {
                Text("Text")
            } footer: {
                Text("Tapping this Snippet inserts the text. You still press Enter to send it.")
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.errorInk)
                }
            }
        }
        .navigationTitle(isNew ? String(localized: "New Snippet") : String(localized: "Edit Snippet"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .disabled(body_.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear {
            if case .existing(let snippet) = target {
                title = snippet.title
                body_ = snippet.body
            } else {
                isBodyFocused = true
            }
        }
    }

    private var isNew: Bool {
        if case .new = target { true } else { false }
    }

    private func save() {
        do {
            switch target {
            case .new:
                try store.add(Snippet.make(title: title, body: body_))
            case .existing(let snippet):
                try store.update(Snippet.make(id: snippet.id, title: title, body: body_))
            }
            dismiss()
        } catch {
            errorMessage = Self.message(for: error)
        }
    }

    private static func message(for error: any Error) -> String {
        switch error {
        case SnippetValidationError.emptyBody:
            String(localized: "A Snippet needs some text.")
        case SnippetValidationError.bodyTooLong(let limit):
            String(localized: "A Snippet can hold at most \(limit) characters.")
        case SnippetValidationError.unsupportedControlCharacters:
            // Refused here rather than at send time, where the user could no
            // longer do anything about it.
            String(localized: "This text contains control characters a terminal would read as commands. Remove them and try again.")
        case SnippetStoreError.catalogUnreadable:
            String(localized: "The saved Snippets could not be read, so nothing was changed.")
        default:
            String(localized: "The Snippet could not be saved.")
        }
    }
}
