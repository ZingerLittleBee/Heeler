import Foundation
import Observation
import HeelerExtensionCore

/// Where Voice Input turns speech into text: this device, a built-in
/// service, or the user's own.
package enum VoiceInputService: Hashable, Sendable, Identifiable {
    /// Apple's dictation model on this device, from iOS 26 (ADR 0043).
    case onDevice
    case preset(VoiceInputPreset)
    case custom

    package static var allCases: [VoiceInputService] {
        var cases = VoiceInputPreset.allCases.map(VoiceInputService.preset) + [.custom]
        if #available(iOS 26.0, macOS 26.0, *) { cases.insert(.onDevice, at: 0) }
        return cases
    }

    package var id: String { storageValue }

    package var displayName: String {
        switch self {
        case .onDevice: String(localized: "On Device", comment: "Voice Input service: speech recognition on this device")
        case .preset(let preset): preset.displayName
        case .custom: String(localized: "Custom", comment: "Voice Input service: a service the user configures")
        }
    }

    package var storageValue: String {
        switch self {
        case .onDevice: "on-device"
        case .preset(let preset): preset.rawValue
        case .custom: "custom"
        }
    }

    /// Where recordings are uploaded; nil on this device, or while Custom
    /// is incomplete.
    package func endpoint(custom: VoiceInputCustomService) -> VoiceInputEndpoint? {
        switch self {
        case .onDevice: return nil
        case .preset(let preset): return .preset(preset)
        case .custom:
            if case .success(let url) = VoiceInputCustomURL.normalize(custom.baseURL) {
                let model = custom.model.trimmingCharacters(in: .whitespacesAndNewlines)
                return model.isEmpty ? nil : .custom(baseURL: url, model: model)
            }
            return nil
        }
    }

    /// Whether the service reads Keywords directly.
    package var takesKeywords: Bool {
        switch self {
        case .onDevice: true
        case .preset(let preset): preset.takesKeywords
        case .custom: false
        }
    }

    package var acceptsPrompt: Bool {
        switch self {
        case .onDevice: false
        case .preset(let preset): preset.acceptsPrompt
        case .custom: true
        }
    }

    /// The ways this service recognizes speech, its default first.
    package var recognitionModes: [VoiceRecognitionMode] {
        switch self {
        case .onDevice: [.stream]
        case .preset(let preset): preset.recognitionModes
        case .custom: [.batch]
        }
    }

    /// The way a recording is recognized: `chosen` where this service
    /// offers it, otherwise its default.
    package func recognitionMode(chosen: VoiceRecognitionMode?) -> VoiceRecognitionMode {
        if let chosen, recognitionModes.contains(chosen) { return chosen }
        return recognitionModes.first ?? .batch
    }

    /// Whether the service reads Keywords only once the user turns them on,
    /// because it bills them (`VoiceInputRequestOptions.sendsKeywords`).
    package var keywordsAreOptional: Bool {
        switch self {
        case .onDevice, .custom: false
        case .preset(let preset): preset.optionalKeywords != nil
        }
    }

    /// `prompt` as it should read with `keywords`. Where the service reads
    /// Keywords itself it is unchanged; elsewhere its `Vocabulary:` line,
    /// the form Qwen3-ASR's model card gives, is rewritten in place, added
    /// at the end, or removed when there are no terms.
    package func prompt(_ prompt: String, keywords: [String]) -> String {
        guard acceptsPrompt, !takesKeywords else { return prompt }
        let isVocabulary = { (line: String) in
            line.trimmingCharacters(in: .whitespaces).hasPrefix(Self.vocabularyLabel)
        }
        var lines = prompt.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map(String.init)
        let place = lines.firstIndex(where: isVocabulary)
        lines.removeAll(where: isVocabulary)
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            lines.removeLast()
        }
        if !keywords.isEmpty {
            let line = Self.vocabularyLabel + " " + keywords.joined(separator: ", ")
            lines.insert(line, at: min(place ?? lines.count, lines.count))
        }
        return lines.joined(separator: "\n")
    }

    private static let vocabularyLabel = "Vocabulary:"

    package init?(storageValue: String) {
        if storageValue == "on-device" {
            self = .onDevice
        } else if storageValue == "custom" {
            self = .custom
        } else if let preset = VoiceInputPreset(rawValue: storageValue) {
            self = .preset(preset)
        } else {
            return nil
        }
    }
}

/// Custom's fields as the user typed them.
package struct VoiceInputCustomService: Equatable, Sendable {
    package var baseURL = ""
    package var model = ""

    package init(
        baseURL: String = "",
        model: String = ""
    ) {
        self.baseURL = baseURL
        self.model = model
    }
}

/// Unsaved connection fields. A typed key belongs only to the destination
/// being edited, including while a Custom URL is incomplete.
package struct VoiceInputServiceDraft {
    package var service: VoiceInputService? {
        didSet {
            if service != oldValue { apiKey = "" }
        }
    }
    package var custom: VoiceInputCustomService {
        didSet {
            if custom.baseURL != oldValue.baseURL { apiKey = "" }
        }
    }
    package var apiKey = ""
    package var requestOptions: [String: VoiceInputRequestOptions] = [:]

    package var endpoint: VoiceInputEndpoint? { service?.endpoint(custom: custom) }

    package var options: VoiceInputRequestOptions {
        get { endpoint.flatMap { requestOptions[$0.consentID] } ?? .init() }
        set {
            guard let endpoint else { return }
            requestOptions[endpoint.consentID] = newValue
        }
    }

    package init(
        service: VoiceInputService? = nil,
        custom: VoiceInputCustomService,
        apiKey: String = "",
        requestOptions: [String: VoiceInputRequestOptions] = [:]
    ) {
        self.service = service
        self.custom = custom
        self.apiKey = apiKey
        self.requestOptions = requestOptions
    }
}

/// Voice Input's service, its keys, and what the user agreed to (ADR 0036).
/// Keys live in the Keychain, one per preset and one per Custom URL; the
/// rest is in user defaults. Voice Input stays off until a service is saved
/// with a key and the user has agreed to send recordings to it.
@MainActor
@Observable
package final class VoiceInputSettings {
    package static let keychainService = "dev.bybee.heeler.voice"

    package enum SaveError: Error, Equatable {
        case invalidURL(VoiceInputCustomURL.Problem)
        case missingModel
        case missingKey
        case invalidKey
        case notConsented
        case keychain
        case keyRemoval
        case options(VoiceInputRequestOptions.Problem)
        case optionsStorage

        package var message: String {
            switch self {
            case .options(let problem): problem.message
            case .optionsStorage: String(localized: "The request settings could not be saved.")
            case .invalidURL(let problem): problem.message
            case .missingModel: String(localized: "Enter the model name the service expects.")
            case .missingKey: String(localized: "Enter the service's API key.")
            case .invalidKey: String(localized: "Remove the spaces or line breaks from the key.")
            case .notConsented: String(localized: "Voice Input needs your agreement to send recordings.")
            case .keychain: String(localized: "The key could not be saved in the Keychain.")
            case .keyRemoval: String(localized: "The key could not be removed from the Keychain. Try again.")
            }
        }
    }

    private enum Key {
        static let service = "voice-input-service"
        static let customURL = "voice-input-custom-url"
        static let customModel = "voice-input-custom-model"
        static let customLanguage = "voice-input-custom-language"
        static let requestOptions = "voice-input-request-options-v1"
        static let consents = "voice-input-consents"
        static let builtInMicrophone = "voice-input-built-in-microphone"
        static let keywords = "voice-input-keywords"
        static let prompt = "voice-input-prompt"
        static let onDeviceLanguage = "voice-input-on-device-language"
    }

    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var loadedService: VoiceInputService?
    @ObservationIgnored private var loadedCustom = VoiceInputCustomService(baseURL: "", model: "")
    @ObservationIgnored private var loadedConsents: Set<String> = []
    @ObservationIgnored private var loadedRequestOptions: [String: VoiceInputRequestOptions] = [:]
    @ObservationIgnored private var loadedAlwaysUsesBuiltInMicrophone = false
    @ObservationIgnored private var loadedKeywords: [String] = []
    @ObservationIgnored private var loadedPrompt = ""
    @ObservationIgnored private var loadedOnDeviceLanguage = "en-US"
    @ObservationIgnored private let preferredLanguagesOverride: [String]?

    private var stateRevision: UInt64 = 0
    package private(set) var keyRevision = 0

    package var service: VoiceInputService? {
        _ = stateRevision
        ensureLoaded()
        return loadedService
    }

    package var custom: VoiceInputCustomService {
        _ = stateRevision
        ensureLoaded()
        return loadedCustom
    }

    package var consents: Set<String> {
        _ = stateRevision
        ensureLoaded()
        return loadedConsents
    }

    package var requestOptions: [String: VoiceInputRequestOptions] {
        _ = stateRevision
        ensureLoaded()
        return loadedRequestOptions
    }

    package var alwaysUsesBuiltInMicrophone: Bool {
        _ = stateRevision
        ensureLoaded()
        return loadedAlwaysUsesBuiltInMicrophone
    }

    package var keywords: [String] {
        _ = stateRevision
        ensureLoaded()
        return loadedKeywords
    }

    package var prompt: String {
        _ = stateRevision
        ensureLoaded()
        return loadedPrompt
    }

    package var onDeviceLanguage: String {
        _ = stateRevision
        ensureLoaded()
        return loadedOnDeviceLanguage
    }

    package var persistedOnDeviceLanguage: String? {
        _ = stateRevision
        ensureLoaded()
        let trimmed = defaults.string(forKey: Key.onDeviceLanguage)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }

    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults
    @ObservationIgnored private let secrets: any SecretStore

    package init(
        defaults: UserDefaults = .standard,
        secrets: any SecretStore = KeychainSecretStore(service: VoiceInputSettings.keychainService),
        preferredLanguages: [String]? = nil
    ) {
        self.defaults = defaults
        self.secrets = secrets
        self.preferredLanguagesOverride = preferredLanguages
    }

    private func ensureLoaded() {
        guard !isLoaded else { return }
        isLoaded = true
        let preferredLanguages = preferredLanguagesOverride ?? Locale.preferredLanguages
        loadedService = defaults.string(forKey: Key.service).flatMap(VoiceInputService.init(storageValue:))
        loadedCustom = VoiceInputCustomService(
            baseURL: defaults.string(forKey: Key.customURL) ?? "",
            model: defaults.string(forKey: Key.customModel) ?? "")
        loadedRequestOptions = defaults.data(forKey: Key.requestOptions)
            .flatMap { try? JSONDecoder().decode([String: VoiceInputRequestOptions].self, from: $0) } ?? [:]
        loadedConsents = Set(defaults.stringArray(forKey: Key.consents) ?? [])
        loadedAlwaysUsesBuiltInMicrophone = defaults.bool(forKey: Key.builtInMicrophone)
        loadedKeywords = defaults.stringArray(forKey: Key.keywords) ?? []
        loadedPrompt = defaults.string(forKey: Key.prompt) ?? ""
        loadedOnDeviceLanguage = defaults.string(forKey: Key.onDeviceLanguage)
            ?? preferredLanguages.first ?? "en-US"
        if defaults.object(forKey: Key.requestOptions) == nil {
            if defaults.bool(forKey: Key.customLanguage),
                let endpoint = VoiceInputService.custom.endpoint(custom: loadedCustom)
            {
                loadedRequestOptions[endpoint.consentID] = .init(fields: [
                    .init(name: "language", values: [VoiceInputLanguage.legacyPrimary(preferredLanguages: preferredLanguages)])
                ])
            }
            if let data = try? JSONEncoder().encode(loadedRequestOptions) {
                defaults.set(data, forKey: Key.requestOptions)
                defaults.removeObject(forKey: Key.customLanguage)
            }
        }
    }

    /// The saved destination; nil while Voice Input is off.
    package var endpoint: VoiceInputEndpoint? {
        service?.endpoint(custom: custom)
    }

    /// Whether a recording can be transcribed now. On Device needs no key
    /// or agreement; whether its model is installed is checked as a
    /// recording starts.
    package var isReady: Bool {
        if service == .onDevice { return true }
        guard let endpoint else { return false }
        return hasKey(for: endpoint) && hasConsent(for: endpoint)
    }

    package func isReady(
        forImportedService importedService: VoiceInputService?,
        custom importedCustom: VoiceInputCustomService?
    ) -> Bool {
        guard let importedService else { return isReady }
        if case .onDevice = importedService { return true }
        ensureLoaded()
        guard let endpoint = importedService.endpoint(custom: resolvedCustom(imported: importedCustom)) else {
            return false
        }
        return hasKey(for: endpoint) && hasConsent(for: endpoint)
    }

    /// How the next recording is recognized: the user's choice where the
    /// service offers it, otherwise the service's default. Nil while Voice
    /// Input is off.
    package var recognitionMode: VoiceRecognitionMode? {
        service?.recognitionMode(chosen: endpoint.flatMap { options(for: $0).mode })
    }

    package func options(for endpoint: VoiceInputEndpoint) -> VoiceInputRequestOptions {
        requestOptions[endpoint.consentID] ?? .init()
    }

    package func hasKey(for endpoint: VoiceInputEndpoint) -> Bool {
        _ = keyRevision
        return apiKey(for: endpoint) != nil
    }

    package func apiKey(for endpoint: VoiceInputEndpoint) -> String? {
        guard let data = try? secrets.read(account: endpoint.keyAccount),
            let key = String(data: data, encoding: .utf8), !key.isEmpty
        else { return nil }
        return key
    }

    package func hasConsent(for endpoint: VoiceInputEndpoint) -> Bool {
        consents.contains(endpoint.consentID)
    }

    /// Checks the form without saving it. A blank key keeps the stored one.
    package func validate(
        service: VoiceInputService, custom: VoiceInputCustomService, apiKey: String,
        options: VoiceInputRequestOptions? = nil
    ) -> Result<VoiceInputEndpoint, SaveError> {
        if case .custom = service {
            if case .failure(let problem) = VoiceInputCustomURL.normalize(custom.baseURL) {
                return .failure(.invalidURL(problem))
            }
            if custom.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .failure(.missingModel)
            }
        }
        guard let endpoint = service.endpoint(custom: custom) else {
            return .failure(.invalidURL(.invalid))
        }
        do {
            try (options ?? self.options(for: endpoint)).validate(for: endpoint)
        } catch {
            return .failure(.options(error))
        }
        let key = Self.trimmedKey(apiKey)
        if key.isEmpty {
            return hasKey(for: endpoint) ? .success(endpoint) : .failure(.missingKey)
        }
        guard Self.isWellFormedKey(key) else { return .failure(.invalidKey) }
        return .success(endpoint)
    }

    /// Saves the form and turns Voice Input on. `consented` records the
    /// user's agreement for this endpoint; without it, one given earlier
    /// must already exist. A Custom URL that changed drops the old URL's key.
    package func save(
        service: VoiceInputService,
        custom: VoiceInputCustomService,
        apiKey: String,
        consented: Bool,
        options: VoiceInputRequestOptions? = nil
    ) throws(SaveError) {
        let endpoint: VoiceInputEndpoint
        switch validate(service: service, custom: custom, apiKey: apiKey, options: options) {
        case .success(let validated): endpoint = validated
        case .failure(let error): throw error
        }
        guard consented || hasConsent(for: endpoint) else { throw .notConsented }
        var updatedOptions = requestOptions
        updatedOptions[endpoint.consentID] = options ?? self.options(for: endpoint)
        let optionsData: Data
        do { optionsData = try JSONEncoder().encode(updatedOptions) } catch { throw .optionsStorage }
        let key = Self.trimmedKey(apiKey)
        if !key.isEmpty {
            do {
                try secrets.write(Data(key.utf8), account: endpoint.keyAccount)
            } catch {
                throw .keychain
            }
        }
        if case .custom = service, let previous = VoiceInputService.custom.endpoint(custom: self.custom),
            previous.keyAccount != endpoint.keyAccount
        {
            do {
                try secrets.removeSecret(account: previous.keyAccount)
            } catch {
                // Keep the saved destination and its agreement unchanged.
                // The new key remains available in the form for a retry.
                throw .keyRemoval
            }
        }
        ensureLoaded()
        if consented { loadedConsents.insert(endpoint.consentID) }
        loadedService = service
        if case .custom = service {
            loadedCustom = VoiceInputCustomService(
                baseURL: endpoint.baseURL.absoluteString, model: endpoint.model)
        }
        loadedRequestOptions = updatedOptions
        defaults.set(optionsData, forKey: Key.requestOptions)
        keyRevision += 1
        stateRevision &+= 1
        persist()
    }

    package func saveOnDevice(language: String) {
        ensureLoaded()
        loadedService = .onDevice
        loadedOnDeviceLanguage = language
        defaults.set(language, forKey: Key.onDeviceLanguage)
        stateRevision &+= 1
        persist()
    }

    package func setAlwaysUsesBuiltInMicrophone(_ isOn: Bool) {
        ensureLoaded()
        loadedAlwaysUsesBuiltInMicrophone = isOn
        defaults.set(isOn, forKey: Key.builtInMicrophone)
        stateRevision &+= 1
    }

    package func setKeywords(from text: String) {
        ensureLoaded()
        loadedKeywords = Self.keywords(in: text)
        defaults.set(loadedKeywords, forKey: Key.keywords)
        stateRevision &+= 1
    }

    package func setPrompt(_ text: String) {
        ensureLoaded()
        loadedPrompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        defaults.set(loadedPrompt, forKey: Key.prompt)
        stateRevision &+= 1
    }

    /// Applies non-secret Voice Input preferences from an imported snapshot.
    /// Deliberately leaves API keys, recording consents, and
    /// `alwaysUsesBuiltInMicrophone` strictly device-local.
    package func applyImportedNonSecretSettings(
        service: VoiceInputService?,
        custom: VoiceInputCustomService?,
        requestOptions: [String: VoiceInputRequestOptions]?,
        keywords: [String]?,
        prompt: String?,
        onDeviceLanguage: String?
    ) {
        ensureLoaded()
        var changed = false
        if let service {
            let isSupported: Bool
            if case .onDevice = service {
                if #available(iOS 26.0, macOS 26.0, *) {
                    isSupported = true
                } else {
                    isSupported = false
                }
            } else {
                isSupported = true
            }
            if isSupported, loadedService != service {
                loadedService = service
                defaults.set(service.storageValue, forKey: Key.service)
                changed = true
            }
        }
        if let custom {
            let nextCustom = resolvedCustom(imported: custom)
            if nextCustom != loadedCustom {
                loadedCustom = nextCustom
                defaults.set(nextCustom.baseURL, forKey: Key.customURL)
                defaults.set(nextCustom.model, forKey: Key.customModel)
                changed = true
            }
        }
        if let requestOptions, !requestOptions.isEmpty {
            let validOptions = VoiceInputRequestOptions.validatedEntries(requestOptions)
            var nextOptions = loadedRequestOptions
            for (consentID, value) in validOptions {
                nextOptions[consentID] = value
            }
            if nextOptions != loadedRequestOptions,
                let data = try? JSONEncoder().encode(nextOptions)
            {
                loadedRequestOptions = nextOptions
                defaults.set(data, forKey: Key.requestOptions)
                changed = true
            }
        }
        if let keywords {
            let normalized = Self.keywords(in: keywords.joined(separator: "\n"))
            if normalized != loadedKeywords {
                loadedKeywords = normalized
                defaults.set(normalized, forKey: Key.keywords)
                changed = true
            }
        }
        if let prompt {
            let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != loadedPrompt {
                loadedPrompt = trimmed
                defaults.set(trimmed, forKey: Key.prompt)
                changed = true
            }
        }
        if let onDeviceLanguage {
            let trimmed = onDeviceLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed != loadedOnDeviceLanguage {
                loadedOnDeviceLanguage = trimmed
                defaults.set(trimmed, forKey: Key.onDeviceLanguage)
                changed = true
            }
        }
        if changed {
            stateRevision &+= 1
        }
    }

    /// Terms split at commas, semicolons, and line breaks, in either width.
    /// `<` and `>` are dropped: OpenAI refuses a whole request over them.
    package static func keywords(in text: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",;\u{3001}\u{FF0C}\u{FF1B}").union(.newlines)
        var seen = Set<String>()
        return text.components(separatedBy: separators).compactMap { part in
            let term = part.filter { $0 != "<" && $0 != ">" }
                .trimmingCharacters(in: .whitespaces)
            guard !term.isEmpty, seen.insert(term).inserted else { return nil }
            return term
        }
    }

    package func turnOff() {
        ensureLoaded()
        loadedService = nil
        stateRevision &+= 1
        persist()
    }

    package func removeKey(for endpoint: VoiceInputEndpoint) throws(SaveError) {
        ensureLoaded()
        do {
            try secrets.removeSecret(account: endpoint.keyAccount)
        } catch {
            throw .keyRemoval
        }
        loadedConsents.remove(endpoint.consentID)
        keyRevision += 1
        stateRevision &+= 1
        persist()
    }

    private func resolvedCustom(imported: VoiceInputCustomService?) -> VoiceInputCustomService {
        var nextCustom = loadedCustom
        guard let imported else { return nextCustom }
        let trimmedURL = imported.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedURL.isEmpty {
            guard case .success(let normalized) = VoiceInputCustomURL.normalize(trimmedURL) else {
                return nextCustom
            }
            nextCustom.baseURL = normalized.absoluteString
        }
        let trimmedModel = imported.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedModel.isEmpty {
            nextCustom.model = trimmedModel
        }
        return nextCustom
    }

    private func persist() {
        defaults.set(loadedService?.storageValue, forKey: Key.service)
        defaults.set(loadedCustom.baseURL, forKey: Key.customURL)
        defaults.set(loadedCustom.model, forKey: Key.customModel)
        defaults.set(loadedConsents.sorted(), forKey: Key.consents)
    }

    private static func trimmedKey(_ key: String) -> String {
        key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A key goes into an HTTP header, so nothing that could end or bend it.
    private static func isWellFormedKey(_ key: String) -> Bool {
        key.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 0x20 && $0.value < 0x7F }
    }
}
