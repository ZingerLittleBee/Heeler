import Foundation
import HeelerCore

package struct GrokStoreSideQuestions: Sendable {
    private struct Fork: Sendable {
        var observation: ChatSideQuestionObservation?
        var isSettled = false
    }

    private static let listedFolders = 500
    private static let foldersCheckedAtFirst = 24
    private static let checksPerLook = 12
    private static let looksPerFolder = 3
    private static let readBudget = 128 << 10

    private var missedLooks: [String: Int] = [:]
    private var ignored: Set<String> = []
    private var forks: [String: Fork] = [:]
    private var order: [String] = []
    private var hasListed = false

    package init() {}

    package var observations: [ChatSideQuestionObservation] { order.compactMap { forks[$0]?.observation } }

    package mutating func look(
        in sessions: String, parent: String, parentPrompts: Set<String>, files: ChatHostFiles
    ) async throws {
        let listing = try await files.list(
            RemoteFileListingRequest(
                directory: sessions, kinds: [.directory], maximumEntries: Self.listedFolders,
                sortOrder: .newestModifiedFirst))
        let names = (listing?.entries ?? []).map(\.name).filter { name in
            name != parent && ConversationReference.lowercaseUUID(name) == name
        }
        if !hasListed {
            hasListed = true
            ignored = Set(names.dropFirst(Self.foldersCheckedAtFirst))
        }
        if listing?.truncated != true, listing?.scanIncomplete != true {
            let present = Set(names)
            for name in order where !present.contains(name) && forks[name]?.isSettled == false {
                forks[name]?.isSettled = true
                forks[name]?.observation?.phase = .cancelled
            }
        }
        for name in names.filter({ forks[$0] == nil && !ignored.contains($0) }).prefix(Self.checksPerLook) {
            try await check(name, in: sessions, parent: parent, files: files)
        }
        for name in order where forks[name]?.isSettled == false {
            try await read(name, in: sessions, parentPrompts: parentPrompts, files: files)
        }
    }

    private mutating func check(
        _ name: String, in sessions: String, parent: String, files: ChatHostFiles
    ) async throws {
        let folder = RemoteFilePath.join(sessions, name)
        guard try await files.status(RemoteFilePath.join(folder, GrokStoreLocator.sideQuestionMarker)) != nil,
            let fork = try await files.read(
                path: RemoteFilePath.join(folder, GrokStoreLocator.forkParentFile), from: 0, to: 64, chunk: 64)
        else {
            missedLooks[name, default: 0] += 1
            if missedLooks[name, default: 0] >= Self.looksPerFolder {
                missedLooks[name] = nil
                ignored.insert(name)
            }
            return
        }
        missedLooks[name] = nil
        guard String(decoding: fork, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == parent
        else {
            ignored.insert(name)
            return
        }
        forks[name] = Fork()
        order.append(name)
    }

    private mutating func read(
        _ name: String, in sessions: String, parentPrompts: Set<String>, files: ChatHostFiles
    ) async throws {
        guard let queryGrokStore = files.queryGrokStore else { return }
        let path = RemoteFilePath.join(sessions, name, GrokStoreLocator.fileName)
        let database = WindowsStagePath.windowsPath(fromSFTP: path) ?? path
        guard case .records(let records) = try await queryGrokStore(
            GrokStoreQuery(database: database, kind: .tail(budget: Self.readBudget, turns: 1))),
            let last = records.turns.last, last.kind == .agent, last.opensWithPrompt,
            let prompt = records.items.first(where: { $0.position == GrokStorePosition(turn: last.index, item: 0) }),
            !parentPrompts.contains(prompt.hash)
        else { return }
        let turn = GrokStoreTranslator.Turn(last)
        let answer = records.items.compactMap { item -> String? in
            guard item.position.item > 0 else { return nil }
            return GrokStoreMessage(item.head).message(1)?.string(1)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        let phase: ChatSideQuestionObservation.Phase =
            switch turn.ending?.outcome {
            case nil: .answering
            case 2: .cancelled
            case 3: .failed(Self.capped(turn.ending?.error ?? ChatSideQuestionRules.genericFailure, to: ChatSideQuestionRules.recordedQuestionCap))
            default: answer.isEmpty ? .ended : .answered(Self.capped(answer, to: GrokSideQuestionFollower.replyCap))
            }
        let question = GrokStoreTranslator.promptText(prompt).text?.trimmingCharacters(in: .whitespacesAndNewlines)
        forks[name] = Fork(
            observation: ChatSideQuestionObservation(
                id: name, question: question.map { Self.capped($0, to: ChatSideQuestionRules.recordedQuestionCap) },
                phase: phase,
                finishedAt: turn.ending?.endedAt.map { Date(timeIntervalSince1970: Double($0) / 1_000) }),
            isSettled: phase != .answering)
    }

    private static func capped(_ text: String, to length: Int) -> String {
        GrokSideQuestionFollower.capped(text, maxLength: length)
    }
}
