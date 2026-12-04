import Foundation
import os

package enum PackedResourceArchive {
    package static func unpack(_ compressed: Data) -> [String: Data]? {
        guard let raw = try? (compressed as NSData).decompressed(using: .lzma) as Data else {
            return nil
        }
        return decodeEntries(raw)
    }

    package static func unpackZlib(_ compressed: Data) -> [String: Data]? {
        guard let raw = try? (compressed as NSData).decompressed(using: .zlib) as Data else {
            return nil
        }
        return decodeEntries(raw)
    }

    package static func packZlib(_ files: [String: Data]) -> Data? {
        var raw = Data()
        for name in files.keys.sorted() {
            guard let data = files[name] else { continue }
            let nameBytes = Data(name.utf8)
            guard nameBytes.count <= Int(UInt32.max), data.count <= Int(UInt32.max) else {
                return nil
            }
            var nameLength = UInt32(nameBytes.count).bigEndian
            withUnsafeBytes(of: &nameLength) { raw.append(contentsOf: $0) }
            raw.append(nameBytes)
            var dataLength = UInt32(data.count).bigEndian
            withUnsafeBytes(of: &dataLength) { raw.append(contentsOf: $0) }
            raw.append(data)
        }
        return try? (raw as NSData).compressed(using: .zlib) as Data
    }

    private static func decodeEntries(_ raw: Data) -> [String: Data]? {
        raw.withUnsafeBytes { buffer -> [String: Data]? in
            let count = buffer.count
            var offset = 0
            var table: [String: Data] = [:]

            func readLength() -> Int? {
                guard offset + 4 <= count else { return nil }
                let value = (UInt32(buffer[offset]) << 24)
                    | (UInt32(buffer[offset + 1]) << 16)
                    | (UInt32(buffer[offset + 2]) << 8)
                    | UInt32(buffer[offset + 3])
                offset += 4
                return Int(value)
            }

            while offset < count {
                guard let nameLength = readLength(), nameLength <= count - offset else {
                    return nil
                }
                guard let name = String(bytes: buffer[offset..<(offset + nameLength)], encoding: .utf8) else {
                    return nil
                }
                offset += nameLength
                guard let dataLength = readLength(), dataLength <= count - offset else {
                    return nil
                }
                let dataStart = offset
                offset += dataLength
                if let base = buffer.baseAddress {
                    table[name] = Data(bytes: base.advanced(by: dataStart), count: dataLength)
                } else {
                    table[name] = Data()
                }
            }
            return table
        }
    }
}

/// One redistribution notice the app ships: the component it covers, the
/// licence identity, and that licence's verbatim text.
package struct LicenseNotice: Identifiable, Equatable, Sendable {
    /// Stable inventory id, e.g. `libssh2` or `libssh2-bcrypt_pbkdf`.
    package let id: String
    /// User-visible component name.
    package let component: String
    /// SPDX identifier recorded in the inventory.
    package let license: String
    /// Version or revision pin when the inventory records one.
    package let version: String?
    /// Provenance string for the notice (source path or upstream URL).
    package let source: String?
    /// The licence text exactly as upstream ships it. Never a summary.
    package let text: String

    package init(id: String, component: String, license: String, version: String?, source: String?, text: String) {
        self.id = id
        self.component = component
        self.license = license
        self.version = version
        self.source = source
        self.text = text
    }
}

/// Audited inventory of every third-party component redistributed in the app.
///
/// The catalogue is *not* discovered from whatever `.txt` files happen to sit
/// in the bundle: filename-only discovery is self-concealing, because adding a
/// dependency without a notice produces no signal (#161). The inventory is the
/// audited list; each entry must resolve to a bundled UTF-8 notice or loading
/// fails loudly.
///
/// `dependencyCoverage` is the two-way join between repository dependency
/// *declarations* (Package.resolved pins, local binary targets, overlay native
/// products, project package links, bundled font families) and inventory
/// component ids. Completeness
/// tests discover the declarations from the repo and require every one to be
/// named here with inventory ids that exist in `components`.
package struct LicenseInventory: Equatable, Sendable {
    package struct Entry: Identifiable, Equatable, Sendable {
        package let id: String
        package let displayName: String
        package let version: String?
        package let source: String?
        package let spdx: String
        /// Filename under the bundle's `Notices/` directory.
        package let notice: String

        package init(id: String, displayName: String, version: String?, source: String?, spdx: String, notice: String) {
            self.id = id
            self.displayName = displayName
            self.version = version
            self.source = source
            self.spdx = spdx
            self.notice = notice
        }
    }

    /// Maps each machine-discovered dependency declaration key to the inventory
    /// component ids that cover it. Keys must match discovery exactly.
    package struct DependencyCoverage: Equatable, Sendable {
        /// `Package.resolved` pin `identity` → component ids.
        package let packageResolved: [String: [String]]
        /// `Packages/HeelerSSH/Package.swift` `.binaryTarget` `name` → component ids.
        package let heelerSSHBinaryTargets: [String: [String]]
        /// Product `name` of the `heeler-overlay-natives` package that
        /// `Packages/HeelerOverlay/Package.swift` depends on (CTailscale,
        /// CZeroTier, CEasyTier) → component ids. Also covers that package's
        /// own `Package.resolved` pin.
        package let heelerOverlayNatives: [String: [String]]
        /// `project.yml` `packages:` entry name linked from the Heeler app
        /// target → component ids.
        package let projectPackages: [String: [String]]
        /// Bundled font family stem under `Resources/Fonts` (e.g. `IBMPlexMono`)
        /// → component ids.
        package let bundledFontFamilies: [String: [String]]

        package init(packageResolved: [String: [String]], heelerSSHBinaryTargets: [String: [String]], heelerOverlayNatives: [String: [String]], projectPackages: [String: [String]], bundledFontFamilies: [String: [String]]) {
            self.packageResolved = packageResolved
            self.heelerSSHBinaryTargets = heelerSSHBinaryTargets
            self.heelerOverlayNatives = heelerOverlayNatives
            self.projectPackages = projectPackages
            self.bundledFontFamilies = bundledFontFamilies
        }
    }

    package let schemaVersion: Int
    package let components: [Entry]
    package let dependencyCoverage: DependencyCoverage

    package init(schemaVersion: Int, components: [Entry], dependencyCoverage: DependencyCoverage) {
        self.schemaVersion = schemaVersion
        self.components = components
        self.dependencyCoverage = dependencyCoverage
    }
}

package enum LicenseNoticeCatalogError: Error, Equatable, LocalizedError {
    case inventoryMissing
    case inventoryUnreadable(String)
    case inventoryMalformed(String)
    case noticeMissing(componentID: String, fileName: String)
    case noticeNotUTF8(componentID: String, fileName: String)
    case noticeEmpty(componentID: String, fileName: String)

    package var errorDescription: String? {
        switch self {
        case .inventoryMissing:
            String(localized: "Notices/inventory.json is missing from the app bundle")
        case .inventoryUnreadable(let detail):
            String(localized: "Notices/inventory.json could not be read: \(detail)")
        case .inventoryMalformed(let detail):
            String(localized: "Notices/inventory.json is malformed: \(detail)")
        case .noticeMissing(let componentID, let fileName):
            String(localized: "Notice for \(componentID) is missing: Notices/\(fileName)")
        case .noticeNotUTF8(let componentID, let fileName):
            String(localized: "Notice for \(componentID) is not valid UTF-8: Notices/\(fileName)")
        case .noticeEmpty(let componentID, let fileName):
            String(localized: "Notice for \(componentID) is empty: Notices/\(fileName)")
        }
    }
}

/// Loads the audited notice inventory and resolves each entry to bundled text.
package enum LicenseNoticeCatalog {
    /// Bundle subdirectory that holds `inventory.json` and every notice file.
    package static let noticesSubdirectory = "Notices"
    package static let inventoryResourceName = "inventory"
    package static let inventoryExtension = "json"
    package static let noticesArchiveResourceName = "notices"
    package static let noticesArchiveExtension = "lzma"

    private static let archiveCache = OSAllocatedUnfairLock<[URL: [String: Data]]>(initialState: [:])

    /// Decode the audited inventory from `bundle`. Fails if the resource is
    /// missing, unreadable, or not a well-formed inventory document.
    package static func loadInventory(in bundle: Bundle = .main) throws -> LicenseInventory {
        guard
            let url = bundle.url(
                forResource: inventoryResourceName,
                withExtension: inventoryExtension,
                subdirectory: noticesSubdirectory)
        else {
            throw LicenseNoticeCatalogError.inventoryMissing
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw LicenseNoticeCatalogError.inventoryUnreadable(error.localizedDescription)
        }

        do {
            return try decodeInventory(from: data)
        } catch let error as LicenseNoticeCatalogError {
            throw error
        } catch {
            throw LicenseNoticeCatalogError.inventoryMalformed(error.localizedDescription)
        }
    }

    /// Every notice the inventory names, resolved against `bundle`.
    ///
    /// Order follows the inventory document so the screen is stable and tests
    /// can compare against the audited list rather than a parallel Swift array.
    package static func bundledNotices(in bundle: Bundle = .main) throws -> [LicenseNotice] {
        let inventory = try loadInventory(in: bundle)
        return try inventory.components.map { entry in
            try notice(for: entry, in: bundle)
        }
    }

    /// Resolve one inventory entry. Exposed for tests that exercise missing,
    /// misplaced, and malformed notice resources in isolation.
    package static func notice(
        for entry: LicenseInventory.Entry,
        in bundle: Bundle
    ) throws -> LicenseNotice {
        let fileName = entry.notice
        let data = try noticeData(for: entry, in: bundle)

        guard let text = String(data: data, encoding: .utf8) else {
            throw LicenseNoticeCatalogError.noticeNotUTF8(
                componentID: entry.id, fileName: fileName)
        }
        guard !text.isEmpty else {
            throw LicenseNoticeCatalogError.noticeEmpty(
                componentID: entry.id, fileName: fileName)
        }

        return LicenseNotice(
            id: entry.id,
            component: entry.displayName,
            license: entry.spdx,
            version: entry.version,
            source: entry.source,
            text: text)
    }

    private static func noticeData(
        for entry: LicenseInventory.Entry,
        in bundle: Bundle
    ) throws -> Data {
        let fileName = entry.notice
        if let archiveURL = bundle.url(
            forResource: noticesArchiveResourceName,
            withExtension: noticesArchiveExtension,
            subdirectory: noticesSubdirectory)
        {
            guard let archive = loadArchive(at: archiveURL), let data = archive[fileName] else {
                throw LicenseNoticeCatalogError.noticeMissing(
                    componentID: entry.id, fileName: fileName)
            }
            return data
        }

        let resourceName = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        guard
            let url = bundle.url(
                forResource: resourceName,
                withExtension: ext.isEmpty ? nil : ext,
                subdirectory: noticesSubdirectory)
        else {
            throw LicenseNoticeCatalogError.noticeMissing(
                componentID: entry.id, fileName: fileName)
        }

        do {
            return try Data(contentsOf: url)
        } catch {
            throw LicenseNoticeCatalogError.noticeMissing(
                componentID: entry.id, fileName: fileName)
        }
    }

    private static func loadArchive(at url: URL) -> [String: Data]? {
        if let cached = archiveCache.withLock({ $0[url] }) {
            return cached
        }
        guard let compressed = try? Data(contentsOf: url),
            let unpacked = PackedResourceArchive.unpack(compressed)
        else {
            return nil
        }
        return archiveCache.withLock { cache in
            if let existing = cache[url] {
                return existing
            }
            cache[url] = unpacked
            return unpacked
        }
    }

    // MARK: - Decoding

    private struct InventoryDTO: Decodable {
        let schemaVersion: Int
        let components: [ComponentDTO]
        let dependencyCoverage: DependencyCoverageDTO
    }

    private struct ComponentDTO: Decodable {
        let id: String
        let displayName: String
        let version: String?
        let source: String?
        let spdx: String
        let notice: String
    }

    private struct DependencyCoverageDTO: Decodable {
        let packageResolved: [String: [String]]
        let heelerSSHBinaryTargets: [String: [String]]
        let heelerOverlayNatives: [String: [String]]
        let projectPackages: [String: [String]]
        let bundledFontFamilies: [String: [String]]
    }

    private static func decodeInventory(from data: Data) throws -> LicenseInventory {
        let dto: InventoryDTO
        do {
            dto = try JSONDecoder().decode(InventoryDTO.self, from: data)
        } catch {
            throw LicenseNoticeCatalogError.inventoryMalformed(String(describing: error))
        }

        guard dto.schemaVersion == 1 else {
            throw LicenseNoticeCatalogError.inventoryMalformed(
                "unsupported schemaVersion \(dto.schemaVersion)")
        }
        guard !dto.components.isEmpty else {
            throw LicenseNoticeCatalogError.inventoryMalformed("components is empty")
        }

        var seen = Set<String>()
        var entries: [LicenseInventory.Entry] = []
        for component in dto.components {
            let id = component.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = component.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let spdx = component.spdx.trimmingCharacters(in: .whitespacesAndNewlines)
            let notice = component.notice.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !displayName.isEmpty, !spdx.isEmpty, !notice.isEmpty else {
                throw LicenseNoticeCatalogError.inventoryMalformed(
                    "component is missing a required field")
            }
            guard seen.insert(id).inserted else {
                throw LicenseNoticeCatalogError.inventoryMalformed(
                    "duplicate component id \(id)")
            }
            entries.append(
                LicenseInventory.Entry(
                    id: id,
                    displayName: displayName,
                    version: component.version,
                    source: component.source,
                    spdx: spdx,
                    notice: notice))
        }

        let coverage = try decodeCoverage(dto.dependencyCoverage, knownIDs: seen)
        return LicenseInventory(
            schemaVersion: dto.schemaVersion,
            components: entries,
            dependencyCoverage: coverage)
    }

    private static func decodeCoverage(
        _ dto: DependencyCoverageDTO,
        knownIDs: Set<String>
    ) throws -> LicenseInventory.DependencyCoverage {
        func normalize(
            _ map: [String: [String]],
            label: String
        ) throws -> [String: [String]] {
            var result: [String: [String]] = [:]
            for (rawKey, rawIDs) in map {
                let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty else {
                    throw LicenseNoticeCatalogError.inventoryMalformed(
                        "dependencyCoverage.\(label) has an empty key")
                }
                guard !rawIDs.isEmpty else {
                    throw LicenseNoticeCatalogError.inventoryMalformed(
                        "dependencyCoverage.\(label)[\(key)] is empty")
                }
                var ids: [String] = []
                var seenIDs = Set<String>()
                for rawID in rawIDs {
                    let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !id.isEmpty else {
                        throw LicenseNoticeCatalogError.inventoryMalformed(
                            "dependencyCoverage.\(label)[\(key)] has an empty id")
                    }
                    guard knownIDs.contains(id) else {
                        throw LicenseNoticeCatalogError.inventoryMalformed(
                            "dependencyCoverage.\(label)[\(key)] references unknown component \(id)")
                    }
                    guard seenIDs.insert(id).inserted else {
                        throw LicenseNoticeCatalogError.inventoryMalformed(
                            "dependencyCoverage.\(label)[\(key)] duplicates component \(id)")
                    }
                    ids.append(id)
                }
                guard result[key] == nil else {
                    throw LicenseNoticeCatalogError.inventoryMalformed(
                        "dependencyCoverage.\(label) has duplicate key \(key)")
                }
                result[key] = ids
            }
            return result
        }

        return LicenseInventory.DependencyCoverage(
            packageResolved: try normalize(dto.packageResolved, label: "packageResolved"),
            heelerSSHBinaryTargets: try normalize(
                dto.heelerSSHBinaryTargets, label: "heelerSSHBinaryTargets"),
            heelerOverlayNatives: try normalize(
                dto.heelerOverlayNatives, label: "heelerOverlayNatives"),
            projectPackages: try normalize(dto.projectPackages, label: "projectPackages"),
            bundledFontFamilies: try normalize(
                dto.bundledFontFamilies, label: "bundledFontFamilies"))
    }
}
