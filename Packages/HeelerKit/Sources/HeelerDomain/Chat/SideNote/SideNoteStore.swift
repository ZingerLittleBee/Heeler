import Foundation
import Observation
import HeelerCore
import HeelerChatCore

@MainActor
@Observable
package final class SideNoteStore {
    package private(set) var note: SideNote?
    package private(set) var isPressing = false
    @ObservationIgnored private let io: BlockedScreenIO
    @ObservationIgnored private let program: ChatProgram
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private let settle: Duration
    @ObservationIgnored private var activity: ChatAgentActivity = .unknown
    @ObservationIgnored private var readsAfterTurn = 0
    @ObservationIgnored private var isVisible = false
    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored private var hasEnded = false
    @ObservationIgnored private var watch: Task<Void, Never>?

    package init(
        io: BlockedScreenIO, program: ChatProgram, interval: Duration = .seconds(3),
        settle: Duration = .milliseconds(800)
    ) {
        self.io = io
        self.program = program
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
        readsAfterTurn = activity == .working ? 3 : 0
        activity = next
        restart()
    }

    package func press(_ choice: SideNote.Choice) async {
        guard !isPressing, !hasEnded, note?.choices.contains(choice) == true else { return }
        isPressing = true
        stop()
        let key = String(choice.key)
        let program = program
        let offers: @Sendable (ANSIScreen) async -> Bool = {
            SideNote.read($0, program: program)?.choice(typed: key) == choice
        }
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
        activity == .working || note != nil || readsAfterTurn > 0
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
            let next = SideNote.read(screen, program: program)
            if next != note { note = next }
        }
        if readsAfterTurn > 0 { readsAfterTurn -= 1 }
        return keepsWatching
    }
}
