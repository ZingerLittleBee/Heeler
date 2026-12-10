import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

@MainActor
@Observable
package final class WhatsNewStore {
    package static let seenKey = "whats-new.seen"
    package static let lastPromptKey = "whats-new.last-prompt"
    package static let chatResumeTipKey = "whats-new.chat-resume-tip-done"
    package static let promptInterval: TimeInterval = 7 * 24 * 60 * 60
    package static let promptLimit = 3

    package var context = WhatsNewContext()
    package private(set) var seen: Set<WhatsNewHighlight.ID> = []
    package private(set) var isSeeded = false
    package private(set) var lastPromptAt: Date?
    package private(set) var isChatResumeTipDone = false
    package private(set) var isAwaitingProtectedData = false

    @ObservationIgnored package let highlights: [WhatsNewHighlight]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let isProtectedDataAvailable: @MainActor () -> Bool

    package init(
        defaults: UserDefaults = .standard,
        highlights: [WhatsNewHighlight] = WhatsNewHighlight.catalog,
        now: @escaping @MainActor () -> Date = { Date() },
        isProtectedDataAvailable: @escaping @MainActor () -> Bool = {
            #if canImport(UIKit)
            UIApplication.shared.isProtectedDataAvailable
            #else
            true
            #endif
        }
    ) {
        self.defaults = defaults
        self.highlights = highlights
        self.now = now
        self.isProtectedDataAvailable = isProtectedDataAvailable
        if isProtectedDataAvailable() {
            load()
        } else {
            isAwaitingProtectedData = true
        }
    }

    @discardableResult
    package func reloadIfAwaitingProtectedData() -> Bool {
        guard isAwaitingProtectedData, isProtectedDataAvailable() else { return false }
        isAwaitingProtectedData = false
        load()
        return true
    }

    private func load() {
        let stored = defaults.stringArray(forKey: Self.seenKey)
        seen = Set(stored ?? [])
        isSeeded = stored != nil
        lastPromptAt = defaults.object(forKey: Self.lastPromptKey) as? Date
        isChatResumeTipDone = defaults.bool(forKey: Self.chatResumeTipKey)
    }

    package var relevantHighlights: [WhatsNewHighlight] {
        highlights.filter { $0.isRelevant(in: context) }
    }

    package func isUnseen(_ highlight: WhatsNewHighlight) -> Bool {
        isSeeded && !seen.contains(highlight.id)
    }

    package var unseenHighlights: [WhatsNewHighlight] {
        relevantHighlights.filter(isUnseen)
    }

    package var hasUnseen: Bool { !unseenHighlights.isEmpty }

    package var isPromptDue: Bool {
        guard hasUnseen else { return false }
        guard let lastPromptAt else { return true }
        return now().timeIntervalSince(lastPromptAt) >= Self.promptInterval
    }

    package var promptHighlights: [WhatsNewHighlight] {
        Array(unseenHighlights.prefix(Self.promptLimit))
    }

    package func seed(isNewInstall: Bool) {
        guard !isAwaitingProtectedData, !isSeeded else { return }
        isSeeded = true
        if isNewInstall {
            seen = Set(highlights.map(\.id))
        }
        persistSeen()
    }

    package func promptDidShow(_ shown: [WhatsNewHighlight]) {
        guard !isAwaitingProtectedData else { return }
        let date = now()
        lastPromptAt = date
        defaults.set(date, forKey: Self.lastPromptKey)
        markSeen(shown.map(\.id))
    }

    package func markSeen(_ ids: some Sequence<WhatsNewHighlight.ID>) {
        guard !isAwaitingProtectedData else { return }
        let updated = seen.union(ids)
        guard updated != seen else { return }
        let added = updated.subtracting(seen)
        seen = updated
        persistSeen()
        if added.contains(WhatsNewHighlight.chatResumeCommandID) { chatResumeTipDidFinish() }
    }

    package func chatResumeTipDidFinish() {
        guard !isAwaitingProtectedData, !isChatResumeTipDone else { return }
        isChatResumeTipDone = true
        defaults.set(true, forKey: Self.chatResumeTipKey)
        markSeen([WhatsNewHighlight.chatResumeCommandID])
    }

    private func persistSeen() {
        defaults.set(seen.sorted(), forKey: Self.seenKey)
    }
}
