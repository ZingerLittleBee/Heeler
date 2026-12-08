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

    @Test func roundTripsSupportedTypes() throws {
        let defaults = InMemoryUserDefaults()
        let data = Data([1, 2, 3])
        let url = try #require(URL(string: "https://example.com"))
        defaults.set("text", forKey: "string")
        defaults.set(data, forKey: "data")
        defaults.set(true, forKey: "bool")
        defaults.set(42, forKey: "int")
        defaults.set(Float(1.25), forKey: "float")
        defaults.set(Double(2.5), forKey: "double")
        defaults.set(["one", "two"], forKey: "array")
        defaults.set(["one": 1, "two": "second"] as [String: Any], forKey: "dictionary")
        defaults.set(url, forKey: "url")

        #expect(defaults.string(forKey: "string") == "text")
        #expect(defaults.data(forKey: "data") == data)
        #expect(defaults.bool(forKey: "bool"))
        #expect(defaults.integer(forKey: "int") == 42)
        #expect(defaults.float(forKey: "float") == 1.25)
        #expect(defaults.double(forKey: "double") == 2.5)
        #expect(defaults.stringArray(forKey: "array") == ["one", "two"])
        #expect(defaults.array(forKey: "array") as? [String] == ["one", "two"])
        #expect(defaults.dictionary(forKey: "dictionary")?["one"] as? Int == 1)
        #expect(defaults.dictionary(forKey: "dictionary")?["two"] as? String == "second")
        #expect(defaults.url(forKey: "url") == url)
    }

    @Test func convertsCompatibleStoredValues() throws {
        let defaults = InMemoryUserDefaults()
        defaults.set(NSNumber(value: 42), forKey: "number")
        defaults.set("12", forKey: "integerText")
        defaults.set("1.5", forKey: "decimalText")
        #expect(defaults.string(forKey: "number") == "42")
        #expect(defaults.integer(forKey: "integerText") == 12)
        #expect(defaults.float(forKey: "decimalText") == 1.5)
        #expect(defaults.double(forKey: "decimalText") == 1.5)
        for value in ["YES", "TRUE", "1"] {
            defaults.set(value, forKey: "boolText")
            #expect(defaults.bool(forKey: "boolText"))
        }

        let url = try #require(URL(string: "https://example.com/path"))
        let archive = try NSKeyedArchiver.archivedData(withRootObject: url as NSURL, requiringSecureCoding: true)
        defaults.set(archive, forKey: "archivedURL")
        defaults.set(url.absoluteString, forKey: "urlText")
        #expect(defaults.url(forKey: "archivedURL") == url)
        #expect(defaults.url(forKey: "urlText") == url)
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

    @Test func replacingAndRemovingThePersistentDomainLeavesRegistrationIntact() {
        let defaults = InMemoryUserDefaults()
        let domain = "test"
        defaults.register(defaults: ["fallback": true])
        defaults.set("old", forKey: "oldKey")
        defaults.setPersistentDomain(["newKey": "new"], forName: domain)

        #expect(defaults.object(forKey: "oldKey") == nil)
        #expect(defaults.string(forKey: "newKey") == "new")
        #expect(defaults.persistentDomain(forName: domain) as? [String: String] == ["newKey": "new"])
        #expect(defaults.synchronize())
        defaults.removePersistentDomain(forName: domain)
        #expect(defaults.persistentDomain(forName: domain) == nil)
        #expect(defaults.object(forKey: "newKey") == nil)
        #expect(defaults.bool(forKey: "fallback"))
    }

    @Test func subclassObservesTypedAndUntypedWrites() throws {
        let recorder = WriteRecorder()
        let defaults: UserDefaults = recorder
        let url = try #require(URL(string: "https://example.com"))
        defaults.set(true, forKey: "bool")
        defaults.set(42, forKey: "int")
        defaults.set(Float(1.25), forKey: "float")
        defaults.set(Double(2.5), forKey: "double")
        defaults.set(url, forKey: "url")
        defaults.set("text" as Any?, forKey: "any")
        defaults.set(nil as URL?, forKey: "url")

        #expect(recorder.keys == ["bool", "int", "float", "double", "url", "any", "url"])
        #expect(defaults.object(forKey: "url") == nil)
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
