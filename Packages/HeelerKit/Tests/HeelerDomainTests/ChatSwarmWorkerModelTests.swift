import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
@testable import HeelerDomain

@Suite("ChatSwarmWorkerModel pagination")
struct ChatSwarmWorkerModelTests {
    @Test @MainActor func buildStatePlacesLoadEarlierRowBeforeEntriesWhenAvailable() {
        let model = ChatSwarmWorkerModel()
        let entry = ChatEntry(
            id: ChatEntryID("step-1"),
            sourceOffset: 100,
            content: .assistant(ChatAssistantMessage(text: "Done.")))

        let available = model.buildState(
            memberName: "worker-1",
            member: nil,
            assignment: nil,
            isAssignmentExpanded: false,
            isLoading: false,
            failureMessage: nil,
            entries: [entry],
            older: .available,
            expandedEntries: [])
        #expect(available.items.map(\.id) == [.loadEarlier, .entry(entry.id)])
        #expect(available.items.first?.payload == .loadEarlier(.available))

        let loading = model.buildState(
            memberName: "worker-1",
            member: nil,
            assignment: nil,
            isAssignmentExpanded: false,
            isLoading: false,
            failureMessage: nil,
            entries: [entry],
            older: .loading,
            expandedEntries: [])
        #expect(loading.items.first?.payload == .loadEarlier(.loading))

        let failed = model.buildState(
            memberName: "worker-1",
            member: nil,
            assignment: nil,
            isAssignmentExpanded: false,
            isLoading: false,
            failureMessage: nil,
            entries: [entry],
            older: .failed("Disconnected"),
            expandedEntries: [])
        #expect(failed.items.first?.payload == .loadEarlier(.failed("Disconnected")))

        let reached = model.buildState(
            memberName: "worker-1",
            member: nil,
            assignment: nil,
            isAssignmentExpanded: false,
            isLoading: false,
            failureMessage: nil,
            entries: [entry],
            older: .reachedStart,
            expandedEntries: [])
        #expect(reached.items.map(\.id) == [.entry(entry.id)])
    }
}
