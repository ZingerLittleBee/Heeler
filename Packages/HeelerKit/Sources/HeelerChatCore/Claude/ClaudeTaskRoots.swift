import Foundation
import HeelerCore

package actor ClaudeTaskRoots {
    private var names: [String]?

    package init() {}

    package func folder(transcriptPath: String, files: ChatHostFiles) async throws -> String? {
        let cached = names
        if let cached, let folder = try await existingFolder(in: cached, transcriptPath: transcriptPath, files: files) {
            return folder
        }
        guard
            let listing = try await files.list(
                RemoteFileListingRequest(directory: "/tmp", kinds: [.directory], namePrefix: "claude-", maximumEntries: 32)
            )
        else { return nil }
        let listed = listing.entries.map(\.name)
        names = listed
        if listed == cached { return nil }
        return try await existingFolder(in: listed, transcriptPath: transcriptPath, files: files)
    }

    private func existingFolder(in names: [String], transcriptPath: String, files: ChatHostFiles) async throws -> String? {
        for name in names {
            guard
                let folder = ClaudeTranscriptLocation.taskOutputDirectory(
                    temporaryDirectory: RemoteFilePath.join("/tmp", name), transcriptPath: transcriptPath)
            else { continue }
            do {
                if let status = try await files.status(folder), status.kind == .directory { return folder }
            } catch TransportError.hostFileUnreadable(_) {
                continue
            }
        }
        return nil
    }
}
