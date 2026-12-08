import Foundation
import HeelerChatCore

extension AgyBackgroundTaskStop.Transcript {
    package init(chat: AgentChatStore, awaitsRecord: @escaping @MainActor () -> Bool) {
        self.init(
            awaitsRecord: awaitsRecord,
            openTurn: {
                let transcript = chat.conversation.transcript
                return AgyBackgroundTaskStop.OpenTurn(
                    conversation: chat.conversationGeneration, firstEntry: transcript.turns.last?.firstEntryID,
                    commands: transcript.openTurnBackgroundCommands)
            },
            isCurrent: { chat.hasReadSinceTurnStarted },
            readAgain: { await chat.readAgain(within: $0, until: $1) })
    }
}
