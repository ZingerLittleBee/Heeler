import Foundation
import HeelerCore

package enum AgentTerminalDisplayTitle {
    /// The Tab's name when the user set one, else the Agent's own title, else
    /// its program name, so one rename in herdr or Heeler reads the same in both.
    package static func title(for agent: ConsoleAgent) -> String {
        agent.customTabLabel ?? (agent.agent.title.isEmpty ? agent.agent.displayName : agent.agent.title)
    }
}

package enum ChatCandidateCopy {
    package static func untitledConversation(_ sessionID: String) -> String {
        String(localized: "Conversation \(shortID(sessionID))")
    }

    private static func shortID(_ sessionID: String) -> String {
        let characters = Array(sessionID)
        let isTimeOrdered = characters.count == 36 && characters[14] == "7"
        return String(isTimeOrdered ? sessionID.suffix(8) : sessionID.prefix(8))
    }
}

package enum HostHelperRemovalCopy {
    package static let removalMessage = String(localized: "This stops its service and deletes its files, its Pi and Oh My Pi extensions and this Host's notification registrations, and undoes the OpenCode edit this device made. Systemd linger and the Grok Build setting stay as they are.")
    package static let macOSRemovalMessage = String(localized: "This stops its service and deletes its files, its Pi and Oh My Pi extensions and this Host's notification registrations, and undoes the OpenCode edit this device made. The Grok Build setting stays as it is.")
}
