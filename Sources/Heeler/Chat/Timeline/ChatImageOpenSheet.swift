import SwiftUI
import UIKit
import HeelerChatCore
import HeelerCore
import HeelerDomain

typealias ChatImageFinder = @MainActor (String, ChatImageSearch?) async throws -> ChatImageSearch

@MainActor
@Observable
final class ChatImageOpening {
    enum Phase: Equatable {
        case searching
        case found(ChatImageSearch)
        case failed(String)
    }

    let written: String
    private(set) var phase = Phase.searching
    private(set) var isChecking = false
    @ObservationIgnored private let find: ChatImageFinder
    @ObservationIgnored private var task: Task<Void, Never>?

    init(written: String, find: @escaping ChatImageFinder) {
        self.written = written
        self.find = find
    }

    func search() {
        run(after: nil)
    }

    func checkRest() {
        guard case .found(let search) = phase else { return }
        run(after: search)
    }

    func cancel() {
        task?.cancel()
        task = nil
        isChecking = false
    }

    private func run(after earlier: ChatImageSearch?) {
        task?.cancel()
        isChecking = phase != .searching
        task = Task { [weak self, written, find] in
            var next: Phase?
            do {
                next = .found(try await find(written, earlier))
            } catch {
                next = earlier == nil ? .failed(error.localizedDescription) : nil
            }
            guard !Task.isCancelled, let self else { return }
            withAnimation {
                if let next { self.phase = next }
                self.isChecking = false
            }
            self.task = nil
        }
    }
}

struct ChatImageOpenSheet: View {
    private let title: String
    private let loadImage: ChatImagePreviewController.Loader
    private let thumbnails: ChatImageThumbnails?
    @State private var opening: ChatImageOpening
    @Environment(\.dismiss) private var dismiss

    init(
        written: String, title: String?, find: @escaping ChatImageFinder,
        loadImage: @escaping ChatImagePreviewController.Loader, thumbnails: ChatImageThumbnails?
    ) {
        self.title = title ?? RemoteHostPath.lastComponent(of: written)
        self.loadImage = loadImage
        self.thumbnails = thumbnails
        _opening = State(initialValue: ChatImageOpening(written: written, find: find))
    }

    var body: some View {
        NavigationStack {
            root
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { done }
                .navigationDestination(for: ChatImageSearch.Match.self) { match in
                    ChatImageOpenPage(path: match.path, source: source(of: match), loadImage: loadImage)
                        .navigationTitle(title)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { done }
                }
        }
        .task { opening.search() }
        .onDisappear { opening.cancel() }
    }

    @ToolbarContentBuilder
    private var done: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            if #available(iOS 26.0, *) {
                Button(role: .confirm) { dismiss() }
            } else {
                Button("Done") { dismiss() }
            }
        }
    }

    private func source(of match: ChatImageSearch.Match) -> String {
        guard case .found(let search) = opening.phase else { return match.path }
        return search.source(of: match)
    }

    @ViewBuilder
    private var root: some View {
        switch opening.phase {
        case .searching:
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .systemBackground))
                .accessibilityIdentifier("chat.image-open.searching")
        case .found(let search):
            if let match = search.matches.first, search.matches.count == 1 {
                ChatImageOpenPage(
                    path: match.path, source: search.source(of: match), pending: search.pending,
                    isChecking: opening.isChecking, checkRest: { opening.checkRest() }, loadImage: loadImage)
            } else if search.matches.isEmpty {
                ChatImageProblemPage(
                    search: search, isChecking: opening.isChecking, retry: { opening.search() })
            } else {
                ChatImageMatchList(search: search, thumbnails: thumbnails)
            }
        case .failed(let message):
            List {
                Section {
                    ChatImageProblemCard(
                        badge: .warning, title: Text("Couldn't Open the Image"), message: Text(verbatim: message),
                        isChecking: opening.isChecking, retry: { opening.search() })
                }
            }
            .accessibilityIdentifier("chat.image-open.failed")
        }
    }
}

private struct ChatImagePreviewPage: UIViewControllerRepresentable {
    let path: String
    let loadImage: ChatImagePreviewController.Loader

    func makeUIViewController(context: Context) -> ChatImagePreviewController {
        ChatImagePreviewController(path: path, loadImage: loadImage)
    }

    func updateUIViewController(_ controller: ChatImagePreviewController, context: Context) {}
}

private struct ChatImageOpenPage: View {
    let path: String
    let source: String
    var pending = 0
    var isChecking = false
    var checkRest: () -> Void = {}
    let loadImage: ChatImagePreviewController.Loader
    @State private var hasBottomInset = true

    var body: some View {
        VStack(spacing: 0) {
            ChatImagePreviewPage(path: path, loadImage: loadImage)
                .id(path)
            caption
        }
        .background(Color(uiColor: .systemBackground))
        .onGeometryChange(for: Bool.self) { $0.safeAreaInsets.bottom > 0 } action: { hasBottomInset = $0 }
    }

    private var caption: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "folder")
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: source)
                        .lineLimit(2)
                        .truncationMode(.head)
                        .accessibilityIdentifier("chat.image-open.source")
                    if pending > 0 {
                        Text("\(pending) more folders not checked")
                            .font(.footnote)
                    }
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if pending > 0 {
                if isChecking {
                    ProgressView()
                        .padding(.trailing, 20)
                } else {
                    Button("Check Now", action: checkRest)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("chat.image-open.check-now")
                }
            }
        }
        .padding(.horizontal, hasBottomInset ? 18 : 24)
        .padding(.bottom, hasBottomInset ? 12 : 24)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }
}

private struct ChatImageMatchList: View {
    let search: ChatImageSearch
    let thumbnails: ChatImageThumbnails?

    var body: some View {
        let now = Date.now
        List {
            Section {
                ForEach(search.matches) { match in
                    NavigationLink(value: match) {
                        HStack(spacing: 12) {
                            ChatImageMatchThumbnail(path: match.path, thumbnails: thumbnails)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: search.shown(match.folder))
                                    .lineLimit(1)
                                    .truncationMode(.head)
                                HostFileRecency(
                                    lead: match.size.map(HostFileFormat.size) ?? "", modified: match.modified,
                                    now: now
                                )
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityHint("Opens the image")
                }
            } header: {
                Text("Found in \(search.matches.count) Folders")
            } footer: {
                Text("Chat opens an image by itself when only one file on the Host has its name.")
            }
        }
        .accessibilityIdentifier("chat.image-open.matches")
    }
}

private struct ChatImageMatchThumbnail: View {
    let path: String
    let thumbnails: ChatImageThumbnails?

    var body: some View {
        ZStack {
            Color(uiColor: .secondarySystemFill)
            switch thumbnails?.phase(of: path) {
            case .loaded(let image):
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            case .loading:
                ProgressView()
                    .controlSize(.small)
            default:
                Image(systemName: "photo")
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: 84, height: 56)
        .clipShape(.rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
        }
        .accessibilityHidden(true)
        .onAppear { thumbnails?.appear(path) }
        .onDisappear { thumbnails?.disappear(path) }
    }
}

private struct ChatImageProblemCard: View {
    enum Badge { case question, warning }

    let badge: Badge
    let title: Text
    let message: Text
    let isChecking: Bool
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            hero
            title
                .font(.title3.bold())
                .multilineTextAlignment(.center)
                .padding(.top, 14)
                .accessibilityAddTraits(.isHeader)
            message
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 4)
            Button(action: retry) {
                Text("Try Again")
                    .opacity(isChecking ? 0 : 1)
                    .overlay {
                        if isChecking { ProgressView().tint(.white) }
                    }
                    .frame(maxWidth: 400)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .allowsHitTesting(!isChecking)
            .padding(.top, 18)
            .accessibilityIdentifier("chat.image-open.retry")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
    }

    private var hero: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(Color(uiColor: .tertiarySystemFill))
            .frame(width: 108, height: 72)
            .overlay {
                Image(systemName: "photo")
                    .font(.title)
                    .foregroundStyle(.tertiary)
            }
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: badge == .question ? "questionmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.title2)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, badge == .question ? Color(uiColor: .systemGray) : Color.errorInk)
                    .padding(2)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
                    .offset(x: 10, y: 10)
            }
            .padding(.top, 6)
            .padding(.bottom, 4)
            .accessibilityHidden(true)
    }
}

private struct ChatImageProblemPage: View {
    let search: ChatImageSearch
    let isChecking: Bool
    let retry: () -> Void

    var body: some View {
        List {
            Section {
                if search.unanswered > 0 {
                    ChatImageProblemCard(
                        badge: .warning, title: Text("Couldn't Look Everywhere"),
                        message: Text(
                            "The Host didn't answer for \(search.unanswered) of \(search.folders.count) folders. “\(search.name)” may be in one of them."
                        ),
                        isChecking: isChecking, retry: retry)
                } else {
                    ChatImageProblemCard(
                        badge: .question, title: Text("Image Not Found"),
                        message: Text("No file named “\(search.name)” is in the folders this conversation has used."),
                        isChecking: isChecking, retry: retry)
                }
            }
            Section {
                ForEach(search.folders) { folder in
                    HStack(spacing: 12) {
                        icon(folder.result)
                            .font(.title3)
                            .frame(width: 28)
                            .accessibilityHidden(true)
                        Text(verbatim: search.shown(folder.path))
                            .lineLimit(1)
                            .truncationMode(.head)
                        Spacer(minLength: 8)
                        switch folder.result {
                        case .absent:
                            EmptyView()
                        case .noAccess:
                            Text("No Access")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        case .noAnswer:
                            Text("No Answer")
                                .font(.subheadline)
                                .foregroundStyle(.errorInk)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Text("Looked in \(search.folders.count) Folders")
            } footer: {
                Text("Chat looks in the Agent's directory, the Workspace, and the folders this conversation names.")
            }
        }
        .accessibilityIdentifier("chat.image-open.problem")
    }

    @ViewBuilder
    private func icon(_ result: ChatImageSearch.Folder.Result) -> some View {
        switch result {
        case .absent: Image(systemName: "folder.fill").foregroundStyle(.tint)
        case .noAccess: Image(systemName: "lock").foregroundStyle(.secondary)
        case .noAnswer: Image(systemName: "exclamationmark.triangle").foregroundStyle(.errorInk)
        }
    }
}
