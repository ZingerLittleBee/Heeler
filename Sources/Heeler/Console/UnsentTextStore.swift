import Foundation
import OSLog

@MainActor
final class UnsentTextStore {
    struct Kept: Equatable, Codable {
        var text: String
        var selection: NSRange?
    }

    fileprivate enum Place: Hashable, Codable {
        case draft(owner: String?)
        case answer(question: String, field: Int)
    }

    private struct Key: Hashable {
        let agent: ConsoleAgent.ID
        let place: Place
    }

    private struct Entry {
        var kept: Kept
        var edited: Date
    }

    private struct Record: Codable {
        let hostID: UUID
        let paneID: String
        let place: Place
        let text: String
        let selection: NSRange?
        let edited: Date
    }

    private struct Document: Codable {
        var records: [Record]
    }

    static let defaultMaxAge: TimeInterval = 30 * 24 * 60 * 60
    static let defaultSaveDelay: Duration = .milliseconds(250)

    static var defaultFile: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "UnsentText", directoryHint: .isDirectory)
            .appending(path: "v1.json", directoryHint: .notDirectory)
    }

    private nonisolated static let log = Logger(subsystem: "dev.bybee.heeler", category: "UnsentText")

    private let file: URL?
    private let maxAge: TimeInterval
    private let saveDelay: Duration
    private let now: () -> Date
    private let writer = DispatchQueue(label: "dev.bybee.heeler.unsent-text", qos: .utility)
    private var entries: [Key: Entry] = [:]
    private var isLoaded = false
    private var isDirty = false
    private var saveTask: Task<Void, Never>?

    init(
        file: URL? = nil, maxAge: TimeInterval = UnsentTextStore.defaultMaxAge,
        saveDelay: Duration = UnsentTextStore.defaultSaveDelay, now: @escaping () -> Date = { Date() }
    ) {
        self.file = file
        self.maxAge = maxAge
        self.saveDelay = saveDelay
        self.now = now
    }

    func text(of agent: ConsoleAgent.ID) -> UnsentText {
        UnsentText(store: self, agent: agent)
    }

    var hostIDs: Set<Host.ID> {
        guard load() else { return [] }
        return Set(entries.keys.map(\.agent.hostID))
    }

    func retainHosts(_ hostIDs: Set<Host.ID>) {
        removeEntries { !hostIDs.contains($0.agent.hostID) }
    }

    func retainAgents(_ paneIDs: Set<String>, on hostID: Host.ID) {
        removeEntries { $0.agent.hostID == hostID && !paneIDs.contains($0.agent.paneID) }
    }

    func save() {
        saveTask?.cancel()
        saveTask = nil
        guard isDirty, let file else { return }
        isDirty = false
        let records = entries.map { key, entry in
            Record(
                hostID: key.agent.hostID, paneID: key.agent.paneID, place: key.place, text: entry.kept.text,
                selection: entry.kept.selection, edited: entry.edited)
        }
        let data: Data?
        if records.isEmpty {
            data = nil
        } else {
            do {
                data = try JSONEncoder().encode(Document(records: records))
            } catch {
                Self.log.error("encode failed: \(error.localizedDescription, privacy: .public)")
                return
            }
        }
        writer.async { Self.write(data, to: file) }
    }

    fileprivate func kept(_ place: Place, of agent: ConsoleAgent.ID) -> Kept? {
        guard load() else { return nil }
        return entries[Key(agent: agent, place: place)]?.kept
    }

    fileprivate func places(of agent: ConsoleAgent.ID) -> [Place: Kept] {
        guard load() else { return [:] }
        var places: [Place: Kept] = [:]
        for (key, entry) in entries where key.agent == agent {
            places[key.place] = entry.kept
        }
        return places
    }

    fileprivate func keep(
        _ places: [Place: Kept], of agent: ConsoleAgent.ID, replacing replaces: (Place) -> Bool
    ) {
        guard load() else { return }
        var changed = false
        for key in entries.keys where key.agent == agent && replaces(key.place) && places[key.place] == nil {
            entries[key] = nil
            changed = true
        }
        let edited = now()
        for (place, kept) in places {
            let key = Key(agent: agent, place: place)
            if kept.text.isEmpty {
                if entries.removeValue(forKey: key) != nil { changed = true }
            } else if entries[key]?.kept != kept {
                entries[key] = Entry(kept: kept, edited: edited)
                changed = true
            }
        }
        if changed { didChange() }
    }

    private func removeEntries(where shouldRemove: (Key) -> Bool) {
        guard load() else { return }
        let before = entries.count
        entries = entries.filter { !shouldRemove($0.key) }
        if entries.count != before { didChange() }
    }

    private func didChange() {
        isDirty = true
        guard saveTask == nil, file != nil else { return }
        let delay = saveDelay
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            saveTask = nil
            save()
        }
    }

    private func load() -> Bool {
        guard !isLoaded else { return true }
        guard let file else {
            isLoaded = true
            return true
        }
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            isLoaded = true
            return true
        } catch {
            Self.log.error("read failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        isLoaded = true
        guard let document = try? JSONDecoder().decode(Document.self, from: data) else {
            didChange()
            return true
        }
        let expiry = now().addingTimeInterval(-maxAge)
        var dropped = false
        for record in document.records {
            guard record.edited >= expiry, !record.text.isEmpty else {
                dropped = true
                continue
            }
            let agent = ConsoleAgent.ID(hostID: record.hostID, paneID: record.paneID)
            entries[Key(agent: agent, place: record.place)] = Entry(
                kept: Kept(text: record.text, selection: record.selection), edited: record.edited)
        }
        if dropped { didChange() }
        return true
    }

    private nonisolated static func write(_ data: Data?, to file: URL) {
        let manager = FileManager.default
        do {
            guard let data else {
                if manager.fileExists(atPath: file.path) { try manager.removeItem(at: file) }
                return
            }
            var directory = file.deletingLastPathComponent()
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            log.error("write failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

@MainActor
struct UnsentText {
    fileprivate let store: UnsentTextStore
    let agent: ConsoleAgent.ID

    func drafts() -> [String?: UnsentTextStore.Kept] {
        var drafts: [String?: UnsentTextStore.Kept] = [:]
        for (place, kept) in store.places(of: agent) {
            if case .draft(let owner) = place { drafts[owner] = kept }
        }
        return drafts
    }

    func keepDrafts(_ drafts: [String?: UnsentTextStore.Kept]) {
        var places: [UnsentTextStore.Place: UnsentTextStore.Kept] = [:]
        for (owner, kept) in drafts {
            places[.draft(owner: owner)] = kept
        }
        store.keep(places, of: agent) {
            if case .draft = $0 { return true }
            return false
        }
    }

    func answer(to question: String, field: Int) -> String {
        store.kept(.answer(question: question, field: field), of: agent)?.text ?? ""
    }

    func keepAnswer(_ text: String, to question: String, field: Int) {
        store.keep([.answer(question: question, field: field): UnsentTextStore.Kept(text: text)], of: agent) {
            if case .answer(let other, _) = $0 { return other != question }
            return false
        }
    }

    func forgetAnswers(to question: String) {
        store.keep([:], of: agent) {
            if case .answer(let other, _) = $0 { return other == question }
            return false
        }
    }
}
