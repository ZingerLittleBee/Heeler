import Foundation

/// What kind of file system object an SFTP entry is.
public enum SSHSFTPEntryKind: Sendable, Hashable {
    case regular
    case directory
    case symlink
    case other
}

/// The metadata SFTP version 3 reports for one path.
///
/// Each field is optional because a server may omit any attribute. Version 3
/// carries no inode, so identity checks have to rest on content, and the
/// modification time is whole seconds since 1970.
public struct SSHSFTPFileStatus: Sendable, Equatable {
    /// Nil when the server omitted the permission bits that carry the type.
    public let kind: SSHSFTPEntryKind?
    public let size: UInt64?
    public let modificationTime: UInt32?

    public init(kind: SSHSFTPEntryKind?, size: UInt64?, modificationTime: UInt32?) {
        self.kind = kind
        self.size = size
        self.modificationTime = modificationTime
    }

    /// Reads the type from `permissions` (`S_IFMT` bits).
    init(permissions: UInt?, size: UInt64?, modificationTime: UInt?) {
        let kind: SSHSFTPEntryKind? = permissions.map { permissions in
            switch permissions & 0o170000 {
            case 0o100000: .regular
            case 0o040000: .directory
            case 0o120000: .symlink
            default: .other
            }
        }
        self.init(
            kind: kind,
            size: size,
            modificationTime: modificationTime.map { UInt32(truncatingIfNeeded: $0) })
    }
}

/// One name in a directory and the attributes readdir reported for it.
/// OpenSSH reports `lstat` attributes here, so a symlink reads as `.symlink`.
public struct SSHSFTPEntry: Sendable, Equatable {
    public let name: String
    public let status: SSHSFTPFileStatus

    public init(name: String, status: SSHSFTPFileStatus) {
        self.name = name
        self.status = status
    }
}

/// Which entries a listing keeps. Filtering happens while the directory is
/// read, so a directory of thousands of files costs memory only for the
/// entries that match.
public enum SSHSFTPEntrySortOrder: Sendable, Equatable {
    case nameAscending
    case newestModifiedFirst

    func isOrderedBefore(_ lhs: SSHSFTPEntry, _ rhs: SSHSFTPEntry) -> Bool {
        switch self {
        case .nameAscending:
            return lhs.name < rhs.name
        case .newestModifiedFirst:
            let lhsTime = lhs.status.modificationTime ?? 0
            let rhsTime = rhs.status.modificationTime ?? 0
            if lhsTime != rhsTime { return lhsTime > rhsTime }
            return lhs.name < rhs.name
        }
    }
}

public struct SSHSFTPEntryQuery: Sendable, Equatable {
    public static let scanLimit = 20_000
    public static let entryLimit = scanLimit

    public var kinds: Set<SSHSFTPEntryKind>
    public var namePrefix: String?
    public var nameSuffixes: [String]
    public var nameContains: String?
    public var maximumEntries: Int
    public var maximumScanned: Int
    public var sortOrder: SSHSFTPEntrySortOrder

    public init(
        kinds: Set<SSHSFTPEntryKind> = [],
        namePrefix: String? = nil,
        nameSuffixes: [String] = [],
        nameContains: String? = nil,
        maximumEntries: Int = 500,
        maximumScanned: Int = 5_000,
        sortOrder: SSHSFTPEntrySortOrder = .nameAscending
    ) {
        self.kinds = kinds
        self.namePrefix = namePrefix
        self.nameSuffixes = nameSuffixes
        self.nameContains = nameContains
        self.maximumEntries = min(max(maximumEntries, 1), Self.entryLimit)
        self.maximumScanned = min(max(maximumScanned, 1), Self.scanLimit)
        self.sortOrder = sortOrder
    }

    /// Whether `entry` belongs in the listing. `.` and `..` never do.
    public func matches(_ entry: SSHSFTPEntry) -> Bool {
        let name = entry.name
        guard name != ".", name != ".." else { return false }
        if !kinds.isEmpty {
            guard let kind = entry.status.kind, kinds.contains(kind) else { return false }
        }
        if let namePrefix, !name.hasPrefix(namePrefix) { return false }
        if !nameSuffixes.isEmpty, !nameSuffixes.contains(where: { name.hasSuffix($0) }) {
            return false
        }
        if let nameContains, !name.contains(nameContains) { return false }
        return true
    }
}

/// The entries of one directory that matched a query.
public struct SSHSFTPEntryListing: Sendable, Equatable {
    /// Matches sorted by name, at most `maximumEntries` of them.
    public let entries: [SSHSFTPEntry]
    /// More entries matched than the query's `maximumEntries`.
    public let truncated: Bool
    /// The directory was not read to its end: the read stopped at
    /// `maximumScanned`, or the server sent a batch of names this client
    /// could not decode and the rest of that batch was lost.
    public let scanIncomplete: Bool

    public init(entries: [SSHSFTPEntry], truncated: Bool, scanIncomplete: Bool) {
        self.entries = entries
        self.truncated = truncated
        self.scanIncomplete = scanIncomplete
    }

    public init(matches: [SSHSFTPEntry], query: SSHSFTPEntryQuery, scanIncomplete: Bool) {
        let sorted = matches.sorted(by: query.sortOrder.isOrderedBefore)
        self.init(
            entries: Array(sorted.prefix(query.maximumEntries)),
            truncated: sorted.count > query.maximumEntries,
            scanIncomplete: scanIncomplete)
    }
}
