import HeelerChatCore
import HeelerCore
import HeelerDomain
import UIKit

struct ChatSwarmPanelActions {
    var timeline: ChatTimelineActions
    var loadConversation:
        @MainActor (_ conversationID: String, _ isWorking: Bool, _ loadsEarlier: Bool) async
            -> Result<ChatTranscript, ChatToolOutputFailure>
    var loadOutput:
        @MainActor (_ conversationID: String, _ tool: ChatToolActivity) async
            -> Result<ChatExpandedOutput, ChatToolOutputFailure>
    var relaying: @MainActor (_ member: String) -> [String]
    var remind: @MainActor (ChatSwarmReminder) -> Void
    var showApproval: @MainActor (_ member: String?) -> Void
    var openImage: @MainActor (_ shot: ChatSwarmShot, _ placeholder: UIImage?) -> Void
    var hideKeyboard: @MainActor () -> Void
}
