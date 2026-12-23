import Foundation
import HeelerCore
import HeelerChatCore
import HeelerDomain
import Observation

@MainActor
@Observable
final class ChatConversationReader {
    private(set) var transcript: ChatTranscript?
    private(set) var revision = 0
    private(set) var failure: ChatToolOutputFailure?
    private(set) var earlierFailure: String?
    private(set) var isLoadingEarlier = false
    @ObservationIgnored private(set) var outputs = ChatToolOutputs()
    @ObservationIgnored private var sleeper: Task<Void, Never>?
    @ObservationIgnored private var isWoken = false

    var older: ChatOlderHistory {
        guard transcript?.needsOlderHistory == true else { return .reachedStart }
        if isLoadingEarlier { return .loading }
        if let earlierFailure { return .failed(earlierFailure) }
        return .available
    }

    func marking(_ entries: [ChatEntry]) -> [ChatEntry] {
        outputs.marking(entries)
    }

    func show(_ kept: ChatTranscript?) {
        guard transcript == nil, let kept else { return }
        transcript = kept
        revision &+= 1
    }

    func wake() {
        isWoken = true
        sleeper?.cancel()
    }

    func retry() {
        failure = nil
        wake()
    }

    func loadEarlier() {
        guard !isLoadingEarlier, transcript?.needsOlderHistory == true else { return }
        earlierFailure = nil
        isLoadingEarlier = true
        wake()
    }

    func loadOutput(
        _ id: ChatEntryID,
        from load: @escaping @MainActor (ChatToolActivity) async -> Result<ChatExpandedOutput, ChatToolOutputFailure>
    ) {
        guard case .tool(let tool)? = transcript?.entries.last(where: { $0.id == id })?.content,
            let reference = tool.output, outputs.needsRead(id, at: reference)
        else { return }
        outputs.begin(id, at: reference)
        revision &+= 1
        Task {
            let result = await load(tool)
            outputs.finish(id, at: reference, with: result)
            revision &+= 1
        }
    }

    func run(
        isRunning: @MainActor () -> Bool,
        load: @MainActor (_ isWorking: Bool, _ loadsEarlier: Bool) async -> Result<ChatTranscript, ChatToolOutputFailure>
    ) async {
        isWoken = false
        await refresh(isRunning: isRunning, load: load)
        while !Task.isCancelled {
            var wokeEarly = false
            if isWoken {
                isWoken = false
                wokeEarly = true
            } else {
                let sleeper = Task<Void, Never> { try? await Task.sleep(for: .seconds(2)) }
                self.sleeper = sleeper
                await withTaskCancellationHandler {
                    await sleeper.value
                } onCancel: {
                    sleeper.cancel()
                }
                self.sleeper = nil
                if isWoken {
                    isWoken = false
                    wokeEarly = true
                }
            }
            guard !Task.isCancelled else { return }
            if wokeEarly || isRunning() {
                await refresh(isRunning: isRunning, load: load)
            }
        }
    }

    private func refresh(
        isRunning: @MainActor () -> Bool,
        load: @MainActor (_ isWorking: Bool, _ loadsEarlier: Bool) async -> Result<ChatTranscript, ChatToolOutputFailure>
    ) async {
        let loadsEarlier = isLoadingEarlier
        let result = await load(isRunning(), loadsEarlier)
        if loadsEarlier { isLoadingEarlier = false }
        switch result {
        case .success(let loaded):
            if transcript != loaded {
                transcript = loaded
                revision &+= 1
            }
            if failure != nil { failure = nil }
        case .failure(let newFailure):
            guard !Task.isCancelled else { return }
            if loadsEarlier, case .unreadable(let reason) = newFailure {
                earlierFailure = reason
            } else if failure != newFailure {
                failure = newFailure
            }
        }
    }
}
