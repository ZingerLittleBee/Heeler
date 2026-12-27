import HeelerChatCore
import HeelerCore
import HeelerDomain
import SwiftUI

struct ConsoleRepositoryIconRequest: Identifiable {
    let id = UUID()
    let entry: ConsoleWorkspaceEntry
    let source: ConsoleRepositoryIconSource
}

struct ConsoleRepositoryIconPicker: View {
    private enum Search: Equatable {
        case running, failed
        case found([ConsoleRepositoryIcons.Candidate])
    }

    let request: ConsoleRepositoryIconRequest
    let console: ConsoleStore

    @State private var search = Search.running
    @State private var attempt = 0
    @Environment(\.dismiss) private var dismiss

    private var icons: ConsoleRepositoryIcons { .shared }

    var body: some View {
        let record = icons.record(for: request.source)
        NavigationStack {
            List {
                Section {
                    choice(title: Text("Automatic"), isChosen: record.chosen == nil) {
                        choose(nil)
                    } icon: {
                        automaticIcon(record)
                    }
                } footer: {
                    Text("Heeler looks for an app icon, logo or favicon in the repository.")
                }
                Section {
                    images(chosen: record.chosen)
                    NavigationLink {
                        ConsoleRepositoryImageFolder(
                            folder: "", source: request.source, console: console,
                            title: request.entry.title, onChoose: { choose($0) })
                    } label: {
                        Text("Choose Another File…")
                    }
                } header: {
                    Text("Images in This Repository")
                }
            }
            .navigationTitle("Choose Icon")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if #available(iOS 26.0, *) {
                        Button(role: .close) { dismiss() }
                    } else {
                        Button("Cancel") { dismiss() }
                    }
                }
            }
        }
        .task(id: attempt) {
            search = .running
            do {
                search = .found(try await icons.candidates(in: request.source, console: console))
            } catch is CancellationError {
                return
            } catch {
                search = .failed
            }
        }
    }

    @ViewBuilder
    private func automaticIcon(_ record: ConsoleRepositoryIcons.Record) -> some View {
        if record.chosen == nil {
            ConsoleRepositoryIconView(entry: request.entry, side: 36, console: console)
        } else if let found = record.found {
            ConsoleRepositoryImageThumbnail(file: found, source: request.source, console: console)
        } else {
            Image(systemName: "sparkle.magnifyingglass")
                .foregroundStyle(.secondary)
                .frame(width: 36, height: 36)
                .background(ConsoleRepositoryColors.tile, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    @ViewBuilder
    private func images(chosen: String?) -> some View {
        switch search {
        case .running:
            HStack(spacing: 12) {
                ProgressView()
                Text("Looking for Images…")
                    .foregroundStyle(.secondary)
            }
        case .failed:
            HStack {
                Text("Couldn't read this repository.")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Try Again") { attempt += 1 }
            }
        case .found(let candidates):
            let files = candidates.map(\.file)
            let shown = (chosen.map { files.contains($0) ? [] : [$0] } ?? []) + files
            if shown.isEmpty {
                Text("No images found in the usual places.")
                    .foregroundStyle(.secondary)
            }
            ForEach(shown, id: \.self) { @Sendable file in
                MainActorContent {
                    choice(title: Text(verbatim: file), isChosen: file == chosen) {
                        choose(file)
                    } icon: {
                        ConsoleRepositoryImageThumbnail(file: file, source: request.source, console: console)
                    }
                }
            }
        }
    }

    private func choice<Icon: View>(
        title: Text, isChosen: Bool, action: @escaping () -> Void, @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                icon()
                title
                    .foregroundStyle(Color.primary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if isChosen {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func choose(_ file: String?) {
        let source = request.source
        Task { await icons.choose(file, for: source, console: console) }
        dismiss()
    }
}

private struct ConsoleRepositoryImageThumbnail: View {
    let file: String
    let source: ConsoleRepositoryIconSource
    let console: ConsoleStore

    @State private var image: UIImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ConsoleRepositoryColors.tile
            }
        }
        .frame(width: 36, height: 36)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5) }
        .accessibilityHidden(true)
        .task(id: file) {
            image = await ConsoleRepositoryIcons.shared.read(file, in: source, console: console)
        }
    }
}

private struct ConsoleRepositoryImageFolder: View {
    private enum Listing: Equatable {
        case loading, failed
        case shown(folders: [String], files: [String])
    }

    let folder: String
    let source: ConsoleRepositoryIconSource
    let console: ConsoleStore
    let title: String
    let onChoose: (String) -> Void

    @State private var listing = Listing.loading
    @State private var attempt = 0

    var body: some View {
        Group {
            switch listing {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed:
                ContentUnavailableView {
                    Label("Couldn't Open This Folder", systemImage: "folder")
                } actions: {
                    Button("Try Again") { attempt += 1 }
                }
            case .shown(let folders, let files):
                if folders.isEmpty, files.isEmpty {
                    ContentUnavailableView("No Images Here", systemImage: "photo")
                } else {
                    rows(folders: folders, files: files)
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: attempt) { await load() }
    }

    private func rows(folders: [String], files: [String]) -> some View {
        List {
            ForEach(folders, id: \.self) { @Sendable name in
                MainActorContent {
                    NavigationLink {
                        ConsoleRepositoryImageFolder(
                            folder: path(name), source: source, console: console, title: name,
                            onChoose: onChoose)
                    } label: {
                        Label {
                            Text(verbatim: name)
                        } icon: {
                            Image(systemName: "folder")
                        }
                    }
                }
            }
            ForEach(files, id: \.self) { @Sendable name in
                MainActorContent {
                    Button {
                        onChoose(path(name))
                    } label: {
                        HStack(spacing: 12) {
                            ConsoleRepositoryImageThumbnail(file: path(name), source: source, console: console)
                            Text(verbatim: name)
                                .foregroundStyle(Color.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                }
            }
        }
    }

    private func path(_ name: String) -> String {
        folder.isEmpty ? name : "\(folder)/\(name)"
    }

    private func load() async {
        listing = .loading
        let directory = folder.isEmpty ? source.directory : RemoteFilePath.join(source.directory, folder)
        do {
            let entries = try await console.chatHostFiles(for: source.hostID).list(
                RemoteFileListingRequest(
                    directory: directory, kinds: [.directory, .regular], maximumEntries: 1_000)
            )?.entries ?? []
            let folders = entries.filter { $0.status.kind == .directory && $0.name != ".git" }.map(\.name)
            let files = entries.filter { entry in
                entry.status.kind == .regular
                    && (entry.status.size ?? 0) <= UInt64(ConsoleRepositoryIcons.maximumBytes)
                    && ConsoleRepositoryIcons.imageSuffixes.contains { entry.name.lowercased().hasSuffix($0) }
            }.map(\.name)
            listing = .shown(folders: folders, files: files)
        } catch is CancellationError {
            return
        } catch {
            listing = .failed
        }
    }
}
