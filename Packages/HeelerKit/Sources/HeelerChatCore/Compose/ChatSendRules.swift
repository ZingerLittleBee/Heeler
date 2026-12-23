import Foundation
import HeelerCore

/// One entry of Chat's `/` menu: a skill the Host offers, or the program's
/// `/compact`.
package struct ChatCommand: Identifiable, Equatable, Sendable {
    package enum Kind: Equatable, Sendable {
        case compact
        /// A skill, invoked with `prefix`: `/` for Claude Code, `$` for
        /// Codex, whose prompts take skills as `$name`.
        case skill(prefix: String)
        case conversationSwitch
    }

    package let name: String
    package let summary: String?
    package let kind: Kind
    /// False when the command needs another state: `/resume` while the
    /// Agent works.
    package var isEnabled: Bool

    package var id: String { name }

    package init(
        name: String,
        summary: String?,
        kind: Kind,
        isEnabled: Bool
    ) {
        self.name = name
        self.summary = summary
        self.kind = kind
        self.isEnabled = isEnabled
    }
}

/// Chat's `/` menu for every program (ADR 0024): the Host's skills plus
/// `/compact`. Commands that open pickers or end sessions are left out;
/// the terminal still runs them.
package enum ChatCommandMenu {
    /// The prefix Pi and Oh My Pi invoke a skill with.
    package static let skillCommandPrefix = "/skill:"

    /// Whether Chat offers a skill to a program. Pi and Oh My Pi get only
    /// their `/skill:` skills: a prompt template is a plain `/name`, which
    /// runs the built-in command instead when one shares its name. Claude
    /// Code answers "Unknown command" for a skill marked
    /// `user-invocable: false`, and Grok Build doesn't offer one as a
    /// command; Codex and Pi have no such key (their
    /// `allow_implicit_invocation` and `disable-model-invocation` limit only
    /// the model). Grok Build also keeps its built-in commands' names, in
    /// any case, and offers a skill named like one only under a qualified
    /// name; Antigravity CLI's skills are kept clear of its built-ins the
    /// same way, and it hides a skill marked `disable-slash-command: true`.
    /// OpenCode gets none, so its menu holds only `/compact`: its
    /// skills have no form a message can invoke, and its server commands
    /// are not offered.
    package static func offers(_ skill: AgentSkill, for program: ChatProgram) -> Bool {
        switch program {
        case .pi, .omp: skill.commandPrefix == skillCommandPrefix
        case .claude: skill.isUserInvocable
        case .codex: true
        case .grok: skill.isUserInvocable && !GrokSlashCommands.builtIns.contains(skill.name.lowercased())
        // Antigravity CLI runs a skill as `/name`, like its `/` popup lists
        // it, and hides one marked `disable-slash-command: true` from both
        // (its changelog, 1.1.12), so Chat leaves that one out too.
        case .agy:
            !skill.isSlashCommandDisabled && !AgySlashCommands.builtIns.contains(skill.name.lowercased())
        case .opencode, .droid, .devin, .amp: false
        }
    }

    package static let conversationSwitchName = "resume"

    package static func conversationSwitch(agentIsIdle: Bool, program: ChatProgram) -> ChatCommand {
        ChatCommand(
            name: conversationSwitchName,
            summary: program == .agy
                ? String(localized: "Switch to another recent conversation")
                : String(localized: "Switch to another conversation in this directory"),
            kind: .conversationSwitch, isEnabled: agentIsIdle)
    }

    package static func commands(
        skills: [AgentSkill], agentIsIdle: Bool, program: ChatProgram, switchesConversations: Bool = false
    ) -> [ChatCommand] {
        if program == .amp { return [] }
        if program.pinsComposerToSession {
            return switchesConversations ? [conversationSwitch(agentIsIdle: agentIsIdle, program: program)] : []
        }
        var commands = [
            ChatCommand(
                name: "compact", summary: String(localized: "Summarize the conversation to free up context"),
                kind: .compact, isEnabled: true)
        ]
        var names: Set<String> = ["compact"]
        if switchesConversations {
            commands.append(conversationSwitch(agentIsIdle: agentIsIdle, program: program))
            names.insert(conversationSwitchName)
        }
        // Filtered before the dedupe, so a template listed first cannot
        // hide the skill of the same name.
        for skill in skills where offers(skill, for: program) && names.insert(skill.name).inserted {
            commands.append(
                ChatCommand(
                    name: skill.name, summary: skill.description,
                    kind: .skill(prefix: skill.commandPrefix), isEnabled: true))
        }
        return commands
    }

    /// The entries to suggest for a draft, or nil when the menu stays
    /// closed: it opens only while a leading `/` is followed by a partial
    /// name, before any space. A `/skill:` skill also matches when typed in
    /// that form.
    package static func suggestions(for draft: String, in commands: [ChatCommand]) -> [ChatCommand]? {
        guard draft.hasPrefix("/") else { return nil }
        let query = draft.dropFirst()
        guard !query.contains(where: \.isWhitespace), !query.contains("/") else { return nil }
        let needle = query.lowercased()
        return commands.filter { command in
            let typed = skillFormName(needle, of: command) ?? needle
            return typed.isEmpty || command.name.lowercased().hasPrefix(typed)
        }
    }

    /// The command `name` names: its own entry, or a `/skill:` skill typed
    /// with the prefix.
    package static func command(named name: String, in commands: [ChatCommand]) -> ChatCommand? {
        commands.first { $0.name == name }
            ?? commands.first { skillFormName(name, of: $0) == $0.name }
    }

    /// `name` without the `skill:` it was typed with, when `command` is a
    /// skill invoked that way.
    private static func skillFormName(_ name: String, of command: ChatCommand) -> String? {
        let typedPrefix = skillCommandPrefix.dropFirst()
        guard command.kind == .skill(prefix: skillCommandPrefix), name.hasPrefix(typedPrefix) else {
            return nil
        }
        return String(name.dropFirst(typedPrefix.count))
    }
}

package extension AgentSkill {
    /// A skill as Chat's Composer takes it: `/name` for both programs,
    /// which the send turns into the program's own form when it leads the
    /// message.
    var chatInsertionText: String { "/\(name) " }
}

/// How Chat sends one menu command to a program's input box.
package enum ChatCommandSubmission: Equatable, Sendable {
    /// `/name arguments ` with one trailing space, like any message.
    case trailingSpace
    /// `/name` alone; a draft with arguments is refused with the reason.
    case bare(argumentsRefusal: String)
}

/// What one program's input box reads as more than a message, beyond the
/// shared rules (control bytes, a leading `!`, `/` commands outside the
/// menu), and how it takes each menu command.
package struct ChatSendProfile: Sendable {
    /// Whole inputs that exit the program, compared trimmed and lowercased.
    package var exitWords: Set<String>
    /// The program's own refusal of the draft without its invisible
    /// characters (`clean`) and of that text trimmed, checked after the
    /// shared rules and the exit words.
    package var refusal: @Sendable (_ clean: String, _ trimmed: String) -> ComposerRefusal?
    /// How the input box takes each menu command.
    package var submission: @Sendable (ChatCommand) -> ChatCommandSubmission

    package init(
        exitWords: Set<String>,
        refusal: @escaping @Sendable (_ clean: String, _ trimmed: String) -> ComposerRefusal? = { _, _ in nil },
        submission: @escaping @Sendable (ChatCommand) -> ChatCommandSubmission = { _ in .trailingSpace }
    ) {
        self.exitWords = exitWords
        self.refusal = refusal
        self.submission = submission
    }

    package static func standard(for program: ChatProgram) -> ChatSendProfile {
        switch program {
        case .amp:
            ChatSendProfile(exitWords: [])
        case .claude:
            // Claude Code runs `/exit` for these whole inputs.
            ChatSendProfile(exitWords: ["exit", "quit", ":q", ":q!", ":wq", ":wq!"])
        case .agy:
            // Antigravity CLI sends `exit`, `quit` and `:q` to the model as
            // messages, and a pasted message that starts with `?` or `:`, or
            // holds `/btw` after its start, as typed; its help and code
            // search modes open only for a key on an empty box (1.5.3, live
            // through herdr 0.9.5's `agent prompt`). It trims the trailing
            // space before it reads `/compact`. `/swarm board` opens an
            // interactive TUI panel instead of sending a prompt (1.5.9).
            ChatSendProfile(
                exitWords: [],
                refusal: { _, trimmed in
                    let lower = trimmed.lowercased()
                    if lower == "/swarm" {
                        return .commandUnavailable(
                            String(localized: "Describe what the swarm should work on after /swarm."))
                    }
                    if ChatSendRules.opensSwarmBoard(trimmed) {
                        return .commandUnavailable(
                            String(localized: "This conversation has no swarm yet. Describe a task after /swarm to start one."))
                    }
                    return nil
                })
        case .grok:
            // Grok Build quits at once for these whole inputs, and reads
            // `/btw` and `/goal` anywhere in a message. It trims the
            // trailing space before it parses a command.
            ChatSendProfile(
                exitWords: ["exit", "quit", ":q", ":q!", ":wq", ":wq!"],
                refusal: { GrokSlashCommands.refusal($0, $1) })
        case .codex, .pi, .droid, .devin:
            ChatSendProfile(exitWords: [])
        case .omp:
            // Oh My Pi quits for these whole inputs, in any case, before the
            // conversation's first message; Chat cannot tell whether it has one.
            ChatSendProfile(
                exitWords: ["exit", "quit", "q"],
                refusal: { ChatSendRules.ompRefusal($0, trimmed: $1) },
                submission: { $0.kind == .compact ? ompCompactSubmission : .trailingSpace })
        case .opencode:
            // OpenCode exits for `exit`, `quit` and `:q` as typed; Claude
            // Code's words, compared in any case, cover them.
            ChatSendProfile(
                exitWords: ["exit", "quit", ":q", ":q!", ":wq", ":wq!"],
                refusal: { OpenCodeSendRules.refusal($0, $1) },
                submission: { $0.kind == .compact ? openCodeCompactSubmission : .trailingSpace })
        }
    }

    /// Oh My Pi completes `/compact ` to `/compact soft ` rather than running
    /// it; without the space, Enter runs it at once. Its modes come up as
    /// completions once a space follows, so a focus would not reach it as
    /// typed.
    private static let ompCompactSubmission = ChatCommandSubmission.bare(
        argumentsRefusal: String(localized: "Add compaction focus in the Agent terminal."))

    /// OpenCode runs a bare `/compact` from its popup. With a space after
    /// it, the popup closes and the text goes to the model as a message.
    private static let openCodeCompactSubmission = ChatCommandSubmission.bare(
        argumentsRefusal: String(localized: "OpenCode's /compact takes no instructions. Send /compact alone."))
}

/// What a Chat draft sends to the Agent's input box (ADR 0024).
///
/// The text arrives as one bracketed paste and Enter, exactly as if typed,
/// so anything the program's input box would treat as more than a message
/// is refused rather than sent: a `!` shell escape, control bytes, `/`
/// commands the menu does not offer, and what the program's
/// `ChatSendProfile` adds, such as Claude Code's, Oh My Pi's and OpenCode's
/// bare exit words, Oh My Pi's other input shorthands and OpenCode's drafts
/// of paths alone. Send Anyway sends what these refuse as typed, except
/// control bytes.
package struct ChatSendRules: Sendable {
    package let program: ChatProgram
    package let commands: [ChatCommand]
    package let profile: ChatSendProfile
    package let sideChatAvailability: ChatSideQuestionRules.Availability

    /// Oh My Pi offers a paste of this many lines as an attachment menu,
    /// whose Enter picks an entry instead of submitting.
    fileprivate static let ompLargePasteLines = 100

    package init(
        program: ChatProgram,
        commands: [ChatCommand],
        sideChatAvailability: ChatSideQuestionRules.Availability = .available
    ) {
        self.init(
            program: program,
            commands: commands,
            profile: .standard(for: program),
            sideChatAvailability: sideChatAvailability)
    }

    package init(
        program: ChatProgram,
        commands: [ChatCommand],
        profile: ChatSendProfile,
        sideChatAvailability: ChatSideQuestionRules.Availability = .available
    ) {
        self.program = program
        self.commands = commands
        self.profile = profile
        self.sideChatAvailability = sideChatAvailability
    }

    package static func opensSwarmBoard(_ draft: String) -> Bool {
        let words = removingInvisibles(draft).lowercased().split(whereSeparator: \.isWhitespace)
        return words.count >= 2 && words[0] == "/swarm" && words[1] == "board"
    }

    package enum Reading: Equatable {
        case text
        case command(ChatCommand, arguments: String)
        case refused(ComposerRefusal)
    }

    package func validate(_ draft: String) -> ComposerRefusal? {
        if case .refused(let refusal) = read(draft) { return refusal }
        return nil
    }

    /// The text to send for a draft `validate` accepted: invisible
    /// characters removed, a menu command in the program's own form, and
    /// exactly one trailing space, which keeps a final `/name` or `@path`
    /// from leaving a completion popup open when Enter arrives. A command
    /// the profile submits bare goes alone, without the space.
    package func outgoingText(_ draft: String) -> String {
        // Amp receives message text directly through its plugin, without a terminal paste.
        if program == .amp { return TerminalTextSafety.normalizingNewlines(draft) }
        let clean = TerminalTextSafety.normalizingNewlines(Self.removingInvisibles(draft))
        let body: String
        switch read(draft) {
        case .command(let command, let arguments):
            let prefix =
                switch command.kind {
                case .compact, .conversationSwitch: "/"
                case .skill(let prefix): prefix
                }
            // `read` refuses a bare command with arguments.
            if case .bare = profile.submission(command) { return prefix + command.name }
            body = arguments.isEmpty ? prefix + command.name : "\(prefix)\(command.name) \(arguments)"
        case .text, .refused:
            body = clean
        }
        return Self.trimmingTrailingWhitespace(body) + " "
    }

    package func read(_ draft: String) -> Reading {
        let clean = Self.removingInvisibles(draft)
        let trimmed = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TerminalTextSafety.containsOnlySafeScalars(clean) else {
            return .refused(.invalidText(String(localized: "The message contains terminal control characters.")))
        }
        if trimmed.hasPrefix("!") {
            return .refused(
                .unsafeText(String(localized: "A message starting with ! runs a shell command. Open the terminal to run one.")))
        }
        if profile.exitWords.contains(trimmed.lowercased()) {
            return .refused(
                .unsafeText(String(localized: "Sending this would exit \(program.chatName). Open the terminal to exit.")))
        }
        if let refusal = ChatSideQuestionRules.typedRefusal(
            trimmed, program: program, availability: sideChatAvailability
        ) {
            return .refused(refusal)
        }
        if let refusal = profile.refusal(clean, trimmed) { return .refused(refusal) }
        guard trimmed.hasPrefix("/") else { return .text }
        let afterSlash = trimmed.dropFirst()
        let name = String(afterSlash.prefix { !$0.isWhitespace })
        // `/usr/bin/env` is a path in prose, not a command.
        if name.contains("/") { return .text }
        if program == .amp { return .refused(.invalidText(String(localized: "Run Amp commands in the terminal."))) }
        guard let command = ChatCommandMenu.command(named: name, in: commands) else {
            return .text
        }
        guard command.isEnabled else {
            return .refused(.commandAwaitsIdle(name))
        }
        let arguments = afterSlash.dropFirst(name.count).trimmingCharacters(in: .whitespacesAndNewlines)
        if case .bare(let argumentsRefusal) = profile.submission(command), !arguments.isEmpty {
            return .refused(.commandUnavailable(argumentsRefusal))
        }
        return .command(command, arguments: arguments)
    }

    /// What Oh My Pi's input box reads as more than a message, besides its
    /// exit words.
    fileprivate static func ompRefusal(_ clean: String, trimmed: String) -> ComposerRefusal? {
        let lowered = trimmed.lowercased()
        if runsPython(trimmed) {
            return .unsafeText(String(localized: "A message starting with $ runs Python in Oh My Pi. Open the terminal to run it."))
        }
        if trimmed == "." || lowered == "c" {
            return .unsafeText(String(localized: "Oh My Pi reads this as Continue. Open the terminal to continue."))
        }
        if trimmed.hasPrefix("->") || trimmed.hasPrefix("=>") {
            return .unsafeText(
                String(localized: "Oh My Pi queues a message starting with -> or => for later. Open the terminal to queue one."))
        }
        let lines = trimmingTrailingWhitespace(TerminalTextSafety.normalizingNewlines(clean))
            .split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count >= ompLargePasteLines {
            return .unsafeText(
                String(localized: "Oh My Pi opens a menu for pastes of 100 lines or more. Shorten the message or paste it in the terminal."))
        }
        return nil
    }

    /// Oh My Pi runs `$ code` and `$$ code` as Python, without asking;
    /// `$HOME` and `$5` stay text.
    fileprivate static func runsPython(_ trimmed: String) -> Bool {
        guard trimmed.first == "$" else { return false }
        var rest = trimmed.dropFirst()
        if rest.first == "$" { rest = rest.dropFirst() }
        return rest.first?.isWhitespace == true
    }

    /// Removes the characters Claude Code strips before it submits, where
    /// any removal cancels the submit: tag characters, bidirectional
    /// controls, zero-width characters and variation selectors.
    package static func removingInvisibles(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.unicodeScalars.filter { !isInvisible($0) })
        return String(scalars)
    }

    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0xE0000...0xE007F,  // tags
            0x202A...0x202E, 0x2066...0x2069, 0x200E, 0x200F, 0x061C,  // bidi controls
            0x200B...0x200D, 0x2060, 0xFEFF,  // zero width
            0xFE00...0xFE0F, 0xE0100...0xE01EF:  // variation selectors
            true
        default:
            false
        }
    }

    fileprivate static func trimmingTrailingWhitespace(_ text: String) -> String {
        var text = text
        while let last = text.last, last.isWhitespace { text.removeLast() }
        return text
    }
}
