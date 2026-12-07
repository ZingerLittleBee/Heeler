import Foundation
import Observation

@MainActor
@Observable
package final class ClaudeSideNoteStore {
    package private(set) var note: ClaudeSideNote?
    package private(set) var isPressing = false
    @ObservationIgnored private let io: BlockedScreenIO
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private let settle: Duration
    @ObservationIgnored private var activity: ChatAgentActivity = .unknown
    @ObservationIgnored private var isVisible = false
    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored private var hasEnded = false
    @ObservationIgnored private var watch: Task<Void, Never>?

    package init(io: BlockedScreenIO, interval: Duration = .seconds(3), settle: Duration = .milliseconds(800)) {
        self.io = io
        self.interval = interval
        self.settle = settle
    }

    package func show() {
        isVisible = true
        restart()
    }

    package func hide() {
        isVisible = false
        stop()
    }

    package func suspend() {
        isSuspended = true
        stop()
    }

    package func resume() {
        isSuspended = false
        restart()
    }

    package func end() {
        hasEnded = true
        stop()
        note = nil
    }

    package func update(activity next: ChatAgentActivity) {
        guard next != activity else { return }
        activity = next
        restart()
    }

    package func press(_ choice: ClaudeSideNote.Choice) async {
        guard !isPressing, !hasEnded, note?.choices.contains(choice) == true else { return }
        isPressing = true
        stop()
        let key = String(choice.key)
        let offers: @Sendable (ANSIScreen) async -> Bool = { ClaudeSideNote.read($0)?.choice(typed: key) == choice }
        do {
            if io.typeWhileShowing == nil {
                guard await offers(try await io.readScreen()) else { throw CancellationError() }
            }
            try await io.type(.keys([key]), whileShowing: offers)
            try? await Task.sleep(for: settle)
        } catch {}
        isPressing = false
        restart()
    }

    private var keepsWatching: Bool {
        activity == .working || note != nil
    }

    private func restart() {
        stop()
        guard isVisible, !isSuspended, !hasEnded, !isPressing else { return }
        let interval = interval
        watch = Task { [weak self] in
            while !Task.isCancelled {
                guard let keeps = await self?.readAgain(), keeps else { return }
                try? await Task.sleep(for: interval)
            }
        }
    }

    private func stop() {
        watch?.cancel()
        watch = nil
    }

    private func readAgain() async -> Bool {
        if let screen = try? await io.readScreen(), !Task.isCancelled, !hasEnded {
            let next = ClaudeSideNote.read(screen)
            if next != note { note = next }
        }
        return keepsWatching
    }
}
