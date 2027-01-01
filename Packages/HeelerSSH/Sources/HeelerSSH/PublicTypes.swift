import Foundation

public struct SSHConnectionMetrics: Sendable, Equatable {
    /// Encrypted bytes written to / read from the underlying socket by libssh2.
    public let wireBytesSent: UInt64
    public let wireBytesReceived: UInt64
    public let sendCalls: UInt64
    public let receiveCalls: UInt64
    /// Contended waits on `SessionDriver`'s operation mutex.
    public let operationMutexWaitCount: UInt64
    public let operationMutexWaitNanoseconds: UInt64
    public let operationMutexMaxWaitNanoseconds: UInt64

    public init(
        wireBytesSent: UInt64 = 0,
        wireBytesReceived: UInt64 = 0,
        sendCalls: UInt64 = 0,
        receiveCalls: UInt64 = 0,
        operationMutexWaitCount: UInt64 = 0,
        operationMutexWaitNanoseconds: UInt64 = 0,
        operationMutexMaxWaitNanoseconds: UInt64 = 0
    ) {
        self.wireBytesSent = wireBytesSent
        self.wireBytesReceived = wireBytesReceived
        self.sendCalls = sendCalls
        self.receiveCalls = receiveCalls
        self.operationMutexWaitCount = operationMutexWaitCount
        self.operationMutexWaitNanoseconds = operationMutexWaitNanoseconds
        self.operationMutexMaxWaitNanoseconds = operationMutexMaxWaitNanoseconds
    }

    public func delta(since baseline: SSHConnectionMetrics) -> SSHConnectionMetrics {
        SSHConnectionMetrics(
            wireBytesSent: wireBytesSent >= baseline.wireBytesSent ? wireBytesSent - baseline.wireBytesSent : 0,
            wireBytesReceived: wireBytesReceived >= baseline.wireBytesReceived ? wireBytesReceived - baseline.wireBytesReceived : 0,
            sendCalls: sendCalls >= baseline.sendCalls ? sendCalls - baseline.sendCalls : 0,
            receiveCalls: receiveCalls >= baseline.receiveCalls ? receiveCalls - baseline.receiveCalls : 0,
            operationMutexWaitCount: operationMutexWaitCount >= baseline.operationMutexWaitCount
                ? operationMutexWaitCount - baseline.operationMutexWaitCount : 0,
            operationMutexWaitNanoseconds: operationMutexWaitNanoseconds >= baseline.operationMutexWaitNanoseconds
                ? operationMutexWaitNanoseconds - baseline.operationMutexWaitNanoseconds : 0,
            operationMutexMaxWaitNanoseconds: operationMutexMaxWaitNanoseconds)
    }
}

public struct SSHEndpoint: Sendable, Equatable {
    public let host: String
    public let port: UInt16

    public init(host: String, port: UInt16 = 22) {
        self.host = host
        self.port = port
    }
}

public struct SSHHostKey: Sendable, Equatable {
    public let algorithm: String
    public let key: Data

    public init(algorithm: String, key: Data) {
        self.algorithm = algorithm
        self.key = key
    }
}

public struct SSHExecResult: Sendable, Equatable {
    public let stdout: Data
    public let stderr: Data
    public let exitStatus: Int32
    public let reachedEOF: Bool

    public init(stdout: Data, stderr: Data, exitStatus: Int32, reachedEOF: Bool) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitStatus = exitStatus
        self.reachedEOF = reachedEOF
    }
}

/// Synchronously signs the SSH authentication challenge supplied by libssh2.
/// The private key remains owned by the caller; the package receives only the
/// resulting signature bytes.
public typealias SSHSigningClosure = @Sendable (Data) throws -> Data

public struct SSHKeyboardInteractivePrompt: Sendable, Equatable {
    public let text: String
    public let echo: Bool

    public init(text: String, echo: Bool) {
        self.text = text
        self.echo = echo
    }
}

public struct SSHKeyboardInteractiveChallenge: Sendable, Equatable {
    public let name: String
    public let instruction: String
    public let prompts: [SSHKeyboardInteractivePrompt]

    public init(name: String, instruction: String, prompts: [SSHKeyboardInteractivePrompt]) {
        self.name = name
        self.instruction = instruction
        self.prompts = prompts
    }
}

public typealias SSHKeyboardInteractiveResponder =
    @Sendable (SSHKeyboardInteractiveChallenge) async -> [String]?

public enum SSHError: Error, Sendable, Equatable {
    case invalidEndpoint
    case connectionFailed
    case algorithmNegotiationFailed
    case authenticationFailed
    case timedOut
    case cancelled
    case channelFailed
    case forwardingDenied
    case targetUnreachable
    case streamLocalOpenFailed
    case unexpectedEOF
    case responseTooLarge(limit: Int)
    case sftpUnavailable
    case sftpFailure(status: UInt64)
    case connectionInvalidated
}

public struct SSHSFTPAttributes: Sendable, Equatable {
    public let size: UInt64?
    public let permissions: UInt32?
}

public struct SSHSFTPDirectoryEntry: Sendable, Equatable, Hashable {
    public let name: String
    public let isDirectory: Bool
    public let isSymbolicLink: Bool

    public init(name: String, isDirectory: Bool, isSymbolicLink: Bool = false) {
        self.name = name
        self.isDirectory = isDirectory
        self.isSymbolicLink = isSymbolicLink
    }
}

/// Directories-only result of listing one remote directory. Entries arrive
/// sorted by name; `truncated` reports that more directories exist than fit
/// in `maximumEntries`.
public struct SSHSFTPDirectoryListing: Sendable, Equatable {
    /// Hard cap on surfaced entries: one screen of remote browsing, not a
    /// full recursive walk. The readdir loop stops appending past this.
    public static let maximumEntries = 500
    public static let maximumFollowedLinks = 100

    public let entries: [SSHSFTPDirectoryEntry]
    public let truncated: Bool

    public init(entries: [SSHSFTPDirectoryEntry], truncated: Bool) {
        self.entries = entries
        self.truncated = truncated
    }

    /// Filters raw readdir output down to the surfaced result: drops `.`
    /// and `..`, keeps directories only (dot-directories included), sorts
    /// by name, and caps at `maximumEntries`.
    public init(rawEntries: [(name: String, isDirectory: Bool)]) {
        var directories: [SSHSFTPDirectoryEntry] = []
        var truncated = false
        for raw in rawEntries {
            guard raw.name != ".", raw.name != "..", raw.isDirectory else {
                continue
            }
            if directories.count == Self.maximumEntries {
                truncated = true
                break
            }
            directories.append(
                SSHSFTPDirectoryEntry(name: raw.name, isDirectory: true))
        }
        self.entries = directories.sorted { $0.name < $1.name }
        self.truncated = truncated
    }

    static func childPath(in parent: String, name: String) -> String {
        let usesBackslash = usesBackslashSeparator(parent)
        let separator: Character = usesBackslash ? "\\" : "/"
        if let last = parent.last, last == "/" || (usesBackslash && last == "\\") {
            return parent + name
        }
        return parent + String(separator) + name
    }

    private static func usesBackslashSeparator(_ path: String) -> Bool {
        if path.hasPrefix("\\\\") { return true }
        let prefix = Array(path.prefix(3))
        return prefix.count == 3
            && prefix[0].isASCII && prefix[0].isLetter
            && prefix[1] == ":"
            && prefix[2] == "\\"
    }

    static func resolving(
        rawEntries: [(name: String, isDirectory: Bool, isSymbolicLink: Bool)],
        in parentPath: String,
        maximumEntries: Int = SSHSFTPDirectoryListing.maximumEntries,
        maximumFollowedLinks: Int = SSHSFTPDirectoryListing.maximumFollowedLinks,
        isolation: isolated (any Actor)? = #isolation,
        resolveLink: (String) async throws -> Bool
    ) async throws -> SSHSFTPDirectoryListing {
        var directories: [SSHSFTPDirectoryEntry] = []
        var symlinks: [String] = []
        var truncated = false
        for raw in rawEntries {
            guard raw.name != ".", raw.name != ".." else { continue }
            if raw.isDirectory {
                if directories.count == maximumEntries {
                    truncated = true
                    break
                }
                directories.append(SSHSFTPDirectoryEntry(name: raw.name, isDirectory: true))
            } else if raw.isSymbolicLink {
                symlinks.append(raw.name)
            }
        }
        if !truncated, !symlinks.isEmpty {
            symlinks.sort()
            var followed = 0
            for name in symlinks {
                try Task.checkCancellation()
                guard followed < maximumFollowedLinks else {
                    truncated = true
                    break
                }
                followed += 1
                guard try await resolveLink(childPath(in: parentPath, name: name)) else {
                    continue
                }
                if directories.count == maximumEntries {
                    truncated = true
                    break
                }
                directories.append(
                    SSHSFTPDirectoryEntry(name: name, isDirectory: true, isSymbolicLink: true))
            }
        }
        return SSHSFTPDirectoryListing(
            entries: directories.sorted { $0.name < $1.name },
            truncated: truncated)
    }
}
