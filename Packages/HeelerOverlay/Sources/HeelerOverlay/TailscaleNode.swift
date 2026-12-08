import CTailscale
import Darwin
import Foundation

/// One tsnet node (libtailscale) per configured tailnet, running Tailscale's
/// userspace network stack in-process. Each node keeps its own state
/// directory, so separate tailnets stay separate.
///
/// Every libtailscale call runs on a dedicated thread: `tailscale_dial`
/// blocks until the peer answers and cannot be cancelled, and even status
/// reads go through tsnet's LocalAPI.
actor TailscaleNode: OverlayNode {
    nonisolated let kind = OverlayKind.tailscale
    nonisolated var supportsSuspendWake: Bool { true }
    private let configuration: TailscaleConfiguration
    private let native: any TailscaleNative

    /// The libtailscale server handle, once created.
    private var handle: Int32?
    private var lastStatus: OverlayNodeStatus = .stopped
    private var startGeneration = 0
    private var lifecycleEpoch: UInt64 = 0
    /// Starts in progress; a cancelled one closes the server only when it
    /// was the last.
    private var startWaiters = 0
    /// Whether the current server has been online, so it may carry streams.
    private var cameOnline = false
    private var isSuspended = false
    /// When the current server first came online.
    private var onlineSince: ContinuousClock.Instant?
    private var cachedStatus: TailscaleStatus?
    private var needsRouteRefresh = false
    private var creation: Task<Result<Int32, OverlayError>, Never>?
    private var wakeTask: Task<Bool, Never>?
    /// The last server creation or close. Each new one waits for it, so
    /// two tsnet servers never run on the same state directory: a start
    /// that follows a stop only creates its server once the old one closed.
    private var lifecycleTail: Task<Void, Never>?

    private static let statusPollInterval: Duration = .milliseconds(250)
    /// How long after coming online the network map may still lack peers.
    private let networkMapSettle: Duration

    init(
        configuration: TailscaleConfiguration,
        native: any TailscaleNative = LiveTailscaleNative(),
        networkMapSettle: Duration = .seconds(5)
    ) {
        self.configuration = configuration
        self.native = native
        self.networkMapSettle = networkMapSettle
    }

    func start(timeout: Duration) async throws {
        _ = try await startReturningStatus(timeout: timeout)
    }

    private func startReturningStatus(timeout: Duration) async throws -> TailscaleStatus {
        startWaiters += 1
        do {
            let status = try await startUntilOnline(timeout: timeout)
            startWaiters -= 1
            return status
        } catch {
            startWaiters -= 1
            guard Task.isCancelled else { throw error }
            abandonStartIfUnused()
            throw OverlayError.cancelled
        }
    }

    /// A caller gave up on a start (Cancel while connecting). When nobody
    /// else is waiting for it and the server never came online, close it —
    /// queued behind its creation like any close — so a cancelled Connect
    /// leaves no half-started tsnet server running. Not awaited: the caller
    /// returns at once, and the next start's creation waits for the close.
    private func abandonStartIfUnused() {
        guard startWaiters == 0, !cameOnline else { return }
        _ = beginStop()
    }

    private func startUntilOnline(timeout: Duration) async throws -> TailscaleStatus {
        let deadline = OverlayDeadline(after: timeout)
        if isSuspended {
            _ = await wake(defaultInterface: nil, networkChanged: false)
        }
        let generation = startGeneration
        let handle = try await ensureHandle()
        guard !Task.isCancelled else { throw OverlayError.cancelled }

        while true {
            if let status = await readStatus(handle) {
                guard generation == startGeneration, self.handle == handle else {
                    throw OverlayError.cancelled
                }
                switch status.progress {
                case .online(let addresses):
                    lastStatus = .online(addresses: addresses)
                    cachedStatus = status
                    needsRouteRefresh = false
                    cameOnline = true
                    if onlineSince == nil { onlineSince = .now }
                    return status
                case .needsLogin(let url):
                    lastStatus = .needsLogin(url)
                    throw OverlayError.loginRequired(url)
                case .failed(let message):
                    lastStatus = status.nodeStatus
                    throw OverlayError.startFailed(message)
                case .waiting:
                    lastStatus = .starting
                }
            }
            try await deadline.pause(Self.statusPollInterval)
            guard generation == startGeneration, self.handle == handle else {
                throw OverlayError.cancelled
            }
        }
    }

    func dial(host: String, port: UInt16, timeout: Duration) async throws -> OverlayDialedStream {
        let trimmedHost = OverlayAddress.unbracketed(host)
        guard !trimmedHost.isEmpty, port != 0 else {
            throw OverlayError.invalidDestination("A Tailscale dial needs a host and a port.")
        }
        let deadline = OverlayDeadline(after: timeout)
        if isSuspended {
            _ = await wake(defaultInterface: nil, networkChanged: false)
        }
        let activeHandle: Int32
        if let currentHandle = self.handle, cameOnline, !isSuspended {
            activeHandle = currentHandle
            if let ip = OverlayAddress.ipLiteral(trimmedHost) {
                if let cached = cachedStatus, cached.canRoute(to: ip) == true {
                    if needsRouteRefresh {
                        needsRouteRefresh = false
                        Task { await self.refreshCachedStatus(currentHandle) }
                    }
                } else {
                    let fresh = await readStatus(currentHandle)
                    guard self.handle == currentHandle else { throw OverlayError.cancelled }
                    if let fresh {
                        cachedStatus = fresh
                        needsRouteRefresh = false
                        try await refuseUnroutable(ip, handle: currentHandle, initialStatus: fresh, deadline: deadline)
                    }
                }
            } else if needsRouteRefresh {
                needsRouteRefresh = false
                Task { await self.refreshCachedStatus(currentHandle) }
            }
        } else {
            let status = try await startReturningStatus(timeout: deadline.remaining)
            guard let currentHandle = self.handle else { throw OverlayError.cancelled }
            activeHandle = currentHandle
            if let ip = OverlayAddress.ipLiteral(trimmedHost) {
                try await refuseUnroutable(ip, handle: currentHandle, initialStatus: status, deadline: deadline)
            }
        }
        guard self.handle == activeHandle else { throw OverlayError.cancelled }

        let address = OverlayAddress.hostPort(host: trimmedHost, port: port)
        let native = native
        let result = try await BlockingCall.run(
            name: "tailscale.dial",
            timeout: deadline.remaining,
            abandon: { result in
                if case .success(let descriptor) = result { Darwin.close(descriptor) }
            }
        ) { () -> Result<Int32, OverlayError> in
            native.dial(activeHandle, address: address)
        }
        switch result {
        case .success(let descriptor):
            return OverlayDialedStream(descriptor: descriptor, release: {})
        case .failure(let error):
            needsRouteRefresh = true
            throw error
        }
    }

    private func refuseUnroutable(
        _ ip: String,
        handle: Int32,
        initialStatus: TailscaleStatus,
        deadline: OverlayDeadline
    ) async throws {
        var current: TailscaleStatus? = initialStatus
        while let status = current, self.handle == handle, status.canRoute(to: ip) == false {
            guard let onlineSince, ContinuousClock.now - onlineSince < networkMapSettle else {
                throw OverlayError.dialFailed("\(ip) is not on this tailnet.")
            }
            try await deadline.pause(Self.statusPollInterval)
            current = await readStatus(handle)
            if let current, self.handle == handle {
                cachedStatus = current
            }
        }
    }

    func status() async -> OverlayNodeStatus {
        guard let handle else { return lastStatus }
        guard !isSuspended else { return .stopped }
        if let status = await readStatus(handle), self.handle == handle {
            lastStatus = status.nodeStatus
        }
        return lastStatus
    }

    func suspend() async {
        guard let handle, cameOnline else {
            await stop()
            return
        }
        lifecycleEpoch &+= 1
        let epoch = lifecycleEpoch
        let generation = startGeneration
        wakeTask = nil
        isSuspended = true
        needsRouteRefresh = true
        let native = native
        let suspended = await BlockingCall.run(on: statusQueue) {
            native.suspend(handle)
        }
        guard generation == startGeneration, self.handle == handle, lifecycleEpoch == epoch else { return }
        if !suspended {
            await stop()
        }
    }

    func wake(defaultInterface: String?, networkChanged: Bool) async -> Bool {
        guard let handle, cameOnline else { return false }
        if !isSuspended, !networkChanged {
            return true
        }
        if !networkChanged, let existing = wakeTask {
            return await existing.value
        }
        lifecycleEpoch &+= 1
        let epoch = lifecycleEpoch
        let generation = startGeneration
        let native = native
        let task = Task {
            await BlockingCall.run(on: self.statusQueue) {
                native.wake(handle, defaultInterface: defaultInterface, networkChanged: networkChanged)
            }
        }
        wakeTask = task
        let woke = await task.value
        if wakeTask == task { wakeTask = nil }
        guard generation == startGeneration, self.handle == handle else { return false }
        if lifecycleEpoch != epoch {
            if let newer = wakeTask {
                return await newer.value
            }
            return !isSuspended
        }
        if woke {
            isSuspended = false
            needsRouteRefresh = true
            Task { await self.refreshCachedStatus(handle) }
            return true
        }
        await stop()
        return false
    }

    func stop() async {
        await beginStop()?.value
    }

    /// Detaches the server (or the one being created) and queues its close;
    /// the returned task finishes once it is closed. nil when none exists.
    private func beginStop() -> Task<Void, Never>? {
        startGeneration += 1
        lifecycleEpoch &+= 1
        lastStatus = .stopped
        cameOnline = false
        isSuspended = false
        onlineSince = nil
        cachedStatus = nil
        needsRouteRefresh = false
        let native = native
        let closing: Task<Void, Never>
        if let handle {
            self.handle = nil
            // Closing the server also fails any dial still blocked inside it.
            closing = enqueueLifecycle {
                await BlockingCall.run(name: "tailscale.close") { native.close(handle) }
            }
        } else if let creation {
            // The server being created belongs to no one now; close it as
            // soon as it exists. Its waiters see the new generation.
            closing = enqueueLifecycle {
                if case .success(let handle) = await creation.value {
                    await BlockingCall.run(name: "tailscale.close") { native.close(handle) }
                }
            }
        } else {
            return nil
        }
        creation = nil
        wakeTask = nil
        return closing
    }

    /// The running node's view of itself and its peers; empty while no
    /// server exists. Never creates one.
    func details() async -> OverlayNodeDetails {
        guard let handle, !isSuspended else { return OverlayNodeDetails() }
        guard let status = await readStatus(handle), self.handle == handle else {
            return OverlayNodeDetails()
        }
        cachedStatus = status
        needsRouteRefresh = false
        return status.details
    }

    /// Stops the node, then signs it out: a server is started on the state
    /// directory without the auth key, LocalAPI's logout tells the
    /// coordination server and drops the node key, the server closes, and
    /// the state directory is emptied (the directory itself, with its
    /// protection, stays). A directory without tsnet state was never logged
    /// in and is only emptied, offline.
    ///
    /// When the coordination server cannot be told, this throws and leaves
    /// the directory as tsnet left it. That state is already marked logged
    /// out (LocalBackend.Logout saves `LoggedOut` before contacting the
    /// server) yet still holds the node key, and a retry is not guaranteed
    /// to reach the server again. Deleting it (as the app does) forgets the
    /// key locally; the node then stays listed until a tailnet admin removes
    /// it or its key expires.
    func logout(timeout: Duration) async throws {
        await stop()
        let configuration = configuration
        let native = native
        let milliseconds = Int32(clamping: max(1, timeout.milliseconds))
        // Queued like a creation, so no other server runs on the directory.
        let result = await enqueueLifecycle {
            await BlockingCall.run(name: "tailscale.logout") {
                native.logout(configuration, timeoutMilliseconds: milliseconds)
            }
        }.value
        try result.get()
    }

    /// Runs `operation` after every earlier creation or close has finished.
    private func enqueueLifecycle<Value: Sendable>(
        _ operation: @escaping @Sendable () async -> Value
    ) -> Task<Value, Never> {
        let previous = lifecycleTail
        let task = Task.detached {
            await previous?.value
            return await operation()
        }
        lifecycleTail = Task.detached { _ = await task.value }
        return task
    }

    // MARK: - Native

    /// Creates and starts the libtailscale server once; concurrent callers
    /// share the same creation. Creation is prompt (tsnet starts its backend
    /// in the background), so it is not raced against the caller's deadline.
    private func ensureHandle() async throws -> Int32 {
        if let handle { return handle }
        let generation = startGeneration
        let creation: Task<Result<Int32, OverlayError>, Never>
        if let existing = self.creation {
            creation = existing
        } else {
            try validateConfiguration()
            lastStatus = .starting
            let configuration = configuration
            let native = native
            creation = enqueueLifecycle {
                await BlockingCall.run(name: "tailscale.start") {
                    native.createAndStart(configuration)
                }
            }
            self.creation = creation
        }

        let created = await creation.value
        if self.creation == creation { self.creation = nil }
        switch created {
        case .success(let newHandle):
            if let handle, handle == newHandle { return handle }
            guard generation == startGeneration, self.handle == nil else {
                // Stopped while the server was being created; `stop`
                // queued its close.
                throw OverlayError.cancelled
            }
            handle = newHandle
            return newHandle
        case .failure(let error):
            if case .startFailed(let message) = error { lastStatus = .failed(message) }
            throw error
        }
    }

    private func validateConfiguration() throws {
        guard configuration.stateDirectory.isFileURL else {
            throw OverlayError.invalidConfiguration("The Tailscale state directory must be a local path.")
        }
        let hostname = configuration.hostname.trimmingCharacters(in: .whitespaces)
        guard !hostname.isEmpty else {
            throw OverlayError.invalidConfiguration("A Tailscale machine name is required.")
        }
        if let controlURL = configuration.controlURL,
           !["https", "http"].contains(controlURL.scheme?.lowercased() ?? "") {
            throw OverlayError.invalidConfiguration("The coordination server must be an http(s) URL.")
        }
    }

    /// Status reads are frequent while starting; one serial queue per node
    /// keeps them off the cooperative pool without a thread per read.
    private let statusQueue = DispatchQueue(
        label: "dev.bybee.heeler.overlay.tailscale.status", qos: .userInitiated)

    private func refreshCachedStatus(_ handle: Int32) async {
        guard self.handle == handle, !isSuspended else { return }
        guard let status = await readStatus(handle), self.handle == handle else { return }
        cachedStatus = status
        lastStatus = status.nodeStatus
        needsRouteRefresh = false
    }

    private func readStatus(_ handle: Int32) async -> TailscaleStatus? {
        let native = native
        return await BlockingCall.run(on: statusQueue) { () -> TailscaleStatus? in
            native.status(handle)
        }
    }
}

/// The libtailscale calls a `TailscaleNode` makes, all blocking; a seam so
/// the node's lifecycle can be tested without tsnet.
protocol TailscaleNative: Sendable {
    func createAndStart(_ configuration: TailscaleConfiguration) -> Result<Int32, OverlayError>
    func close(_ handle: Int32)
    func status(_ handle: Int32) -> TailscaleStatus?
    func dial(_ handle: Int32, address: String) -> Result<Int32, OverlayError>
    /// Signs the node on `configuration`'s state directory out and empties
    /// that directory; no other server may be running on it.
    func logout(_ configuration: TailscaleConfiguration, timeoutMilliseconds: Int32) -> Result<Void, OverlayError>
    func suspend(_ handle: Int32) -> Bool
    func wake(_ handle: Int32, defaultInterface: String?, networkChanged: Bool) -> Bool
}

extension TailscaleNative {
    func suspend(_ handle: Int32) -> Bool {
        false
    }

    func wake(_ handle: Int32, defaultInterface: String?, networkChanged: Bool) -> Bool {
        false
    }
}

struct LiveTailscaleNative: TailscaleNative {
    /// Opts the process out of Tailscale's log upload before the first node
    /// exists. This must happen inside the Go runtime: Go copies the
    /// environment at startup, so setenv(3) from here would never reach
    /// tsnet, and tsnet's uploader only stops through logtail.Disable.
    private static let disableLogUpload: Void = {
        heeler_tailscale_disable_log_upload()
    }()

    /// Log upload as the Go side sees it, after opting out.
    static var logUploadDisabled: Bool { logUploadState == 3 }

    /// `heeler_tailscale_log_upload_state`: bit 0 envknob, bit 1 logtail.
    static var logUploadState: Int32 {
        _ = disableLogUpload
        return heeler_tailscale_log_upload_state()
    }

    func createAndStart(_ configuration: TailscaleConfiguration) -> Result<Int32, OverlayError> {
        _ = Self.disableLogUpload

        let directory = configuration.stateDirectory
        do {
            try Self.prepareStateDirectory(directory)
        } catch {
            return .failure(.startFailed("Could not create the Tailscale state directory."))
        }

        let handle = tailscale_new()
        guard handle >= 0 else {
            return .failure(.startFailed("Could not create a Tailscale node."))
        }
        func fail(_ status: Int32, _ action: String) -> Result<Int32, OverlayError> {
            let message = Self.errorMessage(handle, status: status)
            _ = tailscale_close(handle)
            return .failure(.startFailed("\(action): \(message)"))
        }

        var status = tailscale_set_dir(handle, directory.path)
        guard status == 0 else { return fail(status, "Could not use the state directory") }
        status = tailscale_set_hostname(handle, configuration.hostname.trimmingCharacters(in: .whitespaces))
        guard status == 0 else { return fail(status, "Could not set the machine name") }
        if let authKey = configuration.authKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !authKey.isEmpty {
            status = tailscale_set_authkey(handle, authKey)
            guard status == 0 else { return fail(status, "Could not set the auth key") }
        }
        if let controlURL = configuration.controlURL {
            status = tailscale_set_control_url(handle, controlURL.absoluteString)
            guard status == 0 else { return fail(status, "Could not set the coordination server") }
        }
        // -1 discards tsnet's own log lines.
        let logDescriptor = configuration.logFile.map(TailscaleLogFile.open) ?? -1
        status = tailscale_set_logfd(handle, logDescriptor)
        guard status == 0 else {
            // Never handed over, so close it here; that also ends its pump.
            if logDescriptor >= 0 { Darwin.close(logDescriptor) }
            return fail(status, "Could not configure logging")
        }
        status = tailscale_start(handle)
        guard status == 0 else { return fail(status, "Tailscale did not start") }
        return .success(handle)
    }

    func close(_ handle: Int32) {
        _ = tailscale_close(handle)
    }

    func status(_ handle: Int32) -> TailscaleStatus? {
        var json: UnsafeMutablePointer<CChar>?
        let status = tailscale_status_json(handle, &json)
        defer { free(json) }
        guard status == 0, let json else { return nil }
        let data = Data(bytes: json, count: strlen(json))
        return try? TailscaleStatus.decode(data)
    }

    func dial(_ handle: Int32, address: String) -> Result<Int32, OverlayError> {
        var connection: Int32 = -1
        let status = tailscale_dial(handle, "tcp", address, &connection)
        guard status == 0, connection >= 0 else {
            if connection >= 0 { Darwin.close(connection) }
            return .failure(.dialFailed(Self.errorMessage(handle, status: status)))
        }
        return .success(connection)
    }

    func suspend(_ handle: Int32) -> Bool {
        heeler_tailscale_suspend(handle) == 0
    }

    func wake(_ handle: Int32, defaultInterface: String?, networkChanged: Bool) -> Bool {
        let changed: Int32 = networkChanged ? 1 : 0
        let status: Int32
        if let defaultInterface, !defaultInterface.isEmpty {
            status = defaultInterface.withCString { pointer in
                heeler_tailscale_wake(handle, pointer, changed)
            }
        } else {
            status = heeler_tailscale_wake(handle, nil, changed)
        }
        return status == 0
    }

    func logout(_ configuration: TailscaleConfiguration, timeoutMilliseconds: Int32) -> Result<Void, OverlayError> {
        let directory = configuration.stateDirectory
        guard directory.isFileURL else {
            return .failure(.invalidConfiguration("The Tailscale state directory must be a local path."))
        }
        if Self.hasLoginState(directory) {
            // No auth key: logging out must never register a new node.
            var loggingOut = configuration
            loggingOut.authKey = nil
            let handle: Int32
            switch createAndStart(loggingOut) {
            case .success(let created): handle = created
            case .failure(let error): return .failure(error)
            }
            let status = heeler_tailscale_logout(handle, timeoutMilliseconds)
            let message = status == 0 ? "" : Self.errorMessage(handle, status: status)
            _ = tailscale_close(handle)
            guard status == 0 else {
                if message.contains("deadline exceeded") { return .failure(.timedOut) }
                return .failure(.startFailed("Could not sign out of Tailscale: \(message)"))
            }
        }
        do {
            try Self.emptyStateDirectory(directory)
        } catch {
            return .failure(.startFailed("Could not remove the Tailscale state."))
        }
        return .success(())
    }

    /// Whether tsnet ever wrote its state (keys and login) here.
    static func hasLoginState(_ directory: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("tailscaled.state").path)
    }

    /// Removes everything inside the state directory but keeps the directory,
    /// with its permissions, protection class, and backup exclusion.
    static func emptyStateDirectory(_ directory: URL) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: directory.path) else { return }
        for name in try manager.contentsOfDirectory(atPath: directory.path) {
            try manager.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// Creates the state directory, or tightens an existing one: owner-only
    /// permissions, readable after first unlock (a node may start from a
    /// background reconnect), and excluded from backups, since it holds the
    /// node's private keys.
    static func prepareStateDirectory(_ directory: URL) throws {
        let manager = FileManager.default
        let attributes: [FileAttributeKey: Any] = [
            .posixPermissions: 0o700,
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
        ]
        try manager.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: attributes)
        try manager.setAttributes(attributes, ofItemAtPath: directory.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = directory
        try mutable.setResourceValues(values)
    }

    private static func errorMessage(_ handle: Int32, status: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 512)
        let result = buffer.withUnsafeMutableBufferPointer { pointer -> Int32 in
            guard let base = pointer.baseAddress else { return -1 }
            return tailscale_errmsg(handle, base, pointer.count)
        }
        if result == 0 || result == ERANGE {
            let message = buffer.withUnsafeBufferPointer { pointer -> String in
                guard let base = pointer.baseAddress else { return "" }
                return String(cString: base)
            }
            if !message.isEmpty { return message }
        }
        if status > 0, let description = strerror(status) {
            return String(cString: description)
        }
        return "libtailscale error \(status)"
    }
}
