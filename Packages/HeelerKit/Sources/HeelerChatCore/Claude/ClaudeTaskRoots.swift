import CryptoKit
import Foundation
import HeelerCore

package actor ClaudeTaskRoots {
    private var names: [String]?

    package init() {}

    package func folder(transcriptPath: String, files: ChatHostFiles) async throws -> String? {
        if WindowsStagePath.windowsPath(fromSFTP: transcriptPath) != nil {
            return try await windowsFolder(transcriptPath: transcriptPath, files: files)
        }
        let cached = names
        if let cached {
            if let folder = try await existingFolder(in: cached, transcriptPath: transcriptPath, files: files) {
                return folder
            }
            if try await stillThere(cached, files: files) { return nil }
        }
        guard
            let listing = try await files.list(
                RemoteFileListingRequest(directory: "/tmp", kinds: [.directory], namePrefix: "claude-", maximumEntries: 32)
            )
        else { return nil }
        let listed = listing.entries.map(\.name)
        names = listed
        return try await existingFolder(in: listed, transcriptPath: transcriptPath, files: files)
    }

    private func stillThere(_ names: [String], files: ChatHostFiles) async throws -> Bool {
        for name in names {
            do {
                if let status = try await files.status(RemoteFilePath.join("/tmp", name)), status.kind == .directory {
                    return true
                }
            } catch TransportError.hostFileUnreadable(_) {
                continue
            }
        }
        return false
    }

    private func existingFolder(in names: [String], transcriptPath: String, files: ChatHostFiles) async throws -> String? {
        let folders = names.compactMap { name in
            ClaudeTranscriptLocation.taskOutputDirectory(
                temporaryDirectory: RemoteFilePath.join("/tmp", name), transcriptPath: transcriptPath)
        }
        return try await firstDirectory(of: folders, files: files)
    }

    private func windowsFolder(transcriptPath: String, files: ChatHostFiles) async throws -> String? {
        let root = RemoteFilePath.join(try await files.home(), "AppData", "Local", "Temp", "claude")
        let hashed = ClaudeTranscriptLocation.taskOutputDirectory(
            temporaryDirectory: root, transcriptPath: transcriptPath, projectFolder: Self.hashedProject)
        let plain = ClaudeTranscriptLocation.taskOutputDirectory(
            temporaryDirectory: root, transcriptPath: transcriptPath)
        return try await firstDirectory(of: [hashed, plain].compactMap(\.self), files: files)
    }

    private static func hashedProject(_ project: String) -> String {
        SHA256.hash(data: Data(project.lowercased().utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private func firstDirectory(of folders: [String], files: ChatHostFiles) async throws -> String? {
        for folder in folders {
            do {
                if let status = try await files.status(folder), status.kind == .directory { return folder }
            } catch TransportError.hostFileUnreadable(_) {
                continue
            }
        }
        return nil
    }
}
