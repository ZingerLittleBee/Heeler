import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import HeelerCore
import HeelerDomain

struct AgentSurfaceModalState {
    var isSelectingPhoto = false
    var isTakingPhoto = false
    var isSelectingFile = false
    private(set) var draftKind = AgentComposerSession.DraftKind.message
    var selectedPhotos: [PhotosPickerItem] = []
    var isStartingAgent = false
    var tabRename: TabRenameRequest?
    var movePaneRequest: MovePaneRequest?
    var handOffRequest: HandOffRequest?
    var isManagingSnippets = false
    var isShowingSkillsPicker = false
    var viewingSkill: AgentSkill?
    var isRenamingAgent = false
    var titleRename: AgentTitleRenameStore?
    var isRenamingWorkspace = false
    var closeErrorMessage: String?
    var fileImportErrorMessage: String?

    mutating func present(
        _ sheet: WritableKeyPath<AgentSurfaceModalState, Bool>, for kind: AgentComposerSession.DraftKind = .message
    ) {
        draftKind = kind
        self[keyPath: sheet] = true
    }

    var isPresenting: Bool {
        isSelectingPhoto
            || isTakingPhoto
            || isSelectingFile
            || isStartingAgent
            || tabRename != nil
            || movePaneRequest != nil
            || handOffRequest != nil
            || isManagingSnippets
            || isShowingSkillsPicker
            || viewingSkill != nil
            || isRenamingAgent
            || titleRename != nil
            || isRenamingWorkspace
            || closeErrorMessage != nil
            || fileImportErrorMessage != nil
    }
}

struct AgentSurfaceSheetsModifier: ViewModifier {
    @Binding var modals: AgentSurfaceModalState
    var importsDrafts = true
    let agent: ConsoleAgent
    let console: ConsoleStore
    let terminal: TerminalSettings
    let hosts: [Host]
    let session: AgentComposerSession
    let skills: SkillsPaneStore?
    let onInsertSkill: (AgentSkill) -> Void
    let onInsertSnippet: (Snippet) -> Void
    let onSwitchAgent: (ConsoleAgent.ID) -> Void
    let onDismissCloseFailure: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        content
            .modifier(
                AgentDraftImportSheets(
                    modals: $modals, isActive: importsDrafts, terminal: terminal, session: session,
                    onInsertSnippet: onInsertSnippet))
            .modifier(TabRenameSheetPresenter(request: $modals.tabRename, console: console))
            .modifier(
                MovePaneSheetPresenter(request: $modals.movePaneRequest, console: console) { request, paneID in
                    onSwitchAgent(ConsoleAgent.ID(hostID: request.hostID, paneID: paneID))
                })
            .modifier(
                HandOffSheetPresenter(request: $modals.handOffRequest, console: console, hosts: hosts) { id in
                    onSwitchAgent(id)
                })
            .sheet(isPresented: $modals.isStartingAgent) {
                StartAgentView(
                    hosts: hosts,
                    console: console,
                    origin: StartAgentStore.LaunchOrigin(beside: agent, in: console),
                    onStarted: { onSwitchAgent($0) })
                .modifier(ConsoleSheetPresentationModifier(
                    presentation: ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass),
                    fitsContent: true))
            }
            .sheet(isPresented: $modals.isShowingSkillsPicker) {
                if let skills {
                    SkillsPickerView(
                        store: skills,
                        onInsert: onInsertSkill,
                        readSkill: { [console, agent] skill in
                            try await console.readSkillFile(path: skill.path, on: agent.hostID)
                        })
                    .modifier(ConsoleSheetPresentationModifier(
                        presentation: ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass)))
                }
            }
            .sheet(item: $modals.viewingSkill) { skill in
                SkillContentSheet(skill: skill) { [console, agent] in
                    try await console.readSkillFile(path: skill.path, on: agent.hostID)
                }
                .modifier(ConsoleSheetPresentationModifier(
                    presentation: ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass)))
            }
            .sheet(item: $modals.titleRename) { store in
                AgentTitleRenameSheet(store: store)
                    .modifier(ConsoleSheetPresentationModifier(
                        presentation: ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass)))
            }
            .sheet(isPresented: $modals.isRenamingAgent) {
                RenameSheetView(
                    title: String(localized: "Rename Agent"),
                    store: console.agentNameStore(for: agent, keepingTo: session.corePin))
                .modifier(ConsoleSheetPresentationModifier(
                    presentation: ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass)))
            }
            .sheet(isPresented: $modals.isRenamingWorkspace) {
                RenameSheetView(
                    title: String(localized: "Rename Workspace"),
                    store: RenameStore.workspace(
                        currentLabel: agent.workspaceLabel ?? ""
                    ) { [console, agent, corePin = session.corePin] label in
                        try await console.renameWorkspace(
                            agent.agent.workspaceID, label: label, on: agent.hostID, keepingTo: corePin)
                    })
                .modifier(ConsoleSheetPresentationModifier(
                    presentation: ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass)))
            }
            .alert(
                "Couldn't Close Agent",
                isPresented: Binding(
                    get: { modals.closeErrorMessage != nil },
                    set: { presented in
                        guard !presented else { return }
                        modals.closeErrorMessage = nil
                        onDismissCloseFailure()
                    })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(modals.closeErrorMessage ?? "")
            }
    }
}

struct AgentDraftImportSheets: ViewModifier {
    @Binding var modals: AgentSurfaceModalState
    let isActive: Bool
    let terminal: TerminalSettings
    let session: AgentComposerSession
    let onInsertSnippet: (Snippet) -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        content
            .photosPicker(
                isPresented: shown(\.isSelectingPhoto),
                selection: $modals.selectedPhotos,
                maxSelectionCount: 10,
                selectionBehavior: .ordered,
                matching: .any(of: [.images, .videos]))
            .onChange(of: modals.selectedPhotos) { _, items in
                guard isActive, !items.isEmpty else { return }
                modals.selectedPhotos = []
                session.enqueuePickedMedia(items.map(PickedMedia.from), into: modals.draftKind)
            }
            .fullScreenCover(isPresented: shown(\.isTakingPhoto)) {
                ComposerCameraView { selections in
                    session.enqueuePickedMedia(selections.map { .image($0) }, into: modals.draftKind)
                }
            }
            .fileImporter(
                isPresented: shown(\.isSelectingFile),
                allowedContentTypes: [.data]
            ) { result in
                switch result {
                case .success(let url):
                    session.staging(for: modals.draftKind).begin(.file(url))
                case .failure(let error):
                    modals.fileImportErrorMessage = error.localizedDescription
                }
            }
            .sheet(isPresented: shown(\.isManagingSnippets)) {
                SnippetsManagementView(store: terminal.snippets, onInsert: onInsertSnippet)
                    .modifier(ConsoleSheetPresentationModifier(
                        presentation: ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass)))
            }
            .alert(
                "Couldn't Import File",
                isPresented: Binding(
                    get: { isActive && modals.fileImportErrorMessage != nil },
                    set: { if !$0, isActive { modals.fileImportErrorMessage = nil } })
            ) {
                Button("OK", role: .cancel) { modals.fileImportErrorMessage = nil }
            } message: {
                Text(modals.fileImportErrorMessage ?? "")
            }
    }

    private func shown(_ modal: WritableKeyPath<AgentSurfaceModalState, Bool>) -> Binding<Bool> {
        Binding(
            get: { isActive && modals[keyPath: modal] },
            set: { if isActive { modals[keyPath: modal] = $0 } })
    }
}
