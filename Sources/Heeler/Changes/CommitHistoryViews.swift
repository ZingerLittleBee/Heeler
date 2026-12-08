import SwiftUI
import HeelerCore
import HeelerDomain

struct CommitHistoryList: View {
    let store: ChangesStore
    let changes: CheckoutChanges
    @Binding var isPulling: Bool
    let openLatestCommit: () -> Void
    @State private var now = Date()

    private var history: CommitHistoryStore { store.history }

    var body: some View {
        List {
            Section {
                ChangesHeader(
                    changes: changes, freshness: store.freshness, openLatestCommit: openLatestCommit)
            }
            switch history.phase {
            case .idle, .reading:
                Section {
                    CommitHistoryPlaceholder {
                        ProgressView("Reading commits…")
                    }
                }
            case .failed(let message):
                Section {
                    CommitHistoryPlaceholder {
                        CommitReadFailure(
                            title: String(localized: "Couldn't Read History"), message: message
                        ) {
                            history.retry()
                        }
                    }
                }
            case .noCommits:
                Section {
                    CommitHistoryPlaceholder {
                        ContentUnavailableView(
                            "No Commits Yet", systemImage: "smallcircle.circle",
                            description: Text("This branch's first commit will show here."))
                    }
                }
            case .loaded:
                Section {
                    ForEach(history.commits) { @Sendable commit in
                        MainActorContent { commitRow(commit) }
                    }
                } header: {
                    Text("Commits")
                        .textCase(.uppercase)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                }
                CommitHistoryEnding(ending: history.ending) { history.retryPage() }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .systemGroupedBackground))
        .refreshable {
            isPulling = true
            defer { isPulling = false }
            await store.refresh()
            history.retryAfterPull()
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                now = Date()
            }
        }
    }

    private func commitRow(_ commit: CommitSummary) -> some View {
        Button { history.open(commit) } label: {
            CommitRow(commit: commit, labels: history.labels(for: commit), now: now)
        }
        .buttonStyle(.plain)
        .onAppear { history.rowAppeared(commit) }
        .contextMenu {
            CommitCommands(store: store, commitID: commit.id, subject: commit.subject)
        }
        .accessibilityActions {
            CommitCommands(store: store, commitID: commit.id, subject: commit.subject)
        }
    }
}

struct CommitHistoryPlaceholder<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .frame(maxWidth: .infinity, minHeight: 360)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

struct CommitRow: View {
    let commit: CommitSummary
    let labels: [CommitRefLabel]
    let now: Date
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: commit.subject)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: metaText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !labels.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(labels, id: \.self) { @Sendable label in
                                CommitRefCapsule(label: label)
                            }
                        }
                    }
                    counts
                }
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: commit.subject)
                            .font(.callout)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        counts
                    }
                    meta
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    @ViewBuilder
    private var counts: some View {
        if let lineCounts = commit.lineCounts {
            ChangesLineCounts(counts: lineCounts, font: .footnote.weight(.medium))
        }
    }

    private var meta: some View {
        HStack(alignment: .center, spacing: 0) {
            if commit.isMerge {
                Image(systemName: "arrow.triangle.merge")
                    .font(.caption2)
                    .padding(.trailing, 4)
            }
            HStack(spacing: 0) {
                Text(verbatim: commit.shortID)
                    .font(.caption.monospaced())
                Text(verbatim: " · " + CommitAge.short(commit.committedAt, now: now, locale: locale))
                    .font(.caption)
            }
            .lineLimit(1)
            .fixedSize()
            Text(verbatim: " · " + commit.author)
                .font(.caption)
                .lineLimit(1)
                .layoutPriority(-1)
            ForEach(labels, id: \.self) { @Sendable label in
                CommitRefCapsule(label: label)
                    .padding(.leading, 6)
                    .layoutPriority(1)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
    }

    private var metaText: String {
        [commit.shortID, CommitAge.short(commit.committedAt, now: now, locale: locale), commit.author]
            .joined(separator: " · ")
    }

    private var accessibilityLabel: String {
        var parts = [
            commit.subject,
            CommitAge.long(commit.committedAt, now: now, locale: locale),
            commit.author,
        ]
        if let lineCounts = commit.lineCounts, lineCounts != .lines(added: 0, removed: 0) {
            parts.append(lineCounts.accessibilityLabel)
        }
        if commit.isMerge { parts.append(String(localized: "merge")) }
        parts.append(contentsOf: labels.map(\.accessibilityName))
        return parts.joined(separator: ", ")
    }
}

struct CommitRefCapsule: View {
    let label: CommitRefLabel

    var body: some View {
        HStack(spacing: 3) {
            if label.kind == .tag {
                Image(systemName: "tag")
                    .imageScale(.small)
            }
            Text(verbatim: label.name)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.primary)
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .background(Capsule().fill(.quaternary))
        .frame(maxWidth: 150, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityHidden(true)
    }
}

extension CommitRefLabel {
    var accessibilityName: String {
        switch kind {
        case .branch: name
        case .tag: String(localized: "tag \(name)")
        }
    }
}

struct CommitHistoryEnding: View {
    let ending: CommitHistoryStore.Ending
    let retry: () -> Void

    var body: some View {
        switch ending {
        case .none:
            EmptyView()
        case .loading:
            Section {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Loading earlier commits…")
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .accessibilityElement(children: .combine)
            }
        case .failed(let message):
            Section {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Couldn't Load Earlier Commits")
                            .font(.subheadline.weight(.semibold))
                        Text(message)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Try Again", action: retry)
                        .buttonStyle(.borderless)
                        .fixedSize()
                }
            }
        case .limit:
            note(String(localized: "Showing the latest \(CommitHistoryStore.limit.formatted()) commits. Older history stays on the Host."))
        case .start:
            note(String(localized: "Start of history"))
        case .shallow:
            note(String(localized: "This is a shallow clone. Earlier commits aren't on the Host."))
        }
    }

    private func note(_ text: String) -> some View {
        Section {
            Text(verbatim: text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
        }
    }
}

struct CommitCommands: View {
    let store: ChangesStore
    let commitID: String
    let subject: String?

    var body: some View {
        Button("Copy Hash", systemImage: "doc.on.doc") { store.copyCommitHash(commitID) }
        Button("Copy Message", systemImage: "doc.on.doc") { store.copyCommitMessage(commitID) }
        if let subject, store.insertReference != nil,
            store.commitReference(id: commitID, subject: subject) != nil
        {
            Button("Insert Commit Reference", systemImage: "text.insert") {
                store.insertCommitReference(id: commitID, subject: subject)
            }
        }
    }
}

enum CommitAge {
    static func short(_ date: Date, now: Date, locale: Locale) -> String {
        guard date < now.addingTimeInterval(-59) else { return String(localized: "just now") }
        return Date.RelativeFormatStyle(presentation: .numeric, unitsStyle: .narrow, locale: locale)
            .format(date)
    }

    static func long(_ date: Date, now: Date, locale: Locale) -> String {
        LatestCommit(subject: "", committedAt: date).age(relativeTo: now, locale: locale)
    }
}

extension ChangesStore {
    func copyCommitHash(_ commitID: String) {
        copyToPasteboard?(commitID)
    }

    func copyCommitMessage(_ commitID: String) {
        if let detail = history.cachedDetail(commitID) {
            copyToPasteboard?(detail.message)
            return
        }
        Task { [weak self] in
            guard let self, let detail = try? await self.history.detail(commitID) else { return }
            self.copyToPasteboard?(detail.message)
        }
    }

    func commitReference(id: String, subject: String) -> String? {
        ChangesReference.insertion("\(CommitID.short(id)) (\(subject))")
    }

    func insertCommitReference(id: String, subject: String) {
        guard let text = commitReference(id: id, subject: subject) else { return }
        insertReference?(text)
    }
}
