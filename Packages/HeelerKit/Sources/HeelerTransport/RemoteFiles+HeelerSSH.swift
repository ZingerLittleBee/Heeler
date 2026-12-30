import Foundation
import HeelerSSH
import HeelerCore

// Conversions between the package's SFTP types and the app's transport-neutral
// ones, so Chat code never imports the SSH library (ADR 0011).

extension RemoteFileKind {
    package init(_ kind: SSHSFTPEntryKind) {
        switch kind {
        case .regular: self = .regular
        case .directory: self = .directory
        case .symlink: self = .symlink
        case .other: self = .other
        }
    }
}

extension SSHSFTPEntryKind {
    package init(_ kind: RemoteFileKind) {
        switch kind {
        case .regular: self = .regular
        case .directory: self = .directory
        case .symlink: self = .symlink
        case .other: self = .other
        }
    }
}

extension SSHSFTPEntrySortOrder {
    package init(_ order: RemoteFileListingSortOrder) {
        switch order {
        case .nameAscending: self = .nameAscending
        case .newestModifiedFirst: self = .newestModifiedFirst
        }
    }
}

extension SSHSFTPEntryQuery {
    package init(_ request: RemoteFileListingRequest) {
        self.init(
            kinds: Set(request.kinds.map(SSHSFTPEntryKind.init)),
            namePrefix: request.namePrefix,
            nameSuffixes: request.nameSuffixes,
            nameContains: request.nameContains,
            maximumEntries: request.maximumEntries,
            maximumScanned: request.maximumScanned,
            sortOrder: SSHSFTPEntrySortOrder(request.sortOrder))
    }
}

extension RemoteFileStatus {
    package init(_ status: SSHSFTPFileStatus) {
        self.init(
            kind: status.kind.map(RemoteFileKind.init),
            size: status.size,
            modificationTime: status.modificationTime)
    }
}

extension RemoteFileListing {
    package init(_ listing: SSHSFTPEntryListing) {
        self.init(
            entries: listing.entries.map {
                RemoteFileEntry(name: $0.name, status: RemoteFileStatus($0.status))
            },
            truncated: listing.truncated,
            scanIncomplete: listing.scanIncomplete)
    }
}
