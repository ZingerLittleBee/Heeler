import Foundation
import Observation
import os
import HeelerCore

/// Owns one cross-media Composer staging workflow. Prepared local files belong
/// to this store; completed Host files intentionally outlive it (ADR 0005).
@MainActor
@Observable
package final class ComposerStagingStore {
    package enum Source: Sendable {
        case photo(any ImageSelection)
        case file(URL)
        case fileSelection(any FileSelection)

        fileprivate var medium: Medium {
            switch self {
            case .photo: .image
            case .file, .fileSelection: .file
            }
        }

        /// Media pill kind when this source renders as a Composer attachment
        /// pill above the input (images and videos).
        fileprivate var pillKind: ComposerImageAttachment.MediaKind? {
            switch self {
            case .photo: .image
            case .file(let url): HostFileKind(name: url.lastPathComponent) == .video ? .video : nil
            case .fileSelection(let selection): selection.isVideo ? .video : nil
            }
        }
    }

    package enum Command: Sendable, Hashable {
        case cancel
        case retry
        case copyPath
        case dismiss
    }

    package enum State: Sendable, Equatable {
        case idle
        case preparing(Medium)
        case uploading(Medium, AttachmentStageProgress)
        case failed(Failure)
        case backgroundInterrupted(Failure)
        case completed(Outcome)

        package var busyMedium: Medium? {
            switch self {
            case .preparing(let medium), .uploading(let medium, _):
                medium
            case .idle, .failed, .backgroundInterrupted, .completed:
                nil
            }
        }

        package var isBusy: Bool {
            busyMedium != nil
        }
    }

    package enum Medium: Sendable, Equatable {
        case image
        case file

        // Each message is one whole sentence per medium, so a translation
        // can place and inflect the noun as its language needs.

        fileprivate var preparing: String {
            self == .image ? String(localized: "Preparing Image…") : String(localized: "Preparing File…")
        }

        fileprivate var preparingAccessibilityLabel: String {
            self == .image ? String(localized: "Preparing Image") : String(localized: "Preparing File")
        }

        /// `percent` is already formatted, as "40%".
        fileprivate func uploading(_ percent: String) -> String {
            self == .image
                ? String(localized: "Uploading Image… \(percent)")
                : String(localized: "Uploading File… \(percent)")
        }

        fileprivate func uploadingAccessibilityLabel(_ percentage: Int) -> String {
            self == .image
                ? String(localized: "Uploading Image, \(percentage) percent")
                : String(localized: "Uploading File, \(percentage) percent")
        }

        fileprivate var uploadPaused: String {
            self == .image
                ? String(localized: "Image upload paused when Heeler moved to the background.")
                : String(localized: "File upload paused when Heeler moved to the background.")
        }

        fileprivate var overCoreFileLimit: String {
            self == .image
                ? String(localized: "This image is over the 8 MiB limit on a native Windows Host. Nothing was sent.")
                : String(localized: "This file is over the 8 MiB limit on a native Windows Host. Nothing was sent.")
        }

        fileprivate var unconfirmed: String {
            self == .image
                ? String(localized: "The Host did not confirm the image. Retry sends another copy.")
                : String(localized: "The Host did not confirm the file. Retry sends another copy.")
        }

        fileprivate var terminalEnded: String {
            self == .image
                ? String(localized: "This Terminal has ended, so the image was not sent.")
                : String(localized: "This Terminal has ended, so the file was not sent.")
        }

        /// `reason` is the Host's refusal message, as it sent it.
        fileprivate func refused(_ reason: String) -> String {
            self == .image
                ? String(localized: "The Host refused the image: \(reason)")
                : String(localized: "The Host refused the file: \(reason)")
        }

        fileprivate var uploadFailed: String {
            self == .image ? String(localized: "Image upload failed.") : String(localized: "File upload failed.")
        }

        fileprivate var preparationFailed: String {
            self == .image
                ? String(localized: "Image preparation failed.") : String(localized: "File preparation failed.")
        }

        fileprivate func inserted(copied: Bool) -> String {
            switch (self, copied) {
            case (.image, true): String(localized: "Image path inserted and copied.")
            case (.image, false): String(localized: "Image path inserted.")
            case (.file, true): String(localized: "File path inserted and copied.")
            case (.file, false): String(localized: "File path inserted.")
            }
        }

        fileprivate var preparationIcon: String {
            switch self {
            case .image: "photo"
            case .file: "doc"
            }
        }
    }

    package struct Failure: Sendable, Equatable {
        package let medium: Medium
        package let message: String
        package let isRetryable: Bool

        package init(
            medium: Medium,
            message: String,
            isRetryable: Bool
        ) {
            self.medium = medium
            self.message = message
            self.isRetryable = isRetryable
        }
    }

    package struct Outcome: Sendable, Equatable {
        package let medium: Medium
        package let path: String
        package var copied: Bool

        package init(
            medium: Medium,
            path: String,
            copied: Bool
        ) {
            self.medium = medium
            self.path = path
            self.copied = copied
        }
    }

    package struct Presentation: Sendable, Equatable {
        package let icon: String
        package let title: String
        package let accessibilityLabel: String
        package let commands: [Command]

        package init(
            icon: String,
            title: String,
            accessibilityLabel: String,
            commands: [Command]
        ) {
            self.icon = icon
            self.title = title
            self.accessibilityLabel = accessibilityLabel
            self.commands = commands
        }
    }

    /// Terminal outcomes for one `begin` operation. Picker callers can ignore
    /// this; Composer drop uses the id to fulfill a specific placeholder.
    package enum OperationEvent: Equatable, Sendable {
        case completed(id: UInt64, path: String)
        case cancelled(id: UInt64)
        case failed(id: UInt64, retryable: Bool)
        case dismissed(id: UInt64)
    }

    private enum CancellationDisposition {
        case user
        case background
    }

    private struct ImageAdapter: Sendable {
        let preparer: any ImagePreparing
        let stage: ImageStager

        func prepare(_ selection: any ImageSelection) async throws -> PreparedSource {
            let result = try await preparer.prepareWithThumbnail(
                selection,
                maximumThumbnailPixelSize: 120)
            let preview = ComposerImageAttachment.makePreview(
                from: result.image,
                thumbnailCGImage: result.thumbnail)
            return .image(result.image, preview)
        }

        func upload(
            _ image: PreparedImage,
            reporter: AttachmentStageProgressReporter
        ) async throws -> StagedSource {
            .image(try await stage(image, reporter))
        }
    }

    private struct FileAdapter: Sendable {
        let preparer: any FilePreparing
        let stage: FileStager

        func prepare(_ sourceURL: URL, generatesVideoPreview: Bool) async throws -> PreparedSource {
            let prepared = try await preparer.prepare(sourceURL)
            let preview: ComposerImageAttachment.Preview? =
                generatesVideoPreview && prepared.isVideo
                ? ComposerImageAttachment.makePendingVideoPreview(from: prepared)
                : nil
            return .file(prepared, preview)
        }

        func upload(
            _ file: PreparedFile,
            reporter: AttachmentStageProgressReporter
        ) async throws -> StagedSource {
            .file(try await stage(file, reporter))
        }
    }

    package struct PreparedPayload: Sendable {
        fileprivate let source: PreparedSource

        package var fileURL: URL {
            switch source {
            case .image(let image, _): image.fileURL
            case .file(let file, _): file.fileURL
            }
        }

        package var imagePreview: ComposerImageAttachment.Preview? {
            source.imagePreview
        }

        package func remove() throws {
            try source.remove()
        }
    }

    private struct ProgressThrottleState: Sendable {
        var lastFraction: Double = -1
        var lastReport: ContinuousClock.Instant?
    }

    fileprivate enum PreparedSource: Sendable {
        case image(PreparedImage, ComposerImageAttachment.Preview)
        case file(PreparedFile, ComposerImageAttachment.Preview?)

        var medium: Medium {
            switch self {
            case .image: .image
            case .file: .file
            }
        }

        var byteCount: Int64 {
            switch self {
            case .image(let image, _): image.byteCount
            case .file(let file, _): file.byteCount
            }
        }

        var imagePreview: ComposerImageAttachment.Preview? {
            switch self {
            case .image(_, let preview): preview
            case .file(_, let preview): preview
            }
        }

        func remove() throws {
            switch self {
            case .image(let image, _): try image.remove()
            case .file(let file, _): try file.remove()
            }
        }
    }

    private enum StagedSource: Sendable {
        case image(StagedImage)
        case file(StagedFile)

        var medium: Medium {
            switch self {
            case .image: .image
            case .file: .file
            }
        }

        var path: String {
            switch self {
            case .image(let image): image.path
            case .file(let file): file.path
            }
        }
    }

    package private(set) var state: State = .idle {
        didSet {
            let busyMedium = state.busyMedium
            if activeBusyMedium != busyMedium {
                activeBusyMedium = busyMedium
            }
        }
    }
    package private(set) var activeBusyMedium: Medium?
    /// True while the current or most recently settled operation is represented
    /// in the Composer's media pill strip (images and videos).
    package private(set) var activeOperationIsPill = false

    package var canBegin: Bool { !state.isBusy }

    package var presentation: Presentation? {
        Self.presentation(for: state)
    }

    private let imageAdapter: ImageAdapter
    private let fileAdapter: FileAdapter
    private let clipboard: any AttachmentClipboard
    private let composer: any ComposerDraftOperations

    private struct VideoPreviewTask: Sendable {
        let fileURL: URL
        let task: Task<Void, Never>
    }

    private var preparedSource: PreparedSource?
    private var operationTask: Task<Void, Never>?
    @ObservationIgnored
    private var videoPreviewTasks: [UInt64: VideoPreviewTask] = [:]
    private var operationID: UInt64 = 0
    private var cancellationDisposition: CancellationDisposition?
    private var insertsPathIntoComposer = true
    /// A core or Rex Host's upload says a transport failure in the transport's words.
    private let saysTransportFailures: Bool
    /// Optional per-operation terminal events. The picker path does not set this.
    @ObservationIgnored
    package var onOperationEvent: (@MainActor (OperationEvent) -> Void)?

    package init(
        imagePreparer: any ImagePreparing = ImagePreparer(),
        filePreparer: any FilePreparing = FilePreparer(),
        stageImage: @escaping ImageStager,
        stageFile: @escaping FileStager,
        clipboard: any AttachmentClipboard = SystemAttachmentClipboard(),
        composer: any ComposerDraftOperations,
        saysTransportFailures: Bool = false
    ) {
        self.saysTransportFailures = saysTransportFailures
        imageAdapter = ImageAdapter(preparer: imagePreparer, stage: stageImage)
        fileAdapter = FileAdapter(preparer: filePreparer, stage: stageFile)
        self.clipboard = clipboard
        self.composer = composer
    }

    deinit {
        for entry in videoPreviewTasks.values {
            entry.task.cancel()
        }
    }

    package func cancelVideoPreview(for operationID: UInt64) {
        videoPreviewTasks.removeValue(forKey: operationID)?.task.cancel()
    }

    package func cancelVideoPreview(for fileURL: URL) {
        let matchingIDs = videoPreviewTasks.compactMap { key, entry in
            entry.fileURL == fileURL ? key : nil
        }
        for id in matchingIDs {
            videoPreviewTasks.removeValue(forKey: id)?.task.cancel()
        }
    }

    package func cancelAllVideoPreviews() {
        let entries = Array(videoPreviewTasks.values)
        videoPreviewTasks.removeAll()
        for entry in entries {
            entry.task.cancel()
        }
    }

    package func startPrefetch(_ source: Source) -> Task<PreparedPayload, any Error> {
        let imageAdapter = self.imageAdapter
        let fileAdapter = self.fileAdapter
        let generatesVideoPreview = composer.retainsImageAttachments && source.pillKind != nil
        return Task.detached(priority: .userInitiated) {
            var unclaimed: PreparedSource?
            do {
                let prepared = try await Self.prepareSource(
                    source,
                    imageAdapter: imageAdapter,
                    fileAdapter: fileAdapter,
                    generatesVideoPreview: generatesVideoPreview)
                unclaimed = prepared
                try Task.checkCancellation()
                unclaimed = nil
                return PreparedPayload(source: prepared)
            } catch {
                try? unclaimed?.remove()
                throw error
            }
        }
    }

    @discardableResult
    package func beginPrefetched(
        _ result: Result<PreparedPayload, any Error>,
        medium: Medium,
        pillKind: ComposerImageAttachment.MediaKind?,
        insertPathIntoComposer: Bool = true
    ) -> UInt64? {
        guard let currentID = startOperation(
            medium: medium,
            pillKind: pillKind,
            insertPathIntoComposer: insertPathIntoComposer)
        else { return nil }
        switch result {
        case .success(let payload):
            let prepared = payload.source
            preparedSource = prepared
            let initialProgress = AttachmentStageProgress(
                transferredBytes: 0,
                totalBytes: prepared.byteCount)
            state = .uploading(prepared.medium, initialProgress)
            if let preview = prepared.imagePreview {
                composer.imageStagingDidPrepare(
                    operationID: currentID,
                    preview: preview,
                    progress: initialProgress)
            }
            startVideoPreviewIfNeeded(for: prepared, operationID: currentID)
            operationTask = Task { [weak self] in
                guard let self else { return }
                await self.runUploadBody(prepared, operationID: currentID)
            }
        case .failure(let error):
            operationTask = Task { [weak self] in
                guard let self else { return }
                self.finish(error: error, medium: medium, operationID: currentID)
            }
        }
        return currentID
    }

    @discardableResult
    package func beginPrefetching(
        _ task: Task<PreparedPayload, any Error>,
        medium: Medium,
        pillKind: ComposerImageAttachment.MediaKind?,
        insertPathIntoComposer: Bool = true
    ) -> UInt64? {
        guard let currentID = startOperation(
            medium: medium,
            pillKind: pillKind,
            insertPathIntoComposer: insertPathIntoComposer)
        else { return nil }
        operationTask = Task { [weak self] in
            guard let self else { return }
            await self.runPrefetching(task, medium: medium, operationID: currentID)
        }
        return currentID
    }

    @discardableResult
    package func begin(_ source: Source, insertPathIntoComposer: Bool = true) -> UInt64? {
        guard let currentID = startOperation(
            medium: source.medium,
            pillKind: source.pillKind,
            insertPathIntoComposer: insertPathIntoComposer)
        else { return nil }
        operationTask = Task { [weak self] in
            guard let self else { return }
            await self.runSelection(source, operationID: currentID)
        }
        return currentID
    }

    private func startOperation(
        medium: Medium,
        pillKind: ComposerImageAttachment.MediaKind?,
        insertPathIntoComposer: Bool
    ) -> UInt64? {
        guard !state.isBusy, operationTask == nil else { return nil }
        switch state {
        case .failed, .backgroundInterrupted:
            cancelVideoPreview(for: operationID)
            if activeOperationIsPill {
                composer.imageStagingDidDismiss(operationID: operationID)
            }
            publish(.dismissed(id: operationID), advancesQueue: false)
        case .idle, .completed, .preparing, .uploading:
            break
        }
        discardRetainedPreparedSource()
        cancellationDisposition = nil
        insertsPathIntoComposer = insertPathIntoComposer
        operationID &+= 1
        let currentID = operationID
        let resolvedPillKind = composer.retainsImageAttachments ? pillKind : nil
        activeOperationIsPill = resolvedPillKind != nil
        state = .preparing(medium)
        if let resolvedPillKind {
            composer.imageStagingDidBegin(operationID: currentID, kind: resolvedPillKind)
        }
        return currentID
    }

    /// Stages several picks one after another, as if each were picked once
    /// the last was in the draft; stops at the first that does not complete.
    package func beginAll(_ sources: [Source]) async {
        for source in sources {
            guard begin(source) != nil else { return }
            await operationTask?.value
            guard case .completed = state else { return }
        }
    }

    package func perform(_ command: Command) {
        switch command {
        case .cancel:
            cancel()
        case .retry:
            retry()
        case .copyPath:
            copyPath()
        case .dismiss:
            dismiss()
        }
    }

    package func didEnterBackground() {
        guard state.isBusy, let operationTask else { return }
        cancellationDisposition = .background
        operationTask.cancel()
    }

    package func leave() async {
        let abandonedID = operationID
        let previous = state
        operationID &+= 1
        let task = operationTask
        operationTask = nil
        cancellationDisposition = nil
        switch previous {
        case .preparing, .uploading, .failed, .backgroundInterrupted:
            cancelVideoPreview(for: abandonedID)
        case .idle, .completed:
            break
        }
        task?.cancel()
        await task?.value
        discardRetainedPreparedSource()
        let wasPill = activeOperationIsPill
        activeOperationIsPill = false
        state = .idle
        switch previous {
        case .preparing, .uploading:
            if wasPill {
                composer.imageStagingDidCancel(operationID: abandonedID)
            }
            publish(.cancelled(id: abandonedID))
        case .failed, .backgroundInterrupted:
            if wasPill {
                composer.imageStagingDidDismiss(operationID: abandonedID)
            }
            publish(.dismissed(id: abandonedID), advancesQueue: false)
        case .idle, .completed:
            break
        }
    }

    private func cancel() {
        guard state.isBusy, let operationTask else { return }
        cancellationDisposition = .user
        cancelVideoPreview(for: operationID)
        operationTask.cancel()
    }

    private func retry() {
        let failure: Failure
        switch state {
        case .failed(let value), .backgroundInterrupted(let value):
            failure = value
        case .idle, .preparing, .uploading, .completed:
            return
        }
        guard failure.isRetryable, operationTask == nil, let preparedSource,
            preparedSource.medium == failure.medium
        else { return }

        cancellationDisposition = nil
        // Keep the failed operation's id so Composer can match Retry.
        let currentID = operationID
        let initialProgress = AttachmentStageProgress(
            transferredBytes: 0,
            totalBytes: preparedSource.byteCount)
        state = .uploading(preparedSource.medium, initialProgress)
        if let preview = preparedSource.imagePreview {
            composer.imageStagingDidPrepare(
                operationID: currentID,
                preview: preview,
                progress: initialProgress)
        }
        startVideoPreviewIfNeeded(for: preparedSource, operationID: currentID)
        operationTask = Task { [weak self] in
            guard let self else { return }
            await self.runUpload(preparedSource, operationID: currentID)
        }
    }

    private func copyPath() {
        guard case .completed(var outcome) = state, !outcome.copied else { return }
        do {
            try clipboard.copy(outcome.path)
            outcome.copied = true
            state = .completed(outcome)
        } catch {
            // Keep the completed outcome available for another explicit try.
        }
    }

    private func dismiss() {
        guard !state.isBusy else { return }
        let previous = state
        let wasPill = activeOperationIsPill
        let id = operationID
        switch previous {
        case .failed, .backgroundInterrupted:
            cancelVideoPreview(for: id)
        case .idle, .preparing, .uploading, .completed:
            break
        }
        discardRetainedPreparedSource()
        activeOperationIsPill = false
        state = .idle
        switch previous {
        case .failed, .backgroundInterrupted:
            if wasPill {
                composer.imageStagingDidDismiss(operationID: id)
            }
            publish(.dismissed(id: id))
        case .idle, .preparing, .uploading, .completed:
            break
        }
    }

    private func runSelection(_ source: Source, operationID: UInt64) async {
        var unclaimedSource: PreparedSource?
        do {
            let prepared = try await prepare(source)
            unclaimedSource = prepared
            try Task.checkCancellation()
            guard operationID == self.operationID else {
                try? prepared.remove()
                return
            }
            preparedSource = prepared
            unclaimedSource = nil
            let initialProgress = AttachmentStageProgress(
                transferredBytes: 0,
                totalBytes: prepared.byteCount)
            state = .uploading(prepared.medium, initialProgress)
            if let preview = prepared.imagePreview {
                composer.imageStagingDidPrepare(
                    operationID: operationID,
                    preview: preview,
                    progress: initialProgress)
            }
            startVideoPreviewIfNeeded(for: prepared, operationID: operationID)
            await runUploadBody(prepared, operationID: operationID)
        } catch {
            try? unclaimedSource?.remove()
            finish(error: error, medium: source.medium, operationID: operationID)
        }
    }

    private func runPrefetching(
        _ task: Task<PreparedPayload, any Error>,
        medium: Medium,
        operationID: UInt64
    ) async {
        var unclaimedSource: PreparedSource?
        do {
            let payload = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            let prepared = payload.source
            unclaimedSource = prepared
            try Task.checkCancellation()
            guard operationID == self.operationID else {
                try? prepared.remove()
                return
            }
            preparedSource = prepared
            unclaimedSource = nil
            let initialProgress = AttachmentStageProgress(
                transferredBytes: 0,
                totalBytes: prepared.byteCount)
            state = .uploading(prepared.medium, initialProgress)
            if let preview = prepared.imagePreview {
                composer.imageStagingDidPrepare(
                    operationID: operationID,
                    preview: preview,
                    progress: initialProgress)
            }
            startVideoPreviewIfNeeded(for: prepared, operationID: operationID)
            await runUploadBody(prepared, operationID: operationID)
        } catch {
            try? unclaimedSource?.remove()
            finish(error: error, medium: medium, operationID: operationID)
        }
    }

    private func startVideoPreviewIfNeeded(for source: PreparedSource, operationID: UInt64) {
        guard activeOperationIsPill,
            case .file(let file, let preview) = source,
            file.isVideo,
            preview?.thumbnail == nil
        else { return }
        let fileURL = file.fileURL
        videoPreviewTasks[operationID]?.task.cancel()
        let task = Task { [weak self] in
            let generated = await ComposerImageAttachment.makeVideoPreview(from: file)
            guard !Task.isCancelled, let self else { return }
            self.videoPreviewTasks.removeValue(forKey: operationID)
            if self.operationID == operationID,
                case .file(let currentFile, _) = self.preparedSource,
                currentFile.fileURL == fileURL
            {
                self.preparedSource = .file(currentFile, generated)
            }
            self.composer.imageStagingDidUpdatePreview(
                operationID: operationID,
                fileURL: fileURL,
                preview: generated)
        }
        videoPreviewTasks[operationID] = VideoPreviewTask(fileURL: fileURL, task: task)
    }

    private func prepare(_ source: Source) async throws -> PreparedSource {
        try await Self.prepareSource(
            source,
            imageAdapter: imageAdapter,
            fileAdapter: fileAdapter,
            generatesVideoPreview: activeOperationIsPill)
    }

    private nonisolated static func prepareSource(
        _ source: Source,
        imageAdapter: ImageAdapter,
        fileAdapter: FileAdapter,
        generatesVideoPreview: Bool
    ) async throws -> PreparedSource {
        switch source {
        case .photo(let selection):
            return try await imageAdapter.prepare(selection)
        case .file(let sourceURL):
            return try await fileAdapter.prepare(sourceURL, generatesVideoPreview: generatesVideoPreview)
        case .fileSelection(let selection):
            try Task.checkCancellation()
            let materialized = try await selection.materialize()
            var cleansUpMaterialized = true
            defer {
                if cleansUpMaterialized {
                    materialized.cleanup()
                }
            }
            if Task.isCancelled {
                if selection.cleanupURL != nil {
                    cleansUpMaterialized = false
                }
                throw CancellationError()
            }
            return try await fileAdapter.prepare(materialized.url, generatesVideoPreview: generatesVideoPreview)
        }
    }

    private func runUpload(_ source: PreparedSource, operationID: UInt64) async {
        await runUploadBody(source, operationID: operationID)
    }

    private func runUploadBody(_ source: PreparedSource, operationID: UInt64) async {
        do {
            let throttle = OSAllocatedUnfairLock(initialState: ProgressThrottleState())
            let reporter = AttachmentStageProgressReporter { [weak self] progress in
                let shouldDeliver = throttle.withLock { state -> Bool in
                    let isTerminal = progress.totalBytes > 0 && progress.transferredBytes >= progress.totalBytes
                    if isTerminal {
                        state.lastFraction = progress.fractionCompleted
                        state.lastReport = ContinuousClock.now
                        return true
                    }
                    let now = ContinuousClock.now
                    let fraction = progress.fractionCompleted
                    if state.lastReport == nil
                        || fraction - state.lastFraction >= 0.02
                        || (state.lastReport.map { now - $0 >= .milliseconds(50) } ?? true)
                    {
                        state.lastFraction = fraction
                        state.lastReport = now
                        return true
                    }
                    return false
                }
                guard shouldDeliver else { return }
                await self?.receive(progress: progress, operationID: operationID)
            }
            let staged: StagedSource
            switch source {
            case .image(let image, _):
                staged = try await imageAdapter.upload(image, reporter: reporter)
            case .file(let file, _):
                staged = try await fileAdapter.upload(file, reporter: reporter)
            }
            try Task.checkCancellation()
            finishSuccess(staged, operationID: operationID)
        } catch {
            finish(error: error, medium: source.medium, operationID: operationID)
        }
    }

    private func receive(progress: AttachmentStageProgress, operationID: UInt64) {
        guard operationID == self.operationID, operationTask != nil,
            case .uploading(let medium, let previous) = state
        else { return }
        if previous == progress { return }
        state = .uploading(medium, progress)
        if activeOperationIsPill {
            composer.imageStagingDidProgress(operationID: operationID, progress: progress)
        }
    }

    private func finishSuccess(_ staged: StagedSource, operationID: UInt64) {
        guard operationID == self.operationID else { return }
        if cancellationDisposition != nil {
            finish(error: CancellationError(), medium: staged.medium, operationID: operationID)
            return
        }
        operationTask = nil
        cancellationDisposition = nil
        let isPill = activeOperationIsPill && composer.retainsImageAttachments
        let retainedPreview: ComposerImageAttachment.Preview?
        if isPill {
            retainedPreview = preparedSource?.imagePreview
            preparedSource = nil
        } else {
            retainedPreview = nil
            discardRetainedPreparedSource()
        }

        state = .completed(
            Outcome(medium: staged.medium, path: staged.path, copied: false))
        if isPill {
            composer.imageStagingDidComplete(
                operationID: operationID,
                path: staged.path,
                preview: retainedPreview)
        } else if insertsPathIntoComposer {
            composer.insertPathIntoDraft(staged.path)
        }
        dismissCompleted(operationID, after: Self.completedLinger)
        publish(.completed(id: operationID, path: staged.path))
    }

    package static let completedLinger: Duration = .seconds(2)

    private func dismissCompleted(_ id: UInt64, after delay: Duration) {
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, id == self.operationID, case .completed = self.state
            else { return }
            self.dismiss()
        }
    }

    private func finish(error: any Error, medium: Medium, operationID: UInt64) {
        guard operationID == self.operationID else { return }
        operationTask = nil

        if Self.isCancellation(error) || cancellationDisposition != nil {
            switch cancellationDisposition {
            case .background:
                let failure = Failure(
                    medium: medium,
                    message: medium.uploadPaused,
                    isRetryable: preparedSource != nil)
                if !failure.isRetryable {
                    cancelVideoPreview(for: operationID)
                }
                let preview = preparedSource?.imagePreview
                state = .backgroundInterrupted(failure)
                if activeOperationIsPill {
                    composer.imageStagingDidFail(
                        operationID: operationID,
                        failure: failure,
                        preview: preview)
                }
                publish(.failed(id: operationID, retryable: failure.isRetryable))
            case .user, .none:
                cancelVideoPreview(for: operationID)
                discardRetainedPreparedSource()
                let wasPill = activeOperationIsPill
                activeOperationIsPill = false
                state = .idle
                if wasPill {
                    composer.imageStagingDidCancel(operationID: operationID)
                }
                publish(.cancelled(id: operationID))
            }
            cancellationDisposition = nil
            return
        }

        let failure = Self.failure(for: error, medium: medium, saysTransportFailures: saysTransportFailures)
        let preview: ComposerImageAttachment.Preview?
        if failure.isRetryable {
            preview = preparedSource?.imagePreview
        } else {
            preview = nil
            cancelVideoPreview(for: operationID)
            discardRetainedPreparedSource()
        }
        state = .failed(failure)
        if activeOperationIsPill {
            composer.imageStagingDidFail(
                operationID: operationID,
                failure: failure,
                preview: preview)
        }
        publish(.failed(id: operationID, retryable: failure.isRetryable))
    }

    private func publish(_ event: OperationEvent, advancesQueue: Bool = true) {
        onOperationEvent?(event)
        if advancesQueue {
            composer.stagingDidSettle()
        }
    }

    private func discardRetainedPreparedSource() {
        try? preparedSource?.remove()
        preparedSource = nil
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? AttachmentStagingError) == .cancelled
    }

    private static func failure(for error: any Error, medium: Medium, saysTransportFailures: Bool) -> Failure {
        if let transportError = error as? TransportError,
            case .hostFeatureUnavailable = transportError
        {
            return Failure(
                medium: medium,
                message: transportError.presentation.message,
                isRetryable: false)
        }
        return switch error {
        case TransportError.sshUnreachable:
            Failure(
                medium: medium,
                message: String(localized: "The Host is not connected. Reconnect, then retry the upload."),
                isRetryable: true)
        case AttachmentStagingError.exceedsCoreFileLimit:
            Failure(
                medium: medium,
                message: medium.overCoreFileLimit,
                isRetryable: false)
        case TransportError.coreMutationOutcomeUnknown:
            Failure(
                medium: medium,
                message: medium.unconfirmed,
                isRetryable: true)
        case let refusal as HerdrAPIError where refusal.code == "finished" || refusal.code == "not_found":
            Failure(
                medium: medium,
                message: medium.terminalEnded,
                isRetryable: false)
        case let refusal as HerdrAPIError:
            Failure(
                medium: medium,
                message: medium.refused(refusal.message),
                isRetryable: false)
        case let transportError as TransportError where saysTransportFailures && !isSSHUnreachable(transportError):
            Failure(
                medium: medium,
                message: transportError.presentation.message,
                isRetryable: transportError.isRetryable)
        case AttachmentStagingError.sftpUnavailable:
            Failure(
                medium: medium,
                message: String(localized: "SFTP is unavailable on this Host. Enable its SSH SFTP subsystem."),
                isRetryable: false)
        case let staging as AttachmentStagingError:
            Failure(
                medium: medium,
                message: medium.uploadFailed,
                isRetryable: staging.isRetryable)
        case ImagePreparationError.clipboardHasNoImage:
            Failure(
                medium: medium,
                message: String(localized: "The clipboard has no image. Copy one, then tap Paste Image."),
                isRetryable: false)
        case ImagePreparationError.clipboardUnreadable:
            Failure(
                medium: medium,
                message:
                    String(localized: "Heeler couldn't read the clipboard. Tap Allow Paste when asked, or check Paste from Other Apps in Settings."),
                isRetryable: false)
        case ImagePreparationError.selectionUnavailable:
            Failure(
                medium: medium,
                message: String(localized: "The selected photo is no longer available."),
                isRetryable: false)
        case ImagePreparationError.sourceTooLarge:
            Failure(
                medium: medium,
                message: String(localized: "The selected image is too large to decode safely."),
                isRetryable: false)
        case ImagePreparationError.invalidImage:
            Failure(
                medium: medium,
                message: String(localized: "The selected item is not a readable image."),
                isRetryable: false)
        case ImagePreparationError.unableToProduceBoundedOutput:
            Failure(
                medium: medium,
                message: String(localized: "The image could not be reduced below the 16 MiB upload limit."),
                isRetryable: false)
        case ImagePreparationError.localStorageFailed:
            Failure(
                medium: medium,
                message: String(localized: "Heeler couldn't prepare the image in protected local storage."),
                isRetryable: false)
        case FilePreparationError.selectionUnavailable:
            Failure(
                medium: medium,
                message: String(localized: "The selected file is no longer available."),
                isRetryable: false)
        case FilePreparationError.clipboardUnreadable:
            Failure(
                medium: medium,
                message:
                    String(localized: "Heeler couldn't read the clipboard. Tap Allow Paste when asked, or check Paste from Other Apps in Settings."),
                isRetryable: false)
        case FilePreparationError.sourceTooLarge:
            Failure(
                medium: medium,
                message: String(localized: "The selected file exceeds the 64 MiB upload limit."),
                isRetryable: false)
        case FilePreparationError.localStorageFailed:
            Failure(
                medium: medium,
                message: String(localized: "Heeler couldn't prepare the file in protected local storage."),
                isRetryable: false)
        default:
            Failure(
                medium: medium,
                message: medium.preparationFailed,
                isRetryable: false)
        }
    }

    private static func isSSHUnreachable(_ error: TransportError) -> Bool {
        if case .sshUnreachable = error { return true }
        return false
    }

    private static func presentation(for state: State) -> Presentation? {
        switch state {
        case .idle:
            return nil
        case .preparing(let medium):
            return Presentation(
                icon: medium.preparationIcon,
                title: medium.preparing,
                accessibilityLabel: medium.preparingAccessibilityLabel,
                commands: [.cancel])
        case .uploading(let medium, let progress):
            let percentage = Int(progress.fractionCompleted * 100)
            return Presentation(
                icon: "arrow.up.circle",
                title: medium.uploading(
                    (Double(percentage) / 100).formatted(.percent.precision(.fractionLength(0)))),
                accessibilityLabel: medium.uploadingAccessibilityLabel(percentage),
                commands: [.cancel])
        case .failed(let failure), .backgroundInterrupted(let failure):
            return Presentation(
                icon: "exclamationmark.triangle",
                title: failure.message,
                accessibilityLabel: failure.message,
                commands: failure.isRetryable ? [.retry, .dismiss] : [.dismiss])
        case .completed(let outcome):
            let title = outcome.medium.inserted(copied: outcome.copied)
            return Presentation(
                icon: "checkmark.circle",
                title: title,
                accessibilityLabel: title,
                commands: outcome.copied ? [.dismiss] : [.copyPath, .dismiss])
        }
    }
}
