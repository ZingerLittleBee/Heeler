import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
@testable import HeelerTransport
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport

/// Conforms to the seam alone, so every call lands on the seam's own default
/// and proves herdr-core code can adopt it without the Herdr TUI `Transport`.
private struct BareHostServices: HostServices {}
private struct BareNotificationFiles: HostNotificationFiles {}

@Suite("Host services seam")
struct HostServicesSeamTests {
    private let services = BareHostServices()
    private let range = RemoteFileRange(path: "/home/dev/transcript.jsonl", offset: 0, maxBytes: 16)
    private let topLevel = Data("/home/dev/src/app".utf8)

    @Test func chatFileReadsDeclineWithoutALinkFailure() async throws {
        let chat = TransportError.hostFeatureUnavailable(feature: "Chat")
        let session = try #require(OpenCodeSessionID("ses_0a1b2c3d4e5fK2mN8pQ4rT6vX9"))

        await #expect(throws: chat) { _ = try await services.readHostFileRange(range) }
        await #expect(throws: chat) { _ = try await services.fileStatus(atPath: "/home/dev") }
        await #expect(throws: chat) {
            _ = try await services.listFiles(RemoteFileListingRequest(directory: "/home/dev"))
        }
        await #expect(throws: chat) { _ = try await services.hostHomeDirectory() }
        await #expect(throws: chat) {
            _ = try await services.queryOpenCode(
                OpenCodeQuery(session: session, kind: .tail(budget: 1)))
        }
    }

    @Test func changesStateThatGitIsUnavailable() async {
        await #expect(throws: ChangesReadError.unavailable) {
            _ = try await services.listUntrackedDirectory(
                UntrackedDirectoryRequest(topLevel: topLevel, directory: Data("new/".utf8)))
        }
        await #expect(throws: ChangesReadError.unavailable) {
            _ = try await services.readChanges(ChangesReadRequest(directory: "/home/dev/src/app"))
        }
        await #expect(throws: ChangesReadError.unavailable) {
            _ = try await services.readFilePatch(
                FilePatchRequest(topLevel: topLevel, path: Data("a.swift".utf8), isUntracked: false))
        }
        await #expect(throws: ChangesReadError.unavailable) {
            _ = try await services.checkouts(for: ["/home/dev/src/app"])
        }
        await #expect(throws: ChangesReadError.unavailable) {
            _ = try await services.runGitCommand(
                GitCommand(arguments: ["status"], directory: "/home/dev/src/app", isMutation: false))
        }
    }
}

@Suite("Host notification files seam")
struct HostNotificationFilesSeamTests {
    private let files = BareNotificationFiles()

    @Test func agentUsageDeclinesAsAnUnavailableFeature() async {
        await #expect(throws: TransportError.hostFeatureUnavailable(feature: "Usage")) {
            _ = try await files.readAgentUsage(
                timeZone: "UTC", claudeLimits: false, codexLimits: true, agyLimits: true,
                pluginRoot: "/home/dev/plugin")
        }
    }
}
