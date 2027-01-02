import Foundation

/// The read-only SSH operations behind Skills and Changes.
package protocol HostProjectReading: Sendable {
    /// Lists the skills / custom slash commands installed for a kind on this
    /// Host: global sources under the remote home plus project sources under
    /// the query's project root, per `SkillSourceCatalog`. Kinds without a
    /// catalog entry return empty. Reads the filesystem over exec, so
    /// alternative transports without a Host process environment report
    /// nothing by default.
    func listSkills(_ query: SkillListQuery) async throws -> [AgentSkill]

    /// Reads one skill document in full (capped) for the on-demand content
    /// view; `path` is what the skills probe reported. Same transport caveat
    /// as `listSkills`.
    func readSkillFile(atPath path: String) async throws -> String

    /// Lists the files inside one untracked directory: one git script over
    /// one exec, using the top level from the latest Changes read. Entries
    /// carry no line counts. Git-level outcomes throw `ChangesReadError`; a
    /// git read past its deadline throws `TransportError.gitTimedOut`.
    /// Transports that cannot run git on a Host throw
    /// `ChangesReadError.unavailable` by default.
    func listUntrackedDirectory(
        _ request: UntrackedDirectoryRequest
    ) async throws -> UntrackedDirectoryListing

    /// Reads the Changes of the Checkout containing `request.directory`:
    /// one git script over one exec, resolved and parsed by `GitProbe`.
    /// Git-level outcomes throw `ChangesReadError`; a git read past its
    /// deadline throws `TransportError.gitTimedOut`. Transports that cannot
    /// run git on a Host throw `ChangesReadError.unavailable` by default.
    func readChanges(_ request: ChangesReadRequest) async throws -> CheckoutChangesRead

    /// Reads one file's patch in its resolved Checkout, including both paths
    /// for a rename and an empty-file comparison for an untracked file.
    /// Transports without Host git throw `ChangesReadError.unavailable`.
    func readFilePatch(_ request: FilePatchRequest) async throws -> FilePatch

    func readCommitLog(_ request: CommitLogRequest) async throws -> CommitLogPage

    func readCommit(_ request: CommitDetailRequest) async throws -> CommitDetail
}

/// The Git and home-directory operations used to create and inspect linked checkouts.
package protocol HostWorktreeAccess: Sendable {
    /// The Host's home directory as its SSH account sees it, for Chat to
    /// find transcripts under. A probe past its deadline throws
    /// `.hostFileTimedOut`, like the file operations.
    func hostHomeDirectory() async throws -> String

    /// The Checkout of each directory, in one git script over one exec. Asks
    /// about at most `GitProbe.checkoutRootsPerCall` of them, the first ones; a
    /// directory it asked about and that is in no checkout has no entry. Only a
    /// herdr-core projection and Worktree ask, a projection through
    /// `HerdrCoreTransport.checkouts`, which picks the read for the Host's platform.
    /// A caller goes through the Host's `GitExecGate`, as Changes does.
    func checkouts(for directories: [String]) async throws -> [String: HostCheckout]

    /// One git command in one exec, the same way. A refusal comes back as its
    /// status. A mutation past its deadline throws `TransportError.gitTimedOut`
    /// and is not sent again. The Worktree service runs this on the selected Host.
    func runGitCommand(_ command: GitCommand) async throws -> GitCommandResult
}

package enum RemoteFileHeadAndTailResult: Sendable, Equatable {
    case found(RemoteFileHeadAndTail)
    case missing
    case unsupported
}

package protocol HostFileHeadAndTailReading: Sendable {
    func readHostFileHeadAndTailResult(
        path: String,
        headBytes: Int,
        tailBytes: Int,
        expectedSize: UInt64?
    ) async throws -> RemoteFileHeadAndTailResult
}

package extension HostFileHeadAndTailReading {
    func readHostFileHeadAndTailResult(
        path: String,
        headBytes: Int,
        tailBytes: Int,
        expectedSize: UInt64?
    ) async throws -> RemoteFileHeadAndTailResult {
        .unsupported
    }
}

package protocol HarnessConfigFileAccess: Sendable {
    func readHostFileRange(_ range: RemoteFileRange) async throws -> RemoteFileSlice
    func replaceHostTextFile(path: String, expected: Data?, contents: Data?) async throws
    func createHostFolder(path: String) async throws
    func removeEmptyHostFolder(path: String) async throws
}

/// The exec and SFTP services a Host offers whichever Server Kind it runs.
/// `Transport` refines this for Herdr TUI; herdr-core code depends on it
/// without going through `Transport` (ADR 0032). Its gh runs are
/// `GitHubHostCLI`'s (ADR 0065).
package protocol HostServices: HarnessConfigFileAccess, HostFileHeadAndTailReading, OpenCodeReading, GrokStoreReading, HostProjectReading, HostWorktreeAccess, GitHubHostCLI, DroidChatHookHost, DroidForegroundReading, DevinChatReading, AmpChatHost, HostSystemMetricsReading {
    /// Stages one normalized app-owned image in private Host temporary
    /// storage. Concrete transports own destination selection, restrictive
    /// permissions, partial-file handling, and atomic completion (ADR 0006).
    func stageImage(
        _ image: PreparedImage,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedImage

    /// Stages one app-owned file in private Host temporary storage. The file
    /// follows the same SFTP, permission, and atomic-completion policy as images.
    func stageFile(
        _ file: PreparedFile,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedFile

    /// Lists the models Antigravity CLI offers on this Host (`agy models`),
    /// grouped into families and effort levels for Chat's model menu.
    func listAgyModels() async throws -> [AgyModelCatalog.Choice]

    func runPiQuestionAnswer(_ script: Data) async throws -> String

    func runAgyMemberScript(_ script: Data, isAnswer: Bool) async throws -> String

    func runAgentMessage(_ script: Data) async throws -> String

    func runPiModelBridge(_ script: Data) async throws -> String

    func handOffFile(_ handoff: HostFileHandoff) async throws -> HostFileHandoff.Outcome

    func openWebSocket(socketPath: String) async throws -> any HostWebSocket

    /// Reads one byte range of a Host file. A file that only ever grows — an
    /// Agent's session transcript — is followed by asking for what has not
    /// been read yet, so a screen can show a running figure without pulling
    /// the whole file on every look.
    func readFileSlice(_ range: RemoteFileRange) async throws -> RemoteFileSlice

    /// Reads one byte range of an Agent transcript for Chat. Unlike
    /// `readFileSlice`, a read past its deadline throws `.hostFileTimedOut`
    /// rather than the link-failure `.timedOut`, so a slow read on a weak link
    /// never redials the Host; a refused read throws `.hostFileUnreadable`.
    func readHostFileRange(_ range: RemoteFileRange) async throws -> RemoteFileSlice

    /// Stats one Host path for Chat, following symlinks. Nil when the path
    /// does not exist. Errors follow `readHostFileRange`.
    func fileStatus(atPath path: String) async throws -> RemoteFileStatus?

    /// Lists the matching entries of one Host directory for Chat. Nil when
    /// the directory does not exist. Errors follow `readHostFileRange`.
    func listFiles(_ request: RemoteFileListingRequest) async throws -> RemoteFileListing?

    /// One absolute Host path's subdirectories, for the remote directory browser.
    func listDirectories(at path: String) async throws -> RemoteDirectoryListing

    func makeDirectories(at path: String) async throws

    /// The Host's operating system family, known once the transport has
    /// resolved the remote environment.
    func hostPlatform() async throws -> HostPlatform

    /// Reads selected process facts, filtering arguments and variables on the Host.
    func readProcesses(_ request: HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts]

    func scanConversations(_ request: HostConversationScan.Request) async throws -> HostConversationScan.Listing

    func skimTranscript(_ request: HostTranscriptSkim.Request) async throws -> HostTranscriptSkim.Page

    func scanSwarm(_ request: HostSwarmScan.Request) async throws -> HostSwarmScan.Page

    func scanCommands(_ request: HostCommandScan.Request) async throws -> HostCommandScan.Answer

    /// Replaces one Host text file only while it still holds `expected`, or while
    /// there is none when `expected` is nil, and otherwise throws
    /// `HostTextFileError.changedSinceRead` with nothing written. A nil `contents`
    /// removes the file. A file keeps its permissions, and a symbolic link stays
    /// one, with its target replaced. Only a harness configuration edit calls this.
    func replaceHostTextFile(path: String, expected: Data?, contents: Data?) async throws

    /// Makes one folder, private to the user, under a parent that exists. A folder
    /// already there stays, and only a harness configuration edit calls this.
    func createHostFolder(path: String) async throws

    /// Removes one folder if it is empty. One that holds anything, or isn't there,
    /// stays as it is with no error, and only a harness configuration edit calls this.
    func removeEmptyHostFolder(path: String) async throws
}

/// Why `replaceHostTextFile` wrote nothing.
package enum HostTextFileError: Error, Equatable {
    case changedSinceRead
}

package extension HostServices {
    /// Non-SSH test doubles and alternative transports can state that SFTP is
    /// unavailable without importing or emulating an SSH library.
    func stageImage(
        _ image: PreparedImage,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedImage {
        throw AttachmentStagingError.sftpUnavailable
    }

    func stageFile(
        _ file: PreparedFile,
        progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedFile {
        throw AttachmentStagingError.sftpUnavailable
    }

    func listSkills(_ query: SkillListQuery) async throws -> [AgentSkill] {
        []
    }

    func listAgyModels() async throws -> [AgyModelCatalog.Choice] {
        []
    }

    func runPiQuestionAnswer(_ script: Data) async throws -> String {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    func runAgyMemberScript(_ script: Data, isAnswer: Bool) async throws -> String {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    func runAgentMessage(_ script: Data) async throws -> String {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    func runPiModelBridge(_ script: Data) async throws -> String {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    func handOffFile(_ handoff: HostFileHandoff) async throws -> HostFileHandoff.Outcome {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    func openWebSocket(socketPath: String) async throws -> any HostWebSocket {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    func readSkillFile(atPath path: String) async throws -> String {
        throw TransportError.channelFailed(
            detail: "This transport cannot read skill files.")
    }

    /// Test doubles and alternative transports without Host files can decline
    /// without emulating an SSH library; a follower then shows only what the
    /// Host reports elsewhere.
    func readFileSlice(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        throw TransportError.channelFailed(
            detail: "This transport cannot read Host files.")
    }

    /// Transports without Host files decline Chat outright, never with a
    /// link-failure error that would make the Host reconnect.
    func readHostFileRange(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    func fileStatus(atPath path: String) async throws -> RemoteFileStatus? {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    func listFiles(_ request: RemoteFileListingRequest) async throws -> RemoteFileListing? {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    func hostHomeDirectory() async throws -> String {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    func listDirectories(at path: String) async throws -> RemoteDirectoryListing {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Browsing directories"))
    }

    func makeDirectories(at path: String) async throws {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Creating directories"))
    }

    func hostPlatform() async throws -> HostPlatform { .posix }


    func readProcesses(_ request: HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts] {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Process facts"))
    }

    func scanConversations(_ request: HostConversationScan.Request) async throws -> HostConversationScan.Listing {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Resume Conversation"))
    }

    func skimTranscript(_ request: HostTranscriptSkim.Request) async throws -> HostTranscriptSkim.Page {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    func scanSwarm(_ request: HostSwarmScan.Request) async throws -> HostSwarmScan.Page {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    func scanCommands(_ request: HostCommandScan.Request) async throws -> HostCommandScan.Answer {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    /// A transport without Host commands cannot list an untracked directory.
    func listUntrackedDirectory(
        _ request: UntrackedDirectoryRequest
    ) async throws -> UntrackedDirectoryListing {
        throw ChangesReadError.unavailable
    }

    /// A transport without Host commands cannot run git, and says so
    /// rather than reporting an empty Checkout.
    func readChanges(_ request: ChangesReadRequest) async throws -> CheckoutChangesRead {
        throw ChangesReadError.unavailable
    }

    /// A transport without Host commands cannot read a file's patch.
    func readFilePatch(_ request: FilePatchRequest) async throws -> FilePatch {
        throw ChangesReadError.unavailable
    }

    func readCommitLog(_ request: CommitLogRequest) async throws -> CommitLogPage {
        throw ChangesReadError.unavailable
    }

    func readCommit(_ request: CommitDetailRequest) async throws -> CommitDetail {
        throw ChangesReadError.unavailable
    }

    /// A transport without Host commands cannot find a checkout.
    func checkouts(for directories: [String]) async throws -> [String: HostCheckout] {
        throw ChangesReadError.unavailable
    }

    /// A transport without Host commands cannot run git.
    func runGitCommand(_ command: GitCommand) async throws -> GitCommandResult {
        throw ChangesReadError.unavailable
    }

    /// A transport without Host files writes nothing, and says so.
    func replaceHostTextFile(path: String, expected: Data?, contents: Data?) async throws {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Editing Host files"))
    }

    func createHostFolder(path: String) async throws {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Editing Host files"))
    }

    func removeEmptyHostFolder(path: String) async throws {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Editing Host files"))
    }
}
