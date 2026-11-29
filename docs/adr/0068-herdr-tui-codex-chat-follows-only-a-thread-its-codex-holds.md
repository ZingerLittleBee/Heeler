---
status: accepted
---

# Herdr TUI Codex Chat follows only a thread its Codex holds

On Herdr TUI, Chat follows the conversation herdr reports for the Agent
([ADR 0024](0024-native-chat-from-agent-transcripts.md)). herdr's Codex
integration reports it from Codex's `SessionStart` hook, addressed to the pane
in `HERDR_PANE_ID` of the process that runs the hook. Codex's shared
background server runs every default-mode thread's hooks with the environment
of the terminal that started the server. So every such thread's first turn
reports to that one pane, and the last report wins
([herdr compatibility](../agents/herdr-compatibility.md), Codex's shared
server on Herdr TUI, codex-cli 0.172.0 and herdr 0.9.5). Chat showed that pane
another terminal's conversation under a banner saying it may be another
terminal's, while the other panes waited. The server outlives the Codex that
started it, so a `codex --no-daemon` started later in that pane, as the
banner advises, kept receiving other panes' reports, and Chat showed them
with no banner. On herdr-core, tmux and Rex, ADR 0034 binds nothing to a Codex
on the shared server. The maintainer asked on 2026-11-30 for one rule on
Herdr TUI.

## Decision

- **Held, then shown.** Chat follows a Codex conversation herdr reports only
  after a read shows that a Codex process in the pane's foreground job holds
  that thread: its rollout or its `thread-writer-locks/<id>.lock`. The read is
  `pane.process_info` for the foreground group, then one `readProcesses` exec
  over the group leader and its descendants, reading the open files of each
  one named `codex`. It skips the server's own processes, as ADR 0034 does.
- **Nothing before the answer.** Until the read answers, Chat shows no
  conversation, saved messages included, and reads nothing for it from the
  Host.
- **Two placeholders.** A Codex that holds no thread and was launched on the
  shared server shows **Codex Started Without --no-daemon**, the herdr-core
  page. A Codex that holds other threads shows **Another Terminal's
  Conversation**. Neither shows the reported conversation.
- **When it checks.** On each new report, each status change, a changed
  Agent, and **Check Again**. A read lost to the link is tried again after
  the session recheck interval. While a timed-out conversation read waits for
  its next try ([ADR 0024](0024-native-chat-from-agent-transcripts.md)), the
  check waits too.
- **Where it can't tell, as before.** If no Codex process or foreground group
  is found, the walk or an open-file read doesn't answer, the read fails for
  any reason but the link, or a Codex holds nothing without being on the
  shared server, Chat follows the report, under the launch banner where it
  applies, and checks again at the next of the moments above. A Saved Chat,
  whose Agent is not listed, is not checked until the Agent is listed again.

## Considered options

- Keep the banner over the reported conversation. It still shows another
  terminal's conversation as this Agent's, and the `--no-daemon` case showed
  it with no banner.
- Bind Herdr TUI Codex through ADR 0034's process evidence
  (`sessionEvidence`). It would also find a thread herdr never reported, but
  brings herdr-core's rules with it: no timed rechecks, a check exec before
  every Send, and a refused first message. herdr's report makes those
  unnecessary here.
- When the report is foreign, follow the thread this Codex holds. Telling its
  root thread from subagents means reading rollout heads as ADR 0034 does, for
  a rare case.
- Wait for Codex ([openai/codex#48500](https://github.com/openai/codex/issues/48500))
  and herdr ([herdrdev/herdr#4649](https://github.com/herdrdev/herdr/issues/4649)).

## Consequences

- A default-mode Codex on Herdr TUI shows no conversation, even one that was
  its own, as in the terminal that started the server. `--no-daemon` remains
  the way to Chat.
- Opening Chat for a Herdr TUI Codex costs one `pane.process_info` and one
  exec before the first read, and again after each status change until a
  read shows the thread held. While a listed Agent's first check waits on the
  link, Chat shows none of its saved messages.
- The launch banner now shows only where the read can't tell.
- If Codex or herdr fixes the report, a default-mode Codex still holds
  nothing, so this rule would need revisiting to show it.
