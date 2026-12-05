import Foundation
@_exported import HeelerCore

package enum HeelerCoreTestResources {
    private final class BundleToken {}

    package static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    package static func testVectorURL(named name: String, in bundle: Bundle? = nil) -> URL? {
        if let url = bundle?.url(forResource: name, withExtension: "json") {
            return url
        }
        if let url = Bundle(for: BundleToken.self).url(forResource: name, withExtension: "json") {
            return url
        }
        let candidate = repositoryRoot
            .appendingPathComponent("plugin/test-vectors", isDirectory: true)
            .appendingPathComponent("\(name).json")
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    package static var chatFixturesDirectory: URL {
        repositoryRoot.appendingPathComponent("Tests/HeelerTests/ChatFixtures", isDirectory: true)
    }
}
