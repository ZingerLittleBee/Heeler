import Foundation
import OSLog
import HeelerCore

/// Chat's on-device cache: one JSON document per conversation under
/// `Caches/HeelerChatCache/v1/<host-id>/`, written with complete file
/// protection and excluded from backup.
///
/// The cache is bounded by size (least recently used first) and age, and is
/// cleared per Host when the Host is removed. A document that cannot be read
/// because the device is locked is kept; one that cannot be decoded is
/// deleted. Errors are logged by domain and code only, never with paths,
/// ids or content.
package actor FileChatTranscriptCache: ChatTranscriptCache {
    package static let defaultRoot = URL.cachesDirectory.appending(path: "HeelerChatCache", directoryHint: .isDirectory)

    private static let log = Logger(subsystem: "dev.bybee.heeler", category: "ChatCache")
    private static let versionDirectory = "v1"

    private let root: URL
    private let policy: ChatCachePolicy
    private let now: @Sendable () -> Date
    /// Where the Host's trusted key is read, which names the machine a saved
    /// Agent directory belongs to.
    private let knownHosts: any KnownHostsStore
    private var allowedHosts: Set<UUID>?
    private var removedHosts: Set<UUID> = []
    private var knownTotalBytes: Int64?
    private var bytesWrittenSinceInit: Int64 = 0
    private var deferredPruneTask: Task<Void, Never>?

    package init(
        root: URL = FileChatTranscriptCache.defaultRoot,
        policy: ChatCachePolicy = ChatCachePolicy(),
        now: @escaping @Sendable () -> Date = { Date() },
        knownHosts: any KnownHostsStore = UserDefaultsKnownHostsStore.shared
    ) {
        self.root = root
        self.policy = policy
        self.now = now
        self.knownHosts = knownHosts
    }

    deinit {
        deferredPruneTask?.cancel()
    }

    private var fileManager: FileManager { .default }
    nonisolated private var versionRoot: URL { root.appending(path: Self.versionDirectory, directoryHint: .isDirectory) }

    nonisolated private func hostDirectory(_ hostID: UUID) -> URL {
        versionRoot.appending(path: hostID.uuidString.lowercased(), directoryHint: .isDirectory)
    }

    nonisolated private func fileURL(_ key: ChatCacheKey) -> URL {
        hostDirectory(key.hostID).appending(path: "\(key.storageName).json", directoryHint: .notDirectory)
    }

    nonisolated private func agentDirectoryURL(_ hostID: UUID) -> URL {
        hostDirectory(hostID).appending(path: "agents.json", directoryHint: .notDirectory)
    }

    package nonisolated func load(_ key: ChatCacheKey) async -> ChatCacheLoadResult {
        let url = fileURL(key)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .miss
        } catch {
            Self.logFailure("read", error)
            return .unavailable
        }
        guard let document = try? Self.makeDecoder().decode(ChatCacheDocument.self, from: data),
            document.formatVersion == ChatCacheDocument.currentFormatVersion,
            document.key == key
        else {
            removeCorruptFile(url)
            return .miss
        }
        try? FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: url.path)
        return .hit(document)
    }

    package func save(_ document: ChatCacheDocument) {
        guard isAllowed(document.key.hostID) else { return }
        let url = fileURL(document.key)
        guard let data = encodeWithinBudget(document) else {
            removeFile(url)
            return
        }
        write(data, to: url, hostID: document.key.hostID)
    }

    package nonisolated func loadAgentDirectory(for host: HeelerCore.Host) async -> ChatAgentDirectory.Contents {
        async let hostKeys = ChatAgentDirectory.trustedHostKeys(for: host.id, in: knownHosts)
        guard let directory = readAgentDirectory(host.id) else {
            _ = await hostKeys
            return .init()
        }
        return directory.contents(for: host, hostKeys: await hostKeys)
    }

    package nonisolated func loadAgentDirectorySync(for host: HeelerCore.Host) -> ChatAgentDirectory.Contents? {
        guard let hostKeys = ChatAgentDirectory.trustedHostKeysSync(for: host.id, in: knownHosts) else {
            return nil
        }
        guard let directory = readAgentDirectory(host.id) else {
            return .init()
        }
        return directory.contents(for: host, hostKeys: hostKeys)
    }

    package func saveAgentDirectory(_ contents: ChatAgentDirectory.Contents, for host: HeelerCore.Host) async {
        let hostKeys = await ChatAgentDirectory.trustedHostKeys(for: host.id, in: knownHosts)
        guard isAllowed(host.id) else { return }
        let url = agentDirectoryURL(host.id)
        let directory = ChatAgentDirectory(contents, for: host, hostKeys: hostKeys)
        guard !directory.agents.isEmpty || directory.workspaces?.isEmpty == false || directory.sidebarSnapshot != nil,
            let data = try? Self.encoder.encode(directory), data.count <= policy.maxDocumentBytes
        else {
            removeFile(url)
            return
        }
        write(data, to: url, hostID: host.id)
    }

    package nonisolated func agentDirectoryBelongs(to host: HeelerCore.Host) async -> Bool {
        async let hostKeys = ChatAgentDirectory.trustedHostKeys(for: host.id, in: knownHosts)
        guard let directory = readAgentDirectory(host.id) else {
            _ = await hostKeys
            return true
        }
        return directory.belongs(to: host, hostKeys: await hostKeys)
    }

    nonisolated private func readAgentDirectory(_ hostID: UUID) -> ChatAgentDirectory? {
        let url = agentDirectoryURL(hostID)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            Self.logFailure("read", error)
            return nil
        }
        guard let directory = try? Self.makeDecoder().decode(ChatAgentDirectory.self, from: data) else {
            removeCorruptFile(url)
            return nil
        }
        return directory
    }

    private func write(_ data: Data, to url: URL, hostID: UUID) {
        let previousSize = fileSize(url)
        do {
            try ensureDirectory(hostDirectory(hostID))
            try data.write(to: url, options: Self.writeOptions)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableURL = url
            try mutableURL.setResourceValues(values)
        } catch {
            Self.logFailure("write", error)
            removeFile(url)
            return
        }
        if let known = knownTotalBytes {
            let total = max(0, known - previousSize + Int64(data.count))
            knownTotalBytes = total
            if total > policy.totalBudget { prune() }
        } else {
            bytesWrittenSinceInit += max(0, Int64(data.count) - previousSize)
            if bytesWrittenSinceInit > policy.totalBudget {
                prune()
            } else {
                scheduleDeferredPrune()
            }
        }
    }

    package func remove(_ key: ChatCacheKey) {
        removeFile(fileURL(key))
    }

    package func retainHosts(_ hostIDs: Set<UUID>) {
        removedHosts.subtract(hostIDs)
        allowedHosts = hostIDs
        let keep = Set(hostIDs.map { $0.uuidString.lowercased() })
        var removedFolders = 0
        for url in topLevelContents(of: versionRoot) where !keep.contains(url.lastPathComponent) {
            removeFile(url)
            removedFolders += 1
        }
        if removedFolders > 0 {
            Self.log.info(
                "Chat cache sweep removed \(removedFolders, privacy: .public) host folders (retained=\(hostIDs.count, privacy: .public), reason=retainHosts)"
            )
        }
        knownTotalBytes = nil
        bytesWrittenSinceInit = 0
        scheduleDeferredPrune()
    }

    package func moveHost(from source: UUID, to destination: UUID) async {
        guard source != destination, isAllowed(destination) else { return }
        let agentsFile = agentDirectoryURL(source).lastPathComponent
        for url in contents(of: hostDirectory(source)) where url.lastPathComponent != agentsFile {
            guard let data = try? Data(contentsOf: url),
                var document = try? Self.makeDecoder().decode(ChatCacheDocument.self, from: data),
                document.formatVersion == ChatCacheDocument.currentFormatVersion
            else { continue }
            document.key = ChatCacheKey(
                hostID: destination, herdrSession: document.key.herdrSession, program: document.key.program,
                conversationID: document.key.conversationID)
            guard !fileManager.fileExists(atPath: fileURL(document.key).path) else { continue }
            save(document)
        }
    }

    package func removeHost(_ hostID: UUID) {
        removedHosts.insert(hostID)
        allowedHosts?.remove(hostID)
        let directory = hostDirectory(hostID)
        guard fileManager.fileExists(atPath: directory.path) else { return }
        removeFile(directory)
        Self.log.info("Chat cache sweep removed 1 host folder (reason=hostRemoved)")
    }

    package func removeAll() {
        deferredPruneTask?.cancel()
        deferredPruneTask = nil
        removeFile(root)
        knownTotalBytes = 0
        bytesWrittenSinceInit = 0
    }

    package func diskUsage() -> Int64 {
        if let knownTotalBytes { return knownTotalBytes }
        prune()
        return knownTotalBytes ?? 0
    }

    /// Deletes leftovers outside the current version, documents past the age
    /// limit, then the least recently used until usage is under the low-water
    /// mark, and finally empty Host directories.
    package func prune() {
        deferredPruneTask?.cancel()
        deferredPruneTask = nil
        var removedFolders = 0
        var removedFiles = 0
        for url in contents(of: root) where url.lastPathComponent != Self.versionDirectory {
            removeFile(url)
            removedFiles += 1
        }
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]
        var documents: [(url: URL, size: Int64, modified: Date)] = []
        let expiry = now().addingTimeInterval(-policy.maxAge)
        for hostDirectory in contents(of: versionRoot) {
            guard UUID(uuidString: hostDirectory.lastPathComponent) != nil else {
                removeFile(hostDirectory)
                removedFolders += 1
                continue
            }
            guard let isDirectory = try? hostDirectory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory else {
                continue
            }
            guard isDirectory else {
                removeFile(hostDirectory)
                removedFiles += 1
                continue
            }
            for url in contents(of: hostDirectory) {
                guard url.pathExtension == "json" else {
                    removeFile(url)
                    removedFiles += 1
                    continue
                }
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                    // Keep files whose metadata could not be read rather than
                    // treating them as expired.
                    continue
                }
                guard values.isDirectory != true else {
                    removeFile(url)
                    removedFolders += 1
                    continue
                }
                guard let modified = values.contentModificationDate else {
                    continue
                }
                guard modified >= expiry else {
                    removeFile(url)
                    removedFiles += 1
                    continue
                }
                documents.append((url, Int64(values.fileSize ?? 0), modified))
            }
        }
        var total = documents.reduce(Int64(0)) { $0 + $1.size }
        if total > policy.totalBudget {
            for document in documents.sorted(by: { $0.modified < $1.modified }) {
                guard total > policy.lowWater else { break }
                removeFile(document.url)
                removedFiles += 1
                total -= document.size
            }
        }
        for hostDirectory in contents(of: versionRoot) where contents(of: hostDirectory).isEmpty {
            removeFile(hostDirectory)
            removedFolders += 1
        }
        if removedFolders > 0 || removedFiles > 0 {
            Self.log.info(
                "Chat cache sweep removed \(removedFolders, privacy: .public) host folders and \(removedFiles, privacy: .public) files (reason=prune)"
            )
        }
        knownTotalBytes = total
        bytesWrittenSinceInit = 0
    }

    private func scheduleDeferredPrune() {
        deferredPruneTask?.cancel()
        deferredPruneTask = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            await self.runDeferredPrune()
        }
    }

    private func runDeferredPrune() {
        deferredPruneTask = nil
        prune()
    }

    private func invalidateKnownTotalBytes() {
        knownTotalBytes = nil
    }

    // MARK: Helpers

    private func isAllowed(_ hostID: UUID) -> Bool {
        guard !removedHosts.contains(hostID) else { return false }
        return allowedHosts?.contains(hostID) ?? true
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    nonisolated private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    /// The document's bytes, keeping only its newest entries when the whole
    /// document is over the size limit. Nil when even that does not fit.
    private func encodeWithinBudget(_ document: ChatCacheDocument) -> Data? {
        guard let data = try? Self.encoder.encode(document) else { return nil }
        guard data.count > policy.maxDocumentBytes, !document.entries.isEmpty else {
            return data.count <= policy.maxDocumentBytes ? data : nil
        }
        // Entries are roughly even in size; keep the share that should fit,
        // with room for the document's other fields.
        let share = Double(policy.maxDocumentBytes) / Double(data.count) * 0.9
        let keep = max(0, Int(Double(document.entries.count) * share))
        var trimmed = document
        trimmed.entries = Array(document.entries.suffix(keep))
        trimmed.reachedStart = false
        trimmed.coverageStart = trimmed.entries.first?.sourceOffset ?? document.coverageStart
        guard let trimmedData = try? Self.encoder.encode(trimmed),
            trimmedData.count <= policy.maxDocumentBytes
        else { return nil }
        return trimmedData
    }

    private static var writeOptions: Data.WritingOptions {
        #if os(iOS)
        [.atomic, .completeFileProtection]
        #else
        [.atomic]
        #endif
    }

    private static var directoryAttributes: [FileAttributeKey: Any]? {
        #if os(iOS)
        [.protectionKey: FileProtectionType.complete]
        #else
        nil
        #endif
    }

    private func ensureDirectory(_ directory: URL) throws {
        try fileManager.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: Self.directoryAttributes)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDirectory = directory
        try mutableDirectory.setResourceValues(values)
    }

    private func topLevelContents(of directory: URL) -> [URL] {
        (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    }

    private func contents(of directory: URL) -> [URL] {
        (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]))
            ?? []
    }

    private func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    nonisolated private func removeCorruptFile(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        } catch {
            Self.logFailure("remove", error)
        }
        Task(priority: .utility) { [self] in
            await self.invalidateKnownTotalBytes()
        }
    }

    private func removeFile(_ url: URL) {
        do {
            try fileManager.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        } catch {
            Self.logFailure("remove", error)
        }
        knownTotalBytes = nil
    }

    private static func logFailure(_ operation: String, _ error: any Error) {
        let error = error as NSError
        log.error(
            "Chat cache \(operation, privacy: .public) failed: \(error.domain, privacy: .public) \(error.code, privacy: .public)"
        )
    }
}
