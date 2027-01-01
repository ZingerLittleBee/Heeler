import Foundation
import HeelerChatCore
import HeelerCore

package struct RexEndpointHost: Sendable {
    private let ssh: RexEndpointSSH
    private let processReadCache = HostProcessReadCache()

    package init(ssh: RexEndpointSSH) {
        self.ssh = ssh
    }
}

extension RexEndpointHost: RexHostReads, RexHostStaging, RexHostExtensionPlacing, RexHostBrowsing, RexHostProjects,
    HostServices, HostHelperHost
{
    package func stageImage(
        _ image: PreparedImage, progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedImage {
        try await ssh.connection().stageImage(image, progress: progress)
    }

    package func stageFile(
        _ file: PreparedFile, progress: @escaping @Sendable (AttachmentStageProgress) async -> Void
    ) async throws -> StagedFile {
        try await ssh.connection().stageFile(file, progress: progress)
    }

    package func readFileSlice(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        try await ssh.connection().readFileSlice(range)
    }

    package func readHostFileRange(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        try await ssh.connection().readHostFileRange(range)
    }

    package func readHostFileHeadAndTailResult(
        path: String, headBytes: Int, tailBytes: Int, expectedSize: UInt64?
    ) async throws -> RemoteFileHeadAndTailResult {
        try await ssh.connection().readHostFileHeadAndTailResult(path: path, headBytes: headBytes, tailBytes: tailBytes, expectedSize: expectedSize)
    }

    package func fileStatus(atPath path: String) async throws -> RemoteFileStatus? {
        try await ssh.connection().fileStatus(atPath: path)
    }

    package func listFiles(_ request: RemoteFileListingRequest) async throws -> RemoteFileListing? {
        try await ssh.connection().listFiles(request)
    }

    package func hostHomeDirectory() async throws -> String {
        try await ssh.connection().hostHomeDirectory()
    }

    package func remoteHomeDirectory() async throws -> String {
        try await ssh.connection().remoteHomeDirectory()
    }

    package func listDirectories(at path: String) async throws -> RemoteDirectoryListing {
        try await ssh.connection().listDirectories(at: path)
    }

    package func makeDirectories(at path: String) async throws {
        try await ssh.connection().makeDirectories(at: path)
    }

    package func hostPlatform() async throws -> HostPlatform {
        try await ssh.connection().hostPlatform()
    }

    package func scanConversations(
        _ request: HostConversationScan.Request
    ) async throws -> HostConversationScan.Listing {
        try await ssh.connection().scanConversations(request)
    }

    package func skimTranscript(_ request: HostTranscriptSkim.Request) async throws -> HostTranscriptSkim.Page {
        try await ssh.connection().skimTranscript(request)
    }

    package func scanSwarm(_ request: HostSwarmScan.Request) async throws -> HostSwarmScan.Page {
        try await ssh.connection().scanSwarm(request)
    }

    package func scanCommands(_ request: HostCommandScan.Request) async throws -> HostCommandScan.Answer {
        try await ssh.connection().scanCommands(request)
    }

    package func queryOpenCode(_ query: OpenCodeQuery) async throws -> OpenCodeQueryResponse {
        try await ssh.connection().queryOpenCode(query)
    }

    package func queryGrokStore(_ query: GrokStoreQuery) async throws -> GrokStoreQueryResponse {
        try await ssh.connection().queryGrokStore(query)
    }

    package func queryDevin(_ query: DevinSessionQuery) async throws -> DevinSessionPage {
        try await ssh.connection().queryDevin(query)
    }

    package func foregroundDroid(
        pid: String, start: String, home: String, cwd: String
    ) async throws -> DroidForegroundSession? {
        try await ssh.connection().foregroundDroid(pid: pid, start: start, home: home, cwd: cwd)
    }

    package func prepareDroidChatHook(_ action: DroidChatHook.Action) async throws -> String {
        try await ssh.connection().prepareDroidChatHook(action)
    }

    package func exchangeAmpChat(_ request: AmpChatRequest, record: AmpPluginRecord) async throws -> AmpChatReply {
        try await ssh.connection().exchangeAmpChat(request, record: record)
    }

    package func installAmpChatPlugin(in directory: String, replacing previous: Data?) async throws {
        try await ssh.connection().installAmpChatPlugin(in: directory, replacing: previous)
    }

    package func openWebSocket(socketPath: String) async throws -> any HostWebSocket {
        try await ssh.connection().openWebSocket(socketPath: socketPath)
    }

    package func handOffFile(_ handoff: HostFileHandoff) async throws -> HostFileHandoff.Outcome {
        try await ssh.connection().handOffFile(handoff)
    }

    package func runPiQuestionAnswer(_ script: Data) async throws -> String {
        try await ssh.connection().runPiQuestionAnswer(script)
    }

    package func runPiModelBridge(_ script: Data) async throws -> String {
        try await ssh.connection().runPiModelBridge(script)
    }

    package func runAgyMemberScript(_ script: Data, isAnswer: Bool) async throws -> String {
        try await ssh.connection().runAgyMemberScript(script, isAnswer: isAnswer)
    }

    package func runAgentMessage(_ script: Data) async throws -> String {
        try await ssh.connection().runAgentMessage(script)
    }

    package func listAgyModels() async throws -> [AgyModelCatalog.Choice] {
        try await ssh.connection().listAgyModels()
    }

    package func replaceHostTextFile(path: String, expected: Data?, contents: Data?) async throws {
        try await ssh.connection().replaceHostTextFile(path: path, expected: expected, contents: contents)
    }

    package func createHostFolder(path: String) async throws {
        try await ssh.connection().createHostFolder(path: path)
    }

    package func removeEmptyHostFolder(path: String) async throws {
        try await ssh.connection().removeEmptyHostFolder(path: path)
    }

    package func placeHeelersExtension(_ contents: Data, inFolder folder: String) async throws {
        try await ssh.connection().placeHeelersExtension(contents, inFolder: folder)
    }

    package func runOpenCodeVersionScript(_ script: Data) async throws -> GitExecResult {
        try await ssh.connection().runOpenCodeVersionScript(script)
    }

    package func runOpenCodeVersionCommand(_ command: String) async throws -> GitExecResult {
        try await ssh.connection().runOpenCodeVersionCommand(command)
    }

    package func listSkills(_ query: SkillListQuery) async throws -> [AgentSkill] {
        try await ssh.connection().listSkills(query)
    }

    package func readSkillFile(atPath path: String) async throws -> String {
        try await ssh.connection().readSkillFile(atPath: path)
    }

    package func listUntrackedDirectory(
        _ request: UntrackedDirectoryRequest
    ) async throws -> UntrackedDirectoryListing {
        try await ssh.connection().listUntrackedDirectory(request)
    }

    package func readChanges(_ request: ChangesReadRequest) async throws -> CheckoutChangesRead {
        try await ssh.connection().readChanges(request)
    }

    package func readFilePatch(_ request: FilePatchRequest) async throws -> FilePatch {
        try await ssh.connection().readFilePatch(request)
    }

    package func readCommitLog(_ request: CommitLogRequest) async throws -> CommitLogPage {
        try await ssh.connection().readCommitLog(request)
    }

    package func readCommit(_ request: CommitDetailRequest) async throws -> CommitDetail {
        try await ssh.connection().readCommit(request)
    }

    package func checkouts(for directories: [String]) async throws -> [String: HostCheckout] {
        try await ssh.connection().checkouts(for: directories)
    }

    package func runGitCommand(_ command: GitCommand) async throws -> GitCommandResult {
        try await ssh.connection().runGitCommand(command)
    }

    package func discoverRexAgents() async throws -> HerdrCoreLaunch.InstalledAgents {
        try await ssh.connection().discoverRexAgents()
    }

    package func runGitHubScript(_ script: Data, isMutation: Bool) async throws -> GitExecResult {
        try await ssh.connection().runGitHubScript(script, isMutation: isMutation)
    }

    package func readHostSystemMetrics() async throws -> HostSystemMetrics {
        try await ssh.connection().readHostSystemMetrics()
    }

    package func hostHelperLayout(nonce: @escaping @Sendable () -> String) async throws -> HostHelperLayout {
        try await ssh.connection().hostHelperLayout(nonce: nonce)
    }

    package func runHostHelperScript(_ script: HostHelperScript) async throws -> GitExecResult {
        try await ssh.connection().runHostHelperScript(script)
    }

    package func runHostHelperBinaryScript(
        _ script: HostHelperBinaryScript, input: Data
    ) async throws -> GitExecResult {
        try await ssh.connection().runHostHelperBinaryScript(script, input: input)
    }

    package func readHostHelperFile(at path: String, privateDirectory: String) async throws -> Data? {
        try await ssh.connection().readHostHelperFile(at: path, privateDirectory: privateDirectory)
    }

    package func replaceHostHelperFile(_ contents: Data, at path: String, privateDirectory: String?) async throws {
        try await ssh.connection().replaceHostHelperFile(contents, at: path, privateDirectory: privateDirectory)
    }

    package func readHostHelperFileUnchecked(at path: String) async throws -> Data? {
        try await ssh.connection().readHostHelperFileUnchecked(at: path)
    }

    package func readProcesses(_ request: HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts] {
        try await processReadCache.read(request) {
            try await ssh.connection().readProcesses(request)
        }
    }

    package func knownHostHelperLayout() async -> HostHelperLayout? {
        await ssh.current?.knownHostHelperLayout()
    }

    package func usageLimitsOnlySupport() async -> Bool? {
        await ssh.current?.usageLimitsOnlySupport()
    }

    package func setUsageLimitsOnlySupport(_ supported: Bool) async {
        await ssh.current?.setUsageLimitsOnlySupport(supported)
    }
}
