import Foundation
import Observation

@MainActor
@Observable
final class WhatsNewStore {
    static let seenKey = "whats-new.seen"
    static let lastPromptKey = "whats-new.last-prompt"
    static let chatResumeTipKey = "whats-new.chat-resume-tip-done"
    static let promptInterval: TimeInterval = 7 * 24 * 60 * 60
    static let promptLimit = 3

    var context = WhatsNewContext()
    private(set) var seen: Set<WhatsNewHighlight.ID>
    private(set) var isSeeded: Bool
    private(set) var lastPromptAt: Date?
    private(set) var isChatResumeTipDone: Bool

    @ObservationIgnored let highlights: [WhatsNewHighlight]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: @MainActor () -> Date

    init(
        defaults: UserDefaults = .standard,
        highlights: [WhatsNewHighlight] = WhatsNewHighlight.catalog,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.defaults = defaults
        self.highlights = highlights
        self.now = now
        let stored = defaults.stringArray(forKey: Self.seenKey)
        seen = Set(stored ?? [])
        isSeeded = stored != nil
        lastPromptAt = defaults.object(forKey: Self.lastPromptKey) as? Date
        isChatResumeTipDone = defaults.bool(forKey: Self.chatResumeTipKey)
    }

    var relevantHighlights: [WhatsNewHighlight] {
        highlights.filter { $0.isRelevant(in: context) }
    }

    func isUnseen(_ highlight: WhatsNewHighlight) -> Bool {
        isSeeded && !seen.contains(highlight.id)
    }

    var unseenHighlights: [WhatsNewHighlight] {
        relevantHighlights.filter(isUnseen)
    }

    var hasUnseen: Bool { !unseenHighlights.isEmpty }

    var isPromptDue: Bool {
        guard hasUnseen else { return false }
        guard let lastPromptAt else { return true }
        return now().timeIntervalSince(lastPromptAt) >= Self.promptInterval
    }

    var promptHighlights: [WhatsNewHighlight] {
        Array(unseenHighlights.prefix(Self.promptLimit))
    }

    func seed(isNewInstall: Bool) {
        guard !isSeeded else { return }
        isSeeded = true
        if isNewInstall {
            seen = Set(highlights.map(\.id))
        }
        persistSeen()
    }

    func promptDidShow(_ shown: [WhatsNewHighlight]) {
        let date = now()
        lastPromptAt = date
        defaults.set(date, forKey: Self.lastPromptKey)
        markSeen(shown.map(\.id))
    }

    func markSeen(_ ids: some Sequence<WhatsNewHighlight.ID>) {
        let updated = seen.union(ids)
        guard updated != seen else { return }
        let added = updated.subtracting(seen)
        seen = updated
        persistSeen()
        if added.contains(WhatsNewHighlight.chatResumeCommandID) { chatResumeTipDidFinish() }
    }

    func chatResumeTipDidFinish() {
        guard !isChatResumeTipDone else { return }
        isChatResumeTipDone = true
        defaults.set(true, forKey: Self.chatResumeTipKey)
        markSeen([WhatsNewHighlight.chatResumeCommandID])
    }

    private func persistSeen() {
        defaults.set(seen.sorted(), forKey: Self.seenKey)
    }
}
