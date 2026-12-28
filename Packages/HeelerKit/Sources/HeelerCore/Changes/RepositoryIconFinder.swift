import Foundation

package enum RepositoryIconFinder {
    package static let suffixes = [".png", ".jpg", ".jpeg", ".webp", ".ico", ".icns", ".svg"]
    package static let maximumBytes = 2 << 20
    private static let minimumBytes = 70
    private static let likelyScore = 49
    private static let catalogCount = 8

    private static let elsewhere: Set<String> = [
        "archive", "backup", "benchmark", "benchmarks", "blog", "boilerplate", "boilerplates", "carthage", "customers",
        "demo", "demos", "deprecated", "deps", "e2e", "emoji", "emojis", "example", "examples", "extensions", "external",
        "fixture", "fixtures", "flags", "github", "integration", "integrations", "legacy", "node_modules", "oauth", "old",
        "partners", "playground", "playgrounds", "plugins", "pods", "providers", "repos", "sample", "samples",
        "scaffold", "screenshot", "screenshots", "snapshots", "spec", "specs", "sponsors", "starter", "starters",
        "stories", "storybook", "template", "templates", "test", "testdata", "testing", "tests", "third-party",
        "third_party", "thirdparty", "vendor", "vendors",
    ]
    private static let documentation: Set<String> = [
        "design", "doc", "docs", "docs-site", "documentation", "homepage", "landing", "marketing", "site", "web-docs",
        "website", "www",
    ]
    private static let usual: Set<String> = [
        "app", "assets", "brand", "branding", "icons", "images", "img", "media", "public", "res", "resources",
        "src-tauri", "static",
    ]
    private static let accessories: Set<String> = [
        "addon", "addons", "connector", "connectors", "dmg", "editors", "extension", "installer", "plugin", "sdk",
        "tools", "vscode", "watch", "widget", "widgets",
    ]
    private static let variants: Set<String> = [
        "background", "badge", "black", "clear", "dark", "disabled", "error", "foreground", "gray", "grey", "inverted",
        "mono", "outline", "template", "tinted", "white",
    ]
    private static let wide: Set<String> = [
        "banner", "full", "header", "hero", "horizontal", "lockup", "social", "splash", "text", "title", "wordmark",
    ]
    private static let interface: Set<String> = [
        "action", "alternate", "beta", "button", "canary", "debug", "dev", "dmg", "doc", "dock", "document", "file",
        "folder", "insider", "installer", "menu", "menubar", "nightly", "notification", "share", "sidebar", "staging",
        "status", "test", "toolbar", "tray", "volume",
    ]
    private static let alternates: Set<String> = [
        "alpha", "alt", "alternate", "beta", "canary", "clip", "debug", "dev", "legacy", "messages", "nightly",
        "staging", "test",
    ]
    private static let fillers: Set<String> = [
        "any", "app", "at", "big", "color", "colour", "default", "full", "ios", "ipad", "iphone", "large", "light",
        "mac", "macos", "main", "precomposed", "px", "round", "rounded", "small", "square", "universal", "v", "web",
        "website", "x",
    ]
    private static let marks: Set<String> = ["brandmark", "icon", "logo", "logomark", "mark"]

    package static func likely(_ images: [RepositoryImage], repository: String) -> [RepositoryImage] {
        ranked(images, repository: repository).filter { $0.score >= likelyScore }.map(\.image)
    }

    package static func sorted(_ images: [RepositoryImage], repository: String) -> [RepositoryImage] {
        ranked(images, repository: repository).map(\.image)
    }

    private static func ranked(
        _ images: [RepositoryImage], repository: String
    ) -> [(image: RepositoryImage, score: Int)] {
        let repository = letters(hyphenated(repository)).joined()
        let counts = Dictionary(images.map { (fileName($0.path), 1) }, uniquingKeysWith: +)
        return images.compactMap { image -> (image: RepositoryImage, score: Int)? in
            if let size = image.size, size < minimumBytes || size > maximumBytes { return nil }
            let isStock = image.hash.map { stockIcons.contains(String($0.prefix(10))) } ?? false
            let isCatalog = counts[fileName(image.path), default: 0] >= catalogCount
            return (image, isStock ? 0 : score(image, repository: repository, isCatalog: isCatalog))
        }.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let lengths = (lhs.image.path.utf8.count, rhs.image.path.utf8.count)
            return lengths.0 == lengths.1 ? lhs.image.path < rhs.image.path : lengths.0 < lengths.1
        }
    }

    private static func score(_ image: RepositoryImage, repository: String, isCatalog: Bool) -> Int {
        let parts = image.path.split(separator: "/").map(String.init)
        guard let file = parts.last, let dot = file.lastIndex(of: "."),
            suffixes.contains(file[dot...].lowercased())
        else { return 0 }
        let kind = file[dot...].dropFirst().lowercased()
        let stem = hyphenated(String(file[..<dot]))
        let folders = parts.dropLast().map { $0.lowercased() }
        guard !folders.contains(where: { $0.hasSuffix(".icon") }) else { return 0 }
        let folderWords = parts.dropLast().map { letters(hyphenated($0)) }
        let isSet = folders.last.map { $0.hasSuffix(".appiconset") || $0.hasSuffix(".iconset") } ?? false
        let isLauncher = folders.contains { $0.hasPrefix("mipmap") }
        let base = isSet
            ? setBase(folders[folders.count - 1], words: folderWords[folders.count - 1].dropLast(), repository: repository)
            : base(stem: stem, folder: folders.last, isLauncher: isLauncher, repository: repository)
        guard var score = base else { return 0 }

        let words = Set(letters(stem))
        if !words.isDisjoint(with: variants) { score -= 14 }
        if !words.isDisjoint(with: wide) { score -= 30 }
        if !words.isDisjoint(with: interface) { score -= 35 }
        let away = folders.count { elsewhere.contains($0.trimmingCharacters(in: .punctuationCharacters)) }
        if away > 0 { score -= 40 + 5 * away }
        if folderWords.contains(where: { !accessories.isDisjoint(with: $0) }) { score -= 18 }
        if folders.contains(where: { $0.hasPrefix(".") }) { score -= 10 }
        if folders.contains(where: documentation.contains) { score -= 9 }
        if folders.contains(where: usual.contains) { score += 3 }
        if folderWords.contains(where: { $0.joined() == repository }) { score += 4 }
        score -= isSet || isLauncher ? folders.count : 2 * folders.count + 3 * max(0, folders.count - 3)
        if isCatalog, !isSet, !["apple-", "favicon", "ic-launcher", "ic_launcher"].contains(where: stem.hasPrefix) {
            score -= 40
        }

        switch kind {
        case "svg": if stem.contains("favicon") { score += 1 }
        case "ico": score -= 5
        case "icns": score -= 1
        case "jpg", "jpeg": score -= 6
        default: break
        }
        if !["svg", "ico", "icns"].contains(kind), let pixels = pixels(stem) {
            score += pixels < 64 ? -12 : pixels < 120 ? -4 : pixels <= 512 ? 2 : 0
        }
        if let size = image.size {
            if size < 700, kind != "svg" { score -= 6 }
            if size > 400_000 { score -= 3 }
        }
        return max(score, 0)
    }

    private static func setBase(_ folder: String, words: some Sequence<String>, repository: String) -> Int {
        let name = words.joined()
        guard folder.hasSuffix(".appiconset") else {
            return name.contains("icon") || name.contains("logo") || name == repository ? 88 : 0
        }
        let isAlternate = !alternates.union(accessories).isDisjoint(with: words)
        return (name.contains("appicon") ? 100 : 94) - (isAlternate ? 20 : 0)
    }

    private static func base(stem: String, folder: String?, isLauncher: Bool, repository: String) -> Int? {
        let words = letters(stem)
        let full = words.joined()
        let core = words.filter { !fillers.contains($0) }
        let subject = core.filter { !marks.contains($0) }.joined()
        let isOwn = subject.isEmpty || subject == repository
        if stem.hasPrefix("apple-touch-icon") || stem.hasPrefix("apple-icon") { return 95 }
        if full.hasPrefix("appicon") || full == "applicationicon" { return 93 }
        if isLauncher, full.hasPrefix("iclauncher") || full.hasPrefix("launchericon") { return 86 }
        if core.contains("icon"), isOwn { return 90 }
        if ["android-chrome", "web-app-manifest", "manifest-icon", "maskable", "icon-maskable", "pwa"]
            .contains(where: stem.hasPrefix) { return 82 }
        if folder == "icon" || folder == "icons", isSize(stem) { return 86 }
        if core.first == "favicon" { return 78 }
        if core.contains(where: marks.contains) { return isOwn ? 84 : 44 }
        return !repository.isEmpty && (full == repository || subject == repository) ? 80 : nil
    }

    private static func isSize(_ stem: String) -> Bool {
        let sides = stem.prefix { $0 != "@" }.split(separator: "x", omittingEmptySubsequences: false)
        return sides.count == 2 && sides.allSatisfy { Int($0) != nil }
    }

    private static func pixels(_ stem: String) -> Int? {
        let scale = stem.contains("@3x") ? 3 : stem.contains("@2x") ? 2 : 1
        let plain = stem.replacing("@3x", with: "").replacing("@2x", with: "")
        let side = plain.split { !("0"..."9").contains($0) }.lazy.compactMap { Int($0) }.first { (16...2_048).contains($0) }
        return side.map { $0 * scale }
    }

    private static func fileName(_ path: String) -> String {
        (path.split(separator: "/").last ?? "").lowercased()
    }

    private static func letters(_ text: String) -> [String] {
        text.split { !("a"..."z").contains($0) }.map(String.init)
    }

    private static func hyphenated(_ text: String) -> String {
        var result = ""
        var followsLowercase = false
        for character in text {
            if followsLowercase, character.isUppercase { result.append("-") }
            result.append(contentsOf: character.lowercased())
            followsLowercase = character.isLowercase
        }
        return result
    }
}
