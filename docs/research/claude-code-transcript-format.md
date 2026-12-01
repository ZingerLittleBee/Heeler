# Claude Code transcript format

Observed on 2026-10-06. Claude Code 2.1.291 wrote the probe transcripts, and
its CLI bundle and the matching Agent SDK are the cited sources. The spill
directory for long tool output was also seen with the installed 2.1.292 CLI.
herdr was 0.9.3 (protocol 22).

This note records the on-disk transcript format that native Chat reads: which
records exist, which of them form the conversation as it now stands, and what
a reader can rely on while the CLI is still writing.

## Evidence and provenance

Citations such as `probe2-transcript.jsonl:5` name a file in
`Tests/HeelerTests/ChatFixtures/claude/` and a 1-based line; a following `:86`
is another line of the same file. Screen citations such as
`screens/claude/claude-21-c6-after.ansi` are relative to
`Tests/HeelerTests/ChatFixtures/`. The probes ran against an isolated herdr
backend. Scrubbing kept every byte offset and line number (see the fixtures
README), but the probe tooling re-serialized each line, so the fixtures are
not byte-identical to the compact JSON Claude Code writes.

| Source | Version | Cited as |
| --- | --- | --- |
| Probe transcript | Claude Code 2.1.291, 166 lines | `probe2-transcript.jsonl` |
| Probe subagent | Claude Code 2.1.291, 19 lines | `probe2-subagent.jsonl` and `probe2-subagent.meta.json` |
| Probe screens | herdr 0.9.3 visible-screen reads | `screens/claude/<name>.ansi` |
| CLI | Claude Code 2.1.291 native build | a module of its embedded bundle and a minified identifier in it, for example `chunk-v1gtm86q.js` `uh` |
| Agent SDK | `@anthropic-ai/claude-agent-sdk` 0.3.291 (`claudeCodeVersion` 2.1.291) | a minified identifier in `sdk.mjs`, for example SDK `Eu`, or `sdk-tools.d.ts:<line>` |
| Python SDK | `claude-agent-sdk-python` at `1cc862c4`, which bundles CLI 2.1.291 | `src/claude_agent_sdk/_internal/sessions.py:<line>` |
| CLI, Background Work | Claude Code 2.1.292 native build | `2.1.292` and a minified identifier, for example 2.1.292 `TE`; module boundaries in this build were not resolved, so these citations name no module |
| Local session | Claude Code 2.1.291, one development session, 2026-10-07 | shapes only, never content or counts |
| herdr | v0.9.3 (`7b116c05`) | herdr `src/<path>:<line>` |
| Local scan | transcripts on one development machine, 2026-10-06 | aggregate counts only |
| New sessions | Claude Code 2.1.312 on one development machine, 2026-10-29: a herdr-launched session in a fresh worktree, observed through its first prompt, and pty-driven sessions with no prompt sent ([herdr compatibility](../agents/herdr-compatibility.md)) | 2.1.312 |

Minified identifiers mean something only within that build, and one name can
occur in several modules, so CLI citations give the module. CLI line numbers
are omitted because they depend on how the bundle is formatted.

Statements without a label were checked against a fixture line or the cited
source. **Not verified** marks statements reasoned from source or
documentation but not observed; [Not verified](#not-verified) collects them.

## Record types

Each line is one JSON object with a `type`. Chain records carry `uuid` and
`parentUuid`: `user`, `assistant`, `system`, `attachment` and `progress` (SDK
`Lve`). Every other type is a metadata line without a `uuid`.
`probe2-transcript.jsonl` holds 119 chain records and 47 metadata lines.

| Envelope field | Meaning |
| --- | --- |
| `uuid`, `parentUuid` | The tree edge. `parentUuid` is null at the root (`probe2-transcript.jsonl:5`) and on `compact_boundary`. |
| `logicalParentUuid` | Only on `compact_boundary`: the last message before the compaction (CLI `chunk-v1gtm86q.js`). In 2.1.291 transcripts it names the preserved run's tail instead, a record written after the boundary whose parents lead back to it. From 2.1.296 it can name a record the file never holds: 29 of 233 boundaries in a local scan of 400 transcripts on 2026-11-01, most of them 2.1.312. |
| `isSidechain` | True on every record of a subagent file (`probe2-subagent.jsonl`). Sidechain records never join the main conversation. |
| `isMeta` | Model-only input, such as skill bodies, caveats and reminders. |
| `sessionId` | The file's session id. In a subagent file it is the parent session's id (`probe2-subagent.jsonl:1`). A `session_id` field, where present, differs from it in 9,834 user records of the local scan and is not an identity. |
| `agentId`, `teamName` | Subagent and team records. |
| `timestamp` | Display only, never an order key. |
| `promptId` | Shared by the user records of one prompt's turn, tool results included. A subagent's root record carries the `promptId` of the turn that started it. |

### User records

- **Prompt.** String content, or `text` and `image` blocks with
  `imagePasteIds`. Also `promptSource` (`typed`, `system`), `origin.kind`
  (`human`, `task-notification`), `turnOrigin`, `turnPosition` and
  `permissionMode` (`probe2-transcript.jsonl:5`).
- **Tool result.** Content
  `[{type: "tool_result", tool_use_id, content, is_error?}]`, where `content`
  is a string or a list of `text`, `image` and `tool_reference` blocks. A
  `text` block after the result holds the note typed with an approval
  (`probe2-transcript.jsonl:40`, `:86`). Top-level fields: `toolUseResult`
  (the tool's JSON, or a string for errors), `sourceToolAssistantUUID`,
  `toolDenialKind` (`user-rejected`, `permission-rule`, `automode-blocked`,
  `automode-unavailable`), `userFeedback` and `toolDenialUnanswered`.
  `is_error` may be absent (`probe2-transcript.jsonl:48`, `:60`).
- **Interrupt marker.** The text `[Request interrupted by user]` or
  `[Request interrupted by user for tool use]`
  (`probe2-transcript.jsonl:109`), with optional `interruptedMessageId` (an
  assistant `message.id`) and `interruptedByShutdown`.
- **Compaction summary.** `isCompactSummary` and `isVisibleInTranscriptOnly`,
  with string content: a fixed preamble, then `Summary:` and numbered
  sections of Markdown lists (2.1.302, live 2026-10-18).
- **Tagged text.** See [Special flows](#special-flows).

### Assistant records

Each record holds one content block (`probe2-transcript.jsonl:25`) in
`message{id, model, content: [block], stop_reason, usage}`, with `requestId`,
`apiBlockIndex`, `thinkingDurationMs` (647 at `:106`) and `attribution*`
fields.

- Blocks: `text`; `thinking{thinking, signature}`, whose text is often empty;
  `redacted_thinking`; `tool_use{id, name, input, caller}`;
  `fallback{from.model, to.model}`. Unknown block types should be skipped.
- Error rows carry `isApiErrorMessage`, `model: "<synthetic>"`, `error`
  (`rate_limit`, `server_error`, `authentication_failed`) and
  `apiErrorStatus`.
- Partial rows carry `isAbortedMidStream` or `truncatedAfterOutput`.

### System records

| Subtype | Fields and notes |
| --- | --- |
| `turn_duration` | `durationMs`, `messageCount`, `pendingBackgroundAgentCount?`. It sits on the chain: the next prompt's parent is the `turn_duration` record (`probe2-transcript.jsonl:37` is a child of `:35`). |
| `compact_boundary` | `compactMetadata{trigger, preTokens, preservedSegment{headUuid, anchorUuid, tailUuid}, preservedMessages{anchorUuid, uuids}}` |
| `local_command` | `content`, `level` (CLI `chunk-v1gtm86q.js` `uh`) |
| `away_summary` | `content` |
| `model_refusal_fallback` | `retractedMessageUuids` |
| `informational` | `content`, `level`, optional `highlight`. 2.1.333 writes them through one factory (`isMeta: false`); a plugin's `ui.log` text arrives as `<plugin>: <text>` at `level: "notice"`, and Claude Code's own idle compaction note follows its compaction records at `notice`. The terminal draws `notice` dim and `warning` gold, its first line as the row and the rest under it, and hides `info` outside its verbose view. On 2.1.301 (live 2026-10-17) a `/command` the running CLI doesn't know, such as a skill added after it started, records only an `informational` `Unknown command: /name` (`warning`) and, as its child, `Args from unknown skill: <args>` |
| `scheduled_task_fire`, `agents_killed`, `memory_saved` | Status records |
| `api_error` | CLI `pW`. Never seen in a file; Not verified whether it is ever written. |

### Attachment records

Attachments sit on the chain. The probe transcript alone has 16
`attachment.type` values, such as `total_tokens_reminder`,
`deferred_tools_record` and `skill_listing`, and most carry no conversation
content. These do:

- `queued_command{prompt, source_uuid, commandMode, origin, isMeta,
  imagePasteIds}`. With `commandMode: "prompt"` it is a prompt delivered
  mid-turn. The SDK includes it unless a user record with
  `uuid == source_uuid` exists (SDK `fCe`, `LM`), and converts it only once
  it was delivered or followed by a reply (`uCe`, `pCe`). With
  `commandMode: "task-notification"` it is a background task's completion
  (see [Special flows](#special-flows)).
- `plan_mode` (`probe2-transcript.jsonl:61`). Its body is redacted in the
  fixture, so it is Not verified that it carries `planFilePath`.
- `plan_mode_exit{planFilePath, planExists}` (`probe2-transcript.jsonl:87`).

### Progress records

2.1.291 does not write them. A reader can index them, but they carry no
content and are never a leaf.

### Metadata lines

Metadata lines have no `uuid`, and the last value wins. The CLI re-appends a
block of them, so the tail of a file holds the current values.

- **Title.** `custom-title{customTitle}` wins over `ai-title{aiTitle}`, which
  wins over `summary` (`probe2-transcript.jsonl:140` is the `ai-title`
  `create-and-verify-probe-file`). There is also `agent-name`.
- **Permission mode.** `permission-mode{permissionMode}` records are
  snapshots, not a timeline. After the plan approval the TUI showed auto mode
  (`screens/claude/claude-21-c6-after.ansi`), yet the transcript has no `auto`
  record.
- **Last prompt.** `last-prompt{lastPrompt, leafUuid}` does not name the
  current leaf: `probe2-transcript.jsonl:139` names line 138, while the leaf
  is line 165.
- **Others.** `queue-operation{operation, content?}`
  (`probe2-transcript.jsonl:130-131`), `continued-in{continuedInSessionId}`,
  `relocated{relocatedCwd}`, `fork-context-ref`, `file-history-*`,
  `cost-state`, `mode`, `atis-latch`, `pr-link` and `frame-link`. Unknown
  types can be ignored.

## Current branch

A transcript is a tree. Rewinds, parallel tool results and compactions all
leave records that are not part of the conversation as it now stands. The
SDK's session reader picks the current branch (SDK `Eu` relinks compactions
and finds the leaf; `cCe` re-inserts siblings). The steps below follow it,
with one extension so history before a compaction stays reachable:

1. **Index.** Map `uuid` to record; the last occurrence wins, as in the SDK.
   A record's position is the byte offset of its line.
2. **Relink compactions.** For each `compact_boundary` in file order, on a
   copy of the parent pointers: if every `preservedMessages.uuids` entry
   exists, chain them after `anchorUuid` and move the anchor's other children
   to the last of them. Otherwise use `preservedSegment`: the head's parent
   becomes `anchorUuid`, and the anchor's other children move to `tailUuid`.
3. **Leaf.** Eligible records are not `isSidechain`, have no `teamName`, are
   not `progress` and are not a `fork_briefing` attachment. Candidates are
   eligible records with no eligible child, newest first. From each, walk up
   to the first `user` or `assistant` record that an earlier candidate's walk
   has not visited. The first hit is the leaf, and its candidate is the
   terminal. If nothing qualifies, take the newest `user` or `assistant`
   terminal, preferring non-meta records.
4. **Walk** from the terminal, not the leaf, to a null parent, with a cycle
   guard. Starting at the terminal keeps a trailing `turn_duration`,
   `local_command` or queued command on the branch.
5. **Segments** (the extension). The SDK stops where the walk reaches a
   `compact_boundary`. To keep earlier history, mark the boundary and continue
   from its `logicalParentUuid` when that record is positioned before it;
   otherwise from the newest `preservedMessages` entry (or the
   `preservedSegment` head) positioned before it, which continues the branch
   it was copied from; otherwise from the newest unvisited eligible terminal
   positioned before it. In a tail window, a logical parent not yet read waits
   for older pages only when no preserved message has been read either, since
   the file may never hold it. The walk-up follows written parents and stops at
   visited records. Over 159 transcripts in the
   local scan, this reached 98.0% of non-sidechain user and assistant records
   with no duplicates. Boundary geometry in a capture is Not verified.
6. **Siblings.** Add off-chain `assistant` records that share a `message.id`
   with an on-chain one, and `tool_result` records that answer an on-chain
   `tool_use` (with the same `isSidechain` and `agentId`) that has no on-chain
   answer. The SDK inserts these by timestamp. Sorting the selected records by
   position gives chain order for linear chains and leaves preserved records
   where they were written.
7. Records left out were rewound or abandoned.

On `probe2-transcript.jsonl` the terminals are lines 166, 162 and 85. The leaf
is line 165 with terminal line 166, the walk covers lines 5 to 166 (117
records), and the siblings are line 85 (parent 83) and line 162 (parent 160).
All 119 chain records are selected, and every parent precedes its child.

How branches form:

- **Parallel tools and streaming execution**
  (`probe2-transcript.jsonl:83-86`, `:160-163`). A result that arrives before
  the next block is written hangs off the block it answers and dead-ends;
  step 6 recovers it.
- **Rewind or edit** (`Esc Esc`, `/rewind`). The next prompt becomes a
  sibling under the restored parent, and the old branch stays in the file.
  Not verified.
- **Retries and fallback.** A retried request under the same parent gets a
  new `message.id`, and blocks marked `isAbortedMidStream` may dead-end. Not
  verified. The `retractedMessageUuids` of `model_refusal_fallback` were
  already gone from the files where they were seen.
- **Sidechains** never enter the main chain.
- **Two writers.** A session resumed in two places interleaves both writers
  in one file, so the leaf may flip; the newest wins.

## One API message across records

Each content block of one API response is its own `assistant` record. The
records share `message.id` and `requestId` and number their blocks with
`apiBlockIndex` from 0 (`probe2-transcript.jsonl:74-77`, `:83-86`,
`:106-107`, `:160-161`). Block k's parent is block k-1, or the `tool_result`
for block k-1 when that tool finished first (`probe2-transcript.jsonl:76` is a
child of `:75`). `stop_reason` and `usage` repeat on every record and are
unreliable, often null in subagent files.

Reading them back:

- Group by `message.id` (by `uuid` for `<synthetic>` error rows) and order by
  `apiBlockIndex`, then by position.
- Keep one item per block rather than concatenating them. Whitespace-only text
  blocks carry nothing.
- For a duplicate `(message.id, apiBlockIndex)`, prefer the record on the
  current branch, else the newest.

## Tool pairing and outcomes

A result pairs with its call by `tool_use_id` within the selected records. In
the local scan the `tool_use` always preceded its result (108,334 of 108,334
pairs), and metadata lines may sit between the two
(`probe2-transcript.jsonl:138` and `:145`).

How a call that has a result ended; the first matching row wins:

| Evidence | Outcome | Fixture |
| --- | --- | --- |
| `toolDenialKind`, or an error starting `The user doesn't want to proceed with this tool use.` (CLI `chunk-v1gtm86q.js` `lC`, `R0`) | Declined. The feedback is `userFeedback`, else the text after `the user said:\n`. 2.1.301's `Chat about this` on a question records its own `The user wants to clarify these questions. …` there, which is not the user's: Chat reads that one as Chat Instead. | `probe2-transcript.jsonl:26`, `:81` (feedback); `:108`, `:119` (none) |
| An error starting `Permission for this tool use was denied` (`lB`, `JQ`) | Declined by a rule or a subagent | none |
| Text starting with a marker from the CLI's interrupt list (`chunk-p4rztmns.js` `the`; SDK `LI`) | Interrupted or not completed | none |
| `toolDenialUnanswered` | Not completed: the approval request expired | none |
| Any other `is_error: true` | Failed | none |
| Anything else | Succeeded. A `text` block after the result is the note typed with the approval. | `probe2-transcript.jsonl:40`, `:86` |

A call without a result is still running, or waiting for approval, while its
turn is open. Once a later prompt or `turn_duration` exists, it never got one.

A decline without feedback ends the turn and is followed by
`[Request interrupted by user for tool use]`
(`probe2-transcript.jsonl:108-109`, `:119-120`). A decline with feedback lets
the turn continue (`probe2-transcript.jsonl:34`). No record marks an
approval: a manual approval looks the same as an automatic allow.

Claude Code 2.1.301 records a running call stopped with Esc like a decline
without feedback: the same `The user doesn't want to proceed with this tool
use.` result, `toolUseResult` `"User rejected tool use"` and `toolDenialKind`
`"user-rejected"`. Only the marker after it differs: it carries
`interruptedMessageId`, the stopped call's assistant `message.id`, which a
decline's marker lacks (observed live 2026-10-16; the terminal shows
`Interrupted · What should Claude do instead?` for both). Chat reads that
pair as Interrupted. Each result of a parallel reply is a record of its own
(`probe2-transcript.jsonl:160-163`: the first result hangs off the first
call's record, the second off the second's), so a marker can follow only the
last of them: Chat marks every call of the named reply whose result comes
before the marker. A parallel Esc has not been captured.

The live decline control was `4. No`. Esc on an approval dialog was not
captured, but the 2.1.301 binary sets `interruptedMessageId` only when the
turn was aborted with reason `user-cancel` or `remote-cancel` (its `Kn`),
while a denial that ends the turn aborts with `permission-stop`, and the
dialog binds Esc to `confirm:no` ("cancel") in its own Confirmation context.
So an Esc decline, which Chat's Claude card sends to dismiss a dialog, should
read Declined like `4. No` (read in the binary, not observed).

### Result fields by tool

| Tool | `input` | `toolUseResult` |
| --- | --- | --- |
| Bash | `description`, `command` | `stdout`, `stderr`, `interrupted`, `backgroundTaskId`, `persistedOutputPath`, `persistedOutputSize` (`sdk-tools.d.ts:3267`); `bashEditDiff` when recorded ([below](#files-a-bash-command-changed)) |
| Edit | `file_path` | `structuredPatch[{oldStart, oldLines, newStart, newLines, lines}]`; changed lines start with `+` or `-` (`sdk-tools.d.ts:3400`) |
| Write | `file_path` | `type` `create` with `content` (`probe2-transcript.jsonl:75` adds 2 lines, `:93` adds 1), or `update` with `structuredPatch` (`:85` adds 2 and removes 2) (`sdk-tools.d.ts:3452`) |
| Read | `file_path` | `type: "text"` with `file{numLines, startLine, totalLines}`; images, PDFs and notebooks have other shapes (`sdk-tools.d.ts:208`) |
| Agent (older name `Task`) | `description`, `subagent_type` | `status` `completed` with `totalToolUseCount` and `totalDurationMs`, or `async_launched` with `agentId` (`sdk-tools.d.ts:102`; `probe2-transcript.jsonl:126`) |
| AskUserQuestion | `questions[]` | `answers` maps each question to its answers joined by `, `: `probe2-transcript.jsonl:48` has `Red, Blue` and the typed answer `Medium` |
| ExitPlanMode | `plan`, `planFilePath` | `plan` is the approved plan. `input.plan` can be stale: `probe2-transcript.jsonl:84` proposes p.txt while `:86` holds q.txt. The model wrote q.txt to `planFilePath` at `:83`, in the same message, and 2.1.301 read the file before that Write, so until the result says otherwise the latest Write to the plan file is the plan |
| EnterPlanMode | none | `message` (`probe2-transcript.jsonl:60`) |
| Glob and Grep, WebFetch, TodoWrite | `pattern`, `url` (as the model wrote it: 2.1.301's permission dialog shows it normalized, a bare host with a trailing `/`) | `numFiles`; `code` and `bytes`; `newTodos` |
| ToolSearch | `query` | Result content `[{type: "tool_reference"}]` (`probe2-transcript.jsonl:56`) |
| Other tools and MCP | `name` | The result's first text |

Bash output too large to inline is spilled to a file. `persistedOutputPath`
names it, in the session's `tool-results` directory
`<projectDir>/<sessionId>/tool-results/`, which is the transcript path
without `.jsonl` followed by `/tool-results/` (CLI `chunk-1g0h7ksr.js` `Ft`;
also seen with the installed 2.1.292 CLI). `persistedOutputSize` is the full
output's size in bytes (`sdk-tools.d.ts:3324-3331`).

### Files a Bash command changed

Observed on 2026-10-07 in the installed 2.1.292 CLI and in Bash results of
this repository's own sessions; the probe transcripts do not record it, and
2.1.282 already did. The result's `bashEditDiff`:

- **Shape.** `{files: [{filePath, hunks, created?, deleted?}], moreFiles,
  changedFiles?, unavailable?, skipped?, shared?}`. `filePath` is absolute.
  `hunks` has Edit's `structuredPatch` schema, but lines keep literal tabs,
  where Edit and Write turn leading tabs into two spaces. `changedFiles` names
  at most 200 absolute paths.
- **Gate.** The `CLAUDE_CODE_BASH_EDIT_DIFF` environment variable, else the
  `bashEditDiffEnabled` setting, which only user, flag and policy settings can
  turn on, else on in auto and bypassPermissions modes while the "bash-first"
  prompt gate is on. That gate also steers the model to edit files through
  Bash, so these sessions show few Edit calls.
- **Coverage.** Only the git repository the command runs in, tracked and
  untracked files that are not ignored. macOS compares snapshots of the
  working tree; Linux watches files and writes jsdiff hunks, with
  `\ No newline at end of file` lines and other zero-length hunk starts.
  Nothing is recorded for background, interrupted, failed or read-only
  commands, outside a repository, or for the Windows PowerShell tool. A
  subagent's commands record in its own transcript.
- **Caps.** At most five files carry hunks. A file whose diff reaches
  400 lines or 64,000 characters is only named, and `moreFiles` counts the
  changed files `files` leaves out. `shared` means another recording command
  ran in the same repository at the same time; `unavailable` and `skipped`
  mean the diff was not taken.
- **Terminal.** Renderer `B` (beside `te=40`) shows one note when `skipped`,
  or when `unavailable` or `shared` comes without files. Otherwise each file
  shows `Created`, `Deleted` or `Updated`, its path relative to the working
  directory and `(+a -b)` counted from its hunk lines, then at most 40 hunk
  lines (`oe`, which counts marker lines too) and `… N more lines`. Then come
  `… N more files changed` (with no files,
  `N files changed (binary, mode only or too large to show)`), with
  ` (part of the diff is unavailable)` when `unavailable`; a git-step note;
  and the shared note. The git-step note shows when `XKr`
  (`chunk-pwkr374y.js`) finds a simple command whose words, after one leading
  `sudo`, are `git` and a first non-option word in `NEn`: `checkout`,
  `switch`, `stash`, `pull`, `merge`, `rebase`, `reset`, `restore`, `clean`,
  `cherry-pick` or `revert`. Only `-C` and `-c` take the next word. It
  reads the simple commands of the permission analysis (`MG`,
  `chunk-acz3memr.js`), which include those inside `$(…)` in double quotes;
  when that analysis isn't simple, or the command is over 10,000 characters
  (`DM`), it reads only the top-level statements (`jd`, `Pu`). While that
  note shows, the hunks stay hidden until the view is expanded.

## Subagents

- **Files.** `<projectDir>/<sessionId>/subagents/agent-<agentId>.jsonl`, with
  `agent-<agentId>.meta.json` beside it (`sessions.py:1199-1243`,
  `:1415-1479`). Workflow agents nest under `subagents/workflows/<runId>/`,
  and the CLI names runs `wf_<id>` (`chunk-dvdad336.js`).
- **Linkage**, as captured:
  - The `Agent` call is `probe2-transcript.jsonl:125`. Its result at `:126`
    is `async_launched` with `toolUseResult.agentId`.
  - The meta file's `toolUseId` equals that call's `tool_use` id, and a
    `parentAgentId` marks a nested agent (`sessions.py:1415-1479`).
  - The subagent's root record (`probe2-subagent.jsonl:1`) carries the same
    `promptId` as `probe2-transcript.jsonl:126`.
  - The completion notice carries `<task-id>`, which is the agent id, and
    `<tool-use-id>` (`probe2-transcript.jsonl:132`).
- **Shape.** Every record in `probe2-subagent.jsonl` is `isSidechain` and
  carries the parent's `sessionId`, and its `user` and `assistant` records
  also carry `agentId`. The root user record holds the prompt, and the 19
  records form one linear chain. The rules in
  [Current branch](#current-branch) apply with sidechain records eligible.
- **Permissions.** A call that waits for permission inside a background
  subagent appears only in the subagent's file
  (`probe2-subagent.jsonl:12`), while the pane shows the prompt
  (`screens/claude/claude-26-c10-subagent-ask.ansi`).
- **Paths from content.** `agentId` and run ids come from transcript content.
  Validate them, for example against `^[A-Za-z0-9_-]{1,64}$`, before building
  a path.

## Background Work

Background agents and Workflows, as the terminal lists them under its input
box. Unless cited, these shapes were seen in the local 2.1.291 session; no
fixture captures them yet.

- **Background Agent.** The `Agent` result is `toolUseResult{isAsync: true,
  status: "async_launched", agentId, description, outputFile, …}`
  (`probe2-transcript.jsonl:126` has the status and `agentId`). Agents run in
  the background by default. A `remote_launched` result carries `taskId`,
  `sessionUrl`, `description`, `prompt` and `outputFile` (2.1.292, the Agent
  tool's result text); it was not observed. A `teammate_spawned` result is a
  teammate on a mailbox: `{status, agentId, teammate_id: "<name>@<team>",
  name, color, team_name, outputFile, …}` (2.1.331, four spawns in one local
  transcript; its transcript is
  `subagents/agent-<agentId>.jsonl` with `taskKind: "in_process_teammate"`
  in the `.meta.json` beside it). Chat lists it as Background Work and
  follows its runs (ADR 0024).
  Its messages reach the lead as user records (2.1.301): the line
  "Another Claude session sent a message:", one `<teammate-message
  teammate_id="w2" …>` block per message, then a paragraph of advice to the
  model. A block whose body is `{"type":"idle_notification","from",…,
  "result"}` is the teammate finishing. The terminal lists them as
  "› Message from @w2" and "⏺ Teammate @w2 finished" over the result; Chat
  shows one system notice per message in the same words. The binary
  (`chunk-e666gr8q.js`) also writes the headers "Another Claude session
  sent a message while you were working:" and "A peer session sent a
  message while you were working:" (not observed). A record that is only
  `<teammate-message>` blocks, with no header, reads the same way.
- **Teammate runs (2.1.331).** A teammate stays alive between turns of its
  own. When one ends it writes an `idle_notification` whose `idleReason` is
  `available`, `failed` or `interrupted` (the binary's `inProcessRunner`)
  and whose own `timestamp` says when it went idle; the record carrying it
  can follow the lead's next `SendMessage` (live: idle 11:59:41, the lead's
  message 12:00:08, the record 12:00:14). A `SendMessage` whose `message` is
  text and whose `to` is the name wakes it; its result is
  `toolUseResult{success, message: "Message sent to <name>'s inbox",
  msg_id, routing}`. The binary's mailbox types also include
  `shutdown_approved` and `teammate_terminated` (not observed). No
  `turn_duration` is written while any teammate lives, idle ones included
  (`_deferTeamDuration`): across four local sessions the lead recorded no
  `turn_duration` after a spawn, except one written in the same millisecond
  as the `agents_killed` that stopped the session's teammates. The lead
  records idle notifications only when its own turn ends: a busy lead wrote
  none for a teammate that went idle minutes before.
- **Teammate files (2.1.331).** A teammate's id is `a<name>-<16 hex>`
  (`agh-t1-074cdf21c9a8b630`), an unnamed Subagent's `a<hex>` with no hyphen.
  Its `.meta.json` holds `{agentType, description, name, taskKind:
  "in_process_teammate", teamName, color, model, …}`. Across 22 local
  teammate transcripts a turn ends only with an assistant record whose
  `stop_reason` is `end_turn`, or `stop_sequence` on an
  `isApiErrorMessage` record, or with a user text "[Request interrupted …";
  every other assistant record calls a tool. A prompt is a user record
  holding `<teammate-message …>`, its first or one from its mailbox, and
  appears only at the file's start or right after an end, never mid-turn:
  the mailbox is read between turns, so a lead message sent while one runs
  opens the next one as it ends (live: idle 11:59:41.708, the next prompt
  .725). The `queued_command` attachments seen mid-turn are task
  notifications only. `isMeta` reminders and compaction summaries sit among
  the records and start nothing. A teammate asked to shut down (a prompt
  whose `<teammate-message>` body is `{"type":"shutdown_request",
  "requestId",…}`) that agrees calls `SendMessage` with `message:
  {"type":"shutdown_response","request_id","approve":true}` and exits: that
  call, with no result after it, is its transcript's last record (once
  locally). A teammate whose Claude Code stopped leaves its turn open.
- **Workflow.** The `Workflow` call's input is `{script}`. Its result is
  `toolUseResult{status: "async_launched", taskId, taskType:
  "local_workflow", workflowName, runId, summary, transcriptDir,
  scriptPath}`. The run id is `wf_` and the first 12 characters of a random
  UUID, for example `wf_2d6c7df2-dc3`; a task id is a kind prefix (`a` local
  agent, `w` local workflow, `b` local bash, `t` in-process teammate) and
  8 base36 characters (2.1.292 `TE`).
- **Background command.** A Bash call left running in the background has
  `toolUseResult.backgroundTaskId`, a `b` task id, beside its `stdout`,
  `stderr` and `interrupted` (2.1.322 to 2.1.327, 240 launches in 18 local
  transcripts). Most are asked for with `input.run_in_background`; a call
  that outran its timeout carries `timedOutAfterMs` too, and one moved there
  so a waiting message could be delivered `backgroundedToDeliverMessage`.
  The 2.1.327 binary also names `backgroundedByUser`,
  `backgroundedByTurnAbort` and `backgroundedForAgentReport`, not observed.
  The result's text ends `Output is being written to:
  <tmp>/claude-<uid>/<project>/<session>/tasks/<task id>.output`, a file the
  command appends to and the program keeps after it ends; the directory
  holds nothing else. The record carries no flag that tells a server from a
  command that will end. It ends with a notification whose summary is
  `Background command "<description>" completed (exit code 0)`, `… failed
  with exit code <n>` (`failed`) or `… was stopped` (`killed`). A `TaskStop`
  on it answers `toolUseResult{task_id, task_type: "local_bash", command,
  message}` and no notification follows (10 of 10). After the process
  exits and the session is resumed, a command that was still running gets
  `Background shell command didn't finish before the previous session ended`
  with `stopped` (seen once). `agents_killed` reports background agents
  terminated (SDK schema text, 2.1.327) and `turn_duration` counts only
  agents and Workflows, so neither says anything of a command.
- **Monitor.** The `Monitor` call's result is `toolUseResult{taskId,
  timeoutMs, persistent}`, a `b` task id again: a Monitor over a command is
  a `local_bash` task (a `TaskStop` on one says so), while the id table
  gives `m` to an MCP Monitor and `s` to a WebSocket one (2.1.327 binary).
  Each batch of lines its source writes is a `<task-notification>` with
  only `<task-id>`, `<summary>` (`Monitor event: "<description>"`) and
  `<event>`: no `<status>` and no `<tool-use-id>`. A source that exits ends
  it with an ordinary notification, `Monitor "<description>" script failed
  (exit 3)` with `failed` in a 2.1.327 probe, and `… stream ended` or `…
  ended without producing output` in the binary. Reaching `timeoutMs` ends
  it with one more event and no status: `[Monitor expired after 20s with 1
  event delivered. Re-arm it if you still need the watch.]`, stamped at the
  deadline. The binary's other closing notes start the same way: `[Monitor
  timed out …]`, `[Monitor stopped — too much output …]` and `[Monitor
  stopped]`, the last two beside a `stopped` notification.
- **Session registry.** `<config dir>/sessions/<pid>.json` holds `sessionId`
  and a `status` the program rewrites as it changes: `busy` during a turn,
  `idle` after it, and `shell` in place of `idle` while any `local_bash`
  task still runs (2.1.327 binary: `status === "idle" && hasRunningShell`;
  a session idle with one running command read `shell`). Chat does not read
  it for this.
- **End.** Each piece of work ends with a `<task-notification>` whose
  `<tool-use-id>` names the launching call and whose `<task-id>` is the
  agent id or task id. `<status>` is `completed`, `failed`, `killed` or
  `stopped`. An
  agent's `<usage>` has `subagent_tokens`, `tool_uses` and `duration_ms`; a
  Workflow's adds `agent_count`, `agents_done`, `agents_error`,
  `agents_skipped` and `agents_empty_result`, and its `<diagnostics>` names
  the journal. The notification's own `<note>` says the same task id may
  notify more than once, each time the agent stops with no live children.
- **Carriers.** A notification is first a `queue-operation` `enqueue`, whose
  `content` is the XML, written when the work ends. Then either a `dequeue`
  and a user record (`promptSource: "system"`, `origin.kind:
  "task-notification"`, as in [Special flows](#special-flows)), or a
  `remove` with `reason: "absorbed_mid_turn"` and a `queued_command`
  attachment holding the XML under `prompt`, sometimes minutes later. A
  background shell's `remove` was seen with no attachment after it, so a
  reader marks work ended at the `enqueue`.
- **Stopped without notice.** Work stopped from the terminal may end with no
  notification. A later `system` record with subtype `agents_killed` is the
  sign, and Chat ends every running item launched before it.
- **Journal.** `<session>/subagents/workflows/<runId>/journal.jsonl`, beside
  the run's `agent-<agentId>.jsonl` files (2.1.292 `sn`). One line per event:
  `launched`; `started` with `key`, `agentId`, `label` and `phase`; `result`
  with `key`, `agentId` and `result`; `failed` with `key` and `agentId`. Lines
  are written as an agent starts or ends and carry no time or tokens, so the
  file's modification time is the last sign of progress. Agents done is the
  `result` count; the total while running is only the `started` count, since
  queued agents and later phases are not written yet. Resuming a run rewrites
  the whole file between `restoring` and `restored` lines (2.1.292
  `writeRestored`), so a follower must notice a file that no longer
  continues what it read. Not verified in a capture.
- **Not recorded.** A running background agent's progress, a paused or
  queued Workflow agent, and the terminal's streaming token estimate live
  only in the CLI's memory. A Workflow's per-agent state is written to
  `<session>/workflows/<runId>.json` only when the run ends (2.1.292).

## Special flows

The CLI writes these as tagged text or as dedicated records. A tag counts
only at position 0 of the trimmed text; a prompt that mentions
`<command-name>` later is an ordinary prompt.

| Flow | Records | Meaning |
| --- | --- | --- |
| Skill or prompt command `/name args` | A user record `<command-message>name</command-message>\n<command-name>/name</command-name>\n<command-args>args</command-args>`, without the args line when there are none (CLI `chunk-y68pt6m4.js` `et`); then an `isMeta` user record holding the body; then attachments | The prompt is `/name args`; the body is model input |
| Model-invoked skill | `<command-name>name</command-name>` without `/`, plus `<skill-format>true</skill-format>` (`hIo`) | The model ran a skill. Not verified. |
| Local command | 2.1.291: a `system` `local_command` record with `<command-name>/cmd</command-name>`, `<command-message>` and `<command-args>` (12-space indents; `chunk-v1gtm86q.js` `QQ`), then one holding `<local-command-stdout>`. Older CLIs: an `isMeta` caveat, a command user record and a stdout user record | One command and its output. Not verified in a capture. |
| `!` shell command | `<bash-input>`, then `<bash-stdout>` and `<bash-stderr>` | Not verified for 2.1.291 |
| Compaction | `compact_boundary`, then attachments, then an `isCompactSummary` user record | Manual or automatic (`compactMetadata.trigger`); the summary is model context. Not verified in a capture. |
| Plan mode | The EnterPlanMode result, a `plan_mode` attachment and `permission-mode: plan` (`probe2-transcript.jsonl:59-65`); ExitPlanMode with `input{plan, planFilePath}`; a decline with feedback (`:81`); an approval `User has approved your plan…## Approved Plan:` with the note, then `plan_mode_exit` (`:86-87`) | The approved plan is `toolUseResult.plan` or the plan file |
| AskUserQuestion | Results `The user answered: …`, `Your questions have been answered: …` or `The user did not answer the questions.`; Esc gives the `lC` decline | The answers, per question |
| Background task done | A user `<task-notification>` with `task-id`, `tool-use-id`, `output-file`, `status`, `summary`, `note`, `result` and `usage`, `promptSource: "system"` and `origin.kind: "task-notification"`, after a `queue-operation` (`probe2-transcript.jsonl:130-132`). A background command's has only `task-id`, `tool-use-id`, `output-file`, `status` and `summary`; a Monitor's event has `task-id`, `summary` and `event` | Finishes the Agent, Workflow, background command or Monitor call it names; a Monitor's event ends nothing unless it is the closing note |
| Interrupt | A marker record (SDK `MI`: the text starts with a marker, or every block is text or an error result starting with one) | The turn was stopped |
| Withdrawn prompt | 2.1.332, Esc before the first streamed token (1.0 to 1.4 s after Enter in a small probe session; the spinner shows no token count yet): the `user` record, its text trimmed, and an `api-request` record stay, with no `assistant` record and no interrupt marker. The next prompt's `parentUuid` skips it: the previous turn's leaf, or null in a new session. The prompt goes back into the input box with trailing whitespace trimmed and blank lines kept; a long paste comes back as `[Pasted text #N +M lines]` (M counts newlines) with a new N, an image pasted alone as the same `[Image #N]`. Esc after the first token interrupts instead: the partial text, `[Request interrupted by user]`, and an empty box | Not part of the conversation. It is the leaf until the next prompt is written |
| API error | `isApiErrorMessage` | An error notice |
| Reasoning | A `thinking` block and `thinkingDurationMs` (`probe2-transcript.jsonl:106`) | The text may be empty. 2.1.301 records some narration between calls as a signed thinking block of 2 ms (2.1.291 as unsigned ones of 1-23 ms), which the terminal draws as text; real thinking took 647 ms at the shortest in the probes and 2.1.301 records it without text. Chat shows thinking with text under 200 ms, or with no duration, as the model's text |
| Images | `image` blocks in user records or tool results | Base64 data |
| Model switch or retraction | A `fallback` block; `system` `model_refusal_fallback` | `retractedMessageUuids` name records that no longer count |
| `turn_duration`, `away_summary` | `system` records | Status, not conversation |
| `informational` | `system` records | A small dim notice for `notice` and other levels, a warning notice for `warning`, nothing for `info`, as the terminal shows them. The `Unknown command:` pair (see [System records](#system-records)) is an error notice |
| `isMeta` with `origin.kind` `channel`, `observer`, `observer-activity`, `slack-ping` or `peer` | | The SDK keeps these (`$C`) |
| `<system-reminder>`, other `isMeta`, caveats, hook tags | | Model input only |

## Prompt recording and echo matching

How the 2.1.291 CLI turns a submitted prompt into a record
(`chunk-scapxbwa.js`, `chunk-9jn7d7yq.js`):

1. Invisible characters (tag characters, bidi controls, zero-width characters
   and variation selectors; flag `tengu_tranquil_cloud`, on by default) are
   stripped, and any removal aborts the submit, leaving the stripped text in
   the input box. A sender has to strip them itself.
2. The text is trimmed at the end (`trimEnd()`). An input that is exactly
   `exit`, `quit`, `:q`, `:q!`, `:wq` or `:wq!` runs `/exit`
   (`chunk-v1gtm86q.js` `xPe`).
3. `[Pasted text #N +M lines]` references expand inline. `[Image #N]` stays
   literal, and the images become `image` blocks after the text. A pasted
   image path is recorded this way too (live on 2.1.301 for a paste that is
   only the path; local transcripts from 2.1.278 on show the same records
   for prompts with more text around the placeholder), and a meta
   user record follows it, after however many attachments the prompt
   carried (one in the live capture, nine or more on a session's first
   prompt in local transcripts), with one `[Image: source: <path>]` (or
   `[Image: source: <path>, original <W>x<H>, displayed at <w>x<h>. Multiply
   coordinates by <f> to map to original image.]` when resized, or
   `[Image source: <path>]` when dimensions are absent; 2.1.325)
   text block per image. A sent path compares with the record once each
   placeholder is replaced by its source. The paste is read a line at a
   time (2.1.319, its paste handler and live pastes on 2026-11-10): a line
   that splits, at each space before a path, into paths alone gives up its
   image paths, and any other line stays whole, so a path followed by more
   text on its line stays plain text. The placeholders, joined by spaces,
   come first, followed at once by the remaining lines that are not blank,
   joined by line breaks: `/tmp/a.png \nwhat` and `what\n/tmp/a.png` both
   become `[Image #1]what`. A queued paste's enqueue `content` is the submitted
   text, so it keeps the bare placeholder, as does a mid-turn `queued_command`
   attachment (`getQueuedCommandAttachments` in 2.1.325 writes no source meta
   record); Chat matches a send's pasted image paths to its queued or mid-turn
   placeholder prompt and carries those paths onto the bubble so `[Image #N]`
   remains previewable. Flag
   `tengu_virtual_pancake` (off by default) wraps pastes in
   `<pasted_content id="abcd">…</pasted_content id="abcd">`.
4. While the agent is busy, the prompt is queued after `trim()`: a
   `queue-operation` enqueue, later a user record or a `queued_command`
   attachment. On 2.1.301 (observed live 2026-10-16) the enqueue is written
   at once, with `content`; the delivery comes only when the turn can take
   the prompt, which can be minutes later, as a `remove` with the same
   `content` followed by a `queued_command` attachment (`commandMode`
   `prompt`, `source_uuid`, `delivery_id`, the enqueue's timestamp). Up in
   the input box takes queued prompts back with a `popAll` that carries
   their `content`; the binary also writes `content` on `popOne`, but not on
   `dequeue`. Chat shows an enqueue with no later prompt of the same text
   and no later operation carrying it as a bubble marked Queued while the
   turn runs; the delivery's bubble, unmarked, replaces it.
5. `UserPromptSubmit` hooks may rewrite the prompt or append to it.

herdr's `agent.prompt` writes the text as a bracketed paste when the program
has enabled bracketed paste, then Enter (herdr
`src/app/api_helpers.rs:25-32`, `:48-58`).

What follows for matching a sent prompt to its record:

- Comparing NFC text with LF line ends, `<pasted_content>` unwrapped and both
  ends trimmed absorbs every change above except a hook's.
- Candidates are user records with `promptSource` `typed` (or none) and
  `origin.kind` `human` that are neither meta nor tool results,
  `queued_command` attachments with `commandMode: "prompt"`, and the
  `content` of `queue-operation` enqueues. A task notification is a user
  record too (`probe2-transcript.jsonl:132`) but never an echo.
- The same prompt can be sent twice, so repeats match first in, first out. A
  hook that appends makes the record contain the sent text rather than equal
  it. A skill command records its name and arguments in tags (see
  [Special flows](#special-flows)). `/compact` records no prompt; a later
  `compact_boundary` with `trigger: "manual"` stands for it (Not verified).
  Images are recorded as blocks, so only the text compares, after each
  `[Image #N]` is replaced by its `[Image: source: …]` path when the prompt
  has one (item 3 above). A send with an image path on a line of its own
  compares as item 3 rearranges it.
- A `/command` the running CLI doesn't know records no prompt; its
  `Unknown command: /name` record, with the arguments its
  `Args from unknown skill:` child names, stands for it (2.1.301, live
  2026-10-17). 2.1.302 records the same for a skill whose `SKILL.md`
  frontmatter says `user-invocable: false`, and loads a skill added after it
  started, so that 2.1.301 case no longer arises (live 2026-10-18).
- Forks and `/clear` start a new session id and file, so a prompt without an
  echo may have landed in another transcript. 2.1.312's `/clear` wrote the
  new file at once, holding the `/clear` command records (see
  [Location](#location)).

## Location

- **Root.** `<home>/.claude`. An agent started with `CLAUDE_CONFIG_DIR`
  writes elsewhere, and nothing herdr reports reveals that (Not verified).
- **Project key** (CLI `chunk-rc27drnh.js` `eI`). Every UTF-16 code unit
  outside `[A-Za-z0-9]` becomes `-`. A key longer than 200 units becomes its
  first 200 units, `-`, and the base-36 absolute value of
  `h = (h << 5) - h + unit`, computed in wrapping Int32 arithmetic over the
  path's UTF-16 units (|Int32.min| is 2147483648). Whether the path is
  NFC-normalized first is Not verified.

| Working directory | Key |
| --- | --- |
| `/home/dev/project` | `-home-dev-project` |
| `/Users/dev/My Project.v2` | `-Users-dev-My-Project-v2` |
| `/home/dev/café` (NFC) | `-home-dev-caf-` |
| `/home/dev/café` (NFD) | `-home-dev-cafe-` |
| `/home/dev/😀` | `-home-dev---` |
| `C:\Users\dev\proj` | `C--Users-dev-proj` |
| `/home/dev/` and 250 × `a` | The first 200 units, then `-u4xdh7` (Not verified) |
| `/home/dev/`, 100 × 😀 and 10 × `b` | The first 200 units, then `-asy115` (Not verified; the Python SDK hashes code points, so it differs) |

- **Session id.** herdr reports a Claude agent's session as `agent_session`
  with kind `id` and the session UUID as its value. herdr's Claude hook runs
  on `SessionStart`, skips subagents and sends both the session id and the
  transcript path (herdr
  `src/integration/assets/claude/herdr-agent-state.sh:53-82`), but herdr
  keeps a path only for `pi` and `omp` (herdr `src/agent_resume.rs:116-133`),
  so clients receive the id alone.
- **Finding the file.** For each candidate working directory (the pane's
  `cwd` and `foreground_cwd`), look for `projects/<key>/<id>.jsonl`. For a
  long key, list `projects/` and try directories that start with its first
  200 units and `-`, since implementations hash differently. As a last
  resort, try every project directory.
- **Accepting a file.** It is not empty, the first string `sessionId` within
  its first 64 KiB equals the id (`probe2-transcript.jsonl:1`), and its first
  chain record is not `isSidechain` and has no `agentId`. A subagent file
  carries the parent's id (`probe2-subagent.jsonl:1`), so the id check alone
  would accept it.
- **Moves.** Look again when herdr's id changes, when the file disappears, or
  when its tail holds `relocated` (`/cd` moves the file to another project
  directory). A `continued-in` record with no assistant record after it moves
  the conversation to `continuedInSessionId`; one followed by assistant
  records is history (SDK `LN`).
- **New sessions.** 2.1.312 writes a new session's file, and its project
  directory, with the first prompt, and nothing before it. When any
  SessionStart hook is configured, it makes `~/.claude/session-env/<id>/`
  before running the hooks and keeps it after the session ends, so a session
  herdr reports has that directory from its start. `/clear` makes the new
  session's directory and writes its file at once.

## Incremental reading

The 2.1.291 writer, by the names in its bundle:

- Records queue per file and drain every 100 ms (`FLUSH_INTERVAL_MS`), one
  append per drain. A short write is retried, so a reader can see a partial
  last line, although a 150-second sample of one live transcript saw none.
- After a crash a file can end without a newline. `sealTornTailSync` appends
  `\n` before the next write, which leaves one malformed line in the middle
  of the file.
- Removing a record (`performRemoveByUuid`) truncates the file at that line
  and writes the following bytes back, so the file shrinks and later byte
  offsets shift.
- With `CLAUDE_CODE_TRANSCRIPT_LOCAL_GC` set, the CLI may rewrite the whole
  file (`performCompactTranscript`).

In the local scan, lines reached 2.98 MB (a user record holding a base64
image result) and files 262 MB. Parents precede their children in both probe
files (no exceptions in `probe2-transcript.jsonl` or `probe2-subagent.jsonl`;
Not verified in general). A leaf found in a window over the tail of a file is
therefore the true leaf. A parent missing from such a window means older
bytes are needed, unless the window starts at the head of the file, where it
means the record was removed.

A reader therefore has to tolerate a partial last line, one malformed line
mid-file, a file that shrinks and byte offsets that move.

## Not verified

- Compaction in a capture: whether records after `/compact` parent to the
  anchor or the tail, and whether `trigger: "manual"` identifies a sent
  `/compact`.
- 2.1.291 `local_command` and `!` shell records in a capture, and
  model-invoked skill records.
- The shape of a rewind branch and of retried or fallback requests.
- How a prompt queued while busy was recorded before 2.1.301: a user
  record, a `queued_command`, or both.
- Whether `api_error` is ever written.
- Whether the `plan_mode` attachment carries `planFilePath`.
- NFC normalization in the CLI's project key, and the long-key vectors.
- How `CLAUDE_CONFIG_DIR` changes where a herdr-managed agent writes.
- Whether parents always precede children.
- Which version first made `session-env/<id>/`, and whether a fork writes
  its file before the first prompt.
- Whether `/clear` after a conversation, not only before any prompt, also
  starts a new session id and writes its file at once.
- Background Work: a `remote_launched` result, a Workflow journal rewritten
  on resume, a second notification for the same task id, and a background
  agent resumed through SendMessage.
