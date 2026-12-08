import Foundation
import Observation
import HeelerCore
import HeelerTransport

/// One core Host's Host Helper as Host detail and the install sheet show it.
/// Each read and action runs over a connection of its own, like the plugin's:
/// a step that redialed partway could run twice.
@MainActor
@Observable
package final class HostHelperStore {
    package enum Reading: Equatable {
        case checking
        case read(HostHelperReading)
        /// The Host could not be asked; nothing is known about its Helper.
        case unavailable(message: String)
    }

    package enum Action: Equatable {
        case install
        case remove
        case turnOnLinger
    }

    package private(set) var reading = Reading.checking
    /// What an install would write, for the sheet to list before it does.
    package private(set) var plan: HostHelperInstallPlan?
    /// The action in flight.
    package private(set) var running: Action?
    /// Why the last action failed, in words the user can act on.
    package private(set) var failure: String?

    /// What a removal had to leave of the edits that go with the Helper.
    @ObservationIgnored private var editsLeft: String?
    /// Why the reading offers an install it cannot list.
    @ObservationIgnored private var planFailure: String?
    /// How many actions have finished their work. A read begun under an older
    /// count may hold the Host as it was before that action, whose own read back
    /// has the last word.
    @ObservationIgnored private var actionsDone = 0
    @ObservationIgnored private var syncedTmuxPaths: TmuxPaths?
    @ObservationIgnored private var syncedRexSocket: RexSocket?
    @ObservationIgnored package var onChanged: (@MainActor () -> Void)?
    @ObservationIgnored package var onReadingChanged: (@MainActor (HostHelperReading?) -> Void)?

    @ObservationIgnored private let connect: @Sendable () async throws -> any HostHelperConnection
    @ObservationIgnored private let borrowConnection: @Sendable () async -> (any HostHelperConnection)?
    @ObservationIgnored private let tmuxPaths: @MainActor @Sendable () -> TmuxPaths?
    @ObservationIgnored private let rexSocket: @MainActor @Sendable () -> RexSocket?
    @ObservationIgnored private let bundle: @Sendable () throws -> HostHelperBundle
    @ObservationIgnored private let nonce: @Sendable () -> String
    @ObservationIgnored private let healthGap: @Sendable () async throws -> Void
    @ObservationIgnored private let undoEdits: @MainActor @Sendable (any HostServices) async throws -> String?

    package init(
        connect: @escaping @Sendable () async throws -> any HostHelperConnection,
        borrowConnection: @escaping @Sendable () async -> (any HostHelperConnection)? = { nil },
        tmuxPaths: @escaping @MainActor @Sendable () -> TmuxPaths? = { nil },
        rexSocket: @escaping @MainActor @Sendable () -> RexSocket? = { nil },
        bundle: @escaping @Sendable () throws -> HostHelperBundle = { try HostHelperBundle.load() },
        nonce: @escaping @Sendable () -> String = { UUID().uuidString },
        healthGap: @escaping @Sendable () async throws -> Void = {
            try await Task.sleep(for: HostHelperLaunchAgent.healthGap)
        },
        undoEdits: @escaping @MainActor @Sendable (any HostServices) async throws -> String? = { _ in nil }
    ) {
        self.connect = connect
        self.borrowConnection = borrowConnection
        self.tmuxPaths = tmuxPaths
        self.rexSocket = rexSocket
        self.bundle = bundle
        self.nonce = nonce
        self.healthGap = healthGap
        self.undoEdits = undoEdits
    }

    package var currentReading: HostHelperReading? {
        if case .read(let reading) = reading { reading } else { nil }
    }

    package var status: HostHelperStatus? {
        currentReading?.status
    }

    /// What Host detail's row says.
    package var rowValue: String {
        switch reading {
        case .checking: String(localized: "Checking…")
        case .unavailable: String(localized: "Unavailable")
        case .read(let reading): reading.presentation.value
        }
    }

    package var detail: String? {
        switch reading {
        case .checking: nil
        case .unavailable(let message): message
        case .read(let reading): reading.presentation.detail
        }
    }

    package var needsAttention: Bool {
        switch reading {
        case .checking, .unavailable: false
        case .read(let reading): reading.presentation.needsAttention
        }
    }

    package var installAction: HostHelperInstallAction? {
        if case .read(let reading) = reading { reading.installAction } else { nil }
    }

    package var offersRemoval: Bool {
        if case .read(let reading) = reading { reading.offersRemoval } else { false }
    }

    package var offersLinger: Bool {
        if case .read(let reading) = reading { reading.offersLinger } else { false }
    }

    /// What the removal's confirmation says. A Mac has no linger to leave.
    package var removalMessage: String {
        if case .read(let reading) = reading, reading.probe?.manager == .launchd {
            return HostHelperRemovalCopy.macOSRemovalMessage
        }
        return HostHelperRemovalCopy.removalMessage
    }

    /// A preflight has begun. What the Host last said no longer answers for it,
    /// and until the preflight reads it again nothing is known.
    package func checkStarted() {
        if running == nil { failure = nil }
        forgetReading(.checking)
    }

    /// A preflight has ended. One that never got to read the Host leaves its
    /// Helper unknown, not still being checked.
    package func checkEnded(unreadBecause reason: String) {
        if reading == .checking { forgetReading(.unavailable(message: reason)) }
    }

    /// What a Mac's check still has to do once the Host has been read, over the
    /// connection the caller still owns.
    package typealias HealthConfirmation = @MainActor @Sendable () async -> Void

    /// Checks the Host over a connection the caller owns, such as the preflight's.
    /// A new check answers for the Host as it is now, so the last action's failure
    /// goes, unless that action is still running and has yet to report. The second
    /// health read a LaunchAgent takes comes back for the caller to run, as it is
    /// over ten seconds away, and until it has run nothing has been concluded.
    package func beginRefresh(over transport: any HostHelperConnection) async -> HealthConfirmation? {
        if running == nil { failure = nil }
        let began = actionsDone
        let installer = installer(transport)
        do {
            let first = try await installer.readLoadingAgent()
            await syncTmuxPathsIfInstalled(first, with: installer, over: transport.hostHelperHost)
            guard first.awaitsSecondHealthRead else {
                if answers(began) { adopt(first) }
                return nil
            }
            guard answers(began) else { return nil }
            return { [self] in
                do {
                    let read = try await installer.confirmingHealth(of: first)
                    if answers(began) { adopt(read) }
                } catch {
                    if answers(began) { forgetReading(.unavailable(message: Self.message(for: error))) }
                }
            }
        } catch {
            if answers(began) { forgetReading(.unavailable(message: Self.message(for: error))) }
            return nil
        }
    }

    package func refresh() async {
        if running == nil { failure = nil }
        let began = actionsDone
        do {
            let (transport, shouldClose) = try await openConnection()
            await read(over: transport, began: began)
            if shouldClose {
                try? await transport.close()
            }
        } catch {
            if answers(began) { forgetReading(.unavailable(message: Self.message(for: error))) }
        }
    }

    package func install() async {
        guard plan != nil else {
            await listInstall()
            return
        }
        _ = await performInstall(over: currentReading, requireUpdate: false, repairing: false)
    }

    @discardableResult
    package func updateInstalled(
        repairing: Bool = false,
        over knownReading: HostHelperReading? = nil
    ) async -> HostHelperReading? {
        await performInstall(over: knownReading ?? currentReading, requireUpdate: true, repairing: repairing)
    }

    package func remove() async {
        editsLeft = nil
        await perform(.remove) { [self] installer, reading, _, services in
            try await installer.remove(over: reading) {
                try await self.undoEditsGoingWithTheHelper(over: services)
            }
        }
        if failure == nil {
            syncedTmuxPaths = nil
            syncedRexSocket = nil
            failure = editsLeft
        }
    }

    private func undoEditsGoingWithTheHelper(over services: any HostServices) async throws {
        editsLeft = try await undoEdits(services)
    }

    package func turnOnLinger() async {
        await perform(.turnOnLinger) { installer, reading, _, _ in
            try await installer.turnOnLinger(over: reading)
        }
    }

    private func listInstall() async {
        guard running == nil else { return }
        running = .install
        failure = nil
        defer { running = nil }
        do {
            let (transport, shouldClose) = try await openConnection()
            await read(over: transport)
            if shouldClose {
                try? await transport.close()
            }
            failure = planFailure
        } catch {
            failure = String(localized: "Heeler could not connect to the Host, so nothing changed. \(Self.message(for: error))")
        }
    }

    private func read(over transport: any HostHelperConnection, began: Int? = nil) async {
        let began = began ?? actionsDone
        do {
            let installer = installer(transport)
            let read = try await installer.check()
            await syncTmuxPathsIfInstalled(read, with: installer, over: transport.hostHelperHost)
            if answers(began) { adopt(read) }
        } catch {
            if answers(began) { forgetReading(.unavailable(message: Self.message(for: error))) }
        }
    }

    private func readAfterFailure(over transport: any HostHelperConnection) async {
        let began = actionsDone
        do {
            let read = try await installer(transport).readLoadingAgent()
            if answers(began) { adopt(read) }
        } catch {
            if answers(began) { forgetReading(.unavailable(message: Self.message(for: error))) }
        }
    }

    private func syncTmuxPathsIfInstalled(
        _ reading: HostHelperReading,
        with installer: HostHelperInstaller,
        over host: any HostHelperHost
    ) async {
        guard running == nil, reading.hasInstalledHelper, let layout = reading.layout else { return }
        if let paths = tmuxPaths(), paths != syncedTmuxPaths,
            let dataHome = reading.probe?.locations.dataHome, !dataHome.isEmpty
        {
            let file = TmuxClaudeCodeHooks.storedPathsFile(dataHome: dataHome, paths: paths)
            let expected = TmuxClaudeCodeHooks.storedPaths(paths)
            if (try? await host.readHostHelperFile(at: file, privateDirectory: layout.directory)) == expected {
                syncedTmuxPaths = paths
            } else {
                do {
                    try await installer.writeTmuxPaths(paths, over: reading)
                    syncedTmuxPaths = paths
                } catch {}
            }
        }
        if let socket = rexSocket(), !socket.isWindowsPipe, socket != syncedRexSocket,
            let expected = HostHelperScript.storedRexSocket(socket)
        {
            let file = "\(layout.directory)/rex/socket.json"
            if (try? await host.readHostHelperFile(at: file, privateDirectory: layout.directory)) == expected {
                syncedRexSocket = socket
            } else {
                do {
                    try await installer.writeRexSocket(socket, over: reading)
                    syncedRexSocket = socket
                } catch {}
            }
        }
    }

    private func openConnection() async throws -> (transport: any HostHelperConnection, shouldClose: Bool) {
        if let borrowed = await borrowConnection() {
            return (borrowed, false)
        }
        return (try await connect(), true)
    }

    private func performInstall(
        over knownReading: HostHelperReading?,
        requireUpdate: Bool,
        repairing: Bool
    ) async -> HostHelperReading? {
        guard running == nil else { return currentReading }
        if requireUpdate, let knownReading,
            knownReading.installAction != .update && !(repairing && knownReading.installAction == .repair)
        {
            adopt(knownReading)
            return knownReading
        }
        running = .install
        failure = nil
        defer { running = nil }
        let transport: any HostHelperConnection
        let shouldClose: Bool
        do {
            (transport, shouldClose) = try await openConnection()
        } catch {
            failure = String(localized: "Heeler could not connect to the Host, so nothing changed. \(Self.message(for: error))")
            return nil
        }
        let installer = installer(transport)
        let paths = tmuxPaths()
        let socket = rexSocket()
        var effectiveReading = knownReading
        var installedReading: HostHelperReading?
        var didInstall = false
        do {
            if requireUpdate, effectiveReading == nil {
                var current = try await installer.read()
                if current.installAction != .update && !(repairing && current.installAction == .repair) {
                    current = try await installer.confirmingHealth(of: current)
                }
                effectiveReading = current
                if current.installAction != .update && !(repairing && current.installAction == .repair) {
                    installedReading = current
                }
            }
            if installedReading == nil {
                let installed = try await installer.install(
                    over: effectiveReading,
                    bundle: try bundle(),
                    tmuxPaths: paths,
                    rexSocket: socket)
                installedReading = try await installer.confirmingHealth(of: installed)
                didInstall = true
            }
        } catch {
            failure = Self.message(for: error)
        }
        actionsDone += 1
        if let installedReading {
            if didInstall {
                syncedTmuxPaths = paths
                syncedRexSocket = socket.flatMap { $0.isWindowsPipe ? nil : $0 }
            }
            adopt(installedReading)
        } else {
            await readAfterFailure(over: transport)
        }
        if shouldClose {
            try? await transport.close()
        }
        let result = currentReading
        onChanged?()
        onReadingChanged?(result)
        return result
    }

    private func answers(_ began: Int) -> Bool {
        !Task.isCancelled && began == actionsDone
    }

    private func adopt(_ read: HostHelperReading) {
        reading = .read(read)
        plan = nil
        planFailure = nil
        guard read.installAction != nil else { return }
        do {
            plan = try HostHelperInstallPlan(
                reading: read, bundle: try bundle(), tmuxPaths: tmuxPaths(), rexSocket: rexSocket())
        } catch {
            planFailure = Self.message(for: error)
        }
    }

    private func forgetReading(_ replacement: Reading) {
        reading = replacement
        plan = nil
        planFailure = nil
    }

    private func perform(
        _ action: Action,
        _ work: @escaping @Sendable (
            HostHelperInstaller, HostHelperReading, @Sendable () throws -> HostHelperBundle, any HostServices
        ) async throws -> Void
    ) async {
        guard running == nil else { return }
        running = action
        failure = nil
        defer { running = nil }
        let transport: any HostHelperConnection
        let shouldClose: Bool
        do {
            (transport, shouldClose) = try await openConnection()
        } catch {
            failure = String(localized: "Heeler could not connect to the Host, so nothing changed. \(Self.message(for: error))")
            return
        }
        let installer = installer(transport)
        do {
            try await work(installer, try await installer.read(), bundle, transport.hostServices)
        } catch {
            failure = Self.message(for: error)
        }
        actionsDone += 1
        await read(over: transport)
        if shouldClose {
            try? await transport.close()
        }
        let result = currentReading
        onChanged?()
        onReadingChanged?(result)
    }

    private func installer(_ transport: any HostHelperConnection) -> HostHelperInstaller {
        HostHelperInstaller(host: transport.hostHelperHost, nonce: nonce, bundle: bundle, healthGap: healthGap)
    }

    private static func message(for error: any Error) -> String {
        switch error {
        case let error as HostHelperError: error.message
        case is HostHelperBundle.LoadError: HostHelperError.bundleUnavailable.message
        case let error as TransportError: error.presentation.message
        default: "\(error)"
        }
    }
}
