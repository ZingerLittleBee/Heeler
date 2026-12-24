import SwiftUI
import HeelerCore
import HeelerDomain

/// Browses remote folders and selects a Workspace draft, or an Account's
/// directory. Starting the Agent remains a separate action on the
/// owning New Agent form.
struct RemoteDirectoryBrowserView: View {
    /// What the chosen folder is for, which sets the sheet's words.
    enum Purpose {
        /// A new Workspace's or Terminal's directory, filled into a form.
        case workspace
        /// A harness's Account, added as soon as it is chosen.
        case account(SupportedAgentKind)

        var title: String {
            switch self {
            case .workspace: String(localized: "Browse Directories")
            case .account: String(localized: "Choose Directory")
            }
        }

        var useTitle: String {
            switch self {
            case .workspace: String(localized: "Select")
            case .account: String(localized: "Add")
            }
        }

        var useLabel: String {
            switch self {
            case .workspace: String(localized: "Select folder")
            case .account: String(localized: "Add folder as an Account")
            }
        }

        var emptyDescription: String {
            switch self {
            case .workspace: String(localized: "You can select this folder for the new Workspace.")
            case .account(let kind): String(localized: "You can add this folder as a \(kind.displayName) Account.")
            }
        }

        /// Whether the sheet offers to hide dot folders. An Account's
        /// directory usually is one, so its sheet always lists them.
        var offersHidingDotFolders: Bool {
            if case .workspace = self { true } else { false }
        }
    }

    /// The defaults key for hiding dot folders while browsing for a
    /// Workspace. Hidden unless the user shows them.
    static let hidesDotFoldersKey = "directory-browser.hides-dot-folders"

    /// One listed folder, read before the rows are built.
    private struct Row: Hashable, Sendable {
        let name: String
        let isSymbolicLink: Bool
    }

    @Bindable var browser: RemoteDirectoryBrowser
    var purpose = Purpose.workspace
    var directories: WorkspaceDirectories?
    var home: String?
    /// The owner is still acting on the folder it was given.
    var isUsing = false
    var isEmbedded = false
    var onUse: (String) -> Void
    @State private var isFiltering = false
    @State private var startsOnPlaces: Bool
    @State private var isBrowsingFolders = false
    @State private var showsNewFolder = false
    @AppStorage(Self.hidesDotFoldersKey) private var prefersHidingDotFolders = true

    init(
        browser: RemoteDirectoryBrowser,
        purpose: Purpose = .workspace,
        directories: WorkspaceDirectories? = nil,
        home: String? = nil,
        isUsing: Bool = false,
        isEmbedded: Bool = false,
        onUse: @escaping (String) -> Void
    ) {
        _browser = Bindable(browser)
        self.purpose = purpose
        self.directories = directories
        self.home = home
        self.isUsing = isUsing
        self.isEmbedded = isEmbedded
        self.onUse = onUse
        _startsOnPlaces = State(initialValue: directories.map { !$0.isEmpty } ?? false)
    }

    private var hidesDotFolders: Bool {
        purpose.offersHidingDotFolders && prefersHidingDotFolders
    }

    private var offersNewFolder: Bool {
        if case .workspace = purpose { return browser.canCreateFolder }
        return false
    }

    var body: some View {
        Group {
            if isEmbedded {
                root
            } else {
                NavigationStack { root }
                    .presentationDragIndicator(.visible)
            }
        }
        .onAppear {
            if !startsOnPlaces { browser.start() }
        }
    }

    @ViewBuilder
    private var root: some View {
        if startsOnPlaces {
            placesList
                .navigationDestination(isPresented: $isBrowsingFolders) { folderList }
        } else {
            folderList
        }
    }

    private var folderList: some View {
        List {
            if let currentPath = browser.currentPath {
                Section {
                    locationRow(currentPath)
                } footer: {
                    if let refusal = browser.refusal {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Text(refusal)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("directory-browser-refusal")
                    }
                }
            }

            if let errorMessage = browser.errorMessage {
                Section {
                    Label("Couldn't Load Folders", systemImage: "exclamationmark.triangle")
                        .font(.headline)
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Try Again", action: browser.retry)
                        .accessibilityIdentifier("directory-browser-retry")
                }
            }

            if browser.isLoading {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Loading folders…")
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            } else if browser.currentPath != nil {
                let visibleDirectories = browser.visibleDirectories(hidingDotFolders: hidesDotFolders)
                Section {
                    if visibleDirectories.isEmpty {
                        emptyState
                    } else {
                        let rows = visibleDirectories.map {
                            Row(name: $0, isSymbolicLink: browser.isSymbolicLink($0))
                        }
                        ForEach(rows, id: \.self) { @Sendable row in
                            let name = row.name
                            Button {
                                browser.enter(name)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "folder")
                                        .foregroundStyle(.secondary)
                                        .accessibilityHidden(true)
                                    Text(name)
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if row.isSymbolicLink {
                                        Image(systemName: "link")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .accessibilityLabel("Symbolic link")
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.forward")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .accessibilityHidden(true)
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .accessibilityHint("Open folder")
                            .accessibilityIdentifier("directory-browser-folder-\(name)")
                        }
                        // Not on the rows: their content is Sendable, and `.plain`
                        // is isolated to the main actor.
                        .buttonStyle(.plain)
                    }
                } header: {
                    HStack {
                        Text("Folders")
                        Spacer()
                        if offersNewFolder {
                            Button {
                                showsNewFolder = true
                            } label: {
                                Label("New Folder", systemImage: "folder.badge.plus")
                            }
                            .textCase(nil)
                            .disabled(browser.currentPath == nil || browser.isLoading)
                            .accessibilityIdentifier("directory-browser-new-folder")
                        }
                    }
                } footer: {
                    if browser.truncated {
                        Text("Only part of this folder is available. Filtering searches the loaded folders only.")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .contentMargins(.top, 8, for: .scrollContent)
        .searchable(
            text: $browser.filter,
            isPresented: $isFiltering,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: String(localized: "Filter folders"))
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: browser.currentPath) { _, _ in
            isFiltering = false
        }
        .onDisappear { browser.cancel() }
        .sheet(isPresented: $showsNewFolder) {
            NewFolderSheet(browser: browser, home: home)
        }
        .navigationTitle(purpose.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if purpose.offersHidingDotFolders {
                ToolbarItem(placement: .topBarTrailing) {
                    // Not a button-style Toggle: on iOS 26.5 its selected
                    // fill was lost whenever the bar redrew, such as after
                    // the filter closed, leaving a white symbol on white.
                    Button("Hide Dot Folders",
                        systemImage: prefersHidingDotFolders ? "eye.slash" : "eye"
                    ) {
                        prefersHidingDotFolders.toggle()
                    }
                    .accessibilityValue(prefersHidingDotFolders ? "On" : "Off")
                    .accessibilityAddTraits(.isToggle)
                    .accessibilityIdentifier("directory-browser-hide-dot-folders")
                }
                // A view option, so it does not share Select's glass.
                if #available(iOS 26.0, *) {
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                if isUsing {
                    ProgressView()
                } else {
                    Button(purpose.useTitle) {
                        if let currentPath = browser.currentPath {
                            onUse(currentPath)
                        }
                    }
                    .accessibilityLabel(purpose.useLabel)
                    .accessibilityIdentifier("directory-browser-select")
                    .disabled(browser.currentPath == nil || browser.isLoading)
                }
            }
        }
    }

    private var placesList: some View {
        List {
            if let directories {
                if !directories.saved.isEmpty {
                    Section {
                        ForEach(directories.saved, id: \.self) { path in
                            placeRow(path, systemImage: "star.fill", tint: .accentColor)
                                .contextMenu {
                                    Button("Browse Inside", systemImage: "folder") { browse(path) }
                                    Button("Remove from Saved", systemImage: "star.slash", role: .destructive) {
                                        directories.unsave(path)
                                    }
                                }
                        }
                    } header: {
                        Text("Saved Directories")
                    } footer: {
                        if directories.recent.isEmpty { placesFooter }
                    }
                }
                if !directories.recent.isEmpty {
                    Section {
                        ForEach(directories.recent, id: \.self) { path in
                            placeRow(path, systemImage: "clock", tint: .secondary)
                                .contextMenu {
                                    Button("Browse Inside", systemImage: "folder") { browse(path) }
                                    Button("Save Directory", systemImage: "star") { directories.save(path) }
                                    Button("Remove from Recent", systemImage: "trash", role: .destructive) {
                                        directories.forgetRecent(path)
                                    }
                                }
                        }
                    } header: {
                        Text("Recent Directories")
                    } footer: {
                        placesFooter
                    }
                }
            }
            Section {
                Button {
                    browse(nil)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "house")
                            .foregroundStyle(.secondary)
                            .frame(width: 24)
                            .accessibilityHidden(true)
                        Text("Home")
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.forward")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityHint("Open folder")
                .accessibilityIdentifier("directory-browser-home")
            }
        }
        .buttonStyle(.plain)
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .contentMargins(.top, 8, for: .scrollContent)
        .navigationTitle(purpose.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var placesFooter: some View {
        Text("Tap a directory to use it. Touch and hold for more.")
    }

    private func placeRow(_ path: String, systemImage: String, tint: Color) -> some View {
        Button {
            onUse(path)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .foregroundStyle(tint)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: RemoteHostPath.lastComponent(of: path))
                        .foregroundStyle(.primary)
                    Text(verbatim: RemoteHostPath.abbreviatingHome(path, home: home))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("directory-place-\(RemoteHostPath.lastComponent(of: path))")
    }

    private func browse(_ path: String?) {
        browser.open(path)
        isBrowsingFolders = true
    }

    private func locationRow(_ path: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(browser.currentFolderName ?? path)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("directory-browser-location")

            if let directories {
                let isSaved = directories.isSaved(path)
                Button {
                    if isSaved { directories.unsave(path) } else { directories.save(path) }
                } label: {
                    Image(systemName: isSaved ? "star.fill" : "star")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel("Save Directory")
                .accessibilityValue(isSaved ? "On" : "Off")
                .accessibilityAddTraits(.isToggle)
                .accessibilityIdentifier("directory-browser-save")
            }

            Button(action: browser.goBack) {
                Image(systemName: "arrow.up")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Color.accentColor)
            .accessibilityLabel("Parent folder")
            .accessibilityIdentifier("directory-browser-parent")
            .disabled(!browser.canGoBack || browser.isLoading)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if hidesDotFolders, !browser.visibleDirectories(hidingDotFolders: false).isEmpty {
            ContentUnavailableView {
                Label(browser.filter.isEmpty ? String(localized: "Dot Folders Hidden") : String(localized: "No Matching Folders"),
                    systemImage: "eye.slash")
            } description: {
                Text(browser.filter.isEmpty
                    ? String(localized: "Every folder here starts with a dot.")
                    : String(localized: "Only dot folders match “\(browser.filter)”."))
            } actions: {
                Button("Show Dot Folders") { prefersHidingDotFolders = false }
                    .accessibilityIdentifier("directory-browser-show-dot-folders")
            }
        } else if browser.filter.isEmpty {
            ContentUnavailableView {
                Label(browser.truncated ? "No Loaded Folders" : "No Subfolders", systemImage: "folder")
            } description: {
                Text(purpose.emptyDescription)
            }
        } else {
            ContentUnavailableView {
                Label("No Matching Folders", systemImage: "magnifyingglass")
            } description: {
                Text("No loaded folders match “\(browser.filter)”.")
            } actions: {
                Button("Clear Filter") { browser.filter = "" }
                    .accessibilityIdentifier("directory-browser-clear-filter")
            }
        }
    }
}

private struct NewFolderSheet: View {
    @Bindable var browser: RemoteDirectoryBrowser
    let home: String?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isNameFocused: Bool
    @State private var name = ""
    @State private var hostError: String?
    @State private var isCreating = false
    @ScaledMetric(relativeTo: .body) private var sheetHeight: CGFloat = 230

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var validationError: String? {
        trimmedName.isEmpty ? nil : RemoteDirectoryBrowser.folderNameProblem(trimmedName)
    }

    private var displayedError: String? {
        validationError ?? hostError
    }

    private var canCreate: Bool {
        !trimmedName.isEmpty && validationError == nil && !isCreating
    }

    private var iconStyle: Color {
        if displayedError != nil { return .errorInk }
        if !trimmedName.isEmpty { return .accentColor }
        return .secondary
    }

    private var destinationPreview: String? {
        guard let currentPath = browser.currentPath else { return nil }
        let target = (!trimmedName.isEmpty && validationError == nil)
            ? RemoteDirectoryBrowser.childPath(currentPath, name: trimmedName)
            : currentPath
        return RemoteHostPath.abbreviatingHome(target, home: home)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(iconStyle)
                            .accessibilityHidden(true)
                        TextField("Folder Name", text: $name)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .submitLabel(.done)
                            .focused($isNameFocused)
                            .disabled(isCreating)
                            .onSubmit(create)
                            .accessibilityIdentifier("new-folder-name")
                        if !name.isEmpty, !isCreating {
                            Button {
                                name = ""
                                hostError = nil
                                isNameFocused = true
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .symbolRenderingMode(.monochrome)
                                    .foregroundStyle(Color(uiColor: .systemGray))
                            }
                            .buttonStyle(.borderless)
                            .tint(Color(uiColor: .systemGray))
                            .contentShape(Rectangle().inset(by: -6))
                            .accessibilityLabel("Clear text")
                        }
                    }
                } footer: {
                    if let displayedError {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                            Text(displayedError)
                        }
                        .foregroundStyle(.errorInk)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("new-folder-error")
                    } else if let destinationPreview {
                        Text(verbatim: destinationPreview)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .accessibilityIdentifier("new-folder-destination")
                    }
                }
            }
            .onChange(of: name) { _, _ in
                if hostError != nil { hostError = nil }
            }
            .onAppear {
                isNameFocused = true
            }
            .navigationTitle("New Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .disabled(isCreating)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isCreating {
                        ProgressView()
                    } else {
                        Button("Create", action: create)
                            .disabled(!canCreate)
                            .accessibilityIdentifier("new-folder-create")
                    }
                }
            }
        }
        .presentationDetents([.height(sheetHeight)])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isCreating)
    }

    private func create() {
        guard canCreate else { return }
        hostError = nil
        isCreating = true
        Task {
            let error = await browser.createFolder(named: name)
            isCreating = false
            if let error {
                hostError = error
                isNameFocused = true
            } else {
                dismiss()
            }
        }
    }
}
