import Foundation
import HeelerCore

package struct ChatArtifactDirectoryFollower: Sendable {
    package struct Limits: Sendable, Equatable {
        package var activeInterval: TimeInterval = 5
        package var idleInterval: TimeInterval = 30
        package var missingDirectoryInterval: TimeInterval = 60
        package var metadataDrainInterval: TimeInterval = 1
        package var backoff: [TimeInterval] = [2, 4, 8, 16, 30]
        package var agyMaximumEntries = 200
        package var agyMaximumScanned = 500
        package var agyMaximumSubdirs = 8
        package var agySubdirMaximumEntries = 50
        package var agyMetadataMaxBytes = 16 << 10
        package var agyMetadataReadsPerTick = 4
        package var ompMaximumEntries = 100
        package var codexMaximumEntries = 100

        package init() {}
    }

    package struct Result: Equatable, Sendable {
        package var items: [ChatArtifact]
        package var failure: HostFilesFailure?

        package init(items: [ChatArtifact] = [], failure: HostFilesFailure? = nil) {
            self.items = items
            self.failure = failure
        }
    }

    private struct StatFingerprint: Equatable, Sendable {
        var path: String
        var size: UInt64?
        var modificationTime: UInt32?
    }

    private struct AgyMetadata: Equatable, Sendable, Decodable {
        var summary: String?
        var updatedAt: String?
        var userFacing: Bool?
        var requestFeedback: Bool?

        private enum CodingKeys: String, CodingKey {
            case summary, updatedAt, userFacing, requestFeedback
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            summary = try? c.decodeIfPresent(String.self, forKey: .summary)
            updatedAt = try? c.decodeIfPresent(String.self, forKey: .updatedAt)
            userFacing = try? c.decodeIfPresent(Bool.self, forKey: .userFacing)
            requestFeedback = try? c.decodeIfPresent(Bool.self, forKey: .requestFeedback)
        }
    }

    private struct AgyURLBookmark: Equatable, Sendable, Decodable {
        var url: URL
        var title: String?
        var description: String?

        private enum CodingKeys: String, CodingKey {
            case url, title, description
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let rawURL = try c.decode(String.self, forKey: .url)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = TerminalLinkPolicy.url(for: rawURL) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .url,
                    in: c,
                    debugDescription: "Disallowed or invalid URL")
            }
            url = parsed
            title = try? c.decodeIfPresent(String.self, forKey: .title)
            description = try? c.decodeIfPresent(String.self, forKey: .description)
        }
    }

    private struct CachedAgyMetadata: Sendable {
        var fingerprint: StatFingerprint
        var isSettled: Bool
        var metadata: AgyMetadata
    }

    private struct CachedAgyURLBookmark: Sendable {
        var fingerprint: StatFingerprint
        var isSettled: Bool
        var bookmark: AgyURLBookmark?
        var wasUnreadable = false
    }

    private var trackedTargetDirectory: String?
    private var items: [ChatArtifact] = []
    private var failure: HostFilesFailure?
    private var isHalted = false
    private var failures = 0
    private var nextLook: Date?
    private var lastHintMarker: UInt64 = 0
    private var agyMetadataCache: [String: CachedAgyMetadata] = [:]
    private var agyURLCache: [String: CachedAgyURLBookmark] = [:]
    package private(set) var hasCompletedScan = false

    package init() {}

    package var currentResult: Result {
        Result(items: items, failure: failure)
    }

    package mutating func reset() {
        trackedTargetDirectory = nil
        items = []
        failure = nil
        isHalted = false
        failures = 0
        nextLook = nil
        lastHintMarker = 0
        agyMetadataCache = [:]
        agyURLCache = [:]
        hasCompletedScan = false
    }

    package mutating func poll(
        program: ChatProgram,
        transcriptPath: String,
        sessionID: String,
        codexRoot: String?,
        isActive: Bool,
        hintMarker: UInt64,
        forceRefresh: Bool,
        files: ChatHostFiles,
        limits: Limits = Limits(),
        at date: Date,
        isCancellation: (any Error) -> Bool
    ) async -> Result {
        guard let targetDir = Self.targetDirectory(
            program: program,
            transcriptPath: transcriptPath,
            sessionID: sessionID,
            codexRoot: codexRoot
        ) else {
            reset()
            return currentResult
        }

        if trackedTargetDirectory != targetDir {
            reset()
            trackedTargetDirectory = targetDir
        }

        if forceRefresh {
            isHalted = false
            failure = nil
            failures = 0
            nextLook = nil
            agyURLCache = agyURLCache.filter { !$0.value.wasUnreadable }
        }

        if isHalted {
            return currentResult
        }

        let hasHint = hintMarker != 0 && hintMarker != lastHintMarker
        if hasHint {
            lastHintMarker = hintMarker
            if failures == 0 {
                nextLook = nil
            }
        }

        if !forceRefresh, let nextLook, date < nextLook {
            return currentResult
        }

        let safeFiles = files.finishingEachRequest
        do {
            switch program {
            case .agy:
                let scan = try await scanAgyDirectory(
                    targetDir,
                    files: safeFiles,
                    limits: limits,
                    at: date)
                items = scan.items
                failure = nil
                failures = 0
                if scan.missing {
                    nextLook = date.addingTimeInterval(limits.missingDirectoryInterval)
                } else if scan.hasPendingMetadata || scan.hasPendingURLs {
                    nextLook = date.addingTimeInterval(limits.metadataDrainInterval)
                } else {
                    nextLook = date.addingTimeInterval(isActive ? limits.activeInterval : limits.idleInterval)
                }
                if !scan.hasPendingURLs {
                    hasCompletedScan = true
                }
            case .omp:
                let scan = try await scanOMPDirectory(
                    targetDir,
                    files: safeFiles,
                    limits: limits)
                items = scan.items
                failure = nil
                failures = 0
                nextLook = date.addingTimeInterval(
                    scan.missing
                        ? limits.missingDirectoryInterval
                        : (isActive ? limits.activeInterval : limits.idleInterval))
                hasCompletedScan = true
            case .codex:
                let scan = try await scanCodexImagesDirectory(
                    targetDir,
                    files: safeFiles,
                    limits: limits)
                items = scan.items
                failure = nil
                failures = 0
                nextLook = date.addingTimeInterval(
                    scan.missing
                        ? limits.missingDirectoryInterval
                        : (isActive ? limits.activeInterval : limits.idleInterval))
                hasCompletedScan = true
            default:
                items = []
                failure = nil
                nextLook = date.addingTimeInterval(limits.missingDirectoryInterval)
                hasCompletedScan = true
            }
        } catch {
            if isCancellation(error) {
                return currentResult
            }
            let mapped = HostFilesFailure(error)
            switch mapped {
            case .unavailable, .denied:
                isHalted = true
                failure = mapped
                nextLook = nil
            default:
                Self.backOff(failures: &failures, nextLook: &nextLook, delays: limits.backoff, at: date)
            }
        }
        return currentResult
    }

    package static func targetDirectory(
        program: ChatProgram,
        transcriptPath: String,
        sessionID: String,
        codexRoot: String?
    ) -> String? {
        switch program {
        case .agy:
            guard let id = AgyTranscriptLocator.sessionID(ofTranscript: transcriptPath) else { return nil }
            let root = AgyTranscriptLocator.root(ofTranscript: transcriptPath)
            guard !root.isEmpty else { return nil }
            let dir = AgyTranscriptLocator.folder(in: root, id: id)
            return RemoteFilePath.isAcceptable(dir) ? dir : nil
        case .omp:
            guard transcriptPath.hasSuffix(".jsonl") else { return nil }
            let stem = String(transcriptPath.dropLast(".jsonl".count))
            let dir = RemoteFilePath.join(stem, "local")
            return RemoteFilePath.isAcceptable(dir) ? dir : nil
        case .codex:
            let resolvedRoot = codexRoot ?? CodexTranscriptLocator.root(ofRolloutPath: transcriptPath)
            guard let root = resolvedRoot, !root.isEmpty else { return nil }
            let fileName = RemoteHostPath.lastComponent(of: transcriptPath)
            let threadID =
                ConversationReference.canonicalUUID(sessionID)
                ?? CodexRolloutFileName(fileName: fileName).flatMap { ConversationReference.canonicalUUID($0.threadID) }
            guard let threadID else { return nil }
            let dir = RemoteFilePath.join(root, "generated_images", threadID)
            return RemoteFilePath.isAcceptable(dir) ? dir : nil
        default:
            return nil
        }
    }

    private mutating func scanAgyDirectory(
        _ directory: String,
        files: ChatHostFiles,
        limits: Limits,
        at date: Date
    ) async throws -> (items: [ChatArtifact], missing: Bool, hasPendingMetadata: Bool, hasPendingURLs: Bool) {
        guard let listing = try await files.list(
            RemoteFileListingRequest(
                directory: directory,
                kinds: [.regular, .directory],
                maximumEntries: limits.agyMaximumEntries,
                maximumScanned: limits.agyMaximumScanned))
        else {
            agyMetadataCache.removeAll()
            agyURLCache.removeAll()
            return ([], true, false, false)
        }

        let prefix = directory == "/" ? "/" : directory + "/"
        var metadataEntries: [String: RemoteFileEntry] = [:]
        var regularEntries: [RemoteFileEntry] = []
        var subdirs: [RemoteFileEntry] = []
        var scratchDir: RemoteFileEntry?

        for entry in listing.entries {
            let name = entry.name
            guard !name.isEmpty, !name.hasPrefix(".") else { continue }
            let lower = name.lowercased()
            if lower.hasSuffix(".metadata.json") {
                if entry.status.kind == .regular {
                    let targetName = String(name.dropLast(".metadata.json".count))
                    if !targetName.isEmpty {
                        metadataEntries[targetName] = entry
                    }
                }
                continue
            }
            if Self.isAgyResolvedSidecar(lower) {
                continue
            }
            if entry.status.kind == .directory {
                if name == "scratch" {
                    scratchDir = entry
                } else {
                    subdirs.append(entry)
                }
            } else if entry.status.kind == .regular {
                regularEntries.append(entry)
            }
        }

        var metadataReads = 0
        var urlReads = 0
        var hasPendingMetadata = false
        var hasPendingURLs = false
        var liveMetadataPaths: Set<String> = []
        var liveURLPaths: Set<String> = []
        var webURLIndexByID: [String: Int] = [:]
        var result: [ChatArtifact] = []

        for entry in regularEntries {
            let fullPath = RemoteFilePath.join(directory, entry.name)
            guard RemoteFilePath.isAcceptable(fullPath), fullPath.hasPrefix(prefix) else { continue }

            var metadata: AgyMetadata?
            if let sidecar = metadataEntries[entry.name] {
                let sidecarPath = RemoteFilePath.join(directory, sidecar.name)
                if RemoteFilePath.isAcceptable(sidecarPath), sidecarPath.hasPrefix(prefix) {
                    liveMetadataPaths.insert(sidecarPath)
                    let fingerprint = StatFingerprint(
                        path: sidecarPath,
                        size: sidecar.status.size,
                        modificationTime: sidecar.status.modificationTime)
                    if let cached = agyMetadataCache[sidecarPath],
                        cached.isSettled,
                        cached.fingerprint == fingerprint
                    {
                        metadata = cached.metadata
                    } else if metadataReads < limits.agyMetadataReadsPerTick,
                        (sidecar.status.size ?? 0) <= UInt64(limits.agyMetadataMaxBytes)
                    {
                        metadataReads += 1
                        if let data = try await files.read(
                            path: sidecarPath,
                            from: 0,
                            to: UInt64(limits.agyMetadataMaxBytes),
                            chunk: limits.agyMetadataMaxBytes),
                            let decoded = try? JSONDecoder().decode(AgyMetadata.self, from: data)
                        {
                            metadata = decoded
                            agyMetadataCache[sidecarPath] = CachedAgyMetadata(
                                fingerprint: fingerprint,
                                isSettled: Self.isStatSettled(sidecar.status, at: date),
                                metadata: decoded)
                        } else if let cached = agyMetadataCache[sidecarPath] {
                            metadata = cached.metadata
                        }
                    } else {
                        hasPendingMetadata = true
                        if let cached = agyMetadataCache[sidecarPath] {
                            metadata = cached.metadata
                        }
                    }
                }
            }

            let isURLArtifact = entry.name.lowercased().hasSuffix(".url.json")
            if !isURLArtifact, metadata?.userFacing == false {
                continue
            }

            let modifiedAt = entry.status.modificationTime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
            let metaUpdatedAt = metadata?.updatedAt.flatMap { ClaudeTranscriptProjection.date($0) }
            let updatedAt = metaUpdatedAt ?? modifiedAt
            let metadataSubtitle = Self.nonEmptyTrimmed(metadata?.summary)

            if isURLArtifact {
                var urlBookmark: AgyURLBookmark?
                let fingerprint = StatFingerprint(
                    path: fullPath,
                    size: entry.status.size,
                    modificationTime: entry.status.modificationTime)
                if (entry.status.size ?? 0) > UInt64(limits.agyMetadataMaxBytes) {
                    urlBookmark = nil
                } else if let cached = agyURLCache[fullPath],
                    cached.isSettled,
                    cached.fingerprint == fingerprint
                {
                    liveURLPaths.insert(fullPath)
                    urlBookmark = cached.bookmark
                } else if urlReads < limits.agyMetadataReadsPerTick {
                    urlReads += 1
                    let data: Data?
                    do {
                        data = try await files.read(
                            path: fullPath,
                            from: 0,
                            to: UInt64(limits.agyMetadataMaxBytes),
                            chunk: limits.agyMetadataMaxBytes)
                    } catch TransportError.hostFileUnreadable {
                        agyURLCache[fullPath] = CachedAgyURLBookmark(
                            fingerprint: fingerprint,
                            isSettled: Self.isStatSettled(entry.status, at: date),
                            bookmark: nil,
                            wasUnreadable: true)
                        liveURLPaths.insert(fullPath)
                        data = nil
                    }
                    if let data {
                        let decoded = try? JSONDecoder().decode(AgyURLBookmark.self, from: data)
                        agyURLCache[fullPath] = CachedAgyURLBookmark(
                            fingerprint: fingerprint,
                            isSettled: Self.isStatSettled(entry.status, at: date),
                            bookmark: decoded)
                        liveURLPaths.insert(fullPath)
                        urlBookmark = decoded
                    }
                } else {
                    hasPendingURLs = true
                }

                if let urlBookmark {
                    let stem = String(entry.name.dropLast(".url.json".count))
                    let fallbackTitle = Self.nonEmptyTrimmed(stem) == nil ? entry.name : stem
                    let title = Self.nonEmptyTrimmed(urlBookmark.title) ?? fallbackTitle
                    let subtitle = Self.nonEmptyTrimmed(urlBookmark.description) ?? metadataSubtitle
                    let artifact = ChatArtifact(
                        id: ChatArtifact.webURLID(for: urlBookmark.url),
                        title: title,
                        subtitle: subtitle,
                        kind: .page,
                        target: .webURL(url: urlBookmark.url, sourcePath: fullPath),
                        source: .sessionDirectory,
                        updatedAt: updatedAt,
                        displayPath: entry.name,
                        needsFeedback: metadata?.requestFeedback ?? false)
                    if let existingIndex = webURLIndexByID[artifact.id] {
                        let existing = result[existingIndex]
                        let replaces: Bool = switch (artifact.updatedAt, existing.updatedAt) {
                        case (let incoming?, let current?) where incoming != current:
                            incoming > current
                        case (.some, .none):
                            true
                        case (.none, .some):
                            false
                        default:
                            entry.name < (existing.displayPath ?? "")
                        }
                        if replaces {
                            var winner = artifact
                            winner.needsFeedback = winner.needsFeedback || existing.needsFeedback
                            result[existingIndex] = winner
                        } else if artifact.needsFeedback {
                            result[existingIndex].needsFeedback = true
                        }
                    } else {
                        webURLIndexByID[artifact.id] = result.count
                        result.append(artifact)
                    }
                    continue
                }
            }

            result.append(
                ChatArtifact(
                    id: ChatArtifact.hostFileID(for: fullPath),
                    title: entry.name,
                    subtitle: metadataSubtitle,
                    kind: ChatArtifact.Kind.fromFileName(entry.name),
                    target: .hostFile(path: fullPath, size: entry.status.size, modifiedAt: modifiedAt),
                    source: .sessionDirectory,
                    updatedAt: updatedAt,
                    displayPath: entry.name,
                    needsFeedback: metadata?.requestFeedback ?? false))
        }

        agyMetadataCache = agyMetadataCache.filter { liveMetadataPaths.contains($0.key) }
        agyURLCache = agyURLCache.filter { liveURLPaths.contains($0.key) }

        let orderedSubdirs = subdirs
            .sorted { ($0.status.modificationTime ?? 0, $0.name) > ($1.status.modificationTime ?? 0, $1.name) }
            .prefix(limits.agyMaximumSubdirs)

        for subdir in orderedSubdirs {
            let subdirPath = RemoteFilePath.join(directory, subdir.name)
            guard RemoteFilePath.isAcceptable(subdirPath), subdirPath.hasPrefix(prefix) else { continue }
            guard let subListing = try await files.list(
                RemoteFileListingRequest(
                    directory: subdirPath,
                    kinds: [.regular],
                    maximumEntries: limits.agySubdirMaximumEntries,
                    maximumScanned: limits.agySubdirMaximumEntries * 2))
            else { continue }
            let subPrefix = subdirPath + "/"
            for entry in subListing.entries {
                let name = entry.name
                guard entry.status.kind == .regular, !name.isEmpty, !name.hasPrefix(".") else { continue }
                let lower = name.lowercased()
                if lower.hasSuffix(".metadata.json") || Self.isAgyResolvedSidecar(lower) {
                    continue
                }
                let fullPath = RemoteFilePath.join(subdirPath, name)
                guard RemoteFilePath.isAcceptable(fullPath), fullPath.hasPrefix(subPrefix) else { continue }
                let modifiedAt = entry.status.modificationTime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
                let relPath = "\(subdir.name)/\(name)"
                result.append(
                    ChatArtifact(
                        id: ChatArtifact.hostFileID(for: fullPath),
                        title: name,
                        subtitle: subdir.name,
                        kind: ChatArtifact.Kind.fromFileName(name),
                        target: .hostFile(path: fullPath, size: entry.status.size, modifiedAt: modifiedAt),
                        source: .sessionDirectory,
                        updatedAt: modifiedAt,
                        displayPath: relPath))
            }
        }

        if let scratchDir {
            let scratchPath = RemoteFilePath.join(directory, scratchDir.name)
            if RemoteFilePath.isAcceptable(scratchPath), scratchPath.hasPrefix(prefix),
               let scratchListing = try await files.list(
                   RemoteFileListingRequest(
                       directory: scratchPath,
                       kinds: [.regular],
                       maximumEntries: limits.agySubdirMaximumEntries,
                       maximumScanned: limits.agySubdirMaximumEntries * 2))
            {
                let scratchPrefix = scratchPath + "/"
                for entry in scratchListing.entries {
                    let name = entry.name
                    guard entry.status.kind == .regular, !name.isEmpty, !name.hasPrefix(".") else { continue }
                    let lower = name.lowercased()
                    if lower.hasSuffix(".metadata.json") || Self.isAgyResolvedSidecar(lower) {
                        continue
                    }
                    guard Self.isAgyScratchDeliverable(lower) else { continue }
                    let fullPath = RemoteFilePath.join(scratchPath, name)
                    guard RemoteFilePath.isAcceptable(fullPath), fullPath.hasPrefix(scratchPrefix) else { continue }
                    let modifiedAt = entry.status.modificationTime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
                    result.append(
                        ChatArtifact(
                            id: ChatArtifact.hostFileID(for: fullPath),
                            title: name,
                            subtitle: "scratch",
                            kind: ChatArtifact.Kind.fromFileName(name),
                            target: .hostFile(path: fullPath, size: entry.status.size, modifiedAt: modifiedAt),
                            source: .sessionDirectory,
                            updatedAt: modifiedAt,
                            displayPath: "scratch/\(name)"))
                }
            }
        }

        return (result, false, hasPendingMetadata, hasPendingURLs)
    }

    private func scanOMPDirectory(
        _ directory: String,
        files: ChatHostFiles,
        limits: Limits
    ) async throws -> (items: [ChatArtifact], missing: Bool) {
        guard let listing = try await files.list(
            RemoteFileListingRequest(
                directory: directory,
                kinds: [.regular],
                maximumEntries: limits.ompMaximumEntries,
                maximumScanned: limits.ompMaximumEntries * 2))
        else {
            return ([], true)
        }

        let prefix = directory == "/" ? "/" : directory + "/"
        var result: [ChatArtifact] = []
        for entry in listing.entries {
            let name = entry.name
            guard entry.status.kind == .regular, !Self.isOMPExcludedFileName(name) else { continue }
            let fullPath = RemoteFilePath.join(directory, name)
            guard RemoteFilePath.isAcceptable(fullPath), fullPath.hasPrefix(prefix) else { continue }
            let modifiedAt = entry.status.modificationTime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
            let localPath = "local://\(name)"
            result.append(
                ChatArtifact(
                    id: ChatArtifact.hostFileID(for: fullPath),
                    title: name,
                    subtitle: localPath,
                    kind: ChatArtifact.Kind.fromFileName(name),
                    target: .hostFile(path: fullPath, size: entry.status.size, modifiedAt: modifiedAt),
                    source: .sessionDirectory,
                    updatedAt: modifiedAt,
                    displayPath: localPath))
        }
        return (result, false)
    }

    private func scanCodexImagesDirectory(
        _ directory: String,
        files: ChatHostFiles,
        limits: Limits
    ) async throws -> (items: [ChatArtifact], missing: Bool) {
        guard let listing = try await files.list(
            RemoteFileListingRequest(
                directory: directory,
                kinds: [.regular],
                nameSuffixes: [".png", ".jpg", ".jpeg", ".webp"],
                maximumEntries: limits.codexMaximumEntries,
                maximumScanned: limits.codexMaximumEntries * 2))
        else {
            return ([], true)
        }

        let prefix = directory == "/" ? "/" : directory + "/"
        var result: [ChatArtifact] = []
        for entry in listing.entries {
            let name = entry.name
            guard entry.status.kind == .regular, !name.isEmpty, !name.hasPrefix(".") else { continue }
            let fullPath = RemoteFilePath.join(directory, name)
            guard RemoteFilePath.isAcceptable(fullPath), fullPath.hasPrefix(prefix) else { continue }
            let modifiedAt = entry.status.modificationTime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
            result.append(
                ChatArtifact(
                    id: ChatArtifact.hostFileID(for: fullPath),
                    title: name,
                    subtitle: nil,
                    kind: .image,
                    target: .hostFile(path: fullPath, size: entry.status.size, modifiedAt: modifiedAt),
                    source: .sessionDirectory,
                    updatedAt: modifiedAt,
                    displayPath: name))
        }
        return (result, false)
    }

    package static func isAgyResolvedSidecar(_ lowerName: String) -> Bool {
        lowerName.hasSuffix(".resolved") || lowerName.contains(".resolved.")
    }

    package static func isAgyScratchDeliverable(_ lowerName: String) -> Bool {
        lowerName.hasSuffix(".html")
            || lowerName.hasSuffix(".htm")
            || lowerName.hasSuffix(".md")
            || lowerName.hasSuffix(".markdown")
    }

    package static func isOMPExcludedFileName(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix(".") else { return true }
        let lower = name.lowercased()
        if lower.hasSuffix(".log") || lower.contains(".lock") {
            return true
        }
        if let pattern = try? Regex(#"^\d+(\.[A-Za-z0-9_-]+)?\.log$"#),
            lower.wholeMatch(of: pattern) != nil
        {
            return true
        }
        return false
    }

    private static func nonEmptyTrimmed(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func isStatSettled(_ status: RemoteFileStatus, at date: Date) -> Bool {
        guard let mtime = status.modificationTime else { return false }
        let nowSeconds = max(0, Int64(date.timeIntervalSince1970))
        return Int64(mtime) + 2 <= nowSeconds
    }

    private static func backOff(
        failures: inout Int,
        nextLook: inout Date?,
        delays: [TimeInterval],
        at date: Date
    ) {
        let delay = delays.isEmpty ? 0 : delays[min(failures, delays.count - 1)]
        failures += 1
        nextLook = date.addingTimeInterval(delay)
    }
}
