import HeelerChatCore
import HeelerCore
import HeelerExtensionCore

package extension ConsoleStore {
    private static let imageFolderLimit = 24
    private static let imageFolderDepth = 5
    private static let imageFolders: Set<String> = [
        "app", "apps", "assets", "brand", "branding", "client", "docs", "electron", "favicon", "frontend", "icon",
        "icons", "image", "images", "img", "imgs", "ios", "landing", "logo", "logos", "macos", "media", "mobile",
        "public", "res", "resources", "site", "src", "src-tauri", "static", "ui", "web", "website", "webui", "www",
    ]

    func repositoryImages(in directory: String, on hostID: Host.ID) async throws -> RepositoryImageListing {
        if hostPlatforms[hostID] != .nativeWindows {
            let nonce = GitProbe.makeNonce()
            let script = GitProbe.repositoryImagesScript(directory: directory, nonce: nonce)
            let tracked = try? await gitExecGate(for: hostID).run {
                let result = try await self.runGitHubSeamScript(script, on: hostID)
                return try GitProbe.parseRepositoryImages(
                    stdout: result.stdout, stderr: result.stderr, nonce: nonce)
            }
            try Task.checkCancellation()
            if let tracked, !tracked.images.isEmpty { return tracked }
        }
        return RepositoryImageListing(root: directory, images: try await folderImages(in: directory, on: hostID))
    }

    private func folderImages(in directory: String, on hostID: Host.ID) async throws -> [RepositoryImage] {
        let files = chatHostFiles(for: hostID)
        let name = directory.split(whereSeparator: { "/\\".contains($0) }).last?.lowercased()
        var images: [RepositoryImage] = []
        var folders = [""]
        var next = 0
        while next < folders.count, next < Self.imageFolderLimit {
            try Task.checkCancellation()
            let folder = folders[next]
            next += 1
            let listing: RemoteFileListing?
            do {
                listing = try await files.list(
                    RemoteFileListingRequest(
                        directory: folder.isEmpty ? directory : RemoteFilePath.join(directory, folder),
                        kinds: [.directory, .regular], maximumEntries: 300))
            } catch TransportError.hostFileUnreadable where !folder.isEmpty {
                continue
            }
            for entry in listing?.entries ?? [] {
                let path = folder.isEmpty ? entry.name : "\(folder)/\(entry.name)"
                let lowercased = entry.name.lowercased()
                if entry.status.kind == .directory {
                    guard path.split(separator: "/").count <= Self.imageFolderDepth,
                        Self.imageFolders.contains(lowercased) || lowercased == name
                            || [".xcassets", ".appiconset", ".iconset"].contains(where: lowercased.hasSuffix)
                    else { continue }
                    folders.append(path)
                } else if RepositoryIconFinder.suffixes.contains(where: lowercased.hasSuffix) {
                    images.append(RepositoryImage(path: path, size: entry.status.size))
                }
            }
        }
        return images
    }
}
