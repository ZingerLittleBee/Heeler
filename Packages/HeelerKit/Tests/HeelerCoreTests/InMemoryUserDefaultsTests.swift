import Foundation
import HeelerCoreTestSupport
import Testing

@Suite("In-memory user defaults")
struct InMemoryUserDefaultsTests {
    @Test func instancesAreIsolated() {
        let first = InMemoryUserDefaults()
        let second = InMemoryUserDefaults()
        first.set("first", forKey: "value")
        first.register(defaults: ["fallback": true])

        #expect(second.object(forKey: "value") == nil)
        #expect(second.object(forKey: "fallback") == nil)
        second.set("second", forKey: "value")
        #expect(first.string(forKey: "value") == "first")
        #expect(second.string(forKey: "value") == "second")
    }

    @Test func removalsRevealRegisteredDefaults() {
        let defaults = InMemoryUserDefaults()
        defaults.register(defaults: ["shared": "registered", "fallback": "first"])
        defaults.register(defaults: ["fallback": "updated"])
        defaults.set("stored", forKey: "shared")
        defaults.set("other", forKey: "storedOnly")

        #expect(defaults.dictionaryRepresentation() as? [String: String] == [
            "shared": "stored", "fallback": "updated", "storedOnly": "other",
        ])
        defaults.removeObject(forKey: "shared")
        defaults.set(nil as Any?, forKey: "storedOnly")
        #expect(defaults.string(forKey: "shared") == "registered")
        #expect(defaults.object(forKey: "storedOnly") == nil)
    }
}

private final class WriteRecorder: InMemoryUserDefaults {
    private let writesLock = NSLock()
    private var writes: [String] = []

    var keys: [String] { writesLock.withLock { writes } }

    override func set(_ value: Any?, forKey defaultName: String) {
        super.set(value, forKey: defaultName)
        writesLock.withLock {
            writes.append(defaultName)
        }
    }
}
