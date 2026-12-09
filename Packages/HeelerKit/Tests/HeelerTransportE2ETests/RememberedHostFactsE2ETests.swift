import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerTransport
import HeelerCoreTestSupport
import HeelerTransportTestSupport

/// The app closes a Host's connection once it has been in the background for
/// a while, so every return pays for a fresh connection. What an earlier
/// connection learned about the Host spares the next one its remote commands,
/// but only for as long as the Host still agrees.
@Suite("Remembered Host facts")
struct RememberedHostFactsE2ETests {
    @Test("a reconnect reaches a home-relative socket without probing HOME again")
    func reconnectReusesRememberedHome() async throws {
        let environment = try #require(HeelerSSHTransportBehaviorEnvironment.current)
        let probePath = environment.countFilePath + ".home-remembered-\(UUID().uuidString)"
        var settings = environment.directSettings(socket: .defaultSession)
        settings.sessionListCommand = environment.removeFileThenSessionListCommand(probePath)
        settings.homeCommand = environment.countingHomeCommand(probePath)
        settings.agentDiscoveryCommand = environment.countAssertionCommand(probePath, expected: 1)
        settings.rememberedFacts = RememberedHostFacts()

        let first = try await HeelerSSHTransportBehaviorE2ETests.connectTransport(settings: settings)
        _ = try await first.listSessions()
        #expect(try await first.ping().protocolVersion == 17)
        try await first.close()

        let second = try await HeelerSSHTransportBehaviorE2ETests.connectTransport(settings: settings)
        defer { Task { try? await second.close() } }
        #expect(try await second.ping().protocolVersion == 17)
        // Exactly one HOME probe across both connections.
        #expect(try await second.availableAgentKinds() == [.codex])
    }

    @Test("a remembered home that no longer holds the socket is read again, and the request still answers")
    func staleRememberedHomeIsReadAgain() async throws {
        let environment = try #require(HeelerSSHTransportBehaviorEnvironment.current)
        let probePath = environment.countFilePath + ".home-stale-\(UUID().uuidString)"
        var settings = environment.directSettings(socket: .defaultSession)
        settings.sessionListCommand = environment.removeFileThenSessionListCommand(probePath)
        settings.homeCommand = environment.countingHomeCommand(probePath)
        settings.agentDiscoveryCommand = environment.countAssertionCommand(probePath, expected: 1)
        let facts = RememberedHostFacts(home: "/nonexistent/heeler-moved-home")
        settings.rememberedFacts = facts

        let transport = try await HeelerSSHTransportBehaviorE2ETests.connectTransport(settings: settings)
        defer { Task { try? await transport.close() } }
        _ = try await transport.listSessions()
        #expect(try await transport.ping().protocolVersion == 17)
        #expect(facts.home == environment.homePath)
        #expect(try await transport.availableAgentKinds() == [.codex])
    }

    /// A wake at the old path would start a herdr server under the wrong
    /// home, so the home is read again first.
    @Test("a remembered home whose old socket refuses is read again before anything wakes there")
    func staleRememberedHomeNeverWakesTheOldPath() async throws {
        let environment = try #require(HeelerSSHTransportBehaviorEnvironment.current)
        let probePath = environment.countFilePath + ".home-refused-\(UUID().uuidString)"
        let movedHome = "\(environment.homePath)/.heeler-ci/moved-\(UUID().uuidString.prefix(8))"
        let staleSocket = "\(movedHome)/.config/herdr/herdr.sock"
        let quotedDirectory = try #require(RemoteShellPath.quotedAbsolute("\(movedHome)/.config/herdr"))
        let quotedProbe = try #require(RemoteShellPath.quotedAbsolute(probePath))
        let quotedMarker = try #require(RemoteShellPath.quotedAbsolute(staleSocket + ".woke"))
        var settings = environment.directSettings(socket: .defaultSession)
        settings.sessionListCommand =
            "/bin/sh -c 'mkdir -p \"$1\" && rm -f \"$2\"' prepare \(quotedDirectory) \(quotedProbe); "
            + environment.resetStaleSocketCommand(staleSocket)
        settings.homeCommand = environment.countingHomeCommand(probePath)
        settings.wakeCommand = "printf x >> \"$HERDR_SOCKET_PATH.woke\""
        settings.agentDiscoveryCommand =
            "/bin/sh -c '[ \"$(wc -c < \"$1\")\" -eq 1 ] && [ ! -e \"$2\" ] && "
            + "printf \"__HEELER_AGENT_KIND__=codex\\n\"' count \(quotedProbe) \(quotedMarker)"
        settings.rememberedFacts = RememberedHostFacts(home: movedHome)

        let transport = try await HeelerSSHTransportBehaviorE2ETests.connectTransport(settings: settings)
        defer { Task { try? await transport.close() } }
        _ = try await transport.listSessions()
        #expect(try await transport.ping().protocolVersion == 17)
        // One HOME probe, and no wake at the old path.
        #expect(try await transport.availableAgentKinds() == [.codex])
    }

    /// A reconnect pings and subscribes at once; both meet the stale path and
    /// must recover together rather than one of them failing the connect.
    @Test("a concurrent ping and Events subscribe recover from a stale home with one probe")
    func concurrentRequestsRecoverFromStaleHomeTogether() async throws {
        let environment = try #require(HeelerSSHTransportBehaviorEnvironment.current)
        let probePath = environment.countFilePath + ".home-concurrent-\(UUID().uuidString)"
        var settings = environment.directSettings(socket: .defaultSession)
        settings.sessionListCommand = environment.removeFileThenSessionListCommand(probePath)
        settings.homeCommand = environment.countingHomeCommand(probePath)
        settings.agentDiscoveryCommand = environment.countAssertionCommand(probePath, expected: 1)
        settings.rememberedFacts = RememberedHostFacts(home: "/nonexistent/heeler-moved-home")

        let transport = try await HeelerSSHTransportBehaviorE2ETests.connectTransport(settings: settings)
        defer { Task { try? await transport.close() } }
        _ = try await transport.listSessions()
        async let pinged = transport.ping()
        async let subscribed = transport.subscribeToEvents([.global(.paneCreated)])
        #expect(try await pinged.protocolVersion == 17)
        let stream = try await subscribed
        await stream.end()
        #expect(try await transport.availableAgentKinds() == [.codex])
    }

    /// Only the herdr socket can confirm a remembered home: Chat, the
    /// directory browser and the Host Helper read the Host's own answer until
    /// the socket has answered under it.
    @Test("a remembered home is not handed to other readers before the socket confirms it")
    func unconfirmedRememberedHomeStaysWithTheSocket() async throws {
        let environment = try #require(HeelerSSHTransportBehaviorEnvironment.current)
        var settings = environment.directSettings(socket: .defaultSession)
        settings.rememberedFacts = RememberedHostFacts(home: "/nonexistent/heeler-moved-home")

        let transport = try await HeelerSSHTransportBehaviorE2ETests.connectTransport(settings: settings)
        defer { Task { try? await transport.close() } }
        #expect(try await transport.remoteHomeDirectory() == environment.homePath)
    }

    @Test("once the socket answers under a remembered home, other readers use it without probing")
    func confirmedRememberedHomeSparesOtherReaders() async throws {
        let environment = try #require(HeelerSSHTransportBehaviorEnvironment.current)
        let probePath = environment.countFilePath + ".home-confirmed-\(UUID().uuidString)"
        let quotedProbe = try #require(RemoteShellPath.quotedAbsolute(probePath))
        var settings = environment.directSettings(socket: .defaultSession)
        settings.sessionListCommand =
            "/bin/sh -c ': > \"$1\"; printf \"{\\\"sessions\\\":[]}\\n\"' reset \(quotedProbe)"
        settings.homeCommand = environment.countingHomeCommand(probePath)
        settings.agentDiscoveryCommand = environment.countAssertionCommand(probePath, expected: 0)
        settings.rememberedFacts = RememberedHostFacts(home: environment.homePath)

        let transport = try await HeelerSSHTransportBehaviorE2ETests.connectTransport(settings: settings)
        defer { Task { try? await transport.close() } }
        _ = try await transport.listSessions()
        #expect(try await transport.ping().protocolVersion == 17)
        #expect(try await transport.remoteHomeDirectory() == environment.homePath)
        #expect(try await transport.availableAgentKinds() == [.codex])
    }

    /// An absolute socket answers whatever HOME is, so its answer says
    /// nothing about a remembered home.
    @Test("an absolute socket that answers does not confirm a remembered home")
    func absoluteSocketNeverConfirmsRememberedHome() async throws {
        let environment = try #require(HeelerSSHTransportBehaviorEnvironment.current)
        var settings = environment.directSettings()
        settings.rememberedFacts = RememberedHostFacts(home: "/nonexistent/heeler-moved-home")

        let transport = try await HeelerSSHTransportBehaviorE2ETests.connectTransport(settings: settings)
        defer { Task { try? await transport.close() } }
        #expect(try await transport.ping().protocolVersion == 17)
        #expect(try await transport.remoteHomeDirectory() == environment.homePath)
    }

    /// The plugin list still runs on every connection: it is the check that
    /// the plugin is installed and enabled. The config-dir probe always runs
    /// too, since only herdr knows where the directory is now, but for the
    /// plugin id an earlier connection found it starts beside the list
    /// instead of after it.
    @Test("a reconnect asks for the config dir beside the plugin list", E2ENotificationFilesTrait())
    func reconnectAsksForConfigDirectoryBesideThePluginList() async throws {
        let environment = try #require(HeelerSSHTransportBehaviorEnvironment.current)
        let logPath = environment.countFilePath + ".plugin-order-\(UUID().uuidString)"
        let directory = "\(environment.homePath)/.heeler-ci/plugin-config-\(UUID().uuidString.prefix(8))"
        var settings = try Self.pluginSettings(
            environment: environment, logPath: logPath, directory: directory, pluginID: "heeler",
            listSeconds: 1)
        let quotedLog = try #require(RemoteShellPath.quotedAbsolute(logPath))
        // The second connection asked for the dir before the list ended, in
        // either order with the list's start: its last three lines are those
        // three, ending with `listed`.
        settings.agentDiscoveryCommand =
            "/bin/sh -c '[ \"$(tail -n 1 \"$1\")\" = listed ] && "
            + "[ \"$(tail -n 3 \"$1\" | sort | tr \"\\n\" \" \")\" = \"dir list listed \" ] && "
            + "printf \"__HEELER_AGENT_KIND__=codex\\n\"' order \(quotedLog)"
        settings.rememberedFacts = RememberedHostFacts()

        let first = try await HeelerSSHTransportBehaviorE2ETests.connectTransport(settings: settings)
        _ = try await first.listSessions()
        #expect(try await first.readSidebarLayout() == nil)
        try await first.close()

        let second = try await HeelerSSHTransportBehaviorE2ETests.connectTransport(settings: settings)
        defer { Task { try? await second.close() } }
        let contents = Data(#"{"v":1}"#.utf8)
        try await second.replaceUsageAccountFile(contents)
        #expect(
            try await second.readRemoteFileForTesting(at: "\(directory)/\(UsageAccountFile.fileName)")
                == contents)
        #expect(try await second.availableAgentKinds() == [.codex])
    }

    /// The same plugin id under the same home can still move: a changed
    /// `XDG_CONFIG_HOME`, or a launcher pointed at another config home.
    @Test("a config dir that moved under the same plugin id and home is followed", E2ENotificationFilesTrait())
    func movedConfigDirectoryIsFollowed() async throws {
        let environment = try #require(HeelerSSHTransportBehaviorEnvironment.current)
        let logPath = environment.countFilePath + ".plugin-moved-\(UUID().uuidString)"
        let base = "\(environment.homePath)/.heeler-ci/plugin-moved-\(UUID().uuidString.prefix(8))"
        let pointer = base + ".current"
        let quotedPointer = try #require(RemoteShellPath.quotedAbsolute(pointer))
        let quotedLog = try #require(RemoteShellPath.quotedAbsolute(logPath))
        var settings = environment.directSettings()
        settings.sessionListCommand = environment.removeFileThenSessionListCommand(logPath)
        settings.pluginListCommand = Self.pluginList("heeler")
        // The directory herdr names is whatever the pointer file says now.
        settings.notificationConfigDirCommand =
            "/bin/sh -c 'printf \"dir\\n\" >> \"$1\"; d=$(cat \"$2\"); umask 077; mkdir -p \"$d\" || exit 1; "
            + "printf \"__HEELER_PLUGIN_CONFIG_DIR__=%s\\n\" \"$d\"' notify \(quotedLog) \(quotedPointer)"
        settings.rememberedFacts = RememberedHostFacts()
        let contents = Data(#"{"v":1}"#.utf8)

        let first = try await HeelerSSHTransportBehaviorE2ETests.connectTransport(settings: settings)
        let quotedOld = try #require(RemoteShellPath.quotedAbsolute(base + "/old"))
        _ = try await first.runGitScript(Data("printf %s \(quotedOld) > \(quotedPointer)\n".utf8))
        try await first.replaceUsageAccountFile(contents)
        try await first.close()

        let second = try await HeelerSSHTransportBehaviorE2ETests.connectTransport(settings: settings)
        defer { Task { try? await second.close() } }
        let quotedNew = try #require(RemoteShellPath.quotedAbsolute(base + "/new"))
        _ = try await second.runGitScript(Data("printf %s \(quotedNew) > \(quotedPointer)\n".utf8))
        try await second.replaceUsageAccountFile(contents)
        #expect(
            try await second.readRemoteFileForTesting(at: "\(base)/new/\(UsageAccountFile.fileName)")
                == contents)
    }

    @Test("a plugin now installed under another id gets that plugin's config dir", E2ENotificationFilesTrait())
    func changedPluginIDGetsItsOwnConfigDirectory() async throws {
        let environment = try #require(HeelerSSHTransportBehaviorEnvironment.current)
        let base = "\(environment.homePath)/.heeler-ci/plugin-id-\(UUID().uuidString.prefix(8))"
        var settings = environment.directSettings()
        settings.pluginListCommand = Self.pluginList("heeler")
        settings.notificationConfigDirCommand =
            "/bin/sh -c 'umask 077; mkdir -p \"$1\" || exit 1; "
            + "printf \"__HEELER_PLUGIN_CONFIG_DIR__=%s\\n\" \"$1\"' notify "
            + (try #require(RemoteShellPath.quotedAbsolute(
                "\(base)/\(SSHTransportSettings.notificationPluginIDToken)")))
        let facts = RememberedHostFacts()
        facts.remember(pluginID: "herdr-mobile.pairing")
        settings.rememberedFacts = facts
        let contents = Data(#"{"v":1}"#.utf8)

        let transport = try await HeelerSSHTransportBehaviorE2ETests.connectTransport(settings: settings)
        defer { Task { try? await transport.close() } }
        try await transport.replaceUsageAccountFile(contents)
        #expect(
            try await transport.readRemoteFileForTesting(at: "\(base)/heeler/\(UsageAccountFile.fileName)")
                == contents)
        #expect(facts.pluginID == "heeler")
    }

    /// After the user disables or removes the plugin, a later connection
    /// must not keep asking for the old plugin's config dir beside the list.
    @Test("a plugin list without the Heeler plugin forgets its id", E2ENotificationFilesTrait())
    func removedPluginForgetsItsID() async throws {
        let environment = try #require(HeelerSSHTransportBehaviorEnvironment.current)
        var settings = environment.directSettings()
        settings.pluginListCommand =
            "printf '%s' '{\"id\":\"cli:plugin\",\"result\":{\"plugins\":["
            + "{\"plugin_id\":\"heeler\",\"enabled\":false}]}}'"
        let facts = RememberedHostFacts()
        facts.remember(pluginID: "heeler")
        settings.rememberedFacts = facts

        let transport = try await HeelerSSHTransportBehaviorE2ETests.connectTransport(settings: settings)
        defer { Task { try? await transport.close() } }
        await #expect(throws: (any Error).self) {
            try await transport.replaceUsageAccountFile(Data(#"{"v":1}"#.utf8))
        }
        #expect(facts.pluginID == nil)
    }

    private static func pluginList(_ pluginID: String) -> String {
        "printf '%s' '{\"id\":\"cli:plugin\",\"result\":{\"plugins\":["
            + "{\"plugin_id\":\"\(pluginID)\",\"enabled\":true}]}}'"
    }

    /// Settings whose plugin list names `pluginID`, enabled, after
    /// `listSeconds`, and whose config-dir probe makes `directory`. Both log
    /// to `logPath`: `list` and `listed` around the list, `dir` per config-dir.
    private static func pluginSettings(
        environment: HeelerSSHTransportBehaviorEnvironment, logPath: String,
        directory: String, pluginID: String, listSeconds: Int = 0
    ) throws -> SSHTransportSettings {
        let quotedLog = try #require(RemoteShellPath.quotedAbsolute(logPath))
        let quotedDirectory = try #require(RemoteShellPath.quotedAbsolute(directory))
        var settings = environment.directSettings()
        settings.sessionListCommand = environment.removeFileThenSessionListCommand(logPath)
        settings.pluginListCommand =
            "/bin/sh -c 'printf \"list\\n\" >> \"$1\"; sleep \(listSeconds); printf \"listed\\n\" >> \"$1\"' "
            + "list \(quotedLog); " + pluginList(pluginID)
        settings.notificationConfigDirCommand =
            "/bin/sh -c 'printf \"dir\\n\" >> \"$1\"; umask 077; mkdir -p \"$2\" || exit 1; "
            + "printf \"__HEELER_PLUGIN_CONFIG_DIR__=%s\\n\" \"$2\"' notify "
            + "\(quotedLog) \(quotedDirectory)"
        return settings
    }
}
