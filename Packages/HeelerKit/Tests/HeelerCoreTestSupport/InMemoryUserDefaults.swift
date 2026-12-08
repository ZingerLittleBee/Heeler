import Foundation

/// An isolated defaults store that never reads or writes preferences on disk.
open class InMemoryUserDefaults: UserDefaults {
    private let lock = NSLock()
    private var storage: [String: Any] = [:]
    private var registered: [String: Any] = [:]

    public init() {
        super.init(suiteName: nil)!
    }

    open override func object(forKey defaultName: String) -> Any? {
        lock.withLock { storage[defaultName] ?? registered[defaultName] }
    }

    open override func set(_ value: Any?, forKey defaultName: String) {
        if let value {
            precondition(
                PropertyListSerialization.propertyList(value, isValidFor: .binary),
                "Attempt to insert non-property list object \(value) for key \(defaultName)")
        }
        lock.withLock {
            storage[defaultName] = value
        }
    }

    open override func removeObject(forKey defaultName: String) {
        set(nil as Any?, forKey: defaultName)
    }

    open override func string(forKey defaultName: String) -> String? {
        switch object(forKey: defaultName) {
        case let value as String: value
        case let value as NSNumber: value.stringValue
        default: nil
        }
    }

    open override func array(forKey defaultName: String) -> [Any]? {
        object(forKey: defaultName) as? [Any]
    }

    open override func dictionary(forKey defaultName: String) -> [String: Any]? {
        object(forKey: defaultName) as? [String: Any]
    }

    open override func data(forKey defaultName: String) -> Data? {
        object(forKey: defaultName) as? Data
    }

    open override func stringArray(forKey defaultName: String) -> [String]? {
        object(forKey: defaultName) as? [String]
    }

    open override func integer(forKey defaultName: String) -> Int {
        switch object(forKey: defaultName) {
        case let value as Int: value
        case let value as NSNumber: value.intValue
        case let value as String: Int(value) ?? 0
        default: 0
        }
    }

    open override func float(forKey defaultName: String) -> Float {
        switch object(forKey: defaultName) {
        case let value as Float: value
        case let value as Double: Float(value)
        case let value as NSNumber: value.floatValue
        case let value as String: Float(value) ?? 0
        default: 0
        }
    }

    open override func double(forKey defaultName: String) -> Double {
        switch object(forKey: defaultName) {
        case let value as Double: value
        case let value as Float: Double(value)
        case let value as NSNumber: value.doubleValue
        case let value as String: Double(value) ?? 0
        default: 0
        }
    }

    open override func bool(forKey defaultName: String) -> Bool {
        switch object(forKey: defaultName) {
        case let value as Bool: value
        case let value as NSNumber: value.boolValue
        case let value as String: (value as NSString).boolValue
        default: false
        }
    }

    open override func url(forKey defaultName: String) -> URL? {
        switch object(forKey: defaultName) {
        case let value as URL:
            return value
        case let value as Data:
            guard let url = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSURL.self, from: value)
            else { return nil }
            return url as URL
        case let value as String:
            return URL(string: value)
        default:
            return nil
        }
    }

    open override func set(_ value: Int, forKey defaultName: String) {
        set(value as Any?, forKey: defaultName)
    }

    open override func set(_ value: Float, forKey defaultName: String) {
        set(value as Any?, forKey: defaultName)
    }

    open override func set(_ value: Double, forKey defaultName: String) {
        set(value as Any?, forKey: defaultName)
    }

    open override func set(_ value: Bool, forKey defaultName: String) {
        set(value as Any?, forKey: defaultName)
    }

    open override func set(_ url: URL?, forKey defaultName: String) {
        let archived = url.flatMap {
            try? NSKeyedArchiver.archivedData(withRootObject: $0 as NSURL, requiringSecureCoding: true)
        }
        set(archived as Any?, forKey: defaultName)
    }

    open override func register(defaults registrationDictionary: [String: Any]) {
        lock.withLock {
            registered.merge(registrationDictionary) { _, updated in updated }
        }
    }

    open override func dictionaryRepresentation() -> [String: Any] {
        lock.withLock { registered.merging(storage) { _, stored in stored } }
    }

    // An instance models a single persistent domain, regardless of its name.
    open override func persistentDomain(forName domainName: String) -> [String: Any]? {
        lock.withLock { storage.isEmpty ? nil : storage }
    }

    open override func setPersistentDomain(_ domain: [String: Any], forName domainName: String) {
        lock.withLock {
            storage = domain
        }
    }

    open override func removePersistentDomain(forName domainName: String) {
        lock.withLock {
            storage.removeAll()
        }
    }

    open override func synchronize() -> Bool { true }
}
