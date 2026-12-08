import Foundation
import HeelerCore
import HeelerChatCore

extension ChatUnavailableReason {
    package var title: String {
        switch self {
        case .amp(.missing): String(localized: "Connect Amp Chat")
        case .amp(.update): String(localized: "Update Amp Plugin")
        case .amp(.reload): String(localized: "Reload the Amp Plugin")
        case .amp(.noThread): String(localized: "Open an Amp Thread")
        case .amp: String(localized: "Amp Chat Is Unavailable")
        case .noSession(.agy), .noConversationYet, .awaitingFirstMessage: String(localized: "No Messages Yet")
        case .noSession, .droidSessionUnconfirmed: String(localized: "Waiting for Conversation")
        case .unidentifiedSession: String(localized: "Conversation Not Identified")
        case .notFound, .mismatched, .sessionStore(_, .sessionMissing): String(localized: "Conversation Not Found")
        case .compressed: String(localized: "Conversation Compressed")
        case .unsupportedSession, .unsupportedFormat, .sessionStore: String(localized: "Conversation Not Readable")
        case .startScreen: String(localized: "Not in This Conversation")
        case .cannotTellSession, .multipleSessions, .cannotTellSessionOnWindows, .cannotReadProcessesOnWindows,
            .extensionNotLoaded, .cannotTellSessionOnRex:
            String(localized: "Can't Tell the Conversation")
        case .transcriptOff: String(localized: "Transcript Saving Is Off")
        case .codexSharedDaemon:
            String(localized: "Codex Started Without \(ChatLaunchNotice.unbrokenNoDaemon)")
        case .codexReportedElsewhere: String(localized: "Another Terminal's Conversation")
        }
    }

    package var systemImage: String {
        switch self {
        case .noSession, .noConversationYet, .awaitingFirstMessage, .droidSessionUnconfirmed: "bubble.left.and.bubble.right"
        case .notFound, .mismatched, .sessionStore(_, .sessionMissing): "doc.text.magnifyingglass"
        default: "exclamationmark.bubble"
        }
    }

    package var explanation: String {
        switch self {
        case .amp(let problem): problem.explanation
        case .noSession(.amp), .unidentifiedSession(.amp): AmpChatProblem.unidentified.explanation
        case .noSession(.claude):
            String(localized: "Herdr hasn't reported a Claude Code session ID for this Agent. Chat will keep checking. You can continue in the Agent terminal.")
        case .noSession(.devin), .unidentifiedSession(.devin), .cannotTellSession(.devin):
            String(localized: "Open this Devin terminal. Finish directory trust or sign-in there. For a shared daemon, resume the session with devin --process-model in-process -r SESSION.")
        case .noSession(.droid):
            String(localized: "Droid has not reported its session ID. Finish startup in the terminal and check the Droid integration on the Host if this persists.")
        case .unidentifiedSession(.droid):
            String(localized: "Droid reported an unrecognized session ID. Chat cannot identify its transcript.")
        case .noSession(.codex):
            String(localized: "Codex reports its conversation after a prompt. Send one to show it here.")
        case .noSession(.pi):
            String(localized: "Herdr hasn't reported a Pi conversation for this Agent yet. Pi reports it once it has started, after you answer whether to trust the project folder. If this lasts, check the Pi integration on the Host. Chat will keep checking, and you can continue in the Agent terminal.")
        case .noSession(.omp):
            String(localized: "Herdr hasn't reported an Oh My Pi conversation for this Agent yet. Oh My Pi reports it once it has started. If this lasts, check the OMP integration on the Host. Chat will keep checking, and you can continue in the Agent terminal.")
        case .noSession(.grok):
            String(localized: "Herdr hasn't reported a Grok Build session ID for this Agent. Grok Build reports one when a session starts, including after /new or /clear. Chat keeps checking; you can continue in the Agent terminal.")
        case .noSession(.opencode):
            String(localized: "Herdr hasn't reported an OpenCode conversation for this Agent yet. OpenCode reports one once a conversation is open: send a first message in the terminal, or open a session there. Chat will keep checking, and you can continue in the Agent terminal.")
        case .noSession(.agy):
            String(localized: "Antigravity CLI reports its conversation after a message. Send one to show it here.")
        case .unidentifiedSession(.claude), .unidentifiedSession(.codex), .unidentifiedSession(.pi),
            .unidentifiedSession(.omp), .unidentifiedSession(.grok):
            String(localized: "Herdr names this Agent's session without an id, which happens after resuming a conversation by name. Chat can't tell which transcript is its own.")
        case .unidentifiedSession(.opencode):
            String(localized: "Herdr reports a session name that isn't an OpenCode session id, so Chat can't tell which conversation is this Agent's.")
        case .unidentifiedSession(.agy):
            String(localized: "Herdr reports a session name that isn't an Antigravity CLI conversation id, so Chat can't tell which conversation is this Agent's.")
        case .unsupportedSession:
            String(localized: "Herdr reports a session Chat doesn't read.")
        case .notFound(let searchedAll):
            searchedAll
                ? String(localized: "Heeler couldn't find this conversation's transcript on the Host. It keeps looking while Chat is open.")
                : String(localized: "Heeler hasn't found this conversation's transcript yet. It keeps looking while Chat is open.")
        case .awaitingFirstMessage(let program):
            program.writesNewConversationWithFirstReply
                ? String(localized: "\(program.chatName) saves this conversation after its first reply. Send a message to start it.")
                : String(localized: "\(program.chatName) saves this conversation once it has a first message. Send a message to start it.")
        case .compressed:
            String(localized: "Codex compressed this conversation's rollout, which Chat can't read.")
        case .mismatched:
            String(localized: "The transcript under this session's name holds another conversation.")
        case .unsupportedFormat(let format):
            String(localized: "Chat can't read \(format).")
        case .sessionStore(_, let problem):
            problem.explanation
        case .startScreen(let program):
            String(localized: "\(program.chatName) is on its home screen, so the conversation Herdr reported is no longer open there. Open a conversation in the terminal, or send a first message there to start one. Chat follows it once Herdr reports it.")
        case .cannotTellSession(.droid):
            String(localized: "Install Heeler’s Droid hook, then restart or resume Droid in this terminal so Chat can follow its conversation.")
        case .droidSessionUnconfirmed:
            String(localized: "Droid’s hook named this session. Chat follows it once Droid’s own log confirms it, which can take half a minute. If this lasts, restart or resume Droid in this terminal.")
        case .cannotTellSession(.pi):
            String(localized: "Install the Host Helper from this Host's details, then restart Pi.")
        case .cannotTellSession(.omp):
            String(localized: "Install the Host Helper from this Host's details and restart Oh My Pi, or send a first message in the terminal.")
        case .cannotTellSession(let program):
            program.sessionEvidenceHelp
        case .multipleSessions(.codex, _):
            String(
                localized: "This Codex holds multiple conversations. Exit Codex and run \("codex resume \(ChatLaunchNotice.unbrokenNoDaemon)").",
                comment: "In Chat's place when Codex holds multiple conversations after /new: the resume command")
        case .multipleSessions(let program, _):
            String(
                localized: "This \(program.chatName) holds multiple conversations. Restart it to reconnect Chat.",
                comment: "In Chat's place when an Agent holds multiple conversations after /new: the program's name")
        case .noConversationYet(let program):
            String(
                localized: "\(program.chatName) starts a conversation with its first message. Send one here or in the terminal, and Chat follows it.",
                comment: "In Chat's place before the program started a conversation: the program's name")
        case .extensionNotLoaded(let program, let turnedOff):
            switch (turnedOff, program == .omp) {
            case (true, false):
                String(
                    localized: "Restart \(program.chatName) without \(Self.unbrokenNoExtensions).",
                    comment: "In Chat's place when Pi or Oh My Pi started with --no-extensions: program name, then the flag")
            case (true, true):
                String(
                    localized: "Restart Oh My Pi without \(Self.unbrokenNoExtensions), or send a first message in the terminal.",
                    comment: "In Chat's place when Oh My Pi started with --no-extensions: the flag")
            case (false, false):
                String(
                    localized: "Restart \(program.chatName) with extensions enabled so it loads Heeler's extension.",
                    comment: "In Chat's place when Heeler's extension is installed but not loaded: program name")
            case (false, true):
                String(
                    localized: "Restart Oh My Pi with extensions enabled, or send a first message in the terminal.",
                    comment: "In Chat's place when Heeler's extension is installed for Oh My Pi but not loaded")
            }
        case .cannotTellSessionOnWindows(let program) where program == .pi || program == .omp:
            String(localized: "Add Heeler's extension below, then restart \(program.chatName).")
        case .cannotTellSessionOnWindows(let program):
            program.sessionEvidenceHelp
        case .cannotReadProcessesOnWindows:
            String(localized: "Heeler couldn't read this Agent's process. Run Herdr Core and SSH at the same elevation.")
        case .cannotTellSessionOnRex(let program, let extensionInPlace):
            switch (extensionInPlace, program == .omp) {
            case (false, false):
                String(localized: "Add Heeler's extension below, then restart \(program.chatName).")
            case (false, true):
                String(localized: "Add Heeler's extension below and restart Oh My Pi, or send a first message in the terminal.")
            case (true, false):
                String(
                    localized: "Restart \(program.chatName) with extensions enabled so it loads Heeler's extension.",
                    comment: "In Chat's place when Heeler's extension is installed but not loaded: program name")
            case (true, true):
                String(
                    localized: "Restart Oh My Pi with extensions enabled, or send a first message in the terminal.",
                    comment: "In Chat's place when Heeler's extension is installed for Oh My Pi but not loaded")
            }
        case .transcriptOff(let variable, let coreCarriesIt):
            variable.explanation(coreCarriesIt: coreCarriesIt)
        case .codexSharedDaemon:
            String(localized: "Codex runs on its shared background server here, where one terminal's conversation looks like another's. Exit Codex, run codex resume \(ChatLaunchNotice.unbrokenNoDaemon), and pick the conversation in Codex's list. \(ChatLaunchNotice.stopSharedServer)")
        case .codexReportedElsewhere:
            String(localized: "Herdr reported a Codex conversation that isn't open in this terminal, so Chat doesn't show it. A shared Codex server started in this terminal reports other terminals' conversations here.")
        }
    }

    package func launchNotice(_ notice: ChatLaunchNotice?) -> ChatLaunchNotice? {
        notice == .codexSharedServer && self == .noSession(.codex) ? notice : nil
    }

    package func title(launchNotice: ChatLaunchNotice?) -> String {
        switch self.launchNotice(launchNotice) {
        case .codexSharedServer?:
            String(localized: "Codex Started Without \(ChatLaunchNotice.unbrokenNoDaemon)")
        case nil: title
        }
    }

    package func systemImage(launchNotice: ChatLaunchNotice?) -> String {
        self.launchNotice(launchNotice) == nil ? systemImage : "exclamationmark.bubble"
    }

    package func explanation(launchNotice: ChatLaunchNotice?) -> String {
        switch self.launchNotice(launchNotice) {
        case .codexSharedServer?:
            let command = "codex \(ChatLaunchNotice.unbrokenNoDaemon) resume"
            return String(
                localized: "Exit Codex, then run \(command).",
                comment: "In Chat's place when Codex started without --no-daemon: the resume command")
        case nil: return explanation
        }
    }

    package func guideURL(
        launchNotice: ChatLaunchNotice?,
        localization: String = Bundle.main.preferredLocalizations.first ?? "en"
    ) -> URL? {
        if let notice = self.launchNotice(launchNotice) { return notice.guideURL(localization: localization) }
        switch self {
        case .codexSharedDaemon, .codexReportedElsewhere:
            return ChatTroubleshootingGuide.url(for: .codexSharedServer, localization: localization)
        case .cannotTellSession, .multipleSessions, .cannotTellSessionOnWindows, .cannotReadProcessesOnWindows,
            .extensionNotLoaded, .cannotTellSessionOnRex:
            return ChatTroubleshootingGuide.url(for: .cannotTellConversation, localization: localization)
        default:
            return nil
        }
    }

    private static let unbrokenNoExtensions = "\u{2011}\u{2011}no\u{2011}extensions"

    package func bannerText(showingSavedMessages: Bool) -> String {
        let saved = showingSavedMessages
        return switch self {
        case .amp(let problem): problem.explanation
        case .noSession, .droidSessionUnconfirmed:
            String(localized: "Waiting for the Agent to report its conversation.")
        case .noConversationYet(let program):
            saved
                ? String(
                    localized: "Waiting for \(program.chatName) to start the conversation. Showing saved messages.",
                    comment: "Chat's banner over messages saved earlier: the program's name")
                : String(
                    localized: "Waiting for \(program.chatName) to start the conversation.",
                    comment: "Chat's banner: the program's name")
        case .awaitingFirstMessage(let program):
            String(localized: "\(program.chatName) saves this conversation after its first reply.")
        case .unidentifiedSession, .unsupportedSession:
            saved
                ? String(localized: "Chat can't follow this conversation now. Showing saved messages.")
                : String(localized: "Chat can't follow this conversation now.")
        case .notFound:
            saved
                ? String(localized: "The transcript isn't on the Host any more. Showing saved messages.")
                : String(localized: "Heeler hasn't found this conversation's transcript yet.")
        case .mismatched:
            saved
                ? String(localized: "The transcript under this session's name holds another conversation. Showing saved messages.")
                : String(localized: "The transcript under this session's name holds another conversation.")
        case .compressed, .unsupportedFormat:
            saved
                ? String(localized: "Chat can't read this transcript now. Showing saved messages.")
                : String(localized: "Chat can't read this transcript now.")
        case .sessionStore(let program, _):
            saved
                ? String(localized: "Chat can't read this conversation from \(program.chatName)'s database now. Showing saved messages.")
                : String(localized: "Chat can't read this conversation from \(program.chatName)'s database now.")
        case .startScreen(let program):
            String(localized: "\(program.chatName) is on its home screen.")
        case .cannotTellSession, .multipleSessions, .cannotTellSessionOnWindows, .cannotReadProcessesOnWindows,
            .extensionNotLoaded, .cannotTellSessionOnRex:
            saved
                ? String(localized: "Chat can't tell which conversation this Agent is in now. Showing saved messages.")
                : String(localized: "Chat can't tell which conversation this Agent is in now.")
        case .transcriptOff:
            saved
                ? String(localized: "This Agent isn't saving a transcript. Showing saved messages.")
                : String(localized: "This Agent isn't saving a transcript.")
        case .codexSharedDaemon:
            saved
                ? String(localized: "Codex runs on its shared background server, so Chat can't tell this conversation. Showing saved messages.")
                : String(localized: "Codex runs on its shared background server, so Chat can't tell this conversation.")
        case .codexReportedElsewhere:
            String(localized: "Herdr reported another terminal's Codex conversation.")
        }
    }

    package var offersOpenCodePluginEdit: Bool {
        self == .cannotTellSession(.opencode)
    }

    package var offersHeelersExtension: Bool {
        switch self {
        case .cannotTellSessionOnWindows(let program): program.namesItsSessionThroughHeelersExtension
        case .cannotTellSessionOnRex(_, let extensionInPlace): !extensionInPlace
        default: false
        }
    }

    package var offersRetry: Bool {
        switch self {
        case .amp: true
        case .noSession(.agy), .noConversationYet:
            false
        case .noSession, .notFound, .mismatched, .startScreen, .cannotTellSession, .multipleSessions,
            .cannotTellSessionOnWindows, .cannotReadProcessesOnWindows, .extensionNotLoaded, .transcriptOff,
            .codexSharedDaemon, .codexReportedElsewhere, .cannotTellSessionOnRex, .droidSessionUnconfirmed:
            true
        case .sessionStore(_, let problem): problem.isRetryable
        default: false
        }
    }

    package var isAwaitingFirstMessage: Bool {
        switch self {
        case .awaitingFirstMessage, .noConversationYet, .noSession(.agy): true
        default: false
        }
    }

    package var isWaiting: Bool {
        switch self {
        case .noSession, .noConversationYet, .awaitingFirstMessage, .droidSessionUnconfirmed: true
        default: false
        }
    }

    package var showsOverTimeline: Bool {
        guard case .awaitingFirstMessage(let program) = self else { return true }
        return program.writesNewConversationWithFirstReply
    }
}

extension ChatTranscriptOffVariable {
    package func explanation(coreCarriesIt: Bool) -> String {
        let fix =
            coreCarriesIt
            ? String(localized: "The Herdr Core on this Host carries it too. See the notice in the Host's details for how to fix that.")
            : String(localized: "Start the Agent again without that variable to use Chat.")
        return switch self {
        case .childSession:
            String(localized: "This Claude Code was started with \(rawValue), so it has kept no session record and saves no transcript for Chat to read. \(fix)")
        case .skipPromptHistory:
            String(localized: "This Claude Code was started with \(rawValue), so it keeps no transcript for Chat to read. \(fix)")
        }
    }
}

extension ChatSessionStoreProblem {
    package var explanation: String {
        switch self {
        case .noStore(let path):
            String(localized: "Heeler couldn't find OpenCode's database at \(path). Chat reads OpenCode's default database.")
        case .sessionMissing(let otherStores) where otherStores.isEmpty:
            String(localized: "OpenCode's database has no conversation with this id. If this OpenCode uses another database, such as one set with OPENCODE_DB, Chat can't read it.")
        case .sessionMissing(let otherStores):
            String(localized: "OpenCode's default database has no conversation with this id. This Host also has \(otherStores.joined(separator: ", ")), which other OpenCode builds use; Chat reads only the default database.")
        case .noReader:
            String(localized: "Reading OpenCode's conversations needs sqlite3 or python3 on the Host. Install one, then tap Check Again.")
        case .readerTooOld(let version):
            String(localized: "The Host's SQLite \(version) can't read OpenCode's database: Chat needs SQLite 3.25 or newer with JSON support, through sqlite3 or Python 3.6 or newer.")
        case .storeClosed:
            String(localized: "OpenCode's database is closed, which usually means OpenCode isn't running. Chat shows saved messages and checks again.")
        case .olderOpenCode:
            String(localized: "This OpenCode keeps conversations in its 1.x format, which Chat can't list. Heeler's plugin tells Chat which one OpenCode shows.")
        case .unsupportedLayout(let detail):
            String(localized: "OpenCode's database has a layout Chat doesn't read (\(detail)). A newer OpenCode may have changed it.")
        case .subagentSession:
            String(localized: "Herdr reports a subagent's session, which Chat doesn't show. Open the main conversation in the terminal.")
        }
    }
}

package enum ChatAgentDeparture: Equatable, Sendable {
    case restarting
    case ended
    case leftCore(String)
    case shell

    package var title: String {
        switch self {
        case .restarting: String(localized: "Restarting…")
        case .ended, .leftCore: String(localized: "Agent Ended")
        case .shell: String(localized: "Agent Gone")
        }
    }

    package var systemImage: String {
        switch self {
        case .restarting: "arrow.clockwise"
        case .ended, .leftCore: "stop.circle"
        case .shell: "terminal"
        }
    }

    package var explanation: String {
        switch self {
        case .restarting:
            String(localized: "The program was lost. A new shell takes its place in a moment.")
        case .ended:
            String(localized: "Its program exited, so it will not come back.")
        case .leftCore(let message):
            message
        case .shell:
            String(localized: "A shell runs in its Terminal now. Chat comes back with the next Agent it can read there.")
        }
    }
}

package enum ChatSurfacePresentation: Equatable {
    case timeline
    case departed(ChatAgentDeparture)
    case locating
    case readFailed
    case readTimedOut
    case awaitingHost
    case empty
    case unavailable(ChatUnavailableReason)
    case disconnected

    package init(
        conversation: ChatConversationSnapshot?, hasPendingEchoes: Bool, isHostConnected: Bool,
        checkingLaunch: Bool = false, departure: ChatAgentDeparture? = nil
    ) {
        guard let conversation else {
            if let departure {
                self = .departed(departure)
            } else {
                self = isHostConnected ? .locating : .disconnected
            }
            return
        }
        if conversation.showsTimeline(hasPendingEchoes: hasPendingEchoes) {
            self = .timeline
            return
        }
        if let departure {
            self = .departed(departure)
            return
        }
        switch conversation.phase {
        case .locating:
            if !isHostConnected {
                self = .awaitingHost
            } else if conversation.readFailure == .hostFileTimedOut {
                self = .readTimedOut
            } else if conversation.readFailure != nil {
                self = .readFailed
            } else {
                self = .locating
            }
        case .following:
            switch conversation.readFailure {
            case .hostFileTimedOut? where isHostConnected: self = .readTimedOut
            case _? where isHostConnected: self = .readFailed
            default: self = .empty
            }
        case .unavailable(let reason):
            let mayBeNotice = reason.launchNotice(.codexSharedServer) != nil
            self =
                checkingLaunch && mayBeNotice && isHostConnected && conversation.readFailure == nil
                ? .locating : .unavailable(reason)
        }
    }
}

package enum ChatBannerLine: Equatable, Identifiable {
    case notConnected(showingSavedMessages: Bool)
    case readFailure(TransportError)
    case readTimedOut(showingSavedMessages: Bool)
    case unavailable(ChatUnavailableReason, showingSavedMessages: Bool)
    case launch(ChatLaunchNotice)
    case departure(ChatAgentDeparture)

    package var id: String {
        switch self {
        case .departure: "departure"
        case .notConnected: "host"
        case .readFailure, .readTimedOut: "read"
        case .unavailable: "unavailable"
        case .launch: "launch"
        }
    }

    package static func lines(
        hostStatus: EventsSessionStatus?, conversation: ChatConversationSnapshot?, hasPendingEchoes: Bool,
        launchNotice: ChatLaunchNotice? = nil, departure: ChatAgentDeparture? = nil
    ) -> [ChatBannerLine] {
        let showingSaved = conversation?.transcript.entries.isEmpty == false
        switch hostStatus {
        case .connected?: break
        case .connecting?, .reconnecting?: return []
        default: return [.notConnected(showingSavedMessages: showingSaved)]
        }
        guard let conversation else { return [] }
        var lines: [ChatBannerLine] = []
        if conversation.readFailure == .hostFileTimedOut {
            let placeholder = ChatSurfacePresentation(
                conversation: conversation, hasPendingEchoes: hasPendingEchoes, isHostConnected: true,
                departure: departure)
            if placeholder != .readTimedOut { lines.append(.readTimedOut(showingSavedMessages: showingSaved)) }
        } else if let failure = conversation.readFailure {
            lines.append(.readFailure(failure))
        }
        if let departure {
            if conversation.showsTimeline(hasPendingEchoes: hasPendingEchoes) { lines.append(.departure(departure)) }
            return lines
        }
        if case .unavailable(let reason) = conversation.phase, reason.showsOverTimeline,
            conversation.showsTimeline(hasPendingEchoes: hasPendingEchoes)
        {
            lines.append(
                .unavailable(reason, showingSavedMessages: !conversation.transcript.entries.isEmpty))
        }
        if let launchNotice {
            switch conversation.phase {
            case .following, .locating: lines.append(.launch(launchNotice))
            case .unavailable:
                if conversation.showsTimeline(hasPendingEchoes: hasPendingEchoes) {
                    lines.append(.launch(launchNotice))
                }
            }
        }
        return lines
    }

    package var text: String {
        switch self {
        case .notConnected(let showingSavedMessages):
            showingSavedMessages
                ? String(localized: "Not connected. Showing saved messages.")
                : String(localized: "Not connected.")
        case .readFailure(let failure):
            String(localized: "Couldn't read the conversation. \(failure.presentation.explanation)")
        case .readTimedOut(let showingSavedMessages):
            showingSavedMessages
                ? String(localized: "The Host is slow to answer. Showing saved messages.")
                : String(localized: "The Host is slow to answer.")
        case .unavailable(let reason, let showingSavedMessages):
            reason.bannerText(showingSavedMessages: showingSavedMessages)
        case .launch(.codexSharedServer):
            String(localized: "This may be another terminal's conversation.")
        case .departure(.restarting):
            String(localized: "Restarting… \(ChatAgentDeparture.restarting.explanation)")
        case .departure(.ended):
            String(localized: "The Agent ended. \(ChatAgentDeparture.ended.explanation)")
        case .departure(.leftCore(let message)):
            String(localized: "The Agent ended. \(message)")
        case .departure(.shell):
            String(localized: "The Agent is gone. \(ChatAgentDeparture.shell.explanation)")
        }
    }

    package var systemImage: String {
        switch self {
        case .notConnected: "wifi.slash"
        case .readFailure: "exclamationmark.triangle"
        case .readTimedOut: "clock.arrow.circlepath"
        case .unavailable(let reason, _): reason.systemImage
        case .launch: "exclamationmark.bubble"
        case .departure(let departure): departure.systemImage
        }
    }

    package var showsProgress: Bool {
        switch self {
        case .unavailable(let reason, _): reason.isWaiting
        case .departure(let departure): departure == .restarting
        case .notConnected, .readFailure, .readTimedOut, .launch: false
        }
    }

    package var titleStatus: ChatTitleStatus? {
        switch self {
        case .notConnected(let showingSavedMessages):
            ChatTitleStatus(
                title: String(localized: "Not Connected"), systemImage: systemImage,
                detail: showingSavedMessages ? String(localized: "Showing saved messages") : nil)
        case .readFailure(let failure) where failure.isLinkFailure:
            ChatTitleStatus(title: String(localized: "Updating session…"))
        case .readFailure(let failure):
            ChatTitleStatus(
                title: String(localized: "Read Failed"), systemImage: systemImage,
                detail: failure.presentation.summary)
        case .readTimedOut:
            ChatTitleStatus(title: String(localized: "Host is slow…"))
        case .unavailable, .launch, .departure:
            nil
        }
    }
}

package struct ChatTitleStatus: Equatable, Sendable {
    package var title: String
    package var systemImage: String?
    package var detail: String?

    package init(title: String, systemImage: String? = nil, detail: String? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.detail = detail
    }
}

extension TransportError {
    package var isLinkFailure: Bool {
        switch self {
        case .sshUnreachable, .timedOut, .channelFailed, .noRouteReached, .jumpHostFailed, .overlayFailed:
            true
        default:
            false
        }
    }
}

extension ChatConversationSnapshot {
    package func showsTimeline(hasPendingEchoes: Bool) -> Bool {
        if case .unavailable(let reason) = phase, reason.hidesConversation { return false }
        return !transcript.entries.isEmpty || hasPendingEchoes
    }
}

extension ChatProgram {
    fileprivate var sessionEvidenceHelp: String {
        switch self {
        case .devin: return String(localized: "Open the local Devin session in this terminal. If it uses a shared daemon, resume it with devin --process-model=in-process --resume SESSION.")
        case .amp: return AmpChatProblem.unidentified.explanation
        case .codex, .grok:
            return String(localized: "Send a first message in the terminal.")
        case .opencode:
            return String(localized: "Start OpenCode 2.1 or later from New Agent, or add Heeler's plugin.")
        case .claude, .pi, .omp, .droid:
            return String(localized: "Finish signing in or answer any prompt in the terminal.")
        case .agy:
            return String(localized: "Send a first message in the terminal, or close the other terminal holding this conversation.")
        }
    }
}

package enum ChatTroubleshootingGuide {
    package enum Section: Equatable, Sendable {
        case codexSharedServer
        case cannotTellConversation
    }

    package static func url(
        for section: Section,
        localization: String = Bundle.main.preferredLocalizations.first ?? "en"
    ) -> URL? {
        let isChinese = localization == "zh-Hans"
        var url = URLComponents()
        url.scheme = "https"
        url.host = "docs.heelerapp.com"
        url.path = isChinese ? "/zh/chat-troubleshooting" : "/chat-troubleshooting"
        url.fragment =
            switch section {
            case .codexSharedServer: "codex-started-without---no-daemon"
            case .cannotTellConversation: "cant-tell-the-conversation"
            }
        return url.url
    }
}

