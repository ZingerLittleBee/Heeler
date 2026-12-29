import Foundation

package struct RepositoryImage: Equatable, Sendable {
    package let path: String
    package let size: UInt64?
    package let hash: String?

    package init(path: String, size: UInt64? = nil, hash: String? = nil) {
        self.path = path
        self.size = size
        self.hash = hash
    }
}

package struct RepositoryImageListing: Equatable, Sendable {
    package let root: String
    package let images: [RepositoryImage]

    package init(root: String, images: [RepositoryImage]) {
        self.root = root
        self.images = images
    }
}

package extension GitProbe.Cap {
    static let repositoryRoot = 8_192
    static let repositoryImages = 196_608
}

package extension GitProbe {
    static let repositoryImageLimit = 1_200

    static func repositoryImagesScript(directory: String, nonce: String) -> Data {
        var body = Data("dir=".utf8)
        body.append(singleQuoted(Data(directory.utf8)))
        body.append(
            Data(
                """

                top=$(g -C "$dir" rev-parse --show-toplevel 2>/dev/null)
                images() {
                  [ -n "$top" ] || return 1
                  g -C "$top" ls-files -s | awk -F '\\t' '
                    $1 ~ /^100/ {
                      name = tolower($2)
                      if (name !~ /\\.(png|ico|icns|jpg|jpeg|webp|svg)$/) next
                      depth = split(name, parts, "/")
                      if (name !~ /icon|logo|launcher|android-chrome|maskable|manifest|\\.icns$/) depth += 100
                      split($1, entry, " ")
                      print depth "\\t" entry[2] " " $2
                    }' | sort -n | head -n \(repositoryImageLimit) | cut -f 2- |
                    g -C "$top" cat-file '--batch-check=%(objectname) %(objectsize) %(rest)'
                }
                sec \(Cap.repositoryRoot) root printf '%s\\n' "$top"
                sec \(Cap.repositoryImages) images images

                """.utf8))
        return script(nonce: nonce, body: body)
    }

    static func parseRepositoryImages(stdout: Data, stderr: Data, nonce: String) throws -> RepositoryImageListing? {
        let frames = Frames(stdout: stdout, stderr: stderr, nonce: nonce)
        guard frames.reachedEnd else { throw ChangesReadError.incomplete }
        let root = String(
            decoding: try frames.requiredSection("root", cap: Cap.repositoryRoot).body, as: UTF8.self
        ).trimmingCharacters(in: .newlines)
        guard !root.isEmpty else { return nil }
        let section = try frames.requiredSection("images", cap: Cap.repositoryImages)
        var lines = String(decoding: section.body, as: UTF8.self).split(separator: "\n")
        if section.isTruncated, !lines.isEmpty { lines.removeLast() }
        return RepositoryImageListing(
            root: root,
            images: lines.compactMap { line in
                let fields = line.split(separator: " ", maxSplits: 2)
                guard fields.count == 3, let size = UInt64(fields[1]), !fields[2].hasPrefix("\"") else { return nil }
                return RepositoryImage(path: String(fields[2]), size: size, hash: String(fields[0]))
            })
    }
}
