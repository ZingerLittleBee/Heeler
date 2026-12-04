import CoreText
import Foundation
import Observation
import Synchronization
import UIKit

enum TerminalFontOption: String, CaseIterable, Identifiable, Sendable {
    /// libghostty's own JetBrains Mono, embedded in its binary: no
    /// `font-family` at all. Stored as "system", the name this choice had
    /// while it was taken for the platform's monospace face.
    case jetBrainsMono = "system"
    case ibmPlexMono = "ibm-plex-mono"
    case menlo
    case courierNew = "courier-new"

    var id: Self { self }

    /// Stored values of choices since folded into another.
    static let retiredRawValues: [String: TerminalFontOption] = [
        // A bundled copy of the face libghostty already embeds.
        "jetbrains-mono": .jetBrainsMono,
    ]

    var title: String {
        switch self {
        case .jetBrainsMono: String(localized: "JetBrains Mono")
        case .ibmPlexMono: String(localized: "IBM Plex Mono")
        case .menlo: "Menlo"
        case .courierNew: String(localized: "Courier New")
        }
    }

    /// The CoreText family name ghostty resolves, never localized. `nil`
    /// sets no `font-family` at all, leaving libghostty's embedded default
    /// in place.
    var familyName: String? {
        switch self {
        case .jetBrainsMono: nil
        case .ibmPlexMono: "IBM Plex Mono"
        case .menlo: "Menlo"
        case .courierNew: "Courier New"
        }
    }

    /// Whether the face ships inside the app, rather than with libghostty or
    /// iOS.
    var isBundled: Bool { self == .ibmPlexMono }
}

/// Registers the faces shipped inside the app so CoreText — and therefore
/// ghostty's `font-family` lookup — can find them by family name.
///
/// Registration happens in code rather than through an `UIAppFonts` entry
/// because the app's Info.plist is generated from build settings, which
/// cannot express an array.
enum TerminalFontCatalog {
    private static let bundledFaces = [
        "IBMPlexMono-Regular",
        "IBMPlexMono-Bold",
    ]
    private static let registeredByBundleURL = Mutex<[URL: Set<String>]>([:])

    static func bundledFontURLs(in bundle: Bundle = .main) -> [URL] {
        bundledFaces.compactMap {
            bundle.url(forResource: $0, withExtension: "ttf")
        }
    }

    static func isSystemFontAvailable(_ family: String) -> Bool {
        UIFont(name: family, size: 12) != nil || !UIFont.fontNames(forFamilyName: family).isEmpty
    }

    static func registerBundledFonts(in bundle: Bundle = .main) -> Set<String> {
        registerBundledFonts(bundleURL: bundle.bundleURL, urls: bundledFontURLs(in: bundle))
    }

    static func registerBundledFonts(bundleURL: URL, urls: [URL]) -> Set<String> {
        if let cached = registeredByBundleURL.withLock({ $0[bundleURL] }) {
            return cached
        }
        guard !urls.isEmpty else {
            registeredByBundleURL.withLock { $0[bundleURL] = [] }
            return []
        }

        CTFontManagerRegisterFontsForURLs(urls as CFArray, .process, nil)

        let families = Set(
            urls.compactMap { url in
                (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?
                    .compactMap {
                        CTFontDescriptorCopyAttribute($0, kCTFontFamilyNameAttribute) as? String
                    }
            }.flatMap { $0 })

        registeredByBundleURL.withLock { $0[bundleURL] = families }
        return families
    }
}

@MainActor
@Observable
final class TerminalFontSettings {
    private static let defaultsKey = "terminal-font-family"

    private(set) var selection: TerminalFontOption
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults
    @ObservationIgnored private nonisolated(unsafe) let bundle: Bundle
    @ObservationIgnored private var cachedAvailableOptions: [TerminalFontOption]?
    @ObservationIgnored private var didEnsureBundledRegistration = false

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.defaults = defaults
        self.bundle = bundle
        let stored = defaults.string(forKey: Self.defaultsKey).flatMap {
            TerminalFontOption(rawValue: $0) ?? TerminalFontOption.retiredRawValues[$0]
        } ?? .jetBrainsMono

        if let family = stored.familyName {
            if stored.isBundled {
                let urls = TerminalFontCatalog.bundledFontURLs(in: bundle)
                if !urls.isEmpty {
                    selection = stored
                    let bundleURL = bundle.bundleURL
                    Task.detached(priority: .userInitiated) {
                        _ = TerminalFontCatalog.registerBundledFonts(bundleURL: bundleURL, urls: urls)
                    }
                } else {
                    selection = .jetBrainsMono
                }
            } else {
                selection = TerminalFontCatalog.isSystemFontAvailable(family) ? stored : .jetBrainsMono
            }
        } else {
            selection = .jetBrainsMono
        }
    }

    var availableOptions: [TerminalFontOption] {
        if let cachedAvailableOptions {
            return cachedAvailableOptions
        }
        let bundled = TerminalFontCatalog.registerBundledFonts(in: bundle)
        didEnsureBundledRegistration = true
        let resolved = TerminalFontOption.allCases.filter { option in
            guard let family = option.familyName else { return true }
            return option.isBundled
                ? bundled.contains(family)
                : TerminalFontCatalog.isSystemFontAvailable(family)
        }
        cachedAvailableOptions = resolved
        return resolved
    }

    var familyName: String? {
        if selection.isBundled, !didEnsureBundledRegistration {
            _ = TerminalFontCatalog.registerBundledFonts(in: bundle)
            didEnsureBundledRegistration = true
        }
        return selection.familyName
    }

    func select(_ selection: TerminalFontOption) {
        guard selection != self.selection, availableOptions.contains(selection) else { return }
        self.selection = selection
        defaults.set(selection.rawValue, forKey: Self.defaultsKey)
    }
}
