import Foundation
import Observation
import HeelerCore

/// The device's Launch Presets (#622), in the order the user keeps them.
/// Saved as JSON in the user defaults; a preset this app cannot read is
/// dropped rather than failing the rest.
@MainActor
@Observable
package final class LaunchPresetStore {
    package struct SaveError: Error, Equatable {
        package let message: String

        package init(
            message: String
        ) {
            self.message = message
        }
    }

    package static let defaultsKey = "launch-presets.v1"

    private var revision: UInt64 = 0
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var loadedPresets: [LaunchPreset] = []
    @ObservationIgnored private let defaults: UserDefaults

    package var presets: [LaunchPreset] {
        _ = revision
        ensureLoaded()
        return loadedPresets
    }

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func ensureLoaded() {
        guard !isLoaded else { return }
        isLoaded = true
        loadedPresets = Self.load(from: defaults)
    }

    package func problem(with preset: LaunchPreset) -> String? {
        ensureLoaded()
        let name = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return String(localized: "Enter a name for this preset.") }
        if loadedPresets.contains(where: {
            $0.id != preset.id && $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(name) == .orderedSame
        }) {
            return String(localized: "Another preset is named \(name).")
        }
        if case .failure(let error) = StartAgentStore.parseArguments(
            StartAgentStore.normalizeSmartPunctuation(preset.arguments))
        {
            return error.message
        }
        var seen: Set<String> = []
        for variable in preset.environment where !variable.isBlank {
            let variableName = variable.name.trimmingCharacters(in: .whitespaces)
            guard !variableName.isEmpty else { return String(localized: "Enter a name for each variable.") }
            guard UsageAccountFile.isVariable(variableName) else { return String(localized: "\(variableName) is not a variable name.") }
            guard seen.insert(variableName).inserted else { return String(localized: "\(variableName) is set twice.") }
        }
        return nil
    }

    package func save(_ preset: LaunchPreset) throws(SaveError) {
        ensureLoaded()
        if let problem = problem(with: preset) { throw SaveError(message: problem) }
        var preset = preset
        preset.name = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
        preset.environment = preset.environment.filter { !$0.isBlank }.map {
            .init(name: $0.name.trimmingCharacters(in: .whitespaces), value: $0.value)
        }
        if let index = loadedPresets.firstIndex(where: { $0.id == preset.id }) {
            loadedPresets[index] = preset
        } else {
            loadedPresets.append(preset)
        }
        persist()
        revision &+= 1
    }

    package func delete(_ id: LaunchPreset.ID) {
        ensureLoaded()
        loadedPresets.removeAll { $0.id == id }
        persist()
        revision &+= 1
    }

    package func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        ensureLoaded()
        loadedPresets.move(fromOffsets: source, toOffset: destination)
        persist()
        revision &+= 1
    }

    package func presets(for kinds: [SupportedAgentKind]) -> [LaunchPreset] {
        presets.filter { kinds.contains($0.kind) }
    }

    package func applyMerged(_ merged: [LaunchPreset]) {
        ensureLoaded()
        guard merged != loadedPresets else { return }
        loadedPresets = merged
        persist()
        revision &+= 1
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(loadedPresets) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    private static func load(from defaults: UserDefaults) -> [LaunchPreset] {
        guard let data = defaults.data(forKey: defaultsKey),
            let entries = try? JSONDecoder().decode([Lenient].self, from: data)
        else { return [] }
        return entries.compactMap(\.preset)
    }

    /// One saved entry, nil when it cannot be read (a harness a newer app
    /// knows, say).
    private struct Lenient: Decodable {
        let preset: LaunchPreset?

        init(from decoder: any Decoder) throws {
            preset = try? LaunchPreset(from: decoder)
        }
    }
}
