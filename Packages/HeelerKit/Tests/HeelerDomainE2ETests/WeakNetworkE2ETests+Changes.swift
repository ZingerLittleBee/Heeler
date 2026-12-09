import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport

/// Changes over a cellular-like link (#395): the calibration of the git
/// deadline and the Host-side caps, and an overrun that must stay a Changes
/// failure rather than become a link failure.
@Suite(
    "Weak network Changes e2e",
    .enabled(
        if: RealSSHFixture.gate(HeelerSSHTransportBehaviorEnvironment.current != nil),
        "requires the disposable impairment proxy fixture"),
    .serialized,
    E2ESuiteScope())
struct WeakNetworkChangesE2ETests {
    /// A Checkout whose status overflows the status cap, and one file whose
    /// patch overflows the Load More cap, read over loopback for reference and
    /// then over the cellular-like profile, directly and behind the Jump Host.
    /// The link's part of every read must finish inside the production git
    /// deadline: a read that overruns it shows no Changes at all. The Host's
    /// own git time is the runner's, not the link's, so it is left out of
    /// that deadline and held only to ``hostRunLimit``.
    @Test(
        "a status past its cap and a 1 MiB patch read inside the git deadline over the cellular-like profile",
        .timeLimit(.minutes(4)))
    func largeChangesReadsFitTheGitDeadlineOverACellularLink() async throws {
        let fixture = try #require(WeakNetworkFixture.current)
        try await fixture.control.reset()
        let environment = fixture.environment
        var seederSettings = environment.directSettings()
        seederSettings.gitExecTimeout = .seconds(90)
        let seeder = try await HeelerSSHTransport.connect(settings: seederSettings)
        let root = "\"$HOME\"/changes-large-" + UUID().uuidString
        let cleanup = Data("{ rm -rf \(root); } </dev/null\n".utf8)
        do {
            let seeded = try await seeder.runGitScript(Self.largeCheckoutScript(root: root))
            try #require(
                seeded.exitStatus == 0,
                "seed failed: \(String(decoding: seeded.stderr, as: UTF8.self))")
            let topLevel = try #require(
                Self.markedValue("TOP", in: seeded.stdout), "the seed printed no top level")
            let loopbackRoutes = [
                LinkRoute(label: "loopback-direct", settings: environment.directSettings()),
                LinkRoute(label: "loopback-jump", settings: environment.jumpSettings()),
            ]
            try await fixture.control.reset()
            try await withThrowingTaskGroup(of: Void.self) { group in
                for (index, route) in loopbackRoutes.enumerated() {
                    group.addTask {
                        try await readLargeChanges(
                            over: route,
                            fixture: fixture,
                            topLevel: topLevel,
                            reportSizes: index == 0)
                    }
                }
                try await group.waitForAll()
            }
            let cellularRoutes = [
                LinkRoute(label: "cellular-direct", settings: fixture.settings(), profile: .degraded),
                LinkRoute(label: "cellular-jump", settings: fixture.jumpSettings(), profile: .degraded),
            ]
            try await fixture.control.reset()
            try await fixture.control.apply(.degraded)
            try await withThrowingTaskGroup(of: Void.self) { group in
                for route in cellularRoutes {
                    group.addTask {
                        try await readLargeChanges(
                            over: route,
                            fixture: fixture,
                            topLevel: topLevel,
                            reportSizes: false)
                    }
                }
                try await group.waitForAll()
            }
            try await fixture.control.reset()
            #expect(try await seeder.runGitScript(cleanup).exitStatus == 0)
            try await seeder.close()
        } catch {
            try? await fixture.control.reset()
            _ = try? await seeder.runGitScript(cleanup)
            try? await seeder.close()
            throw error
        }
    }

    @MainActor
    @Test(
        "a git overrun shows timed out without redialing the Host or rebuilding its terminal",
        .timeLimit(.minutes(2)))
    func gitOverrunKeepsTheHostConnectionAndItsTerminal() async throws {
        let fixture = try #require(WeakNetworkFixture.current)
        try await fixture.control.reset()
        let environment = fixture.environment
        var seederSettings = environment.directSettings()
        seederSettings.gitExecTimeout = .seconds(60)
        let seeder = try await HeelerSSHTransport.connect(settings: seederSettings)
        defer { Task { try? await seeder.close() } }
        let root = "\"$HOME\"/changes-overrun-" + UUID().uuidString
        let cleanup = Data("{ rm -rf \(root); } </dev/null\n".utf8)
        let seeded = try await seeder.runGitScript(Self.slowFilterCheckoutScript(root: root))
        guard seeded.exitStatus == 0, let topLevel = Self.markedValue("TOP", in: seeded.stdout) else {
            _ = try? await seeder.runGitScript(cleanup)
            Issue.record("seed failed: \(String(decoding: seeded.stderr, as: UTF8.self))")
            return
        }

        try await fixture.control.apply(.degraded)
        var settings = fixture.settings()
        settings.connectTimeout = .seconds(30)
        settings.gitExecTimeout = .seconds(3)
        let capturedSettings = settings
        let dials = DialCounter()
        let session = EventsSession(
            subscriptions: [.global(.paneCreated)],
            connect: {
                await dials.record()
                return try await HeelerSSHTransport.connect(settings: capturedSettings)
            })
        let statuses = SessionStatusLog()
        let consumer = Task {
            for await update in session.updates {
                if case .status(let status) = update { await statuses.append(status) }
            }
        }
        defer { consumer.cancel() }
        var attachedTerminal: TerminalAttachSession?
        await session.resume()
        do {
            guard try await Self.waitUntil(
                "the degraded link should connect",
                timeout: .seconds(45),
                condition: { await statuses.contains(.connected) }
            ) else {
                await Task.detached { await session.end() }.value
                await Task.detached { try? await fixture.control.reset() }.value
                _ = await Task.detached { try? await seeder.runGitScript(cleanup) }.value
                return
            }
            let acceptedBefore = try await fixture.control.stats().acceptedConnections
            let generationBefore = await session.transportGeneration
            let terminal = try await session.withTransport { transport in
                try await transport.attachTerminal(
                    TerminalAttachRequest(target: "fixture:git-overrun", cols: 80, rows: 24))
            }
            attachedTerminal = terminal
            var terminalOutput = terminal.output.makeAsyncIterator()

            let store = ChangesStore(
                directory: { topLevel },
                read: { request in
                    try await session.withTransport { try await $0.readChanges(request) }
                },
                gate: GitExecGate())
            let deadline = capturedSettings.gitExecTimeout
            let started = ContinuousClock.now
            await store.appear()
            let elapsed = started.duration(to: .now)
            #expect(store.phase == .timedOut)
            #expect(elapsed >= deadline && elapsed < deadline + .seconds(5), "timed out after \(elapsed)")
            print("[changes-field] overrun deadline=\(deadline) timed-out-after=\(ChangesFieldMeasurement.milliseconds(elapsed))")

            let drainDeadline = ContinuousClock.now + .seconds(15)
            var openExecs: Int? = 1
            while ContinuousClock.now < drainDeadline {
                openExecs = try await session.withTransport { transport in
                    await (transport as? HeelerSSHTransport)?.ordinarySessionChannelCountForTesting()
                }
                if openExecs == 0 { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(openExecs == 0, "the watchdog should have ended the git exec")
            #expect(await dials.count == 1, "the Host was redialed")
            #expect(await session.transportGeneration == generationBefore)
            #expect(try await fixture.control.stats().acceptedConnections == acceptedBefore)
            #expect(await !statuses.hasReconnected)

            terminal.send(Data("after-git-overrun\n".utf8))
            var echoed = ""
            while !echoed.contains("GOT:after-git-overrun") {
                let chunk = try #require(try await terminalOutput.next())
                echoed += String(decoding: chunk, as: UTF8.self)
            }
            #expect(try await session.withTransport { try await $0.ping() }.protocolVersion == 17)
            #expect(await dials.count == 1)

            await terminal.end()
            await session.end()
            try await fixture.control.reset()
            #expect(try await seeder.runGitScript(cleanup).exitStatus == 0)
        } catch {
            if let terminal = attachedTerminal {
                await Task.detached { await terminal.end() }.value
            }
            await Task.detached { await session.end() }.value
            await Task.detached { try? await fixture.control.reset() }.value
            _ = await Task.detached { try? await seeder.runGitScript(cleanup) }.value
            throw error
        }
    }

    // MARK: Large Checkout

    static let largeCheckoutFileCount = 3_500
    static let largePatchLineCount = 20_000

    struct LinkRoute: Sendable {
        let label: String
        let settings: SSHTransportSettings
        var profile: WeakNetworkProfile? = nil
    }

    private func readLargeChanges(
        over route: LinkRoute,
        fixture: WeakNetworkFixture,
        topLevel: String,
        reportSizes: Bool
    ) async throws {
        var settings = route.settings
        settings.gitExecTimeout = .seconds(60)
        if route.profile != nil {
            settings.connectTimeout = .seconds(30)
        }
        let transport = try await HeelerSSHTransport.connect(settings: settings)
        do {
            try await measureLargeChangesRead(
                using: transport,
                over: route,
                fixture: fixture,
                topLevel: topLevel,
                reportSizes: reportSizes)
            try await transport.close()
        } catch {
            try? await transport.close()
            throw error
        }
    }

    private func measureLargeChangesRead(
        using transport: HeelerSSHTransport,
        over route: LinkRoute,
        fixture: WeakNetworkFixture,
        topLevel: String,
        reportSizes: Bool
    ) async throws {
        let deadline = SSHTransportSettings.defaultGitExecTimeout
        let isImpaired = route.profile != nil

        let beforeChanges = try await fixture.control.stats()
        let changes = try await Self.hostTimedRead(on: transport) { nonce in
            GitProbe.changesScript(directory: topLevel, nonce: nonce)
        } parse: { stdout, stderr, nonce in
            try GitProbe.parseChanges(stdout: stdout, stderr: stderr, nonce: nonce)
        }
        let read = changes.value
        let changesWire = try await fixture.control.stats().bytesToClient
            - beforeChanges.bytesToClient
        #expect(read.changes.isStatusTruncated, "\(route.label): the status should hit its cap")
        #expect(read.changes.listedFiles.count == CheckoutChanges.displayLimit, "\(route.label)")
        #expect(
            changes.elapsed - changes.host < deadline,
            "\(route.label): the Changes read took \(changes.elapsed), \(changes.host) of it the Host's own run, leaving more than the \(deadline) git deadline")
        #expect(
            changes.host < Self.hostRunLimit,
            "\(route.label): the Host's own run of the Changes script took \(changes.host)")
        print(
            "[changes-field] route=\(route.label) read=changes"
                + " elapsed=\(ChangesFieldMeasurement.milliseconds(changes.elapsed))"
                + " host=\(ChangesFieldMeasurement.milliseconds(changes.host))"
                + " wire-bytes=\(isImpaired ? String(changesWire) : "-")"
                + " files=\(read.changes.files.count)")

        let request = FilePatchRequest(
            topLevel: Data(topLevel.utf8), path: Data("large.txt".utf8),
            isUntracked: false, limit: .extended)
        let beforePatch = try await fixture.control.stats()
        let patchRead = try await Self.hostTimedRead(on: transport) { nonce in
            GitProbe.patchScript(request, nonce: nonce)
        } parse: { stdout, stderr, nonce in
            try GitProbe.parsePatch(stdout: stdout, stderr: stderr, nonce: nonce, request: request)
        }
        let patch = patchRead.value
        let patchWire = try await fixture.control.stats().bytesToClient - beforePatch.bytesToClient
        #expect(patch.isTruncated, "\(route.label): the patch should hit the Load More cap")
        #expect(
            patchRead.elapsed - patchRead.host < deadline,
            "\(route.label): the patch read took \(patchRead.elapsed), \(patchRead.host) of it the Host's own run, leaving more than the \(deadline) git deadline")
        #expect(
            patchRead.host < Self.hostRunLimit,
            "\(route.label): the Host's own run of the patch script took \(patchRead.host)")
        if reportSizes {
            print(
                "[changes-field] sizes files=\(Self.largeCheckoutFileCount + 1)"
                    + " changes-output-bytes=\(changes.stdoutByteCount)"
                    + " patch-extended-output-bytes=\(patchRead.stdoutByteCount)"
                    + " status-cap=\(GitProbe.Cap.status) numstat-cap=\(GitProbe.Cap.numstat)"
                    + " patch-extended-cap=\(GitProbe.Cap.patchExtended)")
        }
        print(
            "[changes-field] route=\(route.label) read=patch-extended"
                + " elapsed=\(ChangesFieldMeasurement.milliseconds(patchRead.elapsed))"
                + " host=\(ChangesFieldMeasurement.milliseconds(patchRead.host))"
                + " wire-bytes=\(isImpaired ? String(patchWire) : "-")"
                + " lines=\(patch.files.flatMap(\.hunks).flatMap(\.lines).count)")
    }

    private static func hostTimedRead<Value>(
        on transport: HeelerSSHTransport,
        script: (_ nonce: String) -> Data,
        parse: (_ stdout: Data, _ stderr: Data, _ nonce: String) throws -> Value
    ) async throws -> (value: Value, elapsed: Duration, host: Duration, stdoutByteCount: Int) {
        let nonce = GitProbe.makeNonce()
        let timed = Data("""
            __heeler_field_out=$(mktemp "${TMPDIR:-/tmp}/heeler-field.XXXXXX") || exit 1
            __heeler_field_t0=$(\(hostClock))
            {

            """.utf8)
            + script(nonce)
            + Data("""

                } >"$__heeler_field_out"
                __heeler_field_t1=$(\(hostClock))
                cat "$__heeler_field_out"
                rm -f "$__heeler_field_out"
                printf '\\n%s%s,%s\\n' '\(hostTimeMarker)' "$__heeler_field_t0" "$__heeler_field_t1" >&2

                """.utf8)
        let (result, elapsed) = try await ChangesFieldMeasurement.timed {
            try await transport.runGitScript(timed)
        }
        let marker = try #require(
            result.stderr.range(of: Data("\n\(hostTimeMarker)".utf8), options: .backwards),
            "the Host reported no run time")
        let clocks = String(decoding: result.stderr[marker.upperBound...], as: UTF8.self)
            .split(separator: "\n").first?.split(separator: ",").compactMap { Int64($0) } ?? []
        let started = try #require(clocks.first, "the Host's start clock was unreadable")
        let ended = try #require(clocks.dropFirst().first, "the Host's end clock was unreadable")
        let host = Duration.milliseconds(ended - started)
        let stderr = result.stderr[..<marker.lowerBound]
        return (try parse(result.stdout, Data(stderr), nonce), elapsed, host, result.stdout.count)
    }

    private static let hostRunLimit = Duration.seconds(30)

    private static let hostClock =
        "/usr/bin/perl -MTime::HiRes=time -e 'printf \"%d\", time * 1000'"
    private static let hostTimeMarker = "__FIELD_HOST_CLOCKS__="

    private static func largeCheckoutScript(root: String) -> Data {
        Data(
            """
            {
            set -e
            r=\(root)
            mkdir -p "$r/repo"
            cd "$r/repo"
            git init -q .
            git symbolic-ref HEAD refs/heads/main
            orig_blob=$(printf 'original\\n' | git hash-object -w --stdin)
            large_blob=$(awk -v n=\(largePatchLineCount) -v text=original 'BEGIN {
              for (i = 0; i < n; i++) printf "%s line %06d of the generated patch measurement file\\n", text, i
            }' | git hash-object -w --stdin)
            {
              awk -v n=\(largeCheckoutFileCount) -v blob="$orig_blob" 'BEGIN {
                for (i = 0; i < n; i++) {
                  printf "100644 blob %s\\td%02d/workspace-module-source-changed-file-with-a-realistic-name-%05d.txt\\n", blob, i % 50, i
                }
              }'
              printf '100644 blob %s\\tlarge.txt\\n' "$large_blob"
            } | git update-index --index-info
            tree=$(git write-tree)
            commit=$(GIT_AUTHOR_NAME=Heeler GIT_AUTHOR_EMAIL=fixture@heeler.invalid GIT_COMMITTER_NAME=Heeler GIT_COMMITTER_EMAIL=fixture@heeler.invalid git commit-tree "$tree" -m 'Seed the large Checkout')
            git update-ref refs/heads/main "$commit"
            awk 'BEGIN { for (d = 0; d < 50; d++) printf "d%02d\\n", d }' | xargs mkdir -p
            awk -v n=\(largeCheckoutFileCount) -v text=changed 'BEGIN {
              for (i = 0; i < n; i++) {
                f = sprintf("d%02d/workspace-module-source-changed-file-with-a-realistic-name-%05d.txt", i % 50, i)
                print text > f
                close(f)
              }
            }'
            awk -v n=\(largePatchLineCount) -v text=changed 'BEGIN {
              for (i = 0; i < n; i++) printf "%s line %06d of the generated patch measurement file\\n", text, i
            }' > large.txt
            printf '__FIELD_TOP__=%s\\n' "$(pwd -P)"
            } </dev/null

            """.utf8)
    }

    // MARK: Slow Checkout

    /// `slow.dat` is stat-dirty but unchanged, so status re-hashes it through
    /// its clean filter, which sleeps far past any git deadline.
    private static func slowFilterCheckoutScript(root: String) -> Data {
        Data(
            """
            {
            set -e
            r=\(root)
            mkdir -p "$r/repo"
            cd "$r/repo"
            git init -q .
            git symbolic-ref HEAD refs/heads/main
            printf 'content behind a clean filter\\n' > slow.dat
            git add slow.dat
            git -c user.name=Heeler -c user.email=fixture@heeler.invalid commit -q -m 'Seed the slow Checkout'
            printf 'slow.dat filter=slow\\n' > .gitattributes
            git config filter.slow.clean 'sleep 600; cat'
            touch -t 203001010000 slow.dat
            printf '__FIELD_TOP__=%s\\n' "$(pwd -P)"
            } </dev/null

            """.utf8)
    }

    // MARK: Helpers

    private static func markedValue(_ key: String, in output: Data) -> String? {
        let prefix = "__FIELD_\(key)__="
        return String(decoding: output, as: UTF8.self)
            .split(separator: "\n")
            .first { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count)) }
    }

    @discardableResult
    private static func waitUntil(
        _ comment: Comment,
        timeout: Duration = .seconds(15),
        condition: @Sendable () async -> Bool
    ) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        let satisfied = await condition()
        #expect(satisfied, comment)
        return satisfied
    }

    private actor DialCounter {
        private(set) var count = 0

        func record() { count += 1 }
    }

    private actor SessionStatusLog {
        private var statuses: [EventsSessionStatus] = []

        func append(_ status: EventsSessionStatus) { statuses.append(status) }

        func contains(_ status: EventsSessionStatus) -> Bool { statuses.contains(status) }

        var hasReconnected: Bool {
            statuses.contains { if case .reconnecting = $0 { true } else { false } }
        }
    }
}
