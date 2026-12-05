import Foundation

/// Notification and Usage files on a herdr-core or tmux Host, rooted at the Host
/// Helper's directory and never at the plugin's configuration directory (ADRs
/// 0033 and 0046). Each file call finds the directory afresh, in one small exec,
/// and a Usage read runs the Helper's own query in one bounded exec.
package struct HostHelperFiles: HostNotificationFiles {
    package enum Target: Sendable, Equatable {
        case coreSession(String)
        case tmuxSocket(String, TmuxPaths?)
        case rex(socketPath: String?)
    }

    package let host: any HostHelperHost
    package var target: Target = .coreSession("")
    package var nonce: @Sendable () -> String = { UUID().uuidString }

    package init(
        host: any HostHelperHost, session: String = "",
        nonce: @escaping @Sendable () -> String = { UUID().uuidString }
    ) {
        self.host = host
        target = .coreSession(session)
        self.nonce = nonce
    }

    package init(
        host: any HostHelperHost, tmuxSocket: String, tmuxPaths: TmuxPaths? = nil,
        nonce: @escaping @Sendable () -> String = { UUID().uuidString }
    ) {
        self.host = host
        target = .tmuxSocket(tmuxSocket, tmuxPaths)
        self.nonce = nonce
    }

    package init(
        host: any HostHelperHost, rexSocket: RexSocket?,
        nonce: @escaping @Sendable () -> String = { UUID().uuidString }
    ) {
        self.host = host
        target = .rex(socketPath: rexSocket.flatMap { $0.isWindowsPipe ? nil : $0.path })
        self.nonce = nonce
    }

    /// The Helper's report for this target. Throws `AgentUsageHostHelperNeed`
    /// when no Helper here can answer.
    package func readUsage(
        timeZone: String, claudeLimits: Bool, codexLimits: Bool = true, agyLimits: Bool = true
    ) async throws -> AgentUsageReport {
        guard AgentUsageProbe.isQueryableTimeZone(timeZone) else {
            throw TransportError.malformedResponse(String(localized: "The Usage query arguments are invalid."))
        }
        let step: HostHelperScript.Step
        switch target {
        case .coreSession(let session):
            step = .usageQuery(
                timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits,
                agyLimits: agyLimits, session: HerdrCoreSessionName.normalized(session))
        case .tmuxSocket(let socket, let paths):
            let normalized = TmuxSocketName.normalized(socket)
            let storedPaths = paths.flatMap {
                $0.serves(socketName: normalized)
                    ? String(decoding: TmuxClaudeCodeHooks.storedPaths($0), as: UTF8.self)
                    : nil
            }
            step = .tmuxUsageQuery(
                timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits,
                agyLimits: agyLimits, socket: normalized, storedPaths: storedPaths)
        case .rex(let socketPath):
            step = .rexUsageQuery(
                timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits,
                agyLimits: agyLimits, socketPath: socketPath)
        }
        let script = HostHelperScript(step, nonce: nonce())
        let result = try await host.runHostHelperScript(script)
        return try AgentUsageProbe.parseHelper(stdout: result.stdout, nonce: script.nonce)
    }

    /// The query is the Helper's own, wherever a plugin would sit.
    package func readAgentUsage(
        timeZone: String, claudeLimits: Bool, codexLimits: Bool = true,
        agyLimits: Bool = true, pluginRoot: String
    ) async throws -> AgentUsageReport {
        try await readUsage(
            timeZone: timeZone, claudeLimits: claudeLimits,
            codexLimits: codexLimits, agyLimits: agyLimits)
    }

    package func readNotificationRegistration() async throws -> Data? {
        try await read(HeelerSSHTransport.notificationRegistrationFileName)
    }

    package func replaceNotificationRegistration(_ contents: Data) async throws {
        try await replace(HeelerSSHTransport.notificationRegistrationFileName, contents)
        if case .tmuxSocket(let socket, let paths?) = target {
            let normalized = TmuxSocketName.normalized(socket)
            if paths.serves(socketName: normalized),
                let file = try? NotificationRegistrationFile.decode(contents),
                file.devices.contains(where: { $0["session"] == .string("tmux/\(normalized)") })
            {
                let stored = String(decoding: TmuxClaudeCodeHooks.storedPaths(paths), as: UTF8.self)
                let script = HostHelperScript(
                    .refreshTmuxPaths(socket: normalized, storedPaths: stored), nonce: nonce())
                _ = try? await host.runHostHelperScript(script)
            }
        }
        if case .rex(let socketPath?) = target,
            let file = try? NotificationRegistrationFile.decode(contents),
            file.devices.contains(where: { $0["session"] == .string("rex") })
        {
            let script = HostHelperScript(.refreshRexSocket(socketPath: socketPath), nonce: nonce())
            _ = try? await host.runHostHelperScript(script)
        }
    }

    package func readNotificationConfig() async throws -> Data? {
        try await read(HeelerSSHTransport.notificationConfigFileName)
    }

    package func replaceNotificationConfig(_ contents: Data) async throws {
        try await replace(HeelerSSHTransport.notificationConfigFileName, contents)
    }

    package func readUsageAccountFile() async throws -> Data? {
        try await read(UsageAccountFile.fileName)
    }

    package func replaceUsageAccountFile(_ contents: Data) async throws {
        try await replace(UsageAccountFile.fileName, contents)
    }

    /// One read of the Helper, without the Node.js run that finds the extension
    /// folders: only an install's list needs those. This is how notifications and
    /// banners come to know a Host, so on a Mac it also loads an agent a restart
    /// left out. It takes no second health read: a user waiting on a switch gets
    /// what launchd says now, and Host detail is where health is settled.
    package func readHostHelper() async throws -> HostHelperReading? {
        try await HostHelperInstaller(
            host: host, nonce: nonce, bundle: { throw HostHelperBundle.LoadError.missing }
        ).readLoadingAgent()
    }

    package func replaceSeenMarks(_ contents: Data, keyID: String) async throws {
        try await replace(HerdrCoreSeenMarkFile.fileName(keyID: keyID), contents)
    }

    package func removeSeenMarks(keyID: String) async throws {
        let path = try await layout().file(named: HerdrCoreSeenMarkFile.fileName(keyID: keyID))
        let result = try await host.runHostHelperScript(HostHelperScript(.removeFiles([path]), nonce: nonce()))
        guard result.exitStatus == 0 else {
            throw NotificationRegistrationError.writeFailed(detail: String(decoding: result.stderr, as: UTF8.self))
        }
    }

    private func read(_ name: String) async throws -> Data? {
        let layout = try await layout()
        return try await host.readHostHelperFile(at: layout.file(named: name), privateDirectory: layout.directory)
    }

    private func replace(_ name: String, _ contents: Data) async throws {
        let layout = try await layout()
        try await host.replaceHostHelperFile(
            contents, at: layout.file(named: name), privateDirectory: layout.directory)
    }

    private func layout() async throws -> HostHelperLayout {
        try await host.hostHelperLayout(nonce: nonce)
    }
}

extension HostHelperHost {
    package func hostHelperLayout(nonce: @escaping @Sendable () -> String) async throws -> HostHelperLayout {
        try await locateHostHelperLayout(nonce: nonce())
    }

    package func locateHostHelperLayout(nonce: String) async throws -> HostHelperLayout {
        let script = HostHelperScript(.locate, nonce: nonce)
        let result = try await runHostHelperScript(script)
        do {
            let lines = try HostHelperProbe.framedLines(stdout: result.stdout, nonce: script.nonce)
            return HostHelperLayout(locations: try HostHelperProbe.parseLocations(lines))
        } catch {
            throw HostHelperError.unreadableHost
        }
    }
}

/// A core Host as Usage's Account changes see it: the Helper's Account file, and
/// the Host's own file services for checking and browsing directories.
package struct HostHelperUsageHost: HostServices, HostNotificationFiles {
    package let services: any HostServices
    package let files: any HostNotificationFiles

    package func fileStatus(atPath path: String) async throws -> RemoteFileStatus? {
        try await services.fileStatus(atPath: path)
    }

    package func listFiles(_ request: RemoteFileListingRequest) async throws -> RemoteFileListing? {
        try await services.listFiles(request)
    }

    package func hostHomeDirectory() async throws -> String {
        try await services.hostHomeDirectory()
    }

    package func readUsageAccountFile() async throws -> Data? {
        try await files.readUsageAccountFile()
    }

    package func replaceUsageAccountFile(_ contents: Data) async throws {
        try await files.replaceUsageAccountFile(contents)
    }

    package init(
        services: any HostServices,
        files: any HostNotificationFiles
    ) {
        self.services = services
        self.files = files
    }
}
