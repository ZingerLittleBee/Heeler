import SwiftUI
import HeelerCore
import HeelerDomain

struct ResumeConversationPreview: View {
    let store: ResumeConversationStore
    let listed: ListedConversation

    @State private var preview: ChatCandidatePreview?
    @State private var workspaceID: String?
    @State private var newDirectory: String?
    @State private var choseWorkspace = false
    @State private var resumingTarget: Target?

    var body: some View {
        Group {
            switch preview {
            case nil:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unreadable(let message), .missing(let message):
                ContentUnavailableView(
                    "Can't Show This Conversation", systemImage: "exclamationmark.bubble",
                    description: Text(message))
            case .conversation(_, let entries):
                ChatPreviewTimeline(entries: entries)
            }
        }
        .safeAreaInset(edge: .bottom) { resumeBar }
        .alert(
            "Recreate This Directory?", isPresented: confirmsDirectory, presenting: missingDirectory
        ) { _ in
            Button("Recreate and Resume") {
                Task { await store.resume(listed, inWorkspace: workspaceID, recreatingDirectory: true) }
            }
            Button("Cancel", role: .cancel) {
                store.cancelDirectoryRecreation()
            }
        } message: { directory in
            Text(
                "\(store.displayPath(directory)) no longer exists on the Host. Heeler can create it again as an empty directory and resume \(program.displayName) there. Files that were in it don't come back."
            )
        }
        .modifier(ResumePreviewTitle(title: title, subtitle: subtitle))
        .navigationBarBackButtonHidden(store.isResuming)
        .task { preview = await store.preview(listed) }
        .onAppear {
            guard !choseWorkspace else { return }
            workspaceID = store.defaultWorkspaceID
            choseWorkspace = true
        }
        .onChange(of: store.selectedServerID) {
            workspaceID = store.defaultWorkspaceID
            newDirectory = nil
        }
    }

    private var title: String {
        if case .conversation(let title?, _) = preview, !title.isEmpty { return title }
        return store.title(of: listed)
    }

    private var subtitle: String {
        guard let directory = listed.conversation.directory else { return program.displayName }
        return String(localized: "\(program.displayName) · \(store.displayPath(directory))")
    }

    private var program: ResumableProgram { listed.conversation.program }

    private var isResumingThis: Bool {
        switch store.resumeState {
        case .resuming(let id): id == listed.id
        case .started: true
        default: false
        }
    }

    private var missingDirectory: String? {
        guard case .confirmingDirectory(let id, let directory) = store.resumeState, id == listed.id else { return nil }
        return directory
    }

    private var confirmsDirectory: Binding<Bool> {
        Binding(
            get: { missingDirectory != nil },
            set: { shown in
                if !shown { store.cancelDirectoryRecreation() }
            })
    }

    private var failure: String? {
        guard case .failed(let id, let message) = store.resumeState, id == listed.id else { return nil }
        return message
    }

    @ViewBuilder
    private var resumeBar: some View {
        VStack(spacing: 10) {
            if store.offersServerChoice {
                serverPicker
            }
            if !program.keepsDirectory {
                workspacePicker
            }
            if let problem = failure ?? store.launchProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.errorInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button {
                resumingTarget = target
                Task { await store.resume(listed, inWorkspace: workspaceID, newWorkspaceDirectory: newDirectory) }
            } label: {
                Label(buttonTitle, systemImage: "play.fill")
                    .fontWeight(.semibold)
                    .opacity(isResumingThis ? 0 : 1)
                    .overlay {
                        if isResumingThis {
                            ProgressView()
                                .controlSize(.regular)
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
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .padding()
        .background(.bar)
    }

    private var serverPicker: some View {
        @Bindable var store = self.store
        return StartServerPicker(
            servers: store.serversForSelectedHost, selectedServerID: $store.selectedServerID,
            serverAvailabilities: store.serverAvailabilities, isCheckingServers: store.isCheckingServers,
            onCheckAgain: store.offersServerRecheck ? { Task { await store.recheckUnavailableServers() } } : nil,
            tintsValue: true)
        .disabled(store.isResuming)
    }

    private var workspacePicker: some View {
        StartWorkspacePicker(
            workspaces: store.workspaces,
            selectedWorkspaceID: workspaceID,
            directories: store.directories,
            newDirectory: newDirectory,
            isNewWorkspaceSelected: workspaceID == nil,
            canBrowse: store.selectedServerID != nil,
            onSelect: { workspaceID = $0 },
            onSelectDirectory: { path in
                store.directories.use(path)
                workspaceID = nil
                newDirectory = path
            },
            onSelectNewWorkspace: {
                workspaceID = nil
                newDirectory = nil
            },
            makeBrowser: makeDirectoryBrowser,
            home: home,
            tintsValue: true)
        .disabled(store.isResuming)
    }

    private var home: String? {
        store.home ?? store.selectedServerID.flatMap { store.console.knownHomeDirectory(on: $0) }
    }

    private func makeDirectoryBrowser() -> RemoteDirectoryBrowser? {
        guard let hostID = store.selectedServerID else { return nil }
        let console = store.console
        return RemoteDirectoryBrowser(
            initialPath: newDirectory,
            resolveHome: { try await console.remoteHomeDirectory(on: hostID) },
            list: { try await console.listRemoteDirectories(at: $0, on: hostID) })
    }

    private var canResume: Bool {
        guard store.launchProblem == nil else { return false }
        return program.keepsDirectory ? store.placement(for: listed) != nil : true
    }

    private var shownTarget: Target? {
        isResumingThis ? resumingTarget ?? target : target
    }

    private var buttonTitle: String {
        switch shownTarget {
        case .workspace(let label)?: String(localized: "Resume in \(label)")
        case .newWorkspace?, .homeWorkspace?: String(localized: "Resume in New Workspace")
        case nil: String(localized: "Resume")
        }
    }

    private var footnote: String {
        let name = program.displayName
        let account = store.accountName(of: listed)
        switch shownTarget {
        case .workspace(let label)?:
            if let account {
                return String(localized: "Opens \(name) in a new tab of Workspace \(label), with the \(account) Account.")
            }
            return String(localized: "Opens \(name) in a new tab of Workspace \(label).")
        case .newWorkspace(let path)?:
            if let account {
                return String(localized: "Opens \(name) in a new Workspace at \(path), with the \(account) Account.")
            }
            return String(localized: "Opens \(name) in a new Workspace at \(path).")
        case .homeWorkspace?:
            if let account {
                return String(localized: "Opens \(name) in a new Workspace in the Host's home directory, with the \(account) Account.")
            }
            return String(localized: "Opens \(name) in a new Workspace in the Host's home directory.")
        case nil:
            return String(localized: "Heeler couldn't tell which directory this conversation ran in, so it can't resume it.")
        }
    }

    private enum Target {
        case workspace(String)
        case newWorkspace(String)
        case homeWorkspace
    }

    private var target: Target? {
        if program.keepsDirectory {
            switch store.placement(for: listed) {
            case .workspace(let id, _):
                return .workspace(store.workspaceLabel(id) ?? id)
            case .newWorkspace(let directory):
                return .newWorkspace(store.displayPath(directory))
            case nil:
                return nil
            }
        }
        if let workspaceID, let label = store.workspaceLabel(workspaceID) { return .workspace(label) }
        if let newDirectory { return .newWorkspace(store.displayPath(newDirectory)) }
        return .homeWorkspace
    }
}

private struct ResumePreviewTitle: ViewModifier {
    let title: String
    let subtitle: String

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
                .navigationBarTitleDisplayMode(.inline)
        } else {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            Text(title).font(.headline).lineLimit(1)
                            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
        }
    }
}
