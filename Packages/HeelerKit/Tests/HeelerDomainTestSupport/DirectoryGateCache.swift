import Foundation
import HeelerCore
import HeelerChatCore
import HeelerDomain

package actor DirectoryGateCache: ChatTranscriptCache {
    package init() {}
    private let backing = VolatileChatTranscriptCache()
    private var gate: CheckedContinuation<Void, Never>?
    private var released = false
    package var isWaiting: Bool { gate != nil }

    package func release() {
        released = true
        gate?.resume()
        gate = nil
    }

    package func loadAgentDirectory(for host: HeelerCore.Host) async -> ChatAgentDirectory.Contents {
        let saved = await backing.loadAgentDirectory(for: host)
        if !released { await withCheckedContinuation { gate = $0 } }
        return saved
    }

    package func saveAgentDirectory(_ contents: ChatAgentDirectory.Contents, for host: HeelerCore.Host) async {
        await backing.saveAgentDirectory(contents, for: host)
    }

    package func load(_ key: ChatCacheKey) async -> ChatCacheLoadResult { await backing.load(key) }
    package func save(_ document: ChatCacheDocument) async { await backing.save(document) }
    package func remove(_ key: ChatCacheKey) async { await backing.remove(key) }
    package func retainHosts(_ hostIDs: Set<UUID>) async { await backing.retainHosts(hostIDs) }
    package func removeHost(_ hostID: UUID) async { await backing.removeHost(hostID) }
    package func removeAll() async { await backing.removeAll() }
    package func diskUsage() async -> Int64 { await backing.diskUsage() }
    package func prune() async { await backing.prune() }
}
