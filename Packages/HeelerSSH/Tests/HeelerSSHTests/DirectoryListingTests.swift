import Foundation
import Testing

@testable import HeelerSSH

@Test("directory listings drop files and dot entries")
func directoryListingsDropFilesAndDotEntries() async throws {
    let listing = try await SSHSFTPDirectoryListing.resolving(
        rawEntries: [
            (name: ".", isDirectory: true, isSymbolicLink: false),
            (name: "..", isDirectory: true, isSymbolicLink: false),
            (name: "notes.txt", isDirectory: false, isSymbolicLink: false),
            (name: "photos", isDirectory: true, isSymbolicLink: false),
            (name: ".config", isDirectory: true, isSymbolicLink: false),
        ],
        in: "/home/dev"
    ) { _ in .notDirectory }
    #expect(listing.entries.map(\.name) == [".config", "photos"])
    #expect(!listing.truncated)
}

@Test("directory listings cap at 500 entries and report truncation")
func directoryListingsCapAtMaximumEntries() async throws {
    #expect(SSHSFTPDirectoryListing.maximumEntries == 500)
    let over = (0..<502).map { (name: "dir-\($0)", isDirectory: true, isSymbolicLink: false) }
    let truncated = try await SSHSFTPDirectoryListing.resolving(rawEntries: over, in: "/home/dev") { _ in .notDirectory }
    #expect(truncated.entries.count == 500)
    #expect(truncated.truncated)
    #expect(truncated.entries.map(\.name) == truncated.entries.map(\.name).sorted())

    let exact = (0..<500).map { (name: "dir-\($0)", isDirectory: true, isSymbolicLink: false) }
    let full = try await SSHSFTPDirectoryListing.resolving(rawEntries: exact, in: "/home/dev") { _ in .notDirectory }
    #expect(full.entries.count == 500)
    #expect(!full.truncated)
}

@Test("entry queries filter by kind, prefix, suffix and substring")
func entryQueriesFilterNames() {
    func entry(_ name: String, _ kind: SSHSFTPEntryKind?) -> SSHSFTPEntry {
        SSHSFTPEntry(name: name, status: SSHSFTPFileStatus(kind: kind, size: nil, modificationTime: nil))
    }
    let rollouts = SSHSFTPEntryQuery(
        kinds: [.regular, .symlink],
        namePrefix: "rollout-",
        nameSuffixes: [".jsonl", ".jsonl.zst"],
        nameContains: "0199")
    #expect(rollouts.matches(entry("rollout-2026-10-06T09-30-00-0199a.jsonl", .regular)))
    #expect(rollouts.matches(entry("rollout-2026-10-06T09-30-00-0199a.jsonl.zst", .symlink)))
    #expect(!rollouts.matches(entry("rollout-2026-10-06T09-30-00-0199a.json", .regular)))
    #expect(!rollouts.matches(entry("rollout-2026-10-06T09-30-00-0199a.jsonl", .directory)))
    #expect(!rollouts.matches(entry("rollout-2026-10-06T09-30-00-0299a.jsonl", .regular)))
    #expect(!rollouts.matches(entry("other-0199a.jsonl", .regular)))
    // A kind the server did not report matches only an unfiltered query.
    #expect(!rollouts.matches(entry("rollout-0199a.jsonl", nil)))
    #expect(SSHSFTPEntryQuery().matches(entry("rollout-0199a.jsonl", nil)))
    #expect(!SSHSFTPEntryQuery().matches(entry(".", .directory)))
    #expect(!SSHSFTPEntryQuery().matches(entry("..", .directory)))
}

@Test("entry queries clamp their limits")
func entryQueriesClampLimits() {
    let low = SSHSFTPEntryQuery(maximumEntries: 0, maximumScanned: -5)
    #expect(low.maximumEntries == 1)
    #expect(low.maximumScanned == 1)
    let high = SSHSFTPEntryQuery(maximumEntries: 50_000, maximumScanned: 1_000_000)
    #expect(high.maximumEntries == SSHSFTPEntryQuery.entryLimit)
    #expect(high.maximumScanned == SSHSFTPEntryQuery.scanLimit)
}

@Test("entry listings sort matches, cap them and keep the scan flag")
func entryListingsSortAndCap() {
    let matches = ["c", "a", "b"].map {
        SSHSFTPEntry(name: $0, status: SSHSFTPFileStatus(kind: .regular, size: 1, modificationTime: 2))
    }
    let capped = SSHSFTPEntryListing(
        matches: matches, query: SSHSFTPEntryQuery(maximumEntries: 2), scanIncomplete: true)
    #expect(capped.entries.map(\.name) == ["a", "b"])
    #expect(capped.truncated)
    #expect(capped.scanIncomplete)
    let whole = SSHSFTPEntryListing(
        matches: matches, query: SSHSFTPEntryQuery(maximumEntries: 3), scanIncomplete: false)
    #expect(whole.entries.map(\.name) == ["a", "b", "c"])
    #expect(!whole.truncated)
}

@Test("file status reads the type from the permission bits")
func fileStatusReadsTypeBits() {
    func kind(_ permissions: UInt?) -> SSHSFTPEntryKind? {
        SSHSFTPFileStatus(permissions: permissions, size: nil, modificationTime: nil).kind
    }
    #expect(kind(0o100644) == .regular)
    #expect(kind(0o040755) == .directory)
    #expect(kind(0o120777) == .symlink)
    #expect(kind(0o060660) == .other)
    #expect(kind(nil) == nil)
    let status = SSHSFTPFileStatus(permissions: 0o100600, size: 42, modificationTime: 1_791_279_000)
    #expect(status.size == 42)
    #expect(status.modificationTime == 1_791_279_000)
}

@Test("resolving directory listings follows symlinks to directories and drops non-directory or broken links")
func resolvingDirectoryListingsFollowsDirectorySymlinks() async throws {
    var probed: [String] = []
    let listing = try await SSHSFTPDirectoryListing.resolving(
        rawEntries: [
            (name: ".", isDirectory: true, isSymbolicLink: false),
            (name: "..", isDirectory: true, isSymbolicLink: false),
            (name: "sandbox", isDirectory: true, isSymbolicLink: false),
            (name: "projects", isDirectory: true, isSymbolicLink: false),
            (name: "notes.txt", isDirectory: false, isSymbolicLink: false),
            (name: "code", isDirectory: false, isSymbolicLink: true),
            (name: "linked-docs", isDirectory: false, isSymbolicLink: true),
            (name: "notes-link", isDirectory: false, isSymbolicLink: true),
            (name: "broken-link", isDirectory: false, isSymbolicLink: true),
        ],
        in: "/home/dev"
    ) { path in
        probed.append(path)
        return (path == "/home/dev/code" || path == "/home/dev/linked-docs") ? .directory : .notDirectory
    }
    #expect(probed == [
        "/home/dev/broken-link",
        "/home/dev/code",
        "/home/dev/linked-docs",
        "/home/dev/notes-link",
    ])
    #expect(listing.entries == [
        SSHSFTPDirectoryEntry(name: "code", isDirectory: true, isSymbolicLink: true),
        SSHSFTPDirectoryEntry(name: "linked-docs", isDirectory: true, isSymbolicLink: true),
        SSHSFTPDirectoryEntry(name: "projects", isDirectory: true, isSymbolicLink: false),
        SSHSFTPDirectoryEntry(name: "sandbox", isDirectory: true, isSymbolicLink: false),
    ])
    #expect(!listing.truncated)
}

@Test("resolving directory listings caps followed symlinks and flags truncation only past the cap")
func resolvingDirectoryListingsCapsFollowedSymlinks() async throws {
    #expect(SSHSFTPDirectoryListing.maximumFollowedLinks == 100)
    let exactLinks = (0..<100).map {
        (name: String(format: "link-%03d", $0), isDirectory: false, isSymbolicLink: true)
    }
    var exactProbes = 0
    let exact = try await SSHSFTPDirectoryListing.resolving(rawEntries: exactLinks, in: "/home/dev") { _ in
        exactProbes += 1
        return .notDirectory
    }
    #expect(exactProbes == 100)
    #expect(exact.entries.isEmpty)
    #expect(!exact.truncated)

    let overLinks = (0..<101).map {
        (name: String(format: "link-%03d", $0), isDirectory: false, isSymbolicLink: true)
    }
    var overProbes = 0
    let over = try await SSHSFTPDirectoryListing.resolving(rawEntries: overLinks, in: "/home/dev") { _ in
        overProbes += 1
        return .notDirectory
    }
    #expect(overProbes == 100)
    #expect(over.entries.isEmpty)
    #expect(over.truncated)
}

@Test("resolving directory listings respects maximumEntries across directories and symlinks")
func resolvingDirectoryListingsRespectsMaximumEntries() async throws {
    let exactDirs = (0..<3).map { (name: "dir-\($0)", isDirectory: true, isSymbolicLink: false) }
    var probesWhenFull = 0
    let truncatedByLink = try await SSHSFTPDirectoryListing.resolving(
        rawEntries: exactDirs + [(name: "a-link", isDirectory: false, isSymbolicLink: true)],
        in: "/home/dev",
        maximumEntries: 3
    ) { _ in
        probesWhenFull += 1
        return .directory
    }
    #expect(probesWhenFull == 1)
    #expect(truncatedByLink.entries.count == 3)
    #expect(truncatedByLink.truncated)

    let notTruncatedByFileLink = try await SSHSFTPDirectoryListing.resolving(
        rawEntries: exactDirs + [(name: "a-file-link", isDirectory: false, isSymbolicLink: true)],
        in: "/home/dev",
        maximumEntries: 3
    ) { _ in .notDirectory }
    #expect(notTruncatedByFileLink.entries.count == 3)
    #expect(!notTruncatedByFileLink.truncated)

    var probesWhenAlreadyTruncated = 0
    let alreadyTruncated = try await SSHSFTPDirectoryListing.resolving(
        rawEntries: exactDirs + [
            (name: "dir-3", isDirectory: true, isSymbolicLink: false),
            (name: "a-link", isDirectory: false, isSymbolicLink: true),
        ],
        in: "/home/dev",
        maximumEntries: 3
    ) { _ in
        probesWhenAlreadyTruncated += 1
        return .directory
    }
    #expect(probesWhenAlreadyTruncated == 0)
    #expect(alreadyTruncated.entries.count == 3)
    #expect(alreadyTruncated.truncated)
}

@Test("resolving directory listings preserves real directories and marks truncated on link timeout")
func resolvingDirectoryListingsPreservesDirectoriesOnLinkTimeout() async throws {
    var probed: [String] = []
    let partial = try await SSHSFTPDirectoryListing.resolving(
        rawEntries: [
            (name: "projects", isDirectory: true, isSymbolicLink: false),
            (name: "sandbox", isDirectory: true, isSymbolicLink: false),
            (name: "code", isDirectory: false, isSymbolicLink: true),
            (name: "nas", isDirectory: false, isSymbolicLink: true),
            (name: "zebra", isDirectory: false, isSymbolicLink: true),
        ],
        in: "/home/dev"
    ) { path in
        probed.append(path)
        if path == "/home/dev/code" { return .directory }
        if path == "/home/dev/nas" { return .timedOut }
        return .directory
    }
    #expect(probed == ["/home/dev/code", "/home/dev/nas"])
    #expect(partial.entries == [
        SSHSFTPDirectoryEntry(name: "code", isDirectory: true, isSymbolicLink: true),
        SSHSFTPDirectoryEntry(name: "projects", isDirectory: true, isSymbolicLink: false),
        SSHSFTPDirectoryEntry(name: "sandbox", isDirectory: true, isSymbolicLink: false),
    ])
    #expect(partial.truncated)

    let firstTimedOut = try await SSHSFTPDirectoryListing.resolving(
        rawEntries: [
            (name: "zreal", isDirectory: true, isSymbolicLink: false),
            (name: "aaa-nas", isDirectory: false, isSymbolicLink: true),
            (name: "bbb-link", isDirectory: false, isSymbolicLink: true),
        ],
        in: "/home/dev"
    ) { _ in .timedOut }
    #expect(firstTimedOut.entries == [
        SSHSFTPDirectoryEntry(name: "zreal", isDirectory: true, isSymbolicLink: false),
    ])
    #expect(firstTimedOut.truncated)

    await #expect(throws: SSHError.connectionInvalidated) {
        _ = try await SSHSFTPDirectoryListing.resolving(
            rawEntries: [
                (name: "projects", isDirectory: true, isSymbolicLink: false),
                (name: "code", isDirectory: false, isSymbolicLink: true),
            ],
            in: "/home/dev"
        ) { _ in throw SSHError.connectionInvalidated }
    }
}

@Test("childPath joins POSIX, SFTP Windows, native Windows, and UNC paths")
func directoryListingChildPathJoinsHostPaths() {
    #expect(SSHSFTPDirectoryListing.childPath(in: "/", name: "code") == "/code")
    #expect(SSHSFTPDirectoryListing.childPath(in: "/home/dev", name: "code") == "/home/dev/code")
    #expect(SSHSFTPDirectoryListing.childPath(in: "/home/dev/", name: "code") == "/home/dev/code")
    #expect(SSHSFTPDirectoryListing.childPath(in: "/tmp/a\\b", name: "code") == "/tmp/a\\b/code")
    #expect(SSHSFTPDirectoryListing.childPath(in: "/C:/", name: "code") == "/C:/code")
    #expect(SSHSFTPDirectoryListing.childPath(in: "/C:/Users/dev", name: "code") == "/C:/Users/dev/code")
    #expect(SSHSFTPDirectoryListing.childPath(in: "C:/Users/dev", name: "code") == "C:/Users/dev/code")
    #expect(SSHSFTPDirectoryListing.childPath(in: "C:\\", name: "code") == "C:\\code")
    #expect(SSHSFTPDirectoryListing.childPath(in: "C:\\Users\\dev", name: "code") == "C:\\Users\\dev\\code")
    #expect(SSHSFTPDirectoryListing.childPath(in: "\\\\server\\share", name: "code") == "\\\\server\\share\\code")
    #expect(SSHSFTPDirectoryListing.childPath(in: "\\\\server\\share\\", name: "code") == "\\\\server\\share\\code")
}
