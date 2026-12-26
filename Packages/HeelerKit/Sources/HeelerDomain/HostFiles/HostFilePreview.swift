import Foundation
import Observation
import HeelerCore
import HeelerChatCore

/// One Host file open in Files. Text is read in place, a megabyte at a time;
/// anything else is copied to this device first, because the system's
/// viewers and the share sheet read local files. A whole copy stays in
/// `HostFileCache`, so the same version of the file opens again from it
/// without a download; one the cache cannot keep is removed when the preview
/// closes. Either way the file comes in pieces sized to the link
/// (`HostFilePace`).
@MainActor
@Observable
package final class HostFilePreview: Identifiable {
    /// The largest file Files copies to this device, as an upload's is.
    package static let copyLimit: UInt64 = 64 << 20
    /// How much text one read shows.
    package static let textWindow: UInt64 = 1 << 20
    /// Markdown past this size is shown as its source: laying it out all at
    /// once would stall the page.
    package static let renderedMarkdownLimit = 256 << 10

    package enum TextPortion: Equatable, Sendable {
        case whole
        case start
        case end
    }

    package struct TextDocument: Equatable, Sendable {
        package let text: String
        package let portion: TextPortion
        /// Markdown that fits, laid out; nil for anything else.
        package let markdown: [ChatMarkdownBlock]?

        package init(
            text: String,
            portion: TextPortion,
            markdown: [ChatMarkdownBlock]?
        ) {
            self.text = text
            self.portion = portion
            self.markdown = markdown
        }
    }

    package enum Phase: Equatable {
        case loading
        /// Text on its way, once it is more than one piece.
        case reading(received: UInt64, total: UInt64)
        case copying(received: UInt64, total: UInt64)
        case text(TextDocument)
        case html(URL)
        case image(URL)
        case media(URL)
        case document(URL)
        /// Not something Files shows; it can still be shared or saved.
        case noPreview
        case tooLarge
        case failed(String)
    }

    /// What a finished copy is for.
    package enum Export: Equatable, Sendable {
        case share
        case save
    }

    package struct PresentedExport: Identifiable, Equatable {
        package let id = UUID()
        package let url: URL
        package let export: Export

        package init(
            url: URL,
            export: Export
        ) {
            self.url = url
            self.export = export
        }
    }

    package private(set) var path: String
    /// Chat resolves the written path on open, so home lookup failures use
    /// the same failure view and retry action as the file read itself.
    @ObservationIgnored private var resolvePath: (() async throws -> String)?
    @ObservationIgnored private let openFolder: (@MainActor (String) -> Void)?
    package let name: String
    /// Optional short display title (such as `Video #1` when opened from a Chat
    /// staged video link) shown in the navigation bar while keeping `name` for
    /// file-kind detection and local copy naming.
    package let displayTitle: String?
    package let kind: HostFileKind
    package private(set) var size: UInt64?
    package private(set) var modified: Date?
    package private(set) var phase = Phase.loading
    /// A copy being made for Share or Save while the page shows something
    /// else; nil when none is.
    package private(set) var exportProgress: (received: UInt64, total: UInt64)?
    package var presentedExport: PresentedExport?
    package var exportFailure: String?
    /// Markdown shows laid out until its source is asked for.
    package var showsMarkdownSource = false

    /// The whole file on this device.
    private enum Copy {
        /// The cache's, which stays when the preview closes.
        case kept(URL)
        /// One the cache did not take, which goes when the preview closes.
        case own(URL)

        var url: URL {
            switch self {
            case .kept(let url), .own(let url): url
            }
        }
    }

    @ObservationIgnored private let files: ChatHostFiles
    @ObservationIgnored private let hostID: Host.ID
    /// The terminal id of the Agent this preview opened from, which keeps
    /// the copy until that Agent is closed or removed.
    @ObservationIgnored private let opener: String
    @ObservationIgnored private let cache: HostFileCache
    @ObservationIgnored private let pace: HostFilePace
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var exportTask: Task<Void, Never>?
    /// The whole file on this device, once something needed it.
    @ObservationIgnored private var copy: Copy?
    /// What the Host last said the file is, which finds its kept copy; nil
    /// before it said, or when it gave no modification time.
    @ObservationIgnored private var key: HostFileCache.Key?
    /// A whole text file's bytes, which make its copy without a second read.
    @ObservationIgnored private var wholeText: Data?
    @ObservationIgnored private var isDiscarded = false
    @ObservationIgnored private var loadGeneration: UInt64 = 0
    private var waitsForStatus = false
    @ObservationIgnored private var openedBeforeShowing = false

    package init(
        path: String, name: String, displayTitle: String? = nil, size: UInt64?, modified: Date?,
        files: ChatHostFiles, hostID: Host.ID, openedBy opener: String, cache: HostFileCache,
        pace: HostFilePace, resolvePath: (() async throws -> String)? = nil,
        openFolder: (@MainActor (String) -> Void)? = nil
    ) {
        self.path = path
        self.resolvePath = resolvePath
        self.openFolder = openFolder
        self.name = name
        self.displayTitle = displayTitle
        self.size = size
        self.modified = modified
        self.files = files
        self.hostID = hostID
        self.opener = opener
        self.cache = cache
        self.pace = pace
        kind = HostFileKind(name: name)
    }

    package var detail: String {
        HostFileFormat.detail(size: size, modified: modified)
    }

    /// Whether Share and Save have a file they may copy.
    package var canExport: Bool {
        guard let size else { return false }
        return size <= Self.copyLimit
    }

    package var isCopying: Bool {
        if case .copying = phase { return true }
        return false
    }

    package var rendersHTML: Bool {
        guard kind == .html, let size else { return false }
        return size > 0 && size <= Self.copyLimit
    }

    package var isReadyToShow: Bool {
        !waitsForStatus || phase != .loading
    }

    package func openBeforeShowing(waitingAtMost limit: Duration) {
        waitsForStatus = true
        openedBeforeShowing = true
        open()
        Task { [weak self] in
            try? await Task.sleep(for: limit)
            self?.waitsForStatus = false
        }
    }

    package func pageAppeared() {
        if openedBeforeShowing {
            openedBeforeShowing = false
        } else {
            open()
        }
    }

    /// The page showed, or Try Again was tapped.
    package func open() {
        task?.cancel()
        loadGeneration &+= 1
        let generation = loadGeneration
        phase = .loading
        task = Task { [weak self] in await self?.load(generation: generation) }
    }

    /// Cancel on the copying page: back to the folder is the caller's.
    package func cancel() {
        loadGeneration &+= 1
        task?.cancel()
        task = nil
    }

    package func showText(_ portion: TextPortion) {
        guard let size, portion != .whole else { return }
        replacePhase { preview, generation in
            .text(try await preview.readText(portion, size: size, generation: generation))
        }
    }

    package func showHTMLSource() {
        guard case .html = phase, let size else { return }
        let portion: TextPortion = size <= Self.textWindow ? .whole : .start
        replacePhase { preview, generation in
            .text(try await preview.readText(portion, size: size, generation: generation))
        }
    }

    package func showRenderedHTML() {
        guard rendersHTML, let size else { return }
        replacePhase { preview, generation in
            .html(try await preview.copyForViewing(size: size, generation: generation))
        }
    }

    private func replacePhase(with next: @escaping @MainActor (HostFilePreview, UInt64) async throws -> Phase) {
        task?.cancel()
        loadGeneration &+= 1
        let generation = loadGeneration
        phase = .loading
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let nextPhase = try await next(self, generation)
                guard self.isCurrentLoad(generation) else { return }
                self.phase = nextPhase
            } catch {
                self.fail(error, generation: generation)
            }
        }
    }

    package func export(_ export: Export) {
        guard canExport, exportTask == nil, let size else { return }
        if let url = copyOnDevice() {
            presentedExport = PresentedExport(url: url, export: export)
            return
        }
        exportTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.exportTask = nil
                self.exportProgress = nil
            }
            do {
                let url: URL
                if let wholeText = self.wholeText {
                    url = try await self.write(wholeText)
                } else {
                    self.exportProgress = (0, size)
                    url = try await self.copyFile(size: size) { [weak self] received in
                        self?.exportProgress = (received, size)
                    }
                }
                guard !Task.isCancelled else { return }
                self.presentedExport = PresentedExport(url: url, export: export)
            } catch {
                guard !Task.isCancelled, !HostFilesFailure.isCancellation(error) else { return }
                self.exportFailure = Self.message(for: error)
            }
        }
    }

    package func cancelExport() {
        exportTask?.cancel()
    }

    /// The preview closed: the cache keeps its copy, and nothing else it
    /// read stays on this device.
    package func discard() {
        isDiscarded = true
        loadGeneration &+= 1
        task?.cancel()
        exportTask?.cancel()
        dropCopy()
    }

    private func dropCopy() {
        if case .own(let url) = copy {
            Task { [cache] in await cache.discard(url) }
        }
        copy = nil
        wholeText = nil
    }

    /// The copy while it is still on this device. The cache can let a kept
    /// one go while the preview is open (for a newer version of the file,
    /// its size limit, or Clear), and then the file is copied again.
    private func copyOnDevice() -> URL? {
        guard let copy else { return nil }
        if FileManager.default.fileExists(atPath: copy.url.path) { return copy.url }
        self.copy = nil
        return nil
    }

    // MARK: Reading

    private func load(generation: UInt64) async {
        do {
            if let resolvePath {
                let resolved = try await resolvePath()
                try checkCurrentLoad(generation)
                path = resolved
                self.resolvePath = nil
            }
            guard RemoteFilePath.isAcceptable(path) else {
                phase = .failed(String(localized: "Files can't open this path."))
                return
            }
            let asked = ContinuousClock.now
            guard let status = try await files.status(path) else {
                guard isCurrentLoad(generation) else { return }
                phase = .failed(HostFilesFailure.missing.fileMessage)
                return
            }
            pace.roundTrip(took: asked.duration(to: .now))
            guard isCurrentLoad(generation) else { return }
            if status.kind == .directory, let openFolder {
                openFolder(path)
                return
            }
            waitsForStatus = false
            guard status.kind == .regular, let size = status.size else {
                phase = .failed(String(localized: "This is not a file Files can open."))
                return
            }
            self.size = size
            modified = status.modificationTime.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? modified
            let key = HostFileCache.Key(
                hostID: hostID, path: path, size: size, modificationTime: status.modificationTime)
            if key != self.key {
                dropCopy()
                self.key = key
            }
            if copy == nil, let key, let kept = await cache.file(for: key, openedBy: opener) {
                guard isCurrentLoad(generation) else { return }
                copy = .kept(kept)
            }
            guard isCurrentLoad(generation) else { return }
            if size == 0, kind != .markdown, kind != .html, kind != .other {
                phase = .noPreview
                return
            }
            switch kind {
            case .image where size <= UInt64(ChatImagePreviewReader.maximumBytes):
                let url = try await copyForViewing(size: size, generation: generation)
                guard isCurrentLoad(generation) else { return }
                phase = .image(url)
            case .video, .audio:
                if size <= Self.copyLimit {
                    let url = try await copyForViewing(size: size, generation: generation)
                    guard isCurrentLoad(generation) else { return }
                    phase = .media(url)
                } else {
                    phase = .tooLarge
                }
            case .document:
                if size <= Self.copyLimit {
                    let url = try await copyForViewing(size: size, generation: generation)
                    guard isCurrentLoad(generation) else { return }
                    phase = .document(url)
                } else {
                    phase = .tooLarge
                }
            case .html where rendersHTML:
                let url = try await copyForViewing(size: size, generation: generation)
                guard isCurrentLoad(generation) else { return }
                phase = .html(url)
            case .image:
                phase = size <= Self.copyLimit ? .noPreview : .tooLarge
            case .markdown, .html, .other:
                try await loadText(size: size, generation: generation)
            }
        } catch {
            fail(error, generation: generation)
        }
    }

    private func loadText(size: UInt64, generation: UInt64) async throws {
        let window = min(size, Self.textWindow)
        let start = try await read(
            from: 0, count: window, size: size, generation: generation, while: HostFileText.looksLikeText)
        guard isCurrentLoad(generation) else { return }
        guard HostFileText.looksLikeText(start) else {
            phase = size <= Self.copyLimit ? .noPreview : .tooLarge
            return
        }
        let isWhole = window == size
        let document = await Self.document(from: start, portion: isWhole ? .whole : .start, kind: kind)
        guard isCurrentLoad(generation) else { return }
        if isWhole, copy == nil { wholeText = start }
        phase = .text(document)
        if let wholeText, key != nil { _ = try? await write(wholeText) }
    }

    private func readText(_ portion: TextPortion, size: UInt64, generation: UInt64) async throws -> TextDocument {
        let window = min(size, Self.textWindow)
        let offset = portion == .end ? size - window : 0
        let data = try await read(from: offset, count: window, size: size, generation: generation)
        try checkCurrentLoad(generation)
        let document = await Self.document(from: data, portion: portion, kind: kind)
        try checkCurrentLoad(generation)
        return document
    }

    private static func document(
        from data: Data, portion: TextPortion, kind: HostFileKind
    ) async -> TextDocument {
        let markdownLimit = renderedMarkdownLimit
        // Decoding and Markdown's parse both stay off the main actor.
        return await Task.detached {
            let text = HostFileText.decode(
                data, cutAtStart: portion == .end, cutAtEnd: portion == .start)
            let rendersMarkdown = kind == .markdown && portion == .whole
                && data.count <= markdownLimit
            return TextDocument(
                text: text, portion: portion,
                markdown: rendersMarkdown ? ChatMarkdown.blocks(from: text) : nil)
        }.value
    }

    /// `count` bytes from `offset`, from the copy on this device when there
    /// is one, otherwise a piece at a time from the Host for as long as
    /// `isWanted` takes what has come. Past the first piece the page shows
    /// how far the read is.
    private func read(
        from offset: UInt64, count: UInt64, size: UInt64, generation: UInt64,
        while isWanted: (Data) -> Bool = { _ in true }
    ) async throws -> Data {
        if let copy {
            let data = await Self.read(copy.url, from: offset, count: count)
            try checkCurrentLoad(generation)
            if let data { return data }
            dropCopy()
        }
        var data = Data()
        while UInt64(data.count) < count, data.isEmpty || isWanted(data) {
            try checkCurrentLoad(generation)
            let remaining = count - UInt64(data.count)
            data.append(
                try await HostFileCopy.piece(
                    of: path, at: offset + UInt64(data.count),
                    upTo: data.isEmpty ? min(remaining, UInt64(HostFilePace.largestUnpacedPiece)) : remaining,
                    size: size, files: files, pace: pace))
            try checkCurrentLoad(generation)
            if UInt64(data.count) < count {
                phase = .reading(received: UInt64(data.count), total: count)
            }
        }
        return data
    }

    private nonisolated static func read(_ url: URL, from offset: UInt64, count: UInt64) async -> Data? {
        await Task.detached {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            guard (try? handle.seek(toOffset: offset)) != nil,
                let data = try? handle.read(upToCount: Int(count)), UInt64(data.count) == count
            else { return nil }
            return data
        }.value
    }

    // MARK: Copying

    private func copyForViewing(size: UInt64, generation: UInt64) async throws -> URL {
        if let url = copyOnDevice() { return url }
        try checkCurrentLoad(generation)
        phase = .copying(received: 0, total: size)
        return try await copyFile(size: size) { [weak self] received in
            guard let self, self.isCurrentLoad(generation), self.isCopying else { return }
            self.phase = .copying(received: received, total: size)
        }
    }

    private func copyFile(
        size: UInt64, progress: @escaping @MainActor @Sendable (UInt64) -> Void
    ) async throws -> URL {
        if let url = copyOnDevice() { return url }
        // The copy keeps the file's name, which is what a share shows.
        let download = try await cache.newDownload(named: name)
        do {
            try await HostFileCopy.run(
                path: path, size: size, files: files, pace: pace, to: download, progress: progress)
        } catch {
            await cache.discard(download)
            throw error
        }
        return try await adopt(download)
    }

    private func write(_ data: Data) async throws -> URL {
        if let url = copyOnDevice() { return url }
        let download = try await cache.newDownload(named: name)
        do {
            try data.write(to: download, options: [.atomic, .completeFileProtectionUnlessOpen])
        } catch {
            await cache.discard(download)
            throw error
        }
        return try await adopt(download)
    }

    /// A finished copy goes to the cache when the Host said what finds it
    /// again, and is otherwise this preview's own.
    private func adopt(_ download: URL) async throws -> URL {
        if let key, let kept = await cache.keep(download, for: key, openedBy: opener) {
            guard !isDiscarded else {
                throw CancellationError()
            }
            dropCopy()
            copy = .kept(kept)
            return kept
        }
        guard !isDiscarded else {
            await cache.discard(download)
            throw CancellationError()
        }
        dropCopy()
        copy = .own(download)
        return download
    }

    private func isCurrentLoad(_ generation: UInt64) -> Bool {
        !isDiscarded && !Task.isCancelled && loadGeneration == generation
    }

    private func checkCurrentLoad(_ generation: UInt64) throws {
        guard isCurrentLoad(generation) else { throw CancellationError() }
    }

    private func fail(_ error: any Error, generation: UInt64) {
        guard isCurrentLoad(generation), !HostFilesFailure.isCancellation(error) else { return }
        phase = .failed(Self.message(for: error))
    }

    private static func message(for error: any Error) -> String {
        if let failure = error as? HostFileCopy.Failure { return failure.message }
        return HostFilesFailure(error).fileMessage
    }
}

/// How much of a file one request asks the Host for.
///
/// A piece's bytes hold the Host's one connection while they cross it. The
/// terminal's output waits behind them, and a piece that needs longer than a
/// request may take never arrives at all. So a piece is what the link carries
/// in about a second, as the pieces before it measured: no less than a slow
/// link still finishes, no more than pays on a fast one. Files keeps one pace
/// while it is open, so the next file starts where the last one got to.
@MainActor
package final class HostFilePace {
    package static let smallestPiece = 32 << 10
    package static let largestPiece = 4 << 20
    package static let largestUnpacedPiece = 256 << 10
    /// The first piece, before the link has carried anything.
    package static let firstPiece = 64 << 10
    /// How long one piece's bytes may hold the link.
    package static let linkTime: Duration = .seconds(1)
    /// A piece asks the Host four things, and one of them carries the file:
    /// its status, its open, the read and its close.
    package static let requestsInPiece = 4
    package static let smallestInFlight = 64 << 10
    package static let largestInFlight = 512 << 10
    package static let queueTime: Duration = .milliseconds(15)
    package static let rampRoundTrips = 1.25

    package private(set) var pieceBytes = HostFilePace.firstPiece
    private var bytesInFlight = HostFilePace.smallestInFlight
    /// What a piece costs before its bytes: its requests there and back.
    private var overhead: Duration?

    package init() {}

    /// A request with nothing to carry took this long, as a file opened.
    /// The quickest one counts: a slower answer waited behind something else
    /// on the link. One several times slower may also mean the link has
    /// worsened since the pace was learned, so that file starts no larger
    /// than a first piece.
    package func roundTrip(took elapsed: Duration) {
        let cost = elapsed * Self.requestsInPiece
        if let overhead, cost > overhead * 4 {
            pieceBytes = min(pieceBytes, Self.firstPiece)
        }
        overhead = min(overhead ?? cost, cost)
    }

    /// A piece of `bytes` arrived `elapsed` after it was asked for.
    package func piece(of bytes: Int, took elapsed: Duration) {
        // No piece costs more before its bytes than a whole one took.
        if let overhead, elapsed < overhead { self.overhead = elapsed }
        // The end of a file, or a short one, says little of the link.
        guard bytes >= Self.smallestPiece else { return }
        // With no round trip measured, all of a piece's time is its bytes'.
        let overhead = self.overhead ?? .zero
        let roundTrip = overhead / Self.requestsInPiece
        var carrying = elapsed - overhead
        if bytes > Self.largestUnpacedPiece, bytesInFlight > Self.smallestInFlight {
            carrying -= roundTrip * Self.rampRoundTrips
        }
        let shortest = max(.milliseconds(100), roundTrip)
        let filling = Double(bytes) * ((roundTrip + Self.queueTime) / max(carrying, shortest))
        let inFlight = min(Self.largestInFlight, max(Self.smallestInFlight, Int(filling)))
        // No piece is asked to be more than four times one that arrived, so a
        // wrong measure cannot ask for one that outlasts its request.
        let reachable = min(Self.largestPiece, max(pieceBytes, bytes * 4))
        // Under this the time is the estimate's own error: the link is fast.
        guard carrying > shortest else {
            pieceBytes = reachable
            bytesInFlight = max(bytesInFlight, inFlight)
            return
        }
        bytesInFlight = inFlight
        let carried = Double(bytes) * (Self.linkTime / carrying)
        let fitting = max(Self.smallestPiece, Int(min(Double(reachable), carried)))
        // One piece measures roughly, and a piece sized by one measure
        // swings past the link's speed and back. So the pace moves halfway,
        // unless the link carries under half of it: that is believed at once.
        pieceBytes = carried < Double(pieceBytes) / 2 ? fitting : (pieceBytes + fitting + 1) / 2
    }

    package func bytesInFlight(forPieceOf bytes: Int) -> Int? {
        bytes > Self.largestUnpacedPiece ? bytesInFlight : nil
    }

    /// A piece outlasted its request: the next try asks for the least.
    package func pieceTimedOut() {
        pieceBytes = Self.smallestPiece
    }

    /// The Host's connection is a new one, perhaps over another network, so
    /// the next piece is a first one again. The quickest round trip stays: a
    /// piece that was crossing as the connection changed then reads as slow,
    /// and on a slower network the pieces are only smaller than they could be.
    package func reset() {
        pieceBytes = Self.firstPiece
        bytesInFlight = Self.smallestInFlight
    }
}

/// Reads one Host file in pieces, and copies one to this device, off the
/// main actor.
package enum HostFileCopy {
    package enum Failure: Error, Equatable {
        case missing
        case changed

        package var message: String {
            switch self {
            case .missing: HostFilesFailure.missing.fileMessage
            case .changed: String(localized: "The file changed on the Host while it was being read. Try again.")
            }
        }
    }

    /// The next piece of a file from `offset`: what the pace allows, and no
    /// more than `limit`. It fails if the file's length moved under the
    /// read, because the pieces would no longer be one file.
    package static func piece(
        of path: String, at offset: UInt64, upTo limit: UInt64, size: UInt64,
        files: ChatHostFiles, pace: HostFilePace
    ) async throws -> Data {
        let wanted = Int(min(UInt64(await pace.pieceBytes), limit))
        let bytesInFlight = await pace.bytesInFlight(forPieceOf: wanted)
        let asked = ContinuousClock.now
        let slice: RemoteFileSlice
        do {
            slice = try await files.read(
                RemoteFileRange(path: path, offset: offset, maxBytes: wanted, bytesInFlight: bytesInFlight))
        } catch {
            switch error {
            case TransportError.hostFileTimedOut, TransportError.timedOut: await pace.pieceTimedOut()
            default: break
            }
            throw error
        }
        let elapsed = asked.duration(to: .now)
        guard let length = slice.length else { throw Failure.missing }
        guard length == size, !slice.data.isEmpty, slice.data.count <= wanted else {
            throw Failure.changed
        }
        await pace.piece(of: slice.data.count, took: elapsed)
        return slice.data
    }

    package static func run(
        path: String, size: UInt64, files: ChatHostFiles, pace: HostFilePace, to destination: URL,
        progress: @escaping @MainActor @Sendable (UInt64) -> Void
    ) async throws {
        let attributes: [FileAttributeKey: Any]?
        #if os(iOS)
        attributes = [.protectionKey: FileProtectionType.completeUnlessOpen]
        #else
        attributes = nil
        #endif
        guard
            FileManager.default.createFile(
                atPath: destination.path, contents: nil, attributes: attributes)
        else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: destination)
        var closed = false
        defer {
            if !closed { try? handle.close() }
        }
        var received: UInt64 = 0
        while received < size {
            try Task.checkCancellation()
            let data = try await piece(
                of: path, at: received, upTo: size - received, size: size, files: files, pace: pace)
            try handle.write(contentsOf: data)
            received += UInt64(data.count)
            await progress(received)
        }
        try Task.checkCancellation()
        try handle.close()
        closed = true
    }
}
