import Foundation
import HeelerCore

/// The Host file operations Chat reads transcripts through, and the query
/// it reads OpenCode's session store with (ADR 0025).
///
/// Like `SessionFileReader`, each closure is bound late: it reaches whichever
/// transport the Host has installed when it runs, so a reconnect never leaves
/// an open Chat holding a dead transport. Errors are the transport's Chat
/// errors (`.hostFileTimedOut`, `.hostFileUnreadable`,
/// `.hostStoreUnreadable`), never a redial.
package struct ChatHostFiles: Sendable {
    package var queryDevin: (@Sendable (DevinSessionQuery) async throws -> DevinSessionPage)?
    package var amp: AmpChatConnection?
    package var claudeTaskRoots: ClaudeTaskRoots?
    package var scanConversations: (@Sendable (HostConversationScan.Request) async throws -> HostConversationScan.Listing)?
    package var readHeadAndTail: (
        @Sendable (_ path: String, _ headBytes: Int, _ tailBytes: Int, _ expectedSize: UInt64?) async throws -> RemoteFileHeadAndTailResult
    )?
    package var skimTranscript: (@Sendable (HostTranscriptSkim.Request) async throws -> HostTranscriptSkim.Page)?
    package var scanSwarm: (@Sendable (HostSwarmScan.Request) async throws -> HostSwarmScan.Page)?
    package var scanCommands: (@Sendable (HostCommandScan.Request) async throws -> HostCommandScan.Answer)?
    /// Stats a path, following symlinks; nil when it does not exist.
    package let status: @Sendable (_ path: String) async throws -> RemoteFileStatus?
    /// Lists a directory's matching entries; nil when it does not exist.
    package let list: @Sendable (_ request: RemoteFileListingRequest) async throws -> RemoteFileListing?
    package let read: @Sendable (_ range: RemoteFileRange) async throws -> RemoteFileSlice
    package let home: @Sendable () async throws -> String
    /// Reads one OpenCode session from OpenCode's database on the Host
    /// (`Transport.queryOpenCode`); nil where nothing can, as in the demo.
    package var queryOpenCode: (@Sendable (_ query: OpenCodeQuery) async throws -> OpenCodeQueryResponse)?
    package var queryGrokStore: (@Sendable (_ query: GrokStoreQuery) async throws -> GrokStoreQueryResponse)?
    /// The directories of a harness's added Accounts, from the Host's
    /// Account file: each is a config root the harness may file sessions
    /// under besides its default. Empty where the file names none.
    package let accountDirectories: @Sendable (_ kind: SupportedAgentKind) async throws -> [String]
    /// The user asked again after the Host's SSH server refused SFTP: Retry
    /// in Chat, Check Again in Files. The next read then asks the Host,
    /// which every read since the refusal has not (`HostSFTPRefusal`).
    package let retrySFTP: @MainActor @Sendable () -> Void

    package init(
        status: @escaping @Sendable (_ path: String) async throws -> RemoteFileStatus?,
        list: @escaping @Sendable (_ request: RemoteFileListingRequest) async throws -> RemoteFileListing?,
        read: @escaping @Sendable (_ range: RemoteFileRange) async throws -> RemoteFileSlice,
        home: @escaping @Sendable () async throws -> String,
        queryDevin: (@Sendable (DevinSessionQuery) async throws -> DevinSessionPage)? = nil,
        queryOpenCode: (@Sendable (_ query: OpenCodeQuery) async throws -> OpenCodeQueryResponse)? = nil,
        queryGrokStore: (@Sendable (_ query: GrokStoreQuery) async throws -> GrokStoreQueryResponse)? = nil,
        accountDirectories: @escaping @Sendable (_ kind: SupportedAgentKind) async throws -> [String] = { _ in [] },
        retrySFTP: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.status = status
        self.list = list
        self.read = read
        self.home = home
        self.queryDevin = queryDevin
        self.queryOpenCode = queryOpenCode
        self.queryGrokStore = queryGrokStore
        self.accountDirectories = accountDirectories
        self.retrySFTP = retrySFTP
    }

    /// Runs `search` on each root in turn until one returns a value. A root
    /// the Host will not let Heeler read is skipped so a later Account can
    /// still answer; its refusal is rethrown when no root does.
    /// Cancellation and connection failures end the search at once.
    package static func firstAnswer<Value>(
        across roots: [String], _ search: (String) async throws -> Value?
    ) async throws -> Value? {
        var refusal: (any Error)?
        for root in roots {
            do {
                if let value = try await search(root) { return value }
            } catch TransportError.hostFileUnreadable(let status) {
                refusal = refusal ?? TransportError.hostFileUnreadable(status: status)
            }
        }
        if let refusal { throw refusal }
        return nil
    }

    /// `defaultRoot`, then each added Account's directory for `kind`, each
    /// once. An Account file the Host will not give up adds nothing: the
    /// default root is still searched.
    package func configRoots(for kind: SupportedAgentKind, defaultRoot: String) async throws -> [String] {
        var roots = [defaultRoot]
        let added: [String]
        do {
            added = try await accountDirectories(kind)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            added = []
        }
        for directory in added where directory.hasPrefix("/") {
            var root = directory
            while root.count > 1, root.hasSuffix("/") { root.removeLast() }
            if !roots.contains(root) { roots.append(root) }
        }
        return roots
    }

    /// Reads `[start, end)` in pieces of at most `chunk` bytes. Nil when the
    /// file is gone; shorter than asked when the file ends first.
    package func read(
        path: String, from start: UInt64, to end: UInt64, chunk: Int, bytesInFlight: Int? = nil
    ) async throws -> Data? {
        var data = Data()
        var offset = start
        while offset < end {
            let slice = try await read(
                RemoteFileRange(
                    path: path, offset: offset,
                    maxBytes: Int(min(UInt64(chunk), end - offset)),
                    bytesInFlight: bytesInFlight))
            guard let reportedLength = slice.length else { return nil }
            guard !slice.data.isEmpty else { break }
            data.append(slice.data)
            offset += UInt64(slice.data.count)
            if offset >= reportedLength { break }
        }
        return data
    }

    /// The file's first line, read in growing pieces up to `limit` bytes.
    /// Nil when the file is gone; `.tooLong` when no newline came within
    /// the limit; `.unterminated` for a file that ends without one.
    package func firstLine(of path: String, initialBytes: Int, limit: Int) async throws -> FirstLine? {
        var length = initialBytes
        var accumulated = Data()
        while true {
            let start = UInt64(accumulated.count)
            guard
                let piece = try await read(
                    path: path, from: start, to: UInt64(length), chunk: 1 << 20)
            else { return nil }
            if let newline = piece.firstIndex(of: 0x0A) {
                accumulated.append(piece[piece.startIndex..<newline])
                return .line(accumulated)
            }
            accumulated.append(piece)
            if accumulated.count < length { return .unterminated }
            if length >= limit { return .tooLong }
            length = min(limit, length * 8)
        }
    }

    package func listUUIDNamed(_ request: RemoteFileListingRequest) async throws -> [RemoteFileEntry]? {
        let whole = RemoteFileListingRequest(
            directory: request.directory, kinds: request.kinds, namePrefix: request.namePrefix,
            nameSuffixes: request.nameSuffixes, nameContains: request.nameContains,
            maximumEntries: Self.listingScanCap, maximumScanned: Self.listingScanCap,
            sortOrder: request.sortOrder)
        return try await list(whole)?.entries
    }

    package static let listingEntryCap = 1_000
    package static let listingScanCap = 20_000

    package enum FirstLine: Equatable, Sendable {
        case line(Data)
        case unterminated
        case tooLong
    }

    package var finishingEachRequest: ChatHostFiles {
        ChatHostFiles(
            status: { path in try await Self.finished { try await status(path) } },
            list: { request in try await Self.finished { try await list(request) } },
            read: { range in try await Self.finished { try await read(range) } },
            home: { try await Self.finished { try await home() } },
            retrySFTP: retrySFTP)
    }

    private static func finished<Value: Sendable>(
        _ request: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let value = try await Task { try await request() }.value
        try Task.checkCancellation()
        return value
    }
}
