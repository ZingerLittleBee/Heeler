import Foundation

import HeelerCore
import HeelerChatCore
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif

/// A Host's text files for a harness edit: reads and the compare-and-swap replace
/// over a dictionary, recording every replace that wrote. Everything else keeps
/// the seam's refusal.
package actor InMemoryHostFiles: HostServices {
    package struct Write: Equatable {
        package let path: String
        package let contents: Data?

        package init(path: String, contents: Data?) {
            self.path = path
            self.contents = contents
        }
    }

    package private(set) var files: [String: Data]
    package private(set) var writes: [Write] = []
    /// The folders a folder step made and hasn't removed.
    package private(set) var folders: Set<String> = []
    /// Everything that changed the Host, in order.
    package private(set) var journal: [String] = []
    private var beforeReadOf: [String: @Sendable (InMemoryHostFiles) async throws -> Void] = [:]
    private var beforeReplaceOf: [String: @Sendable (InMemoryHostFiles) async -> Void] = [:]
    private var folderFailure: (any Error)?
    package private(set) var replaceCalls = 0
    private var beforeNextReplace: (@Sendable (InMemoryHostFiles) async -> Void)?
    private var afterEveryChange: (@Sendable (InMemoryHostFiles) async -> Void)?
    private var failure: (any Error)?
    private var lostReplaceAnswer: (any Error)?
    private var losesConnectionWithAnswer = false
    private var replaceFailure: (any Error)?
    private let home: String

    package init(files: [String: Data] = [:], home: String = "/home/dev") {
        self.files = files
        self.home = home
    }

    package func set(_ path: String, _ contents: Data?) {
        files[path] = contents
    }

    package func clearJournal() {
        journal = []
    }

    /// Runs once, before the next read of this path answers.
    package func onRead(of path: String, _ step: @escaping @Sendable (InMemoryHostFiles) async throws -> Void) {
        beforeReadOf[path] = step
    }

    /// Runs once, before the next replace of this path compares.
    package func onReplace(of path: String, _ change: @escaping @Sendable (InMemoryHostFiles) async -> Void) {
        beforeReplaceOf[path] = change
    }

    /// Runs after every change made through the seam, as a program on the Host
    /// that rewrites its files when it sees one would.
    package func whileRunning(_ program: @escaping @Sendable (InMemoryHostFiles) async -> Void) {
        afterEveryChange = program
    }

    /// Every folder step fails with this before it does anything.
    package func setFolderFailure(_ failure: (any Error)?) {
        folderFailure = failure
    }

    package func createHostFolder(path: String) async throws {
        if let folderFailure { throw folderFailure }
        guard !folders.contains(path) else { return }
        folders.insert(path)
        journal.append("mkdir \(path)")
    }

    /// One that holds anything stays, as `rmdir` leaves it.
    package func removeEmptyHostFolder(path: String) async throws {
        if let folderFailure { throw folderFailure }
        guard folders.contains(path), !files.keys.contains(where: { $0.hasPrefix("\(path)/") }) else { return }
        folders.remove(path)
        journal.append("rmdir \(path)")
        await afterEveryChange?(self)
    }

    /// Runs once, after a read and before the next replace compares.
    package func onNextReplace(_ change: @escaping @Sendable (InMemoryHostFiles) async -> Void) {
        beforeNextReplace = change
    }

    package func setFailure(_ failure: (any Error)?) {
        self.failure = failure
    }

    /// The next replace takes effect and its answer is lost, with this as the
    /// error. With `andConnection`, everything after it fails the same way until
    /// `setFailure(nil)`.
    package func loseNextReplaceAnswer(_ failure: any Error, andConnection: Bool = false) {
        lostReplaceAnswer = failure
        losesConnectionWithAnswer = andConnection
    }

    /// Every replace fails with this before it writes, while reads still work.
    package func setReplaceFailure(_ failure: (any Error)?) {
        replaceFailure = failure
    }

    package func hostHomeDirectory() async throws -> String { home }

    package func readHostFileRange(_ range: RemoteFileRange) async throws -> RemoteFileSlice {
        if let step = beforeReadOf.removeValue(forKey: range.path) { try await step(self) }
        if let failure { throw failure }
        guard let file = files[range.path] else { return RemoteFileSlice(data: Data(), length: nil) }
        let start = min(Int(range.offset), file.count)
        return RemoteFileSlice(
            data: file[start..<min(start + range.maxBytes, file.count)], length: UInt64(file.count))
    }

    package func replaceHostTextFile(path: String, expected: Data?, contents: Data?) async throws {
        replaceCalls += 1
        if let change = beforeNextReplace {
            beforeNextReplace = nil
            await change(self)
        }
        if let change = beforeReplaceOf.removeValue(forKey: path) { await change(self) }
        if let failure { throw failure }
        if let replaceFailure { throw replaceFailure }
        guard files[path] == expected else { throw HostTextFileError.changedSinceRead }
        files[path] = contents
        writes.append(Write(path: path, contents: contents))
        journal.append("\(contents == nil ? "remove" : "write") \(path)")
        await afterEveryChange?(self)
        if let lost = lostReplaceAnswer {
            lostReplaceAnswer = nil
            if losesConnectionWithAnswer { failure = lost }
            throw lost
        }
    }
}
