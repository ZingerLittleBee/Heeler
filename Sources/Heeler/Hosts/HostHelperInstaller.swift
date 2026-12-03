import Foundation

/// What the Helper needs of an SSH connection. Real SSH is `HeelerSSHTransport`;
/// tests script the Host.
protocol HostHelperHost: Sendable {
    func hostPlatform() async throws -> HostPlatform

    func hostHelperLayout(nonce: @escaping @Sendable () -> String) async throws -> HostHelperLayout

    /// Runs one step's script in one bounded exec.
    func runHostHelperScript(_ script: HostHelperScript) async throws -> GitExecResult

    /// Reads one file of the Helper's over SFTP, keeping it and its private
    /// directory private to the user; nil when the file does not exist.
    func readHostHelperFile(at path: String, privateDirectory: String) async throws -> Data?

    /// Writes one file over SFTP: a 0600 temporary file renamed into place.
    /// With a `privateDirectory`, that directory is made 0700 first; the unit's
    /// folder is not Heeler's to change, so it passes none.
    func replaceHostHelperFile(_ contents: Data, at path: String, privateDirectory: String?) async throws

    func writeHostHelperStagingFiles(
        _ files: [(relativePath: String, contents: Data)],
        into stagingDirectory: String
    ) async throws
}

extension HostHelperHost {
    func writeHostHelperStagingFiles(
        _ files: [(relativePath: String, contents: Data)],
        into stagingDirectory: String
    ) async throws {
        for file in files {
            try await replaceHostHelperFile(
                file.contents,
                at: "\(stagingDirectory)/\(file.relativePath)",
                privateDirectory: nil)
        }
    }
}

/// An SSH connection that carries Host Helper reads, installs and removals:
/// either a herdr-core Host's or a tmux Host's (ADRs 0033 and 0046).
protocol HostHelperConnection: Sendable {
    nonisolated var hostServices: any HostServices { get }
    nonisolated var hostHelperHost: any HostHelperHost { get }
    func close() async throws
}

/// What an install is going to write, which the install sheet lists. It is the
/// only description of the install: the installer works from it.
struct HostHelperInstallPlan: Sendable, Equatable {
    let layout: HostHelperLayout
    let replacesHelper: Bool
    let nodePath: String
    /// Names launchd's domain on a Mac.
    let uid: String
    /// The tmux Host's stored paths, written into the Helper directory so its
    /// follower and extensions find the server.
    let tmuxPaths: TmuxPaths?
    let rexSocket: RexSocket?

    init(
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

    var tmuxPathsFile: String? {
        guard let tmuxPaths, !dataHome.isEmpty else { return nil }
        return TmuxClaudeCodeHooks.storedPathsFile(dataHome: dataHome, paths: tmuxPaths)
    }

    var rexSocketFile: String? {
        guard let rexSocket, !rexSocket.isWindowsPipe, !dataHome.isEmpty else { return nil }
        return "\(layout.directory)/rex/socket.json"
    }

    var extensionFiles: [String] {
        extensionFolders.map { "\($0)/\(HostHelperScript.extensionFileName)" }
    }

    var outsideFiles: [String] { layout.serviceFiles + extensionFiles }

    var folderChain: [String] {
        var extra: [String] = []
        if let tmuxPathsFile { extra.append((tmuxPathsFile as NSString).deletingLastPathComponent) }
        if let rexSocketFile { extra.append((rexSocketFile as NSString).deletingLastPathComponent) }
        return layout.folderChain(reaching: extensionFolders + extra)
    }

    var files: [String] { locations.flatMap(\.paths).sorted() }

    var locations: [HostHelperFileLocation] {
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

    var unitText: String {
        HostHelperUnit.text(nodePath: nodePath, mainPath: layout.main)
    }

    func launchAgentPropertyList() throws -> Data {
        try HostHelperLaunchAgent.propertyList(nodePath: nodePath, mainPath: layout.main, logPath: layout.log)
    }
}

/// Installs, reads and removes the Host Helper on a Linux or macOS Host (ADR
/// 0033). Every step is one script or one SFTP write through `HostHelperHost`.
struct HostHelperInstaller: Sendable {
    let host: any HostHelperHost
    var nonce: @Sendable () -> String = { UUID().uuidString }
    /// Holds the script a read runs to find the extension folders.
    var bundle: @Sendable () throws -> HostHelperBundle = { try HostHelperBundle.load() }
    /// The wait between two reads of a LaunchAgent's health.
    var healthGap: @Sendable () async throws -> Void = { try await Task.sleep(for: HostHelperLaunchAgent.healthGap) }

    /// What Host detail and the install sheet show: the Helper's health as far
    /// as this Host can tell, which on a Mac takes reads over ten seconds apart.
    func check() async throws -> HostHelperReading {
        try await confirmingHealth(of: try await readLoadingAgent())
    }

    /// One read, after clearing what an install that stopped partway left and
    /// loading a LaunchAgent that a restart of the Mac left out. A failure to do
    /// either reads back as what it is, and nothing here asks twice.
    func readLoadingAgent() async throws -> HostHelperReading {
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
    func confirmingHealth(of reading: HostHelperReading) async throws -> HostHelperReading {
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

    /// One read that changes nothing on the Host.
    func read() async throws -> HostHelperReading {
        if try await host.hostPlatform() == .nativeWindows {
            return HostHelperReading(probe: nil)
        }
        let script = HostHelperScript(.probe, nonce: nonce())
        let result = try await host.runHostHelperScript(script)
        var probe: HostHelperProbe
        do {
            probe = try HostHelperProbe(stdout: result.stdout, nonce: script.nonce)
        } catch {
            throw HostHelperError.unreadableHost
        }
        probe.extensionFolders = await extensionFolders(probe)
        return HostHelperReading(probe: probe)
    }

    /// Asks only a Host that could take an install. Not being able to say
    /// stands in the way of an install, which then says so, but not of a read
    /// or a removal.
    private func extensionFolders(_ probe: HostHelperProbe) async -> [HostHelperProbe.ExtensionFolder]? {
        guard HostHelperReading(probe: probe).unsupportedPlatform == nil, case .found(let node) = probe.node,
            let lister = (try? bundle())?.files[HostHelperScript.extensionFoldersPath]
        else { return nil }
        let script = HostHelperScript(
            .listExtensionFolders(
                node: node, lister: String(decoding: lister, as: UTF8.self), home: probe.locations.home),
            nonce: nonce())
        guard let result = try? await host.runHostHelperScript(script), result.exitStatus == 0 else { return nil }
        return try? HostHelperProbe.parseExtensionFolders(stdout: result.stdout, nonce: script.nonce)
    }

    /// Puts a Helper in place if the Host needs one, then sets up its service
    /// with the Node.js the Host has now, and returns what the Host then reads.
    func install(
        over reading: HostHelperReading, bundle: HostHelperBundle, tmuxPaths: TmuxPaths? = nil,
        rexSocket: RexSocket? = nil
    ) async throws -> HostHelperReading {
        let plan = try HostHelperInstallPlan(
            reading: reading, bundle: bundle, tmuxPaths: tmuxPaths, rexSocket: rexSocket)
        let layout = plan.layout
        guard let extensionText = bundle.files[HostHelperScript.extensionPath] else {
            throw HostHelperError.bundleUnavailable
        }
        let created = try await makeFolders(plan)

        // Written first, so a failure below leaves removal knowing about them.
        // Until it is, nothing else does, so a failure here takes them back.
        let previous = Self.record(of: reading)
        var record = (previous ?? HostHelperInstallRecord(files: [], folders: []))
            // The Helper directory goes as a whole, at the end of a removal,
            // while stored tmux paths under `tmux/` stay for Claude Code's hooks.
            .merged(
                files: plan.outsideFiles,
                folders: created.filter { $0 != layout.directory && !$0.hasPrefix("\(layout.directory)/") })
        if layout.manager == .launchd { record.launchAgentLabel = HostHelperLaunchAgent.label }
        do {
            try await write(
                try Self.encoded(record), to: layout.record, in: layout.directory, step: String(localized: "Writing the install record"))
        } catch {
            await takeBack(created)
            throw error
        }

        if plan.replacesHelper {
            do {
                try await placeHelper(bundle, plan: plan, over: reading)
            } catch {
                // Nothing outside the Helper directory is written yet, so a first
                // install takes back all it made, its record too. A link that has
                // gone cannot, and the next read does it instead.
                if previous == nil, reading.integrity == .absent {
                    await takeBack(created.filter { $0.hasPrefix("\(layout.directory)/") })
                    await tidy(layout, record: record, quietMinutes: nil)
                }
                throw error
            }
        }
        if let tmuxPaths = plan.tmuxPaths, let tmuxPathsFile = plan.tmuxPathsFile {
            let folder = (tmuxPathsFile as NSString).deletingLastPathComponent
            try await write(
                TmuxClaudeCodeHooks.storedPaths(tmuxPaths), to: tmuxPathsFile, in: folder,
                step: String(localized: "Writing the stored Tmux paths"))
        }
        if let rexSocket = plan.rexSocket, let rexSocketFile = plan.rexSocketFile,
            let contents = HostHelperScript.storedRexSocket(rexSocket)
        {
            let folder = (rexSocketFile as NSString).deletingLastPathComponent
            try await write(
                contents, to: rexSocketFile, in: folder,
                step: String(localized: "Writing the stored Rex socket path"))
        }
        for file in plan.extensionFiles {
            try await write(extensionText, to: file, in: nil, step: String(localized: "Placing the Pi and Oh My Pi extensions"))
        }
        switch layout.manager {
        case .systemd:
            try await write(Data(plan.unitText.utf8), to: layout.unit, in: nil, step: String(localized: "Writing the service unit"))
            try await startService()
        case .launchd:
            try await startLaunchAgent(plan)
        }

        let after = try await read()
        if plan.replacesHelper, after.probe.map({ bundle.manifest.matches($0.hashes) }) != true {
            throw HostHelperError.verificationFailed
        }
        return after
    }

    /// Writes `paths` into an already-installed Helper directory so a Helper set up
    /// for another Host on the same machine, or before `tmux` moved or its socket
    /// changed, follows this Host's server without another install (ADRs 0044 and 0046).
    func writeTmuxPaths(_ paths: TmuxPaths, over reading: HostHelperReading) async throws {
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

    func writeRexSocket(_ socket: RexSocket, over reading: HostHelperReading) async throws {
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
    func remove(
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
    func turnOnLinger(over reading: HostHelperReading) async throws {
        guard let probe = reading.probe, probe.manager == .systemd else { throw HostHelperError.unsupportedPlatform }
        let result = try await run(.enableLinger(user: probe.user))
        guard result.exitStatus == 0 else {
            throw HostHelperError.lingerRefused(user: probe.user, detail: Self.detail(of: result))
        }
    }

    /// Every folder this run created, parents first. A failure takes back those
    /// it got to, since no record names them yet.
    private func makeFolders(_ plan: HostHelperInstallPlan) async throws -> [String] {
        let script = HostHelperScript(
            .makeFolders(plan.folderChain, privateFolder: plan.layout.directory), nonce: nonce())
        let result = try await host.runHostHelperScript(script)
        let lines = try? HostHelperProbe.framedLines(stdout: result.stdout, nonce: script.nonce)
        let created = (lines ?? [])
            .filter { $0.hasPrefix("created ") }
            .map { String($0.dropFirst("created ".count)) }
        guard result.exitStatus == 0 else {
            await takeBack(created)
            throw HostHelperError.stepFailed(step: String(localized: "Creating the folders"), detail: Self.detail(of: result))
        }
        guard lines != nil else { throw HostHelperError.unreadableHost }
        return created
    }

    /// Clears what an install that stopped partway left, which until now stayed
    /// until the next install: its staging, half-written files, and with no Helper
    /// in place the record and the folders it made, as `HostHelperScript` words it.
    /// With `quietMinutes`, leaves all of it while any of it is recent, as another
    /// install's still running would be. Returns what the step said, nil when the
    /// Host could not say.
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

    /// Only ever removes what is still empty. A connection that has gone cannot
    /// do even that, and the install's failure is what the user needs to read.
    private func takeBack(_ folders: [String]) async {
        guard !folders.isEmpty else { return }
        _ = try? await run(.removeEmptyFolders(folders.sorted(by: Self.deepestFirst)))
    }

    /// Uploads into a staging directory, checks the manifest there, stops what is
    /// running and renames into place, so a Host never runs a half-written Helper.
    private func placeHelper(
        _ bundle: HostHelperBundle, plan: HostHelperInstallPlan, over reading: HostHelperReading
    ) async throws {
        let layout = plan.layout
        let staging = "\(layout.directory)/\(HostHelperScript.stagingPrefix)\(nonce())"
        try await check(
            .prepareStaging(
                directory: layout.directory, staging: staging,
                folders: bundle.folders.map { "\(staging)/\($0)" }),
            step: String(localized: "Preparing the upload"))
        do {
            var files: [(relativePath: String, contents: Data)] = []
            files.reserveCapacity(bundle.manifest.files.count + 1)
            for file in bundle.manifest.files {
                guard let contents = bundle.files[file.path] else { throw HostHelperError.bundleUnavailable }
                files.append((relativePath: file.path, contents: contents))
            }
            files.append((relativePath: HostHelperScript.manifestFileName, contents: bundle.manifestData))
            try await writeStagingFiles(
                files, into: staging, step: String(localized: "Uploading the Host Helper"))
            let script = HostHelperScript(.hashTree(root: staging), nonce: nonce())
            let result = try await host.runHostHelperScript(script)
            let hashes: [String: String]?
            do {
                hashes = try HostHelperProbe.parseHashes(stdout: result.stdout, nonce: script.nonce)
            } catch {
                throw HostHelperError.unreadableHost
            }
            guard let hashes else { throw HostHelperError.noHashTool }
            guard bundle.manifest.matches(hashes) else { throw HostHelperError.verificationFailed }
            try await stopRunningCopy(plan, over: reading)
        } catch {
            _ = try? await run(.removeTree(staging))
            throw error
        }
        try await check(.promote(staging: staging, app: layout.app), step: String(localized: "Putting the Host Helper in place"))
    }

    /// A process goes on running the code it loaded, and the next read would call
    /// the new files on disk its version. Stopped before they land, whatever cuts
    /// this install short leaves a state with a way out: launchd holding no agent
    /// loads the new code at the next read, and a stopped unit offers Repair.
    private func stopRunningCopy(_ plan: HostHelperInstallPlan, over reading: HostHelperReading) async throws {
        guard reading.probe?.health?.isLoaded == true else { return }
        switch plan.layout.manager {
        case .systemd:
            try await systemctl(["stop", HostHelperScript.unitName], step: String(localized: "Stopping the service"))
        case .launchd:
            try await checkBootOut(.launchctl(["bootout", HostHelperLaunchAgent.service(uid: plan.uid)]))
        }
    }

    private func startService() async throws {
        try await systemctl(["daemon-reload"], step: String(localized: "Reloading systemd"))
        // A unit that failed for good refuses to start until this clears it.
        _ = try await run(.systemctl(["reset-failed", HostHelperScript.unitName]))
        try await systemctl(["enable", HostHelperScript.unitName], step: String(localized: "Enabling the service"))
        try await systemctl(["restart", HostHelperScript.unitName], step: String(localized: "Starting the service"))
    }

    /// The property list with the Node.js the Host has now, and an empty log
    /// that is private from the start and stays so as launchd appends to it.
    /// `bootout` then `bootstrap`, and never `kickstart`, which blocked for minutes
    /// in the VM when the agent could not run (ADR 0033). The `bootout` has nothing
    /// to stop on a first install, and whatever else keeps a copy loaded shows in
    /// the `bootstrap`'s answer.
    private func startLaunchAgent(_ plan: HostHelperInstallPlan) async throws {
        let layout = plan.layout
        try await write(Data(), to: layout.log, in: layout.directory, step: String(localized: "Creating the log"))
        let list: Data
        do {
            list = try plan.launchAgentPropertyList()
        } catch {
            throw HostHelperError.stepFailed(step: String(localized: "Writing the property list"), detail: "\(error)")
        }
        try await write(list, to: layout.launchAgent, in: nil, step: String(localized: "Writing the property list"))
        _ = try await run(.launchctl(["bootout", HostHelperLaunchAgent.service(uid: plan.uid)]))
        let result = try await run(
            .launchctl(["bootstrap", HostHelperLaunchAgent.domain(uid: plan.uid), layout.launchAgent]))
        guard result.exitStatus == 0 else {
            var detail = Self.detail(of: result)
            if result.exitStatus == Self.bootstrapRefused {
                detail += String(localized: " launchd answers this for more than one cause, such as another copy already loaded.")
            }
            throw HostHelperError.stepFailed(step: String(localized: "Starting the service"), detail: detail)
        }
    }

    /// A LaunchAgent already gone is what this asked for. Other answers stop before
    /// anything is replaced or deleted, since launchd would go on restarting an
    /// agent whose files have gone.
    private func checkBootOut(_ step: HostHelperScript.Step) async throws {
        let result = try await run(step)
        guard HostHelperLaunchAgent.bootoutDone.contains(result.exitStatus) else {
            throw HostHelperError.stepFailed(step: String(localized: "Stopping the service"), detail: Self.detail(of: result))
        }
    }

    /// `launchctl bootstrap`'s "Input/output error", which has several causes.
    private static let bootstrapRefused: Int32 = 5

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

    private func writeStagingFiles(
        _ files: [(relativePath: String, contents: Data)],
        into stagingDirectory: String,
        step: String
    ) async throws {
        do {
            try await host.writeHostHelperStagingFiles(files, into: stagingDirectory)
        } catch let error as HostHelperError {
            throw error
        } catch {
            throw HostHelperError.stepFailed(step: step, detail: Self.detail(of: error))
        }
    }

    private static func encoded(_ record: HostHelperInstallRecord) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(record) + Data([0x0A])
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
}
