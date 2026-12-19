import Foundation
import Observation
import HeelerCore

/// A conversation the user keeps to reopen later. Only a pointer: the Host
/// holds the transcript, so a bookmark can outlive it.
package struct BookmarkedConversation: Codable, Hashable, Sendable, Identifiable {
    package let hostConnection: HostMachine.Connection
    package let program: String
    package let sessionID: String
    package var title: String?
    package var directory: String?
    package var accountDirectory: String?
    package let bookmarkedAt: Date

    package init(
        hostConnection: HostMachine.Connection,
        conversation: ResumableConversation,
        bookmarkedAt: Date
    ) {
        self.hostConnection = hostConnection
        program = conversation.program.rawValue
        sessionID = conversation.sessionID
        title = conversation.title
        directory = conversation.directory
        accountDirectory = conversation.accountDirectory
        self.bookmarkedAt = bookmarkedAt
    }

    /// Nil when a later version of Heeler bookmarked a program this one does not know.
    package var conversation: ResumableConversation? {
        guard let program = ResumableProgram(rawValue: program) else { return nil }
        return ResumableConversation(
            program: program, sessionID: sessionID, title: title, directory: directory,
            modified: nil, accountDirectory: accountDirectory)
    }

    package var id: ResumableConversation.ID { program + ":" + sessionID }
}

/// Bookmarks kept on this device, by Host connection and conversation. The
/// record is a plain pointer (Host, program, session id, folder, title) so
/// other lists of saved conversations can reuse it.
@MainActor
@Observable
package final class BookmarkedConversationStore {
    package static let defaultsKey = "resume.bookmarked-conversations"
    package static let maxEntries = 1_000
    private static let blobVersion = 1

    private struct PersistedBlob: Codable {
        let version: Int
        let entries: [BookmarkedConversation]
    }

    private struct EntryKey: Hashable {
        let hostConnection: HostMachine.Connection
        let conversationID: ResumableConversation.ID
    }

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var isLoaded = false
    /// Set when the saved bytes are from a version this one cannot read; they stay untouched.
    @ObservationIgnored private var keepsSavedBytes = false
    /// Newest first.
    @ObservationIgnored private var entries: [BookmarkedConversation] = []
    private var revision: UInt64 = 0

    package init(
        defaults: UserDefaults? = nil,
        now: @escaping () -> Date = { Date() }
    ) {
        self.defaults = defaults
        self.now = now
    }

    package func isBookmarked(
        _ conversationID: ResumableConversation.ID,
        on hostConnection: HostMachine.Connection
    ) -> Bool {
        _ = revision
        ensureLoaded()
        return entries.contains { $0.hostConnection == hostConnection && $0.id == conversationID }
    }

    /// This Host's bookmarks, newest first.
    package func bookmarks(on hostConnection: HostMachine.Connection) -> [BookmarkedConversation] {
        _ = revision
        ensureLoaded()
        return entries.filter { $0.hostConnection == hostConnection }
    }

    /// Adds the bookmark, or moves an existing one to the top with the newer title and folder.
    package func add(_ conversation: ResumableConversation, on hostConnection: HostMachine.Connection) {
        ensureLoaded()
        var entry = BookmarkedConversation(
            hostConnection: hostConnection, conversation: conversation, bookmarkedAt: now())
        if let previous = entries.first(where: { $0.hostConnection == hostConnection && $0.id == entry.id }) {
            entry.title = entry.title ?? previous.title
            entry.directory = entry.directory ?? previous.directory
            entry.accountDirectory = entry.accountDirectory ?? previous.accountDirectory
        }
        entries.removeAll { $0.hostConnection == hostConnection && $0.id == entry.id }
        entries.insert(entry, at: 0)
        if entries.count > Self.maxEntries { entries.removeLast(entries.count - Self.maxEntries) }
        changed()
    }

    package func remove(_ conversationID: ResumableConversation.ID, on hostConnection: HostMachine.Connection) {
        ensureLoaded()
        let before = entries.count
        entries.removeAll { $0.hostConnection == hostConnection && $0.id == conversationID }
        guard entries.count != before else { return }
        changed()
    }

    /// Drops every bookmark of a Host connection that was removed.
    package func removeAll(on hostConnection: HostMachine.Connection) {
        ensureLoaded()
        let before = entries.count
        entries.removeAll { $0.hostConnection == hostConnection }
        guard entries.count != before else { return }
        changed()
    }

    private func changed() {
        persist()
        revision &+= 1
    }

    private func ensureLoaded() {
        guard !isLoaded else { return }
        isLoaded = true
        guard let data = defaults?.data(forKey: Self.defaultsKey) else { return }
        guard let blob = try? JSONDecoder().decode(PersistedBlob.self, from: data),
            blob.version == Self.blobVersion
        else {
            keepsSavedBytes = true
            return
        }
        entries = blob.entries
    }

    private func persist() {
        guard let defaults, !keepsSavedBytes else { return }
        let blob = PersistedBlob(version: Self.blobVersion, entries: entries)
        if let data = try? JSONEncoder().encode(blob) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}
