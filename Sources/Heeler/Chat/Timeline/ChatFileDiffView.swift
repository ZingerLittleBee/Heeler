import SwiftUI
import UIKit
import HeelerCore
import HeelerChatCore
import HeelerDomain

struct ChatFileChangesList: View {
    let changes: ChatFileChanges
    let expandedFiles: Set<String>
    let read: ChatToolActivity.OutputRead?
    /// What an open file says while its lines were never read; nil when
    /// they can't be.
    let missingOutputText: String?
    var precomputedDiffs: [String: ChatFileDiff] = [:]
    let actions: ChatFileActions

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let note = changes.soleNote {
                ChatFileChangesNote(text: note)
            } else {
                ForEach(changes.files.indices, id: \.self) { @Sendable index in
                    MainActorContent {
                        let file = changes.files[index]
                        let isExpanded = expandedFiles.contains(file.path)
                        VStack(alignment: .leading, spacing: 6) {
                            ChatFileChangeLine(
                                file: file, path: changes.displayPath(of: file), isExpanded: isExpanded
                            ) { actions.toggle(file.path) }
                            if isExpanded {
                                ChatInlineFileDiff(
                                    file: file, read: read, missingOutputText: missingOutputText,
                                    precomputedDiff: precomputedDiffs[file.path], actions: actions)
                            }
                        }
                    }
                }
                ForEach(changes.notes, id: \.self) { @Sendable note in
                    MainActorContent {
                        ChatFileChangesNote(text: note)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What a changed file's controls do, by the file's recorded path.
struct ChatFileActions {
    var toggle: (String) -> Void
    var showAll: (String) -> Void
    /// Tries a failed read of the row's line again.
    var retry: () -> Void
}

private struct ChatFileChangesNote: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Names one file's diff in an edit row that changed several, so each
/// diff below says which file it is.
struct ChatFileDiffHeading: View {
    let file: ChatFileChange
    let path: String

    var body: some View {
        ChatFileChangeLabel(file: file, path: path, lineLimit: nil)
            .accessibilityElement(children: .combine)
    }
}

/// What happened to a file, its path and its line counts, as a changed
/// file's line and a diff's heading both show them.
private struct ChatFileChangeLabel: View {
    let file: ChatFileChange
    let path: String
    let lineLimit: Int?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(Text(verbatim: file.kind.localizedLabel).foregroundStyle(.secondary)) \(Text(verbatim: path).fontDesign(.monospaced))")
                .font(.footnote)
                .lineLimit(lineLimit)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            ChatDiffBadge(diff: ChatDiffStats(added: file.added, removed: file.removed))
        }
    }
}

/// One changed file: what happened to it, its path and its line counts. A
/// file with lines opens its diff.
private struct ChatFileChangeLine: View {
    let file: ChatFileChange
    let path: String
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        if file.lineCount > 0 {
            Button(action: toggle) {
                label
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint(isExpanded ? String(localized: "Hides the diff") : String(localized: "Shows the diff"))
        } else {
            label
                .accessibilityElement(children: .combine)
        }
    }

    private var label: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .opacity(file.lineCount > 0 ? 1 : 0)
                .accessibilityHidden(true)
            ChatFileChangeLabel(file: file, path: path, lineLimit: isExpanded ? nil : 2)
        }
    }
}

/// A changed file's diff in its row: what `ChatFileChanges.rowLimits`
/// allow, the 40 lines Claude Code's terminal shows, then the footer.
struct ChatInlineFileDiff: View {
    let file: ChatFileChange
    let read: ChatToolActivity.OutputRead?
    let missingOutputText: String?
    var precomputedDiff: ChatFileDiff? = nil
    let actions: ChatFileActions

    var body: some View {
        let diff = precomputedDiff ?? ChatFileDiff(file.keeping(ChatFileChanges.rowLimits))
        let footer = ChatFileDiffFooter(file: file, read: read, missingOutputText: missingOutputText)
        VStack(alignment: .leading, spacing: 6) {
            if !diff.hunks.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ChatFileDiffRows(diff: diff)
                }
                .clipShape(.rect(cornerRadius: 8))
            }
            if footer != .empty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let more = footer.moreLines {
                            Text(verbatim: more)
                        }
                        if let status = footer.status {
                            Text(verbatim: status)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    switch footer.action {
                    case .viewAll?:
                        Button("View All") { actions.showAll(file.path) }
                            .font(.caption.weight(.semibold))
                    case .tryAgain?:
                        Button("Try Again", action: actions.retry)
                            .font(.caption.weight(.semibold))
                    case nil:
                        EmptyView()
                    }
                }
            }
        }
    }
}

struct ChatFileDiffRows: View {
    let diff: ChatFileDiff

    var body: some View {
        let diff = self.diff
        ForEach(diff.flatRows) { @Sendable row in
            MainActorContent {
                ChatFileDiffFlatRowView(row: row, diff: diff)
            }
        }
    }
}

private struct ChatFileDiffFlatRowView: View {
    let row: ChatFileDiff.FlatRow
    let diff: ChatFileDiff

    var body: some View {
        switch row {
        case .gap(_, let count):
            ChatDiffGap(count: count)
        case .line(let line):
            DiffLineRow(
                line: line, numbers: [ChatFileDiff.number(of: line)], numberDigits: diff.numberDigits,
                gutterLeading: DiffLayoutPolicy.numberSpacing, wordChanges: diff.wordChanges[line.id] ?? [])
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(line.accessibilityLabel)
        }
    }
}

/// The unchanged lines between two hunks.
private struct ChatDiffGap: View {
    let count: Int
    @Environment(\.diffSurface) private var surface

    var body: some View {
        Text(verbatim: "⋯ " + FileDiffHunkBand.unchangedSummary(count))
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(Color(uiColor: surface.secondaryText))
            .padding(.horizontal, DiffLayoutPolicy.numberSpacing)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: surface.hunkBand))
    }
}

struct ChatFileDiffSheet: View {
    let file: ChatFileChange
    let path: String
    private let diff: ChatFileDiff

    init(file: ChatFileChange, path: String) {
        self.file = file
        self.path = path
        self.diff = ChatFileDiff(file)
    }

    var body: some View {
        let diff = self.diff
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(Text(verbatim: file.kind.localizedLabel).foregroundStyle(.secondary)) \(Text(verbatim: path).fontDesign(.monospaced))")
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ChatDiffBadge(diff: ChatDiffStats(added: file.added, removed: file.removed))
                }
                .accessibilityElement(children: .combine)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                ForEach(diff.flatRows) { @Sendable row in
                    MainActorContent {
                        ChatFileDiffFlatRowView(row: row, diff: diff)
                    }
                }
                if diff.hiddenLines > 0 {
                    Text(verbatim: ChatFileDiffFooter.hiddenLinesNote(diff.hiddenLines))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(16)
                }
            }
        }
        .background(Color(uiColor: DiffSurface.system.background))
        .accessibilityIdentifier("chat.file-diff")
    }
}

/// Shows a changed file's whole diff in a sheet, as Select Text does.
@MainActor
enum ChatFileDiffPresenter {
    static func present(_ file: ChatFileChange, path: String, from sourceView: UIView) {
        guard let presenting = sourceView.nearestPresentingViewController else { return }
        let host = UIHostingController(rootView: ChatFileDiffSheet(file: file, path: path))
        host.title = RemoteHostPath.lastComponent(of: file.path)
        host.navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done, primaryAction: UIAction { [weak host] _ in host?.dismiss(animated: true) })
        let navigation = UINavigationController(rootViewController: host)
        navigation.modalPresentationStyle = .pageSheet
        navigation.sheetPresentationController?.detents = [.large()]
        presenting.present(navigation, animated: true)
    }
}
