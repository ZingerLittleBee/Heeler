import Foundation
import HeelerCore

@MainActor
final class ChatSwarmReaderQueue {
    enum Reader: Equatable {
        case page
        case recentSteps
    }

    private struct Waiter {
        let id: UUID
        let reader: Reader
        let continuation: CheckedContinuation<Bool, Never>
    }

    static let shared = ChatSwarmReaderQueue()
    private static let capacity = 4

    private var openPages = 0
    private var isReading = false
    private var waiters: [Waiter] = []
    private var transcripts: [(conversation: String, transcript: ChatTranscript)] = []

    func pageOpened() {
        openPages += 1
    }

    func pageClosed() {
        openPages = max(0, openPages - 1)
        admitNext()
    }

    func read<Value: Sendable>(for reader: Reader, _ body: @MainActor () async -> Value) async -> Value? {
        guard await enter(for: reader) else { return nil }
        let value = await body()
        isReading = false
        admitNext()
        return value
    }

    func kept(_ conversation: String) -> ChatTranscript? {
        transcripts.first { $0.conversation == conversation }?.transcript
    }

    func keep(_ transcript: ChatTranscript, of conversation: String) {
        transcripts.removeAll { $0.conversation == conversation }
        transcripts.append((conversation, transcript))
        if transcripts.count > Self.capacity { transcripts.removeFirst() }
    }

    private func canRead(_ reader: Reader) -> Bool {
        reader == .page || openPages == 0
    }

    private func enter(for reader: Reader) async -> Bool {
        guard !Task.isCancelled else { return false }
        if !isReading, canRead(reader) {
            isReading = true
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    waiters.append(Waiter(id: id, reader: reader, continuation: continuation))
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.cancel(id)
            }
        }
    }

    private func cancel(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(returning: false)
    }

    private func admitNext() {
        guard !isReading else { return }
        let next = waiters.firstIndex { $0.reader == .page } ?? waiters.firstIndex { canRead($0.reader) }
        guard let next else { return }
        isReading = true
        waiters.remove(at: next).continuation.resume(returning: true)
    }
}
