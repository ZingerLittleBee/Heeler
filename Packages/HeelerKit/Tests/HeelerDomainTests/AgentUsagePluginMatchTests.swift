import Testing

import HeelerCore
import HeelerDomain

@Suite("Usage remembered plugin")
struct AgentUsagePluginMatchTests {
    private let root = "/home/u/.config/herdr/plugins/github-installations/heeler-x/71403-0/checkout"
    private var resolved: AgentUsageStore.ResolvedPlugin {
        .init(version: PluginVersion(0, 14, 0), pluginRoot: root)
    }

    @Test("The installed plugin matches its own entry")
    func matchesSameInstall() {
        #expect(resolved.matches(version: "0.14.0", pluginRoot: root))
    }

    @Test("An update to a new version no longer matches")
    func updatedVersionDoesNotMatch() {
        #expect(!resolved.matches(version: "0.15.0", pluginRoot: root))
    }

    @Test("A new checkout folder no longer matches, even at the same version")
    func newFolderDoesNotMatch() {
        let old = AgentUsageStore.ResolvedPlugin(
            version: PluginVersion(0, 13, 0),
            pluginRoot: "/home/u/.config/herdr/plugins/github-installations/heeler-x/1469193-0/checkout")
        #expect(!old.matches(version: "0.14.0", pluginRoot: root))
        #expect(!resolved.matches(version: "0.14.0", pluginRoot: root + "-2"))
    }

    @Test("An unreadable version never matches")
    func unreadableVersionDoesNotMatch() {
        #expect(!resolved.matches(version: "dev", pluginRoot: root))
    }
}
