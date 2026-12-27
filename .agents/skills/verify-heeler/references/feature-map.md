---
pinned_commit: 85e446330c3b22adc6e7ba84c1a2a7edcd593d06
---

# Heeler Feature Map

User-POV verification map grounded in Heeler's SwiftUI views under `Sources/Heeler/`. Update `pinned_commit` only after inspecting drift reported by [drift-audit.sh](../scripts/drift-audit.sh) and verifying affected entries against the real app.

## 1. App Shell and Navigation

- **Source files**: `Sources/Heeler/ContentView.swift`, `Sources/Heeler/Console/ConsoleView.swift`, `Sources/Heeler/Console/ConsoleSidebarView.swift`, `Sources/Heeler/Console/ConsoleSidebarChrome.swift`, `Sources/Heeler/Console/ConsoleSplitPresentation.swift`, `Sources/Heeler/Console/ConsoleTabBarBridge.swift`
- **Entry path**: Launch `dev.bybee.heeler`. On iPhone (compact width), bottom `TabView` shows Agents, Terminals, optional GitHub, optional Usage, Hosts, and Settings. When both GitHub and Usage are enabled (`settingsUnderHosts`), Settings moves behind the gear button in Hosts (`hosts.settings`). On iPad (regular width), `ConsoleView` uses sidebar navigation (`usesSidebarNavigation`) and presents Hosts and Settings as sheets.
- **Key interactions & selectors**: Tab switches (`Agents`, `Terminals`, `GitHub`, `Usage`, `Hosts`, `Settings`), host filter button (`console.filters.hosts`), empty-state Settings shortcut (`console.empty.settings`), agent-gone return (`console.agentGone.backToAgents`), rotation (`land` / `port`).
- **Observable pass criteria**: Active tab/sidebar selection matches displayed content; detail route restores cleanly across background/foreground transitions; enabling both Usage and GitHub moves Settings into Hosts without orphaned tabs.
- **Screenshot targets**: Compact tab bar layout, regular iPad split view with sidebar open/collapsed, no-hosts empty state.

## 2. Agents Tab, Empty State, and New Agent

- **Source files**: `Sources/Heeler/Console/ConsoleAgentsTabView.swift`, `Sources/Heeler/Console/AgentCardView.swift`, `Sources/Heeler/Console/ConsoleWorkspaceCards.swift`, `Sources/Heeler/Console/ConsoleRepositoryBrowser.swift`, `Sources/Heeler/Console/ConsoleRepositoryRail.swift`, `Sources/Heeler/Console/ConsoleRepositoryPage.swift`, `Sources/Heeler/Console/ConsoleRepositorySearch.swift`, `Sources/Heeler/Console/ConsoleWorkspaceGroupPanel.swift`, `Sources/Heeler/Console/ConsoleOfflineHostsEmptyView.swift`, `Sources/Heeler/Console/ConsoleHostIssueRow.swift`, `Sources/Heeler/Console/StartAgentView.swift`, `Sources/Heeler/Console/RemoteDirectoryBrowserView.swift`, `Sources/Heeler/Demo/DemoScreenshotMode.swift`
- **Entry path**: `Agents` tab (default launch tab). With no Hosts configured, `ContentUnavailableView` offers Scan to Pair, Add Manually, Setup Guide, and Try Demo (`demo.banner.addHost`, `demo.banner.exit`). With Hosts configured, toolbar opens New Agent (`StartAgentView`) or Resume. The By Group list view adds a Workspace rail on the left that switches between All (every Agent) and one Workspace.
- **Key interactions & selectors**:
  - List view modes: flat, grouped by host, by workspace, by group. By Group replaces the system navigation and tab bars with its own header and a tab bar that folds to one icon.
  - Workspace rail (By Group): `console.workspace-rail`, `console.workspace.all`, `console.workspace.<title>`, `console.workspace-group.<name>`, `console.workspace.new-group`. Long-press an icon for its menu, drag it onto another to group them, pull the page past either end to switch.
  - Workspace page (By Group): `console.workspace.page`, `console.workspace.title`, `console.workspace.search`, `console.workspace.actions`, `console.workspace.new` on each checkout, `console.workspace.reconnect` while the Host is offline. Tap a checkout header to fold it.
  - Workspace search (By Group): `console.workspace.search-field`, `console.workspace.search-results`. Group panel: `workspace-group.name`, `workspace-group.save`.
  - Status & host filters: `console.filters.hosts`, `agents.status-filter.all`, `agents.status-filter.<status>`, `agents.status-filter.clear-empty`, `agents.status-filter.clear-search`.
  - New Agent sheet: `startAgent.agent`, `start-workspace-picker`, `new-workspace`, `startAgent.worktreeBranch`, `startAgent.regenerateBranch`, `startAgent.preset`.
  - Remote Directory Browser opened from New Agent's Browse action.
- **Observable pass criteria**: Rows reflect live Agent statuses (Blocked, Working, Done, Idle); search and status filters narrow rows accurately and clear cleanly; New Agent launches a real Agent and transitions directly to its detail screen; a Workspace page lists the main checkout and each worktree at the same level, Agents before terminals, and keeps its folds, groups, and selection after a relaunch.
- **Screenshot targets**: Populated Agents list (pull slightly to verify large title + search field when testing header), filtered empty state, Workspace page with a worktree, folded group, New Agent sheet, Demo Mode banner. `--demo-screenshots --demo-workspaces` stages repositories, worktrees, and terminals.

## 3. Agent Detail, Chat, and Composer

- **Source files**: `Sources/Heeler/Console/AgentDetailView.swift`, `Sources/Heeler/Console/AgentDetailHeader.swift`, `Sources/Heeler/Console/AgentDetailStatusChrome.swift`, `Sources/Heeler/Console/AgentChatSurfaceView.swift`, `Sources/Heeler/Console/AgentComposerView.swift`, `Sources/Heeler/Console/AgentTerminalView.swift`, `Sources/Heeler/Chat/Timeline/ChatTimelineView.swift`, `Sources/Heeler/Chat/Timeline/ChatRowView.swift`, `Sources/Heeler/Chat/Artifacts/ChatArtifactsView.swift`, `Sources/Heeler/Chat/Artifacts/ChatFloatingArtifactsControl.swift`, `Sources/Heeler/Chat/BackgroundWork/ChatBackgroundWorkStrip.swift`, `Sources/Heeler/Chat/BackgroundWork/ChatBackgroundWorkSheet.swift`, `Sources/Heeler/Chat/Blocked/BlockedCardView.swift`, `Sources/Heeler/Chat/Swarm/ChatSwarmPanelHost.swift`, `Sources/Heeler/Chat/Swarm/ChatSwarmPanel.swift`, `Sources/Heeler/Chat/Swarm/ChatSwarmLineRow.swift`
- **Entry path**: Tap any Agent row in the `Agents` tab (or launch with `--demo-screenshots --demo-chat` / `--demo-pi-chat`).
- **Key interactions & selectors**:
  - Header & status chrome: `agent-header-model`, `agent-header-status`, `agent-status-permission`, `agent-status-git`.
  - Surface states: `chat.empty`, `chat.awaitingHost`, `chat.disconnected`, `chat.departed`.
  - Composer controls: `composer.voice`, `composer.commandMode`, `composer.commandPrefix`, `composer.notice`, `composer.sendAnyway`, `composer.stop-notice`, `composer.stop-left-running`.
  - Chat overlays: floating artifacts (`chat.artifacts-button`, `chat.artifacts.list`, `chat.artifacts.filter-segmented`, `chat.artifacts.close`), background work strip (`chat.background-work`, `chat.background-work.summary`, `chat.background-work.sheet`), steps strip (`chat.steps`, `chat.steps.fold`), blocked approval/question cards.
  - Surface toggle between Chat and live Ghostty terminal (`AgentTerminalView`), plus Direct Input mode.
- **Observable pass criteria**: Switching between Chat and Terminal never mounts both surfaces simultaneously; composer input sends or queues cleanly without overlapping keyboard chrome; blocked approval cards and background-work strips render with legible contrast and complete dismissal.
- **Screenshot targets**: Chat timeline with markdown/code blocks, Composer with keyboard visible, Blocked card, Artifacts sheet, Terminal surface.

## 4. Changes and Diffs

- **Source files**: `Sources/Heeler/Changes/ChangesView.swift`, `Sources/Heeler/Changes/FileDiffView.swift`, `Sources/Heeler/Changes/FileDiffSideBySideRow.swift`, `Sources/Heeler/Changes/ChangesBadge.swift`, `Sources/Heeler/Changes/CommitHistoryViews.swift`, `Sources/Heeler/Changes/CommitDetailView.swift`, `Sources/Heeler/Changes/TideGitPrompt.swift`
- **Entry path**: Inside an Agent detail screen, tap the git status / Changes control (`agent-status-git` or header Changes button).
- **Key interactions & selectors**: File list rows, commit history navigation, file diff viewer (`file-diff-scroll`, `diff-layout-picker`, `file-diff-line-<id>`), unified vs side-by-side layout toggle (on wide screens).
- **Observable pass criteria**: Staged, unstaged, and untracked files match `git status` on the Host; diff hunks render additions and deletions with intact line numbers and horizontal scroll; switching between Changes and Chat/Terminal restores navigation chrome cleanly.
- **Screenshot targets**: Changes file list with diff badge counts, single-file unified diff, iPad side-by-side diff, Commit detail view.

## 5. Terminals Tab and Shell Terminal

- **Source files**: `Sources/Heeler/Console/TerminalListView.swift`, `Sources/Heeler/Console/NewTerminalView.swift`, `Sources/Heeler/Console/ShellTerminalView.swift`, `Sources/Heeler/Console/WorkspaceTerminalDetailView.swift`, `Sources/Heeler/Terminal/TerminalScreenView.swift`, `Sources/Heeler/Terminal/TerminalKeyboard.swift`, `Sources/Heeler/Terminal/TerminalKeysKeyboard.swift`
- **Entry path**: `Terminals` tab on iPhone (or Terminals list in iPad sidebar), or Open Terminal from an Agent detail.
- **Key interactions & selectors**: Switch By Workspace, By Host, and By Group presentation, search shells, workspace rename (`terminals.renameWorkspace.<id>`), host issues corner badge (`terminals.hostIssues.badge`), open a shell pane and type with system or custom terminal keys keyboard (`TerminalKeysKeyboard`). By Group shows the Workspace groups as blocks that fold on their own.
- **Observable pass criteria**: Shell panes group under their workspace or host, new terminal creation opens the live Ghostty screen immediately, custom terminal keys (Ctrl, Esc, arrows, Tab) deliver input cleanly, and closing a terminal updates the list without leaving stale selection.
- **Screenshot targets**: Terminals list (By Workspace / By Host / By Group), active Shell Terminal with terminal key bar visible.

## 6. Resume Conversation

- **Source files**: `Sources/Heeler/Resume/ResumeConversationView.swift`, `Sources/Heeler/Resume/ResumeConversationPreview.swift`
- **Entry path**: `Agents` tab toolbar or empty-state `Resume` button, or from What's New Resume action.
- **Key interactions & selectors**: Host switcher in navigation bar (`resume.host`), program filter chips (Claude Code, Codex, Antigravity, etc.), conversation search bar (`Search Conversations`), tap a conversation to open `ResumeConversationPreview`, tap `resume.start` to launch.
- **Observable pass criteria**: Lists conversations only from the selected connected Host (run `store-shots.py private` on the rig so personal transcripts never leak); preview renders conversation history; tapping `resume.start` dismisses the sheet and opens the resumed Agent.
- **Screenshot targets**: Resume list with program filters, Conversation preview sheet before tapping Resume.

## 7. GitHub Tab

- **Source files**: `Sources/Heeler/GitHub/GitHubTabView.swift`, `Sources/Heeler/GitHub/GitHubItemScreen.swift`, `Sources/Heeler/GitHub/GitHubFilterBar.swift`, `Sources/Heeler/GitHub/GitHubItemRow.swift`, `Sources/Heeler/GitHub/GitHubSendSheet.swift`, `Sources/Heeler/GitHub/GitHubWriteSheet.swift`
- **Entry path**: Enable GitHub in Settings (`settings.github`), then open the `GitHub` tab.
- **Key interactions & selectors**: Pull Requests vs Issues segment, host selector menu in top-right toolbar, filter chips and filter entry sheet, tap an item to open `GitHubItemScreen`, open Send to Agent (`GitHubSendSheet`) or comment/write sheet (`GitHubWriteSheet`).
- **Observable pass criteria**: Reads PRs and issues through `gh` on the selected macOS/Linux Host; offline or missing-`gh` states render clear actionable notices rather than infinite spinners; toggling `settings.github` off hides the tab cleanly.
- **Screenshot targets**: GitHub PR/Issue list with status subtitle, GitHub item detail screen, Send-to-Agent sheet.

## 8. Usage Tab

- **Source files**: `Sources/Heeler/Usage/AgentUsageTab.swift`, `Sources/Heeler/Usage/AgentUsageDashboard.swift`, `Sources/Heeler/Usage/AgentUsageLimitsView.swift`, `Sources/Heeler/Usage/AgentUsageCharts.swift`, `Sources/Heeler/Usage/AgentUsageSection.swift`, `Sources/Heeler/Usage/AgentUsageSheets.swift`
- **Entry path**: Enable Usage in Settings (`settings.usage`), open the `Usage` tab, or tap Usage from a Host detail page (`usage.open`).
- **Key interactions & selectors**: Scope menu (`Usage scope` — All Hosts vs individual Host), metric toggle (cost vs tokens), reset day indicator (`usage.hero.resetDay`), per-program limits rows (`usage.<program>-limits`).
- **Observable pass criteria**: Switching host scope updates totals and charts without double-counting shared-home rigs (select a single Host when verifying on store-shots); loading, partial, and offline host states show clear labels.
- **Screenshot targets**: Usage dashboard (single host scope), Usage charts & daily breakdown, Program limits section.

## 9. Hosts, Host Setup, and Onboarding

- **Source files**: `Sources/Heeler/Hosts/HostListView.swift`, `Sources/Heeler/Hosts/HostMachineDetailView.swift`, `Sources/Heeler/Hosts/NewHostWizardView.swift`, `Sources/Heeler/Hosts/HostOnboardingView.swift`, `Sources/Heeler/Hosts/HostSetupGuideView.swift`, `Sources/Heeler/Hosts/HostHelperSheet.swift`, `Sources/Heeler/Hosts/HeelerPluginViews.swift`, `Sources/Heeler/Pairing/PairingScanView.swift`
- **Entry path**: `Hosts` tab (or Hosts sheet on iPad), or Add Manually / Scan to Pair from no-hosts empty state.
- **Key interactions & selectors**:
  - Host list: `hosts.list.row.<name>`, `hosts.settings` (when Settings is nested under Hosts).
  - New Host Wizard: `hosts.wizard.address`, `hosts.wizard.user`, `hosts.wizard.name`, `hosts.wizard.fingerprint`, `hosts.wizard.primary`, `hosts.wizard.secondary`, failure details (`hosts.wizard.failure`, `hosts.wizard.failure.toggleDetails`, `hosts.wizard.failure.copyDeviceKey`, `hosts.wizard.failure.switchToPassword`).
  - Host detail: server toggles `hosts.host.server.<name>` (use `press X Y 0.15` in Simulator), server page `hosts.host.serverPage.<name>`, `hosts.host.scanAgain`, `hosts.host.addByName`, `hosts.host.copyDeviceKey`, `hosts.host.remove`.
  - Onboarding & helper: `hosts.detail.serverKind`, `hosts.detail.syncIssue`, `hosts.detail.plugin.version`, `hosts.detail.hostHelper`, `hosts.helper.install`, `hosts.helper.status`.
  - Setup guide: `setupGuide.backendPicker`, `setupGuide.platformPicker`.
- **Observable pass criteria**: Wizard validates SSH connectivity, TOFU fingerprint confirmation, and server discovery (Herdr TUI, herdr-core, Tmux, Rex); host status badges and latency update on connect/disconnect; removing a host cleans its list entry and active connections.
- **Screenshot targets**: Hosts list with connected/problem states (`--demo-host-problems`), Host detail Servers section, New Host Wizard, Setup Guide.

## 10. Host Files and Port Preview

- **Source files**: `Sources/Heeler/HostFiles/HostFilesView.swift`, `Sources/Heeler/HostFiles/HostFilePreviewView.swift`, `Sources/Heeler/HostFiles/HostFileViewers.swift`, `Sources/Heeler/PortPreview/PortsListView.swift`, `Sources/Heeler/PortPreview/PortPreviewView.swift`
- **Entry path**: From an Agent detail screen's toolbar/menu, open Files (`HostFilesView`) or Ports (`PortsListView`).
- **Key interactions & selectors**:
  - Host Files: `host-files-folder`, `host-files-row-<name>`, `host-files-options`, `host-files-close`, `host-files-try-again`, preview controls (`host-files-markdown`, `host-files-text-portion`, `host-files-preview-share`, `host-files-preview-done`).
  - Port Preview: `ports-list`, `ports-row-<port>`, `ports-field`, `ports-open`, `ports-refresh`, `ports-close`, preview controls (`port-preview-page`, `port-preview-address`, `port-preview-retry`, `port-preview-show-ports`, `port-preview-close`).
- **Observable pass criteria**: Directory navigation lists remote entries and renders text/markdown/media previews; Port Preview forwards and renders the host's local port or shows an actionable retry banner on failure.
- **Screenshot targets**: Host Files directory browser, Markdown/text file preview, Ports list, active Port Preview web view.

## 11. Settings

- **Source files**: `Sources/Heeler/Settings/SettingsView.swift`, `Sources/Heeler/Settings/AppearanceSettingsView.swift`, `Sources/Heeler/Settings/AgentListFieldsSettingsView.swift`, `Sources/Heeler/Settings/AgentsAndAccountsSettingsView.swift`, `Sources/Heeler/Settings/AgentUsageSettingsView.swift`, `Sources/Heeler/Settings/NotificationSettingsView.swift`, `Sources/Heeler/Settings/OverlayNetworksSettingsView.swift`, `Sources/Heeler/Settings/SSHIdentitySettingsView.swift`, `Sources/Heeler/Settings/DiagnosticsSettingsView.swift`, `Sources/Heeler/Settings/VoiceInputSettingsView.swift`, `Sources/Heeler/Settings/AcknowledgementsView.swift`
- **Entry path**: `Settings` tab on iPhone, gear button `hosts.settings` inside `Hosts` when both GitHub and Usage are enabled, or Settings button/sheet on iPad.
- **Key interactions & selectors**:
  - `settings.agentList.fields`, `settings.agentsAndAccounts`, `settings.language`, `settings.voiceInput`, `settings.usage`, `settings.github`, `settings.overlayNetworks`, `settings.sshIdentity`, `settings.diagnostics`, `settings.about.setupGuide`, `settings.about.acknowledgements`, `settings.whatsNew`.
  - SSH Identity: `sshIdentity.copyPublicKey`, `sshIdentity.addProfile`.
- **Observable pass criteria**: Every `NavigationLink` pushes its concrete destination view (for example `AcknowledgementsView`, `HostSetupGuideView`, `DiagnosticsSettingsView`); toggles for Usage and GitHub immediately update tab bar visibility; theme/font changes apply to terminal and app surfaces.
- **Screenshot targets**: Settings root form, Appearance & terminal theme picker, Agent List Fields preview, SSH Identity, Diagnostics.

## 12. What's New

- **Source files**: `Sources/Heeler/WhatsNew/WhatsNewSheet.swift`, `Sources/Heeler/WhatsNew/WhatsNewView.swift`, `Sources/Heeler/WhatsNew/WhatsNewMediaView.swift`, `Sources/Heeler/WhatsNew/WhatsNewChatResumeTip.swift`, `Sources/Heeler/Console/ConsoleWhatsNew.swift`
- **Entry path**: Presented automatically on launch when unseen relevant highlights exist, or manually via Settings › What's New (`settings.whatsNew`). Reset keys `whats-new.seen`, `whats-new.last-prompt`, and `whats-new.chat-resume-tip-done` in app preferences to replay the launch sheet.
- **Key interactions & selectors**: Horizontal paging across highlight pages, page dots, primary action button (routes into the target feature or opens documentation), close button (`Close`), and detail view from Settings › What's New.
- **Observable pass criteria**: Highlight videos play smoothly (or show their poster under Reduce Motion) with no blank frames; action buttons navigate to the expected route and dismiss the sheet cleanly; seen state persists across relaunch.
- **Screenshot targets**: Launch What's New sheet page(s), Settings › What's New list, single highlight detail screen.
