import Foundation
import Synchronization

/// One ranged read of a remote file: the bytes that range holds, plus the
/// file's size at that moment. `length` is `nil` when the file is gone, which
/// is how a follower tells "nothing appended yet" from "the file it was
/// following no longer exists".
public struct SSHSFTPFileSlice: Sendable, Equatable {
    public let data: Data
    public let length: UInt64?

    public init(data: Data, length: UInt64?) {
        self.data = data
        self.length = length
    }
}

public struct SSHSFTPFileHeadAndTail: Sendable, Equatable {
    public let status: SSHSFTPFileStatus
    public let head: Data
    public let tail: Data

    public init(status: SSHSFTPFileStatus, head: Data, tail: Data) {
        self.status = status
        self.head = head
        self.tail = tail
    }
}

/// One SFTP subsystem channel owned by an authenticated SSH connection.
///
/// The surface is intentionally limited to Heeler's atomic file-staging needs
/// and read-only access to Agent transcripts (stat, filtered listings, ranged
/// reads). Native handles and remote paths never leave `SessionDriver`
/// diagnostics.
public final class SSHSFTPClient: Sendable {
    private let id: UInt64
    private let driver: SessionDriver
    private let closed = Mutex(false)

    init(id: UInt64, driver: SessionDriver) {
        self.id = id
        self.driver = driver
    }

    public func createDirectory(
        at path: String,
        permissions: UInt32,
        timeout: Duration
    ) async throws {
        try await driver.createSFTPDirectory(
            id: id,
            path: path,
            permissions: permissions,
            timeout: timeout)
    }

    public func attributes(at path: String, timeout: Duration) async throws
        -> SSHSFTPAttributes
    {
        try await driver.sftpAttributes(id: id, path: path, timeout: timeout)
    }

    public func setPermissions(
        _ permissions: UInt32,
        at path: String,
        timeout: Duration
    ) async throws {
        try await driver.setSFTPPermissions(
            id: id,
            path: path,
            permissions: permissions,
            timeout: timeout)
    }

    /// Reads one complete optional file without exposing a native read handle.
    /// A missing file is the expected `nil` case; every other SFTP status is
    /// surfaced as a path-free `SSHError`.
    public func readFileIfPresent(
        at path: String,
        timeout: Duration
    ) async throws -> Data? {
        try await driver.readSFTPFileIfPresent(
            id: id,
            path: path,
            timeout: timeout)
    }

    /// Reads at most `maxBytes` from `offset`, answering only that range.
    ///
    /// A file that reaches tens of megabytes and grows cannot be read whole on
    /// every look, so a follower asks for what it has not seen yet and uses
    /// `length` to notice the file it was following was replaced. Callers that
    /// look repeatedly should hold one client: each SFTP channel is a real
    /// server-side allocation.
    public func readFileRange(
        at path: String,
        offset: UInt64,
        maxBytes: Int,
        bytesInFlight: Int? = nil,
        skipFileSize: Bool = false,
        timeout: Duration
    ) async throws -> SSHSFTPFileSlice {
        try await driver.readSFTPFileRange(
            id: id,
            path: path,
            offset: offset,
            maxBytes: maxBytes,
            bytesInFlight: bytesInFlight,
            skipFileSize: skipFileSize,
            timeout: timeout)
    }

    public func readFileHeadAndTail(
        at path: String,
        headBytes: Int,
        tailBytes: Int,
        expectedSize: UInt64? = nil,
        timeout: Duration
    ) async throws -> SSHSFTPFileHeadAndTail? {
        try await driver.readSFTPFileHeadAndTail(
            id: id,
            path: path,
            headBytes: headBytes,
            tailBytes: tailBytes,
            expectedSize: expectedSize,
            timeout: timeout)
    }

    /// Lists the directories directly inside one remote directory without
    /// exposing a native directory handle. A missing directory surfaces as
    /// a path-free `SSHError.sftpFailure`.
    public func listDirectories(
        at path: String,
        timeout: Duration
    ) async throws -> SSHSFTPDirectoryListing {
        try await driver.listSFTPDirectories(
            id: id,
            path: path,
            timeout: timeout)
    }

    /// Stats one path, following a symlink unless `followSymlinks` is false.
    /// A missing path is nil, so a follower can tell "gone" from "failed";
    /// every other SFTP status surfaces as a path-free `SSHError`.
    public func fileStatus(
        at path: String,
        followSymlinks: Bool = true,
        timeout: Duration
    ) async throws -> SSHSFTPFileStatus? {
        try await driver.sftpFileStatus(
            id: id,
            path: path,
            followSymlinks: followSymlinks,
            timeout: timeout)
    }

    /// Lists the entries of one directory that match `query`, sorted by name
    /// and capped by the query. A missing directory is nil. Read-only: it
    /// exists so a transcript reader can find a session file by name.
    public func listEntries(
        at path: String,
        matching query: SSHSFTPEntryQuery,
        timeout: Duration
    ) async throws -> SSHSFTPEntryListing? {
        try await driver.listSFTPEntries(
            id: id,
            path: path,
            query: query,
            timeout: timeout)
    }

    public func openFileForWriting(
        at path: String,
        permissions: UInt32,
        timeout: Duration
    ) async throws -> SSHSFTPFile {
        try await driver.openSFTPFileForWriting(
            sftpID: id,
            path: path,
            permissions: permissions,
            timeout: timeout)
    }

    public func removeFile(at path: String, timeout: Duration) async throws {
        try await driver.removeSFTPFile(id: id, path: path, timeout: timeout)
    }

    /// Removes one exact operation-owned path during failure compensation.
    /// This call ignores caller cancellation, verifies that the path is absent,
    /// and remains bounded by `timeout`.
    public func removeFileForCompensation(
        at path: String,
        timeout: Duration
    ) async throws {
        try await driver.removeSFTPFileForCompensation(
            id: id,
            path: path,
            timeout: timeout)
    }

    public func renameFileAtomically(
        from sourcePath: String,
        to destinationPath: String,
        timeout: Duration
    ) async throws {
        try await driver.renameSFTPFileAtomically(
            id: id,
            sourcePath: sourcePath,
            destinationPath: destinationPath,
            timeout: timeout)
    }

    /// The server's absolute form of a path, with its symbolic links followed. A
    /// last component that does not exist is still answered by OpenSSH's server, so
    /// a link's missing target can be created.
    public func canonicalPath(_ path: String, timeout: Duration) async throws -> String {
        try await driver.canonicalSFTPPath(id: id, path: path, timeout: timeout)
    }

    public var isOpen: Bool {
        get async {
            let isClosed = closed.withLock { $0 }
            guard !isClosed else { return false }
            return await driver.isSFTPClientOpen(id: id)
        }
    }

    /// Closes only this SFTP subsystem channel. Idempotent.
    public func close(timeout: Duration) async throws {
        let shouldClose = closed.withLock { closed in
            guard !closed else { return false }
            closed = true
            return true
        }
        guard shouldClose else { return }
        try await driver.closeSFTP(id: id, timeout: timeout)
    }

    deinit {
        let shouldClose = closed.withLock { closed in
            guard !closed else { return false }
            closed = true
            return true
        }
        guard shouldClose else { return }
        let id = id
        let driver = driver
        Task { try? await driver.closeSFTP(id: id, timeout: .seconds(2)) }
    }
}

/// One write-only SFTP file handle.
public final class SSHSFTPFile: Sendable {
    private let sftpID: UInt64
    private let fileID: UInt64
    private let driver: SessionDriver
    private let closed = Mutex(false)

    init(sftpID: UInt64, fileID: UInt64, driver: SessionDriver) {
        self.sftpID = sftpID
        self.fileID = fileID
        self.driver = driver
    }

    public func write(
        _ data: Data,
        timeout: Duration,
        onProgress: (@Sendable (Int) async -> Void)? = nil
    ) async throws {
        try await driver.writeSFTPFile(
            sftpID: sftpID,
            fileID: fileID,
            data: data,
            timeout: timeout,
            onProgress: onProgress)
    }

    public func writeStream(
        expectedBytes: Int64? = nil,
        timeout: Duration,
        maximumDuration: Duration? = nil,
        nextChunk: @escaping @Sendable () async throws -> Data?,
        onProgress: (@Sendable (Int) async -> Void)? = nil
    ) async throws {
        try await driver.writeSFTPFileStream(
            sftpID: sftpID,
            fileID: fileID,
            expectedBytes: expectedBytes,
            timeout: timeout,
            maximumDuration: maximumDuration,
            nextChunk: nextChunk,
            onProgress: onProgress)
    }

    /// Closes only this file handle. Idempotent.
    public func close(timeout: Duration) async throws {
        let shouldClose = closed.withLock { closed in
            guard !closed else { return false }
            closed = true
            return true
        }
        guard shouldClose else { return }
        try await driver.closeSFTPFile(
            sftpID: sftpID,
            fileID: fileID,
            timeout: timeout)
    }

    deinit {
        let shouldClose = closed.withLock { closed in
            guard !closed else { return false }
            closed = true
            return true
        }
        guard shouldClose else { return }
        let sftpID = sftpID
        let fileID = fileID
        let driver = driver
        Task {
            try? await driver.closeSFTPFile(
                sftpID: sftpID,
                fileID: fileID,
                timeout: .seconds(2))
        }
    }
}
