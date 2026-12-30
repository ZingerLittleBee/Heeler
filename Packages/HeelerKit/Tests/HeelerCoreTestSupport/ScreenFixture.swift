import Foundation
import Synchronization

import HeelerCore

/// Captured Agent screens under `ChatFixtures/screens/`, addressed by stem:
/// `claude-27-n1-narrow-bash` reads `screens/claude/claude-27-n1-narrow-bash.ansi`.
package enum ScreenFixture {
    package static let claude = [
        "claude-00-trust", "claude-01-ready", "claude-02-c1-bash-blocked", "claude-03-c1-focus-no",
        "claude-03-bash-touch-permission", "claude-04-c1-tab-on-no", "claude-05-c1-pasted-feedback",
        "claude-06-c2-tab-on-yes", "claude-07-c2-pasted", "claude-08-c4-auq-q1",
        "claude-09-c4-toggled", "claude-10-c4-focus-next", "claude-11-c4-q2",
        "claude-12-c4-q2-digit3", "claude-13-c4-q2-pasted", "claude-14-c4-review",
        "claude-15-c9-enterplanmode", "claude-16-c6-exitplan-1", "claude-17-c6-digit3",
        "claude-18-c6-pasted", "claude-19-c6-exitplan-2", "claude-20-c6-pasted-2",
        "claude-21-c6-after", "claude-22-c7-edit", "claude-23-c7-after-esc",
        "claude-24-c8-webfetch", "claude-25-c8-after-digit3", "claude-26-c10-subagent-ask",
        "claude-27-n1-narrow-bash", "claude-28-n1-narrow-bash-later", "claude-29-c3-after-immediate",
        "claude-30-par-first", "claude-31-par-second", "claude-32-c7-phone-bash-blocked",
        "claude-33-c7-phone-focus-no", "claude-34-c7-phone-tab-on-no", "claude-35-c7-phone-pasted-truncated",
        "claude-36-c7-phone-yes-blocked", "claude-37-c7-phone-yes-pasted-wrapped",
        "claude-38-c8-phone-plan-stale-call", "claude-39-c8-phone-question-titled-rule",
        "claude-40-c8-phone-review-titled-rule", "claude-41-c8-phone-question2-padded-rule",
        "claude-42-c8-phone-question-previews", "claude-43-c12-read-file",
        "claude-44-c13-phone-long-q1", "claude-45-c13-phone-long-review-wrapped",
        "claude-46-c13-phone-mixed-q1", "claude-47-c13-phone-mixed-review-quoted",
        "claude-48-c14-keyboard-question-clipped-field", "claude-49-c14-keyboard-question-clipped",
        "claude-50-preview-notes-open-cursor", "claude-51-ask-multiselect-checked",
        "claude-52-ask-multiselect-typed", "claude-53-ask-multiselect-typed-submit",
        "claude-54-ask-multiselect-typed-next", "claude-55-ask-multiselect-typed-review",
        "claude-56-diff-panel-question", "claude-57-diff-panel-divider-question", "claude-58-diff-panel-short-pane-question",
        "claude-59-question-over-draft-in-box", "claude-60-question-no-draft",
        "claude-61-two-questions-over-draft-in-box",
        "claude-62-ask-single-narrow-52", "claude-63-ask-multiselect-narrow-46", "claude-64-ask-multiselect-phone-67",
    ]

    package static let codex = [
        "codex-00-ready", "codex-01-x1-exec", "codex-02-x2-patch", "codex-03-x2-after-esc",
        "codex-04-x3-q1", "codex-05-x3-q2", "codex-06-x3-q2-up", "codex-07-x3-q2-pasted",
        "codex-08-x4-async-collapsed", "codex-09-x4-expanded", "codex-10-x4-after-digit",
        "codex-11-x4-after-skip", "codex-12-x5-narrow-exec", "codex-13-par-first",
        "codex-14-par-second", "codex-15-x6-mcp-tool-list", "codex-16-x7-phone-question-pointed",
        "codex-17-x7-phone-question-notes", "codex-18-x7-phone-async-countdown", "codex-19-x3-implement-plan",
        "codex-20-x8-trust", "codex-21-x8-phone-trust", "codex-22-x8-phone-trust-focus-quit",
        "codex-23-x8-trust-command-center",
    ]

    package static let pi = [
        "pi-03-trust-1s", "pi-06-empty-editor-119", "pi-08-auth-error-idle", "pi-09-slash-popup",
        "pi-10-slash-pr-popup", "pi-11-nonempty-after-popup-esc", "pi-12-nonempty-editor",
        "pi-13-skill-invoked", "pi-14-compact-0.25s", "pi-16-empty-editor-120-attached",
        "pi-17-empty-editor-40-attached", "pi-19-slash-popup-40", "pi-20-nonempty-40",
        "pi-31-working-empty-120", "pi-32-working-draft-120", "pi-33-retry-countdown-draft",
        "pi-34-steer-queued-empty", "pi-35-steer-queued-tool", "pi-36-steer-back-in-editor",
        "pi-37-working-empty-40", "pi-38-working-draft-40", "pi-39-compacting-empty",
        "pi-40-phone-extended-steer", "pi-41-compact-nothing", "pi-42-compact-nothing-62",
        "pi-43-reporter-idle-empty-120", "pi-44-reporter-idle-empty-62", "pi-45-reporter-draft-120",
        "pi-46-reporter-draft-62", "pi-47-reporter-quote-draft-120", "pi-48-reporter-quote-draft-62",
        "pi-49-reporter-gt-only-120", "pi-50-reporter-multiline-draft-120", "pi-51-reporter-shell-draft-120",
        "pi-52-reporter-working-empty-120", "pi-53-reporter-working-empty-62",
        "pi-54-reporter-working-draft-120", "pi-55-reporter-working-quote-draft-120",
        "pi-56-reporter-queued-empty-120", "pi-57-reporter-slash-popup-120",
        "pi-58-reporter-model-overlay-120", "pi-59-powerline-idle-empty-120",
        "pi-60-powerline-quote-draft-120", "pi-61-powerline-working-empty-120", "pi-62-ccui-idle-empty-120",
        "pi-63-ccui-quote-draft-120", "pi-64-ccui-working-empty-120", "pi-65-ccext-idle-empty-120",
        "pi-66-ccext-idle-empty-62", "pi-67-ccext-quote-draft-120", "pi-68-ccext-gt-only-120",
        "pi-69-ccext-working-empty-120", "pi-70-ccext-working-quote-draft-120", "pi-71-ccext-slash-popup-120",
        "pi-72-statusline-idle-empty-120", "pi-73-statusline-quote-draft-120",
        "pi-74-statusline-working-empty-62", "pi-75-lookpack-idle-empty-120",
        "pi-76-lookpack-quote-draft-120", "pi-77-lookpack-working-empty-120", "pi-78-stock-quote-draft-120",
        "pi-79-stock-gt-only-120", "pi-80-vim-idle-empty-120", "pi-81-opentui-idle-empty-120",
        "pi-82-slate-idle-empty-120", "pi-83-zentui-idle-empty-120", "pi-84-powerline-bash-mode-empty-120",
    ]

    package static let omp = [
        "omp-01-startup-empty-119", "omp-02-empty-120-before-first", "omp-03-empty-40-before-first",
        "omp-05-qa-working-1s", "omp-07-empty-40-after-first", "omp-08-empty-120-after-first",
        "omp-09-tool-working-3s", "omp-14-slash-popup", "omp-16-compact-space-after-enter",
        "omp-17-compact-space-pre-enter-150ms", "omp-18-compact-nospace-150ms",
        "omp-19-compact-nospace-1s", "omp-21-after-exit-shell", "omp-23-approval-a-ctrlq-early",
        "omp-24-approval-a-dialog", "omp-24-approval-d-typed-abc",
        "omp-24-approval-e-enter-deny-and-send", "omp-26-approval-b-idle", "omp-27-ask-a-dialog",
        "omp-27-ask-b-after-digit2", "omp-27-ask-c-after-down", "omp-27-ask-e-idle",
        "omp-28-ask2-a-dialog", "omp-28-ask2-b-after-enter-q1", "omp-28-ask2-c-submit-page",
        "omp-28-ask2-e-after-esc-2s", "omp-29-guard-a-draft-while-working",
        "omp-29-guard-b-ask-with-draft", "omp-29-guard-c-after-enter", "omp-29-guard-f-idle",
        "omp-30-plan-mode-on", "omp-31-plan-review", "omp-32-plan-after-esc", "omp-33-after-exit-2",
        "omp-34-ask-multi-62", "omp-35-compact-nothing-62", "omp-36-approval-edit-18-12",
        "omp-37-approval-session-a-after-down", "omp-37-approval-session-b-draft",
        "omp-38-html-form-radio-a-dialog", "omp-38-html-form-radio-b-after-down",
        "omp-38-html-form-radio-c-after-esc", "omp-38-html-form-radio-d-draft",
        "omp-38-html-form-radio-e-62", "omp-38-html-form-radio-f-submit",
        "omp-38-html-form-radio-g-submit-after-esc", "omp-38-html-form-radio-h-cancelled",
        "omp-39-html-form-multiq-a-q1", "omp-39-html-form-multiq-b-q2", "omp-39-html-form-multiq-c-submit",
        "omp-40-html-form-checkbox-a-dialog", "omp-40-html-form-checkbox-b-checked",
        "omp-41-html-form-select-text", "omp-42-html-form-caption-radio",
        "omp-43-html-form-select-a-closed", "omp-43-html-form-select-b-unfocused",
        "omp-43-html-form-select-c-open", "omp-43-html-form-select-d-after-right",
        "omp-44-html-form-select-multi-a-dialog", "omp-44-html-form-select-multi-b-checked",
        "omp-45-html-form-text-a-empty", "omp-45-html-form-text-b-unfocused",
        "omp-45-html-form-text-c-filled", "omp-45-html-form-number-a-empty",
        "omp-45-html-form-number-b-filled", "omp-45-html-form-number-c-error",
        "omp-45-html-form-text-number-submit", "omp-46-html-form-textarea-a-empty",
        "omp-46-html-form-textarea-b-unfocused", "omp-46-html-form-textarea-c-multiline",
        "omp-47-html-form-note-a-open", "omp-47-html-form-note-b-typed",
        "omp-47-html-form-other-a-focused", "omp-47-html-form-other-b-typed",
        "omp-48-html-form-review-unanswered", "omp-58-html-form-multiq-checkbox-other",
        "omp-59-html-form-multiq-review-others",
        "omp-60-html-form-select-unlabeled", "omp-49-html-form-note-a-radio-noted",
        "omp-49-html-form-note-b-radio-edit-open", "omp-49-html-form-note-c-checkbox-open",
        "omp-49-html-form-note-d-checkbox-noted", "omp-49-html-form-note-e-checkbox-edit-open",
        "omp-50-html-form-other-wrapped-62", "omp-51-html-form-text-wrapped-62",
        "omp-52-html-form-note-wrapped-62", "omp-53-html-form-intro-submit-62",
        "omp-54-html-form-text-empty-19-5-62", "omp-55-html-form-folded-question-wrapped-40",
        "omp-56-html-form-folded-question-wrapped-catppuccin-40",
        "omp-57-html-form-text-image-chip-19-5-62", "omp-61-btw-running", "omp-62-btw-complete",
        "omp-63-btw-running-long", "omp-64-btw-cancelled", "omp-65-btw-history", "omp-66-btw-running-62",
        "omp-67-btw-complete-62",
    ]

    package static let grok = [
        "grok-01-idle-empty", "grok-02-idle-draft", "grok-03-working", "grok-04-working-draft",
        "grok-05-queued", "grok-06-esc-toast", "grok-07-slash-popup", "grok-08-at-popup",
        "grok-09-model-picker", "grok-10-btw", "grok-11-dashboard", "grok-12-permission-command",
        "grok-13-permission-compound", "grok-14-permission-edit", "grok-15-question",
        "grok-16-subagent-panel", "grok-17-session-new", "grok-18-session-fork", "grok-19-resumed-other",
        "grok-20-welcome", "grok-21-resume-picker", "grok-22-rewind-picker", "grok-23-rewind-confirm",
        "grok-24-restored-draft", "grok-25-fork-question", "grok-26-waiting-subagent", "grok-27-compacting",
        "grok-28-welcome-62", "grok-29-welcome-40", "grok-30-idle-62x20", "grok-31-scrollback-62x20",
        "grok-32-working-62x20", "grok-33-working-scrollback-62x20", "grok-34-working-draft-62",
        "grok-35-permission-subagent-62", "grok-36-permission-command-40", "grok-37-permission-command-62",
        "grok-38-fork-question-62", "grok-39-fork-question-40", "grok-40-agent-view-other-62",
        "grok-41-agent-view-this-62", "grok-42-agent-view-dispatched-62", "grok-43-resumed-from-welcome-120",
        "grok-44-permission-second-subagent-120", "grok-45-compaction-cancelled-62", "grok-46-btw-answering",
        "grok-47-btw-answered", "grok-48-btw-answering-working-62", "grok-49-btw-answered-62",
    ]

    package static let opencode = [
        "opencode-01-home-empty-180", "opencode-02-session-empty-180", "opencode-03-session-draft-180",
        "opencode-04-slash-popup-180", "opencode-05-slash-space-180", "opencode-06-at-popup-180",
        "opencode-07-shell-mode-180", "opencode-08-working-180", "opencode-09-armed-180", "opencode-10-permission-180",
        "opencode-11-permission-right1-180", "opencode-12-permission-right2-180", "opencode-13-question-180",
        "opencode-14-session-picker-180", "opencode-15-subagent-panel-180", "opencode-16-child-view-180",
        "opencode-17-recalled-draft-180", "opencode-18-home-after-new-180", "opencode-19-undo-draft-180",
        "opencode-20-pasted-lines-180", "opencode-21-done-interrupted-180", "opencode-22-home-draft-180",
        "opencode-23-at-space-180", "opencode-24-after-ctrl-u-180", "opencode-25-reject-feedback-180",
        "opencode-26-session-command-draft-180", "opencode-27-permission-shell-180",
        "opencode-28-permission-shell-right1-180", "opencode-29-permission-shell-next-180",
        "opencode-30-home-empty-62", "opencode-31-home-draft-62",
        "opencode-32-session-empty-62", "opencode-33-wrapped-draft-62", "opencode-34-pasted-lines-62",
        "opencode-35-working-62", "opencode-36-armed-62", "opencode-37-permission-long-62",
        "opencode-38-question-long-62", "opencode-39-slash-popup-62", "opencode-40-shell-mode-62",
        "opencode-41-subagent-panel-62", "opencode-42-reject-feedback-62", "opencode-43-queued-dock-62",
    ]

    package static let agy = [
        "agy-00-trust-prompt-191x49", "agy-01-welcome-after-attach-120x40", "agy-02-idle-empty-120x40",
        "agy-03-ctrlc-idle-once-120x40", "agy-04-typed-after-ctrlc-120x40", "agy-05-esc-idle-draft-120x40",
        "agy-06-esc-esc-idle-draft-120x40", "agy-07-ctrlc-idle-draft-120x40",
        "agy-09-welcome-after-trust-answered-elsewhere-190x49", "agy-10-trust-prompt-no-selected-190x49",
        "agy-11-trust-prompt-no-selected-62x41", "agy-12-trust-prompt-no-selected-40x30",
        "agy-13-first-screen-welcome-120x40", "agy-14-idle-draft-oneline-120x40",
        "agy-15-idle-draft-wrapped-120x40", "agy-16-idle-draft-multiline-120x40",
        "agy-17-prompt-newline-just-sent-120x40", "agy-18-idle-after-reply-120x40", "agy-19-help-shortcuts-120x40",
        "agy-20-help-commands-tab-120x40", "agy-25-slash-popup-120x40", "agy-26-slash-popup-filtered-co-120x40",
        "agy-27-slash-popup-after-esc-120x40", "agy-28-at-popup-120x40", "agy-29-at-popup-120x40",
        "agy-30-perm-run-command-default-120x40", "agy-31-perm-run-command-default-40x30",
        "agy-31-perm-run-command-default-62x20", "agy-31-perm-run-command-default-62x41",
        "agy-32-perm-after-digit2-120x40", "agy-33-working-with-draft-120x40",
        "agy-34-working-submitted-while-working-120x40", "agy-35-done-after-queued-120x40",
        "agy-36-done-final-120x40", "agy-38-esc-while-working-120x40", "agy-39-ctrlc-while-working-120x40",
        "agy-41-ask-question-single-120x40", "agy-42-ask-question-single-40x30", "agy-42-ask-question-single-62x20",
        "agy-42-ask-question-single-62x41", "agy-43-ask-question-after-digit2-120x40",
        "agy-44-ask-question-multi-120x40", "agy-45-ask-question-multi-q2-120x40",
        "agy-46-ask-question-multi-after-esc-120x40", "agy-47-perm-file-edit-default-120x40",
        "agy-48-perm-file-edit-default-40x30", "agy-48-perm-file-edit-default-62x20",
        "agy-48-perm-file-edit-default-62x41", "agy-49-prompt-sent-into-edit-dialog-120x40",
        "agy-50-after-edit-accepted-by-prompt-120x40", "agy-51-perm-run-command-after-esc-120x40",
        "agy-52-perm-run-command-amend-120x40", "agy-54-idle-after-esc-amend-heeler-client-59x41",
        "agy-55-perm-run-command-190x49", "agy-56-perm-run-command-after-digit4-190x49", "agy-57-idle-empty-62x41",
        "agy-58-idle-draft-oneline-62x41", "agy-59-idle-draft-wrapped-62x41", "agy-60-slash-popup-62x41",
        "agy-61-at-popup-62x41", "agy-62-help-shortcuts-62x41", "agy-63-idle-empty-40x30",
        "agy-63-idle-empty-62x20", "agy-64-idle-draft-wrapped-40x30", "agy-64-idle-draft-wrapped-62x20",
        "agy-65-slash-popup-40x30", "agy-65-slash-popup-62x20", "agy-66-working-nodraft-62x41",
        "agy-67-working-tool-running-62x41", "agy-68-working-with-draft-62x41",
        "agy-69-working-draft-entered-then-perm-dialog-62x41", "agy-70-working-queued-after-approve-62x41",
        "agy-71-working-queued-edit-up-62x41", "agy-72-working-altm-send-now-62x41", "agy-73-done-after-altm-62x41",
        "agy-74-compacting-or-after-62x41", "agy-75-after-compact-62x41", "agy-76-mode-cycle-1-120x40",
        "agy-76-mode-cycle-2-120x40", "agy-76-mode-cycle-3-120x40", "agy-76-mode-cycle-4-120x40",
        "agy-77-accept-edits-run-command-120x40", "agy-78-auto-mode-result-120x40",
        "agy-79-plan-mode-result-120x40", "agy-80-artifact-review-ctrl-r-120x40",
        "agy-81-artifact-review-after-y-120x40", "agy-82-plan-approved-result-120x40",
        "agy-83-plan-edit-rejected-120x40", "agy-84-footer-modes-40x30-40x30", "agy-84-footer-modes-62x20-62x20",
        "agy-84-footer-modes-62x41-62x41", "agy-85-model-picker-120x40", "agy-87-perm-after-ctrlc-120x40",
        "agy-88-exit-with-conversation-120x40", "agy-89-warning-notice-bad-model-120x40",
        "agy-90-first-screen-welcome-40x30", "agy-90-first-screen-welcome-62x20",
        "agy-90-first-screen-welcome-62x41", "agy-91-bang-typed-62x41", "agy-92-up-on-empty-box-62x41",
        "agy-93-bash-mode-with-text-62x41", "agy-94-working-nodraft-40x30", "agy-95-working-with-draft-40x30",
        "agy-96-working-queued-40x30", "agy-97-esc-with-queued-40x30", "agy-98-working-nodraft-62x20",
        "agy-99-perm-file-create-default-120x40", "agy-99-perm-file-create-default-40x30",
        "agy-99-perm-file-create-default-62x41", "agy-100-ask-question-multiselect-62x41",
        "agy-101-ask-question-multiselect-after-digit2-62x41", "agy-102-ask-question-multiselect-after-3-2-62x41",
        "agy-103-ask-question-multiselect-after-enter-62x41", "agy-104-ask-question-writein-after-digit-62x41",
        "agy-105-ask-question-writein-typed-62x41", "agy-106-ask-question-multi-q1-after-esc-62x41",
        "agy-107-ask-question-multi-q2-after-digit2-62x41", "agy-108-perm-run-command-62x41",
        "agy-109-perm-run-command-amend-62x41", "agy-110-perm-run-command-amend-typed-62x41",
        "agy-111-perm-run-command-tab-on-no-62x41", "agy-113-ask-question-multiselect-q1-of-2-62x41",
        "agy-114-ask-question-multiselect-q1-after-enter-62x41", "agy-115-ask-question-single-after-esc-62x41",
        // agy under `NO_COLOR` (herdr 0.9.5): no color, bold, dim, italic and
        // underline kept. Above agy in 116 to 122, fish's echo of
        // `NO_COLOR=1 agy` is colored.
        "agy-116-nocolor-idle-empty-45x45", "agy-117-nocolor-idle-draft-45x45", "agy-118-nocolor-draft-cleared-45x45",
        "agy-119-nocolor-bash-mode-empty-45x45", "agy-120-nocolor-bash-mode-with-text-45x45",
        "agy-121-nocolor-after-bash-mode-45x45", "agy-122-nocolor-accept-edits-hint-cut-45x45",
        "agy-123-nocolor-mode-cycle-accept-edits-92x47", "agy-124-nocolor-mode-cycle-auto-92x47",
        "agy-125-nocolor-mode-cycle-plan-92x47", "agy-126-nocolor-mode-cycle-default-92x47",
        "agy-127-nocolor-mode-cycle-accept-edits-again-92x47", "agy-128-nocolor-idle-accept-edits-92x47",
        "agy-129-nocolor-idle-draft-accept-edits-92x47", "agy-130-nocolor-back-to-default-92x47",
        "agy-131-nocolor-slash-popup-92x47", "agy-132-nocolor-help-shortcuts-93x45", "agy-133-nocolor-after-help-92x47",
        "agy-134-nocolor-working-nodraft-92x47", "agy-135-nocolor-perm-run-command-92x47",
        "agy-136-nocolor-working-after-run-command-92x47", "agy-137-nocolor-working-markdown-prompt-92x47",
        "agy-138-nocolor-idle-after-markdown-reply-92x47", "agy-139-nocolor-perm-file-create-92x47",
        "agy-140-nocolor-working-after-file-create-92x47", "agy-141-nocolor-perm-file-edit-92x47",
        "agy-142-nocolor-perm-file-edit-no-selected-92x47", "agy-143-nocolor-idle-after-file-edit-declined-92x47",
        "agy-144-nocolor-ask-question-multi-q1-92x47", "agy-145-nocolor-ask-question-multi-q1-down-92x47",
        "agy-146-nocolor-ask-question-multi-q2-92x47", "agy-147-nocolor-working-after-questions-92x47",
        "agy-148-nocolor-ask-question-multiselect-92x47", "agy-149-nocolor-ask-question-multiselect-toggled-92x47",
        "agy-150-nocolor-idle-after-multiselect-92x47", "agy-151-nocolor-exit-with-conversation-92x47",
        "agy-152-nocolor-trust-prompt-92x47", "agy-153-nocolor-trust-prompt-no-selected-93x45",
        // A multi-select question's `Write-in...` field, read through tmux
        // rather than herdr, whose 16 colors come as SGR 3x and 9x.
        "agy-154-ask-question-multiselect-120x40", "agy-155-ask-question-multiselect-checked-120x40",
        "agy-156-ask-question-multiselect-writein-open-checked-120x40",
        "agy-157-ask-question-multiselect-writein-typed-checked-120x40",
        "agy-158-ask-question-multiselect-writein-after-esc-120x40", "agy-159-working-after-multiselect-writein-120x40",
        "agy-160-ask-question-multiselect-writein-selected-120x40",
        "agy-161-ask-question-multiselect-writein-open-by-enter-120x40",
        "agy-162-ask-question-multiselect-writein-alone-typed-120x40",
        "agy-163-ask-question-multiselect-q1-of-2-checked-120x40",
        "agy-164-ask-question-multiselect-q1-of-2-writein-open-120x40",
        "agy-165-ask-question-q2-after-empty-writein-enter-120x40",
        "agy-166-ask-question-multiselect-q1-of-2-writein-typed-120x40",
        "agy-167-ask-question-q2-after-multiselect-writein-120x40",
        "agy-168-idle-after-writein-and-skipped-question-120x40",
        // Background tasks and the `/tasks` panel, read through tmux as plain
        // text: no styles, so they read in the colorless palette.
        "agy-169-plain-working-background-task-120x40", "agy-170-plain-idle-background-task-after-esc-120x40",
        "agy-171-plain-tasks-popup-120x40", "agy-172-plain-tasks-panel-running-120x40",
        "agy-173-plain-tasks-panel-after-k-120x40", "agy-174-plain-tasks-panel-second-selected-120x40",
        "agy-175-plain-idle-after-tasks-120x40", "agy-176-plain-tasks-popup-while-working-120x40",
        "agy-177-plain-tasks-panel-while-working-120x40", "agy-178-plain-tasks-panel-62x41",
        "agy-179-plain-tasks-panel-40x41", "agy-180-plain-active-task-focused-by-down-120x40",
        // The same through herdr 0.9.5, in agy's colors.
        "agy-181-idle-background-task-after-esc-62x46", "agy-182-tasks-popup-62x46",
        "agy-183-tasks-panel-running-62x46", "agy-184-tasks-panel-after-k-62x46", "agy-185-idle-after-tasks-62x46",
        // A command's dialog from an agy started again where one exited.
        "agy-200-perm-run-command-under-exited-agy-62x46",
        // agy 1.5.18's `tokyo night` color scheme (herdr 0.9.5, #863): rules,
        // marker, hints and titles in 24-bit colors, nothing dim.
        "agy-201-tokyo-night-idle-empty-93x11", "agy-202-tokyo-night-idle-draft-93x16",
        "agy-203-tokyo-night-idle-after-reply-93x16", "agy-204-tokyo-night-trust-prompt-93x13",
    ]

    /// The Claude and Codex captures that the dialog and input-box suites walk.
    /// Pi, Oh My Pi, Grok Build, OpenCode and Antigravity CLI captures stay
    /// out so those suites keep their expectations.
    package static let all = claude + codex

    package static func path(_ stem: String) -> String {
        "screens/\(program(stem).rawValue)/\(stem).ansi"
    }

    package static func text(_ stem: String) throws -> String {
        try ChatFixture.text(path(stem))
    }

    private static let screenCache = Mutex<[String: ANSIScreen]>([:])

    package static func screen(_ stem: String) throws -> ANSIScreen {
        if let cached = screenCache.withLock({ $0[stem] }) {
            return cached
        }
        let decoded = ANSIScreenDecoder.decode(try text(stem))
        screenCache.withLock { $0[stem] = decoded }
        return decoded
    }

    /// The program that drew a capture.
    package static func program(_ stem: String) -> ChatProgram {
        ChatProgram(rawValue: String(stem.prefix { $0 != "-" })) ?? .claude
    }

    /// A screen built from raw ANSI rows, for states no capture shows yet.
    package static func synthetic(_ rows: [String]) -> ANSIScreen {
        ANSIScreenDecoder.decode(rows.joined(separator: "\r\n"))
    }

    /// An agy capture under the last frame of an agy that exited in the
    /// same terminal: its empty box, in agy's colors or without, its exit
    /// message, and the shell's prompt that started the capture's agy, as
    /// agy-200 shows.
    package static func underExitedAgy(_ stem: String, colorless: Bool) throws -> ANSIScreen {
        let text = try self.text(stem)
        let columns = try self.screen(stem).columns
        let rule = String(repeating: "─", count: columns)
        let grey = "\(SGR.reset)\u{1B}[38;5;8m"
        let box =
            colorless
            ? [rule, ">", rule]
            : [grey + rule + SGR.reset, "\(SGR.reset)\u{1B}[38;5;12m>\(SGR.reset)", grey + rule + SGR.reset]
        let exit = [
            "", "Resume with -c (or command below):", "agy --conversation=00000000-0000-4000-8000-000000000200",
            "developer@probe-host:~/projects/fruits$ agy", "",
        ]
        // The terminal wraps a row wider than the screen.
        let wrapped = exit.flatMap { line in
            stride(from: 0, to: max(line.count, 1), by: columns).map { String(line.dropFirst($0).prefix(columns)) }
        }
        return synthetic(box + wrapped + text.components(separatedBy: "\r\n"))
    }

    /// `screen` as a 24-bit color scheme such as agy's tokyo night draws
    /// it: each indexed color a 24-bit one of its own, and dim text in a
    /// muted color instead, since tokyo night dims nothing (#863).
    package static func recolored(_ screen: ANSIScreen) -> ANSIScreen {
        func color(_ color: ScreenColor?, dim: Bool) -> ScreenColor? {
            switch color {
            case .indexed(let index): .rgb(dim ? 2 : 1, index, 7)
            case .rgb(let red, let green, let blue): dim ? .rgb(red / 2, green / 2, blue / 2) : .rgb(red, green, blue)
            case nil: dim ? .rgb(3, 5, 7) : nil
            }
        }
        let rows = screen.rows.map { row in
            ScreenRow(
                index: row.index,
                runs: row.runs.map { run in
                    var style = run.style
                    style.foreground = color(style.foreground, dim: style.isDim)
                    style.background = color(style.background, dim: false)
                    style.isDim = false
                    return ScreenRun(text: run.text, style: style, column: run.column, width: run.width)
                })
        }
        return ANSIScreen(rows: rows)
    }
}

/// SGR spellings for synthetic rows, matching what the captures use.
package enum SGR {
    package static let reset = "\u{1B}[0m"
    package static let bold = "\u{1B}[1m"
    package static let dim = "\u{1B}[2m"
    package static let italic = "\u{1B}[3m"
    package static let reverse = "\u{1B}[7m"

    package static func fg(_ red: Int, _ green: Int, _ blue: Int) -> String {
        "\u{1B}[38;2;\(red);\(green);\(blue)m"
    }

    package static func bg(_ red: Int, _ green: Int, _ blue: Int) -> String {
        "\u{1B}[48;2;\(red);\(green);\(blue)m"
    }

    /// Claude's dark-theme roles.
    package static let claudeInactive = fg(153, 153, 153)
    package static let claudeAccent = fg(177, 185, 249)
    package static let claudePromptBorder = fg(136, 136, 136)

    /// A Claude input-box rule `width` cells wide.
    package static func claudeRule(_ width: Int) -> String {
        reset + claudePromptBorder + String(repeating: "─", count: width) + reset
    }
}
