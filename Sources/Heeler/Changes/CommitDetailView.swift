import SwiftUI
import HeelerCore
import HeelerDomain

struct CommitDetailView: View {
    let store: CommitDetailStore
    let changes: ChangesStore

    var body: some View {
        CommitDetailScreen(store: store, changes: changes)
    }
}

private struct CommitDetailScreen: View {
    let store: CommitDetailStore
    let changes: ChangesStore
    @State private var retry: Task<Void, Never>?
    @Environment(\.changesScreenPresence) private var presence

    var body: some View {
        content
            .navigationTitle(Text(verbatim: store.shortID))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text("Commit")
                            .font(.headline)
                        Text(verbatim: store.shortID)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Commit \(store.shortID)"))
                    .accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        CommitCommands(
                            store: changes, commitID: store.commitID,
                            subject: store.detail?.subject ?? store.summary?.subject)
                    } label: {
                        Label("More", systemImage: "ellipsis")
                    }
                }
            }
            .toolbar(.visible, for: .navigationBar)
            .navigationDestination(item: fileRoute) { route in
                FileDiffView(store: route.store)
                    .navigationTitle(route.store.file.displayPath)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .principal) {
                            FileDiffTitle(path: route.store.file.displayPath)
                        }
                    }
                    .toolbar(.visible, for: .navigationBar)
                    .task { await changes.followAgentStatus() }
                    .modifier(ChangesScreenAppearance(presence: presence))
                    .wearsTheme(presence?.fileDiffTheme ?? .system)
            }
            .navigationDestination(item: parentRoute) { route in
                CommitDetailView(store: route.store, changes: changes)
                    .task { await changes.followAgentStatus() }
                    .modifier(ChangesScreenAppearance(presence: presence))
            }
            .task { await store.appear() }
            .onDisappear { retry?.cancel() }
    }

    private var fileRoute: Binding<ChangesRoute<FileDiffStore>?> {
        Binding(
            get: { store.fileDiff.map(ChangesRoute.init) },
            set: { if $0 == nil { store.closeFile() } })
    }

    private var parentRoute: Binding<ChangesRoute<CommitDetailStore>?> {
        Binding(
            get: { store.parent.map(ChangesRoute.init) },
            set: { if $0 == nil { store.closeParent() } })
    }

    private var content: some View {
        List {
            switch store.phase {
            case .loading:
                Section {
                    CommitHistoryPlaceholder {
                        ProgressView("Reading commit…")
                    }
                }
            case .failed(let message):
                Section {
                    CommitHistoryPlaceholder {
                        CommitReadFailure(
                            title: String(localized: "Couldn't Read Commit"), message: message
                        ) {
                            retry = Task { await store.retry() }
                        }
                    }
                }
            case .loaded(let detail):
                Section {
                    CommitDetailCard(detail: detail) { store.openParent($0) }
                }
                if !detail.files.isEmpty {
                    Section {
                        ForEach(detail.listedFiles) { @Sendable file in
                            MainActorContent { fileRow(file) }
                        }
                    } header: {
                        CommitFilesHeader(count: detail.files.count, isLowerBound: detail.isFileListTruncated)
                    } footer: {
                        CommitFilesFooter(detail: detail)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func fileRow(_ file: ChangedFile) -> some View {
        Button { store.openFile(file) } label: {
            ChangesFileRow(file: file)
        }
        .buttonStyle(.plain)
    }
}

struct CommitReadFailure: View {
    let title: String
    let message: String
    let retry: () -> Void

    var body: some View {
        ChangesFailureState(title: title, message: message, symbol: "exclamationmark.triangle") {
            Button("Try Again", action: retry)
                .buttonStyle(.bordered)
                .controlSize(.large)
        }
    }
}

private struct CommitDetailCard: View {
    let detail: CommitDetail
    let openParent: (String) -> Void
    @State private var expanded = false
    @State private var bodyIsClamped = false
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: detail.subject)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                if !detail.body.isEmpty {
                    messageBody
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                metaRow(symbol: "person") {
                    Text(verbatim: detail.author)
                }
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    metaRow(symbol: "clock") {
                        Text(verbatim: dateLine(now: context.date))
                    }
                }
                metaRow(symbol: "smallcircle.circle") {
                    Text(verbatim: detail.id)
                        .font(.subheadline.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .accessibilityLabel(Text("Commit \(detail.id)"))
                }
                if !detail.parents.isEmpty {
                    parents
                }
            }
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(detail.totals.filesSummary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if detail.totals.linesAreAvailable {
                    ChangesLineCounts(
                        counts: .lines(added: detail.totals.added, removed: detail.totals.removed),
                        font: .footnote.weight(.medium))
                }
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.vertical, 4)
    }

    private var messageBody: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: detail.body)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(expanded ? nil : 4)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .background {
                    if !expanded {
                        ViewThatFits(in: .vertical) {
                            Text(verbatim: detail.body)
                                .font(.subheadline)
                                .fixedSize(horizontal: false, vertical: true)
                                .hidden()
                                .onAppear { bodyIsClamped = false }
                            Color.clear
                                .onAppear { bodyIsClamped = true }
                        }
                    }
                }
            if bodyIsClamped, !expanded {
                Button("More") { expanded = true }
                    .font(.subheadline)
                    .buttonStyle(.borderless)
            }
        }
    }

    private var parents: some View {
        metaRow(symbol: "arrow.up") {
            HStack(spacing: 10) {
                (detail.parents.count > 1 ? Text("Parents") : Text("Parent"))
                    .foregroundStyle(.secondary)
                ForEach(detail.parents, id: \.self) { @Sendable parent in
                    MainActorContent {
                        Button(CommitID.short(parent)) { openParent(parent) }
                            .font(.subheadline.monospaced())
                            .buttonStyle(.borderless)
                            .accessibilityLabel(Text("Open Commit \(CommitID.short(parent))"))
                    }
                }
            }
        }
    }

    private func metaRow<Content: View>(
        symbol: String, @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            ChangesHeaderIcon(systemName: symbol)
            content()
                .font(.subheadline)
        }
    }

    private func dateLine(now: Date) -> String {
        let date = detail.committedAt.formatted(
            Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale))
        let age = CommitAge.long(detail.committedAt, now: now, locale: locale)
        return date + " · " + age
    }
}

private struct CommitFilesHeader: View {
    let count: Int
    let isLowerBound: Bool

    var body: some View {
        HStack {
            Text("Files")
                .textCase(.uppercase)
            Spacer()
            Text(verbatim: isLowerBound ? count.formatted() + "+" : count.formatted())
                .monospacedDigit()
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct CommitFilesFooter: View {
    let detail: CommitDetail

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if detail.isMerge, let first = detail.parents.first {
                Text("Compared with the first parent, \(Text(verbatim: CommitID.short(first)).monospaced()).")
            }
            if let notice = detail.listLimitNotice {
                Text(notice)
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
}
