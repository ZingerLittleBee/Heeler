import Foundation
import OSLog

@MainActor
package final class UnsentTextStore {
    package struct Kept: Equatable, Codable {
        package var text: String
        package var selection: NSRange?

        package init(text: String, selection: NSRange? = nil) {
            self.text = text
            self.selection = selection
        }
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

    package static let defaultMaxAge: TimeInterval = 30 * 24 * 60 * 60
    package static let defaultSaveDelay: Duration = .milliseconds(250)

    package static var defaultFile: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "UnsentText", directoryHint: .isDirectory)
            .appending(path: "v1.json", directoryHint: .notDirectory)
    }

    private nonisolated static let log = Logger(subsystem: "dev.bybee.heeler", category: "UnsentText")

    private enum RawFileRead: Sendable {
        case missing
        case data(Data)
        case failed(String)
    }

    private let file: URL?
    private let maxAge: TimeInterval
    private let saveDelay: Duration
    private let now: () -> Date
    private let writer = DispatchQueue(label: "dev.bybee.heeler.unsent-text", qos: .utility)
    private var entries: [Key: Entry] = [:]
    private var isLoaded = false
    private var isBackgroundLoadInFlight = false
    private var pendingRetainedHosts: Set<Host.ID>?
    private var pendingRetainedAgents: [Host.ID: Set<String>] = [:]
    private var isDirty = false
    private var saveTask: Task<Void, Never>?

    package init(
        file: URL? = nil, maxAge: TimeInterval = UnsentTextStore.defaultMaxAge,
        saveDelay: Duration = UnsentTextStore.defaultSaveDelay, now: @escaping () -> Date = { Date() }
    ) {
        self.file = file
        self.maxAge = maxAge
        self.saveDelay = saveDelay
        self.now = now
    }

    package func text(of agent: ConsoleAgent.ID) -> UnsentText {
        UnsentText(store: self, agent: agent)
    }

    package var hostIDs: Set<Host.ID> {
        guard load() else { return [] }
        return Set(entries.keys.map(\.agent.hostID))
    }

    package func retainHosts(_ hostIDs: Set<Host.ID>) {
        guard isLoaded else {
            pendingRetainedHosts = hostIDs
            if file != nil { startBackgroundLoadIfNeeded() }
            return
        }
        removeEntries { !hostIDs.contains($0.agent.hostID) }
    }

    package func retainAgents(_ paneIDs: Set<String>, on hostID: Host.ID) {
        guard isLoaded else {
            pendingRetainedAgents[hostID] = paneIDs
            if file != nil { startBackgroundLoadIfNeeded() }
            return
        }
        removeEntries { $0.agent.hostID == hostID && !paneIDs.contains($0.agent.paneID) }
    }

    package func save() {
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

    package func moveHost(from source: Host.ID, to destination: Host.ID) {
        guard source != destination, load() else { return }
        var changed = false
        for (key, entry) in entries where key.agent.hostID == source {
            entries[key] = nil
            let moved = Key(agent: ConsoleAgent.ID(hostID: destination, paneID: key.agent.paneID), place: key.place)
            if entries[moved] == nil { entries[moved] = entry }
            changed = true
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

    private func startBackgroundLoadIfNeeded() {
        guard !isLoaded, !isBackgroundLoadInFlight, let file else { return }
        isBackgroundLoadInFlight = true
        writer.async { [weak self] in
            let read = Self.readFile(at: file)
            Task { @MainActor [weak self] in
                self?.finishBackgroundLoad(read)
            }
        }
    }

    private func finishBackgroundLoad(_ read: RawFileRead) {
        isBackgroundLoadInFlight = false
        guard !isLoaded else { return }
        switch read {
        case .missing:
            isLoaded = true
            pendingRetainedHosts = nil
            pendingRetainedAgents.removeAll()
        case .data(let data):
            isLoaded = true
            applyLoadedData(data)
            applyPendingRetentions()
        case .failed(let message):
            Self.log.error("read failed: \(message, privacy: .public)")
        }
    }

    private func load() -> Bool {
        guard !isLoaded else { return true }
        guard let file else {
            isLoaded = true
            pendingRetainedHosts = nil
            pendingRetainedAgents.removeAll()
            return true
        }
        switch Self.readFile(at: file) {
        case .missing:
            isLoaded = true
            pendingRetainedHosts = nil
            pendingRetainedAgents.removeAll()
            return true
        case .failed(let message):
            Self.log.error("read failed: \(message, privacy: .public)")
            return false
        case .data(let data):
            isLoaded = true
            applyLoadedData(data)
            applyPendingRetentions()
            return true
        }
    }

    private func applyLoadedData(_ data: Data) {
        guard let document = try? JSONDecoder().decode(Document.self, from: data) else {
            didChange()
            return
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
    }

    private func applyPendingRetentions() {
        if let retainedHosts = pendingRetainedHosts {
            pendingRetainedHosts = nil
            let before = entries.count
            entries = entries.filter { retainedHosts.contains($0.key.agent.hostID) }
            if entries.count != before { didChange() }
        }
        if !pendingRetainedAgents.isEmpty {
            let retainedAgents = pendingRetainedAgents
            pendingRetainedAgents.removeAll()
            let before = entries.count
            entries = entries.filter { entry in
                guard let paneIDs = retainedAgents[entry.key.agent.hostID] else { return true }
                return paneIDs.contains(entry.key.agent.paneID)
            }
            if entries.count != before { didChange() }
        }
    }

    private nonisolated static func readFile(at file: URL) -> RawFileRead {
        do {
            return .data(try Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .missing
        } catch {
            return .failed(error.localizedDescription)
        }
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
package struct UnsentText {
    fileprivate let store: UnsentTextStore
    package let agent: ConsoleAgent.ID

    package func drafts() -> [String?: UnsentTextStore.Kept] {
        var drafts: [String?: UnsentTextStore.Kept] = [:]
        for (place, kept) in store.places(of: agent) {
            if case .draft(let owner) = place { drafts[owner] = kept }
        }
        return drafts
    }

    package func keepDrafts(_ drafts: [String?: UnsentTextStore.Kept]) {
        var places: [UnsentTextStore.Place: UnsentTextStore.Kept] = [:]
        for (owner, kept) in drafts {
            places[.draft(owner: owner)] = kept
        }
        store.keep(places, of: agent) {
            if case .draft = $0 { return true }
            return false
        }
    }

    package func answer(to question: String, field: Int) -> String {
        store.kept(.answer(question: question, field: field), of: agent)?.text ?? ""
    }

    package func keepAnswer(_ text: String, to question: String, field: Int) {
        store.keep([.answer(question: question, field: field): UnsentTextStore.Kept(text: text)], of: agent) {
            if case .answer(let other, _) = $0 { return other != question }
            return false
        }
    }

    package func forgetAnswers(to question: String) {
        store.keep([:], of: agent) {
            if case .answer(let other, _) = $0 { return other == question }
            return false
        }
    }

    package func forgetAnswer(to question: String, field: Int) {
        store.keep([:], of: agent) {
            if case .answer(let other, let otherField) = $0 { return other == question && otherField == field }
            return false
        }
    }

    package func takeAnswers(otherThan question: String? = nil) -> [String] {
        var matching: [(question: String, field: Int, text: String)] = []
        for (place, kept) in store.places(of: agent) {
            if case .answer(let candidate, let field) = place, candidate != question {
                matching.append((candidate, field, kept.text))
            }
        }
        guard !matching.isEmpty else { return [] }
        store.keep([:], of: agent) {
            if case .answer(let candidate, _) = $0 { return candidate != question }
            return false
        }
        matching.sort { lhs, rhs in
            lhs.question != rhs.question ? lhs.question < rhs.question : lhs.field < rhs.field
        }
        return matching.map(\.text).filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    package static func mergingRecoveredAnswer(_ answer: String, into existing: String) -> String {
        if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return answer
        }
        if existing.hasSuffix("\n\n") {
            return existing + answer
        }
        if existing.hasSuffix("\n") {
            return existing + "\n" + answer
        }
        return existing + "\n\n" + answer
    }

    package func appendToDraft(_ text: String, owner: String? = nil) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let existing = store.kept(.draft(owner: owner), of: agent)?.text ?? ""
        let merged = Self.mergingRecoveredAnswer(text, into: existing)
        let selection = NSRange(location: (merged as NSString).length, length: 0)
        store.keep([.draft(owner: owner): UnsentTextStore.Kept(text: merged, selection: selection)], of: agent) { _ in
            false
        }
    }
}
