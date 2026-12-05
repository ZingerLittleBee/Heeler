import Foundation

package enum ChatImagePath {
    package static func resolve(_ value: String?, cwd: String?, home: String? = nil) -> String? {
        guard let value, !value.isEmpty else { return nil }
        if value.lowercased().hasPrefix("file:") {
            guard let url = URL(string: value), url.isFileURL,
                url.host == nil || url.host == "" || url.host?.lowercased() == "localhost",
                url.query == nil, url.fragment == nil
            else { return nil }
            let path = url.path(percentEncoded: false)
            return RemoteHostPath.isAbsolute(path) ? path : nil
        }
        if RemoteHostPath.isAbsolute(value) { return value }
        if value.hasPrefix("~/") {
            guard let home, RemoteHostPath.isAbsolute(home) else { return nil }
            let path = RemoteHostPath.childPath(home, name: String(value.dropFirst(2)))
            return RemoteHostPath.isAbsolute(path) ? path : nil
        }
        guard URLComponents(string: value)?.scheme == nil,
            !value.hasPrefix("~"), !value.hasPrefix("\\"),
            let cwd, RemoteHostPath.isAbsolute(cwd)
        else { return nil }
        let path = RemoteHostPath.childPath(cwd, name: value)
        return RemoteHostPath.isAbsolute(path) ? path : nil
    }

    package static func hasImageExtension(_ path: String) -> Bool {
        guard let ext = pathExtension(of: path) else { return false }
        return imageExtensions.contains(ext)
    }

    package static func hasVideoExtension(_ path: String) -> Bool {
        guard let ext = pathExtension(of: path) else { return false }
        return videoExtensions.contains(ext)
    }

    package static func hasMediaExtension(_ path: String) -> Bool {
        hasImageExtension(path) || hasVideoExtension(path)
    }

    private static func pathExtension(of path: String) -> String? {
        guard let dot = path.lastIndex(of: "."),
            !path[dot...].contains("/"),
            !path[dot...].contains("\\")
        else { return nil }
        return path[path.index(after: dot)...].lowercased()
    }

    private static let imageExtensions: Set<String> = [
        "avif", "bmp", "gif", "heic", "heif", "jpeg", "jpg", "png", "tif", "tiff", "webp",
    ]

    private static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mov",
    ]
}
