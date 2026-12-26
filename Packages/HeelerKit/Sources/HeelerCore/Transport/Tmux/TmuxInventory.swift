import Foundation

/// What a tmux server lists at one moment (ADR 0045): every pane of every
/// session, in the order `list-panes -a` gives them. A window linked into
/// several sessions is listed once under each, and Heeler's own sessions are
/// listed like any other: `TmuxOrganization` decides what the Console shows.
package struct TmuxInventory: Equatable, Sendable {
    /// The server every row came from. Nil for a server with no pane to name it.
    package var instance: TmuxServerInstance?
    package var panes: [Pane] = []

    /// One pane under one session that links its window.
    package struct Pane: Equatable, Sendable {
        /// tmux's ids, as it writes them: `$1`, `@4`, `%7`. A server never
        /// gives one out twice, and another instance starts over.
        package var sessionID: String
        package var sessionName: String
        package var windowID: String
        package var windowIndex: Int
        package var windowName: String
        package var windowRenamesAutomatically = false
        package var paneID: String
        package var paneIndex: Int
        /// The process the pane started. Its terminal's foreground is asked of it.
        /// Zero once the terminal has closed on tmux 3.8, which then names none.
        package var processID: Int
        /// `pane_current_command`: the name of the process leading the pane's
        /// foreground process group, as tmux reads it.
        package var command: String
        /// `pane_current_path`: where that process is.
        package var path: String
        package var width: Int
        package var height: Int
        /// The pane's program exited and `remain-on-exit` kept the pane.
        package var isDead: Bool
        /// A `pipe-pane` is attached, Heeler's or the user's.
        package var hasPipe: Bool
        /// The pane's `@heeler-status`, `@heeler-session`, `@heeler-pipe` and
        /// `@heeler-chat`, as they are set. Empty when unset.
        package var status = ""
        package var agentSession = ""
        package var pipeMark = ""
        /// The session's `@heeler-attach` and `@heeler-worktree`.
        package var attachMark = ""
        package var worktree = ""
        package var chatPick = ""
        package var helperLead = ""
        package var title = ""
        /// Present only while the named foreground process still owns the tty.
        package var namedProgram: String?
        package var managementName: String?
        /// The arguments of the process leading the pane's foreground process
        /// group, as last read: the loop reads them again only when `command` or
        /// the program `status` names changed. Nil when they could not be read.
        package var foregroundArguments: [String]?

        package init(
            sessionID: String,
            sessionName: String,
            windowID: String,
            windowIndex: Int,
            windowName: String,
            windowRenamesAutomatically: Bool = false,
            paneID: String,
            paneIndex: Int,
            processID: Int,
            command: String,
            path: String,
            width: Int,
            height: Int,
            isDead: Bool,
            hasPipe: Bool,
            status: String = "",
            agentSession: String = "",
            pipeMark: String = "",
            attachMark: String = "",
            worktree: String = "",
            chatPick: String = "",
            helperLead: String = "",
            title: String = "",
            namedProgram: String? = nil,
            managementName: String? = nil,
            foregroundArguments: [String]? = nil
        ) {
            self.sessionID = sessionID
            self.sessionName = sessionName
            self.windowID = windowID
            self.windowIndex = windowIndex
            self.windowName = windowName
            self.windowRenamesAutomatically = windowRenamesAutomatically
            self.paneID = paneID
            self.paneIndex = paneIndex
            self.processID = processID
            self.command = command
            self.path = path
            self.width = width
            self.height = height
            self.isDead = isDead
            self.hasPipe = hasPipe
            self.status = status
            self.agentSession = agentSession
            self.pipeMark = pipeMark
            self.attachMark = attachMark
            self.worktree = worktree
            self.chatPick = chatPick
            self.helperLead = helperLead
            self.title = title
            self.namedProgram = namedProgram
            self.managementName = managementName
            self.foregroundArguments = foregroundArguments
        }

        /// A session of Heeler's own, kept for showing one Pane (ADR 0045).
        package var isInHeelerSession: Bool { !attachMark.isEmpty }
    }

    package init(instance: TmuxServerInstance? = nil, panes: [Pane] = []) {
        self.instance = instance
        self.panes = panes
    }
}

package extension TmuxServerInstance {
    /// One word for this run of the server, where a herdr-core Host has a core id.
    var id: String { "tmux-\(pid)-\(startTime)" }
}
