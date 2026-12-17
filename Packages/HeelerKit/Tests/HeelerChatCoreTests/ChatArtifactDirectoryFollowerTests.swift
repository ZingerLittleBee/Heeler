import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerChatCoreTestSupport

@Suite("ChatArtifactDirectoryFollower Antigravity URL artifacts")
struct ChatArtifactDirectoryFollowerTests {
    private static let sessionID = "11111111-2222-3333-4444-555555555555"
    private static let root = "/home/dev/.gemini/antigravity"
    private static let brainDir = "\(root)/brain/\(sessionID)"
    private static let transcriptPath = "\(brainDir)/.system_generated/logs/transcript.jsonl"
    private static let settledDate = Date(timeIntervalSince1970: 1_780_000_100)

    private func pollAgy(
        follower: inout ChatArtifactDirectoryFollower,
        files: ChatHostFiles,
        limits: ChatArtifactDirectoryFollower.Limits = .init(),
        forceRefresh: Bool = true,
        at date: Date = settledDate
    ) async -> ChatArtifactDirectoryFollower.Result {
        await follower.poll(
            program: .agy,
            transcriptPath: Self.transcriptPath,
            sessionID: Self.sessionID,
            codexRoot: nil,
            isActive: true,
            hintMarker: 0,
            forceRefresh: forceRefresh,
            files: files,
            limits: limits,
            at: date,
            isCancellation: { $0 is CancellationError })
    }

    @Test("Valid .url.json emits a page webURL artifact without metadata")
    func validURLArtifactWithoutMetadata() async throws {
        let host = VirtualHostFiles()
        let path = "\(Self.brainDir)/Docs.url.json"
        await host.write(
            """
            {"url": "  https://example.com/docs?q=1  ", "title": "  API Docs  ", "description": "  Reference guide  "}
            """,
            at: path)

        var follower = ChatArtifactDirectoryFollower()
        let result = await pollAgy(follower: &follower, files: host.hostFiles())

        let expectedURL = try #require(URL(string: "https://example.com/docs?q=1"))
        let item = try #require(result.items.first)
        #expect(result.items.count == 1)
        #expect(result.failure == nil)
        #expect(item.id == ChatArtifact.webURLID(for: expectedURL))
        #expect(item.title == "API Docs")
        #expect(item.subtitle == "Reference guide")
        #expect(item.kind == .page)
        #expect(item.target == .webURL(url: expectedURL, sourcePath: path))
        #expect(item.source == .sessionDirectory)
        #expect(item.displayPath == "Docs.url.json")
        #expect(item.needsFeedback == false)
        #expect(item.updatedAt != nil)
    }

    @Test("Metadata supplies fallback subtitle, updatedAt, requestFeedback, and keeps userFacing false listed")
    func urlArtifactWithMetadataAndUserFacingFalse() async throws {
        let host = VirtualHostFiles()
        let urlPath = "\(Self.brainDir)/Spec Link.url.json"
        let metaPath = "\(urlPath).metadata.json"
        await host.write(#"{"url":"http://localhost:8080/spec","title":"   ","description":"   "}"#, at: urlPath)
        await host.write(
            """
            {
              "summary": "  Read-only reference spec  ",
              "updatedAt": "2026-12-01T12:34:56Z",
              "userFacing": false,
              "requestFeedback": true
            }
            """,
            at: metaPath)
        await host.write("internal", at: "\(Self.brainDir)/hidden.md")
        await host.write(#"{"userFacing":false}"#, at: "\(Self.brainDir)/hidden.md.metadata.json")

        var follower = ChatArtifactDirectoryFollower()
        let result = await pollAgy(follower: &follower, files: host.hostFiles())

        let expectedURL = try #require(URL(string: "http://localhost:8080/spec"))
        let expectedDate = try #require(ClaudeTranscriptProjection.date("2026-12-01T12:34:56Z"))
        #expect(result.items.count == 1)
        let item = try #require(result.items.first)
        #expect(item.id == ChatArtifact.webURLID(for: expectedURL))
        #expect(item.title == "Spec Link")
        #expect(item.subtitle == "Read-only reference spec")
        #expect(item.kind == .page)
        #expect(item.target == .webURL(url: expectedURL, sourcePath: urlPath))
        #expect(item.updatedAt == expectedDate)
        #expect(item.needsFeedback == true)
    }

    @Test("Description takes precedence over metadata summary and non-string optional fields fall back")
    func descriptionPrecedenceAndNonStringFields() async throws {
        let host = VirtualHostFiles()
        let urlPath = "\(Self.brainDir)/Q4 Review (Draft) - v2.URL.JSON"
        let metaPath = "\(urlPath).metadata.json"
        await host.write(#"{"url":"HTTPS://EXAMPLE.COM/report","title":123,"description":"Bookmark desc"}"#, at: urlPath)
        await host.write(#"{"summary":"Metadata summary"}"#, at: metaPath)

        let fallbackPath = "\(Self.brainDir)/Fallback Case.URL.JSON"
        await host.write(#"{"url":"https://example.com/fallback","description":false}"#, at: fallbackPath)

        var follower = ChatArtifactDirectoryFollower()
        let result = await pollAgy(follower: &follower, files: host.hostFiles())

        let byDisplayPath = Dictionary(uniqueKeysWithValues: result.items.compactMap { item in
            item.displayPath.map { ($0, item) }
        })
        let report = try #require(byDisplayPath["Q4 Review (Draft) - v2.URL.JSON"])
        #expect(report.title == "Q4 Review (Draft) - v2")
        #expect(report.subtitle == "Bookmark desc")
        #expect(report.kind == .page)

        let fallback = try #require(byDisplayPath["Fallback Case.URL.JSON"])
        #expect(fallback.title == "Fallback Case")
        #expect(fallback.subtitle == nil)
        #expect(fallback.kind == .page)
    }

    @Test("Whitespace-only filename stem falls back to full filename")
    func whitespaceOnlyStemFallsBackToEntryName() async throws {
        let host = VirtualHostFiles()
        let path = "\(Self.brainDir)/   .url.json"
        await host.write(#"{"url":"https://example.com/blank"}"#, at: path)

        var follower = ChatArtifactDirectoryFollower()
        let result = await pollAgy(follower: &follower, files: host.hostFiles())

        let item = try #require(result.items.first)
        #expect(item.title == "   .url.json")
        #expect(item.kind == .page)
    }

    @Test(
        "Disallowed schemes, hostless URLs, and malformed JSON fall back to hostFile",
        arguments: [
            #"{"url":"javascript:alert(1)","title":"XSS"}"#,
            #"{"url":"file:///etc/passwd"}"#,
            #"{"url":"ftp://example.com/archive.tar"}"#,
            #"{"url":"data:text/html,hi"}"#,
            #"{"url":"https://"}"#,
            #"{"url":"https:///path"}"#,
            #"{"title":"Missing URL"}"#,
            #"{not valid json"#,
        ]
    )
    func invalidOrUnsafeURLFallsBackToHostFile(payload: String) async throws {
        let host = VirtualHostFiles()
        let path = "\(Self.brainDir)/Bad.url.json"
        await host.write(payload, at: path)
        await host.write(#"{"url":"https://example.com/good","title":"Good"}"#, at: "\(Self.brainDir)/Good.url.json")

        var follower = ChatArtifactDirectoryFollower()
        let result = await pollAgy(follower: &follower, files: host.hostFiles())

        #expect(result.items.count == 2)
        let byPath = Dictionary(uniqueKeysWithValues: result.items.compactMap { item in
            item.displayPath.map { ($0, item) }
        })
        let bad = try #require(byPath["Bad.url.json"])
        #expect(bad.id == ChatArtifact.hostFileID(for: path))
        #expect(bad.kind == .file)
        #expect(bad.title == "Bad.url.json")
        if case .hostFile(let hostPath, _, _) = bad.target {
            #expect(hostPath == path)
        } else {
            Issue.record("Expected .hostFile fallback, got \(bad.target)")
        }
        let good = try #require(byPath["Good.url.json"])
        #expect(good.kind == .page)
    }

    @Test("Oversized .url.json is skipped without read or drain polling and falls back to hostFile")
    func oversizedURLArtifactFallsBackWithoutDraining() async throws {
        let host = VirtualHostFiles()
        let path = "\(Self.brainDir)/Huge.url.json"
        var limits = ChatArtifactDirectoryFollower.Limits()
        limits.agyMetadataMaxBytes = 32
        limits.metadataDrainInterval = 1
        limits.activeInterval = 10
        await host.write(
            #"{"url":"https://example.com/very-long-url-over-budget"}"#,
            at: path)

        var follower = ChatArtifactDirectoryFollower()
        let first = await pollAgy(follower: &follower, files: host.hostFiles(), limits: limits, forceRefresh: false)
        let readsAfterFirst = await host.reads
        #expect(readsAfterFirst.isEmpty)

        let item = try #require(first.items.first)
        #expect(item.id == ChatArtifact.hostFileID(for: path))
        #expect(item.kind == .file)

        await host.clearRecords()
        _ = await pollAgy(
            follower: &follower,
            files: host.hostFiles(),
            limits: limits,
            forceRefresh: false,
            at: Self.settledDate.addingTimeInterval(2))
        let listingsAtDrainInterval = await host.listings
        #expect(listingsAtDrainInterval.isEmpty)
    }

    @Test("Pending .url.json falls back to hostFile and drains on metadataDrainInterval")
    func pendingURLArtifactDrainsOnNextTick() async throws {
        let host = VirtualHostFiles()
        var limits = ChatArtifactDirectoryFollower.Limits()
        limits.agyMetadataReadsPerTick = 1
        limits.metadataDrainInterval = 1
        limits.activeInterval = 30

        let firstPath = "\(Self.brainDir)/A.url.json"
        let secondPath = "\(Self.brainDir)/B.url.json"
        await host.write(#"{"url":"https://example.com/a","title":"First"}"#, at: firstPath)
        await host.write(#"{"url":"https://example.com/b","title":"Second"}"#, at: secondPath)
        await host.write(#"{"userFacing":false}"#, at: "\(secondPath).metadata.json")

        var follower = ChatArtifactDirectoryFollower()
        let tick1 = await pollAgy(follower: &follower, files: host.hostFiles(), limits: limits, forceRefresh: false)
        let byPath1 = Dictionary(uniqueKeysWithValues: tick1.items.compactMap { item in
            item.displayPath.map { ($0, item) }
        })
        #expect(byPath1["A.url.json"]?.kind == .page)
        #expect(byPath1["B.url.json"]?.kind == .file)
        #expect(!follower.hasCompletedScan)

        let tick2 = await pollAgy(
            follower: &follower,
            files: host.hostFiles(),
            limits: limits,
            forceRefresh: false,
            at: Self.settledDate.addingTimeInterval(1))
        let byPath2 = Dictionary(uniqueKeysWithValues: tick2.items.compactMap { item in
            item.displayPath.map { ($0, item) }
        })
        #expect(byPath2["A.url.json"]?.kind == .page)
        #expect(byPath2["B.url.json"]?.kind == .page)
        #expect(byPath2["B.url.json"]?.title == "Second")
        #expect(follower.hasCompletedScan)
    }

    @Test("Duplicate URLs keep the newer bookmark with combined needsFeedback and no duplicate IDs")
    func duplicateURLsDeduplicated() async throws {
        let host = VirtualHostFiles()
        let olderPath = "\(Self.brainDir)/a-older.url.json"
        let newerPath = "\(Self.brainDir)/b-newer.url.json"
        await host.write(#"{"url":"https://example.com/shared","title":"Old Title","description":"Old desc"}"#, at: olderPath)
        await host.write(#"{"requestFeedback":true}"#, at: "\(olderPath).metadata.json")
        await host.write(#"{"url":"https://example.com/shared","title":"New Title","description":"New desc"}"#, at: newerPath)

        var follower = ChatArtifactDirectoryFollower()
        let result = await pollAgy(follower: &follower, files: host.hostFiles())

        let expectedURL = try #require(URL(string: "https://example.com/shared"))
        #expect(result.items.count == 1)
        let item = try #require(result.items.first)
        #expect(item.id == ChatArtifact.webURLID(for: expectedURL))
        #expect(item.title == "New Title")
        #expect(item.subtitle == "New desc")
        #expect(item.displayPath == "b-newer.url.json")
        #expect(item.target == .webURL(url: expectedURL, sourcePath: newerPath))
        #expect(item.needsFeedback == true)

        let merged = ChatArtifactMerger.merge(
            transcript: [
                ChatArtifact(
                    id: ChatArtifact.webURLID(for: expectedURL),
                    title: "Transcript Title",
                    kind: .page,
                    target: .webURL(url: expectedURL, sourcePath: nil),
                    source: .transcript)
            ],
            earlier: [],
            directory: result.items)
        #expect(merged.count == 1)
    }

    @Test("Cache reuses settled reads, invalidates on edit, drops stale URL on bad edit, and prunes on removal")
    func cacheLifecycleAndInvalidation() async throws {
        let host = VirtualHostFiles()
        let goodPath = "\(Self.brainDir)/Site.url.json"
        let badPath = "\(Self.brainDir)/Broken.url.json"
        await host.write(#"{"url":"https://example.com/v1","title":"V1"}"#, at: goodPath)
        await host.write(#"{broken"#, at: badPath)

        var follower = ChatArtifactDirectoryFollower()
        let first = await pollAgy(follower: &follower, files: host.hostFiles())
        let firstReads = await host.reads
        #expect(firstReads.count == 2)
        #expect(first.items.first(where: { $0.displayPath == "Site.url.json" })?.title == "V1")

        await host.clearRecords()
        let second = await pollAgy(follower: &follower, files: host.hostFiles())
        let secondReads = await host.reads
        #expect(secondReads.isEmpty)
        #expect(second.items == first.items)

        await host.write(#"{"url":"javascript:alert(1)","title":"Bad"}"#, at: goodPath)
        let afterUnsafeEdit = await pollAgy(follower: &follower, files: host.hostFiles())
        let edited = try #require(afterUnsafeEdit.items.first(where: { $0.displayPath == "Site.url.json" }))
        #expect(edited.id == ChatArtifact.hostFileID(for: goodPath))
        #expect(edited.kind == .file)

        await host.write(#"{"url":"https://example.com/v2","title":"V2"}"#, at: goodPath)
        let afterValidEdit = await pollAgy(follower: &follower, files: host.hostFiles())
        let updated = try #require(afterValidEdit.items.first(where: { $0.displayPath == "Site.url.json" }))
        #expect(updated.title == "V2")
        #expect(updated.kind == .page)

        let unsettledHost = VirtualHostFiles()
        let unsettledPath = "\(Self.brainDir)/Fresh.url.json"
        await unsettledHost.write(#"{"url":"https://example.com/fresh","title":"Fresh"}"#, at: unsettledPath)
        let unsettledDate = Date(timeIntervalSince1970: 1_780_000_000)
        var unsettledFollower = ChatArtifactDirectoryFollower()
        _ = await pollAgy(follower: &unsettledFollower, files: unsettledHost.hostFiles(), at: unsettledDate)
        await unsettledHost.clearRecords()
        _ = await pollAgy(follower: &unsettledFollower, files: unsettledHost.hostFiles(), at: unsettledDate)
        let unsettledReads = await unsettledHost.reads
        #expect(unsettledReads.count == 1)

        var tinyLimits = ChatArtifactDirectoryFollower.Limits()
        tinyLimits.agyMetadataMaxBytes = 40
        await host.write(#"{"url":"https://example.com/too-large-payload-here"}"#, at: goodPath)
        let afterOversized = await pollAgy(follower: &follower, files: host.hostFiles(), limits: tinyLimits)
        let oversized = try #require(afterOversized.items.first(where: { $0.displayPath == "Site.url.json" }))
        #expect(oversized.kind == .file)

        let reAddPath = "\(Self.brainDir)/ReAdd.url.json"
        await host.write(#"{"url":"https://example.com/readd","title":"ReAdd"}"#, at: reAddPath)
        _ = await pollAgy(follower: &follower, files: host.hostFiles())
        let realFiles = host.hostFiles()
        let hidingReAdd = ChatHostFiles(
            status: realFiles.status,
            list: { request in
                guard let listing = try await realFiles.list(request) else { return nil }
                return RemoteFileListing(
                    entries: listing.entries.filter { $0.name != "ReAdd.url.json" },
                    truncated: listing.truncated,
                    scanIncomplete: listing.scanIncomplete)
            },
            read: realFiles.read,
            home: realFiles.home)
        _ = await pollAgy(follower: &follower, files: hidingReAdd)
        await host.clearRecords()
        _ = await pollAgy(follower: &follower, files: realFiles)
        let reAddReads = await host.reads
        #expect(reAddReads.contains(where: { $0.path == reAddPath }))
    }

    @Test("Pending edit does not serve stale cached URL before re-reading")
    func pendingEditFallsBackInsteadOfServingStaleURL() async throws {
        let host = VirtualHostFiles()
        let firstPath = "\(Self.brainDir)/A.url.json"
        let secondPath = "\(Self.brainDir)/B.url.json"
        await host.write(#"{"url":"https://example.com/a","title":"A"}"#, at: firstPath)
        await host.write(#"{"url":"https://example.com/b-old","title":"B Old"}"#, at: secondPath)

        var follower = ChatArtifactDirectoryFollower()
        _ = await pollAgy(follower: &follower, files: host.hostFiles())

        await host.write(#"{"url":"https://example.com/a-new","title":"A New"}"#, at: firstPath)
        await host.write(#"{"url":"https://example.com/b-new","title":"B New"}"#, at: secondPath)

        var limits = ChatArtifactDirectoryFollower.Limits()
        limits.agyMetadataReadsPerTick = 1
        let tick1 = await pollAgy(follower: &follower, files: host.hostFiles(), limits: limits)
        let byPath1 = Dictionary(uniqueKeysWithValues: tick1.items.compactMap { item in
            item.displayPath.map { ($0, item) }
        })
        #expect(byPath1["A.url.json"]?.title == "A New")
        #expect(byPath1["B.url.json"]?.kind == .file)

        let tick2 = await pollAgy(follower: &follower, files: host.hostFiles(), limits: limits)
        let byPath2 = Dictionary(uniqueKeysWithValues: tick2.items.compactMap { item in
            item.displayPath.map { ($0, item) }
        })
        #expect(byPath2["B.url.json"]?.title == "B New")
        #expect(byPath2["B.url.json"]?.kind == .page)
    }

    @Test("Pending unsettled edit with identical fingerprint falls back to hostFile")
    func pendingUnsettledSameFingerprintFallsBackToHostFile() async throws {
        let host = VirtualHostFiles()
        let firstPath = "\(Self.brainDir)/A.url.json"
        let secondPath = "\(Self.brainDir)/B.url.json"
        let oldData = Data(#"{"url":"https://example.com/b","title":"B"}"#.utf8)
        let badData = Data(#"{"url":"javascript:alert(1)  ","title":"B"}"#.utf8)
        #expect(oldData.count == badData.count)
        await host.write(#"{"url":"https://example.com/a","title":"A"}"#, at: firstPath)
        await host.write(oldData, at: secondPath)

        let unsettledDate = Date(timeIntervalSince1970: 1_780_000_000)
        var follower = ChatArtifactDirectoryFollower()
        let tick1 = await pollAgy(follower: &follower, files: host.hostFiles(), at: unsettledDate)
        let byPath1 = Dictionary(uniqueKeysWithValues: tick1.items.compactMap { item in
            item.displayPath.map { ($0, item) }
        })
        #expect(byPath1["B.url.json"]?.kind == .page)

        await host.replaceKeepingTime(badData, at: secondPath)

        var limits = ChatArtifactDirectoryFollower.Limits()
        limits.agyMetadataReadsPerTick = 1
        limits.metadataDrainInterval = 1
        limits.activeInterval = 30
        let tick2 = await pollAgy(
            follower: &follower,
            files: host.hostFiles(),
            limits: limits,
            at: unsettledDate)
        let byPath2 = Dictionary(uniqueKeysWithValues: tick2.items.compactMap { item in
            item.displayPath.map { ($0, item) }
        })
        #expect(byPath2["A.url.json"]?.kind == .page)
        let pendingB = try #require(byPath2["B.url.json"])
        #expect(pendingB.id == ChatArtifact.hostFileID(for: secondPath))
        #expect(pendingB.kind == .file)

        await host.clearRecords()
        limits.agyMetadataReadsPerTick = 2
        let tick3 = await pollAgy(
            follower: &follower,
            files: host.hostFiles(),
            limits: limits,
            forceRefresh: false,
            at: unsettledDate.addingTimeInterval(1))
        let reads3 = await host.reads
        #expect(reads3.contains(where: { $0.path == secondPath }))
        let byPath3 = Dictionary(uniqueKeysWithValues: tick3.items.compactMap { item in
            item.displayPath.map { ($0, item) }
        })
        #expect(byPath3["B.url.json"]?.id == ChatArtifact.hostFileID(for: secondPath))
        #expect(byPath3["B.url.json"]?.kind == .file)
    }

    @Test("Directory disappearing clears URL cache")
    func missingDirectoryClearsCache() async throws {
        let host = VirtualHostFiles()
        let path = "\(Self.brainDir)/Gone.url.json"
        await host.write(#"{"url":"https://example.com/gone","title":"Gone"}"#, at: path)

        var follower = ChatArtifactDirectoryFollower()
        let first = await pollAgy(follower: &follower, files: host.hostFiles())
        #expect(first.items.count == 1)

        var missingFollower = follower
        let empty = await missingFollower.poll(
            program: .agy,
            transcriptPath: Self.transcriptPath,
            sessionID: Self.sessionID,
            codexRoot: nil,
            isActive: true,
            hintMarker: 0,
            forceRefresh: true,
            files: ChatHostFiles(
                status: { _ in nil },
                list: { _ in nil },
                read: { _ in RemoteFileSlice(data: Data(), length: nil) },
                home: { "/home/dev" }),
            at: Self.settledDate,
            isCancellation: { $0 is CancellationError })
        #expect(empty.items.isEmpty)

        await host.clearRecords()
        _ = await pollAgy(follower: &missingFollower, files: host.hostFiles())
        let readsAfterReturn = await host.reads
        #expect(readsAfterReturn.contains(where: { $0.path == path }))
    }

    @Test("Unreadable .url.json falls back to hostFile without hiding other artifacts while timeouts still throw")
    func unreadableBookmarkKeepsOtherArtifacts() async throws {
        let host = VirtualHostFiles()
        let lockedPath = "\(Self.brainDir)/Locked.url.json"
        let planPath = "\(Self.brainDir)/implementation_plan.md"
        await host.write(#"{"url":"https://example.com/locked","title":"Locked"}"#, at: lockedPath)
        await host.write("# Plan", at: planPath)

        let base = host.hostFiles()
        let deniedFiles = ChatHostFiles(
            status: base.status,
            list: base.list,
            read: { request in
                if request.path == lockedPath {
                    throw TransportError.hostFileUnreadable(status: 3)
                }
                return try await base.read(request)
            },
            home: base.home)

        var follower = ChatArtifactDirectoryFollower()
        let result = await pollAgy(follower: &follower, files: deniedFiles)
        #expect(result.failure == nil)
        #expect(follower.hasCompletedScan)
        #expect(result.items.contains { $0.displayPath == "implementation_plan.md" })
        let locked = try #require(result.items.first { $0.displayPath == "Locked.url.json" })
        #expect(locked.id == ChatArtifact.hostFileID(for: lockedPath))
        #expect(locked.kind == .file)

        await host.clearRecords()
        let cachedResult = await pollAgy(
            follower: &follower,
            files: base,
            forceRefresh: false,
            at: Self.settledDate.addingTimeInterval(60))
        #expect(await host.reads.isEmpty)
        #expect(cachedResult.items == result.items)

        let refreshedResult = await pollAgy(
            follower: &follower,
            files: base,
            forceRefresh: true,
            at: Self.settledDate.addingTimeInterval(61))
        let unlocked = try #require(refreshedResult.items.first { $0.displayPath == "Locked.url.json" })
        #expect(unlocked.kind == .page)
        #expect(unlocked.title == "Locked")

        let timeoutFiles = ChatHostFiles(
            status: base.status,
            list: base.list,
            read: { request in
                if request.path == lockedPath {
                    throw TransportError.hostFileTimedOut
                }
                return try await base.read(request)
            },
            home: base.home)
        var timeoutFollower = ChatArtifactDirectoryFollower()
        let timedOut = await pollAgy(follower: &timeoutFollower, files: timeoutFiles)
        #expect(!timeoutFollower.hasCompletedScan)
        #expect(timedOut.failure == nil)
        #expect(timedOut.items.isEmpty)
    }

    @Test("Bookmark reads do not consume metadata budget so hidden files stay hidden")
    func hiddenFileStaysHiddenBesideBookmarks() async throws {
        let host = VirtualHostFiles()
        await host.write(#"{"url":"https://example.com/1","title":"One"}"#, at: "\(Self.brainDir)/01.url.json")
        await host.write(#"{"url":"https://example.com/2","title":"Two"}"#, at: "\(Self.brainDir)/02.url.json")
        await host.write(#"{"url":"https://example.com/3","title":"Three"}"#, at: "\(Self.brainDir)/03.url.json")
        await host.write("visible", at: "\(Self.brainDir)/note.md")
        await host.write(#"{"summary":"Visible"}"#, at: "\(Self.brainDir)/note.md.metadata.json")
        await host.write("secret", at: "\(Self.brainDir)/hidden-note.md")
        await host.write(#"{"userFacing":false}"#, at: "\(Self.brainDir)/hidden-note.md.metadata.json")

        var follower = ChatArtifactDirectoryFollower()
        let result = await pollAgy(follower: &follower, files: host.hostFiles())
        #expect(!result.items.contains { $0.displayPath == "hidden-note.md" })
        #expect(result.items.filter { $0.kind == .page }.count == 3)
    }

    @Test("hasCompletedScan waits for pending bookmarks but not oversized metadata")
    func hasCompletedScanIgnoresOversizedMetadata() async throws {
        let host = VirtualHostFiles()
        var limits = ChatArtifactDirectoryFollower.Limits()
        limits.agyMetadataMaxBytes = 64
        await host.write(#"{"url":"https://example.com/ok","title":"Ok"}"#, at: "\(Self.brainDir)/ok.url.json")
        await host.write("plan", at: "\(Self.brainDir)/plan.md")
        await host.write(
            #"{"summary":""# + String(repeating: "x", count: 100) + #""}"#,
            at: "\(Self.brainDir)/plan.md.metadata.json")

        var follower = ChatArtifactDirectoryFollower()
        let result = await pollAgy(follower: &follower, files: host.hostFiles(), limits: limits)
        #expect(follower.hasCompletedScan)
        #expect(result.items.contains { $0.displayPath == "ok.url.json" && $0.kind == .page })
    }
}
