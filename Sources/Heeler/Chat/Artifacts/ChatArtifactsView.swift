import SwiftUI
import UIKit
import HeelerCore
import HeelerChatCore
import HeelerDomain

struct ChatArtifactsListView: View {
    let chat: AgentChatStore
    let isHostConnected: Bool
    let offersFiles: Bool
    let canInsertPath: Bool
    let agentDirectory: String?
    let usesWindowsFiles: Bool
    let hostID: Host.ID
    let openerTerminalID: String
    let hostFileCache: HostFileCache
    let onOpenURL: (URL) -> Void
    let onInsertPath: ((String) -> Void)?
    let onJumpToEntry: ((ChatEntryID) -> Void)?
    let onLoadOlder: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var selectedKind: ChatArtifact.Kind? = nil
    @State private var searchText = ""
    @State private var previewedFile: HostFilePreview?
    @State private var previewPace = HostFilePace()
    @State private var previewedMarkdown: ChatArtifact?
    @State private var noticeMessage: String?

    var body: some View {
        let snapshot = chat.artifacts
        let availableKinds = Self.availableKinds(in: snapshot.items)
        let effectiveSelection = Binding<ChatArtifact.Kind?>(
            get: { availableKinds.contains { $0 == selectedKind } ? selectedKind : nil },
            set: { selectedKind = $0 }
        )
        let tabs: [ChatArtifact.Kind?] = [nil] + availableKinds
        let filteredItems = Self.filtered(
            snapshot.items,
            kind: effectiveSelection.wrappedValue,
            query: searchText
        )

        NavigationStack {
            List {
                if !isHostConnected {
                    offlineBanner
                } else if let failure = snapshot.directoryFailure {
                    directoryFailureBanner(failure)
                }

                if snapshot.isScanningEarlier || snapshot.missingFrameCount > 0 || snapshot.isIncomplete {
                    incompleteHistoryBanner(snapshot)
                }

                if !filteredItems.isEmpty {
                    Section {
                        let now = Date.now
                        ForEach(filteredItems) { @Sendable artifact in
                            MainActorContent {
                                artifactRowButton(artifact, now: now)
                            }
                        }
                    } footer: {
                        Text("\(filteredItems.count) items")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color(uiColor: .systemGroupedBackground))
            .contentMargins(.top, availableKinds.count > 1 ? 4 : 8, for: .scrollContent)
            .accessibilityIdentifier("chat.artifacts.list")
            .overlay {
                if filteredItems.isEmpty {
                    emptyOverlay(hasAnyItems: !snapshot.items.isEmpty)
                        .contentShape(Rectangle())
                        .simultaneousGesture(tabSwipeGesture(tabs: tabs, selection: effectiveSelection))
                }
            }
            .background(
                EmptyAreaHorizontalSwipeInstaller(isEnabled: tabs.count > 1) { step in
                    switchTab(by: step, tabs: tabs, selection: effectiveSelection)
                }
            )
            .refreshable {
                if isHostConnected {
                    await chat.refreshArtifactsAsync(retryingSFTP: true)
                }
            }
            .modifier(
                ChatArtifactsKindFilterBar(
                    kinds: availableKinds,
                    items: snapshot.items,
                    selection: effectiveSelection
                )
            )
            .modifier(
                ChatArtifactsSearchableModifier(
                    isEnabled: snapshot.items.count >= 6 || !searchText.isEmpty,
                    text: $searchText
                )
            )
            .navigationTitle("Artifacts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") {
                        dismiss()
                    }
                    .accessibilityIdentifier("chat.artifacts.close")
                }
            }
        }
        .task {
            if isHostConnected {
                chat.refreshArtifacts()
            }
        }
        .onChange(of: isHostConnected) { _, connected in
            if connected {
                previewPace.reset()
                chat.refreshArtifacts()
            }
        }
        .fullScreenCover(item: $previewedFile) { preview in
            HostFilePreviewView(
                preview: preview,
                insertPath: canInsertPath && onInsertPath != nil
                    ? {
                        let ref = relativeReference(for: preview.path)
                        previewedFile = nil
                        dismiss()
                        onInsertPath?(ref)
                    }
                    : nil
            )
            .onDisappear {
                preview.discard()
            }
        }
        .sheet(item: $previewedMarkdown) { artifact in
            if case .transcriptEntry(let entryID, let markdown) = artifact.target {
                ChatArtifactMarkdownSheet(
                    title: ChatArtifact.cleanInlineMarkdown(artifact.title),
                    markdown: markdown,
                    onJumpToMessage: onJumpToEntry.map { jump in
                        {
                            previewedMarkdown = nil
                            dismiss()
                            jump(entryID)
                        }
                    }
                )
            }
        }
        .alert(
            "Couldn't Open Artifact",
            isPresented: Binding(
                get: { noticeMessage != nil },
                set: { if !$0 { noticeMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(noticeMessage ?? "")
        }
    }

    private var offlineBanner: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "wifi.slash")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("The Host is not connected. Web links and in-chat plans remain readable; Host files open when connected.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
            .accessibilityIdentifier("chat.artifacts.offline-banner")
        }
    }

    private func directoryFailureBanner(_ failure: HostFilesFailure) -> some View {
        Section {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: failure == .unavailable ? "externaldrive.badge.xmark" : "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        failure == .unavailable
                            ? String(localized: "This Host's SSH server offers no SFTP, so session files couldn't be listed.")
                            : failure.fileMessage
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button(failure == .unavailable ? "Check Again" : "Try Again") {
                    Task { await chat.refreshArtifactsAsync(retryingSFTP: true) }
                }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.vertical, 2)
            .accessibilityIdentifier("chat.artifacts.directory-failure")
        }
    }

    private func incompleteHistoryBanner(_ snapshot: ChatArtifactSnapshot) -> some View {
        Section {
            HStack(alignment: .center, spacing: 10) {
                if snapshot.isScanningEarlier {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Text(incompleteMessage(for: snapshot))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if !snapshot.isScanningEarlier, let onLoadOlder, isHostConnected {
                    Button("Load Older") {
                        onLoadOlder()
                    }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("chat.artifacts.load-older")
                }
            }
            .padding(.vertical, 2)
            .accessibilityIdentifier("chat.artifacts.incomplete-banner")
        }
    }

    private func incompleteMessage(for snapshot: ChatArtifactSnapshot) -> String {
        if snapshot.isScanningEarlier {
            return String(localized: "Scanning earlier history for artifacts…")
        }
        if snapshot.missingFrameCount > 0 {
            return String(localized: "Some earlier web artifacts were outside the loaded history window.")
        }
        return String(localized: "Earlier messages aren't loaded yet. Older plans or links may not appear.")
    }

    private func artifactRowButton(_ artifact: ChatArtifact, now: Date) -> some View {
        let canOpenHostFile = isHostConnected && offersFiles
        let isInteractive: Bool = switch artifact.target {
        case .hostFile: canOpenHostFile
        case .webURL, .transcriptEntry: true
        }
        return Button {
            open(artifact)
        } label: {
            ChatArtifactRow(
                artifact: artifact,
                subtitle: rowSubtitle(for: artifact),
                detail: rowDetail(for: artifact, now: now),
                isRecent: HostFileFormat.isRecent(artifact.updatedAt, now: now),
                isDimmed: !isInteractive
            )
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 11, leading: 16, bottom: 11, trailing: 16))
        .contextMenu {
            contextMenuItems(for: artifact)
        }
        .accessibilityIdentifier("chat.artifacts.row.\(artifact.id)")
    }

    @ViewBuilder
    private func contextMenuItems(for artifact: ChatArtifact) -> some View {
        switch artifact.target {
        case .hostFile(let path, _, _):
            if isHostConnected && offersFiles {
                Button("Preview", systemImage: "eye") {
                    open(artifact)
                }
            }
            Button("Copy Path", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = preferredCopyPath(for: artifact, hostPath: path)
            }
            if canInsertPath, let onInsertPath {
                Button("Add Path to Message", systemImage: "text.insert") {
                    dismiss()
                    onInsertPath(preferredInsertPath(for: artifact, hostPath: path))
                }
            }
        case .webURL(let url, let sourcePath):
            Button("Open in Browser", systemImage: "safari") {
                open(artifact)
            }
            if let sourcePath, RemoteFilePath.isAcceptable(sourcePath), isHostConnected && offersFiles {
                Button("Preview Source File", systemImage: "doc.text") {
                    openHostFile(
                        path: sourcePath,
                        title: RemoteHostPath.lastComponent(of: sourcePath),
                        size: nil,
                        modified: artifact.updatedAt
                    )
                }
            }
            Button("Copy Link", systemImage: "link") {
                UIPasteboard.general.string = url.absoluteString
            }
            if let sourcePath {
                Button("Copy Source Path", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = sourcePath
                }
                if canInsertPath, let onInsertPath {
                    Button("Add Path to Message", systemImage: "text.insert") {
                        dismiss()
                        onInsertPath(relativeReference(for: sourcePath))
                    }
                }
            }
        case .transcriptEntry(let entryID, let markdown):
            Button("Read Plan", systemImage: "doc.richtext") {
                previewedMarkdown = artifact
            }
            if let onJumpToEntry {
                Button("Jump to Message", systemImage: "arrow.turn.up.left") {
                    dismiss()
                    onJumpToEntry(entryID)
                }
            }
            Button("Copy Markdown", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = markdown
            }
        }
    }

    @ViewBuilder
    private func emptyOverlay(hasAnyItems: Bool) -> some View {
        if hasAnyItems {
            ContentUnavailableView {
                Label("No Matching Artifacts", systemImage: "magnifyingglass")
            } description: {
                Text("Nothing in this conversation matches your current filter.")
            } actions: {
                Button("Reset Filters") {
                    selectedKind = nil
                    searchText = ""
                }
            }
        } else {
            ContentUnavailableView {
                Label("No Artifacts", systemImage: "cube")
            } description: {
                Text("Deliverables such as plans, published pages, generated images, and session files appear here.")
            }
        }
    }

    private func open(_ artifact: ChatArtifact) {
        switch artifact.target {
        case .hostFile(let path, let size, let modifiedAt):
            guard isHostConnected else {
                noticeMessage = String(localized: "Connect to the Host to preview this file.")
                return
            }
            guard offersFiles else {
                noticeMessage = HostFilesFailure.unavailable.fileMessage
                return
            }
            openHostFile(path: path, title: artifact.title, size: size, modified: modifiedAt ?? artifact.updatedAt)
        case .webURL(let url, _):
            guard let safeURL = TerminalLinkPolicy.url(for: url.absoluteString) else {
                noticeMessage = String(localized: "Heeler can't open this link.")
                return
            }
            onOpenURL(safeURL)
        case .transcriptEntry:
            previewedMarkdown = artifact
        }
    }

    private func openHostFile(path: String, title: String, size: UInt64?, modified: Date?) {
        let normalized = usesWindowsFiles ? RemoteFilePath.windowsForSFTP(path) : path
        guard RemoteFilePath.isAcceptable(normalized) else {
            noticeMessage = String(localized: "Files can't open this path.")
            return
        }
        let name = RemoteHostPath.lastComponent(of: normalized)
        let displayTitle = title.isEmpty || title == name ? nil : title
        previewedFile?.discard()
        previewedFile = HostFilePreview(
            path: normalized,
            name: name,
            displayTitle: displayTitle,
            size: size,
            modified: modified,
            files: chat.hostFiles.finishingEachRequest,
            hostID: hostID,
            openedBy: openerTerminalID,
            cache: hostFileCache,
            pace: previewPace
        )
    }

    private func preferredCopyPath(for artifact: ChatArtifact, hostPath: String) -> String {
        if let displayPath = artifact.displayPath, displayPath.hasPrefix("local://") {
            return displayPath
        }
        return hostPath
    }

    private func preferredInsertPath(for artifact: ChatArtifact, hostPath: String) -> String {
        if let displayPath = artifact.displayPath, displayPath.hasPrefix("local://") {
            return displayPath
        }
        return relativeReference(for: hostPath)
    }

    private func relativeReference(for path: String) -> String {
        guard let agentDirectory, !agentDirectory.isEmpty else { return path }
        let base = usesWindowsFiles ? RemoteFilePath.windowsForSFTP(agentDirectory) : agentDirectory
        return HostFilesBrowser.reference(to: path, from: base)
    }

    private func rowSubtitle(for artifact: ChatArtifact) -> String? {
        if case .transcriptEntry = artifact.target {
            return nil
        }
        guard let subtitle = artifact.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !subtitle.isEmpty,
              subtitle != artifact.title,
              subtitle != artifact.displayPath
        else {
            return nil
        }
        switch artifact.target {
        case .hostFile:
            return subtitle == "scratch" ? nil : subtitle
        case .webURL(let url, let sourcePath):
            if subtitle == url.host || subtitle == sourcePath.map(RemoteHostPath.lastComponent(of:)) {
                return nil
            }
            return subtitle
        case .transcriptEntry:
            return nil
        }
    }

    private func rowDetail(for artifact: ChatArtifact, now: Date) -> String {
        var parts: [String] = []
        switch artifact.target {
        case .hostFile(_, let size, _):
            let locationTag: String?
            if artifact.subtitle == "scratch" {
                locationTag = "scratch"
            } else if let displayPath = artifact.displayPath,
                      displayPath.hasPrefix("local://") || displayPath.contains("/")
            {
                locationTag = displayPath
            } else {
                locationTag = nil
            }
            if let locationTag {
                parts.append(locationTag)
            }
            if let size {
                parts.append(HostFileFormat.size(size))
            }
            if locationTag == nil && size == nil {
                parts.append(artifact.kind.singularTitle)
            }
        case .webURL(let url, _):
            parts.append(url.host ?? String(localized: "Web page"))
        case .transcriptEntry:
            parts.append(artifact.kind.singularTitle)
        }
        if let updatedAt = artifact.updatedAt {
            parts.append(HostFileFormat.modified(updatedAt, now: now))
        }
        return parts.joined(separator: " · ")
    }

    private func tabSwipeGesture(
        tabs: [ChatArtifact.Kind?],
        selection: Binding<ChatArtifact.Kind?>
    ) -> some Gesture {
        DragGesture(minimumDistance: 24, coordinateSpace: .local)
            .onEnded { value in
                guard tabs.count > 1 else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                let predictedDX = value.predictedEndTranslation.width
                let predictedDY = value.predictedEndTranslation.height
                guard abs(dx) > abs(dy) * 1.4, abs(predictedDX) > abs(predictedDY) * 1.4 else { return }
                guard abs(dx) >= 44 || abs(predictedDX) >= 120 else { return }
                switchTab(by: dx < 0 ? 1 : -1, tabs: tabs, selection: selection)
            }
    }

    private func switchTab(
        by step: Int,
        tabs: [ChatArtifact.Kind?],
        selection: Binding<ChatArtifact.Kind?>
    ) {
        guard tabs.count > 1 else { return }
        let currentIndex = tabs.firstIndex(of: selection.wrappedValue) ?? 0
        let nextIndex = currentIndex + step
        guard tabs.indices.contains(nextIndex) else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.snappy(duration: 0.22)) {
            selection.wrappedValue = tabs[nextIndex]
        }
    }

    private static func availableKinds(in items: [ChatArtifact]) -> [ChatArtifact.Kind] {
        ChatArtifact.Kind.allCases.filter { kind in
            items.contains { $0.kind == kind }
        }
    }

    private static func filtered(
        _ items: [ChatArtifact],
        kind: ChatArtifact.Kind?,
        query: String
    ) -> [ChatArtifact] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            if let kind, item.kind != kind {
                return false
            }
            guard !trimmed.isEmpty else { return true }
            if item.title.localizedCaseInsensitiveContains(trimmed) { return true }
            if let subtitle = item.subtitle, subtitle.localizedCaseInsensitiveContains(trimmed) { return true }
            if let displayPath = item.displayPath, displayPath.localizedCaseInsensitiveContains(trimmed) { return true }
            switch item.target {
            case .hostFile(let path, _, _):
                return path.localizedCaseInsensitiveContains(trimmed)
            case .webURL(let url, let sourcePath):
                return url.absoluteString.localizedCaseInsensitiveContains(trimmed)
                    || (sourcePath?.localizedCaseInsensitiveContains(trimmed) ?? false)
            case .transcriptEntry:
                return false
            }
        }
    }
}

private struct ChatArtifactsSearchableModifier: ViewModifier {
    let isEnabled: Bool
    @Binding var text: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content
                .searchable(
                    text: $text,
                    placement: .navigationBarDrawer(displayMode: .automatic),
                    prompt: String(localized: "Filter artifacts")
                )
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        } else {
            content
        }
    }
}

private struct ChatArtifactRow: View {
    let artifact: ChatArtifact
    let subtitle: String?
    let detail: String
    let isRecent: Bool
    let isDimmed: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: displayTitle)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .truncationMode(titleTruncationMode)
                    if artifact.needsFeedback {
                        Text("Needs review")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color(uiColor: AgentStatusPalette.yellowInk))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Color(uiColor: AgentStatusPalette.yellowInk).opacity(0.16),
                                in: Capsule()
                            )
                            .fixedSize()
                    }
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
                if !detail.isEmpty {
                    HStack(spacing: 5) {
                        if isRecent {
                            Circle()
                                .fill(.green)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                        }
                        Text(verbatim: detail)
                            .font(.caption)
                            .foregroundStyle(isRecent ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 8)

            trailingAccessory
        }
        .opacity(isDimmed ? 0.55 : 1)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var displayTitle: String {
        switch artifact.target {
        case .transcriptEntry:
            let cleaned = ChatArtifact.cleanInlineMarkdown(artifact.title)
            return cleaned.isEmpty ? artifact.title : cleaned
        case .hostFile, .webURL:
            return artifact.title
        }
    }

    private var titleTruncationMode: Text.TruncationMode {
        switch artifact.target {
        case .hostFile: .middle
        case .webURL, .transcriptEntry: .tail
        }
    }

    @ViewBuilder
    private var trailingAccessory: some View {
        switch artifact.target {
        case .webURL:
            Image(systemName: "arrow.up.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        case .hostFile, .transcriptEntry:
            Image(systemName: "chevron.forward")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
    }
}

struct ChatArtifactMarkdownSheet: View {
    let title: String
    let markdown: String
    let onJumpToMessage: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var showsSource = false
    @State private var blocks: [ChatMarkdownBlock]?

    var body: some View {
        NavigationStack {
            Group {
                if markdown.isEmpty {
                    ContentUnavailableView("Empty Plan", systemImage: "doc.text")
                } else if let blocks, !showsSource {
                    ScrollView {
                        ChatMarkdownView(blocks: blocks)
                            .textSelection(.enabled)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 16)
                            .frame(maxWidth: ReadableColumn.width)
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("chat.artifacts.markdown-rendered")
                } else {
                    HostFileTextView(text: markdown, startsAtEnd: false)
                        .ignoresSafeArea(edges: .bottom)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text(verbatim: title)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("In-chat plan")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let onJumpToMessage {
                        Button("Jump to Message", systemImage: "arrow.turn.up.left") {
                            onJumpToMessage()
                        }
                        .accessibilityIdentifier("chat.artifacts.jump-to-message")
                    }
                    Menu {
                        if blocks != nil {
                            Button(
                                showsSource ? "View Rendered" : "View Source",
                                systemImage: showsSource ? "doc.richtext" : "chevron.left.forwardslash.chevron.right"
                            ) {
                                showsSource.toggle()
                            }
                        }
                        Button("Copy Markdown", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = markdown
                        }
                        ShareLink(item: markdown) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis")
                    }
                }
            }
        }
        .task(id: markdown) {
            let text = markdown
            guard text.utf8.count <= HostFilePreview.renderedMarkdownLimit else {
                blocks = nil
                return
            }
            blocks = await Task.detached {
                ChatMarkdown.blocks(from: text)
            }.value
        }
    }
}

private struct ChatArtifactsKindFilterBar: ViewModifier {
    let kinds: [ChatArtifact.Kind]
    let items: [ChatArtifact]
    @Binding var selection: ChatArtifact.Kind?

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.safeAreaBar(edge: .top, spacing: 0) { filter }
        } else {
            content.safeAreaInset(edge: .top, spacing: 0) {
                filter.background(Color(uiColor: .systemGroupedBackground))
            }
        }
    }

    @ViewBuilder
    private var filter: some View {
        if kinds.count > 1 {
            ChatArtifactsKindFilter(kinds: kinds, items: items, selection: $selection)
        }
    }
}

private struct ChatArtifactsKindFilter: View {
    let kinds: [ChatArtifact.Kind]
    let items: [ChatArtifact]
    @Binding var selection: ChatArtifact.Kind?
    @State private var listMargin: CGFloat = 16

    var body: some View {
        Group {
            if kinds.count <= 3 {
                Picker("Filter Artifacts", selection: $selection) {
                    Text("All (\(items.count))").tag(ChatArtifact.Kind?.none)
                    ForEach(kinds, id: \.self) { kind in
                        let count = items.count { $0.kind == kind }
                        Text("\(kind.displayTitle) (\(count))").tag(Optional(kind))
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, listMargin)
                .padding(.top, 4)
                .padding(.bottom, 8)
                .accessibilityIdentifier("chat.artifacts.filter-segmented")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip(title: String(localized: "All"), count: items.count, kind: nil)
                        ForEach(kinds, id: \.self) { kind in
                            chip(
                                title: kind.displayTitle,
                                count: items.count { $0.kind == kind },
                                kind: kind
                            )
                        }
                    }
                }
                .contentMargins(.horizontal, listMargin, for: .scrollContent)
                .padding(.top, 4)
                .padding(.bottom, 8)
            }
        }
        .background(SystemLayoutMarginReader { listMargin = $0 })
    }

    private func chip(title: String, count: Int, kind: ChatArtifact.Kind?) -> some View {
        let isSelected = selection == kind
        return Button {
            selection = kind
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: title)
                Text(verbatim: "\(count)")
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? AnyShapeStyle(Color(uiColor: .systemBackground).opacity(0.75)) : AnyShapeStyle(.secondary))
            }
            .font(.subheadline.weight(isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? Color(uiColor: .systemBackground) : Color.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 34)
            .background(isSelected ? AnyShapeStyle(Color.primary) : AnyShapeStyle(.fill.tertiary), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct EmptyAreaHorizontalSwipeInstaller: UIViewRepresentable {
    let isEnabled: Bool
    let onSwipe: @MainActor (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled, onSwipe: onSwipe)
    }

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        let coordinator = context.coordinator
        view.onLayout = { [weak coordinator] probe in
            coordinator?.attachIfNeeded(from: probe)
        }
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onSwipe = onSwipe
        context.coordinator.attachIfNeeded(from: uiView)
    }

    static func dismantleUIView(_ uiView: ProbeView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class ProbeView: UIView {
        var onLayout: ((ProbeView) -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) {
            nil
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onLayout?(self)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?(self)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled: Bool
        var onSwipe: @MainActor (Int) -> Void
        weak var attachedView: UIScrollView?
        private var recognizer: UIPanGestureRecognizer?

        init(isEnabled: Bool, onSwipe: @escaping @MainActor (Int) -> Void) {
            self.isEnabled = isEnabled
            self.onSwipe = onSwipe
        }

        func attachIfNeeded(from probe: UIView) {
            guard let listView = findListScrollView(from: probe) else { return }
            if attachedView === listView, recognizer != nil { return }
            detach()
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.delegate = self
            pan.cancelsTouchesInView = false
            listView.addGestureRecognizer(pan)
            attachedView = listView
            recognizer = pan
        }

        func detach() {
            if let attachedView, let recognizer {
                attachedView.removeGestureRecognizer(recognizer)
            }
            attachedView = nil
            recognizer = nil
        }

        private func findListScrollView(from probe: UIView) -> UIScrollView? {
            var responder: UIResponder? = probe
            while let current = responder, !(current is UIViewController) {
                responder = current.next
            }
            guard let rootView = (responder as? UIViewController)?.view else { return nil }
            var queue: [UIView] = [rootView]
            var index = 0
            while index < queue.count {
                let candidate = queue[index]
                index += 1
                if let collectionView = candidate as? UICollectionView {
                    return collectionView
                }
                if let tableView = candidate as? UITableView {
                    return tableView
                }
                queue.append(contentsOf: candidate.subviews)
            }
            return nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard isEnabled, let attachedView else { return false }
            var current: UIView? = touch.view
            while let view = current {
                if view is UICollectionViewCell || view is UITableViewCell || view is UIControl {
                    return false
                }
                if view === attachedView {
                    break
                }
                current = view.superview
            }
            let point = touch.location(in: attachedView)
            if let collectionView = attachedView as? UICollectionView,
               collectionView.indexPathForItem(at: point) != nil
            {
                return false
            }
            if let tableView = attachedView as? UITableView,
               tableView.indexPathForRow(at: point) != nil
            {
                return false
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard gesture.state == .ended, isEnabled, let view = gesture.view else { return }
            let translation = gesture.translation(in: view)
            let velocity = gesture.velocity(in: view)
            let dx = translation.x
            let dy = translation.y
            let vx = velocity.x
            let vy = velocity.y
            guard abs(dx) > abs(dy) * 1.4 else { return }
            let reachedDistance = abs(dx) >= 44
            let reachedFlick = abs(dx) >= 20 && abs(vx) >= 350 && abs(vx) > abs(vy) * 1.4
            guard reachedDistance || reachedFlick else { return }
            onSwipe(dx < 0 ? 1 : -1)
        }
    }
}
