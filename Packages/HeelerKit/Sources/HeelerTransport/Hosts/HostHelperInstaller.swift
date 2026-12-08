import Foundation
import HeelerCore

/// What the Helper needs of an SSH connection. Real SSH is `HeelerSSHTransport`;
/// tests script the Host.
package protocol HostHelperHost: Sendable {
    func hostPlatform() async throws -> HostPlatform

    func hostHelperLayout(nonce: @escaping @Sendable () -> String) async throws -> HostHelperLayout

    func runHostHelperScript(_ script: HostHelperScript) async throws -> GitExecResult

    func runHostHelperBinaryScript(_ script: HostHelperBinaryScript, input: Data) async throws -> GitExecResult

    func readHostHelperFile(at path: String, privateDirectory: String) async throws -> Data?

    func replaceHostHelperFile(_ contents: Data, at path: String, privateDirectory: String?) async throws

    func readHostHelperFileUnchecked(at path: String) async throws -> Data?

    func knownHostHelperLayout() async -> HostHelperLayout?

    func usageLimitsOnlySupport() async -> Bool?

    func setUsageLimitsOnlySupport(_ supported: Bool) async
}

package extension HostHelperHost {
    package func runHostHelperBinaryScript(_ script: HostHelperBinaryScript, input: Data) async throws -> GitExecResult {
        throw HostHelperError.unsupportedPlatform
    }

    func readHostHelperFileUnchecked(at path: String) async throws -> Data? {
        nil
    }

    func knownHostHelperLayout() async -> HostHelperLayout? {
        nil
    }

    func usageLimitsOnlySupport() async -> Bool? {
        nil
    }

    func setUsageLimitsOnlySupport(_ supported: Bool) async {}
}

/// An SSH connection that carries Host Helper reads, installs and removals:
/// either a herdr-core Host's or a tmux Host's (ADRs 0033 and 0046).
package protocol HostHelperConnection: Sendable {
    nonisolated var hostServices: any HostServices { get }
    nonisolated var hostHelperHost: any HostHelperHost { get }
    func close() async throws
}

/// What an install is going to write, which the install sheet lists. It is the
/// only description of the install: the installer works from it.
package struct HostHelperInstallPlan: Sendable, Equatable {
    package let layout: HostHelperLayout
    package let replacesHelper: Bool
    package let nodePath: String
    /// Names launchd's domain on a Mac.
    package let uid: String
    /// The tmux Host's stored paths, written into the Helper directory so its
    /// follower and extensions find the server.
    package let tmuxPaths: TmuxPaths?
    package let rexSocket: RexSocket?

    package init(
        reading: HostHelperReading, bundle: HostHelperBundle, tmuxPaths: TmuxPaths? = nil,
        rexSocket: RexSocket? = nil
    ) throws {
        if case .newer(let version) = reading.integrity {
            throw HostHelperError.newerInstalled(version: version)
        }
        guard reading.unsupportedPlatform == nil, let layout = reading.layout else {
            throw HostHelperError.unsupportedPlatform
        }
        guard let nodePath = reading.nodePath else { throw HostHelperError.nodeMissing }
        guard let extensionFolders = reading.probe?.extensionFolders else {
            throw HostHelperError.extensionFoldersUnreadable
        }
        uid = reading.probe?.uid ?? ""
        if layout.manager == .launchd, uid.isEmpty { throw HostHelperError.unreadableHost }
        home = reading.probe?.locations.home ?? ""
        dataHome = reading.probe?.locations.dataHome ?? ""
        self.layout = layout
        self.nodePath = nodePath
        self.tmuxPaths = tmuxPaths
        self.rexSocket = rexSocket.flatMap { $0.isWindowsPipe ? nil : $0 }
        self.extensionFolders = extensionFolders.map(\.path)
        helperFiles = reading.replacesHelper
            ? (bundle.manifest.files.map(\.path) + [HostHelperScript.manifestFileName]) : []
        replacesHelper = reading.replacesHelper
    }

    private let helperFiles: [String]
    private let extensionFolders: [String]
    private let home: String
    private let dataHome: String

    package var tmuxPathsFile: String? {
        guard let tmuxPaths, !dataHome.isEmpty else { return nil }
        return TmuxClaudeCodeHooks.storedPathsFile(dataHome: dataHome, paths: tmuxPaths)
    }

    package var rexSocketFile: String? {
        guard let rexSocket, !rexSocket.isWindowsPipe, !dataHome.isEmpty else { return nil }
        return "\(layout.directory)/rex/socket.json"
    }

    package var extensionFiles: [String] {
        extensionFolders.map { "\($0)/\(HostHelperScript.extensionFileName)" }
    }

    package var outsideFiles: [String] { layout.serviceFiles + extensionFiles }

    package var folderChain: [String] {
        var extra: [String] = []
        if let tmuxPathsFile { extra.append((tmuxPathsFile as NSString).deletingLastPathComponent) }
        if let rexSocketFile { extra.append((rexSocketFile as NSString).deletingLastPathComponent) }
        return layout.folderChain(reaching: extensionFolders + extra)
    }

    package var files: [String] { locations.flatMap(\.paths).sorted() }

    package var locations: [HostHelperFileLocation] {
        let log = layout.manager == .launchd ? [layout.log] : []
        let tmux = tmuxPathsFile.map { [$0] } ?? []
        let rex = rexSocketFile.map { [$0] } ?? []
        let helper = helperFiles.map { "\(layout.app)/\($0)" } + [layout.record] + log + tmux + rex
        let all = [
            HostHelperFileLocation(kind: .helper, paths: helper, home: home),
            HostHelperFileLocation(kind: .service(layout.manager), paths: layout.serviceFiles, home: home),
            HostHelperFileLocation(kind: .extensions, paths: extensionFiles, home: home),
        ]
        return all.filter { !$0.paths.isEmpty }
    }

    package var unitText: String {
        HostHelperUnit.text(nodePath: nodePath, mainPath: layout.main)
    }

    package func launchAgentPropertyList() throws -> Data {
        try HostHelperLaunchAgent.propertyList(nodePath: nodePath, mainPath: layout.main, logPath: layout.log)
    }
}

/// Installs, reads and removes the Host Helper on a Linux or macOS Host (ADR
/// 0033). Every step is one script or one SFTP write through `HostHelperHost`.
package struct HostHelperInstaller: Sendable {
    package let host: any HostHelperHost
    package var nonce: @Sendable () -> String = { UUID().uuidString }
    /// Holds the script a read runs to find the extension folders.
    package var bundle: @Sendable () throws -> HostHelperBundle = { try HostHelperBundle.load() }
    /// The wait between two reads of a LaunchAgent's health.
    package var healthGap: @Sendable () async throws -> Void = { try await Task.sleep(for: HostHelperLaunchAgent.healthGap) }

    /// What Host detail and the install sheet show: the Helper's health as far
    /// as this Host can tell, which on a Mac takes reads over ten seconds apart.
    package func check() async throws -> HostHelperReading {
        try await confirmingHealth(of: try await readLoadingAgent())
    }

    /// One read, after clearing what an install that stopped partway left and
    /// loading a LaunchAgent that a restart of the Mac left out. A failure to do
    /// either reads back as what it is, and nothing here asks twice.
    package func readLoadingAgent() async throws -> HostHelperReading {
        var reading = try await read()
        // Read again only for what a read shows: leftovers in the Helper directory,
        // or the record. A record whose files are all still there stays.
        if reading.leftInterruptedInstall, let layout = reading.layout,
            let said = await tidy(
                layout, record: Self.record(of: reading), quietMinutes: HostHelperScript.quietMinutesBeforeTidying),
            !said.contains(HostHelperScript.busyLine),
            reading.probe?.leftovers == true || said.contains(HostHelperScript.recordRemovedLine)
        {
            reading = try await read()
        }
        guard reading.agentNeedsLoading, let probe = reading.probe, let layout = reading.layout else { return reading }
        _ = try? await run(.launchctl(["bootstrap", HostHelperLaunchAgent.domain(uid: probe.uid), layout.launchAgent]))
        return try await read()
    }

    /// Two reads over ten seconds apart, both `running` with one pid, call a
    /// LaunchAgent running (ADR 0033). A first read caught between two runs says
    /// nothing against the two after it, so a run that has only just begun gets
    /// one more. Anything that dies at start never gets that pair.
    package func confirmingHealth(of reading: HostHelperReading) async throws -> HostHelperReading {
        guard reading.awaitsSecondHealthRead, var probe = reading.probe, var health = probe.health else {
            return reading
        }
        var staysRunning = false
        for _ in 0..<2 {
            try await healthGap()
            let later = try await readLaunchdHealth(uid: probe.uid)
            staysRunning = health.isSameRun(as: later)
            health = later
            if staysRunning || later.activeState != "running" { break }
        }
        if health.launchd != nil { health.launchd?.staysRunning = staysRunning }
        probe.health = health
        return HostHelperReading(probe: probe, bundled: reading.bundled)
    }

    private func readLaunchdHealth(uid: String) async throws -> HostHelperHealth {
        let script = HostHelperScript(.launchdHealth(service: HostHelperLaunchAgent.service(uid: uid)), nonce: nonce())
        let result = try await host.runHostHelperScript(script)
        guard let lines = try? HostHelperProbe.framedLines(stdout: result.stdout, nonce: script.nonce) else {
            throw HostHelperError.unreadableHost
        }
        return HostHelperHealth(launchctlPrint: lines.joined(separator: "\n"), exitStatus: result.exitStatus)
    }

    package func read() async throws -> HostHelperReading {
        if try await host.hostPlatform() == .nativeWindows {
            return HostHelperReading(probe: nil)
        }
        let script = HostHelperScript(.probe, nonce: nonce())
        let result = try await host.runHostHelperScript(script)
        let probe: HostHelperProbe
        do {
            probe = try HostHelperProbe(stdout: result.stdout, nonce: script.nonce)
        } catch {
            throw HostHelperError.unreadableHost
        }
        return HostHelperReading(probe: probe)
    }

    package func install(
        over reading: HostHelperReading? = nil, bundle: HostHelperBundle, tmuxPaths: TmuxPaths? = nil,
        rexSocket: RexSocket? = nil
    ) async throws -> HostHelperReading {
        if let reading {
            if case .newer(let version) = reading.integrity {
                throw HostHelperError.newerInstalled(version: version)
            }
            if reading.unsupportedPlatform != nil {
                throw HostHelperError.unsupportedPlatform
            }
        } else if try await host.hostPlatform() == .nativeWindows {
            throw HostHelperError.unsupportedPlatform
        }
        guard bundle.files[HostHelperScript.extensionPath] != nil else {
            throw HostHelperError.bundleUnavailable
        }
        let archive = try bundle.encodedCompressedArchive()
        let installNonce = nonce()
        let tmuxSocketName = tmuxPaths.map { ($0.socket as NSString).lastPathComponent }
        let tmuxPathsJSON = tmuxPaths.map { String(decoding: TmuxClaudeCodeHooks.storedPaths($0), as: UTF8.self) }
        let rexSocketJSON = rexSocket
            .flatMap { $0.isWindowsPipe ? nil : HostHelperScript.storedRexSocket($0) }
            .map { String(decoding: $0, as: UTF8.self) }
        let header = HostHelperFastInstallHeader(
            nonce: installNonce,
            bundledVersion: bundle.manifest.version,
            hintNodePath: reading?.nodePath,
            tmuxSocketName: tmuxSocketName,
            tmuxPathsJSON: tmuxPathsJSON,
            rexSocketJSON: rexSocketJSON)
        let input = try HostHelperBinaryScript.fastInstallInput(header: header, compressedArchive: archive)
        let script = HostHelperBinaryScript.fastInstall(nonce: installNonce, hintNodePath: reading?.nodePath)
        let result = try await host.runHostHelperBinaryScript(script, input: input)
        let lines: [String]
        do {
            lines = try HostHelperProbe.framedLines(stdout: result.stdout, nonce: script.nonce)
        } catch {
            if result.exitStatus != 0 {
                throw HostHelperError.stepFailed(
                    step: String(localized: "Installing the Host Helper"), detail: Self.detail(of: result))
            }
            throw HostHelperError.unreadableHost
        }
        if let errorLine = lines.first(where: { $0.hasPrefix("fast-error ") }) {
            throw Self.fastInstallError(from: String(errorLine.dropFirst("fast-error ".count)))
        }
        guard result.exitStatus == 0 else {
            throw HostHelperError.stepFailed(
                step: String(localized: "Installing the Host Helper"), detail: Self.detail(of: result))
        }
        let probe: HostHelperProbe
        do {
            probe = try HostHelperProbe(stdout: result.stdout, nonce: script.nonce)
        } catch {
            throw HostHelperError.unreadableHost
        }
        guard bundle.manifest.matches(probe.hashes) else {
            throw HostHelperError.verificationFailed
        }
        return HostHelperReading(probe: probe)
    }

    /// Writes `paths` into an already-installed Helper directory so a Helper set up
    /// for another Host on the same machine, or before `tmux` moved or its socket
    /// changed, follows this Host's server without another install (ADRs 0044 and 0046).
    package func writeTmuxPaths(_ paths: TmuxPaths, over reading: HostHelperReading) async throws {
        guard reading.hasInstalledHelper, let layout = reading.layout,
            let dataHome = reading.probe?.locations.dataHome, !dataHome.isEmpty
        else { return }
        let file = TmuxClaudeCodeHooks.storedPathsFile(dataHome: dataHome, paths: paths)
        let folder = (file as NSString).deletingLastPathComponent
        _ = try await check(
            .makeFolders(layout.folderChain(reaching: [folder]), privateFolder: layout.directory),
            step: String(localized: "Creating the folders"))
        try await write(
            TmuxClaudeCodeHooks.storedPaths(paths), to: file, in: folder,
            step: String(localized: "Writing the stored Tmux paths"))
    }

    package func writeRexSocket(_ socket: RexSocket, over reading: HostHelperReading) async throws {
        guard reading.hasInstalledHelper, !socket.isWindowsPipe, let layout = reading.layout,
            let contents = HostHelperScript.storedRexSocket(socket)
        else { return }
        let folder = "\(layout.directory)/rex"
        let file = "\(folder)/socket.json"
        _ = try await check(
            .makeFolders(layout.folderChain(reaching: [folder]), privateFolder: layout.directory),
            step: String(localized: "Creating the folders"))
        try await write(
            contents, to: file, in: folder,
            step: String(localized: "Writing the stored Rex socket path"))
    }

    /// Stops the service, deletes the recorded files and then the created folders
    /// that are now empty, undoes the harness edits that go with the Helper, and
    /// finally deletes the Helper directory's own files, keeping `tmux/` so
    /// Claude Code's hooks continue to find the stored tmux (ADR 0046).
    /// Linger stays as it is.
    package func remove(
        over reading: HostHelperReading, undoingEdits: @Sendable () async throws -> Void = {}
    ) async throws {
        guard reading.unsupportedPlatform == nil, let probe = reading.probe, let layout = reading.layout else {
            throw HostHelperError.unsupportedPlatform
        }
        let record = Self.record(of: reading)
            // With no record, only the files that are certainly Heeler's.
            ?? HostHelperInstallRecord(
                files: layout.serviceFiles
                    + (probe.extensionFolders ?? []).map { "\($0.path)/\(HostHelperScript.extensionFileName)" },
                folders: [])

        switch layout.manager {
        case .systemd:
            // No user manager means nothing runs, and nothing can be asked to stop.
            if let health = probe.health, health.isLoaded {
                try await systemctl(["disable", "--now", HostHelperScript.unitName], step: String(localized: "Stopping the service"))
            }
            try await check(.removeFiles(record.safeFiles), step: String(localized: "Deleting the files"))
            if probe.health != nil {
                _ = try await run(.systemctl(["daemon-reload"]))
                _ = try await run(.systemctl(["reset-failed", HostHelperScript.unitName]))
            }
        case .launchd:
            guard !probe.uid.isEmpty else { throw HostHelperError.unreadableHost }
            let label = record.launchAgentLabel ?? HostHelperLaunchAgent.label
            try await checkBootOut(
                .bootOutAndRemove(
                    service: "\(HostHelperLaunchAgent.domain(uid: probe.uid))/\(label)",
                    propertyList: layout.launchAgent))
            try await check(.removeFiles(record.safeFiles), step: String(localized: "Deleting the files"))
        }
        let folders = record.safeFolders.sorted(by: Self.deepestFirst)
        try await check(
            .removeEmptyFolders(folders.filter { !layout.holdsDirectory($0) }), step: String(localized: "Deleting the folders"))
        try await undoingEdits()
        try await check(
            .removeTree(layout.directory, keeping: ["tmux"]),
            step: String(localized: "Deleting the Host Helper directory"))
        // Those above the Helper directory only empty once it has gone.
        try await check(
            .removeEmptyFolders(folders.filter { layout.holdsDirectory($0) }), step: String(localized: "Deleting the folders"))
    }

    /// Asks once and never waits for a password: a Host that wants an
    /// administrator refuses here, and the user reads why.
    package func turnOnLinger(over reading: HostHelperReading) async throws {
        guard let probe = reading.probe, probe.manager == .systemd else { throw HostHelperError.unsupportedPlatform }
        let result = try await run(.enableLinger(user: probe.user))
        guard result.exitStatus == 0 else {
            throw HostHelperError.lingerRefused(user: probe.user, detail: Self.detail(of: result))
        }
    }

    @discardableResult
    private func tidy(
        _ layout: HostHelperLayout, record: HostHelperInstallRecord?, quietMinutes: Int?
    ) async -> [String]? {
        let paths = record.map {
            HostHelperScript.RecordedPaths(
                files: $0.safeFiles, folders: ($0.safeFolders + [layout.directory]).sorted(by: Self.deepestFirst))
        }
        let script = HostHelperScript(
            .tidyInterruptedInstall(directory: layout.directory, record: paths, quietMinutes: quietMinutes),
            nonce: nonce())
        guard let result = try? await host.runHostHelperScript(script), result.exitStatus == 0 else { return nil }
        return try? HostHelperProbe.framedLines(stdout: result.stdout, nonce: script.nonce)
    }

    private static func record(of reading: HostHelperReading) -> HostHelperInstallRecord? {
        reading.probe?.record.flatMap { try? JSONDecoder().decode(HostHelperInstallRecord.self, from: $0) }
    }

    private func checkBootOut(_ step: HostHelperScript.Step) async throws {
        let result = try await run(step)
        guard HostHelperLaunchAgent.bootoutDone.contains(result.exitStatus) else {
            throw HostHelperError.stepFailed(step: String(localized: "Stopping the service"), detail: Self.detail(of: result))
        }
    }

    private static let bootstrapRefused: Int32 = 5

    private static func fastInstallError(from text: String) -> HostHelperError {
        let (kind, rest) = splitFirstWord(text)
        switch kind {
        case "unsupported-platform", "no-systemd":
            return .unsupportedPlatform
        case "node-missing", "node-old":
            return .nodeMissing
        case "newer":
            if let version = PluginVersion(rest) {
                return .newerInstalled(version: version)
            }
            return .unreadableHost
        case "verification-failed":
            return .verificationFailed
        case "bootstrap":
            let (codeText, detail) = splitFirstWord(rest)
            var message = detail
            if Int32(codeText) == bootstrapRefused {
                message += String(localized: " launchd answers this for more than one cause, such as another copy already loaded.")
            }
            return .stepFailed(step: String(localized: "Starting the service"), detail: message)
        case "step":
            let (stepKey, detail) = splitFirstWord(rest)
            let stepTitle: String
            switch stepKey {
            case "folders": stepTitle = String(localized: "Creating the folders")
            case "record": stepTitle = String(localized: "Writing the install record")
            case "staging": stepTitle = String(localized: "Preparing the upload")
            case "stop": stepTitle = String(localized: "Stopping the service")
            case "promote": stepTitle = String(localized: "Putting the Host Helper in place")
            case "tmux": stepTitle = String(localized: "Writing the stored Tmux paths")
            case "rex": stepTitle = String(localized: "Writing the stored Rex socket path")
            case "extensions": stepTitle = String(localized: "Placing the Pi and Oh My Pi extensions")
            case "unit": stepTitle = String(localized: "Writing the service unit")
            case "log": stepTitle = String(localized: "Creating the log")
            case "plist": stepTitle = String(localized: "Writing the property list")
            case "reload": stepTitle = String(localized: "Reloading systemd")
            case "enable": stepTitle = String(localized: "Enabling the service")
            case "start": stepTitle = String(localized: "Starting the service")
            default: stepTitle = String(localized: "Installing the Host Helper")
            }
            return .stepFailed(step: stepTitle, detail: detail)
        default:
            return .stepFailed(step: String(localized: "Installing the Host Helper"), detail: text)
        }
    }

    private static func splitFirstWord(_ text: String) -> (String, String) {
        guard let space = text.firstIndex(of: " ") else { return (text, "") }
        return (String(text[..<space]), String(text[text.index(after: space)...]))
    }

    private func systemctl(_ arguments: [String], step: String) async throws {
        try await check(.systemctl(arguments), step: step)
    }

    private func check(_ step: HostHelperScript.Step, step name: String) async throws {
        let result = try await run(step)
        guard result.exitStatus == 0 else {
            throw HostHelperError.stepFailed(step: name, detail: Self.detail(of: result))
        }
    }

    private func run(_ step: HostHelperScript.Step) async throws -> GitExecResult {
        try await host.runHostHelperScript(HostHelperScript(step, nonce: nonce()))
    }

    private func write(_ contents: Data, to path: String, in directory: String?, step: String) async throws {
        do {
            try await host.replaceHostHelperFile(contents, at: path, privateDirectory: directory)
        } catch let error as HostHelperError {
            throw error
        } catch {
            throw HostHelperError.stepFailed(step: step, detail: Self.detail(of: error))
        }
    }

    private static func detail(of result: GitExecResult) -> String {
        String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// In words a person can read. What has none says nothing, not its type's name.
    private static func detail(of error: any Error) -> String {
        switch error {
        case NotificationRegistrationError.writeFailed(let detail): detail
        case let error as TransportError: error.presentation.message
        default: ""
        }
    }

    private static func deepestFirst(_ first: String, _ second: String) -> Bool {
        let depth = { (path: String) in path.split(separator: "/").count }
        return depth(first) == depth(second) ? first < second : depth(first) > depth(second)
    }

    package init(
        host: any HostHelperHost,
        nonce: @escaping @Sendable () -> String = { UUID().uuidString },
        bundle: @escaping @Sendable () throws -> HostHelperBundle = { try HostHelperBundle.load() },
        healthGap: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: HostHelperLaunchAgent.healthGap) }
    ) {
        self.host = host
        self.nonce = nonce
        self.bundle = bundle
        self.healthGap = healthGap
    }
}
