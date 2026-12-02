import SwiftUI

struct ResumeConversationPreview: View {
    let store: ResumeConversationStore
    let listed: ListedConversation

    @State private var preview: ChatCandidatePreview?
    @State private var workspaceID: String?
    @State private var choseWorkspace = false

    var body: some View {
        Group {
            switch preview {
            case nil:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unreadable(let message):
                ContentUnavailableView(
                    "Can't Show This Conversation", systemImage: "exclamationmark.bubble",
                    description: Text(message))
            case .conversation(_, let entries):
                ChatPreviewTimeline(entries: entries)
            }
        }
        .safeAreaInset(edge: .bottom) { resumeBar }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(store.isResuming)
        .task { preview = await store.preview(listed) }
        .onAppear {
            guard !choseWorkspace else { return }
            workspaceID = store.defaultWorkspaceID
            choseWorkspace = true
        }
    }

    private var title: String {
        if case .conversation(let title?, _) = preview, !title.isEmpty { return title }
        return store.title(of: listed)
    }

    private var program: ResumableProgram { listed.conversation.program }

    private var isResumingThis: Bool { store.resumeState == .resuming(listed.id) }

    private var failure: String? {
        guard case .failed(let id, let message) = store.resumeState, id == listed.id else { return nil }
        return message
    }

    @ViewBuilder
    private var resumeBar: some View {
        VStack(spacing: 10) {
            if !program.keepsDirectory {
                workspacePicker
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.errorInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button {
                Task { await store.resume(listed, inWorkspace: workspaceID) }
            } label: {
                ZStack {
                    Text(buttonTitle)
                        .opacity(isResumingThis ? 0 : 1)
                    if isResumingThis {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!canResume || store.isResuming)
            .accessibilityIdentifier("resume.start")
            Text(footnote)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding()
        .background(.bar)
    }

    private var workspacePicker: some View {
        LabeledContent("Workspace") {
            Picker("Workspace", selection: $workspaceID) {
                ForEach(store.workspaces) { workspace in
                    Text(workspace.label).tag(String?.some(workspace.id))
                }
                Text("New Workspace").tag(String?.none)
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
        .disabled(store.isResuming)
    }

    private var canResume: Bool {
        program.keepsDirectory ? store.placement(for: listed) != nil : true
    }

    private var buttonTitle: String {
        if program.keepsDirectory {
            switch store.placement(for: listed) {
            case .workspace(let id, _):
                if let label = store.workspaceLabel(id) { return String(localized: "Resume in \(label)") }
                return String(localized: "Resume")
            case .newWorkspace:
                return String(localized: "Resume in New Workspace")
            case nil:
                return String(localized: "Resume")
            }
        }
        if let workspaceID, let label = store.workspaceLabel(workspaceID) {
            return String(localized: "Resume in \(label)")
        }
        return String(localized: "Resume in New Workspace")
    }

    private var footnote: String {
        let name = program.displayName
        var sentences: [String] = []
        if program.keepsDirectory {
            switch store.placement(for: listed) {
            case .workspace(let id, let directory):
                let label = store.workspaceLabel(id) ?? ""
                let path = directory.map(store.displayPath) ?? ""
                sentences.append(String(localized: "Starts \(name) in a new tab of \(label), in \(path), where this conversation ran."))
            case .newWorkspace(let directory):
                sentences.append(
                    String(localized: "Creates a Workspace in \(store.displayPath(directory)), where this conversation ran, and starts \(name) there."))
            case nil:
                sentences.append(
                    String(localized: "Heeler couldn't tell which directory this conversation ran in, so it can't resume it."))
            }
        } else if let workspaceID, let label = store.workspaceLabel(workspaceID) {
            sentences.append(
                String(localized: "\(name) keeps conversations by ID, so it can resume this one in any Workspace. It starts in a new tab of \(label)."))
        } else {
            sentences.append(
                String(localized: "\(name) keeps conversations by ID, so it can resume this one in any Workspace. Heeler creates one in the Host's home directory."))
        }
        if let account = store.accountName(of: listed) {
            sentences.append(String(localized: "It uses the \(account) Account."))
        }
        return sentences.joined(separator: " ")
    }
}
