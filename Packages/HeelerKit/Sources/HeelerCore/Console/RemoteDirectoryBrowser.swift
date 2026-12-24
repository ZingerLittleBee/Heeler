import Foundation
import Observation

/// The New Workspace remote-directory browser's model (#280): starting at
/// the remote home directory, it lists one absolute path's subdirectories at
/// a time over injected closures, so the sheet stays off the SSH types and
/// tests can script a fake lister. Selecting a folder updates the Workspace
/// draft; a failed listing keeps the prior path and filter on screen.
@MainActor
@Observable
package final class RemoteDirectoryBrowser: Identifiable {
    package typealias ResolveHome = () async throws -> String
    package typealias ListDirectories = (String) async throws -> RemoteDirectoryListing
    package typealias MakeDirectory = (String) async throws -> Void

    /// The last successfully listed path; nil until the home probe answers.
    package private(set) var currentPath: String?
    /// The current path's subdirectories, as the last listing reported.
    package private(set) var directories: [String] = []
    /// The names in `directories` that are symbolic links.
    package private(set) var symbolicLinks: Set<String> = []
    /// Whether the last listing hit the server-side entry cap.
    package private(set) var truncated = false
    package private(set) var isLoading = false
    /// User-facing message for the last home or listing failure.
    package private(set) var errorMessage: String?
    /// Why the owner turned down the folder it was offered, shown in place
    /// until the browser moves to another folder.
    package var refusal: String?
    /// Narrows the current listing only; it never walks the tree.
    package var filter = ""

    private let initialPath: String?
    private let resolveHome: ResolveHome
    private let list: ListDirectories
    private let makeDirectory: MakeDirectory?
    private var loadTask: Task<Void, Never>?
    private var requestedPath: String?
    private var requestedFallbackToHome = false
    /// Every listing this browser has read, by path. Going back to a folder
    /// shows its listing at once while the Host is asked again, so a folder
    /// made on the Host meanwhile still shows up.
    private var listings: [String: RemoteDirectoryListing] = [:]

    /// What the browser showed before a remembered listing took its place,
    /// put back if the Host no longer lists that folder.
    private struct Screen {
        let path: String?
        let directories: [String]
        let symbolicLinks: Set<String>
        let truncated: Bool
        let filter: String
        let refusal: String?
    }

    package init(
        initialPath: String? = nil,
        resolveHome: @escaping ResolveHome,
        list: @escaping ListDirectories,
        makeDirectory: MakeDirectory? = nil
    ) {
        self.initialPath = initialPath.flatMap { RemoteHostPath.isAbsolute($0) ? $0 : nil }
        self.resolveHome = resolveHome
        self.list = list
        self.makeDirectory = makeDirectory
    }

    package var canCreateFolder: Bool { makeDirectory != nil }

    package func createFolder(named rawName: String) async -> String? {
        guard let currentPath else { return String(localized: "Open a folder first.") }
        guard let makeDirectory else { return String(localized: "This Host cannot create folders.") }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = Self.folderNameProblem(name) { return problem }
        do {
            let path = Self.childPath(currentPath, name: name)
            try await makeDirectory(path)
            listings[path] = nil
            load(path: path)
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            return Self.creationMessage(for: error)
        }
    }

    package static func folderNameProblem(_ name: String) -> String? {
        if name.isEmpty { return String(localized: "Enter a folder name.") }
        if name == "." || name == ".." || name.contains("/") || name.contains("\\") {
            return String(localized: "A folder name can’t be “.”, “..”, or contain a slash.")
        }
        return nil
    }

    /// The current listing narrowed by the filter, in server order. Hiding
    /// dot folders leaves out names that start with a dot, as `ls` does.
    package func visibleDirectories(hidingDotFolders: Bool) -> [String] {
        directories.filter { name in
            !(hidingDotFolders && name.hasPrefix("."))
                && (filter.isEmpty || name.localizedCaseInsensitiveContains(filter))
        }
    }

    /// Whether a listed name is a symbolic link to a directory.
    package func isSymbolicLink(_ name: String) -> Bool {
        symbolicLinks.contains(name)
    }

    /// The current folder's own name, by the Host's separators. A root keeps its path.
    package var currentFolderName: String? {
        currentPath.map(RemoteHostPath.lastComponent(of:))
    }

    /// Whether Back has a parent to return to. The filesystem root has none.
    package var canGoBack: Bool {
        guard let currentPath else { return false }
        return Self.parentPath(of: currentPath) != nil
    }

    package func start() {
        load(path: initialPath, fallbackToHome: initialPath != nil)
    }

    package func open(_ path: String?) {
        let target = path.flatMap { RemoteHostPath.isAbsolute($0) ? $0 : nil }
        currentPath = nil
        directories = []
        symbolicLinks = []
        truncated = false
        filter = ""
        refusal = nil
        load(path: target, fallbackToHome: target != nil)
    }

    /// Retries the failed destination instead of sending the user home.
    package func retry() {
        load(path: requestedPath, fallbackToHome: requestedFallbackToHome)
    }

    /// Enters one of the current listing's subdirectories.
    package func enter(_ name: String) {
        guard let currentPath else { return }
        load(path: Self.childPath(currentPath, name: name))
    }

    /// Returns to the current path's parent.
    package func goBack() {
        guard let currentPath, let parent = Self.parentPath(of: currentPath) else { return }
        load(path: parent)
    }

    /// Cancels the in-flight home probe or listing. The owner calls this on
    /// navigate-away and on dismiss so a late answer never lands on a stale
    /// path.
    package func cancel() {
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
    }

    /// The child path for entering `name` under `parent`.
    package static func childPath(_ parent: String, name: String) -> String {
        RemoteHostPath.childPath(parent, name: name)
    }

    /// The parent of an absolute path, or nil for the filesystem root (and
    /// for anything that is not a usable absolute path).
    package static func parentPath(of path: String) -> String? {
        RemoteHostPath.parentPath(of: path)
    }

    private func load(path: String?, fallbackToHome: Bool = false) {
        loadTask?.cancel()
        requestedPath = path
        requestedFallbackToHome = fallbackToHome
        errorMessage = nil
        var trace = PerfTrace.beginInterval("directory-browser.load")
        var before: Screen?
        if let path, let known = listings[path] {
            before = Screen(
                path: currentPath, directories: directories, symbolicLinks: symbolicLinks,
                truncated: truncated, filter: filter, refusal: refusal)
            show(known, at: path)
            PerfTrace.endInterval(trace, "outcome=remembered")
            trace = PerfTrace.beginInterval("directory-browser.load", "reread=1")
        } else {
            isLoading = true
        }
        loadTask = Task { [weak self, trace, before] in
            guard let self else { return }
            do {
                let target: String
                let listing: RemoteDirectoryListing
                if let path {
                    do {
                        listing = try await self.list(path)
                        target = path
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // A read the user has left behind may still end in an
                        // SSH error; it says nothing about the folder.
                        try Task.checkCancellation()
                        self.listings[path] = nil
                        guard fallbackToHome, Self.shouldFallBackToHome(after: error) else {
                            throw error
                        }
                        try Task.checkCancellation()
                        self.requestedPath = nil
                        self.requestedFallbackToHome = false
                        let home = try await self.resolveHome()
                        try Task.checkCancellation()
                        listing = try await self.list(home)
                        target = home
                    }
                } else {
                    target = try await self.resolveHome()
                    try Task.checkCancellation()
                    listing = try await self.list(target)
                }
                try Task.checkCancellation()
                guard !Task.isCancelled else { return }
                self.listings[target] = listing
                self.show(listing, at: target)
                PerfTrace.endInterval(trace, "outcome=listed")
            } catch is CancellationError {
                PerfTrace.endInterval(trace, "outcome=cancelled")
                guard !Task.isCancelled else { return }
                self.isLoading = false
            } catch {
                guard !Task.isCancelled else {
                    PerfTrace.endInterval(trace, "outcome=cancelled")
                    return
                }
                // Keep the prior path, listing and filter until navigation succeeds.
                if let before { self.restore(before) }
                self.errorMessage = Self.message(for: error)
                self.isLoading = false
                PerfTrace.endInterval(trace, "outcome=failed")
            }
        }
    }

    private func show(_ listing: RemoteDirectoryListing, at path: String) {
        if currentPath != path {
            filter = ""
            refusal = nil
        }
        currentPath = path
        directories = listing.directories
        symbolicLinks = listing.symbolicLinks
        truncated = listing.truncated
        errorMessage = nil
        isLoading = false
    }

    private func restore(_ screen: Screen) {
        currentPath = screen.path
        directories = screen.directories
        symbolicLinks = screen.symbolicLinks
        truncated = screen.truncated
        filter = screen.filter
        refusal = screen.refusal
    }

    private static func shouldFallBackToHome(after error: any Error) -> Bool {
        guard let transportError = error as? TransportError else { return true }
        switch transportError {
        case .sshUnreachable, .timedOut, .hostFileTimedOut, .hostFeatureUnavailable,
            .authenticationFailed, .secondFactorFailed, .secondFactorCancelled, .secondFactorTimedOut,
            .hostKeyRejected, .hostKeyMismatch, .cancelled:
            return false
        default:
            return true
        }
    }

    private static func creationMessage(for error: any Error) -> String {
        if case TransportError.hostFeatureUnavailable(feature: "SFTP") = error {
            return String(
                localized: "This Host's SSH server offers no SFTP, which creating a folder needs. Install or turn on SFTP on the Host, then try again.")
        }
        if case TransportError.invalidDirectoryPath = error {
            return String(
                localized: "Couldn't create the folder here. A file with that name may already exist.")
        }
        if let transportError = error as? TransportError {
            return transportError.presentation.message
        }
        return String(localized: "Couldn't create the folder: \(String(describing: error))")
    }

    private static func message(for error: any Error) -> String {
        if case TransportError.hostFeatureUnavailable(feature: "SFTP") = error {
            return String(
                localized: "This Host's SSH server offers no SFTP, which browsing folders needs. Install or turn on SFTP on the Host, then try again.")
        }
        if let transportError = error as? TransportError {
            return transportError.presentation.message
        }
        return String(localized: "Loading directories failed: \(String(describing: error))")
    }
}

package extension RemoteDirectoryListing {
    /// Links one listing follows; past them it reads as truncated.
    static let maximumFollowedLinks = 100

    /// One POSIX Host directory's subdirectories and the symbolic links in
    /// it that resolve to a directory, sorted by name, over the Host file
    /// reads. For a folder a program reads by the path it is given, such as
    /// a Claude Code Account, a link is as good a choice as a directory. A
    /// link that is broken or cannot be followed is left out.
    static func followingLinks(at path: String, over transport: any HostServices) async throws -> Self {
        let request = RemoteFileListingRequest(directory: path, kinds: [.directory, .symlink])
        guard let listing = try await transport.listFiles(request) else {
            throw TransportError.invalidDirectoryPath(path: path)
        }
        var directories: [String] = []
        var links: Set<String> = []
        var truncated = listing.truncated || listing.scanIncomplete
        var followed = 0
        for entry in listing.entries {
            try Task.checkCancellation()
            switch entry.status.kind {
            case .directory:
                directories.append(entry.name)
            case .symlink:
                guard followed < maximumFollowedLinks else {
                    truncated = true
                    continue
                }
                followed += 1
                let target = try? await transport.fileStatus(
                    atPath: RemoteHostPath.childPath(path, name: entry.name))
                guard target?.kind == .directory else { continue }
                directories.append(entry.name)
                links.insert(entry.name)
            default:
                continue
            }
        }
        return Self(directories: directories, truncated: truncated, symbolicLinks: links)
    }
}
