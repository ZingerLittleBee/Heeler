import CryptoKit
import Foundation

import HeelerCore
import HeelerChatCore
import HeelerTransport
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif
#if canImport(HeelerChatCoreTestSupport)
import HeelerChatCoreTestSupport
#endif

/// A Linux Host, or with `macOS` a Mac, for the Host Helper, without SSH or a
/// shell: an in-memory file tree and a scripted systemd or launchd. It acts on
/// each script's step, as the real scripts do in
/// `scripts/test-host-helper-scripts.py`, and keeps every script's text and every
/// file write, in order, for tests to read.
package actor ScriptedHelperHost: HostHelperHost {
    package struct File: Equatable, Sendable {
        package var contents: Data
        package var mode: UInt32

        package init(
            contents: Data,
            mode: UInt32
        ) {
            self.contents = contents
            self.mode = mode
        }
    }

    package struct Failure: Error, Equatable { package init() {} }
    package static let home = "/home/me"
    package static let helperDirectory = "/home/me/.local/share/heeler/host-helper"
    package static let unit = "/home/me/.config/systemd/user/heeler-host-helper.service"
    package static let unitLink = "/home/me/.config/systemd/user/default.target.wants/heeler-host-helper.service"
    package static let node = "/home/me/.volta/tools/node/22.1.0/bin/node"

    package static let macHome = "/Users/me"
    package static let macHelperDirectory = "/Users/me/Library/Application Support/heeler/host-helper"
    package static let launchAgent = "/Users/me/Library/LaunchAgents/dev.bybee.heeler.host-helper.plist"
    package static let macDomain = "user/501"
    package static let macService = "user/501/dev.bybee.heeler.host-helper"

    /// launchd holds the agent.
    package var agentLoaded = false
    /// What the next reads of `launchctl print` answer, as real outputs. Past
    /// these, a loaded agent reads as running under `agentPid`.
    package var launchctlPrints: [String] = []
    package var agentPid = 1116
    /// `bootstrap` answers this, as launchd does for a copy another domain holds.
    package var bootstrapRefusal: (status: Int32, message: String)?
    /// `bootout` answers this, whatever launchd holds.
    package var bootoutRefusal: (status: Int32, message: String)?
    /// Runs once, right after a `bootout` that stopped the agent, as another
    /// connection reading the Helper at that moment would.
    package var afterBootout: (@Sendable () async -> Void)?
    /// The manifest of the Helper the service last started, which stays as it was
    /// until something starts it again. Nil while the service is stopped.
    package private(set) var runningCode: Data?

    package var platform = HostPlatform.posix
    package var kernel = "Linux"
    package var hasSystemd = true
    package var node = HostHelperProbe.Node.found(path: ScriptedHelperHost.node)
    package var lingerOn = true
    /// Whether anything answers at the user bus.
    package var userManagerReachable = true
    package var activeState = "inactive"
    package var result = "success"
    package var restarts = 0
    /// What `systemctl` prints when told to act and refusing it.
    package var systemctlFailure: String?
    /// Refuses `enable-linger` with this message.
    package var lingerRefusal: String?
    /// Corrupts this file of an upload as it lands, as a bad link might.
    package var corruptUploadNamed: String?
    package var failUploadsNamed: String?
    /// What a failed upload throws.
    package var uploadError: any Error = Failure()
    /// The folder `mkdir` refuses, and what it says, as when a file has its name.
    package var folderRefusal: (folder: String, message: String)?
    /// A Host with neither `sha256sum` nor `shasum`.
    package var hashToolMissing = false
    /// What an install writes reads as written within the quiet minutes, as
    /// another install's still running would.
    package var installWritesAreRecent = false
    /// The write of the file of this name leaves its temporary file and the link
    /// goes, as a dropped SSH forward did mid-upload (hc-lab, 2026-11-03). Every
    /// step, read and write then fails until `restoreLink()`.
    package var dropsLinkAtUploadNamed: String?
    package private(set) var linkDown = false
    package static let droppedLink = TransportError.sshUnreachable(detail: "The SSH connection is no longer reusable.")
    /// Fails the Node.js run that finds the extension folders, with this message.
    package var extensionFoldersFailure: String?

    /// The Node.js the service names has gone. Setting the service up again with
    /// the Host's current Node.js clears it.
    package var serviceNodeGone = false
    /// The Node.js a session's record names has gone, which only the Helper's next
    /// connection to that session's core rewrites. Meanwhile the service's own
    /// Node.js, unless ``serviceNodeGone``, runs the query.
    package var recordNodeGone = false

    /// What the Helper's Usage query prints, per session or tmux socket.
    private var usageAnswers: [String: Data] = [:]
    private var tmuxUsageAnswers: [String: Data] = [:]
    private var customHome: String?

    package private(set) var files: [String: File] = [:]
    package private(set) var folders: [String: UInt32] = [:]
    /// Every step, in order.
    package private(set) var steps: [HostHelperScript.Step] = []
    /// Every script's text, in order.
    package private(set) var scripts: [String] = []
    /// Every file write, in order, with what directory it kept private.
    package private(set) var writes: [(path: String, privateDirectory: String?)] = []
    package private(set) var reads: [String] = []
    /// Steps and writes as one list, for order checks.
    package private(set) var journal: [String] = []

    package init() {
        for folder in ["/home", Self.home] { folders[folder] = 0o755 }
    }

    package init(home: String, kernel: String) {
        customHome = home
        self.kernel = kernel
        if kernel == "Darwin" {
            node = .found(path: "/opt/homebrew/bin/node")
        }
        let initialFolder = kernel == "Darwin" ? "\(home)/Library/Application Support" : home
        var current = ""
        for component in initialFolder.split(separator: "/") {
            current += "/\(component)"
            folders[current] = 0o755
        }
    }

    /// A Mac with Application Support and no LaunchAgents folder yet.
    package static func macOS() async -> ScriptedHelperHost {
        let host = ScriptedHelperHost()
        await host.becomeMac()
        return host
    }

    private func becomeMac() {
        kernel = "Darwin"
        node = .found(path: "/opt/homebrew/bin/node")
        folders = [:]
        seedFolder("\(Self.macHome)/Library/Application Support")
    }

    private var isMac: Bool { kernel == "Darwin" }
    private var homeDirectory: String { customHome ?? (isMac ? Self.macHome : Self.home) }
    private var helperDirectory: String {
        isMac
            ? "\(homeDirectory)/Library/Application Support/heeler/host-helper"
            : "\(homeDirectory)/.local/share/heeler/host-helper"
    }
    private var unitPath: String { "\(homeDirectory)/.config/systemd/user/heeler-host-helper.service" }
    private var unitLinkPath: String {
        "\(homeDirectory)/.config/systemd/user/default.target.wants/heeler-host-helper.service"
    }
    private var launchAgentPath: String { "\(homeDirectory)/Library/LaunchAgents/dev.bybee.heeler.host-helper.plist" }

    package func configure(_ change: @Sendable (isolated ScriptedHelperHost) -> Void) {
        change(self)
    }

    package func clearLog() {
        steps = []
        scripts = []
        writes = []
        reads = []
        journal = []
    }

    package func removeFile(_ path: String) {
        files[path] = nil
    }

    /// The folder and everything in it, as someone deleting it by hand.
    package func removeFolder(_ path: String) {
        removeTree(path)
    }

    /// A new connection, once the Host can be reached again.
    package func restoreLink() {
        linkDown = false
    }

    package func seedFolder(_ path: String, mode: UInt32 = 0o755) {
        var current = ""
        for component in path.split(separator: "/") {
            current += "/\(component)"
            if folders[current] == nil { folders[current] = mode }
        }
    }

    package func seedFile(_ path: String, _ contents: Data, mode: UInt32 = 0o600) {
        seedFolder((path as NSString).deletingLastPathComponent)
        files[path] = File(contents: contents, mode: mode)
    }

    /// The files a Usage read looks for in an installed Helper.
    package func installApp(usage: Bool = true) {
        seedFile("\(helperDirectory)/app/main.js", Data())
        if usage { seedFile("\(helperDirectory)/app/usage-query.js", Data()) }
    }

    /// What the Helper has for a session once it has recorded its core.
    package func seedUsage(_ report: Data, session: String) {
        seedFile("\(helperDirectory)/sessions/\(session)/runtime-node", Data((Self.node + "\n").utf8))
        usageAnswers[session] = report
    }

    /// What the Helper has for a tmux socket once it has recorded its server.
    package func seedTmuxUsage(_ report: Data, socket: String) {
        seedFile("\(helperDirectory)/tmux/\(socket)/runtime-node", Data((Self.node + "\n").utf8))
        tmuxUsageAnswers[socket] = report
    }

    /// Everything under a folder, for tests of what an install left.
    package func filePaths() -> Set<String> { Set(files.keys) }

    package func hostPlatform() async throws -> HostPlatform { platform }

    // MARK: What a harness edit asks of the same files

    package func readHostFile(_ range: RemoteFileRange) -> RemoteFileSlice {
        guard let file = files[range.path]?.contents else { return RemoteFileSlice(data: Data(), length: nil) }
        let start = min(Int(range.offset), file.count)
        return RemoteFileSlice(
            data: file[start..<min(start + range.maxBytes, file.count)], length: UInt64(file.count))
    }

    package func replaceHostText(path: String, expected: Data?, contents: Data?) throws {
        guard files[path]?.contents == expected else { throw HostTextFileError.changedSinceRead }
        journal.append("\(contents == nil ? "removeText" : "writeText") \(path)")
        files[path] = contents.map { File(contents: $0, mode: files[path]?.mode ?? 0o600) }
    }

    package func createFolder(_ path: String) {
        journal.append("makeFolder \(path)")
        seedFolder(path)
    }

    package func removeFolderIfEmpty(_ path: String) {
        journal.append("removeFolder \(path)")
        guard !files.keys.contains(where: { $0.hasPrefix("\(path)/") }) else { return }
        folders[path] = nil
    }

    package func readHostHelperFile(at path: String, privateDirectory: String) async throws -> Data? {
        reads.append(path)
        journal.append("read \(path)")
        if linkDown { throw Self.droppedLink }
        guard folders[privateDirectory] != nil else { throw Failure() }
        return files[path]?.contents
    }

    package func replaceHostHelperFile(_ contents: Data, at path: String, privateDirectory: String?) async throws {
        writes.append((path, privateDirectory))
        journal.append("write \(path)")
        if linkDown { throw Self.droppedLink }
        let name = (path as NSString).lastPathComponent
        if name == failUploadsNamed { throw uploadError }
        guard folders[(path as NSString).deletingLastPathComponent] != nil else { throw Failure() }
        if name == dropsLinkAtUploadNamed {
            files["\(path)\(HostHelperScript.temporarySuffix)0f1e2d3c"] = File(contents: Data(), mode: 0o600)
            linkDown = true
            throw NotificationRegistrationError.writeFailed(
                detail: "The incomplete temporary file could not be removed safely.")
        }
        if let privateDirectory { folders[privateDirectory] = 0o700 }
        files[path] = File(
            contents: name == corruptUploadNamed ? Data("corrupt".utf8) : contents, mode: 0o600)
    }

    package func runHostHelperScript(_ script: HostHelperScript) async throws -> GitExecResult {
        steps.append(script.step)
        scripts.append(script.text)
        journal.append(Self.describe(script.step))
        if linkDown { throw Self.droppedLink }
        var lines: [String] = []
        var status: Int32 = 0
        var stderr = ""
        switch script.step {
        case .probe:
            lines = probeLines()
        case .locate:
            lines = locationLines()
        case .listExtensionFolders(_, _, let home):
            if let extensionFoldersFailure {
                status = 1
                stderr = extensionFoldersFailure
            } else {
                lines = [extensionFoldersLine(home: home)]
            }
        case .makeFolders(let chain, let privateFolder):
            for folder in chain where folders[folder] == nil {
                if let folderRefusal, folderRefusal.folder == folder {
                    status = 1
                    stderr = folderRefusal.message
                    break
                }
                folders[folder] = 0o700
                lines.append("created \(folder)")
            }
            if status == 0 { folders[privateFolder] = 0o700 }
        case .prepareStaging(let directory, let staging, let subfolders):
            for path in Array(files.keys) + Array(folders.keys)
            where path.hasPrefix("\(directory)/staging-") || path.hasPrefix("\(directory)/app.old-") {
                files[path] = nil
                folders[path] = nil
            }
            for folder in [staging] + subfolders {
                var current = staging
                folders[staging] = 0o700
                for component in folder.dropFirst(staging.count).split(separator: "/") {
                    current += "/\(component)"
                    folders[current] = 0o700
                }
            }
        case .hashTree(let root):
            lines = hashLines(root: root)
        case .promote(let staging, let app):
            removeTree(app)
            move(staging, to: app)
        case .systemctl(let arguments):
            if let failure = systemctlFailure, arguments.first != "reset-failed" {
                status = 1
                stderr = failure
            } else {
                applySystemctl(arguments)
            }
        case .launchctl(let arguments):
            let answer = applyLaunchctl(arguments)
            lines = answer.lines
            status = answer.status
            stderr = answer.stderr
        case .launchdHealth:
            let read = printAnswer()
            if read.status == 0 {
                lines = Self.ownFields(ofPrint: read.text)
            } else {
                status = read.status
                stderr = read.text
            }
        case .bootOutAndRemove(let service, let propertyList):
            let answer = applyLaunchctl(["bootout", service])
            lines = answer.lines
            status = answer.status
            stderr = answer.stderr
            if HostHelperLaunchAgent.bootoutDone.contains(status) { files[propertyList] = nil }
        case .enableLinger:
            if let lingerRefusal {
                status = 1
                stderr = lingerRefusal
            } else {
                lingerOn = true
            }
        case .removeFiles(let paths):
            for path in paths { files[path] = nil }
        case .removeEmptyFolders(let paths):
            for path in paths where isEmpty(path) { folders[path] = nil }
        case .removeTree(let path, let keeping):
            removeTree(path, keeping: keeping)
        case .tidyInterruptedInstall(let directory, let record, let quietMinutes):
            lines = tidy(directory: directory, record: record, waitsForQuiet: quietMinutes != nil)
        case .usageQuery(_, _, _, _, let session):
            lines = ["__HEELER_USAGE_BEGIN_\(script.nonce)", usageBody(session: session), "__HEELER_USAGE_END_\(script.nonce):0"]
        case .tmuxUsageQuery(_, _, _, _, let socket, let storedPaths):
            lines = [
                "__HEELER_USAGE_BEGIN_\(script.nonce)",
                tmuxUsageBody(socket: socket, storedPaths: storedPaths),
                "__HEELER_USAGE_END_\(script.nonce):0",
            ]
        case .refreshTmuxPaths(let socket, let storedPaths):
            refreshTmuxPaths(socket: socket, storedPaths: storedPaths)
        case .rexUsageQuery(_, _, _, _, let socketPath):
            lines = [
                "__HEELER_USAGE_BEGIN_\(script.nonce)",
                rexUsageBody(socketPath: socketPath),
                "__HEELER_USAGE_END_\(script.nonce):0",
            ]
        case .refreshRexSocket(let socketPath):
            refreshRexSocket(socketPath: socketPath)
        }
        if let afterBootout, isStoppedByBootout(script.step) {
            self.afterBootout = nil
            await afterBootout()
        }
        let framed = (["\(script.nonce) begin"] + lines + ["\(script.nonce) end"]).joined(separator: "\n") + "\n"
        return GitExecResult(stdout: Data(framed.utf8), stderr: Data(stderr.utf8), exitStatus: status)
    }

    package func runHostHelperBinaryScript(_ script: HostHelperBinaryScript, input: Data) async throws -> GitExecResult {
        scripts.append(script.command)
        journal.append("fastInstall")
        if linkDown { throw Self.droppedLink }
        func frame(_ lines: [String], _ status: Int32 = 0, _ stderr: String = "") -> GitExecResult {
            let framed = (["\(script.nonce) begin"] + lines + ["\(script.nonce) end"]).joined(separator: "\n") + "\n"
            return GitExecResult(stdout: Data(framed.utf8), stderr: Data(stderr.utf8), exitStatus: status)
        }
        guard kernel == "Darwin" || kernel == "Linux" else {
            return frame(["fast-error unsupported-platform \(kernel)"], 0, "")
        }
        if kernel == "Linux", !hasSystemd {
            return frame(["fast-error no-systemd"], 0, "")
        }
        let nodePath: String
        switch node {
        case .found(let path):
            nodePath = path
        case .tooOld(let version):
            return frame(["fast-error node-old \(version)"], 0, "")
        case .missing:
            return frame(["fast-error node-missing"], 0, "")
        }
        guard input.count >= 4 else {
            return frame(["fast-error step staging truncated header"], 0, "")
        }
        let headerLength = Int(
            (UInt32(input[input.startIndex]) << 24)
                | (UInt32(input[input.startIndex + 1]) << 16)
                | (UInt32(input[input.startIndex + 2]) << 8)
                | UInt32(input[input.startIndex + 3]))
        guard input.count >= 4 + headerLength else {
            return frame(["fast-error step staging truncated payload"], 0, "")
        }
        let headerStart = input.index(input.startIndex, offsetBy: 4)
        let headerEnd = input.index(headerStart, offsetBy: headerLength)
        guard let header = try? JSONDecoder().decode(HostHelperFastInstallHeader.self, from: input[headerStart..<headerEnd]),
            let entries = PackedResourceArchive.unpackZlib(Data(input[headerEnd...])),
            let bundledVersion = PluginVersion(header.bundledVersion),
            let bundledManifestData = entries[HostHelperScript.manifestFileName],
            let bundledManifest = try? JSONDecoder().decode(HostHelperManifest.self, from: bundledManifestData),
            let extensionBytes = entries[HostHelperScript.extensionPath]
        else {
            return frame(["fast-error step staging corrupt archive"], 0, "")
        }

        let directory = helperDirectory
        let appDir = "\(directory)/app"
        let recordFile = "\(directory)/\(HostHelperScript.recordFileName)"
        let readyFile = "\(directory)/ready.json"
        let logFile = "\(directory)/\(HostHelperLaunchAgent.logFileName)"
        let appExisted = folders[appDir] != nil || files.keys.contains { $0.hasPrefix(appDir + "/") }
        let previousRecord = files[recordFile].flatMap { try? JSONDecoder().decode(HostHelperInstallRecord.self, from: $0.contents) }
        if let existingManifestData = files["\(appDir)/\(HostHelperScript.manifestFileName)"]?.contents,
            let existingManifest = try? JSONDecoder().decode(HostHelperManifest.self, from: existingManifestData),
            let installedVersion = PluginVersion(existingManifest.version),
            installedVersion > bundledVersion
        {
            return frame(["fast-error newer \(existingManifest.version)"], 0, "")
        }

        var replacesHelper = true
        if let existingManifestData = files["\(appDir)/\(HostHelperScript.manifestFileName)"]?.contents,
            let existingManifest = try? JSONDecoder().decode(HostHelperManifest.self, from: existingManifestData),
            let installedVersion = PluginVersion(existingManifest.version),
            installedVersion == bundledVersion,
            bundledManifest.matches(hashMap(root: appDir))
        {
            replacesHelper = false
        }

        let extensionFolders = extensionFolderPaths(home: homeDirectory)
        let extensionFiles = extensionFolders.map { "\($0)/\(HostHelperScript.extensionFileName)" }
        let tmuxPathsFile: String? = if let socketName = header.tmuxSocketName, header.tmuxPathsJSON != nil {
            "\(directory)/tmux/\(socketName)/paths.json"
        } else {
            nil
        }
        let rexSocketFile: String? = header.rexSocketJSON != nil ? "\(directory)/rex/socket.json" : nil

        let serviceDir = isMac
            ? "\(homeDirectory)/Library/LaunchAgents"
            : "\(homeDirectory)/.config/systemd/user/default.target.wants"
        var deepestTargets = [directory, serviceDir] + extensionFolders
        if let tmuxPathsFile { deepestTargets.append((tmuxPathsFile as NSString).deletingLastPathComponent) }
        if let rexSocketFile { deepestTargets.append((rexSocketFile as NSString).deletingLastPathComponent) }
        var chain: [String] = []
        var seenChain: Set<String> = []
        for target in deepestTargets {
            var current = ""
            for component in target.split(separator: "/") {
                current += "/\(component)"
                if seenChain.insert(current).inserted {
                    chain.append(current)
                }
            }
        }

        func takeBack(_ dirs: [String]) {
            let ordered = dirs.sorted { first, second in
                let d1 = first.split(separator: "/").count
                let d2 = second.split(separator: "/").count
                return d1 == d2 ? first < second : d1 > d2
            }
            for dir in ordered where isEmpty(dir) {
                folders[dir] = nil
            }
        }

        var createdFolders: [String] = []
        for dir in chain where folders[dir] == nil {
            if let folderRefusal, folderRefusal.folder == dir {
                takeBack(createdFolders)
                return frame(["fast-error step folders \(folderRefusal.message)"], 0, "")
            }
            folders[dir] = 0o700
            createdFolders.append(dir)
        }
        folders[directory] = 0o700

        let serviceFiles = isMac ? [launchAgentPath] : [unitPath, unitLinkPath]
        let outsideFiles = serviceFiles + extensionFiles
        let outsideCreated = createdFolders.filter { $0 != directory && !$0.hasPrefix(directory + "/") }
        let mergedRecord = HostHelperInstallRecord(
            files: Array(Set((previousRecord?.files ?? []) + outsideFiles)).sorted(),
            folders: Array(Set((previousRecord?.folders ?? []) + outsideCreated)).sorted(),
            launchAgentLabel: isMac ? HostHelperLaunchAgent.label : previousRecord?.launchAgentLabel)
        guard let recordData = try? JSONEncoder().encode(mergedRecord) else {
            takeBack(createdFolders)
            return frame(["fast-error step record encode failed"], 0, "")
        }
        if failUploadsNamed == HostHelperScript.recordFileName {
            takeBack(createdFolders)
            let detail = Self.errorDetail(uploadError)
            return frame([detail.isEmpty ? "fast-error step record" : "fast-error step record \(detail)"], 0, "")
        }
        writes.append((recordFile, directory))
        journal.append("write \(recordFile)")
        files[recordFile] = File(contents: recordData, mode: 0o600)

        func rollbackFirstInstall() {
            if previousRecord == nil && !appExisted {
                takeBack(createdFolders.filter { $0.hasPrefix(directory + "/") })
                let tmuxFolder = "\(directory)/tmux"
                let hasRemaining = (Array(files.keys) + Array(folders.keys)).contains {
                    $0.hasPrefix(directory + "/") && $0 != recordFile && $0 != tmuxFolder && !$0.hasPrefix(tmuxFolder + "/")
                }
                if !hasRemaining && folders[appDir] == nil {
                    files[recordFile] = nil
                    takeBack(createdFolders + [directory])
                }
            }
        }

        let isLoaded = isMac ? agentLoaded : files[unitPath] != nil
        var stoppedAlready = false

        if replacesHelper {
            for path in Array(files.keys) + Array(folders.keys)
            where path.hasPrefix("\(directory)/staging-") || path.hasPrefix("\(directory)/app.old-") {
                files[path] = nil
                folders[path] = nil
            }
            let stagingDir = "\(directory)/staging-\(header.nonce)"
            folders[stagingDir] = 0o700
            for rel in entries.keys.sorted() {
                guard let data = entries[rel] else { continue }
                let dest = "\(stagingDir)/\(rel)"
                var current = stagingDir
                for component in ((rel as NSString).deletingLastPathComponent).split(separator: "/") {
                    current += "/\(component)"
                    folders[current] = 0o700
                }
                let name = (rel as NSString).lastPathComponent
                if name == dropsLinkAtUploadNamed {
                    files["\(dest)\(HostHelperScript.temporarySuffix)0f1e2d3c"] = File(contents: Data(), mode: 0o600)
                    linkDown = true
                    throw HostHelperError.stepFailed(
                        step: String(localized: "Installing the Host Helper"),
                        detail: "The incomplete temporary file could not be removed safely.")
                }
                if name == failUploadsNamed {
                    removeTree(stagingDir)
                    rollbackFirstInstall()
                    let detail = Self.errorDetail(uploadError)
                    return frame([detail.isEmpty ? "fast-error step staging" : "fast-error step staging \(detail)"], 0, "")
                }
                writes.append((dest, nil))
                journal.append("write \(dest)")
                files[dest] = File(
                    contents: name == corruptUploadNamed ? Data("corrupt".utf8) : data,
                    mode: 0o600)
            }
            journal.append("hashTree")
            let stagedHashes = hashMap(root: stagingDir)
            if !bundledManifest.matches(stagedHashes) {
                removeTree(stagingDir)
                rollbackFirstInstall()
                return frame(["fast-error verification-failed"], 0, "")
            }
            if isLoaded {
                if isMac {
                    journal.append("launchctl bootout \(Self.macService)")
                    let bo = applyLaunchctl(["bootout", Self.macService])
                    if !HostHelperLaunchAgent.bootoutDone.contains(bo.status) {
                        removeTree(stagingDir)
                        rollbackFirstInstall()
                        return frame(["fast-error step stop \(bo.stderr)"], 0, "")
                    }
                    stoppedAlready = true
                } else {
                    journal.append("systemctl stop \(HostHelperScript.unitName)")
                    if let failure = systemctlFailure {
                        removeTree(stagingDir)
                        rollbackFirstInstall()
                        return frame(["fast-error step stop \(failure)"], 0, "")
                    }
                    applySystemctl(["stop", HostHelperScript.unitName])
                }
            }
            journal.append("promote")
            removeTree(appDir)
            move(stagingDir, to: appDir)
        }

        if let tmuxPathsFile, let tmuxJSON = header.tmuxPathsJSON {
            let folder = (tmuxPathsFile as NSString).deletingLastPathComponent
            folders[folder] = 0o700
            let data = Data(tmuxJSON.utf8)
            if files[tmuxPathsFile]?.contents != data {
                writes.append((tmuxPathsFile, folder))
                journal.append("write \(tmuxPathsFile)")
                files[tmuxPathsFile] = File(contents: data, mode: 0o600)
            }
        }
        if let rexSocketFile, let rexJSON = header.rexSocketJSON {
            let folder = (rexSocketFile as NSString).deletingLastPathComponent
            folders[folder] = 0o700
            let data = Data(rexJSON.utf8)
            if files[rexSocketFile]?.contents != data {
                writes.append((rexSocketFile, folder))
                journal.append("write \(rexSocketFile)")
                files[rexSocketFile] = File(contents: data, mode: 0o600)
            }
        }
        for extFile in extensionFiles {
            if files[extFile]?.contents != extensionBytes {
                writes.append((extFile, nil))
                journal.append("write \(extFile)")
                files[extFile] = File(contents: extensionBytes, mode: 0o600)
            }
        }
        files[readyFile] = nil

        if isMac {
            if !stoppedAlready && isLoaded {
                journal.append("launchctl bootout \(Self.macService)")
                _ = applyLaunchctl(["bootout", Self.macService])
                stoppedAlready = true
            }
            writes.append((logFile, directory))
            journal.append("write \(logFile)")
            files[logFile] = File(contents: Data(), mode: 0o600)
            if failUploadsNamed == HostHelperLaunchAgent.fileName {
                let detail = Self.errorDetail(uploadError)
                return frame([detail.isEmpty ? "fast-error step plist" : "fast-error step plist \(detail)"], 0, "")
            }
            guard let plistData = try? HostHelperLaunchAgent.propertyList(
                nodePath: nodePath, mainPath: "\(appDir)/main.js", logPath: logFile)
            else {
                return frame(["fast-error step plist encode failed"], 0, "")
            }
            if files[launchAgentPath]?.contents != plistData {
                writes.append((launchAgentPath, nil))
                journal.append("write \(launchAgentPath)")
                files[launchAgentPath] = File(contents: plistData, mode: 0o600)
            }
            journal.append("launchctl bootstrap \(Self.macDomain) \(launchAgentPath)")
            let bs = applyLaunchctl(["bootstrap", Self.macDomain, launchAgentPath])
            if bs.status != 0 {
                return frame(["fast-error bootstrap \(bs.status) \(bs.stderr)"], 0, "")
            }
            let ready = agentLoaded && launchctlPrints.isEmpty
            return frame(probeLines(includeLaunchdReady: ready, ignoreHashToolMissing: true), 0, "")
        } else {
            if failUploadsNamed == HostHelperScript.unitName {
                let detail = Self.errorDetail(uploadError)
                return frame([detail.isEmpty ? "fast-error step unit" : "fast-error step unit \(detail)"], 0, "")
            }
            let unitData = Data(HostHelperUnit.text(nodePath: nodePath, mainPath: "\(appDir)/main.js").utf8)
            let unitChanged = files[unitPath]?.contents != unitData
            if unitChanged {
                writes.append((unitPath, nil))
                journal.append("write \(unitPath)")
                files[unitPath] = File(contents: unitData, mode: 0o600)
            }
            if unitChanged || !isLoaded {
                journal.append("systemctl daemon-reload")
                if let failure = systemctlFailure {
                    return frame(["fast-error step reload \(failure)"], 0, "")
                }
                applySystemctl(["daemon-reload"])
            }
            journal.append("systemctl reset-failed \(HostHelperScript.unitName)")
            applySystemctl(["reset-failed", HostHelperScript.unitName])
            if files[unitLinkPath] == nil {
                journal.append("systemctl enable \(HostHelperScript.unitName)")
                if let failure = systemctlFailure {
                    return frame(["fast-error step enable \(failure)"], 0, "")
                }
                applySystemctl(["enable", HostHelperScript.unitName])
            }
            journal.append("systemctl restart \(HostHelperScript.unitName)")
            if let failure = systemctlFailure {
                return frame(["fast-error step start \(failure)"], 0, "")
            }
            applySystemctl(["restart", HostHelperScript.unitName])
            return frame(probeLines(includeLaunchdReady: false, ignoreHashToolMissing: true), 0, "")
        }
    }

    private func hashMap(root: String) -> [String: String] {
        var result: [String: String] = [:]
        for path in files.keys where path.hasPrefix(root + "/") && path != "\(root)/manifest.json" {
            guard let file = files[path] else { continue }
            let sum = SHA256.hash(data: file.contents).map { String(format: "%02x", $0) }.joined()
            result[String(path.dropFirst(root.count + 1))] = sum
        }
        return result
    }

    private static func errorDetail(_ error: any Error) -> String {
        switch error {
        case NotificationRegistrationError.writeFailed(let detail): detail
        case let error as TransportError: error.presentation.message
        default: ""
        }
    }

    private func isStoppedByBootout(_ step: HostHelperScript.Step) -> Bool {
        switch step {
        case .launchctl(let arguments): arguments.first == "bootout" && !agentLoaded
        case .bootOutAndRemove: !agentLoaded
        default: false
        }
    }

    /// Acts as the Usage script does: it checks the Helper's files, makes the
    /// session's folder, and has no report without the record's Node.js path.
    private func usageBody(session: String) -> String {
        let directory = helperDirectory
        guard files["\(directory)/app/main.js"] != nil else { return "helper-absent" }
        guard files["\(directory)/app/usage-query.js"] != nil else { return "helper-outdated" }
        folders["\(directory)/sessions"] = 0o700
        folders["\(directory)/sessions/\(session)"] = 0o700
        let missing = #"{"version":1,"runtime":"missing"}"#
        if recordNodeGone, files["\(directory)/sessions/\(session)/runtime-node"] != nil, serviceNodeGone {
            return "helper-node-gone"
        }
        guard files["\(directory)/sessions/\(session)/runtime-node"] != nil, let report = usageAnswers[session]
        else { return missing }
        return String(decoding: report, as: UTF8.self)
    }

    private func tmuxUsageBody(socket: String, storedPaths: String?) -> String {
        let directory = helperDirectory
        guard files["\(directory)/app/main.js"] != nil else { return "helper-absent" }
        guard files["\(directory)/app/usage-query.js"] != nil else { return "helper-outdated" }
        if let storedPaths, !storedPaths.isEmpty {
            storeTmuxPaths(storedPaths, socket: socket)
        }
        let missing = #"{"version":1,"runtime":"missing"}"#
        if recordNodeGone, files["\(directory)/tmux/\(socket)/runtime-node"] != nil {
            return serviceNodeGone ? "helper-node-gone" : missing
        }
        guard files["\(directory)/tmux/\(socket)/runtime-node"] != nil, let report = tmuxUsageAnswers[socket]
        else { return missing }
        return String(decoding: report, as: UTF8.self)
    }

    private func refreshTmuxPaths(socket: String, storedPaths: String) {
        let directory = helperDirectory
        let pathsFile = "\(directory)/tmux/\(socket)/paths.json"
        guard files["\(directory)/app/main.js"] != nil || files[pathsFile] != nil else { return }
        storeTmuxPaths(storedPaths, socket: socket)
    }

    private func storeTmuxPaths(_ storedPaths: String, socket: String) {
        let directory = helperDirectory
        folders[directory] = 0o700
        folders["\(directory)/tmux"] = 0o700
        folders["\(directory)/tmux/\(socket)"] = 0o700
        let normalized = storedPaths.trimmingCharacters(in: .newlines) + "\n"
        files["\(directory)/tmux/\(socket)/paths.json"] = File(contents: Data(normalized.utf8), mode: 0o600)
    }

    private func rexUsageBody(socketPath: String?) -> String {
        let directory = helperDirectory
        guard files["\(directory)/app/main.js"] != nil else { return "helper-absent" }
        guard files["\(directory)/app/usage-query.js"] != nil,
            files["\(directory)/app/rex/follower.js"] != nil
        else { return "helper-outdated" }
        folders[directory] = 0o700
        folders["\(directory)/rex"] = 0o700
        if let socketPath, !socketPath.isEmpty {
            storeRexSocket(socketPath)
        }
        let missing = #"{"version":1,"runtime":"missing"}"#
        if recordNodeGone, files["\(directory)/rex/runtime-node"] != nil {
            return serviceNodeGone ? "helper-node-gone" : missing
        }
        guard files["\(directory)/rex/runtime-node"] != nil, let report = usageAnswers["rex"]
        else { return missing }
        return String(decoding: report, as: UTF8.self)
    }

    private func refreshRexSocket(socketPath: String) {
        let directory = helperDirectory
        guard files["\(directory)/app/main.js"] != nil else { return }
        storeRexSocket(socketPath)
    }

    private func storeRexSocket(_ socketPath: String) {
        guard let socket = RexSocket(path: socketPath),
            let contents = HostHelperScript.storedRexSocket(socket)
        else { return }
        let directory = helperDirectory
        folders[directory] = 0o700
        folders["\(directory)/rex"] = 0o700
        files["\(directory)/rex/socket.json"] = File(contents: contents, mode: 0o600)
    }

    /// As the real script does, but with no clock: `installWritesAreRecent` stands
    /// for anything of an install written within the quiet minutes.
    private func tidy(directory: String, record: HostHelperScript.RecordedPaths?, waitsForQuiet: Bool) -> [String] {
        guard folders[directory] != nil else { return [] }
        if waitsForQuiet, installWritesAreRecent { return [HostHelperScript.busyLine] }
        let isLeftover = { (path: String) in
            Self.leftoverPrefixes(in: directory).contains { path.hasPrefix($0) }
                || (record?.files ?? []).contains { path.hasPrefix($0 + HostHelperScript.temporarySuffix) }
        }
        for path in Array(files.keys) where isLeftover(path) { files[path] = nil }
        for path in Array(folders.keys) where isLeftover(path) { folders[path] = nil }
        let recordPath = "\(directory)/\(HostHelperScript.recordFileName)"
        let tmuxFolder = "\(directory)/tmux"
        guard let record, files[recordPath] != nil, folders["\(directory)/app"] == nil,
            !record.files.contains(where: { files[$0] != nil }),
            !(Array(files.keys) + Array(folders.keys)).contains(where: {
                $0.hasPrefix(directory + "/") && $0 != recordPath && $0 != tmuxFolder && !$0.hasPrefix(tmuxFolder + "/")
            })
        else { return [] }
        files[recordPath] = nil
        for folder in record.folders where isEmpty(folder) { folders[folder] = nil }
        return [HostHelperScript.recordRemovedLine]
    }

    private static func leftoverPrefixes(in directory: String) -> [String] {
        [
            "\(directory)/\(HostHelperScript.stagingPrefix)", "\(directory)/app.old-",
            "\(directory)/\(HostHelperScript.recordFileName)\(HostHelperScript.temporarySuffix)",
        ]
    }

    private func isEmpty(_ folder: String) -> Bool {
        !(files.keys.contains { $0.hasPrefix(folder + "/") } || folders.keys.contains { $0.hasPrefix(folder + "/") })
    }

    private func removeTree(_ path: String, keeping: [String] = []) {
        if keeping.isEmpty {
            for key in Array(files.keys) where key == path || key.hasPrefix(path + "/") { files[key] = nil }
            for key in Array(folders.keys) where key == path || key.hasPrefix(path + "/") { folders[key] = nil }
            return
        }
        let kept = keeping.map { "\(path)/\($0)" }
        let isKept = { (key: String) in kept.contains { key == $0 || key.hasPrefix($0 + "/") } }
        for key in Array(files.keys) where (key == path || key.hasPrefix(path + "/")) && !isKept(key) {
            files[key] = nil
        }
        for key in Array(folders.keys) where key.hasPrefix(path + "/") && !isKept(key) {
            folders[key] = nil
        }
        if isEmpty(path) { folders[path] = nil }
    }

    private func move(_ source: String, to target: String) {
        for (key, value) in files where key.hasPrefix(source + "/") {
            files[key] = nil
            files[target + key.dropFirst(source.count)] = value
        }
        for (key, value) in folders where key == source || key.hasPrefix(source + "/") {
            folders[key] = nil
            folders[target + key.dropFirst(source.count)] = value
        }
    }

    private func applySystemctl(_ arguments: [String]) {
        switch arguments.first {
        case "enable":
            files[unitLinkPath] = File(contents: Data(), mode: 0o777)
        case "disable":
            files[unitLinkPath] = nil
            if arguments.contains("--now") {
                activeState = "inactive"
                runningCode = nil
            }
        case "stop":
            activeState = "inactive"
            runningCode = nil
        case "restart":
            activeState = "active"
            result = "success"
            runningCode = files["\(helperDirectory)/app/manifest.json"]?.contents
            serviceNodeGone = false
        default:
            break
        }
    }

    /// launchd's answers, by the spike's records (`docs/agents/herdr-compatibility.md`).
    private func applyLaunchctl(_ arguments: [String]) -> (lines: [String], status: Int32, stderr: String) {
        switch arguments.first {
        case "bootstrap":
            if let bootstrapRefusal { return ([], bootstrapRefusal.status, bootstrapRefusal.message) }
            guard arguments.count == 3, arguments[1] == Self.macDomain, let list = files[arguments[2]]?.contents,
                let agent = try? PropertyListSerialization.propertyList(from: list, format: nil) as? [String: Any],
                agent["LimitLoadToSessionType"] as? String == "Background"
            else { return ([], 5, "Bootstrap failed: 5: Input/output error") }
            agentLoaded = true
            runningCode = files["\(helperDirectory)/app/manifest.json"]?.contents
            serviceNodeGone = false
            return ([], 0, "")
        case "bootout":
            if let bootoutRefusal { return ([], bootoutRefusal.status, bootoutRefusal.message) }
            guard agentLoaded, arguments.count == 2, arguments[1] == Self.macService else {
                return ([], 3, "Boot-out failed: 3: No such process")
            }
            agentLoaded = false
            runningCode = nil
            return ([], 0, "")
        default:
            return ([], 64, "Unrecognized subcommand")
        }
    }

    /// The script leaves a nested dictionary's values on the Host.
    private static func ownFields(ofPrint text: String) -> [String] {
        text.components(separatedBy: "\n").filter { !$0.hasPrefix("\t\t") }
    }

    private func printAnswer() -> (text: String, status: Int32) {
        if !launchctlPrints.isEmpty { return (launchctlPrints.removeFirst(), 0) }
        guard agentLoaded else {
            return ("Bad request.\nCould not find service", HostHelperHealth.launchctlNotLoadedStatus)
        }
        return ("\(Self.macService) = {\n\tstate = running\n\truns = 1\n\tpid = \(agentPid)\n\tlast exit code = (never exited)\n}", 0)
    }

    private func extensionFolderPaths(home: String) -> [String] {
        let profiles = "\(home)/.omp/profiles"
        let names = folders.keys
            .filter { ($0 as NSString).deletingLastPathComponent == profiles }
            .map { ($0 as NSString).lastPathComponent }
            .filter { name in
                name != "default" && !name.hasSuffix(".") && name.count <= 64
                    && name.first.map { $0.isASCII && ($0.isLowercase || $0.isNumber) } == true
                    && name.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") }
            }
            .sorted()
        return ["\(home)/.pi/agent/extensions", "\(home)/.omp/agent/extensions"]
            + names.map { "\(profiles)/\($0)/agent/extensions" }
    }

    /// What `extensions/extension-folders.js` prints, whose own tests are Node's.
    private func extensionFoldersLine(home: String) -> String {
        let paths = extensionFolderPaths(home: home)
        let entries = paths.map { path in
            let installed = files["\(path)/\(HostHelperScript.extensionFileName)"] != nil
            return "{\"path\":\"\(path)\",\"installed\":\(installed)}"
        }
        return "{\"folders\":[\(entries.joined(separator: ","))]}"
    }

    private func locationLines() -> [String] {
        let data = isMac ? "Library/Application Support" : ".local/share"
        return ["home \(homeDirectory)", "data \(homeDirectory)/\(data)", "config \(homeDirectory)/.config"]
    }

    private func hashLines(root: String, ignoreHashToolMissing: Bool = false) -> [String] {
        if hashToolMissing && !ignoreHashToolMissing { return ["hash-tool-missing"] }
        return files.keys.filter { $0.hasPrefix(root + "/") && $0 != "\(root)/manifest.json" }.sorted().compactMap { path in
            guard let file = files[path] else { return nil }
            let sum = SHA256.hash(data: file.contents).map { String(format: "%02x", $0) }.joined()
            return "hash \(sum) \(path.dropFirst(root.count + 1))"
        }
    }

    private func probeLines(includeLaunchdReady: Bool = false, ignoreHashToolMissing: Bool = false) -> [String] {
        var lines = ["kernel \(kernel)", "user me"] + locationLines()
        switch node {
        case .found(let path): lines.append("node \(path)")
        case .tooOld(let version): lines.append("node-old \(version)")
        case .missing: lines.append("node-missing")
        }
        if isMac {
            lines.append("uid 501")
            if files[launchAgentPath] != nil { lines.append("launch-agent-file") }
            let read = printAnswer()
            lines.append("launchd-exit \(read.status)")
            lines += Self.ownFields(ofPrint: read.text).map { "launchd \($0)" }
            if includeLaunchdReady { lines.append("launchd-ready 1") }
        } else if !hasSystemd {
            lines += ["linger \(lingerOn ? "yes" : "no")", "no-systemd"]
        } else if !userManagerReachable {
            lines += ["linger \(lingerOn ? "yes" : "no")", "unit-unreachable"]
        } else {
            let loaded = files[unitPath] != nil
            lines += [
                "linger \(lingerOn ? "yes" : "no")",
                "unit LoadState=\(loaded ? "loaded" : "not-found")", "unit ActiveState=\(activeState)",
                "unit Result=\(result)", "unit NRestarts=\(restarts)",
            ]
        }
        if serviceNodeGone { lines.append("helper-node-gone") }
        let directory = helperDirectory
        if let record = files["\(directory)/installed.json"] { lines.append("record \(Self.hex(record.contents))") }
        if let ready = files["\(directory)/ready.json"] {
            let text = String(decoding: ready.contents, as: UTF8.self)
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
            lines.append("ready \(text)")
        }
        let prefixes = Self.leftoverPrefixes(in: directory)
        if (Array(files.keys) + Array(folders.keys)).contains(where: { path in prefixes.contains { path.hasPrefix($0) } }) {
            lines.append(HostHelperScript.leftoverLine)
        }
        let app = "\(directory)/app"
        if folders[app] != nil {
            lines.append("app-present")
            if let manifest = files["\(app)/manifest.json"] { lines.append("manifest \(Self.hex(manifest.contents))") }
            lines += hashLines(root: app, ignoreHashToolMissing: ignoreHashToolMissing)
        }
        if extensionFoldersFailure == nil {
            for folder in extensionFolderPaths(home: homeDirectory) {
                let installed = files["\(folder)/\(HostHelperScript.extensionFileName)"] != nil ? "1" : "0"
                lines.append("ext \(installed) \(folder)")
            }
        }
        return lines
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private static func describe(_ step: HostHelperScript.Step) -> String {
        switch step {
        case .probe: "probe"
        case .locate: "locate"
        case .listExtensionFolders: "listExtensionFolders"
        case .makeFolders: "makeFolders"
        case .prepareStaging: "prepareStaging"
        case .hashTree: "hashTree"
        case .promote: "promote"
        case .systemctl(let arguments): "systemctl \(arguments.joined(separator: " "))"
        case .launchctl(let arguments): "launchctl \(arguments.joined(separator: " "))"
        case .launchdHealth(let service): "launchctl print \(service)"
        case .bootOutAndRemove(let service, _): "launchctl bootout \(service)"
        case .enableLinger: "enableLinger"
        case .removeFiles(let paths): "removeFiles \(paths.joined(separator: " "))"
        case .removeEmptyFolders(let paths): "removeEmptyFolders \(paths.joined(separator: " "))"
        case .removeTree(let path, _): "removeTree \(path)"
        case .tidyInterruptedInstall(_, _, let quietMinutes): quietMinutes == nil ? "tidy" : "tidy when quiet"
        case .usageQuery(_, _, _, _, let session): "usageQuery \(session)"
        case .tmuxUsageQuery(_, _, _, _, let socket, _): "tmuxUsageQuery \(socket)"
        case .refreshTmuxPaths(let socket, _): "refreshTmuxPaths \(socket)"
        case .rexUsageQuery: "rexUsageQuery"
        case .refreshRexSocket: "refreshRexSocket"
        }
    }
}

/// A small Helper for install tests, with real hashes in its manifest.
package enum HostHelperFixture {
    package static func bundle(
        version: String = "\(HostHelperCompatibility.bundled)", extraFiles: [String: Data] = [:]
    ) -> HostHelperBundle {
        let files = extraFiles.merging([
            "main.js": Data("console.log('main')\n".utf8),
            "package.json": Data("{\"type\":\"module\"}\n".utf8),
            HostHelperScript.extensionPath: Data("export default function () {}\n".utf8),
            HostHelperScript.extensionFoldersPath: Data("console.log('{}')\n".utf8),
            "shared/delivery/push.js": Data("export const push = 1;\n".utf8),
            "version.json": Data("{\"version\":\"\(version)\"}\n".utf8),
        ]) { $1 }
        let manifest = HostHelperManifest(
            version: version,
            files: files.keys.sorted().map { path in
                HostHelperManifest.File(
                    path: path,
                    sha256: SHA256.hash(data: files[path] ?? Data()).map { String(format: "%02x", $0) }.joined())
            })
        return HostHelperBundle(
            manifest: manifest, manifestData: (try? JSONEncoder().encode(manifest)) ?? Data(), files: files)
    }
}
