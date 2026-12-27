import Foundation
import Testing

@testable import HeelerCore
import HeelerCoreTestSupport

/// A Host's folders as the browser's lister sees them: each path answers what
/// the test last put there, and a held path waits until the test lets go.
private actor ScriptedFolders {
    private var listings: [String: RemoteDirectoryListing]
    private var failures: [String: TransportError] = [:]
    private var held: Set<String> = []
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]
    private(set) var listed: [String] = []
    private var answers: [String: Int] = [:]
    private(set) var created: [String] = []

    func answered(_ path: String) -> Int { answers[path] ?? 0 }

    func create(_ path: String) {
        created.append(path)
        listings[path] = RemoteDirectoryListing(directories: [], truncated: false)
        failures[path] = nil
    }

    init(_ listings: [String: [String]]) {
        self.listings = listings.mapValues { RemoteDirectoryListing(directories: $0, truncated: false) }
    }

    func set(_ path: String, _ directories: [String]) {
        listings[path] = RemoteDirectoryListing(directories: directories, truncated: false)
        failures[path] = nil
    }

    func fail(_ path: String, with error: TransportError) {
        failures[path] = error
    }

    func hold(_ path: String) { held.insert(path) }

    func release(_ path: String) {
        held.remove(path)
        for continuation in waiting.removeValue(forKey: path) ?? [] { continuation.resume() }
    }

    func isWaiting(on path: String) -> Bool { !(waiting[path] ?? []).isEmpty }

    func list(_ path: String) async throws -> RemoteDirectoryListing {
        listed.append(path)
        defer { answers[path, default: 0] += 1 }
        if held.contains(path) {
            await withCheckedContinuation { waiting[path, default: []].append($0) }
        }
        if let failure = failures[path] { throw failure }
        guard let listing = listings[path] else { throw TransportError.invalidDirectoryPath(path: path) }
        return listing
    }
}

@MainActor
@Suite("Remote directory browser")
struct RemoteDirectoryBrowserTests {
    private func browser(over folders: ScriptedFolders, home: String = "/home/dev") -> RemoteDirectoryBrowser {
        RemoteDirectoryBrowser(
            resolveHome: { home },
            list: { try await folders.list($0) })
    }

    private func waitUntil(
        _ comment: Comment, timeout: Duration = .seconds(15),
        sourceLocation: SourceLocation = #_sourceLocation,
        condition: () async -> Bool
    ) async throws {
        var budget = PollBudget(timeout)
        while budget.hasTimeLeft {
            if await condition() { break }
            try await budget.nextPoll()
        }
        #expect(await condition(), comment, sourceLocation: sourceLocation)
    }

    @Test func backShowsTheParentAtOnceAndThenWhatTheHostHasNow() async throws {
        let folders = ScriptedFolders(["/home/dev": ["code", "notes"], "/home/dev/code": ["app"]])
        let browser = browser(over: folders)
        browser.start()
        try await waitUntil("the home listing") { browser.directories == ["code", "notes"] }
        browser.enter("code")
        try await waitUntil("the code listing") { browser.directories == ["app"] }

        // A folder made on the Host while the browser was elsewhere.
        await folders.set("/home/dev", ["code", "notes", "scratch"])
        await folders.hold("/home/dev")
        browser.goBack()

        // The listing read before is on screen while the Host is asked again.
        #expect(browser.currentPath == "/home/dev")
        #expect(browser.directories == ["code", "notes"])
        #expect(!browser.isLoading)
        try await waitUntil("the re-read reaches the Host") { await folders.isWaiting(on: "/home/dev") }

        await folders.release("/home/dev")
        try await waitUntil("the new folder shows up") { browser.directories == ["code", "notes", "scratch"] }
        #expect(browser.currentPath == "/home/dev")
        #expect(browser.errorMessage == nil)
    }

    @Test func aRememberedFolderTheHostNoLongerListsIsNotShownFromMemoryAgain() async throws {
        let folders = ScriptedFolders(["/home/dev": ["code"], "/home/dev/code": ["app"]])
        let browser = browser(over: folders)
        browser.start()
        try await waitUntil("the home listing") { browser.directories == ["code"] }
        browser.enter("code")
        try await waitUntil("the code listing") { browser.directories == ["app"] }
        browser.goBack()
        try await waitUntil("home again") { browser.directories == ["code"] && !browser.isLoading }

        // The folder goes away on the Host.
        await folders.fail("/home/dev/code", with: .invalidDirectoryPath(path: "/home/dev/code"))
        browser.filter = "co"
        browser.enter("code")
        #expect(browser.directories == ["app"])
        try await waitUntil("the re-read fails") { browser.errorMessage != nil }

        // As any failed listing does, it leaves the folder it was asked from on screen.
        #expect(browser.currentPath == "/home/dev")
        #expect(browser.directories == ["code"])
        #expect(browser.filter == "co")
        #expect(!browser.isLoading)

        browser.enter("code")
        #expect(browser.isLoading)
        #expect(browser.currentPath == "/home/dev")
        try await waitUntil("the read fails again") { browser.errorMessage != nil }
        #expect(browser.directories == ["code"])
    }

    @Test func aRememberedListingKeepsTheFilterTypedWhileTheHostIsAskedAgain() async throws {
        let folders = ScriptedFolders(["/home/dev": ["code", "notes"], "/home/dev/code": ["app"]])
        let browser = browser(over: folders)
        browser.start()
        try await waitUntil("the home listing") { browser.directories == ["code", "notes"] }
        browser.enter("code")
        try await waitUntil("the code listing") { browser.directories == ["app"] }

        await folders.set("/home/dev", ["code", "notes", "notebooks"])
        await folders.hold("/home/dev")
        browser.goBack()
        #expect(browser.filter.isEmpty)
        browser.filter = "no"
        await folders.release("/home/dev")
        try await waitUntil("the re-read lands") { browser.directories == ["code", "notes", "notebooks"] }
        #expect(browser.filter == "no")
        #expect(browser.visibleDirectories(hidingDotFolders: false) == ["notes", "notebooks"])
    }

    @Test func aReReadLeftBehindByNavigationDoesNotForgetItsFolder() async throws {
        let folders = ScriptedFolders(["/home/dev": ["code"], "/home/dev/code": ["app"]])
        let browser = browser(over: folders)
        browser.start()
        try await waitUntil("the home listing") { browser.directories == ["code"] }
        browser.enter("code")
        try await waitUntil("the code listing") { browser.directories == ["app"] }
        browser.goBack()
        try await waitUntil("home again") { browser.directories == ["code"] && !browser.isLoading }

        // The re-read of code is still out when the user leaves; it then fails,
        // as a cancelled SSH read does.
        await folders.fail("/home/dev/code", with: .cancelled)
        await folders.hold("/home/dev/code")
        browser.enter("code")
        try await waitUntil("the re-read reaches the Host") { await folders.isWaiting(on: "/home/dev/code") }
        browser.goBack()
        let answered = await folders.answered("/home/dev/code")
        await folders.release("/home/dev/code")
        try await waitUntil("the left-behind read ends") { await folders.answered("/home/dev/code") == answered + 1 }
        await folders.set("/home/dev/code", ["app"])
        try await waitUntil("home again") { browser.currentPath == "/home/dev" && !browser.isLoading }

        browser.enter("code")
        #expect(browser.currentPath == "/home/dev/code")
        #expect(browser.directories == ["app"])
        #expect(!browser.isLoading)
        #expect(browser.errorMessage == nil)
    }

    @Test func creatingAFolderMakesItOnTheHostAndOpensIt() async throws {
        let folders = ScriptedFolders(["/home/dev": ["code"]])
        let browser = RemoteDirectoryBrowser(
            resolveHome: { "/home/dev" },
            list: { try await folders.list($0) },
            makeDirectory: { await folders.create($0) })
        browser.start()
        try await waitUntil("the home listing") { browser.directories == ["code"] }

        let error = await browser.createFolder(named: " scratch ")
        #expect(error == nil)
        #expect(await folders.created == ["/home/dev/scratch"])
        try await waitUntil("the new folder opens") {
            browser.currentPath == "/home/dev/scratch" && !browser.isLoading
        }
        #expect(browser.directories.isEmpty)
    }

    @Test func creatingAFolderRefusesBadNamesAndShowsAHostFailure() async throws {
        let folders = ScriptedFolders(["/home/dev": ["code"]])
        let browser = RemoteDirectoryBrowser(
            resolveHome: { "/home/dev" },
            list: { try await folders.list($0) },
            makeDirectory: { path in
                if path == "/home/dev/taken" {
                    throw TransportError.invalidDirectoryPath(path: path)
                }
                await folders.create(path)
            })
        browser.start()
        try await waitUntil("the home listing") { browser.directories == ["code"] }

        #expect(await browser.createFolder(named: "  ") != nil)
        #expect(await browser.createFolder(named: "a/b") != nil)
        #expect(await browser.createFolder(named: "..") != nil)
        #expect(await folders.created.isEmpty)

        let failure = await browser.createFolder(named: "taken")
        #expect(failure != nil)
        #expect(browser.currentPath == "/home/dev")
    }
}
