# Changelog

All notable changes to Heeler are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Entries reference the pull request that made the change.

## [Unreleased]

### Added

- Use a Rex server over Tailscale without an SSH login. In **Hosts**, tap **+**, then **Rex by Tailscale**, sign in and tap your Rex, or scan the code from `rex server tailscale pair`. On macOS and Linux everything works as it does over SSH, including **Chat**, files, GitHub, **Usage** and notifications; the Host needs `sshd`, `ssh-keygen` and `perl`, but its SSH service can stay off. On Windows you get terminals, Agent status and **New Agent**. (#1460; PR #1480)
- Take back closing an Agent. Closing an idle Agent whose conversation can be resumed shows **Undo** for five seconds, with **Mark Done** to file the conversation as finished, unless closing it would close its Workspace too. In **Resume Conversation**, **Sort and Filter** orders the list by **Last Active**, title, directory or Agent and hides the ones marked **Done**. (#1036; PR #1196, PR #1474)
- Write a shell command in a **Composer** before it runs. In a terminal, open **More** and choose **Use Composer** for a field that takes several lines, **Voice Input** and **Send To**; **Use Direct Input** goes back to typing straight into the terminal, which stays the default. (#1441; PR #1442)
- Read LaTeX math in **Chat** as equations instead of its source. Wide ones scroll sideways, **Select Text** copies the LaTeX, and prices, shell variables and code stay as text. (#1430; PR #1459)
- Reply to a **Done** notification from the notification itself. Touch and hold it, tap **Reply** and type; Heeler opens that Agent with your text waiting in its message field, and nothing is sent until you send it. (PR #1366)
- Keep helper Workspaces with the one that started them. In **By Group** they join their lead's group, and in **By Workspace** they stay right after it. Whatever starts a helper has to name its lead: the `heeler_lead` token on Herdr TUI, the `@heeler-lead` option on tmux, or a `heeler-lead=<id>` label on Rex. (#1332, #1452; PR #1457, PR #1475)
- Limit a **Launch Preset** to one Host, so it shows in **New Agent** only there. Presets you already have stay on **All Hosts**. (#1361; PR #1363)
- Answer a question, a Bash permission or a plan from Claude Code in **Chat** on Herdr TUI Hosts when the terminal screen shows nothing Chat can read, as in a narrow pane or while herdr reports the Agent Working. (PR #1420)
- Answer Pi and Oh My Pi questions in **Chat** on macOS and Linux Herdr TUI Hosts when the screen does not show them in full, and see the Agent as Blocked in **Agents** while one is open. Needs Heeler's extension from Host Helper 0.5.33 and a restart of the Agent. (#1443; PR #1448)
- See Vercel Token Pass limits in **Usage**. They are off until you turn them on for a Host with a `vercel-limits.json` file, and need Vercel's `fx` CLI signed in there, with Host Helper 0.5.33 or plugin 0.17.0. (#1483; PR #1484)
- Use **Chat** with Grok Build 2.0, the version Grok Build now updates to. Chat showed **Conversation Not Found** or an old copy of the conversation, and could not answer its prompts. Its conversations now open in Chat, in **Side Chat** and in **Resume** next to 1.x ones, and you can answer its command, edit and subagent prompts and any question with one answer. A question with several answers, or several questions in one card, still needs its keys. On macOS and Linux the Host needs `sqlite3` or `python3`. Its status on Herdr Core, tmux and Rex Hosts needs Host Helper 0.5.30, which Heeler offers as an update. (PR #1454)
- Browse one Workspace at a time in **Agents** and **Terminals** with the new **By Group** view. A rail on the left lists your Workspaces by Host, each with its repository's icon and a ring for its status. Tap one to see its Agents and terminals together, under the main checkout and each worktree, or pull the page past its end to reach the next. Swipe right to show the names. Drag one icon onto another, or tap **New Group**, to keep Workspaces together in a group that folds and can be renamed, edited and deleted. **Choose Icon…** picks another image for a repository. The other views stay as they were. (PR #1258, PR #1355, PR #1451)
- Use **Chat** with Codex, Antigravity CLI, OpenCode and Droid on native Windows Hosts running Herdr Core or Rex, and with OpenCode and Droid on Herdr TUI there. Codex on Herdr Core and Rex has to be started with `--no-daemon`, as on macOS and Linux. On Herdr Core, Droid's status in **Agents** stays **Unknown**, and so does that of an Antigravity CLI you start yourself without `AGY_CLI_OSC7501` set to `on`; Chat works with both. (PR #1449, PR #1450)
- Switch **Model** and **Effort** for Pi and Oh My Pi, and answer Pi's question card, from **Chat** on native Windows Hosts. (PR #1449)

### Changed

- Select a word or a whole link in a terminal with one long press. A **Select** menu used to come first. (PR #1472)
- Sign in to Tailscale without leaving Heeler. The page closes by itself once the network is online, and Hosts that were waiting for the sign-in reconnect on their own. (PR #1480)
- Open a long **Chat** sooner on Rex over Tailscale, and follow one without downloading the screenshots in it. (PR #1480)
- Pair a Herdr TUI Host from the setup guide with `npx -y heeler-pair@latest`, as on the other Hosts, without installing the plugin first.
- See DeepSeek Harness by name in **Agents** and notifications instead of `dsh-tui`. (PR #1487)
- See the rings, dots and progress bars of working Agents in orange in light mode, where they looked brown. (PR #1462)
- Open long conversations in **Chat** sooner, and scroll back through them faster. The Host does far less work for a Claude Code or Codex conversation above about 1 MB, and Grok Build, Pi, Oh My Pi and Droid conversations take fewer round trips: a long one opens about 2.5 times faster on a slow connection. (PR #1393, PR #1423)
- Have every Claude Code Chat on a Herdr TUI Host ready sooner after connecting. Heeler reads them side by side instead of one after another: with ten Agents on a 100 ms connection that takes about 6 seconds instead of 29. (PR #1417)
- See the later lines of a streamed reply sooner in an open **Chat**, by about 0.7 seconds a line on a 150 ms connection. (PR #1390)
- Open large folders, and open or save large files, faster in **Files**. On a slow connection a folder of 1,000 items opens about 3 times faster and one of 10,000 about 12 times, where it could time out before, and a 10 MB file takes about half the time. Picking a folder for **New Agent** gets the same. (PR #1414, PR #1415)
- Fill the cards in **Overview** together on Herdr TUI Hosts instead of one after another. (PR #1402)
- Load **Resume Conversation** and **Show More** up to 8 times faster on Hosts with many conversations, and list skills faster on Hosts with several dozen. (PR #1418, PR #1419, PR #1422)
- Open a tmux Pane that has a long history sooner. (PR #1394)
- Use less processor time and battery while Agents work. Animated terminal titles no longer rebuild the lists on Herdr Core and Rex Hosts, and long conversations, wide Grok Build panes and large terminal screens cause fewer hitches. (PR #1395, PR #1396, PR #1399, PR #1400, PR #1403, PR #1404)

### Fixed

- Stop the app from crashing when you tap a Workspace icon in **By Group**. (#1463; PR #1466)
- Stop the app from crashing when you go back from an Agent to the list on iPhone, and when new messages arrive while you scroll a **Chat**. (PR #1479)
- Keep **Agents** and **Terminals** from stalling on iPhone while you scroll a list about one screen long. (#1392; PR #1470)
- Reconnect a Host that uses Tailscale inside Heeler after the device moves between Wi-Fi and cellular. It stayed offline until Heeler was restarted. (PR #1480)
- Open a saved conversation in **By Group** while its Host is not connected. Tapping it did nothing. (PR #1480)
- Fill the device's width with a tmux Pane from a split window while a desktop terminal is attached to the same session. It kept its narrow share of the desktop's width. The desktop gets its size back when you leave the Pane. (#1467; PR #1468)
- Open an OpenCode conversation in **Chat** when you start the Agent from **New Agent** on a Rex Host, and keep it on a tmux Host after Heeler restarts. Both showed **Can't Tell the Conversation**. Restart Agents that were started before this update. (PR #1481)
- Open the **Chat** of a Claude Code Agent on a Herdr TUI Host that runs with its own config folder, as from a **Launch Preset**. It said **Conversation Not Found** unless that folder was one of the Host's Accounts. (#1437; PR #1439)
- Send a message with images from the Agent's terminal view right after **New Agent**. Herdr rejected it with "is not an active named agent". (#1435; PR #1440)
- Jump to the first message by holding the up arrow in **Chat**. From the latest message it went straight back to the end. (PR #1432)
- Keep an Oh My Pi reply in view when a todo reminder makes it go on. The full reply was folded away under **Worked for**. (#1453; PR #1456)
- Keep **Stop** in **Chat** from closing a side question's card in the terminal while the turn runs on. Stop the question in **Side Chat** instead. Grok Build side questions that contain `/goal` or `/btw` are refused, since it would run them as commands. (PR #1425)
- List Claude Code under **Agents** when it was started by its versioned path, such as `~/.local/share/claude/versions/2.1.353`. It showed under **Terminals**. Herdr Core and tmux Hosts need Host Helper 0.5.33 for its notifications. (#1489; PR #1490)
- Show Claude Code and Codex limits in **Usage** when they are installed in `~/.local/bin` and the Host's `PATH` leaves it out, as on Herdr Core Hosts started without your shell's `PATH`. Needs Host Helper 0.5.33 or plugin 0.17.0. (PR #1491)
- Stop a **Usage** refresh from opening a Google sign-in page in the browser of a Linux Host with Antigravity CLI. A signed-out Host now says so within seconds. Needs Host Helper 0.5.33 or plugin 0.17.0. (#1358; PR #1469)
- Suggest the config folder of a running Claude Code or Codex as an Account on Linux Herdr TUI Hosts, as on macOS. Needs plugin 0.17.0. (#1436; PR #1438)
- Connect to tailcat tunnels started with `tailcat serve --hybrid`. (PR #1472)
- Draw **Attach Links** and **Fill Password** in glass on light terminal themes, where they were gray and looked disabled. (PR #1471)
- Stop showing a message with a photo twice in **Chat** with Claude Code 2.1.358. It was sent once, but a copy stayed at the bottom with "Sent. It hasn't appeared in the conversation yet." (PR #1465)
- Show the background session a Claude Code terminal has open, such as one picked with `/resume`, in **Chat**, and send messages to it. Chat could stay on **No Messages Yet** while the terminal showed a full conversation. When several terminals each show one and Chat can't tell them apart, it asks you to **Choose a Conversation**. (PR #1455)
- Keep a Claude Code conversation on screen in **Chat** after you press `←` in the terminal, which moves it to the background. Chat went to an empty **No Messages Yet** until the next message, even once `Esc` had brought the conversation back. (PR #1458)
- Show the pin of a pinned Workspace in **By Group** while the rail is collapsed. Pinning one there looked as if it did nothing. (PR #1464)
- Go back from an Agent to the list on iPhone without a flash of **No Agent Selected**, and see the row you came from marked the same way in every view. (PR #1461)
- Fade the top of **Chat** into the theme's background when the title is folded away, instead of a pale band behind the status bar, and draw the tab on the right edge in glass on light themes, where it was a gray slab. (PR #1461)
- Keep the app from freezing for several seconds when you open the first diff in **Changes** after a launch. (PR #1405)
- Send attached images along with a message to another Agent. **Send To** left them out. With **Command Mode** on, a shell command now stays with the Agent on screen instead of going to the recipient, and text you type while a message is on its way is no longer erased when it arrives. (PR #1416)
- Keep Claude Code's question card in **Chat** while herdr reports the Agent Working, so you can still answer it. (#1406; PR #1407)
- Show a Claude Code question in **Chat** as it was asked. A long path in it got a stray space where the terminal wrapped it, and tapping it said the file was no longer on the Host. (#1408; PR #1409)
- Send to Pi from **Chat** when footer and editor plugins such as `pi-powerline-footer`, `pi-claude-code-ui` and `pi-cc-extensions` change its input box. Chat held the message although the box was empty. (#1389; PR #1391)
- Show the messages from before a rewind in a Codex conversation you rewound. (PR #1416)
- Open long Devin CLI sessions in **Chat** again. From about 1,500 messages, on a Mac or a recent Linux, Chat showed none and said to check that Python 3 can read Devin's session database. (PR #1397)
- Keep a message to OpenCode from staying on "Sending…" after it arrived, and follow `/undo` in OpenCode 1.x. (PR #1449)
- Answer OpenCode and Amp cards in **Chat** on Rex Hosts. They always said "This prompt changed". (PR #1449)
- Stop at the messages you sent with **Earlier message** and **Newer message** in the terminal of OpenCode and Agents like it. Only messages of about eight characters or more, sent from this device since you opened the terminal, count. (PR #1416)
- Message Droid from **Chat** while one background process runs, which Chat refused, and answer Droid 1.42's questions. A background command that ends without an exit code now reads **Exit code unavailable** instead of **Done**. (PR #1450)
- Fix **Chat** on native Windows Hosts: `C:\...` paths in replies are links, image thumbnails load, a new Claude Code session reads **No Messages Yet** instead of **Conversation Not Found**, its PowerShell permission prompts show as command cards, and messages to Agents on Rex no longer time out. Agents there show the program's name instead of "Windows PowerShell" or a path. (PR #1449)
- Show Pi's status on native Windows Herdr Core Hosts instead of **Unknown**. If an earlier version of Heeler added `heeler-session.js` there, delete it, restart the Agent and add it again. (PR #1449)
- Keep **Undo** for a plugin or hook you installed from the app after Heeler restarts, on Rex, tmux and Herdr TUI Hosts. (PR #1449)
- Get notifications for an Agent that has just started in a tmux Pane on a busy Host. Host Helper could fail to recognize it and then sent none. Needs Host Helper 0.5.29, which Heeler offers as an update. (PR #1386)
- Price `claude-opus-5-6` and `claude-sonnet-5-6` in **Usage**, which showed them as **Unpriced**; their Fast mode stays unpriced for now. A message in a copied or resumed conversation is no longer counted twice, and a refresh takes the Host less work (price table 2026-12-25, in plugin 0.16.1 and Host Helper 0.5.29). (PR #1371, PR #1424)

## [0.1.30]

### Added

- Create a folder on the Host while picking a directory in **New Agent** or **New Terminal**. **New Folder** in the directory browser asks for a name, creates the folder and opens it, ready to select. The Host needs SFTP. (#1360; PR #1364)
- Answer Claude Code's timed permission prompts from **Chat** on a Rex Host. In auto mode Claude Code asks before a command it could not check and blocks it by itself after two minutes, and Chat only said "Waiting for Input" and sent you to the terminal. The card now shows the reason and takes **Yes** or **No**, with a note if you like. A countdown to the automatic block stays in view, also on the minimized card and on Herdr TUI Hosts, and a notice says when Claude Code blocked the request because no one answered. A long command on a permission card folds to six lines, with **Show all** for the rest. (PR #1377)
- See an Antigravity CLI **Swarm** in **Chat** as tasks and reports instead of a sheet of raw board posts. A line above the message field names the goal, how many tasks are done and what a member is doing now, and becomes a round **Swarm** button when there is nothing new. Tapping it opens a panel over the conversation that grows to full screen in place: **Tasks** lists each round with its tasks and their reports, and **Messages** holds the board, filtered by member. Every member has a page with its whole conversation; a message you write there is passed on by the Agent and stays marked until it is, and a member's request for permission shows as a card you can answer. Chat itself keeps one row for the tasks started and one for the round's result, and iPad shows tasks and details side by side in full screen. (PR #1356)
- Close **Overview** by pulling the page down, and swipe left or right to move between **All**, **Agents** and **Terminals**. Tapping a card zooms its thumbnail into the Agent or Terminal, where Overview used to slide away and the list showed for a moment first. On iPhone, going back from there returns to **Overview** at the page and scroll position you left, with a back swipe that follows your finger; closing **Overview** then shows the list. (PR #1357)
- Grow **Side Chat** to full screen, dictate a side question, and attach photos or files to it. The new **Full Screen** button in the panel's title row enlarges the panel in place with the keyboard left as it was, and pulling down from anywhere in full screen folds it back to its icon. The microphone and **Add** work as in the Composer but keep their own draft, so the message you are writing to the Agent stays untouched. The panel is now only as tall as its content, a question that a long answer scrolls away moves into the title row, where a tap brings it back, tapping the title row folds the panel, and opening **Side Chat** no longer raises the keyboard. (PR #1347)
- Message another Agent on the same Host from the **Composer**. **Send To** picks an Agent and sends your next message to it, and typing `@` lists the Host's Agents and inserts the Pane ID you pick. Between Claude Code Agents (2.1.224 or later, with `python3` on the Host) the message goes through Claude Code's own messaging between sessions; every other Agent gets your text with a `(from <Pane ID> to <Pane ID>)` line at the end. The receiving Chat shows it as "Message from `@name`", and a message Claude Code holds for approval shows in the sender's Chat with **Open terminal**. Move or hide **Send To** in **Settings › Composer Buttons**. (#889; PR #1302)
- Open **Overview** from the **Agents** and **Terminals** pages to see the cards of everything that list shows, across Hosts. Pick **All**, **Agents** or **Terminals** at the top; it opens on the page you came from and follows that page's filters and search. **Overview** in the **More** menu of an Agent, Chat or Shell Terminal gets the same picker and still shows only that Workspace. **Terminals** also gets **All Terminals**, one list of shells with each Workspace on its second line, beside **By Host** and **By Workspace**. (#1330; PR #1335)
- Pin a single Terminal: touch and hold it in **Terminals** and choose **Pin Terminal**. A pinned shell shows a pin and leads its Workspace card, which moves up below any pinned Workspaces, and the pin stays when an Agent starts or exits in that pane. Pin items now say what they pin: **Pin Agent** on Agent rows and in the Agent switcher, **Pin Workspace** on a Workspace header's swipe. A Terminal's menu no longer has **New Terminal Here**; **New Terminal** on the Workspace card and the **+** button remain. (#1331; PR #1334)
- Use **Chat** with an OpenCode that runs under another name or with its own database (`OPENCODE_DB`) on a Herdr TUI Host. Have its launcher report the pane tokens `heeler_opencode_agent`, `heeler_opencode_session` and `heeler_opencode_db` with `herdr pane report-metadata`; Heeler then treats that Agent as OpenCode under its own name, reads the database it names, and pastes your messages in after checking that the same Agent is still there and the shell is not in the foreground. **Resume Conversation** still lists only the default database. (#1253; PR #1265)

### Changed

- Pick who gets your next message from a sheet, or a popover on iPad. **Send To** used to open a menu of full Pane IDs, and the recipient and result took extra rows that pushed the conversation up. The sheet shows each Agent with its status and Workspace, with search once there are more than five, and dims an Agent that can't take a message with the reason. The recipient and the result now take the status row's place above the message field, with an X, and "Sent to" goes away by itself. A message Claude Code holds for approval offers **Open**, which switches to the Agent holding it. The `@`, command and Skill lists cover the conversation instead of moving it, and an `@` mention shows the Agent's name and deletes as one piece. (#1372; PR #1373, PR #1387)
- Use less battery while an Agent works. The Working orb and the small turning arcs in **Chat**, **Side Chat** and the terminal no longer make the app redraw many times a second for as long as the screen is open. (PR #1376)
- See what a file path in **Links** points to before you open it. Each path under **File Links** shows an icon for its kind, its folder and when it last changed, and pieces of wrapped paths that name no file on the Host are no longer listed. (#1368; PR #1369)
- Photos, videos and files you attach upload to the Host faster, most of all on a fast local network. Screenshots and other images without transparency are now sent as JPEG, so they are also smaller; images with transparency stay PNG. (PR #1348)

### Fixed

- Open an image an Agent names in **Chat** without its full path, such as `setup.png` or `./setup.png`, when the file is not in the Agent's own directory. Chat said the image was no longer on the Host. It now also looks in the folders the conversation names, lets you choose when several files have that name, and lists the folders it checked when none does. A name shortened with "…" is no longer a link. (#1368; PR #1369)
- Show Claude Code's folder trust question as a card with its answers in **Chat**. Claude Code 2.1.358 asks "Trust this folder?" or "Trust this repository?", and Chat only offered keys. (PR #1388)
- Show the whole card for a Claude Code permission prompt taller than its terminal on Rex and Herdr TUI Hosts. When two or more rows had scrolled off the top, **Chat** showed the bottom of the prompt without its title or command. (PR #1388)
- Label a call Claude Code blocked by itself **Blocked by Claude** in **Chat**. It read "Declined", as if you had turned it down. (PR #1388)
- Send the right pane in `@` mentions and in the "(from … to …)" line on Rex Hosts. The receiving Agent got an ID that `rex capture -b` could not find. **Send To** also says why an Agent's terminal refused a message instead of "Refusal error 1". (PR #1387)
- Keep the conversation in **Chat** from jumping for a moment when the keyboard opens or closes. (PR #1387)
- On a folded iPhone Duo, keep a picture's zoom while you drag it. Dragging a zoomed picture up put it back to its original size, in **Chat** and in **Files**. Folding or unfolding the phone keeps the zoom too, and a zoomed wide picture no longer scrolls through empty space. (PR #1375)
- Stop the row of screenshots in the **Swarm** panel from bouncing without end once you scroll to its last picture. (PR #1370)
- Start **New Agent** in the folder of the Workspace you picked on a Herdr TUI Host. The Agent started in the folder of whichever pane had focus there. The form now shows the folder. (#1362; PR #1365)
- Show the folder **New Terminal** will open in. On Herdr TUI and Rex Hosts the form could name one folder and open the shell in another; Herdr Core and tmux Hosts showed only the Workspace name. (PR #1367)
- Keep a message you send in **Chat** from jumping. The bubble dropped when the "Sending…" line under it disappeared, and every row jumped up when "Working for" appeared. A sending message is now dimmed with a small mark beside it, and the rows slide up as the turn starts. (PR #1352)
- Show an Agent's screen at a readable size on its **Overview** card when the Agent runs in a wide pane, such as a desktop terminal about 190 columns across. The screen sat in the top third of the card; it now zooms to fill the card's height and is cut off on the right. (PR #1354)
- On iPhone in landscape, keep the message field and **Send** above the keyboard in **Chat** and **Side Chat**. The keyboard covered both. Only one row fits there, so the **Side Chat**, **Swarm** and jump buttons come back when the keyboard goes down. (PR #1356)
- Keep text in the **Side Chat** panel still while the panel grows or shrinks, and show the whole line the caret is on after the message field changes size with a draft longer than the field. (PR #1356)
- Open a **Chat** that already has messages without a **No Messages Yet** notice first. On Rex, tmux and Herdr Core Hosts, and with Droid and Devin, the notice showed over the saved messages until the first check of the Agent answered, and the conversation jumped as it came and went. (PR #1356)
- Keep an Antigravity CLI Agent on a Rex Host usable after it updates itself. Antigravity CLI 1.6.2 and later rename their running program when they update, so the Agent's status read Unknown, **Chat** showed **Can't Tell the Conversation** and refused to send, and no notifications came. Notifications need Host Helper 0.5.27, which Heeler offers as an update. (PR #1356)
- Open a folder path tapped in **Chat** straight in **Files**. The full-screen file preview slid up first and closed itself before Files appeared. (PR #1341)
- Show Claude Code's question card in **Chat** when its input box holds text you haven't sent. Claude Code 2.1.339 and later hold a question while the box has text, and Chat showed only a waiting row on herdr, or keys alone on Rex, tmux and Herdr Core. The card's options stay off until you send or clear that text in the terminal, which **Open in Terminal** on the card opens; **Stop** still works, and **Send Anyway** now says your message goes out together with the text in the box. (#1338; PR #1339)
- On iPad, keep an Agent's terminal in its window when the Host reconnects while the Agent is open in two windows. The recovery could move the terminal to the window showing **Live in Another Window**, or leave neither window showing it. Applies to Herdr TUI and Rex Hosts. (#1166; PR #1328)

## [0.1.29]

### Added

- Answer Claude Code from **Chat** on a herdr Host without sending keys. Turn on **Claude Code Answers** on the Host's page, which shows the four hooks it adds to Claude Code's `settings.json` before writing them. Questions, including multi-select, several at once and typed answers, **Yes** or **No** on a permission prompt, **No** with a note, both plan approvals and plan feedback then go to Claude Code as data, and its terminal dialog stays usable. Needs plugin 0.16.0 on the Host; right after the update the switch can still ask for it until an Agent's status changes once. "Don't ask again", a note with **Yes**, other plan choices and other Host types still answer with keys. (#1105; PR #1290)
- Answer Antigravity CLI from **Chat** without sending keys. Questions, including multi-select, several at once and typed answers, and **Yes** or **No** on a command, a file create or a file edit go to the local server Antigravity CLI's terminal runs, and the terminal shows "Answered from another device". Without `python3` on the Host, without that server (a plain `agy` on Linux runs none unless started with `--server`), or when Chat can't match exactly one waiting step, Chat answers with keys as before. (#1105; PR #1288)
- Switch an Agent's model and thinking level from **Chat** without sending a message. Turn on the new **Model** and **Effort** buttons in **Settings › Composer Buttons**. Pi and Oh My Pi switch through Heeler's extension and list the models the Host has credentials for; Claude Code, Codex and Antigravity CLI use the switchers Chat already has. A choice made while the Agent works waits until it is idle, and a button that can't switch is dimmed with the reason in its menu. (#889; PR #1303)
- Bookmark a conversation to reopen it later, however old it is. Touch and hold an Agent in **Agents** and choose **Bookmark Conversation**, or swipe a row in **Resume Conversation** and tap **Bookmark**. Bookmarks for the Host you picked stay under **Bookmarked** at the top of **Resume Conversation** after the conversation leaves the 30-day list, and open the same preview. One whose transcript the Host no longer has reads **Transcript is gone from** the Host, with **Remove**. Bookmarks stay on this device. (#1277; PR #1312)
- Pin a Workspace to the top of **Agents** and **Terminals**. Touch and hold or swipe a Workspace header and choose **Pin Workspace**. Pinned Workspaces lead **By Workspace** in Agents and Terminals and each Host in **By Host**, show a pin, and keep their place as sessions open and close and Hosts reconnect; linked Git worktrees share one pin. (PR #1284)
- Ask Grok Build and Oh My Pi about their task from **Chat** with **Side Chat**, as with Antigravity CLI. The question goes as `/btw` and its answer stays in the panel; on Oh My Pi the side panel in the terminal closes by itself, so sending and **Stop** in the main Chat keep working. (PR #1336)
- Copy a code block from **Chat** with one tap. Each code block in a reply has a copy button in its top corner that puts the block's source on the clipboard with its own line breaks and indentation, without the breaks the screen adds when a long line wraps. (#1211; PR #1325)
- Open a folder an Agent names in **Chat**. Tapping a folder path now opens **Files** at that folder, as a file path already opened the file, and a path with a trailing slash, as in "Files are in /path/to/folder/:", is a link too. (#1322; PR #1323)
- Turn off the sound of the in-app Agent banner with **In-App Banner Sound** in **Settings › Notifications**. The banner still shows, and push alerts keep the sound set in iOS Settings. It is on by default. (#1244; PR #1326)
- Send real connection figures in a Diagnostics report. Heeler keeps the last 500 Host round-trip times it measures for the latency label, with no Host name, address or user, and **Export Diagnostics** adds them with their median, p95 and maximum. **Settings › Diagnostics** shows the count under **Latency Samples**, and **Clear Diagnostics** removes them; they are gone when Heeler quits. (#1214, #1215; PR #1261)
- Ask Antigravity CLI about its task from **Chat** without interrupting it. The **Side Chat** button opens a panel where your question goes to Antigravity CLI as `/btw`; it stays out of the conversation, and its answer stays in the panel even after Antigravity CLI drops the side question. Side questions asked in the terminal show there too, marked **Asked in the terminal**, and a `/btw` typed in the Composer points you to **Side Chat**. (PR #1283, PR #1300)
- Answer Codex from **Chat** on a herdr Host without sending keys. Command and file-change approvals, including their "don't ask again" choices, and single questions, by option or with a typed note, go straight to the app server Codex's terminal runs on, and the terminal dialog closes with your answer. Several questions at once, network approvals, `codex --no-daemon`, and any prompt Chat can't match to exactly one request still answer with keys. (#1105; PR #1295)
- Page through Oh My Pi's `ask` forms in **Chat** one question at a time, with **Back**, **Next** and **Submit Answers** at the end, as with a Claude Code question. Dropdowns, text fields and typed answers now go on the card too, and Heeler's extension on the Host hands every answer to Oh My Pi without keys; answering in the terminal still works, and whichever comes first wins. A dropdown or text field without a label of its own now reads as a question instead of showing only the key pad. Swipe cards and forms with hidden inputs still answer with keys. (#1105; PR #1296)
- Choose which buttons sit around the Composer, and on which side, in **Settings › Composer Buttons**. For each Host, move, reorder or hide **Add**, **Command Mode**, **Attach Links** and **Voice Input**, and copy one Host's layout to the rest with **Apply to All Hosts**. The buttons stay where they are until you change them, and a folded Composer shows only Add and Voice Input. (#889; PR #1301)
- Rename, move and close a Shell Terminal from the **More** menu at its top, as on an Agent. Beside **Overview** it now offers **Changes** and **Files** for the shell's current folder, then **Rename Tab**, **Move to Workspace** and **Copy Pane ID**, and a **Terminal** submenu with **Worktree Details**, **Rename Workspace** and **Close Terminal**, each where the Host supports it. A Shell Terminal you move to another Workspace stays on screen instead of showing **Terminal Closed**. (#1206; PR #1271, PR #1287)
- Open file paths an Agent prints from the **Agent** view. The link button now opens **Links**, with web links under **Attach Links** as before and up to 20 file paths from the terminal screen under **File Links**; tapping a path opens it in **Files**, with **Add Path to Message** where you can send. The button also shows when the screen has only paths. (#1280; PR #1282)
- See which Launch Preset started an Agent with the new `launch_preset` field in **Agent List Fields**. When **New Agent** starts an Agent from a preset on a herdr Host, Heeler records the preset's name on the Host, so every device connected to it shows the same name. It stays empty on herdr-core, tmux and Rex Hosts, and for Agents started without a preset. (#1278; PR #1281)
- Type your own answer on multiple-choice questions from **Chat**. Claude Code's card for a question that takes several options now has the **Type your own answer** field, on a single question or on a page of several, and so do the checkbox pages of Oh My Pi's multi-question forms. What you write goes to the Agent together with the options you checked. (#1210; PR #1263)
- Answer Oh My Pi's multiple-choice forms in **Chat** without a request per tap. A form of two or more radio or checkbox questions now keeps your choices on the phone, **Submit Answers** sends every answer to Oh My Pi back to back (a typed answer goes to the Other row with its paste), checks Oh My Pi's review page against them, and only then submits. A form with a text box or a dropdown, or one with a draft in the prompt, keeps the card it had. (#1212; PR #1219)
- Choose between **Sidebar** and **Full Screen** layouts on iPad in **Settings › Appearance**. **Full Screen** arranges **Agents** and **Terminals** in a wide multi-column card grid across **All Agents**, **By Host**, and **By Workspace**, opens each Agent or Terminal full screen with Back navigation, and uses the top tab bar for switching tabs. (PR #1252)
- Rename a session and its Tab in one step. **Rename** has an **Also rename the Tab** switch that sets the Tab's name to the new title; it starts on for a single-pane Tab that still has an automatic name and off once you have named the Tab or when the Tab holds more than one pane. On a single-pane Tab, the Agent's header leads with the Tab name you gave it, and **Rename Tab** is now offered on herdr Hosts. (#1241)
- Answer Pi's question add-on from **Chat** without sending keys. When Pi asks questions through `@juicesharp/rpiv-ask-user-question`, Chat shows them as a form from the conversation, and **Submit Answers** hands every answer to the add-on once through Heeler's extension on the Host; **Stop** declines the questionnaire the same way. If the extension has no such question open, for example because you answered in the terminal first, the card steps aside. (#1212; PR #1218)
- Answer Pi's workspace trust prompt (`Trust project folder?`) from **Chat**. When Pi opens an untrusted folder before starting a session, Chat shows the folder, explanation, **Trust**, **Do not trust**, and the remaining trust options under **More Options**, or cancels with Escape. (PR #1250)
- See who is already on a GitHub issue before you tap **Send to Agent**. An issue's page in the **GitHub** tab now lists the pull requests that reference or connect to it, open ones first, each with its author, whether it is a draft, its checks, and whether merging it closes the issue, and tapping one opens it on GitHub. A **Maintainers and Mentions** section above the description shows the newest comments that tag you or that a maintainer, collaborator or the repository's owner wrote. Send to Agent works as before. (PR #1237)
- Send a first prompt from the **New Agent** screen to more Agents. The **Prompt (optional)** field now also works with Pi, Oh My Pi, Qwen Code, Qoder CLI, GitHub Copilot CLI, OpenCode, Kilo Code, Devin CLI, Droid, Hermes Agent, and Antigravity CLI, as it already did with Claude Code, Codex, and Gemini CLI. (PR #1225)
- Choose the directory when you resume an Antigravity CLI conversation in a new Workspace. **Resume Conversation** now offers the same **Workspace** picker as **New Agent**: pick an open Workspace, a saved directory, or tap **New Workspace** to browse the Host for a folder, instead of always starting the new Workspace in the Host's home directory. (PR #1254)
- Show Antigravity CLI `.url.json` bookmark artifacts as openable **Pages** in **Artifacts**, with their description or metadata summary as the subtitle. Tapping a valid `http` or `https` bookmark opens its URL in the browser instead of previewing raw JSON. Heeler keeps bookmarks marked `userFacing: false` listed and falls back to a file preview when a bookmark is pending, oversized, malformed, or uses an invalid or disallowed URL. (PR #1268)

### Changed

- Show a new reply in an open **Chat** sooner, about one second after the Agent writes it instead of about three over an 80 ms link. Chat on screen now checks every 2 seconds instead of 4, with one fewer round trip per new message. (PR #1310)
- Attaching a photo or file with **Add** in the Composer no longer replaces what is on the clipboard. The status line reads **Image path inserted.** or **File path inserted.**, and **Copy Path** copies the path when you want it. (#1318; PR #1324)
- Sending from the Composer, in **Chat** or on the terminal page, now puts the keyboard away so you see the conversation or terminal. It stays up when the Agent is Blocked, since Send then switches to the tools keyboard, and when a hardware keyboard is attached. (PR #1279)
- The grid of a Workspace's terminals behind **More** in Chat, the Agent terminal and a Shell Terminal is now called **Overview**, so **Terminals** always means the tab. (#1206; PR #1289)
- Open long Claude Code conversations in **Chat** sooner on a slow connection. Heeler listed the Host's `/tmp` for every conversation to find Claude Code's task folder; it now lists it once per Host, which cut a cold launch with six long conversations over an 80 ms link from about 16 to 10 seconds. (#1307; PR #1308)

### Fixed

- Keep a long file path in one piece on a Claude Code question card in **Chat** when Claude Code cuts it at the edge of its question box. The card split it with a space, as in `A-ico n-pill.png`, and the link covered only the first half. (#1317; PR #1319)
- Stop Antigravity CLI replies and your messages to it from being cut off mid-word in **Chat**. Depending on the order Antigravity CLI wrote a step's fields in, Heeler kept only its first 1,024 characters; it now reads them in any order, and a message that really is too long for the preview ends with **Message exceeds the preview limit** instead of broken Markdown. (PR #1264)
- Show the right advice when you type `/btw` in the Composer of a Chat where **Side Chat** isn't open yet, instead of **Ask this in Side Chat instead.**, and keep **Side Chat** closed once Chat leaves the conversation, as after `/clear`; it could pop back open later. (PR #1336)
- Keep the shortcut keys and the paste button in shape at the largest text sizes. In **Direct Input** the text keys such as Esc, Tab and Enter grew out of line with the icon keys and the delete key turned into a pill, and the paste button in **Direct Input** and **Shell Terminals** lost its rounded background and clipboard icon. (#1314, #1320; PR #1315, PR #1321)
- Draw the sort button in **Hosts** at the same size as the buttons beside it; it looked larger. (PR #1329)
- Stop Heeler from freezing, and iOS from closing it, when the Composer reloads its keyboard. The reload ran in the middle of a screen update, which could hang the app. (#1299; PR #1304)
- Keep what you typed in **Type your own answer** when you then pick an option on a card of several questions in **Chat**. Picking an option erased the text; now whichever you chose last is the answer, the text is dimmed while an option is selected, and tapping the field switches back to it. (#1292; PR #1294)
- Keep your picks when you hide a question card in **Chat** with the down arrow. Reopening it went back to the first question with nothing selected; it now opens on the question you were on, with your earlier picks. (#1291; PR #1293)
- Show what Claude Code wrote just above a question in **Chat** while the question is open. Claude Code can hold that text back from its transcript until the question is answered, so the card appeared with nothing above it; Chat now reads it from the terminal screen and shows it as a reply until the transcript catches up. On herdr Hosts only, and without Markdown formatting. (#1285; PR #1286)
- Answer a Claude Code question from **Chat** while Claude Code's diff panel is open beside it. On a wide terminal Chat said **The top of the question is off screen.** although the whole question was showing. (#1297; PR #1298)
- Keep following a Claude Code conversation in **Chat** on a herdr Host after Claude Code moves it to a new session id, as when you copy a session to another account. herdr still reported the old id, so Chat stopped at the last message before the move. (#1273; PR #1274)
- Fit the **More** menu at the top of an Agent's Chat and terminal on one screen again, so **Collapse** at its end is no longer cut off. **Copy Pane ID** now shows its id on one line with the middle left out; tapping it still copies the whole id. (PR #1309)
- Say when an answer you tap in **Chat** was not sent because its prompt had already closed. If the prompt was answered in the terminal just before you tapped, the card closed without a word, so a late **No** looked like it had worked. Chat now shows **The prompt had already closed, so your answer wasn't sent.** above the Composer. (PR #1260)
- Send a typed answer to a single Oh My Pi question, or to a form with a text box or a dropdown, in fewer requests from **Chat**. Heeler moved to the Other row one key at a time and read the screen after each, so on a slow connection the answer could fail with nothing applied in the terminal. The keys to that row now go in one request, and Heeler still checks the row and the text before it submits. (#1223; PR #1262)
- Paste and scan a Pairing Code when you run Heeler on a Mac. **Scan to Pair** now shows a **Paste Pairing Code** button there, takes Command-V, and scans the code with the Mac's camera, and the paste button in **Direct Input** and **Shell Terminals** works on a Mac too. (PR #1269)
- Keep saved **Agent List Fields** and pinned Agents when Heeler starts before the iPhone's first unlock. Both now load once their data can be read, and nothing is saved over them before that. (#1243; PR #1266)
- Keep notification and Live Activity settings when Heeler starts before the iPhone's first unlock. Heeler no longer replaces them with defaults worked out from an empty read. (PR #1267)
- Fall back to `transcript_full.jsonl` when an Antigravity CLI Swarm worker has no compact `transcript.jsonl`, and add **Load Earlier Messages** and on-demand full tool output loading to the Swarm worker conversation view. (PR #1256)
- Show the **Recommended** indicator on multi-question forms and option lists (such as Antigravity CLI `ask_question` and Pi questionnaires) when the Agent marks a recommended option, preserving any option description alongside it. (PR #1257)
- Name a Herdr Core Host's unnamed Agent Tabs like the desktop app does. A Tab led by an Agent that nobody renamed, or one named for its program, reads as the Agent's title instead of "Tab 1", skipping path-prefixed, `@`-containing, terminal-name, and program-name titles while leaving plain shell Tabs as they were. Heeler never writes the name, so the desktop app's titles stay live. Reported by jack-huang-6666 on #1227. (#1242)
- Confirm when **Fill Password** enters a password in a **Shell Terminal** and offer **Fill Password** again after a rejected try. After tapping **Insert**, the terminal now shows **Password entered, press Return** until you press Return or new output arrives, shows an error in the sheet if the password could not be written, and re-offers **Fill Password** when new lines appear below a repeating prompt. (#1160)
- Voice Input now inserts streamed dictation at the caret instead of the end of the draft. The live recorder shows the heard words at the caret, and the caret ends after them. (#1204)
- Read **Usage** from the updated Heeler plugin folder immediately after updating the plugin in the app or on the Host. Heeler now drops stale on-disk and in-memory plugin cache entries when a plugin update finishes, when a read-back plugin status reports a different version or folder, and on pull-to-refresh in **Usage**, so newly added agents such as Oh My Pi appear right away. (#1231)
- Recognize custom single-line Pi footers and integer or spaced context percentages in **Chat** so sending from the Composer works without falling back to the Agent terminal while still holding when a completion popup is open. (PR #1230)
- Fix connecting to native Windows Hosts after 0.1.28 by shortening the PowerShell Server Kind detection script so its encoded command stays under Windows' 8,191-character command-line limit instead of exiting with status 1. (#1245)
- Keep an Agent's expanded title clear of the sidebar button in **Chat** and the Agent terminal on an iPhone Duo's inner display in landscape. With the sidebar hidden, the title started under the button at the top left, with its rounded end showing beside it; it now leaves room for the button and stays centred. (PR #1234)
- Keep the day labels under the chart in the medium and large **Usage** widgets from running into each other, as in `11 Dec14 Dec` or `SunMon`. The medium widget now names the first and last day. In the widgets and the **Usage** tab, the labels between the first and last now sit centered under their day. (PR #1239)
- Read the day you hold in the **Usage** tab's chart, or tap on an iPad. West of UTC, as in the Americas, holding a day's point read the day before and moved the line there. East of UTC, holding just left of a point did the same. (PR #1239)
- Keep an Antigravity CLI **Chat**, its background work, and **Swarm** member progress in sync after you rewind the conversation. Antigravity CLI keeps the rolled-back steps in its transcript and writes the new ones after them, so Chat showed none of the new messages until the conversation went past where it had been before the rewind. Chat now replaces the rolled-back steps with the new ones. (PR #1255)
- Stop Heeler from closing on an iPhone while the **Agents** or **Terminals** filter is open as Hosts connect. When a Host finished connecting, the **New** button could appear next to **Filter Agents** or **Filter by Host** and close its list partway through opening, which crashed the app. The list now opens below the button and stays open while the buttons beside it change. Reported by neohob on #1187. (PR #1259)

## [0.1.28]

### Added

- Discover a Host's `herdr` saved machines (`herdr machine list --json`) during **New Host** and **Scan Again**, and add them through that Host as a Jump Host from Host detail. Tapping **Add** resolves the target's address, port, and user on demand via `ssh -G -- <target>`, opens **New Host** prefilled with the Host's direct and overlay routes as the Jump Host and the saved machine's session pre-selected, marks already-added machines, and reports when a multi-hop Jump Host, `ProxyJump`, or `ProxyCommand` prevents single-hop import. (#1106)
- Sign in to a Host that asks for a second step after your key, such as a Duo push or a one-time code (`AuthenticationMethods publickey,keyboard-interactive`), both when adding a Host and when connecting to an existing one. When the server accepts the key and still wants keyboard-interactive, Heeler shows the server's prompt in a sheet, hides the answer when the server asks it to, and finishes connecting with your answer. **Cancel** stops the sign-in. Hosts that accept the key alone connect as before. (#1186)
- Let Heeler answer a Host's sign-in question for you, such as `1` for a Duo push. Turn on **Remember Answer** in the **Sign In** sheet: once that answer signs you in, Heeler gives it the next time the Host asks the same question, so only the approval on your phone is left. Answers the server hides as you type are never saved. A saved answer that doesn't sign you in is forgotten, and **Forget Sign-In Answer** on the Host's page forgets it. (PR #1229)
- Count Oh My Pi (`omp`) and Pi (`pi`) sessions in **Usage** alongside Claude Code, Codex, and Antigravity CLI, backed by a registry-driven adapter pipeline with self-describing program metadata, transcript-recorded cost fallback for models outside the bundled price table, single-file rescanning on in-place or atomic rewrites, and a footer note naming Chat Agents not counted in Token Usage yet. Needs plugin 0.14.0 on Herdr TUI Hosts, or Host Helper 0.5.24. (#1023)
- Sort and manually reorder Hosts from the **Hosts** toolbar. Choose **Manual**, **Name (A–Z)**, or **Name (Z–A)**, or tap **Reorder Hosts** to drag Hosts into a custom order; the chosen order persists across launches and applies everywhere Hosts appear in Heeler, including **Agents**, **Terminals**, pickers, **Usage**, **GitHub**, **Settings**, and widgets. (#1168)
- Give a new Agent its first prompt on the **New Agent** screen. A **Prompt (optional)** field under **Agent** sends the text to Claude Code, Codex, or Gemini CLI when it starts, with no quoting. Line breaks are sent as spaces. A prompt over about 3,000 bytes is saved as a file on the Host, line breaks kept, and the Agent is told to read it. (#989)
- Load older conversations in **Resume Conversation** beyond the newest 20 per program. Each directory section shows a compact **Show More** row when earlier conversations within the last 30 days may exist, expanding only that directory in place without jumping other groups, and a **Show Earlier Folders** control at the bottom appends older folders on demand while reopening the sheet still starts fast with the newest 20. (#1169)
- Inspect, export, and clear local redacted SSH diagnostics and MetricKit reports in **Settings › Diagnostics**. Diagnostics stay on the device, redact hostnames, IP addresses, usernames, paths, commands, and credentials before storage, and export as a single JSON report.
- Keep the message you sent in view while you read the Agent's reply in **Chat**. When you scroll past your last message, a band under the header shows it on one line, with a long or multi-line message cut in the middle. Touch and hold the band to read the whole message and **Copy Message**. (PR #1136)
- See a connected Host's CPU, memory, and disk usage in the **Hosts** list, as three percentages under its Servers. A figure turns orange at 80% and red at 90%. Heeler reads them over the Host's SSH connection about every 10 seconds while the list is on screen, installs nothing on the Host, and stops reading when you open a Host, switch tabs, or leave Heeler. A Host that isn't connected, or that Heeler can't read, shows no figures. Read on Linux and macOS Hosts. (PR #1175)
- Choose an icon for a Host. **Edit Host** has an **Icon** menu with Server, Desktop, Laptop, Mac mini, Mac Studio, Mac Pro, PC, Cloud, Board, NAS, Container, and Home. The icon marks the Host in the **Hosts** list, in its connection status, on the Host headers of **Agents** and **Terminals**, and in **Settings › Agents & Accounts**. (PR #1175)

### Changed

- Use one **More** menu layout across **Chat**, the Agent terminal (in both Composer and Direct Input modes), and Shell Terminals. Top-right **More** now includes **Back to Console** (or **Back to Agent** on a Shell Terminal opened from an Agent) whenever the screen can navigate back, even while the header is collapsed, and always keeps the **Agent** submenu (including **Close Agent**, **New Agent**, **Rename Agent**, **Rename Workspace**, and **Worktree Details**) in Direct Input instead of moving it to the shortcut strip. Direct Input's trailing shortcut-strip key now acts as **Add** (`+`) for attachments, **Skills**, and **Snippets**, matching the Composer. (#1090)
- Open **Chat** straight to **No Messages Yet** with the Composer ready when starting a new Claude Code or Pi Agent on a Herdr TUI Host, instead of pausing on **Waiting for Conversation** and **Looking for the conversation…**. Heeler now passes a session ID up front, scopes transcript lookup to the launch directory and any Launch Preset Account folder until messages arrive, and checks all configured Claude Code Account roots in a single remote lookup when opening an uncached existing conversation. (#1154)
- Open **Chat** on the message you sent last. When the Agent's newest turn was longer than what Chat reads on opening, Chat showed only that turn's steps. It now reads back to your message, up to 4 MiB of earlier history. A turn longer than that stays folded as far as it is loaded, and **Load Earlier Messages** reads the rest. (PR #1170)
- Read at most 4 MiB of earlier history by itself in a Claude Code or Codex **Chat** whose messages do not fill the screen, where Chat kept reading until it reached the start of the turn above. A turn that starts further back stays folded as far as it is loaded, and **Load Earlier Messages** reads the rest. (PR #1170)
- Show a Claude Code conversation's newest messages sooner when **Chat** opens it over a slow connection. Heeler now finds the conversation, checks it against the messages kept on the device, and reads its newest messages in one request to the Host, sent ahead of background work, where it made up to a dozen requests one after another. (PR #1170)
- Speed up **Tailscale** connections and foreground reconnects by keeping active Tailscale nodes warm across app suspension and network path switches with live socket rebinding, prewarming active Tailscale networks on launch, replacing startup status polling with event-driven readiness waits, using timeout-bounded dials, and caching tailnet routing checks on warm dials.
- Reconnect sooner over a built-in **Tailscale** Overlay Network when you come back to Heeler after a few minutes away: Heeler now starts a new node instead of waking one that was suspended for more than two minutes, whose first connection took several seconds. (#474; PR #1162)
- Keep an Agent's terminal, and a Shell Terminal, on screen while it reconnects after Heeler was in the background long enough to close its connections. Its last screen stays in place, dimmed and in grey, takes no input, and shows **Reconnecting…**, or **Updating session…** on an Agent once its Host is back, until the terminal draws again. The last screen goes when the terminal draws again, when the attach ends, or after 3 seconds, and Heeler then shows the connection state as before. On iPad, a window that goes to the background while another Heeler window stays in front keeps no last screen, and a memory warning releases last screens that are not showing. (#446; PR #1146; PR #1156)
- Set up Agent Notifications once for every Host. **Settings › Notifications** now has one **Agent Notifications** switch, then **Done**, **Live Activity**, and **Detailed Alerts** for all Hosts, with **Blocked or Error** always on. **Hosts** lists one switch per machine instead of one row per Server, and every Host you add is on: Heeler writes the change to each Host the next time it connects, so the page no longer reports Hosts it can't reach. A Host that needs the Host Helper or the plugin is listed under **Needs Setup**, which opens what to install. **Rex In-App Banners** moved into the same switches, and a Rex Host without the Host Helper reads **Only while Heeler is open**. **Custom Push Relay** moved to its own **Push Relay** page. Existing settings carry over: a machine with any Server on stays on and the others stay off, and Done, Live Activity, and Detailed Alerts are on if they were on for any Host. (PR #1135)
- Remove the banners under the **Chat** header, where the band with your last message now sits. Over saved messages, **Chat** no longer offers **Renew Certificate**: renew from the **Hosts** list or the Host's details. **Chat** also no longer shows a conversation switch's progress, the conversation it left or that it couldn't confirm the switch, a Droid or Devin startup hint, or a warning over a conversation that a Codex started without `--no-daemon` may show another terminal's. The note that Factory hooks are disabled for Droid moves into **Chat**'s placeholder, and the feedback field for a Droid spec or a Devin plan you turn down now sits above the Composer. (PR #1136)
- Explain over saved messages why **Chat** can't follow the conversation, in a row above the message field: it can't tell which one, is waiting for one, or can't find or read the transcript. Tap the row for the whole explanation with **Choose a Conversation**, **Let Chat Follow OpenCode…**, **Show Agent Terminal** and **Check Again**, as **Chat** shows them when it has no saved messages. When the Agent ended, is gone or is restarting, the status above the message field reads **Agent Ended**, **Agent Gone** or **Restarting…** in place of the Agent's status; tap it for the explanation and **Show Agent Terminal**. (PR #1139)
- Choose where a conversation resumes when you resume it. **Resume Conversation** picks only the Host at the top, since every Server of a Host lists the same conversations, and its preview shows a **Server** row above **Resume** when the Host has more than one. A Server that isn't running or can't connect shows why and can't be chosen, **Check Again** in the menu retries it, and Heeler picks your last Server, or the first one online. A conversation already open in an Agent says so whichever Server runs it, and the **Resume** button keeps its size while it starts. (PR #1121)
- Open **New Agent** without rechecking the Host's other unavailable Servers when the chosen Server is already connected. They are checked when you open the **Server** menu or tap **Check Again**, and an unavailable chosen Server is still checked when the form opens. (PR #1124)
- Open **New Agent** on a Host's Agents without waiting after the first time. The **Agent** menu shows what the Host last reported while Heeler detects again behind it, then updates if the answer changed, keeping an Agent you picked in the meantime when the Host still has it. This holds after Heeler returns from the background and the Host reconnects. The first time for a Host and **Detect Again** still detect before the menu shows, and so does a Rex Host after it reconnects. (PR #1140)
- Open **Resume Conversation** without waiting when you have already opened it for a Host since launching Heeler. The Host's conversations from last time show at once, with their titles, while Heeler reads the Host again and then updates the list. If that read fails, the list stays and the reason shows under it with **Try Again**. The first time for a Host still loads as before. (PR #1140)
- Move around the folder browser faster in **New Agent**, **New Terminal** and **Choose Another Directory…**. **Back**, and a folder you opened before, show at once while Heeler checks the Host for changes, so a folder made on the Host meanwhile still appears. Opening a new folder keeps one SFTP channel open instead of opening and closing one for each folder. (PR #1140)
- Reconnect to a Herdr TUI Host sooner when you come back to Heeler. A new connection reuses the home directory an earlier one read to reach the Host's Herdr session, instead of asking the Host for it before its first request, and reads the home again once the first screen is up, following it if it changed, or at once if the session is not where that home says. It then subscribes to the Host's events and reads its session once, with the panes it had when you left, instead of twice; if a pane closed while you were away, it falls back to the usual two steps on the same connection. The Heeler plugin's config directory, which the sidebar, Usage and notifications read, is now asked for at the same time as the plugin list instead of after it. (PR #1142; PR #1157)
- Line a Host's icon up with its name in the **Hosts** list instead of centring it on the row. (PR #1175)
- Reach a Herdr TUI Host sooner the first time it connects after Heeler was closed. The home directory an earlier connection read is now kept across launches, so the first requests no longer wait while Heeler asks the Host for it. Heeler still reads the home again once the first screen is up. (#1021; PR #1217)
- Price `gpt-6.3-astra` in Token Usage (price table 2026-12-13, in plugin 0.14.0 and Host Helper 0.5.25). (PR #1222)
- Show **Max 5x** or **Max 20x** for a Claude Max sign-in and group Antigravity CLI windows in **Usage Limits** on Herdr TUI Hosts too, as Herdr Core, tmux and Rex Hosts do with Host Helper 0.5.23. Needs plugin 0.14.0. (PR #1222)
- Show the Pairing Code as text to paste in Heeler when herdr's pairing popup is too small for the QR code, and suggest adding a reachable address to `pair.json` when the popup finds only private addresses. Needs plugin 0.14.0. (PR #1222)
- Stop signing in again when you open a Host's page, or when Heeler looks for new Servers on a connected Host. The look now runs over the Host's open connection, so a Host with a second sign-in step, such as a Duo push, no longer asks again. While a Host is signing in, opening its Notifications, Accounts, Usage, or Host Helper waits for that sign-in and uses its connection instead of asking a second time. (PR #1229)

### Fixed

- Keep the Agent strip under the Composer still when you open an Agent that was **Done**. Opening it marks it seen, which moves its chip to a new place in the strip, and the strip slid every chip past while it scrolled there; it now shows the chip at its new place at once. A reorder that keeps the open Agent's chip in view still slides. (PR #1228)
- Keep scrolling the **Agents** list smooth on fresh launch and while Hosts connect, load, or reconnect. Host status, update badge, background Chat prefetch, Changes read, and search drawer updates now wait until active scrolling stops, Agent rows use a flatter view hierarchy, and the Host loading indicator animates on Core Animation instead of redrawing on the main thread.
- Keep the **Agents** list from snapping back to the top and dropping frames while you scroll. Background title loading and row updates now wait until scrolling stops, and rows cache their icons, layout, and saved-chat lookups to avoid main-thread stalls.
- Show the same latency for a Herdr TUI Host after every reconnect. The reading sometimes also counted the wait for the Host's events channel to open first, about one round trip more; the latency check now opens its channel first. (#1021; PR #1217)
- Show OpenCode 2.4.3 replies in **Chat** as they stream and complete by reading assistant text, reasoning, and tool parts from `session_part` when `session_message.data.content` is empty, while keeping inline `content` support for older sessions in the same database. (#1153)
- Disable **Send** in the Composer while a file or image picked through **Add File**, pasted, dropped, or handed off is still uploading, so messages cannot be sent without their staged attachment path. (#1208)
- Read empty **Oh My Pi** 19.5 single-line text fields as placeholders instead of typed answers when the reverse-video caret is absent, join folded questions that wrap onto two rows at 40 columns on the **Review answers** page, and add automated Oh My Pi dialog screen capture and nightly CI parser verification across narrow and wide panes. (#1104)
- Show lowercase letters on the **Keys** keyboard until Shift is armed. The letter keys always showed capitals while sending lowercase; they now follow Shift like the iOS keyboard, and go back to lowercase after the next key. (#1159; PR #1200)
- Keep a long **Chat** smooth while the Agent replies. Each new line of the reply reprocessed the whole loaded conversation; Chat now reuses the earlier turns and redoes only the newest one. (PR #1184)
- Keep the **Agents** list smooth while Agents on a herdr-core Host change status. One Agent's status, turn or foreground change rebuilt the whole Host's rows; it now updates only that Agent's rows unless the pane moved, changed folder or changed program. (PR #1183)
- Open a terminal with long colored history with less work before it shows. Heeler checked every color code in the history for terminal modes one byte at a time; it now steps over them. (PR #1185)
- Let background **Chat** prefetches for other Agents on the same Host finish while a **Chat** stays open over a slow connection. Routine polls of the visible **Chat** no longer cancel and restart an in-flight prefetch; only its initial load and user-requested reads preempt background prefetches. (#1171)
- Stop **Chat** from repeating a refused transcript skim request on every Claude Code conversation open and launch prefetch when a Host does not have Perl; once a connection learns the Host cannot skim, later opens fall back to SFTP directly until the connection is replaced. (#1172)
- Stop Heeler from crashing at launch on iOS 26 when it reopens into the **Chat** you left. Building the conversation screen overran the main thread's stack, so Heeler crashed again on every launch that reopened it. (PR #1173)
- Keep the Agent terminal, Shell Terminals, and the screen shown while an Agent starts from building themselves twice when Heeler reopens into them, the cause of the **Chat** launch crash above. They no longer read the window's status bar height while they are built. (PR #1221)
- Stop Heeler from crashing in the background, seen on iOS 27, when iOS hands it a diagnostic report with a deep call stack. Removing private details from the report ran out of stack; that work now runs with room to spare, and a report Heeler cannot clean is kept only as a size summary, never as the original. (PR #1221)
- Stop **Chat** from crashing when you tap a tool step just as the Agent's next step folds it into a group. The tap now does nothing once the step has moved into a group. (PR #1221)
- Stop Heeler from crashing when you undo typing with a shake, a three-finger swipe, or ⌘Z right after Heeler changed the text itself, in the Composer, the **Arguments** field, or a Shell Terminal password field. (PR #1221)
- Send from **Chat** to an **Oh My Pi** Agent whose input box shows a predicted next prompt or completion drawn faint, instead of reading it as a draft. Needs an Oh My Pi release that draws that text faint. (#1025; PR #1026)
- Answer a Claude Code question with previews from **Chat** the way you meant. The notes field now names the answer it goes with and points to **Chat about this** for an answer in your own words, a long note no longer stops the card, a note on the first answer no longer reaches Claude with no answer chosen, and a question whose top is off screen no longer offers answer buttons that typed into the note. (#1113; PR #1150)
- Send a note with your answer to a Claude Code question with previews from **Chat**. The card opened Claude Code's notes field, then stopped without typing the note or sending the answer. With the notes already open in the terminal, Claude Code could also get the note without the answer chosen on the card. (#1113; PR #1163)
- Stop Antigravity CLI **Swarm** worker conversations and the **Board** from snapping to the bottom for a single frame during an upward overscroll bounce by holding offscreen row height adjustments and incoming list updates until the scroll returns within bounds.
- Keep **Tmux** multi-pane inventory updates and Host conversation scanning working reliably: fix the Perl slurp scope and POSIX `awk` fallback formatting in the tmux inventory loop, and avoid a macOS `ksh` `amp` shell-function name collision when scanning Amp threads.
- Stop the previous turn's finished **Background Work** or completed **Steps** strip from briefly flashing above the **Chat** input when you send a new message.
- Remove the mid-gesture hitch when pulling down partial-height **Swarm**, **Background Work**, **Steps**, and Host status sheets on iPhone by keeping the underlying screen undimmed through the 60% detent so dismissal no longer triggers cascaded dimming trait and layout passes across **Chat**.
- Reconnect an Agent or Terminal as usual when you return to Heeler while it is still closing the Host's connection from the background. It showed **Session Ended** with "The Host's connection was reset." instead, briefly on an Agent and until the Host reconnected on a Terminal. (#1145; PR #1152)
- Keep **Saved** Agents from unreachable or reconnecting Hosts below live Agents from connected Hosts in both **All Agents** and **By Workspace** views instead of sorting them above connected Agents.
- Return to the **Agents** or **Terminals** list on an iPhone after closing an Agent, removing a saved Chat, closing a Terminal, or tapping **Back to Agents** on a gone Agent, instead of staying on a pushed **No Agent Selected** screen.
- Type, paste, **Send**, **Stop** and answer **Blocked** prompts in a tmux pane that is in copy mode or another tmux mode, from its terminal or from **Chat**. Heeler's keys and text went to the mode instead of the program, a paste lost its bracketed paste markers, keys such as Shift-Return were dropped or refused, and on tmux 3.7 or newer **Send** said "The program is not accepting a paste right now, so nothing was sent." Heeler now takes the pane out of the mode first, which returns a desktop terminal reading the pane's scrollback to the live screen. Viewing the pane, scrolling it or tapping in it still leaves the mode alone. (PR #1123)
- Keep an Agent on a tmux Host **Working** after **Stop** until its program reports that the turn stopped, for every Agent but Claude Code. Heeler set the Agent to **Idle** as soon as Stop's keys went, so an Agent that ignored Stop showed **Idle** while it kept working, a queued message that started after Stop was shown as **Idle**, and a Devin Agent showed **Idle** from its first Stop on. Claude Code still reads **Idle** right after Stop, since it reports nothing when interrupted. (PR #1122)
- Keep a Herdr TUI Host's Blocked and Done banners coming while Heeler reads the Host's notification settings again. Heeler reads them again when **Settings › Notifications** opens and when the connection changes, and over a remote link a read takes seconds; a banner due in it was dropped. A Herdr TUI Host now keeps the settings it last confirmed until the read settles, as Herdr Core, Tmux and Rex Hosts already did. A first read, and a read that finds this device no longer registered, still show no banner. (#77; PR #1133)
- Stop a Host's banners as soon as you turn off **Agent Notifications** or the Host's machine under **Hosts** in **Settings › Notifications**, and its Done banners as soon as you turn off **Done**, instead of after Heeler reads the Host again, which takes seconds over a remote link. While Heeler writes a **Done** change to a Host, the Host's Blocked banners keep coming. (#77; PR #1143)
- Send a typed answer to a Claude Code question from its **Chat** card when the answer wraps onto a second line. The card stopped after typing it and asked you to finish with its keys, and after you pressed **Enter** the answer, already sent, came back into the message field in **Chat** and in the Agent's terminal. (#1105; PR #1151)
- Answer Claude Code 2.1.339 and later questions from **Chat** again. Their new question screen showed the generic card; the card again offers the answers, **Type something else**, multi-select, several questions with their review, and **Stop**. (PR #1155)
- Approve a Claude Code plan from **Chat** again, with or without a note, or send it back. On Claude Code 2.1.337 and later the plan dialog showed the generic card. (PR #1155)
- Show an Agent's terminal again when herdr restarts and resumes the Agent in the same pane, or when the Host's home moves to another herdr server, while you have the Agent open. Its header stayed but its terminal went black with no message, in the foreground or after you returned to Heeler, until you left the Agent and opened it again. (PR #1161)
- Show the connecting card on an Agent whose terminal has not drawn yet while its Host reconnects, as a Shell Terminal does. Its terminal stayed blank under the header's status, for example when you opened the Agent while its Host was reconnecting, or when a return to Heeler took longer than the 3 seconds its last screen stays. (#446; PR #1164)
- Stop **What's New** from showing highlights you have already seen when Heeler was started in the background before the device was first unlocked, such as after a restart. Heeler read its record of seen highlights as empty and saved that, so the sheet came back, and so did the `/resume` tip in **Chat**. (PR #1167)

## [0.1.27]

### Added

- Try Heeler without setting up a Host first: tap **Try Demo** from the empty **Agents** screen to explore sample Agents, **Chat**, **Changes**, **Files**, **GitHub**, and **Usage** in a self-contained **Demo Mode**, with **Add Your Host** and **Exit Demo** in the top banner.
- Read what a Claude Code teammate or background Subagent is doing in **Chat**: tap its row in **Background Work**, or in the strip over the Composer, to open its own conversation. It reads as a Chat conversation does, with the task the Agent gave it, its steps and tool calls with their full output, and what it wrote, updating while it works. A long conversation opens at its latest messages, and **Load Earlier Messages** at its top brings the ones before. The page only reads, so messages still go through the Agent. (PR #1085)
- Take photos for a message without leaving Heeler: **Take Photo** in the Composer's **+** menu, and in Direct Input's **More** menu, opens the camera. Take up to 10 photos in a row, with flash, zoom, tap to focus and the front or back camera, then tap **Done** to attach them in order, as **Add Image** does. They go to the Host and are never saved to your photo library. Shown wherever **Add Image** is, on an iPhone or iPad with a camera. (#1079; PR #1084)
- Find every Herdr Core session running on a macOS or Linux Host. **New Host** and **Scan Again** list a core started under another name (`HC_SESSION=<name>`) as **Herdr Core · name**, so you turn it on with its switch instead of typing the name under **Add by Name…**. One found later arrives switched off, and a stopped one is still added by name. (PR #1075)
- Keep the phone quiet while you are at the Mac: set `quiet_while_active_seconds` in the plugin's `notify.json` and a Blocked or Done push is skipped while the Mac is unlocked and its keyboard or mouse was used within that many seconds. Off by default; Herdr TUI hosts on macOS. Needs plugin 0.13.0. (PR #1068)
- Save directories for **New Workspace** on each Host. In **New Agent** and **New Terminal**, the **Workspace** row opens a full-screen list of the Host's Workspaces and your saved directories, with long names on one line and the list holding its place while Agents update. **New Workspace** at its top right opens your saved and recent directories (the last five you used, kept per Host): tap one to use it, or touch and hold it to browse inside, save it, or remove it. Star the folder you are browsing to save it. (PR #1066)
- Authenticate Device Key Hosts with short-lived OpenSSH Ed25519 user certificates managed in **Settings › SSH Identity**. Add a **step-ca** profile for one-tap OIDC sign-in and renewal (with optional root CA SHA-256 fingerprint pinning) or paste certificates manually for external CAs, assign profiles per Host, and renew expired certificates from the Hosts list, Host detail, Console, or Preflight. (PR #1013)
- Browse a conversation's deliverables in **Artifacts**: a floating glass button with an item count badge sits beside the jump-up button above the **Chat** input (and in the **More** menu on the terminal) whenever a conversation produces plans, Claude Code published pages, Antigravity CLI brain artifacts, Codex plans or generated images, or Oh My Pi `local://` documents. Tap an item to preview Markdown, images, HTML, or documents in place, open web links, jump directly to in-chat plans, copy paths or URLs, or insert paths into the Composer. (#1038)
- Run shell commands from **Chat** Command Mode (`!`) while the Agent is working. Codex, OpenCode, Pi, and Oh My Pi run the command right away; Claude Code, Grok Build, and Antigravity CLI queue it, and **Chat** shows it as **Queued** until the turn ends and the command runs. (PR #1035)
- Show Antigravity CLI shell commands (`!`) and their terminal output directly in **Chat** as expandable command entries, both right after running a command from Command Mode and when returning from the terminal, and extend **Chat** Command Mode (`!`) to Pi, Oh My Pi, Grok Build, and OpenCode Agents. (PR #1018)
- Send messages from **Chat** while **Oh My Pi**, **OpenCode**, **Droid**, **Devin CLI**, or **Amp** is working, instead of waiting for the turn to finish or switching to the terminal to steer. (PR #1011)
- Run a single-line shell command from **Chat** on Antigravity CLI, Claude Code, and Codex Agents: tap the **!** button beside **+** in the expanded Composer to enter Command Mode, type the command in monospaced text without leading `!`, and send it directly to the Agent's shell mode while preserving any normal chat draft. (PR #1000)
- See a Checkout's commits in **Changes**: switch to **History** at the top to scroll its latest 500 commits, newest first, and open one to read its message and the files it changed, with each file's diff. Long-press a commit, or use **More** in its detail, to copy its hash or message or to insert a reference to it into the Composer. The latest commit under the Checkout's name opens too. (PR #997)

### Changed

- Tidy the **Usage Limits** sheet on iPhone and the **Usage Limits** page on iPad. Programs whose limits you turned off no longer get a card, and a Host with every limit off shows one **Usage Limits are off.** row that opens its settings. Each window now reads its name and percentage on one line with a full-width bar and its reset time under it, so the columns no longer shift with a long name or a missing reset time. Antigravity CLI's windows are grouped under **Gemini** and **Claude & GPT**, and their names (**5-hour**, **Weekly**) are translated like other windows. Each card reads **Updated** with the reading's age, and the note on Hosts sharing an account moved to the bottom. Grouping needs Host Helper 0.5.23 on the Host. (PR #1116)
- Show which Claude Max plan a Host is signed in to: the plan beside **Claude Code** in **Usage Limits** reads **Max 5x** or **Max 20x** instead of **Max**. Needs Host Helper 0.5.23 on the Host. (PR #1116)
- Streamline first-time Host onboarding: the empty **Agents** screen now opens **Scan to Pair**, **Add Manually**, **Setup Guide**, and **Try Demo** directly alongside a top-right **Settings** button; **Setup Guide** covers **Herdr TUI**, **Herdr Core**, **Tmux**, and **Rex** across **macOS**, **Linux**, and **Windows** with wrapped commands, a sticky action footer, and a focused server-install mode when opened from a connected Host; **New Host** and Host detail add inline **Copy Device Key**, **Switch to Password**, **Add Overlay Network…**, and manual **Rex** addition; **Scan to Pair** waits for **Enable Camera to Scan** before requesting camera access and uses the system paste button; and empty **GitHub** and **Usage** tabs show **Add Host** buttons while hiding unused Usage filters.
- Complete Simplified Chinese (`zh-Hans`) localization coverage across Host setup, onboarding, pairing, overlay networks, and preflight messages, and reorganize the README and documentation quick-start guides around all four backends and overlay networking.
- Open **Chat** and reach earlier messages much faster on a slow connection with Claude Code, Codex and Antigravity CLI. Chat downloads each turn's prompt and reply first, with its steps listed but their long output left on the Host, so the latest turns show sooner and a turn of many tool calls no longer has to download all of its output before the messages above it show. Opening a step still reads its full output. Needs Perl on the Host, which macOS and most Linux systems include; Hosts without it load Chat as before. (PR #1108)
- Update the SSH library to a current libssh2 snapshot and OpenSSL 3.5.10, the long-term support release (OpenSSL 3.6 is no longer supported). Post-quantum key exchange (`mlkem768x25519-sha256`) with OpenSSH 9.9 or later no longer fails one handshake in 256, which made Heeler quietly connect a second time, and libssh2's fixes for packet length checks, rekeying and clearing key exchange secrets come with it. (PR #1110)
- Send from **Chat** whenever the terminal's Composer could. Every hold that is **Chat**'s own now comes with **Send Anyway**, which sends the message as the terminal would: an Agent's input box in shell mode, off screen, disabled, or under a dialog or menu, a terminal showing another conversation, and text such as a message starting with `!` or a word that exits the Agent. `/compact` goes while the Agent works, queued in Codex until its task ends, and Grok Build waiting on a subagent or a background task no longer holds a message. **Chat** still waits while the Agent is Blocked. (#1005; PR #1086)
- Show **Chat**'s connection state in the title instead of a banner under it: **Not Connected**, **Host is slow…** with the time to the next try, and **Updating session…** while a conversation that failed to read over a dropped link is read again. A read that fails for another reason shows **Read Failed**, and tapping the title gives the reason and **Retry**. **Send** shows a spinner while the Host reconnects. (PR #1087)
- Move **Detect Again** in **New Agent** to the right of the **Agent** heading, in place of its own row under the **Agent** menu. It also takes the place of the **Retry** row when detecting Agents fails, and dims while Agents are being detected. (PR #1096)
- Close an Agent from **More › Agent › Close Agent**, or from its row in the **Agents** list by swiping or with the context menu, without a confirmation when no turn is running and **Resume** can bring its conversation back. Heeler still asks first while the Agent is Working or Blocked, when **Resume** can't list its conversations on that Host, or when the Agent is the last pane in its Workspace, since closing it closes the Workspace too. The **Close Agent** dialog now says what closing loses instead of "This can't be undone". (#1027; PR #1080, PR #1115, PR #1119)
- Renew an expired or missing SSH certificate from wherever its Host keeps you waiting: **Chat** while the Host is offline, an ended **Agent** or **Shell** terminal, the **Console** when every offline Host waits on the same certificate, and a Host's connection details even when something else stopped it first. The Host reconnects once the certificate is in, and an ended terminal reattaches by itself. A Host waiting on a certificate says so in its status and shows a key button in **Hosts**, and **Settings › SSH Identity** gains **Clear Certificate**, which removes a stored certificate and keeps its profile. (PR #1069)
- Speed up **Usage**'s **Directories** breakdown and drill-down pages by caching derived report states, directory aggregations, and locale formatters, virtualizing breakdown list rows, replacing per-row `GeometryReader` and `ViewThatFits` passes with `Canvas` and cached-width text measurement, and deduplicating breakdown row evaluations. (PR #1067)
- Group **Usage**'s **Directories** breakdown by Git repository, so a repository's worktrees and the folders inside it add up to one row under its main checkout instead of a row each, including worktrees you have since deleted. Tap the repository to see which folders its usage came from. Needs plugin 0.12.0 or Host Helper 0.5.19 on the Host. (PR #1062)
- Offer **Send Anyway** when **Chat** holds a message because the Agent's input box already has text, such as a draft, a message **Stop** put back, or an **Oh My Pi** predicted prompt read as a draft. Your message is added to that text and both are sent as one. (PR #1059)
- Speed up **Usage Limits** loading across Herdr TUI, herdr-core, tmux, and Rex Hosts by decoupling host-side limits refreshes from transcript scanning with progressive per-provider updates and batched macOS desktop probes, reading `limits-snapshot.json` directly over SFTP with a fast `--limits-only` fallback, pre-warming limits on Host connect, reusing ephemeral SSH connections across polls, and keeping cached unavailable states steady while refreshing.
- Pause music and other audio while **Voice Input** is recording and resume it when recording ends, instead of playing it over your voice. Recording also starts sooner: Heeler readies the speech recognizer while the microphone opens, and music playing on the iPhone speaker stops at once instead of fading out first. (PR #1052, PR #1095)
- Show the folder each directory sits in under its name in **Usage**'s **Directories** breakdown, with your home folder written as `~` and leading folders shortened to their first letter when the row is narrow, as in **Agents** (`~/D/worktree/Heeler`), so worktrees and same-named directories can be told apart instead of every row reading `/Users/…/Documen…`. (PR #1050)
- Speed up sending messages from **Chat** across Herdr TUI, herdr-core, tmux, and Rex Hosts by prioritizing interactive SSH traffic, reducing background host polling and process inspection churn, parallelizing preflight checks with short-lived process identity caching, reusing warm tmux and herdr-core send handles, and avoiding false undelivered locks.
- Touch and hold a message in **Chat** to select its text right where it is, instead of a menu over a shrunken preview of the whole message. The word under your finger is selected with handles you can drag across paragraphs, and the menu above the selection offers **Copy**, **Copy Message** for the whole message, and previews of its images and videos. (PR #1034)
- Separate **Model** and **Effort** into sibling menus under the **Chat** header title pill, allow selecting model and effort anytime (queuing changes while an Agent is working or switching settings and applying them automatically once idle), and keep the open header menu from refreshing, jumping back to the top, or closing on background Agent updates. (PR #1015)
- Widen the keyboard-dismissal grabber along the top edge of the **Composer** card so it is easier to see and pull down. (PR #1014)
- Match the **Usage** tab's header spacing and scroll-to-inline bar transition to the **GitHub** tab, so its status subtitle (such as **Refreshing** or **Updated**) sits cleanly below the **Usage** title and crossfades into the navigation bar on scroll. (PR #1012)
- Show a zero-jitter shimmer loading state in **Usage** before data arrives across compact and wide layouts, and speed up **Usage** loading by roughly 10x with parallel multi-core transcript scanning, byte-level prefiltering, selective checkpoint reads, stale-while-revalidate disk caching, persistent plugin resolution, adaptive refresh polling, and lighter SwiftUI chart and calendar rendering. (PR #1010)
- Speed up **Host Helper** installation, updates, and health checks on Linux and macOS Hosts by streaming a pre-compressed `helper.zlib` bundle in a single SSH command, reusing active Host SSH connections, confirming LaunchAgent startup through a readiness marker instead of waiting on a second poll, and scoping post-install refreshes to the updated Host. (PR #1009)
- Speed up interactive terminal rendering, typing, scrolling, and weak-network responsiveness across Herdr TUI, herdr-core, tmux, Rex, and Windows Hosts by prioritizing interactive SSH and WebSocket traffic, pipelining terminal attaches and paints, coalescing output bursts and credits with Ghostty backpressure, sharing the terminal renderer runtime, and sharding terminal pool lifecycle and SwiftUI observation. (PR #1008)
- Speed up app launch, Host connection, and **Chat**, **Changes**, **GitHub**, and **Usage** loading by flattening the launch view hierarchy, deferring non-essential startup work and disk cache pruning off the main thread, caching SSH keys and winning Host routes, pipelining protocol handshakes, and verifying cached **Chat** transcripts in a single SFTP handle. (PR #1007)
- Send slash commands directly from **Chat** even when they are not in the `/` menu, and unlock `/compact`, Host skills (including `/swarm`), and direct slash commands for Antigravity CLI on macOS and Linux Rex Hosts without requiring **Send Anyway** or switching to the terminal. (PR #1000)
- See what each of a Workspace's terminals and Agents shows when you tap the handle on a terminal's edge or choose **Terminals** from the **More** menu at the top of an Agent or terminal: a full-screen grid shows each one's screen, read again every few seconds while the grid is open, with an Agent's status or a shell's directory or running command under it, and a **Chat** mark on each Agent that opens on Chat. Tap one to open it, or **+** for a new terminal. It replaces the small list that grew out of the handle or dropped down from the header. (PR #998)
- Hide the **Connecting to the Host…** banner below the **Chat** header while a Host is connecting or reconnecting, since the header title already shows the reconnecting spinner and status. (PR #996)
- Tap a Snippet in the **Snippets** sheet to insert it into the active input and close the sheet, and touch and hold a Snippet for **Edit** and **Delete**. Tapping a row while **Edit** mode is active still opens its editor. (PR #994)

### Fixed

- Open **Chat** again for Agents on Linux Hosts that have Perl. The script Heeler runs there to read an Agent's environment, open files and arguments failed to compile, so **Chat** showed **Can't Tell the Conversation** instead of the Agent's conversation. (#1101; PR #1118)
- Keep a repository's linked worktrees in its **By Workspace** card when no Agent runs in the main checkout. The card stays under the main checkout's Workspace while it is open, and under the repository's name when it is not. (#1109; PR #1117)
- Discover Agents installed in `~/.local/bin` or Homebrew paths across **Herdr Core**, **Tmux**, and **Rex** Hosts by running discovery and launches in a login-interactive shell (`-lic`).
- Detect Linux **Rex** installations before their first server start via systemd units, standard binary locations, and `PATH`, and guide recovery toward starting a personal Rex server (`rex server install` or `rex server start`).
- Keep cold-starting **Tmux** and **Herdr Core** and discovering Agents over SSH working on Hosts whose `.bashrc` auto-execs `tmux` by falling back to a non-interactive login shell (`-lc`) and `/bin/sh` with stdin closed.
- Show a pasteable `HERDR-PAIR:...` code inline in `heeler-pair` on small terminals (such as `80x24`) instead of stopping at a resize prompt, align the clipboard hint with the platform, and note `--address` when only private LAN/VPC addresses are detected.
- Show accurate authentication failure headlines and recovery actions in **New Host**, and dismiss the keyboard interactively or with the keyboard **Done** button while editing Host connection details.
- Keep the connection to a Host whose SSH server can't start SFTP, such as one without `sftp-server` installed. Browsing folders in **New Workspace** kept loading until it timed out and dropped the Host's connection on every try; now it fails at once and the Host's terminals stay connected. (PR #1110)
- Say why **New Workspace** can't list a Host's folders instead of showing an internal code such as `sftpUnavailable` or `channelFailed`. On a Host whose SSH server offers no SFTP, it says to install or turn on SFTP, and **Try Again** asks the Host again instead of repeating its last answer. (PR #1112)
- Show the folders when you open **New Workspace** again in **New Agent** or **New Terminal**. After you went back from browsing folders and opened **New Workspace** a second time, the browser stayed empty, with no folders, spinner or error. (PR #1112)
- Keep an **Oh My Pi** question card in **Chat** going when an answer wraps onto more than one row. A long **Other** answer, one-line text answer or note stopped the card with "The dialog didn't respond the way Heeler expected", and a form that opens with intro text showed "Heeler doesn't know this question's layout" on its **Submit** page instead of **Review answers**. (#1097; PR #1100)
- Answer Claude Code's side notes and Antigravity CLI's feedback survey. Sending a note's choice number, such as **1** for **Learn more** or **0** for **Dismiss**, from the Agent's Composer now picks it instead of queuing the number as a message, and **Chat** shows the note in the strip over the Composer, where tapping it lists its choices. Antigravity CLI's **How's the CLI experience so far?** survey shows there too, and while it takes the place of the input box a message waits with a reason instead of being lost. (#1091; PR #1103)
- Show a Claude Code question in full in **Chat** after you leave the Agent's terminal with the keyboard up. The terminal kept the keyboard's height after you left, so the top of a long question stayed cut off and **Chat** showed only its options under "The top of the question is off screen." (PR #1102)
- Keep an Agent at the full landscape width when you rotate an iPhone with the Composer's keyboard up. The Agent stayed at the width of the rotation's in-between layout, 45 columns on an iPhone 17e, until the keyboard went down, and **Chat** read it that narrow after you left the terminal. (PR #1107)
- Fill the Agent's terminal and the Composer down to the bottom of the screen on an iPad with the floating keyboard. Coming back from **Chat**, opening the Composer, or switching from the tools keyboard back to the iOS one left a blank band under them the height of the docked keyboard. (PR #1111)
- Answer a Claude Code question from **Chat** while the terminal's selection is on **Type something.** Claude Code 2.1.332 and later draw that empty row without its cursor, so **Chat** took the placeholder for typed text and refused every answer with "The dialog holds text typed in the terminal." (PR #1102)
- Bring the tab bar back with the list when you swipe back from an Agent on an iPhone. It fades in as the list slides in, instead of appearing about half a second after the list has settled. (PR #1094)
- Make the spinner on **Chat**'s **Retry Now** button visible while it tries again after a read timeout. In Dark Mode it was nearly invisible against the white button. The spinner on **Retry Now** and **Check Again** now takes the color of the button's label. (PR #1083)
- Stop **Usage Limits** from switching Claude Code, Codex, or Antigravity CLI to **Unavailable** for about a minute on a Mac or Linux Host that Heeler reaches through more than one Server. A tmux server or Herdr Core started without those programs on its `PATH` answered that they were not installed, and that answer replaced the reading the Host's other Server had just made. The Host now reads each program's limits through the Server that can find it. Needs Host Helper 0.5.21 on the Host. (PR #1088)
- Keep the last **Usage Limits** reading on screen when a refresh comes back without one. A failed request, a program the Host could not find, or a keychain the Host could not open replaced a reading whose windows had not reset yet with **Unavailable**. Heeler now keeps that reading until its windows reset or the account answers again, such as after signing out, and its details read **Waiting to retry** once the retry time has passed. (PR #1088)
- Keep a connected Host working after a file read in **Chat** times out or is cancelled on a slow link. The read gave up the SFTP channel **Chat** shares, and the next read waiting on that channel was taken for a lost SSH connection, so **New Agent** showed "The Host is not connected." and **Retry** kept failing until you reconnected the Host. (PR #1089)
- Mark a kept **Usage Limits** reading as **Last reading**, and stop keeping it once the Host has said for 30 minutes that it needs you: a program it cannot find or that is too old, or a keychain that needs your login on the Mac. The reason then shows instead of an old percentage. The Usage widgets follow the same rule when they refresh in the background, where a read the Host could not make used to replace the windows with the reason at once. (PR #1092)
- Say **Reset · usage unknown** once for a window that has reset in the large **Usage Limits** widget. With one or two programs shown, the line under the window repeated it. (PR #1093)
- Keep an open menu in a sheet steady while Agents work, such as the **Server** menu in **New Agent**. Each update to the **Agents** list dimmed the whole menu for a moment. (PR #1096)
- Keep **New Agent** from starting on a Server that is not there. In the **Server** menu, a Server that is unavailable, such as a Herdr Core that is **Not running**, is dimmed with its state under its name and can't be chosen, and **Check Again** at the end of the menu checks it right away and keeps the menu open, so the result shows there, with a spinner next to **Server** while it checks. While the chosen Server is unavailable, its fields give way to a notice that says what is wrong and what to do, with **Check Again** to check it right away and **Details** for the full reason, and **Start** stays off. The form also checks unavailable Servers again each time it opens. Before, a stopped Herdr Core could be picked, and **Start** made the worktree before failing to start the Agent. (PR #1096)
- Tell you when a step-ca Certificate Authority does not issue the principals a Certificate Profile asks for. step-ca ignores **SSH Principal(s)** for an account that is not an admin of its provisioner and signs the account's own names, which Heeler saved as a success, so the Host then failed with a plain authentication error. **Add Certificate Profile** now stops and names the principals the CA issued, and a profile in **Settings › SSH Identity** notes the ones its certificate lacks. When the CA needs a principal for your account, the error says to enter one in **SSH Principal(s)** instead of "The Certificate Authority rejected the request (HTTP 400)". (#1078; PR #1082)
- Keep an open menu steady while the Agent is Working. The Composer's **+** menu, Direct Input's **More** menu, and the **More** menu at the top of an Agent redrew about once a second, so their items dimmed and came back for as long as the menu stayed open. (PR #1084)
- Show a Claude Code question in **Chat** while **Chat about this** has the focus. Chat fell back to the **Waiting for Input** card with "The options do not start at 1, so the list may be scrolled." although the whole question was on screen, and Claude ignores the answers' digits from that row, so the card's buttons did nothing. Chat now shows the question and reaches your answer from there with the arrow keys. (PR #1081)
- Stop the **Waiting for Input** card in **Chat** from typing an option's digit into a Claude Code question's **Type something.** field. The card offered that row as a button, which only moved the focus into the field, and every tap after it added the digit to your answer. The card now has buttons for the answers only, and keys while the field has the focus. (PR #1077)
- Stop the **Agents** and **Terminals** lists on iPhone from briefly flashing their search bar and collapsing it when navigating back from a restored detail view or after reconnecting.
- Recognize Antigravity CLI's input box, status trays, and dialogs in **Chat** when a theme (such as a seasonal theme) draws gradient horizontal rules or multi-color dialog titles.
- Deliver an image sent on its own from **Chat** or the Composer to Claude Code on a Rex or tmux Host, and a message with a line that ends in an image file name such as `logo.png`. Claude Code reads such a paste for images before showing it in its input box and dropped the Enter that arrived meanwhile, so the image stayed there unsent and **Chat** said **Not delivered**. Heeler now waits for the paste to show before pressing Enter. (PR #1065)
- Install and update the **Host Helper** on a Host whose login shell is fish, which failed with `Unexpected ')' for unopened parenthesis`. (PR #1062)
- Show costs of $10,000 or more in full in the iPad **Usage** **Breakdown** table instead of cutting them off. (PR #1062)
- Stop showing the terminal keypad or unreadable waiting card in **Chat** while a newly started Antigravity CLI Agent is signing in or a Rex Host is confirming its initial session before presenting the folder trust prompt. (PR #1061)
- Keep a card in **Chat** for a Claude Code question too tall for the terminal, as with the keyboard up, instead of dropping it for the Composer. Its top is off screen, so the card shows the rows that are on screen with a button per option, or keys while **Type something.** has the focus. (PR #1039)
- Tap a Host file path in the question or plan a **Chat** card shows to open it, as in a message. (PR #1040)
- Keep the software keyboard open, match the Composer card height, and offload audio/speech setup off the main thread when starting or stopping on-device **Voice Input** in **Chat**, eliminating the mid-air freeze and sudden height jump. (PR #1042)
- Open **New Agent** on the directory a new worktree was last started from, instead of on that worktree's Workspace, so the next Agent can start another worktree of the same repository right away. (PR #1051)
- Keep the floating Back, Chat, Terminal, and More header controls visible and tappable on iOS 18 across Agent terminal, Chat, shell terminal, and loading detail screens by hiding the overlapping navigation bar when controls float while preserving status-bar contrast and iOS 26+ behavior. (PR #1048)
- Show the Antigravity CLI folder trust prompt immediately in **Chat** when starting a new Agent on a Rex Host, instead of falling back to the unavailable terminal prompt or an unreadable waiting card while waiting for initial status. (PR #1049)
- Show errors recorded on Antigravity CLI `PLANNER_RESPONSE` steps (such as provider stop or stream EOF failures) and invalid tool call results in **Chat**, keep failed turns and subagents from being marked completed or interrupted, and allow screen checks to retire finished background tasks when an Agent reports an error. (PR #1047)
- Move unsent text typed into a **Chat** question or prompt card into the Composer draft (preserving any existing draft) if the card disappears without being answered through the card. (PR #1044)
- Keep an Agent's explanation written before a question visible above the question in **Chat** instead of folding it below, and keep a turn with an unanswered question from folding while the Host reports it idle. (PR #1043)
- Stop herdr requests over SSH from waiting an extra round trip for their forwarded channel to close before returning the reply, cutting one RTT per request while still closing channels cleanly in the background. (PR #1045)
- Hide the **Back** button at the top of an Agent, its **Chat** or a terminal along with the header when you choose **Collapse** from its **More** menu, and bring it back with **Expand**. It stayed on screen, so on a terminal **Collapse** seemed to do nothing. Swiping from the edge still goes back, and so does a terminal's **More** menu beside the input row. (PR #1041)
- Close a Rex Workspace along with its last Agent or terminal, instead of leaving an empty session behind in Rex. (PR #1033)
- Keep the open **Chat** header **Model** and **Effort** menu from refreshing or jumping back to the top when the title pill or a Rex terminal title updates in the background. (PR #1024)
- Stop pulling down Notification Center or the Lock Screen and swiping it back up from leaving **Chat**'s Composer raised above the bottom of the screen with an empty gap underneath: `TerminalKeyboardInset` now rejects positive keyboard frames when no keyboard responder is active in the window, reconciles stale keyboard layout-guide geometry across scene activation and hide transitions, and restores mismatched heights when returning with an active keyboard. (PR #1020)
- Keep the **Agents** list steady while a Host connects and loads its live Agents: hydrate cached Agents before the first frame, preserve Rex rows until foreground detection finishes, keep **By Workspace** repository cards and branch names intact until git checkouts resolve, and keep row ordering, typography, and layout geometry stable across the cached-to-live transition. (PR #1019)
- Keep **Chat**'s Composer resting at the bottom of the screen when no keyboard is shown by ignoring non-local keyboard notifications, settling zero-height and completed keyboard frame/hide transitions, re-checking keyboard geometry after scene activation, and avoiding an extra input-view reload while dismissing the Composer keyboard. (PR #1016)
- Stop switching from a focused **Chat** session to a **Blocked** session via the bottom switcher from leaving the keyboard grabber, tools, and dismiss buttons visible with no keyboard on screen. (PR #1016)
- Keep the system keyboard up and responsive when toggling Command Mode (`!`) in **Chat**, avoiding composer view teardown, keyboard dismiss-and-reappear flicker, and full chat surface redraws on each switch. (PR #1018)
- Preserve cached **Usage Limits** across refreshes instead of overwriting them with mid-refresh snapshots, and show a loading state (**Reading…** with a spinner) instead of **Unavailable** while unread or expired limits are refreshing. (PR #1017)
- Read where an Agent is now in **Changes** after its shell moves to another directory with `cd` on a Herdr TUI Host: opening Changes, pulling to refresh or **Try Again** checks the Agent's directory, where Changes kept reading the old one until Heeler restarted. (PR #1004)
- Stop a renamed file's diff from saying twice where it was renamed from. (PR #1004)
- Keep a long file name readable in **Changes**: its folder is left out when there's no room for it, where it shrank to a single letter. (PR #1004)
- Stay on the Agent when you open **Changes** again on an iPhone. Going back from Changes and opening them a second time closed the Agent and showed the **Agents** list. (PR #1004)
- Show Antigravity CLI's step checklist in **Chat**, and **Copy Session ID** for Devin CLI and Droid, in Japanese and Chinese. (PR #1004)
- Keep SSH, ZeroTier, tmux, and Rex connections reliable across reconnects, host key replacement, and window moves, fixing teardown crashes, stalled pane readers, and orphaned session cleanups. (PR #1002)
- Fix reliability and accessibility across **Chat**, **Changes**, **Files**, **GitHub**, **Settings**, **Presets**, **Notifications**, **Voice Input**, and **Widgets**, including smoother conversation preview scrolling, safer downloads and preset deletion, accurate revoked notification and Rex Host Helper status, and VoiceOver labels in **Skills** and **Changes**. (PR #1002)
- Stop multiline Snippets from truncating with "…" right after the first line break in the **Snippets** sheet and tools keyboard; untitled Snippets now wrap across up to three lines in the sheet and two in the keyboard pane. (PR #994)
- Stop the **Agents** list from flipping running Agents to **Saved** and jumping them to the bottom during weak-network drops or background suspension; recovering Hosts now hold their rows in place for 15 seconds, keep each Agent's last status and order if reconnecting takes longer, and refresh automatically once the connection returns. (PR #995)
- Show Claude Code's Usage Limits for a Mac reached as a Herdr Core, tmux or Rex Host. They said they needed your own login on the Mac, even while you were logged in there. Needs the updated Host Helper (0.5.18), and someone logged in at the Mac's desktop. (PR #993)

## [0.1.26]

### Added

- See Antigravity CLI's live step checklist (`update_steps`) over the Composer in **Chat**, with each step's progress and status (`done`, `in_progress`, `pending`, `skipped`, `failed`), fold it to one line, or tap to open the full list; `update_steps` rows in the timeline also show their progress and checklist. (PR #991)
- See what each project cost on one day: a day opened from the **Usage** calendar lists its directories and models, one row per directory with a bar split by program, and **Breakdown** on the Usage tab follows **Today**, **7 Days** or **30 Days** like **Programs**, with its rows sorted by Est. Cost or Tokens, whichever you show. On an iPad's wide layout, the breakdown table follows the selected day. Needs the updated Heeler plugin, or the updated Host Helper on herdr-core, tmux and Rex Hosts; until then Usage keeps the 30-day lists and says which update they need. (PR #982)
- Keep an unsent draft, and text typed into a question card such as **Other**, when Heeler quits or crashes: it comes back when you open the Agent again, until you send it, for up to 30 days. Attached images don't come back. (PR #981)
- See which shells are running a command in the **Terminals** list: a shell's row shows the command, such as `npm run dev`, beside its title once it has run for a second, and a collapsed Workspace or Host counts its running shells. On Rex Hosts it shows the program, such as `make`. Herdr TUI Hosts don't report it.
- Resume a Pi, Oh My Pi, Grok Build, OpenCode, Droid, Devin CLI or Amp conversation saved on a Host from **Resume**, beside Claude Code, Codex and Antigravity CLI conversations, and switch a running Oh My Pi, Grok Build, Droid or Devin CLI Agent to another of its conversations from **Chat** with `/resume`. Pi, OpenCode and Amp only open their own pickers for that, so their Agents switch from the terminal. Amp lists the threads started on that Host, which takes a connection to Amp's servers. (PR #978)
- Turn on **Detailed Alerts** for a Herdr TUI Host in **Settings › Notifications** to see which Agent a notification is about: its title names the workspace and tab, and its body the status, Agent kind and launch folder, such as `Done · Claude in ~/project`. It is off by default and needs the updated Heeler plugin on the Host. (PR #429)
- See what's new after an update. At most once a week, the Agents and Terminals lists show a sheet with up to three new features that work with your Hosts, each with a short video or picture; **Try It** opens Resume. It waits until you're back on the list, and skips an opening from a notification or Live Activity. **Settings › What's New** keeps every feature, and **Chat** shows a one-time tip for `/resume`. (PR #973)
- Read an issue's or pull request's comments in its **GitHub** detail, under the description, with their pictures and videos. The newest 50 show; tap **See Earlier Comments on GitHub** for the rest. A pull request's reviews and their line comments still open on GitHub. (PR #972)
- Open an HTML file in **Files** as a web page, such as a report an Agent wrote, instead of reading its source. Choose **View Source** from the **More** menu to read the HTML, and **View Rendered** to go back. Pictures and styles the page loads from other files next to it don't show; ones written into the page do. Links to websites open in your browser. (PR #967)
- Resume a Claude Code, Codex or Antigravity CLI conversation saved on a Host. Choose **Resume** from the Agents tab's **+** menu or under **No Agents**, or press ⌥⌘N, to see the Host's conversations from the last 30 days grouped by directory, read one, and resume it in the Workspace already open at its directory, or in a new one there. A conversation that an Agent already has open opens that Agent instead. (PR #966)
- Switch a running Claude Code, Codex or Antigravity CLI Agent to another of its conversations from **Chat**: type `/resume`, pick a conversation and read it, then switch. The Agent switches in its own terminal and Chat follows, noting the conversation you left, or says so when it can't confirm the switch and offers the terminal. Not offered on native Windows Hosts. (PR #966)
- Read the new [Herdr page](https://heelerapp.com/herdr) on the website, on using Heeler with Herdr TUI and the Herdr desktop app, and the new [Agent Notifications guide](https://docs.heelerapp.com/notifications) in the docs, in English and Chinese. (PR #958)
- Open an Antigravity CLI Agent's **Chat** on macOS and Linux Rex Hosts before its first conversation. Answer its folder trust prompt from a card, send the first message from Chat, and answer its approvals there afterwards instead of switching to its terminal. Commands still go through the terminal. (PR #956)
- See Claude Code's notices, such as a plugin's messages, in **Chat** as small gray lines, and tap a command's output that ends in "…", such as `/context`, to see all of it. (PR #946)

### Changed

- Price `gpt-6-astra-healthcare`, `gpt-6.1-sol-healthcare`, `gpt-6.2-astra-healthcare` and `gpt-6.2-sol-healthcare` in Token Usage, and use the current, higher rates for `gemini-4-argon`, `gemini-4-carbon`, `gpt-5.6`, `gpt-5.6-sol` and `gpt-daybreak-blue-latest`. `claude-opus-4-8` Fast mode, which Anthropic removed, is no longer priced (price table 2026-12-03, in plugin 0.11.0 and Host Helper 0.5.17). (PR #984)
- Find **New Agent**, **Rename Agent**, **Rename Workspace**, **Worktree Details** and **Close Agent** under **Agent** in the **More** menu at the top of an Agent's detail, so **Chat** offers them without bringing up the keyboard. The Composer's own **More** button is gone: its **Skills** and **Snippets** are in the Composer's **+** menu, and **Terminals** in the top **More** menu takes the place of **Open Terminal**. **Terminals**, **Changes** and **Files** sit side by side at the top of that menu, so it fits without scrolling.
- Show the Terminals and Agents lists waiting for a Host to connect, reconnect or list what it runs as the link from your iPhone or iPad to the Host that an Agent detail shows, with no buttons under it and no search field above it, where they showed a spinner with **Show Host Issues** and **Retry**. Tap the Host's status in the corner to see what went wrong or retry. (PR #968)
- Show the buttons under **No Agents**, **No Hosts**, **No Terminals** and **Agent Gone** as the capsule buttons on **Chat**'s status screens, with **New Agent**, **Add Host** and **New Terminal** first. The Agents tab's **+** menu also offers **New Terminal**. (PR #966)
- Find the website at [heelerapp.com](https://heelerapp.com) and the docs at [docs.heelerapp.com](https://docs.heelerapp.com). Links to the old addresses open the same page there, and the app's docs links use the new address. (PR #958)
- Show a Devin CLI or Droid conversation's session ID in the **Chat** header title beside the model, with **Copy Session ID** in the **More** menu, instead of in a separate strip below the header. (PR #957)
- Show every status in the Dynamic Island with its count, and the computer's letter when you have two or more computers. Touch and hold shows up to three Agent cards and the rest counted by status. With several computers, the one with an Agent that needs you shows first; otherwise the one that changed most recently. (PR #848)
- See up to two Agent tasks on a Host's Lock Screen Live Activity, with the remaining Agents counted by status in the footer. Tap a task to open its Agent. (PR #848)
- Read a **Chat** turn's text before its image thumbnails: a thumbnail waits while the Chat reads its conversation, showing a spinner in its place. Tap a thumbnail that is still loading to open the image at once; its read goes before every other thumbnail. (PR #951)

### Fixed

- Stop the **Terminals** list from briefly flashing **Connection Paused** when returning to the app after background suspension, or flashing **No Terminals** while a newly added Host or another Server on the same Host is still connecting; it now stays on the Host connecting state until terminals arrive or every Server settles. (PR #992)
- Keep **Chat** open for every Chat-supported Agent when **Chat** is chosen, even while a Host is still connecting or slow to answer, when a conversation cannot be identified (including Antigravity CLI on a Rex Host), or after a core restarts. **Chat** now shows the matching status screen with **Retry Now** / **Check Again** and **Show Agent Terminal** instead of falling back to the terminal or getting stuck on **Looking for the conversation…**. (PR #990)
- Show an Agent's terminal when its detail opens on the terminal and switches to **Chat** and back before the terminal appears, such as a new Antigravity CLI Agent while Heeler looks for its conversation. It stayed on **Connecting…** until you left the Agent and came back. (PR #990)
- Open an Antigravity CLI Agent's **Chat** before its first message when `agy` starts with arguments, such as a launch preset's `--dangerously-skip-permissions`, on Rex and Herdr Core Hosts on macOS and Linux. It showed the terminal until the first message went in from there. (PR #990)
- List Kimi CLI in **New Agent** on a Herdr TUI Host when the Kimi Code installer put `kimi` in `~/.kimi-code/bin`, where only your shell's startup files find it, and offer its Launch Presets there. (PR #987)
- Keep a harness on a Host's **Accounts** screen after you rename its Default Account or name its Folder Variable, such as Kimi CLI with `KIMI_CODE_HOME`. It disappeared when you came back unless you had added a second Account, though the change was saved. (PR #987)
- Show the same fields in **Settings › Agent List Fields** as the Agents list while a Herdr TUI Host's fields are still loading, such as on a slow link. Settings showed Heeler's own fields until they arrived, while the list already used the ones from the last connection, so a choice looked lost when Settings then switched. (PR #980)
- List Agents installed with npm, such as Codex from `npm i -g @openai/codex`, under **New Agent** on a Herdr TUI Host when Node.js comes from nvm, fnm, Volta or another version manager, or npm installs into a prefix of its own. They were missing even though they ran in the Host's terminal. (PR #975)
- Show what a new Droid Agent is waiting for in **Chat** on herdr-core, tmux and Rex Hosts: its folder trust prompt or sign-in, then its new session, which Droid confirms up to half a minute later. Chat asked you to install Heeler's Droid hook although it was installed, and followed the session only after you tapped **Check Again**. (PR #979)
- Find a conversation in **Resume** by the prompt shown as its title when it has no title of its own, such as a Grok Build conversation started with `grok -p`. A search matched only the rows shown before it; it now reads the others' prompts first, with a spinner until it finds a match. (PR #979)
- Show a conversation as free in **Resume** once its Agent switches to another. It still offered **Open in Agent** for the conversation the Agent had left: when the Agent was started from **Resume**, on herdr Hosts after a switch from **Chat** until the Agent's next prompt, and on Rex Hosts after a switch from **Chat**. (PR #978)
- Show a message you sent from **Chat** where the Agent took it in the conversation when you come back to Chat after the Agent wrote a lot while you were away, such as a turn with several screenshots. The message stayed below the newest reply with "Sent. It hasn't appeared in the conversation yet." though the Agent had received it.
- Resume a Claude Code or Codex conversation whose directory is gone from the Host, such as a worktree you removed. Heeler asks before it creates the directory again, empty, then resumes the conversation there. On a Rex Host, Resume said "This directory no longer exists on the Host" instead.
- Show an Agent's new title in its **Chat** header and the Agents list as soon as its terminal title changes on a Herdr TUI Host, such as after switching a Claude Code Agent to another conversation with `/resume`. The title of the conversation it left stayed until the Agent's status changed or the Host reconnected. (PR #974)
- Read a long web address under **Links** without hyphens that are not part of it. The address now wraps at the edge of its row, and **Copy Link** still copies it exactly. (PR #970)
- Load **Chat** again on the next read when the SFTP channel it reads the conversation through fails, showing **Connection dropped** meanwhile. Chat said "The conversation file cannot be read" with "SFTP status 0" and advice to check the file's permissions on the Host, which were never the cause, and kept reading over the channel that had just failed, so the error could repeat until the channel closed on its own. (PR #960)
- Show a Claude Code background command that is still running above the Composer in **Chat**, even when it started so long ago that Chat has not loaded the message that started it. In a long, busy conversation, a server or driver started earlier could keep running with nothing listed. (PR #964)
- Show a reply's formatting, such as bold text and lists, when you read a conversation under **Choose a Conversation** in **Chat**. The preview showed Markdown's marks, such as `**`, as text. (PR #966)
- End a web address an Agent writes in **Chat** without Markdown where the address ends, before punctuation such as `）`, `。` or `，` and the words after it. In Chinese text the link took in everything up to the next space, so tapping it opened a page that doesn't exist. (PR #955)
- Show **No Messages Yet** in about 2 seconds when you open **Chat** for a Claude Code Agent you just started on a Rex, tmux or herdr-core Host, instead of **Looking for the conversation…** for about 14 seconds on a Host with many projects, and show the reply to a message sent meanwhile soon after Claude Code saves it. The banner saying Claude Code saves the conversation once it has a first message no longer shows above it. (PR #954)
- Keep Heeler responsive while a **Chat** on screen spends several seconds reading, such as over a slow connection. Work waiting for it could pile up until the app froze for seconds at a time. (PR #954)
- Expand a step or notice at the bottom of **Chat** on the first tap right after making the text size larger. The tap registered, but the row stayed drawn collapsed until you scrolled it away and back. (PR #953)
- Keep the link from your iPhone or iPad to the Host moving while an Agent detail shows **Loading Agents…** right after launch, and let its change to a solid line with a ring on the Host draw. On a Rex Host its dots froze for about half a second while the Agent detail was being built, and the status could stay dim. (PR #947)
- Show each folder's own contents in **Files** and **Choose a Folder…** after a listing was cut short over a slow connection, for example by closing **Choose a Folder…** under **Accounts** while it loaded. The next folder Heeler listed could show names from the unfinished one mixed in with its own. (PR #945)
- Clear "Sent. It hasn't appeared in the conversation yet." under a new Agent's first message in **Chat** when the Agent wrote more than 8 MiB before Chat first read the conversation: Chat now reads back up to 32 MiB to find it. (PR #944)
- Keep a message sent from **Chat** before the Agent reported its conversation: it now shows above the reply once the Agent records it, or says "Sent. It hasn't appeared in the conversation yet." if it never does, instead of disappearing. (PR #944)
- Stop receiving Agent Notifications that read only "Agent update" and open nothing when tapped. When Heeler connects to a Host, it now removes this device's registrations there that carry a Notification Key the device no longer holds, such as one left behind when the Host was removed while unreachable. (PR #942)
- See an Oh My Pi installed with `bun add -g` in **Chat** on a Mac, and its status on tmux Hosts. Chat said **Can't Tell the Conversation**, and the status read Unknown because Heeler's extension made Bun download Pi from npm inside Oh My Pi; the status fix comes with Host Helper 0.5.16. (PR #943)
- Keep an Agent's terminal updating over a slow connection while **Files** lists a folder or Heeler uploads an attachment. Each step of the listing or upload held up the whole connection until its reply had arrived behind the terminal's output, so the terminal could stop for seconds and then show everything at once. (PR #941)
- Submit a multi-question Claude Code ask from the **Chat** card when Claude's review page wraps long questions or answers on a phone, or quotes checked options that contain commas. Heeler stopped on **Waiting for Input** saying the review listed other answers. When the review really differs, the notice now names the question. (PR #940)
- See a Claude Code Code Mode script's result only in its tool rows in **Chat**. Chat showed each result as a Queued message from you until the turn ended. (PR #937)
- Send from **Chat** to a fullscreen Claude Code on a herdr-core Host when the terminal had text on its screen before Claude started. Chat could hold every message with "Claude's input box is not on screen." while the input box was empty and showing. (PR #936)
- Load a conversation left open in **Chat** when Heeler comes back after a long time away. Chat could keep loading until you switched to the terminal and back. (PR #935)
- Improve SSH, tmux, Rex, and Chat reliability: prevent Jump Host outbound stalls and busy-spins, bound slow-link SFTP write chunks to 128 KiB so cancelled uploads keep the SSH session healthy, clamp jittered reconnect delays to `maxDelay`, flush tmux control-client writes before acknowledging pane input, serialize Rex terminal size-ownership leaves ahead of later takes, flush Console rebuilds immediately after Composer Stop, avoid flushing stale cached Chat directories before host-key revalidation, guard cached Chat restore against evidence-rejected sessions while preserving offline Saved Chats, and treat an Amp foreground change during plugin installation as a foreground change rather than an unidentified error. (PR #920)

## [0.1.25]

### Added

- Tap **Stop** in an Antigravity CLI Agent's **Chat** on macOS and Linux Rex Hosts once Heeler has identified its conversation, as on other Hosts. Stop interrupts the turn and then ends the background commands that turn started, through Antigravity CLI's `/tasks`. A command Heeler can't end is named under the Composer with how to stop it in the terminal. (PR #917)
- See Changes totals in the Agents list, the branch and totals on the Agent detail's status line, and the branch on **By Workspace** repository cards for Rex Agents on macOS and Linux. (PR #909)
- Use **Copy Pane ID** on Rex Hosts. It copies the terminal's block id (`block:<uuid>`), which `rex send -b`, `rex capture -b` and `rex focus` take; add `-s <session>` when running them from a Rex terminal in another session. (PR #909)
- See each tmux Pane's terminal title in Agent and Terminal rows, with status glyphs stripped as on Herdr TUI, and find it with search. A change to the title alone can take up to five seconds to show. A window you named still leads its Terminal rows, as a named Tab does on Herdr TUI. (PR #909)
- Open an Agent's **Chat** with its history already read on herdr-core, tmux and Rex Hosts on macOS and Linux. Heeler checks each Agent's conversation in the background after connecting, keeps a saved Chat for it, and shows Claude Code and Antigravity CLI Agents as **Working** while their Background Work runs. On herdr-core, an Antigravity CLI Agent's tasks and subagents hold it at **Working** only once you've opened its Chat. Heeler reads a conversation only when it can tell which one the terminal is in. (PR #909)
- See **Connection slow…** with input paused on herdr-core and Rex Hosts while a health check waits on a slow link, as on Herdr TUI Hosts, and recover without reconnecting once it answers. A herdr-core Host shows it during its regular check, and the check on a return to the foreground reconnects after 5 seconds instead, as on Herdr TUI Hosts. On a Rex Host it shows only when the check Heeler makes on a return to the foreground or a network change is still unanswered after 15 seconds while the server keeps sending other data, such as events or a terminal's redraw. A Rex link that goes quiet during the check reconnects after about 5 seconds instead (3 after a network change). A Rex Host's latency also refreshes when Heeler returns to the foreground. (PR #909)
- Turn **Usage** off for one Host from its page in **Settings › Usage**. A Host that is off leaves the Usage tab, the iPad sidebar, Host detail and the widgets, and Heeler reads nothing from it, in the background either. (PR #894)
- Install and update the **Host Helper** on macOS and Linux Rex Hosts to enable encrypted **Agent Notifications**, **Live Activities**, **Usage** (Token Usage, Usage Limits, and widgets), and **Accounts**. (PR #884)
- Rename a Rex Tab (`session.set_window_label`), create and remove Git worktrees from **New Agent**, inspect **Unknown** status explanations and apply Grok Build's `program_status = "on"` configuration edit, and pick Antigravity CLI models and effort levels (`agy models`) once bound in Chat on macOS and Linux Rex Hosts. (PR #884)
- Close a Rex Agent or Terminal (undoable `block.close` / `session.close_window` on Rex servers offering API revision 20 or newer) and **Move to Workspace** (transferring a single-pane window to another existing or new Rex session via `session.transfer_window` on servers offering revision 22 or newer). (PR #884)
- Rename an Agent's conversation title across `herdr-core`, `tmux`, and POSIX Rex Hosts (including deferred queueing while the Agent is working), and keep process-bound offline **Saved Chats** across `herdr-core`, `tmux`, and Rex Hosts. (PR #884)
- Use **Copy Pane ID**, **Rename Agent** (console management alias), and **Move to Workspace** (between desktop spaces or into a new desktop space) on `herdr-core` Hosts. (PR #884)
- Start a stopped Linux `tmux` server from its Server page with **Start tmux**, read OSC 7501 status for **Oh My Pi** and **Antigravity CLI** through the `tmux` Host Helper `pipe-pane` reader, and track **Droid** `done` status on `tmux` and `herdr-core` Hosts. (PR #884)
- Show Oh My Pi's live context-window usage strip in the Agent terminal across backends, resolving the session file automatically when the backend does not report a direct path. (PR #884)
- Expand Native Windows support: launch Agents from **New Agent** on Native Windows Rex Hosts over PowerShell, open Native Windows Rex **Chat** for **Grok Build**, **Pi**, and **Oh My Pi** alongside **Claude Code**, browse **Files** on Native Windows Rex Hosts, and open file-backed **Chat** over SFTP on Native Windows Herdr TUI Hosts (Claude Code, Codex, Grok Build, Pi, Oh My Pi, Antigravity CLI, and Droid). (PR #884)
- Start an Agent in a new worktree of a browsed directory's repository from **New Agent** on Herdr TUI, tmux, Rex, and macOS or Linux herdr-core Hosts, without first picking an existing Workspace in that repository. (PR #881)
- Show each Rex Workspace's directory, with the home folder as `~`, under its session name in the Workspace menu of **New Agent** and **New Terminal**, shortened in the middle when it is long, and under the selected Workspace. (PR #881)
- Read and send messages from **Chat** for **Amp** and **OpenCode** on macOS and Linux across herdr-core, tmux, and Rex Hosts, refresh outdated OpenCode plugin files from Chat when the plugin is already configured, and attach images and files from Chat in Antigravity CLI on macOS and Linux Rex Hosts. [Chat guide](docs/guides/chat.md), [Rex guide](docs/guides/rex.md#chat) (PR #879)
- Read Antigravity CLI history and send plain text from Chat on a macOS Rex Host after the first message in Terminal. [Rex guide](docs/guides/rex.md#chat) (PR #877)
- Choose from Herdr TUI, Herdr Core, Tmux and Rex in New Agent. A configured Rex Server stays visible while Heeler checks launch support. Start an Agent from a preset in a Rex Workspace or a new Git worktree on supported macOS and Linux Hosts. Name a new Tab, rename a Workspace or Agent, open Changes and Skills from an Agent, and see the supported Chat programs on the Rex Server page. Open Grok Build Chat or browse read-only OpenCode histories on supported POSIX Rex Hosts. Read the active Amp thread in Chat on macOS and Linux Rex Hosts. On Linux, open Antigravity text Chat after its first message in the terminal. Where several conversations fit, open the selected history for reading and continue in Terminal. Tap Stop only for the verified foreground turn. Enable optional foreground alerts in Notifications. Update Heeler’s Pi extension from Chat for Rex versions that only set `REX_BLOCK`. [Rex guide](docs/guides/rex.md) (PR #875)
- Move a running tmux Pane to another Workspace from Heeler, name its Agent in the Console, and name its Tab when creating it or later from its menu. A split keeps its other Panes and the Agent keeps its running process. Devin Chat also restores background commands whose shell IDs were assigned at launch. (PR #868)
- Open a running local Devin CLI in native Chat on macOS and Linux. Follow its active session, answer verified prompts, and inspect its shell commands and background agents. (PR #866)
- Open a Factory Droid conversation in **Chat** on macOS and Linux with Herdr TUI, herdr-core, tmux or Rex. See its session ID, review verified trust and tool prompts, answer questions and review plans. Background commands and sub-Droids keep their own results. Commands launched inside a Factory Script show their recorded output and exit code in Background Work. Returning to a conversation restores its draft. **New Agent** on core and tmux supplies process-only hook settings. For a Droid already running on core, tmux or Rex, Chat can register the hook. Herdr TUI uses its own Droid integration. (PR #864, #875)

### Changed

- Show an Agent detail that is waiting for its Host to connect, reconnect or list its Agents as a link from your iPhone or iPad to the Host, where it was a card over the terminal background. The header already sits where Chat and the terminal put theirs, with the Host's name and server kind where the Agent's title will be and room kept for the Agent's buttons, so nothing in it moves when the Agent arrives. Right after launch the detail shows only its background while Heeler reads saved Chats, so a saved Chat no longer opens after a moment of **Connecting…**. An Agent's or Terminal's own **Connecting…**, **Reconnecting…**, **Restarting…** and **Opening Terminal…** show the same link in place of their card, and states with buttons, such as **Session Ended**, keep theirs. (PR #927)
- Send from **Chat** and answer Blocked cards in a conversation picked with **Choose a Conversation** on a Rex Host, as on herdr-core and tmux. Each write first checks that the same Agent and conversation still hold the terminal, and Heeler drops the choice if a message you send doesn't appear in it. **Stop** still needs a conversation Heeler identified on its own. (PR #909)
- Check before **Stop** in **Chat** on herdr-core and tmux Hosts that the turn Chat shows is still running in that conversation, as on Rex Hosts, including a conversation picked with **Choose a Conversation** unless it is a Codex one, since Codex can run a side chat's turn in the same terminal. If the terminal moved to another conversation or the turn ended, Stop presses nothing and says so. A Chat that shows no turn yet stops as before. (PR #909, PR #916)
- Show the generic card, with its numbered options and keys, for a prompt Heeler can't recognize on a Rex Host, and the keys on a Blocked screen with no prompt, as on herdr-core and tmux. (PR #909)
- Open `heeler://agent?host=…&session=…&pane=…` links from other apps on herdr-core, tmux and Rex Hosts. The pane id picks the kind of Server, so a tmux or Rex link opens its Host even beside a Herdr TUI Host at the same address: a tmux pane id is `%` and a number, with `session` naming its socket, and a Rex link leaves `session` out and names the pane as `<session id>/<block id>`. Any other pane id opens a herdr-core Host on that `session` only when no Herdr TUI Host matches. A link that matches more than one Host still opens the Console. (PR #909)
- When reading a conversation times out, **Chat** says the Host is slow to answer and counts down to its next try, waiting longer after each timeout up to 30 seconds, with **Retry Now** and **Show Agent Terminal**. Saved messages stay on screen under a banner. (PR #910)
- Improve Console responsiveness, network recovery, and memory use: pipeline Rex inventory reads, batch tmux environment and inventory commands, switch SSH and overlay connections from polling to event-driven blocking I/O, recycle active Tailscale and ZeroTier tunnels on network changes, and shed hidden Chat memory under memory pressure. (PR #902)
- Move the **Claude Code limits**, **Codex limits** and **Antigravity limits** switches from **Usage Limits** to each Host's page in **Settings › Usage**, kept once for the Host rather than for each of its Servers. **Usage Limits** opens these settings from its gear button and from a program whose limits are off. (PR #894)
- Show **Close Agent**'s trash icon in red, like its title, in an Agent's **More** menus. (PR #884)
- Speak Rex API revisions 12 to 24 (raising the protocol ceiling from 19 while staying compatible with older servers offering revisions 12 to 23). (PR #884)
- Allow leaving **Branch** empty in **New Agent** worktrees on `herdr-core`, `tmux`, and Rex Hosts to auto-generate a `worktree/` branch, and optionally specify a custom **Base** ref instead of always branching from `HEAD`. (PR #884)
- Browse for a directory with **New Workspace** in the **Workspace** menu of **New Agent** and **New Terminal**, which replaces the separate **Browse Directory…** button and shows the chosen directory under its name. On a Rex Host, the chosen directory shows the home folder as `~`. (PR #881)
- Keep the selected directory on one line in **New Agent** and **New Terminal**, put the **Workspace** picker at the trailing edge of the first line above the full-width path (which **New Agent** no longer repeats in a folder row below), reopen **Browse Directories** at each Host's last selected folder (falling back to home if it is gone), and remember each Agent harness's **Launch Preset** (selecting a harness's sole preset by default while respecting an explicit **None** choice). (PR #878)
- Show a Codex subagent in Chat as one line like the Agent's other steps, with its name, latest event and event count, where it was a card. Tap the line to see its path and events. Its robot icon, also shown on other Agents' subagent calls, is now as large as the icons beside it. (PR #869)

### Fixed

- Answer Oh My Pi 19.2.1's HTML `<form>` `ask` prompts directly from the **Chat** Blocked card, including radio and checkbox groups, `<select>` dropdowns and multi-select lists, single-line text and number inputs, multi-line textareas, custom `Other` answers, adding or editing a radio or checkbox option's note from the card, multi-question review pages, and two-step **Stop** cancellation. (PR #930)
- Preserve cached **Chat** messages, downloaded Host files, and the saved **Host** catalog when Heeler launches before protected data is available or when the Host catalog cannot be read, showing **Hosts Unavailable** with pairing and adding disabled until the catalog loads again instead of clearing caches or overwriting saved Hosts. (PR #924)
- Give a Herdr TUI pane's size back to desktop clients as soon as you leave its Agent or Shell Terminal (going back to the list, switching to Chat, opening Changes, or switching to another terminal) instead of holding the phone's viewport size while the attach stayed retained off-screen. (refs #918)
- Keep an Antigravity CLI Agent's **Chat** showing its conversation when Heeler returns to the foreground and reconnects to a macOS or Linux Rex Host, with **Reconnecting…** and **Updating session…** in the title. Chat switched to the terminal and then to **Looking for the conversation…** until the Agent's status was read again. (PR #927)
- Keep an Antigravity CLI Agent's **Chat** showing its saved conversation when Heeler launches or returns to the foreground on a macOS or Linux Rex Host, with **Reconnecting…**, **Updating session…** and then **Checking conversation…** in the title while Heeler checks which conversation the terminal is in. Chat switched to the terminal, **Not Connected** or **Looking for the conversation…** until the check finished, and could briefly say it couldn't tell which conversation the Agent was in. While Chat reads its saved copy, it no longer says **Nothing Saved Yet**. (PR #927)
- Stop **Chat** showing another terminal's conversation for a Codex Agent on a Herdr TUI Host. Chat now shows a conversation Herdr reports only when the Agent's own Codex has it open. A Codex started without `--no-daemon` shows **Codex Started Without --no-daemon** instead, and a `--no-daemon` Codex that Herdr reports another terminal's conversation for shows **Another Terminal's Conversation**. (PR #914)
- Show an Antigravity CLI Agent's **Background Work** (background commands, timers and subagents) above the **Chat** Composer on macOS and Linux Rex Hosts, as on other Hosts. Chat showed the Agent as **Working** while that work ran, without listing it. (PR #913)
- Show a Rex Agent's saved messages as soon as its **Chat** opens after Heeler launches, instead of **Looking for the conversation…** while the Rex Host reads each terminal's foreground program. (PR #912)
- Drop a dead connection to a Herdr TUI Host about 3 seconds after the network changes, even when it changes again during that check, as on herdr-core and Rex Hosts. Each further change restarted the check, so the Host held a dead link until 3 seconds after the last one. (PR #909)
- Keep checking an idle Herdr TUI Host's connection in the background after the network changes during one of those checks. Heeler stopped checking until the Host reconnected, so a link that died later could look connected until you returned to Heeler or a request timed out. (PR #909)
- Clear a notice under the **Chat** Composer about the conversation, such as **Claude Code now shows another conversation. Chat is switching to it; check it, then send again.**, once Chat stops following that conversation and shows only its saved messages, as when it can't tell which conversation the Agent is in. A notice given while Chat follows none clears once it follows one again. (PR #909)
- Scroll, step through messages with **Earlier message** and **Newer message**, and tap in a program that tracks the mouse on a tmux Host. Heeler dropped every mouse report on tmux, so the program never moved while the jump buttons acted as if it had. A program that asks for focus reports now gets them too. Nothing reaches a Pane while it is in tmux copy mode or another tmux mode. (PR #909)
- Restore the Agent detail header title pill to its compact 44 pt height, centered layout, and fixed typography without a trailing model switcher chevron while keeping Large Content Viewer support on long press. (PR #907)
- Allow sending messages to Antigravity CLI after a turn that created or edited an unreviewed artifact on Rex, `herdr-core`, and `tmux` Hosts. Antigravity CLI 1.5.18 reports `blocked` (`Approve plan`) while showing `1 artifact · /artifact to review` above its open prompt box, which previously marked the Agent Blocked and refused Composer Send. (PR #904)
- Give **Rename Tab** its own icon in an Agent's **More** menu, keep the compact **Back** button and terminal top gradient scrim visible, clamp floating Agent header and switcher Dynamic Type sizes with Large Content Viewer support on long press, and remove hidden accessibility elements over the Agent switcher. (PR #902)
- Show an offline empty state with retry and issues actions in **Agents** when every enabled Host is offline, return cleanly from stale restored Agent routes, and finish **Usage** refreshes without lingering when a Host has mixed Server states. (PR #902)
- Respect **Reduce Motion** on overlay network status and Chat jump controls, enlarge compact touch targets across Hosts and Composer controls, keep the **New Host** wizard footer clear of the Connect bar, add clipboard feedback and manual fallback in **Pairing** and screenshot feedback in **Port Preview**, and allow accessible swipe-up dismissal of notification banners. (PR #902)
- Keep **Chat** open on a Rex Agent's conversation when the Agent exits while you are viewing it, as on herdr-core Hosts. Chat says the Agent is gone, or ended once its terminal closed, where the Agent detail used to show only Agent Gone. (PR #903)
- Keep an Antigravity CLI Agent on a macOS or Linux Rex Host in **Chat** while Heeler checks its conversation, such as after Heeler launches, while the Host is too busy to answer in time, or while Heeler reconnects after returning from the background. Chat shows that it is looking for the conversation, where the Agent detail used to show the Terminal until a check succeeded. (PR #903)
- Show both **Rename** and **Rename Tab** in an Agent's **More** menu on Rex and tmux Hosts, where the menu showed **Rename Tab** twice. (PR #903)
- Stop Heeler from crashing when an iPhone Air or Pro Max turns to landscape while you type in **Chat** with a third-party keyboard. Bringing up that keyboard could free part of the message field while the screen was still moving it into the wider layout. (PR #900)
- Stop Heeler from crashing on iPhone when going back from an Agent to the list. Going back cleared the list's selection while SwiftUI was still updating the navigation, and Heeler's answer to it updated the navigation again at once. (PR #901)
- Stop Heeler from crashing when a Host connection closes or drops, most often as Heeler returns from the background. Heeler closed the connection's socket while the system was still watching it. (PR #899)
- Put a message back in the **Chat** draft, with its images, when **Stop** withdraws it from Claude Code before the reply starts. Claude Code returns such a message to its input box, where it stayed while Chat showed it as sent. Chat now empties the box only while it shows exactly that message. If the box keeps other text, the next send says Stop may have put a message back. (PR #897)
- Show **Send** instead of **Stop** in **Chat** when Claude Code or Antigravity CLI shows Working only because of Background Work, which Stop cannot end. (PR #897)
- Answer Claude Code's questions from **Chat** on a Rex Host. Claude Code records a question only once it is answered, so Chat found no open request to check and sent every question to the terminal. (PR #891)
- Clear "Sent. It hasn't appeared in the conversation yet." under a message sent from **Chat** once the Agent recorded it, when Chat was left or Heeler went to the background right after sending and the Agent then wrote more than Chat reads at first. Chat now loads earlier messages until it reaches the one you sent, which also shows again above the reply. (PR #890)
- Show an unused Antigravity CLI Usage Limits window, such as Claude & GPT before its first use, at 0% instead of "Expired · current usage unknown". Antigravity CLI reports such a window's reset time as 1 January 1970. (PR #892)
- Read Claude Code, Codex and Antigravity CLI Usage Limits on a Rex Host whose Rex Server the Rex app started. The Host Helper took its `PATH` from the server, which holds only the system folders, so a program installed elsewhere showed as not installed; it now takes the environment of a terminal running one of these programs. (PR #892)
- Stop opening Antigravity CLI's browser sign-in page on a Mac each time Usage reads Antigravity limits through the Host Helper. Over SSH, `agy` could not reach the login keychain and asked for a new sign-in; the Helper now reads the limits in the Mac's desktop session, and says they need your own login on the Mac when nobody is logged in there. (PR #887)
- Return a new Rex terminal's size to the Rex server when the connection drops or the server is slow to answer right after **New Terminal** or **New Workspace**. Until Heeler disconnected, a terminal nobody opened on the phone kept the phone's size on other devices. (PR #883)
- Open a new terminal on the first tap of **Open Terminal** on an Agent, or of **New Terminal** in a terminal's drawer, on a Rex Host. Heeler said the Workspace hadn't refreshed yet and opened the terminal only on a second tap. (PR #880, PR #881)
- A macOS Rex Host reports when SSH refuses to forward its running socket under either `/tmp` or `/private/tmp`. (PR #875)
- Show words such as `PreToolUse`, `self.view`, KB/s or `/compact` in an Agent's Chat message as text instead of links to files. A path opens in Files only when it looks like one: an absolute path with a folder such as `/tmp/log`, a path starting with `~/`, `./` or `../`, or a path through a folder to a file with an extension, such as `docs/README.md`, or to a file like `Makefile`. A path followed by a line number, such as `Sources/App.swift:12`, now opens its file too, and so does a link with a line or heading anchor, such as `[Faqs.tsx](file:///…/Faqs.tsx#L65-L75)` or `[app.ts](src/app.ts#L12)`. (PR #872)
- Show a terminal's output as it arrives after Heeler reconnects over a slow connection. A request Heeler made while reconnecting held up the whole connection until the terminal's output had arrived, so a program that redraws its history, such as Antigravity CLI, showed only its status line for seconds and then everything at once. (PR #870)
- Send from Chat to an Antigravity CLI that uses another color scheme, such as `tokyo night`. Chat held every message with **Heeler can't find the Agent's input box on screen.**, and showed agy's trust and permission prompts without their buttons. (PR #867)
- Send from Chat to a Devin CLI in its light theme. Chat held every message, saying Devin's message field could contain a draft. (PR #867)
- Say which Agent's input box Chat can't find, and why, such as **Heeler can't find Antigravity CLI's input box on screen.** or **Codex's composer is not on screen.**, where it said **Heeler can't find the Agent's input box on screen.** for every Agent. (PR #867)
- When a user closes a tmux status pipe while Host Helper is starting its reader, give the reader time to record the closure before attempting to attach again. (PR #868)

## [0.1.24]

### Added

- See the pictures and videos in a pull request's or an issue's description in the **GitHub** tab, where its author put them: on their own lines, side by side, in a table or inside HTML. Tap a picture to zoom it, or a video to play it; an animated GIF moves unless Reduce Motion is on. Uploads to a private repository show too: Heeler loads each from the address GitHub gives a browser, signed for a few minutes, and still never sees your token. A picture that can't be shown, such as an SVG badge, shows its name and opens its link. A description's HTML now shows as its text, without its tags. [ADR 0065](docs/adr/0065-the-github-tab-runs-gh-on-a-host-and-holds-no-token.md) (PR #862)
- Read and reply to the thread open in an Amp terminal on a macOS or Linux Herdr TUI Host. Open **Chat**, choose **Install Amp Plugin**, confirm the Host and reload plugins in Amp. Chat confirms long prompts, preserves emoji and file references, and lets you expand tool output. You can continue after an answer with a table or a diagram. If Chat cannot recognize Amp's input box, including while Amp is working, choose **Send Anyway** to send the draft to the displayed thread. Replies in live and saved Chats hide Amp's suggestion markup. [ADR 0066](docs/adr/0066-amp-chat-follows-the-active-thread-in-its-terminal.md) (PR #857)
- Open a Host file again without downloading it. Files and Chat keep each file you open from a Host, such as an image, a video or a document, on this device for up to 7 days within 500 MB, and download it again only once it changed on the Host. Closing an Agent or removing its saved Chat deletes the copies only it opened; **Settings** › **Files** shows their size with **Clear Downloaded Files**, and **Clear Chat Cache** clears them too. (PR #855)
- Tap a Host file path in an Agent's Chat message to open its Files preview, share or save it, or add its path to the draft. Absolute paths, home paths and paths from the Agent's working directory work, including files without an extension. (PR #852)
- Dismiss Chat's **This may be another terminal's conversation.** banner for a Codex running on its shared background server. Dismissal stays remembered for that live terminal instance across reconnects and app restarts, and resets once the warning clears, the terminal ends, or a new terminal starts. (PR #851)
- See the open pull requests and issues that involve you in a new **GitHub** tab: the pull requests you opened or that wait for your review, and the issues assigned to you or that you created, each as one list across repositories, with checks, review state, labels and comments. Filter either list by state, person, repository and label, such as merged pull requests, what someone else opened or is asked to review, one repository or every repository an owner has; each list keeps its own filters, and **Show More** reads past the first 30, or says in its place why that read failed, with **Try Again**. Heeler reads them by running `gh` on a Host you choose over its SSH connection and never sees your GitHub token. On a Mac whose `gh` keeps its token in the login keychain, Heeler runs `gh` in your desktop session, and a new worktree's fetch too when git's credentials are in that keychain. The last list shows at once and refreshes when you open the tab or pull down. When the Host is offline, GitHub's rate limit is reached or `gh` fails, the title bar says so and when the list was read, and the Host menu shows what `gh` said. Open a pull request or an issue to see its description, branch, checks, review, changes, labels and assignees. **Send to Agent** there puts a request in a running Agent's Composer, to review it, fix its failing checks, address review comments, work on or investigate an issue, or just read it, with the Agents working in a checkout of that repository listed first; nothing is sent until you send it. **New Agent…** there opens the New Agent form in that repository's checkout, and **Start in a new worktree** puts the new Agent on the pull request's branch at its latest commits, or on a new branch from it or from the default branch for an issue, fetched first. The **⋯** menu there comments, approves a pull request, merges it with a method its repository allows, and closes a pull request or an issue, each as one `gh` command on the Host under the account `gh` is signed in to. Heeler reads the item again before and after, shows what `gh` printed when GitHub refuses, and never runs a command a second time: when the connection ends before `gh` answers, it says the outcome is unknown and leaves the check to you. Turn the tab off with the **GitHub** switch in Settings; with both GitHub and Usage on, Settings opens from the gear on the Hosts tab. (PR #842)
- Connect Rex on a Windows Host. Heeler found Rex only on macOS and Linux, where it listens on a Unix socket; on Windows it listens on a named pipe, which SSH cannot forward. Adding or scanning a Windows Host now lists **Rex** when its server runs for the account you sign in as, and Heeler reaches it the way the `rex` command does over SSH, through Rex's own stdio bridge, which never starts a server. Terminals, Agents and their status work as on a Mac. Tried against Rex 0.1.0-preview.23 on Windows 11. (PR #845)
- Start a terminal on a Rex Host. **New Terminal** at the end of a Workspace's card, or **+** in **Terminals**, starts a shell in a new window of that Rex session, in the Workspace's directory, and opens it here; the Rex app on your Mac keeps showing the window it had. **New Workspace** starts one in a new Rex session, named as you type it or after its directory. Heeler sends each request once, and gives the new terminal's size back so it fits whichever screen shows it. A session whose terminals all run Agents now has a card in **Terminals** to start one from. New Agent, Rename and Close are still not offered for Rex. Tried against Rex 0.1.0-preview.23 on macOS. (PR #846)
- Read a Claude Code's conversation in **Chat** when it runs in Rex on a Windows Host, with **Send**, **Stop** and the buttons on **Blocked** prompts as on a Mac. Heeler finds the Agent's process and its conversation over the Host's SSH connection as it does for herdr-core on Windows, and installs nothing. **Add Image**, **Paste Image** and **Add File** work there too, uploading over SFTP into a new folder in the account's `AppData\Local\Temp`. Codex, Pi and Oh My Pi in Rex on Windows still open on their terminal. Tried against Rex 0.1.0-preview.23 on Windows 11. (PR #846)
- Offer **Send Anyway** beside **Open in Terminal** when Chat's screen check cannot confirm an unobstructed input box (such as an unrecognized menu overlay or box shape), while still holding on Blocked prompts, dialogs, existing drafts, shell mode, setting switches, and session mismatches. (PR #844)

### Changed

- Speed up the Agents list, switcher, and Chat while scrolling and over high-latency connections: hold scrolled Agent row and Workspace card order steady while updating live statuses in place until you return to Row 1, pre-position newly opened Chats directly to the latest messages instead of sizing top-of-history rows first, hold timeline updates during active drags and momentum scrolling while stabilizing mid-history anchors, precompute Chat row extents, image links, and settled turn projections off the main thread, offload Working arcs to Core Animation, and hold background Chat prefetches and automatic row Changes reads while a foreground Chat loads. (PR #861)
- Leave out a program from the Usage Limits widget if its Usage Limits are off or if it isn't installed or can't run, unless you choose that program or every program would be left out. (PR #859)
- Speak Rex API revision 19, the newest Rex 0.1.0-preview.23 offers, and keep working with Rex servers that offer revisions 12 to 18. Heeler worked with revision 12 only. Checked against Rex 0.1.0-preview.23 on macOS and Windows. (PR #846)
- A terminal on a Rex Host now wears its own colors, as Rex shows it, rather than your Heeler theme, and follows them when they change there; Heeler's theme stays for any color Rex keeps built in. Tried against Rex 0.1.0-preview.23 on macOS. (PR #846)
- Streamline Chat's **Can't Tell the Conversation** screen into concise actionable guidance with a **Learn More** link to the troubleshooting guide, separate multi-session (`/new`) notices for Codex and Grok Build from first-message states, and show **No Messages Yet** (allowing the first message to be sent directly from Chat) for a fresh `--no-daemon` Codex at its prompt, matching Claude Code and Antigravity CLI. (PR #850)
- Show a Markdown task list's boxes in Chat and in GitHub descriptions, which VoiceOver reads as Checked or Unchecked. `- [ ]` and `- [x]` items showed their brackets as typed. (PR #842)
- Switch between **Pull Requests** and **Issues** in the **GitHub** tab from the list's title, which names the list it shows, rather than from a picker over the filters. A row puts the repository, number, author, age and status on one line over the full-width title, so more of a list fits on screen. (PR #849)
- See everyone's open pull requests or issues in a repository you choose with the **GitHub** tab's Repository filter, as its page on GitHub shows them; across repositories a list still holds yours. The Person filter says which it shows, **Yours** or **Anyone**, where it read All. The next page reads by itself as you near the end of a list, and offline a list still says how many it shows of how many there are. (PR #849)

### Fixed

- Open large Chat conversations reliably over slow cellular connections and recover cleanly from SFTP timeouts: read transcripts in 256 KiB chunks so multi-megabyte files open within the request deadline at 64 KiB/s, retire timed-out or failed shared SFTP handles immediately so **Retry** and concurrent reads open a fresh channel instead of failing with SFTP status 4, stop status changes from re-arming background Chat prefetches after timeouts or on sessionless panes, clear read-failure banners automatically once the next poll succeeds, and show a quiet canvas rather than **No Messages Yet** under the **Retry** banner when an initial Chat read times out. (PR #861)
- Name a new worktree's Workspace on a Herdr TUI Host after its branch instead of the new Agent's name (such as `claude-2` or `agy-3`). (PR #860)
- Keep a Rex Host's open terminals and Agents, pins, Done and Chat when Rex restarts and brings back its sessions, as Rex 0.1.0-preview.25 does after it stops or crashes. Heeler read every restart as another Rex server: open terminals said **This Terminal belongs to a Rex server that is gone**, and pins and Done were cleared. A restored terminal reconnects and shows a fresh screen. Tried against Rex 0.1.0-preview.25 on macOS. (PR #854)
- Keep Antigravity CLI Swarm Board and worker detail rows visible when scrolling offscreen and back, instead of leaving blank gaps or an empty screen over an expanded Assignment card, and show each Brief's leading addressee on the Board and in its worker's Assignment card rather than an earlier Brief that only mentions the worker in its body. (PR #853)
- Read Chat for Claude Code and Codex in Rex 0.1.0-preview.23. That release no longer gives the programs in a terminal `REX_SESSION`, which Heeler required to tell the Agent's process was in that terminal, so Chat could not tell the conversation; Heeler now goes by the terminal's `REX_BLOCK`, which still names it. (PR #846)
- Start an Agent in a new worktree of a partial clone on herdr-core and tmux Hosts. `git worktree add` failed there with "could not fetch … from promisor remote", because Heeler kept git from fetching the files a blobless clone leaves out. It now fetches them, and answers without waiting for the background maintenance that fetch can start. (PR #842)
- Send messages from Chat to Antigravity CLI (`agy`) when a finished Swarm tray row (`● Swarm  Done · ...`) or a custom `/statusline` (including `stack_with_default`) shows under the input box, instead of holding with **A menu is open over the Agent's input box. Close it in the terminal first.** (PR #844)
- Keep Chat's Composer at the bottom of the screen when you come back from the Notification Center. Pulling it down over Chat with the keyboard put away could leave the Composer open and raised about 60 pt, with an empty band under it and no keyboard on screen. Once Heeler is active again it checks where the keyboard really is and puts the Composer back. Tried in the Simulator on an iPhone by replaying the keyboard frame that was left behind; not yet on a device. (PR #843)
- Read error and failure messages in light mode. They took the system red, about 3:1 on light backgrounds, and now take a deeper red that reads 5:1 or more, in forms, sheets, Chat and the Hosts tab. In **New Agent**, an error also sits under the field it is about and scrolls into view above the keyboard, where a section footer had left it covered. (PR #842)
- See a long branch name whole in **New Agent**'s Worktree at accessibility text sizes: Branch and Base wrap instead of cutting it to one line. (PR #842)
- Learn why a new Agent on a tmux Host is not there when its program ends right after it starts. **New Agent** now says so, with or without a new worktree, where it opened the Agent on **Agent Gone** or showed tmux's raw "no such session" error. (PR #842)
- Open **New Agent** from Hand Off on iPad at full height. It opened shorter than Hand Off, which showed below it, and resizing the window closed it. (PR #842)
- Keep a command Heeler runs on a Host within its time limit after the connection drops. Changes, worktree git, GitHub and Heeler's other short commands on a Host stop at a limit, which a dropped connection disarmed, so the command ran on until it ended by itself. (PR #842)
- Hear a Markdown table with VoiceOver in Chat and in GitHub descriptions: each value is read after its column's name, and a table too wide for a Chat message is read too. Each header cell, and a Chat message holding a table, had been announced as a heading, and a wide table was not read at all. (PR #842)
- Set a code block in Chat in a fixed-width face under every Chat font. Under System, Rounded and Serif it took the conversation's proportional face. (PR #842)
- Keep the **GitHub** list and a pull request's or issue's page still when the Host goes offline or a read runs or fails. The line under the title is always there, saying when the list was read or what is wrong, where it came and went and moved the list; on iOS 26 a page no longer opens a banner above its details. (PR #849)
- Show the **GitHub** tab's Host button as one capsule. When its Host had a status, it drew an amber capsule inside the toolbar's own. (PR #849)

## [0.1.23]

### Added

- List Claude Code teammates, the agents an Agent starts with a name (which Claude Code shows under its input box beside `main`), in Chat's Background Work strip and sheet with their task and `@name`. Chat showed none of them, so an Agent running several in parallel looked idle. A teammate's row runs while it works, reads **Done** when it goes idle, and runs again with a fresh clock when the Agent or another teammate sends it the next task; one that failed, was interrupted, shut down or was stopped reads **Failed** or **Stopped**. Chat follows each teammate in its own transcript on the Host, so a row reads **Done** as soon as the teammate's turn ends rather than once the Agent's own turn does, and a teammate started too far back for Chat to read its start is still listed while it runs. A running teammate also keeps the Agent in **Working**, as a Subagent does. (PR #840)
- Choose **Volcengine (China)** in Settings › Voice Input to transcribe Composer recordings with Doubao speech recognition 2.0 and your own Volcengine API Key. **As You Speak** shows the text while you talk and sends the whole recording instead if the connection drops; **After Recording** sends it once you stop. Your Keywords go along as hotwords at no extra charge. (PR #837)

### Changed

- Stop a Voice Input recording right after starting it, or say nothing, and the Composer simply goes back to how it was, with no **No speech was recognized** or **The recording was too short** notice. (PR #837)
- Answer a Claude Code question whose options have previews from Chat. Claude Code draws such a question with the options beside a box holding one option's preview, which Chat showed as raw terminal rows under **Waiting for Input**, wrapped past reading on a phone, with only a key pad to answer. The card now lists the options, shows the preview of the one you choose under them in lines that scroll sideways rather than wrap, takes notes to send with the answer, and answers with **Submit**. Choosing an option moves the terminal's focus to it, since Claude Code 2.1.330 keeps the question out of its transcript until it is answered and draws one preview at a time; where its box cuts a long preview to fit the terminal, the card says how much is hidden. The card also shows when herdr reports the Agent idle on such a question, as it does once the question's footer wraps on a phone-width pane. A question that wraps over several rows in Claude Code 2.1.330 also keeps its card: its quote bar no longer reads as part of the question. Tried in the Simulator on an iPhone against a Herdr TUI Host with Claude Code 2.1.330. (PR #836)

### Fixed

- Open **New Agent** from the Agents list on iOS 27.3 without Heeler freezing. Opening it remembered the Host the form picks for you, and on iOS 27.3 that made the list build the form again without end, so the sheet never appeared and Heeler stopped responding until it was closed. The Host you pick yourself is still remembered. Tried on an iPhone with iOS 27.3 beta. (PR #839)
- Show the newest messages at once when you come back to a long Chat. After you had left Chat, Heeler had been in the background or the connection had dropped while the Agent kept working, Chat read what was written meanwhile from where it had stopped, 2 MB at a time with a pause between reads, so the latest messages could take minutes to appear. When more is waiting than one read takes, Chat now opens at the newest messages, as it does the first time, and loads what came before as you scroll up. Tried in the Simulator on an iPhone against a Herdr TUI Host, after leaving Chat and after Heeler had been in the background; not yet on a device. (PR #841)

## [0.1.22]

### Added

- Show Antigravity CLI (`agy`) non-daemon `schedule` timers and recurring crons in Chat's Background Work strip and sheet with their prompt and duration or cron badge, keeping the Agent in **Working** while they run until they fire, hit `MaxIterations`, are cancelled early by `TimerCondition`, or stop, while continuing to skip standing `IsDaemon: true` crons. (PR #831)
- Choose **ElevenLabs** in Settings › Voice Input to transcribe Composer recordings with Scribe v3 and your own API key. Turn on **Send Keywords** there to have it spell your Keywords, which ElevenLabs bills extra. (PR #810)

### Changed

- Speed up route switching and reconnect recovery when your network changes (such as Wi-Fi ↔ cellular): shorten path-change settle delay to 350 ms, probe live connections with a 3-second deadline and abandon dead sockets immediately instead of waiting on stalled SSH teardown, skip the initial reconnect backoff after a failed path-change probe, wake reconnecting Hosts out of backoff as soon as a new network path arrives, redial all Servers of a Host in parallel when upgrading back to a direct route, and use RFC 8305 Happy Eyeballs (250 ms stagger) for dual-stack IPv6/IPv4 TCP connects. (PR #835)
- Speed up terminal bursts, multi-Agent lists, reconnects, cold launch, and file uploads: coalesce buffered terminal output with SSH backpressure, share fresh Changes totals across Agents in the same Checkout, coalesce rapid Console updates, run read-only Rex Send and herdr-core startup checks concurrently, remember each Host's last winning route on reconnect so off-LAN dials skip the 400 ms stagger, decode the Host catalog in one pass while skipping ZeroTier Keychain reads when unused, and cut SFTP attachment staging round trips with a reusable staging channel and live ACK progress. (PR #834)
- Speed up SSH, Chat, Changes, and tmux over high-latency connections: compress Host-to-App SSH traffic with delayed post-auth zlib (leaving Client-to-Host and Jump Host outer hops uncompressed), enable `TCP_NODELAY`, yield the SSH session during SFTP waits so interactive terminal input and output stay ahead of background reads, cut SFTP round trips in Chat loading, polling, and prefetch, prioritize tapped file diffs ahead of background Changes reads while preparing diff rows off the main thread, and reuse captured tmux history across disturbed first-paint retries. (PR #833)
- Show a Claude Code Agent as Working across the Agents list, switcher, detail, and Composer while a live connected read confirms non-stale running Background Work (Subagents, Workflows, background commands, or Monitors), matching Antigravity CLI, and return to Idle or Done once that work finishes. (PR #828)

### Fixed

- Keep a Host's shared SFTP connection in sync when an in-flight read or status check is cancelled, draining the pending reply (or retiring that SFTP handle after two seconds) so the next request cannot receive the cancelled request's response. (PR #833)
- Open the Agent a notification is about when its Host is slow to reconnect. After Heeler had been in the background, tapping an Agent Notification went back to the list and waited up to 15 seconds for the Host, so a Host that took longer left you on the list, or on **No Agent Selected** on iPad, with the Agent you had open closed. The tap now opens the Agent at once, which shows **Connecting…** or **Reconnecting…** and picks the Agent up when the Host is back, however long that takes. A notification for an Agent that has gone since shows **Agent Gone** there. Tried in the Simulator on an iPhone and an iPad against a Herdr TUI Host; not yet on a device. (PR #832)

## [0.1.21]

### Added

- Open a page that a program on the Host serves on its own `localhost` without leaving Heeler. Tap a link such as `http://localhost:4100/` in Chat or in a terminal's **Links**, or choose **Ports** in the More menu at the top of an Agent or a Terminal: it lists the ports the Host's programs are listening on, those working in the Agent's directory first, and takes a port or an address you type. The page opens in a sheet with Back, Forward, **Reload**, **Copy Link**, **Request Desktop Website** and **Send Screenshot to Agent**, which puts a picture of the page in the Agent's message for you to send. Pages travel over a second SSH connection to the Host that closes with the sheet, so nothing is installed or left listening there, and only the Host's own `localhost` is reached through it. While the sheet is open, Heeler listens on the page's port on this device, where the page looks for `localhost`: a port something else here already uses can't be shown, and the sheet says so. Links written with `127.0.0.1` or `[::1]` open the same way, a `localhost` page over HTTPS loads with the certificate the Host made for itself, and a link to anywhere else still opens in the browser. The sheet says so when nothing is listening on a port, when the Host's SSH server forbids forwarding (with the setting to change), and while it reconnects to the Host. Sign-ins on a page last until the sheet closes. Not offered on native Windows Hosts yet. Tried on an iPhone against a Host on macOS for opening pages, in the Simulator on an iPhone against a tmux Host on Linux, and in an earlier form in the Simulator on an iPhone and an iPad against a Herdr TUI Host on macOS; not yet on iOS 18 or against the other Server Kinds. (PR #825)
- Pre-fill **New Agent**'s worktree **Branch** field with a random `<adjective>-<noun>-<4hex>` name when **Start in a new worktree** is turned on, with inline clear and regenerate buttons, and lead each row in **Settings › Agents & Accounts**' **Launch Presets** list with its harness's mark. (PR #826)
- Preview attached videos as thumbnail pills above the Composer input (with a play badge, duration, file size, upload progress, and local playback when tapped) instead of inserting raw staged paths into the draft, and shorten sent staged video paths in Chat bubbles and pending echoes to clickable `Video #n` links that download and play from the Host via the system video player while keeping full-text Copy intact. (PR #817)
- Pick videos as well as photos from **Add Image** in the Composer. Photos and Live Photos continue to attach as image pills, while videos export straight to disk and upload through file staging (up to 64 MiB on macOS and Linux Hosts, 8 MiB on native Windows `herdr-core` Hosts) with their Host paths inserted into the draft. (PR #815)
- Fold Chat's Background Work strip into one line. With two or more items, the strip over the Composer gains a line that counts them by state, such as `2 running · 1 failed · 1 done`: tap it to fold the rows away, and tap it again to bring them back. The choice holds for every Agent and across launches, and a failure turns its count red without unfolding the rows. While the keyboard is up or a Blocked card shows, the one line the strip condenses to counts the same way, where it used to name the first running item. (PR #802)
- Reach a Host through [tailcat](https://github.com/tailscale/tailcat), a tunnel to one machine with no account and no network to manage. Run `tailcat serve 22` on the machine, add a tailcat network in Settings › Overlay Networks by pasting the address it prints, and choose that network on the Host's route: Heeler fills in the address, and the port is the one you served. The network's screen shows whether the machine is reached directly or through a relay. The address is kept in the Keychain, because anyone who has it can reach that port. Add Network now lists its four types in one row and describes the chosen one below. (PR #744)
- Copy a Pane's id on Herdr TUI and tmux Hosts with **Copy Pane ID**, which shows the id under its title: long-press an Agent or a Terminal in the lists, or open the More menu at the top of an Agent or the More menu of a Terminal. It is the id the server's own command line takes, such as `herdr pane read w1:p2` or `tmux send-keys -t %3`, so one Agent can be told which Pane to read or type into. (PR #782)
- Give an Agent's work to another Agent with **Hand Off**: long-press an Agent in **Agents**, or open the More menu at the top of the Agent, choose **Take Over** or **Second Opinion**, then pick another Agent on the same Host or **New Agent…**. Heeler writes the conversation to a file on the Host, without tool output or reasoning, and puts a message about that file in the other Agent's message box. Nothing is sent until you send it. Offered for an Agent whose conversation Chat shows, on a Host that takes **Add File**. (PR #782)
- Move an Agent or a Terminal to another Workspace on a Herdr TUI Host with **Move to Workspace**, from the same menus: pick one of the Host's other Workspaces, where it gets a new Tab, or **New Workspace**. What runs in it keeps running, a pinned Agent stays pinned, and an open Agent follows the move. (PR #782)
- Browse an Agent's Host from **Files** in the Agent detail's menu, on macOS and Linux Hosts of every Server Kind: a read-only sheet that opens in the Agent's directory, one page a folder, with **Sort By** (Name, Date Modified, Size), **Show Hidden Files**, a filter, **Home**, **Go to Folder…** (which also takes a file's path), pull to refresh, and a green mark on anything changed in the last ten minutes. Text and Markdown open in place, a megabyte at a time for a long log; images, video, sound, PDFs and other documents open from a copy that is removed when the preview closes; any file up to 64 MiB can be shared or saved to the Files app, and **Add Path to Message** puts its path in the Agent's message. A file arrives in pieces sized to the connection, so a download over a slow one holds the terminal's output for a second or two at a time rather than for as long as it runs. While the Host is not connected a folder keeps its listing, dimmed, and reads itself again when the connection returns. Nothing on the Host is changed, and a Host whose SSH server offers no SFTP says **Files Unavailable** without retrying on its own. Not offered on native Windows Hosts yet. Tried in the Simulator against Herdr TUI, herdr-core, tmux and Rex Hosts on macOS, and over links held to 250, 50 and 15 kB/s; not yet on an iPhone or iPad. (PR #781)
- Show Claude Code's background commands and Monitors in Chat's Background Work strip and sheet, beside its Subagents and Workflows: a Bash command the Agent runs in the background, one that outran its timeout, and a Monitor each get a row with the command, what the Agent said it does, and how long it has run, until it finishes, fails, or is stopped. The command's row in the conversation reads as running until then, with the exit code when it fails, and a Monitor's event now shows what it reported. Claude Code doesn't say which commands are servers meant to keep running, so those are listed too. (PR #780)
- Show each Agent's mark in **New Agent**'s **Agent** and **Preset** pickers and in **Launch Preset**'s **Harness** picker without the parenthesized executable name, and add official marks for Pi and Oh My Pi across the Console, Agent detail, and **New Agent**. (PR #776)
- Send a `/command` that Chat's `/` menu doesn't offer, such as Claude Code's `/clear`, with **Send Anyway** on the notice that refuses it. The draft goes once as typed, after the same input box check as any message; everything else Chat refuses still can't be sent. (PR #774)
- Move a Host back to a direct route by itself. When a Host is connected through an overlay network or a Jump Host and one of its direct routes comes into reach, such as its LAN address when you get home, Heeler reconnects the Host's Servers over the direct route. It checks when the device's network changes and when you return to Heeler, and **Reconnect** still tries every route again. (PR #773)
- Pair a machine that runs herdr-core or tmux without herdr by scanning a code. Run `npx -y heeler-pair@latest` in a terminal on the macOS or Linux machine (Node 20 or newer), check the addresses your device can reach, and scan the Pairing Code with **Scan to Pair**: this device's key is enrolled and the machine's key fingerprint is pinned, with no address to type and no key to copy by hand. `--port` and `--address` cover a machine behind a port mapping, and the Setup Guide shows the command. (PR #770)
- Show Antigravity CLI (`agy`) Swarms in Chat on macOS and Linux Hosts with a live Swarm bar above the Composer, a 3-tab Swarm sheet (**Board**, **Members**, and **Overview**), read-only worker sub-conversation views, `/swarm` in the `/` skill menu, and Working status promotion while task workers actively run. (PR #763)
- Connect to a running Rex server on macOS and Linux over SSH, as an experimental Server Kind built and tested against Rex 0.1.0-preview.14 (API revision 12) on macOS; a Rex that does not offer revision 12 is refused, with the revision it offers when Rex says. A Host lists its Rex server among its Servers when Heeler looks at it, as running where it finds a socket this account may use and as not running where Rex is installed without one, and turning it on keeps the socket it found; Add by Name does not offer Rex. Neither detecting nor connecting starts a Rex server or runs the `rex` command. Linux follows where Rex keeps its socket, but has not yet been tried against a Linux Rex server. (#759)
- See Rex sessions as Workspaces, windows as Tabs, and terminals as Panes in the Console, with a session's terminals outside any window under a Detached Tab, kept current as they change in Rex. A Rex terminal running Claude Code, Codex, or another coding Agent Heeler knows is listed under Agents with the status the Agent reports to Rex, read from events on the connection Heeler already keeps, and opens in the Agent detail with its terminal and the Composer; a Rex Agent that finishes a turn reads Done until you look at it on this device, in Chat or its terminal, as on the other Server Kinds; a session whose terminals are all Agents is listed under Agents only, and a connected Rex Host with nothing to list leaves By Host instead of showing a bare heading; a status from a program that has since exited reads Unknown, and an Agent started as a terminal's own command or with `exec` stays under Terminals. Settings › Agent List Fields lists a Rex Host beside the others, starting from Heeler's default fields, so its rows also take fields such as `backend`, which reads `rex`. Rex has no Agent Notifications, Live Activities, Usage, or Changes, and nothing is started, renamed, or closed from Heeler yet. (#759)
- Open a live terminal that already exists on a Rex Host while other Rex clients keep showing it, painted from Rex's own redraw of the screen and its history, and type, paste, and send Snippets into it; after a dropped connection, nothing you typed is sent twice. Opening a terminal from Terminals, or an Agent's terminal, fits it to this screen before it appears, and leaving it or sending Heeler to the background gives the size back to the device that had it; coming back fits it again. A terminal another device sizes while you have it open, or one that could not be fitted, keeps that size, its lines wider than the screen wrapping, under a notice whose Fit to Screen takes the size back. So far this has been tried only in the iOS Simulator, not on an iPhone or iPad or with the Rex desktop app showing the same terminal. (#759)
- Use Chat with Claude Code and Codex running in Rex on macOS and Linux, with nothing installed on the machine: Heeler finds the conversation from the Agent's own process over the Host's SSH connection, or from the one you choose, which it keeps on this device, and a Codex started without `--no-daemon` gets the same notice as on other Hosts. Heeler types your messages, Stop, and Blocked card answers into the terminal through Rex without resizing it, never sending one twice. The Composer under the terminal sends the same way, and its Stop presses Esc only while the Agent still holds the terminal. Attach images and files from Chat or the Composer: Heeler uploads them over the Host's SSH connection, not through Rex, and types their paths with your message once; an attachment for an Agent opened before Rex restarted never reaches the new server's terminal, since an upload begun after the restart fails and Send refuses a path staged before it. Stop and Blocked cards follow the status the Agent reports to Rex, so an Agent that reports none reads Unknown and offers neither. Tried in the iOS Simulator against a running Rex server, with stand-in programs and with a real Claude Code and Codex, uploads included; there, Stop did nothing while Claude Code waited on a command it had put in the background. On an iPhone, a build from before Chat read hyperlinks sent one message from Chat to a real Codex 0.169.0 running in Rex, which answered it, then refused every later Send because that answer drew links. This build has not been tried on an iPhone or iPad. (#759)
- Use Chat with Pi and Oh My Pi running in Rex on macOS and Linux (Host Helper 0.5.10). They name their conversation through Heeler's extension, which Rex has no Host Helper to bring, so Chat says what is missing and offers Add Heeler's Extension…: it shows the one folder that Agent loads its extensions from and, only when you confirm, writes the one file there over the Host's SSH connection, replacing an older copy. Start the Agent again and Chat follows its conversation by itself, with Send and Stop as for Claude Code; without the extension, Oh My Pi is followed after its first message. In a Rex terminal the extension keeps one small file per running Agent in a `heeler-session` folder beside its own, and removes it when the Agent quits. Hosts with a Host Helper are offered the 0.5.10 update, which changes nothing outside Rex. Tried in the iOS Simulator with Pi 1.5.2 and Oh My Pi 18.12.3 in a running Rex server on macOS; not yet on an iPhone or iPad, on Linux, or with an Oh My Pi profile. (#759)

### Changed

- Show the empty-conversation **No Messages Yet** screen in Chat for a newly opened Antigravity CLI Agent before its first message, matching a new Claude Code conversation instead of showing **Waiting for Conversation** with **Show Agent Terminal** and **Check Again** buttons. (PR #822)
- Let Chat's conversation show beneath the Composer and the Background Work strip. Both are now glass in the theme's background instead of opaque cards, so the rows scrolling under them stay faintly visible, and they fade into the background toward the bottom of the screen where a grey band used to end in a hard edge. The Agent's status line, with its branch, changes, and latency, moves inside the Composer's card, where it no longer lies over the conversation's text. (PR #813)
- Browse large Antigravity CLI (`agy`) Swarm boards as a compact directory and read long posts in a dedicated **Post Detail** view: short posts still appear inline, while long posts preview two lines with a line count and open full Markdown on tap, expanding the sheet to full height with copy, `#seq` citation jumps, author-to-worker links, and a bottom previous/next pager. The Board filter bar now filters by **All**, channel, **Done**, **Stall**, and member, **Overview** Key Updates open directly in Post Detail, and long replies in a worker's sub-conversation fold behind a three-line preview card until expanded. (PR #812)
- Restyle Chat's Blocked cards, Background Work, and the Antigravity CLI Swarm sheet as quiet lists. A Blocked card puts its decline beside one filled button and folds the answers that also save a rule or switch the permission mode under **More Options**, with the command, file, or diff it asks about in a black terminal block. Background Work is one strip above the Composer and a sheet of grouped sections, where a glyph tells each row's state in place of a coloured pill. The Swarm's **Board** is a feed without cards, and **Members**, **Overview**, and a worker's sub-conversation are grouped lists with the same glyphs and terminal blocks. (PR #794)
- Open an Agent ready to type when a hardware keyboard is attached: the caret goes to the Composer, in the terminal and in Chat, and Direct Input takes its keys at once, so the first key reaches the Agent's terminal. Putting the keyboard away with the keyboard button or a pull keeps it away on the Agents you open after, until you raise it again or connect a keyboard. Without a hardware keyboard, and under a Blocked card, Agents open with nothing focused as before. (PR #784)
- Default Agent List Fields to two rows (`terminal_title_stripped` on the left and `host` on the right on Row 1, `workspace` on the left and `changes` on the right on Row 2, and Row 3 empty) on `herdr-core`, `tmux`, and `Rex` Hosts and when a Herdr TUI Host has no plugin snapshot; Herdr TUI Hosts with a `sidebar.json` snapshot still follow herdr's first two rows, keeping Row 3 empty until configured and placing `host` on Row 1 and `changes` on Row 2 by default. (PR #779)
- List each Host once by its Host name alone in **New Agent** and **New Terminal**, show a **Server** picker below **Host** only when the selected Host has more than one Server that can start the item, and remember the last selected Host and Server in **New Agent**. (PR #778)
- Show a Host's connection in one place, on the Host's page, and keep every Server of a Host on the same route: the first Server to connect picks the route and the rest follow it. **Routes** on the Host's page marks that route **In Use**, or each route **Failed** with its own reason when none reached the Host, and carries one **Reconnect** (**Stop** while connecting) for all of the Host's Servers. A Server's row there says only that Server's own state, such as **Running** with its version or why the Server itself stopped. When a route is waiting on a key nobody has confirmed, such as a new Jump Host's, the Host's page asks about it and reconnects once you trust it. A Server's page keeps its checks, plugin and Host Helper and drops the connection card, its copy of the Routes, the Host, Server Kind and Session or Socket rows, and the **Show in Heeler** switch, which is the Server's switch on the Host's page; opened from elsewhere in the app, it now has its Host's page behind it. (PR #773)
- Finish Scan to Pair on Add Host's Servers step. After a Pairing Code enrolls the device, Heeler looks at the machine and lists its Herdr TUI, herdr-core, and tmux Servers for you to turn on, instead of always adding one Herdr TUI Server. Pairing a machine that is already a Host turns the checked Servers on there rather than adding a second entry, replaces a host key that changed since it was added, and reconnects it. A code from a herdr outside `~/.config/herdr` still opens that Server's page. (PR #770)
- Sort the Agents list by Pin and Agent Status priority (`Blocked` / `Error`, `Done`, `Working`, `Idle`) across every Server Kind, ignoring Herdr TUI's `agent_panel_sort = "spaces"` plugin setting and keeping equal-status rows in stable Server and Workspace order across `All Agents`, `By Host`, `By Workspace`, and Host or Status filters. (PR #762)
- Say what to do when Codex shows that its conversation is open in another app, instead of only that Chat can't find the input box. Chat holds a message there and says to close the conversation in the other app and press R in the terminal or, when no other app has it, to stop Codex's shared server with `codex app-server daemon stop`, which also ends any other Codex on that server. (#759)
- Say that a machine can run herdr, tmux or Rex on the empty **Hosts** screen, in the empty Agents sidebar, and at the top of the **Setup Guide**, which named only herdr. (#786)
- Price `gemini-4-neon`, `gpt-6.2-astra`, `gpt-6.2-astra-law`, and `gpt-6.2-sol` in Token Usage, and use the current rates for `gpt-6-rosalind` and for `gpt-6-astra-law` above 272,000 tokens of context (price table 2026-11-21, in plugin 0.10.1 and Host Helper 0.5.12). (PR #805)
- Count each Host once in the corner status tile on **Agents** and **Terminals** and in the list it opens, whatever Servers the Host has on. A Host with several Servers is one row under its name alone and reads connected once any of its Servers is, and **Retry Now** and **Stop Connecting** on its connection sheet reach all of its Servers. A Server that fails on its own beside a connected one shows on the Host's row in **Hosts**. (PR #808)

### Fixed

- Bring the tab bar back when you go back from an Agent whose list has emptied behind it. Heeler reopens on the Agent you last had open, and when that Agent was gone and its Host listed no other, going back from **Agent Gone** often showed **No Agents** without the tab bar, which left Terminals, Usage, Hosts and Settings out of reach. An iPhone's list hears that you went back through its rows, and an empty list has none, so the Agent stayed open behind it. Going back is now also taken from the split view itself. Tried in the Simulator on an iPhone; not yet on a device. (PR #827)
- Keep a Host connected when you leave an Agent soon after opening it. Leaving cancels what the Agent's screen was still asking the Host, and a request cancelled while its SSH channel was being opened took the whole connection with it, so the Host showed **Reconnecting…** and came back, more often the slower the link and the faster you moved between Agents. The channel now finishes opening and only that channel is closed. A connection the server has stopped answering is still replaced, up to two seconds later than before. Tried in the Simulator against a Herdr TUI Host over links with 120 and 300 ms of latency each way; not yet on an iPhone or iPad. (PR #824)
- Keep the Agent strip under the Composer where you scrolled it when you switch Agents. Each switch started the strip again from its first chip and then brought the open Agent's chip into view, so a chip that was fully on screen when you tapped it jumped to the strip's edge. The strip now starts where the last one stood, and moves only when the open Agent's chip is cut off. (PR #823)
- Keep the Agent strip under the Composer to the Hosts the lists are filtered to. With a Host filter on, an open Agent's strip still offered every Host's Agents, in the terminal and in Chat; it now offers the filtered Hosts' Agents, and keeps the open Agent's chip when that Agent runs on another Host. (PR #823)
- Keep the Composer's status line the same height in Chat whether or not it shows Claude Code's permission mode. The mode's menu took its whole touch height in the line, so a Claude Code Agent's Composer stood about 15 points taller above the input than another Agent's, and its top edge moved as you switched between them. The menu keeps its touch height. (PR #820)
- Open Changes from an Agent's status line only when you tap the branch or the changes totals. The blank stretch between them opened it too, and with nothing changed that stretch runs from the branch to the latency, right above the message box and under the keyboard grabber, so a stray touch landed in Changes. (PR #818)
- Upload the original video file when you paste a video copied from iOS Photos into the Composer (through the text box's Paste action or **Paste Image**) or drag a video onto the Composer, instead of uploading its preview thumbnail as a static `image.jpg`. (PR #814)
- Keep the bottom of Chat covered while the Background Work strip folds. The fade under the Composer kept its old height for the first frames of the fold, so the conversation showed at full strength along the screen's bottom edge for a moment. The fade now belongs to the Composer and moves with it, through the fold, the keyboard, and a growing draft. (PR #813)
- Show Antigravity CLI (`agy`) subagents in Chat's Background Work strip, mark their `invoke_subagent` tool rows as running until they reply or stop, and keep the Agent in **Working** while a subagent runs. Antigravity CLI appends a note after the closing brace of `invoke_subagent`'s JSON block, which caused Heeler to drop the subagent id from real transcripts. (PR #811)
- Stop an Antigravity CLI Agent's terminal on a herdr-core Host from jumping through its history when the keyboard comes up or goes away, or right after the Agent opens. Antigravity CLI prints its whole conversation again every time its terminal changes size, and on a slow connection that reprint was drawn piece by piece as it arrived, so old lines flashed past for seconds. It is now drawn once, when all of it has arrived. Until then the terminal stays as it was, after a keyboard change and when an Agent opens. (PR #804, PR #806, PR #807)
- Point at the Host's route when a route names an address its overlay network can never reach, such as a name on ZeroTier or another machine through a tailcat tunnel. The Host's page and the checks said the network was misconfigured and sent you to Settings › Overlay Networks; they now say **Overlay network “…” cannot reach this address** and to change the address in the Host's route. In **Routes**, an address stays on one line beside **In Use** or **Failed** while it fits, and a longer one wraps before a dot or its port, never inside a number. **New Host** names the overlay network a route already uses under **More Options**, where it suggested adding one. (PR #797)
- Show an Antigravity CLI tool call's command, path, or search pattern in the monospaced face in Chat, and the Agent's own line about the call in the text face. The two were set the other way round, so a command read as prose and its description as code. (PR #795)
- List Agents and keep their status moving on a Host that runs tmux 3.8 (Host Helper 0.5.11). tmux 3.8 prints braces, tabs, and newlines in a Pane's options with a backslash, and prints no process id for a Pane kept after its program exited (`remain-on-exit`); Heeler took both for a damaged line and dropped the Pane. An Agent whose conversation Heeler's Claude Code hooks, its Pi and Oh My Pi extension, or a Chat pick had recorded on the Pane left **Agents** and **Terminals**, and the hooks wrote no status after a session's first event. Heeler, the Host Helper, and the hook script now read both forms. The hook script on a Host is replaced the next time Heeler starts Claude Code there, or when you add the hooks again. (PR #793)
- Deliver Live Activity updates and Agent Notifications to a device whose push token is longer than 200 characters (Host Helper 0.5.11). An iOS 27 Simulator issues a 256-character Live Activity token, and both the Host and the Push Relay dropped it without a word, so its Live Activity never updated. Both now accept up to 1024 characters. A self-hosted Push Relay needs a redeploy, and a herdr TUI Host picks its side up with plugin 0.10.1. (PR #789)
- Keep a Host in **Connected** on the **Hosts** tab, on its **By Host** header in **Agents** and **Terminals**, and on **Routes** (**In Use**) while any of its enabled Servers is connected, even when another enabled Server on the same Host is stopped or not running; each Server's own badge and row still show its individual state. (PR #790)
- Float Host connection and recovery status in the bottom-right corner tile across **Terminals** (**By Workspace** and **By Host**) and **Agents**' **By Host** view as well, removing the inline reconnecting and unavailable rows that pushed Agents and Workspace cards down. (PR #790)
- Keep a Host's connection steady when its SSH server offers no SFTP. With Chat open on such a Host, Heeler replaced the connection over and over and showed **Reconnecting…** each time, because every new connection asked for SFTP again and a refusal costs the connection. Heeler now asks once and remembers the refusal while the app runs: Chat says it needs SFTP, Files says **Files Unavailable**, and nothing asks again until you tap **Retry** in Chat, **Check Again** in Files or **Reconnect** on the Host, or attach a file. Turning SFTP on later recovers without restarting the app. (PR #788)
- Answer Claude Code 2.1.328 Blocked cards in Chat when the prompt draws a left quote bar or an unattended auto-block countdown: wrapped descriptions, commands, and reasons drop the `│` bar and match their pending call in the Transcript, Edit and Create diff boxes leave post-diff warnings outside the diff, and a ticking countdown no longer resets Amend drafts or refuses answers with **This prompt changed. Check it before answering.** (PR #783)
- Scope **New Agent**'s **Preset** picker to the currently selected Agent so another harness's presets never appear under it, and list all installed harnesses' **Launch Presets** inside the **Agent** menu so choosing one there jumps **Agent** to that harness and selects the preset. (PR #777)
- Scroll large Antigravity CLI (`agy`) Swarm boards and worker conversations smoothly without stutter or position jumps while workers actively run: Board posts and worker steps parse Markdown off the main thread, recycle off-screen cells in a `UICollectionView` timeline with preserved row heights and Copy / Select Text menus, incrementally append board posts and worker transcripts instead of re-scanning or re-downloading `1 MiB` tails every second, and keep worker ticks from invalidating the Chat timeline. (PR #771)
- Clear an Agent's Done status to Idle reliably after opening it on iPhone, even when SwiftUI sends a spurious disappear while Chat stays on screen or when you return to the Agents list while background SSH reads are still queued on the Host. (PR #761)
- A Claude Code on a Rex Host that has finished its turn while a command it put in the background still runs reads Done or Idle, and Chat and the Composer offer Send. It read Working for as long as the command ran, with a Stop that did nothing. Stop still never ends that command; end it in the terminal. (PR #775)
- A Rex Agent's detail restored when Heeler starts again shows Loading Agents… until the Host has said what its terminal runs, instead of Agent Gone for a moment before the Agent appears. (PR #775)
- Read a part of a file on the Host without the Host sending up to 256 KiB more than was asked for. Chat's older history and its images, which read a part of a file away from its end, each pulled that much extra over the Host's connection: slower on a slow link, with the terminal's output waiting behind it. (PR #781)
- Show **More Options** on **Add Host** in the app's language under Japanese, Simplified Chinese, and Traditional Chinese. It stayed in English. (PR #794)
- Show the hint under **More Options** on **Add Host** in the app's language under Japanese, Simplified Chinese, and Traditional Chinese: the route's port, the overlay network or Jump Host it goes through, and where to add one. It stayed in English. (PR #798)
- Show the rest of **Add Host** in the app's language under Japanese, Simplified Chinese, and Traditional Chinese: its title, the step names, the Trust and Servers steps, and the failure it shows. The buttons at its bottom, such as **Connect** and **Trust and Continue**, were never passed to translation and now are. (PR #799)
- Put no space after a full-width full stop where Heeler sets sentences side by side, so Chinese and Japanese text has no wide gap there: the **Add Host** hint, the confirmations for removing a Host or a worktree, a connection error followed by what to do, the coverage note in Usage, and why a Hand Off cannot start. (PR #799)
- Keep your Agent List Fields in the Live Activity updates a Herdr TUI Host pushes when they include `backend` (plugin 0.10.1). The older plugin took a layout that held the field for malformed and pushed updates without rows, so the Live Activity showed each Agent's default lines. Update the Heeler plugin on the Host; nothing is registered again. (PR #805)
- Show the Pairing Code in herdr's pairing popup only where it fits (plugin 0.10.1). A code cut by a short or narrow pane looked whole and never scanned; the popup now says how many rows and columns the code needs, shows it once the pane is large enough, and redraws it when the pane is resized. (PR #805)

## [0.1.20]

### Added

- Add an optional `backend` field in Settings › Agent List Fields that renders the Server backend (`core`, `tui`, `rex`, or `tmux`) separately from the Host name in Agent rows and Live Activities. (PR #758)
- Save a conversation title in Rename even while an Agent is running: Heeler confirms with an optional **Save and Don’t Show Again** choice, shows the new title on this device right away, and sends the native rename command automatically once the same Agent and conversation stop. (PR #752)
- Clear the prefilled title or name in Rename, Rename Agent, and Rename Workspace in one tap with the trailing clear button, keeping focus in the field. (PR #752)
- See which Hosts hold an older Heeler Plugin or Host Helper than the app carries without opening each Server's page. A card above the Hosts list counts the updates, the Hosts tab shows the count as a badge, each Host's row carries a tag, and Host detail lists the Host's Plugin and Helper versions. **Update All**, on the card and on the new Updates page, updates every Host's installed Plugin and Helper, Hosts side by side, and Updates opens once after an app update that brings newer versions. A first install still goes through its Server's page. An update that fails says whether nothing changed, whether the Host never answered (Heeler then reads it again), or whether the Helper needs **Repair**, and keeps **Try Again** with the Host's own words to copy and a link to the new [updates guide](https://docs.heeler.bybee.dev/updates) for updating on the Host by hand. (PR #751)
- Turn a Host's Codex Usage Limits on or off in Usage Limits, enabled by default (Host Helper 0.5.9). Turning Codex limits off hides Codex plan windows across Usage and widgets, omits turned-off Usage Limits entries from the Usage overview list and iPad strip, skips `codex app-server` rate-limit reads on updated Helpers and plugins, and keeps local Codex Token Usage counted. (PR #749)
- Show Antigravity CLI (`agy`) Token Usage, Usage Limits, and Accounts in Usage, widgets, and Settings › Agents & Accounts on macOS and Linux Hosts (plugin 0.10.0, Host Helper 0.5.8). Token Usage scans local `transcript_full.jsonl` files without network requests; Usage Limits ask the Host's `agy` CLI (`1.1.11` or newer) for its Gemini and Claude & GPT plan windows without reading credentials or Keychain items directly, and are enabled by default per Host with a toggle in Usage Limits to turn them off. Added Antigravity Accounts report their own Token Usage while keeping the Host's single sign-in Usage Limits on the Default Account. (PR #748)
- Show Antigravity CLI Subagents, Workflows, and non-daemon background commands in Chat's Background Work strip and sheet on macOS and Linux Hosts, and keep an Idle or Done Antigravity CLI Agent shown as Working in the Console while a live connected transcript read confirms non-stale running Background Work, returning to Idle once that work finishes without masking idle permission cards or foreground turn state. (PR #743)
- Step backward or forward through your prompts and command bubbles in Chat with the bottom-right Liquid Glass jump capsule: tap `↑` or `↓` to move one message earlier or newer (returning to live output after the last prompt), or long-press `↑` or `↓` to jump straight to the top or bottom of the conversation. (PR #735)
- Show and switch a Codex conversation's model and reasoning effort from Chat's header title pill (`<Model> · <effort>`), matching Claude Code's header menu. Choices load from the Host's `$CODEX_HOME/models_cache.json` with built-in presets as a fallback, and selecting a model or effort sends `/model <slug>` or `/model --reasoning=<level>` for the current session once the terminal confirms the change. (PR #734)
- See and switch an Antigravity CLI conversation's model and effort from Chat's header title pill, as Claude Code's Chat already offers. The pill reads the active model and effort from the live footer, the startup banner, and the transcript's setting changes and planner replies, groups models offered on the Host (`agy models`, with a built-in fallback catalog) by family and effort, and sends `/model` or `/effort` into an idle empty input box while confirming the screen reply. (PR #733)
- Upload images and files over SFTP from the Composer, Direct Input, and Chat on macOS and Linux tmux Hosts, inspect uncommitted Git changes in Changes, and browse or insert Host skills from Skills and the `/` menu. (PR #731)
- Connect to macOS and Linux tmux 3.3 or newer Hosts over SSH. Adding a Host by hand detects a running tmux server alongside Herdr TUI and herdr-core so you can confirm Server Kind and pick the tmux socket name. Connecting never starts a server; Host detail warns if variables from an agent session leaked into tmux and shows how to clear them. (#726)
- See tmux sessions as Workspaces, windows as Tabs, and panes as Panes in the Console, with Pins and seen marks kept per server run. Start Agents, Terminals, and Workspaces from Heeler, rename Workspaces, close panes, windows, or sessions cleanly, and check out or remove Worktrees at `~/.heeler/worktrees/<repository>/<branch>`. On Linux, New Workspace can start a stopped tmux server; on macOS, Heeler asks you to start tmux on the Mac first. (#726)
- Open a live terminal on one tmux Pane alongside your desktop clients, sizing the window to fit your screen and staying within an open desktop terminal on the same window, then handing sizing back when you leave. Direct Input withholds modified Return and Escape chords that tmux or the Agent has not enabled extended keys for, so their names are never typed as text; Control-J and Option-Return insert a new line without extra setup. (#726)
- Send and Stop from the Composer on tmux Hosts, pasting and submitting only while the same Agent holds the pane, and stopping Grok Build or a Blocked Agent too. Open Chat on macOS and Linux tmux Hosts for Claude Code, Codex (`--no-daemon`), Grok Build, Pi, and Oh My Pi (OpenCode stays terminal-only), with Send, Stop, Blocked prompt buttons that do not resize the window, and Choose a Conversation. (#726)
- See Agent Status on tmux Hosts from Claude Code hooks (passed automatically for New Agent, and reviewable or removable per Account under **Claude Code Hooks** on Host detail), Grok Build's status edit from **Unknown** (undoable under **Harness Edits**), and the optional Host Helper, which adds status reading for Codex, Grok Build, and OpenCode (OpenCode from source review), Pi and Oh My Pi extensions for status and Chat binding, desktop Esc cleanup for Claude Code, Agent Notifications, Live Activities, and Usage. (#726)
- Show Antigravity CLI conversation titles from each conversation's annotation file on macOS and Linux Herdr TUI and herdr-core Hosts, including after `/rename` in the terminal or from Heeler, without configuring `settings.json` or window-title scripts. (PR #730)
- Turn speech into text on the device with Voice Input's On Device service, from iOS 26. While you speak, the Composer becomes a recorder outlined in red that shows the text as it is heard; Stop puts it in the draft and Send sends the draft with it. It needs no API key, listens for one chosen language with English words inside it, and uses your Keywords as hints. Its speech model downloads from Settings › Voice Input, or from the recorder when it is missing. (PR #727)
- Rename an Antigravity CLI conversation from its More menu or the Agents list's long-press menu on Herdr TUI Hosts. Save sends `/rename <title>` and confirms the rename from Antigravity CLI's screen reply or updated terminal title; automatic title generation stays disabled because `/rename` with no title is not supported by Antigravity CLI. (PR #723)
- Fill a password into a Shell Terminal with iOS Password AutoFill. When the last line on screen asks for one, such as `[sudo] password for zeng:` or an SSH key's passphrase, a Fill Password button floats over the terminal, and Enter Password… in the More menu opens the same secure field at any time. Its eye button shows the password while you check it. The password is typed in without Return, so you submit it yourself; it does not go through the clipboard and Heeler does not keep it. (#703)
- Open an image whose path an Agent writes on a line of its own in a code block, by tapping the line or with Preview Image in the message's menu, as a path written as inline code already opens. The line shows in the tint color without a photo symbol, so the block's lines stay aligned; code that only mentions an image, such as `cp a.png b.png`, stays as it is. (PR #710)
- Chat shows Antigravity CLI conversations on macOS and Linux Herdr TUI
  Hosts: messages, reasoning, tools with their file changes, background
  commands and compactions. Chat sends prompts and the skills Antigravity
  CLI offers as commands, stops a turn with Esc and then the background
  commands that turn left running, holding a message sent meanwhile from
  Chat or the terminal, and answers its command, file edit and file
  creation permissions, its questions (several at once, multi-select or
  written) and its trust prompt from cards. It holds a
  message, with the reason, while Antigravity CLI's screen
  shows no empty input box, since a permission dialog on screen would
  take it as its answer. macOS and Linux herdr-core
  Hosts offer it too, following the conversation from its first message,
  sent from Chat or the terminal. Windows herdr-core Hosts don't offer it.
  (PR #705)

### Changed

- Float Host connection and recovery status as a compact corner tile in the Agents list (`All Agents` and `By Workspace`) instead of placing a row above the inventory: the rounded-square tile expands briefly to name the Host or summary when a condition begins or escalates to a failure, settles into a `server.rack` tile with a linear bottom progress bar (or a static red bar and `!` badge when stopped, and a count badge when multiple Hosts have issues) so it never shifts Agent rows or resembles circular Agent Status Rings, and opens the Host's connection details or issue summary on tap. (PR #760)
- Show the Host's own name without its Server Kind in the Agents and Terminals lists, Workspace cards, By Host headings, and the Host filter: choosing a Host in the filter shows every Server it has on, and By Host lists each Host once with all of its Servers' Agents or Workspaces and a Server-named status row under the heading for each Server with a problem. (PR #758)
- Keep loading earlier Chat messages while holding Jump to Top (`↑`): reaching the top of loaded history pauses 500 ms, gives haptic feedback, loads the next earlier page, and continues scrolling upward as updates arrive until you let go or reach the start of the conversation. (PR #750)
- Show staged images in sent Chat user bubbles and pending echoes as numbered `Image #n` links instead of raw temporary Host paths, while keeping tap-to-preview, context-menu preview, and full-text Copy intact. (PR #746)
- Draw the Hosts list with compact inset-grouped rows and color-coded Server badges: each row aligns its status icon, content column, centered latency, Retry button, and chevron along one horizontal axis, omits a duplicate subtitle when an unnamed Host already reads as its account and address, middle-truncates long names and badges while giving connection errors up to two lines, and caps inline active badges at four with a `+N more` summary before newly discovered Servers. Server badges drop inner status dots in favor of state-colored capsules and format names compactly (`Herdr Core`, `Tmux`, `Herdr TUI` for the default session, and the session name alone for named Herdr TUI sessions), while Host detail omits trailing latency from Connected Server rows. (PR #745)
- Present Chat's Background Work as structured activity cards painted in `AgentStatusPalette`: the strip over the Composer and the Background Work sheet lead with each item's human summary alongside status and kind badges (`Command`, `Subagent`, `Workflow`) and tabular elapsed time, and place shell commands in a recessed two-line terminal box that expands on tap to inspect or copy the full command. (PR #743)
- Preview images attached in the Composer as a horizontal strip of compact thumbnail pills above the text input instead of inserting raw staged Host paths into the draft. Each pill keeps a fixed size while showing upload progress, dimensions and file size, and a remove button, scrolls edge-to-edge across the card while keeping end margins at rest, scrolls to newly added or completed uploads at the end, and opens a full-screen zoomable preview when tapped; Send appends the staged Host paths automatically. (PR #742)
- Add a computer once, however many servers it runs. A Host is now the machine, and Host detail lists its Servers (Herdr TUI sessions, herdr-core, tmux sockets) with a switch each. Add Host is three steps, Connect, Trust and Servers, and finds what the machine runs, so there is no kind to confirm afterwards; a Host can also be saved with nothing on, or when it cannot be reached yet. Each Server that is on keeps its own page with its connection, checks, plugin, Host Helper and sessions. Hosts added once per kind before now show as one Host with those Servers, and nothing has to be added again. Servers that turn up later are marked in the Hosts list and stay off until you switch them on. Duplicate is gone from a Host's menu, since another Server is a switch on the same Host. (PR #739)
- Show only the working directory's folder name in the Agents list's `directory` field, and add a `path` field in Settings › Agent List Fields for the full directory path, with `~` for the Host account's home. Live Activities render both fields once the Host's plugin or Host Helper updates. (PR #732)
- Stack Chat's unavailable-conversation actions vertically as equal-width primary and secondary capsules, shorten Codex's shared-server placeholder message to an inline monospaced resume command, and move its troubleshooting guide link below the capsules as Learn More. (PR #728)
- Keep music and other audio playing where it plays while Voice Input records, including on a Bluetooth speaker or headphones, instead of stopping it. Recordings are kept in memory only, never in a temporary file. (PR #727)
- Send a Chat message to Antigravity CLI while a turn is running whenever its terminal shows an empty input box, so Antigravity CLI queues the message for the turn instead of holding it until Idle; dialogs, drafts, bash mode and open panels still hold with the reason. (PR #725)
- Keep the Console's Host filter across app launches alongside its Status filter, and shorten Antigravity CLI's Waiting for Conversation message in Chat to match Codex's. (PR #724)
- Draw Chat's tool groups and tool calls as single-line rows like its reasoning rows, with a vertical guide line beside the calls inside an open group, instead of full-width cards; a tool call's output still opens in a raised box below its line. (PR #722)
- Put More at the left end of a Shell Terminal's input row, before a smaller paste button that is a bare glyph like the row's others. (#703)
- Read one status mark per Agent in the Dynamic Island, with bounded overflow, Host tiles when multiple Hosts are configured, and the full Host name above expanded Agent rows. (PR #719)
- Identify each Lock Screen Live Activity by its Host name on the system material, with status glyphs and Working, Needs you, or Done beside the configured Agent fields. Counts-only summaries and overflow keep the full inventory visible. (PR #718)
- Rank Hosts' Live Activities by Agent Status on the Lock Screen and in the Dynamic Island, with Blocked above Working, Working above Done, and empty activities last. (PR #720)
- Mark a Chat message Queued, with a clock, only while the Agent's program holds it undelivered, as Claude Code and OpenCode record. Once delivered, it reads like any other message inside the turn it reached, instead of keeping Sent while working for good. (PR #711)
- See Chat, its diffs and the app around it in the terminal theme of the mode in force. Heeler is drawn light or dark as that theme is, so a dark theme for Light Mode darkens the whole app, sheets included; the Composer, its Agent strip and the sidebar's cards become neutral veils over the theme. Settings > Appearance gathers Mode and the Light Mode and Dark Mode themes in a Theme section of their own, and Light Mode now defaults to Default. (PR #679)
- Codex's question card names its page beside its title, `1 of 2` as a
  question form does, and none for a single question, instead of a
  `Question 1/2` line above the question. (PR #705)
- When a command in a Shell Terminal starts an Agent, the Agent's terminal
  keeps the keyboard up as it takes the screen over, as Back and the
  Terminals drawer already do. An Agent that opens on Chat, whether it
  starts in the shell, is chosen from the Terminals drawer of a Shell
  Terminal or an Agent's terminal, or comes from the Agent switcher or New
  Agent on an Agent's terminal, takes over once the keyboard has gone down,
  so Chat's own buttons, such as Choose a Conversation, are not left under
  the keyboard. (PR #705)
- Say what the Host Helper is before it is installed: its sheet now reads as
  a background service for Agent Notifications, Live Activity, Usage, and Pi
  and Oh My Pi Chat, rather than naming only the first three. (PR #709)

### Fixed

- Cache every Agent row layout field (`terminal_title`, `terminal_title_stripped`, plugin `$custom` and `label:<key>` tokens, and Antigravity CLI `.pbtxt` conversation titles) alongside each Herdr TUI Host's `sidebar.json` layout and `agent_panel_sort` in saved Chat directories, so the Agents list keeps the same rows, fields, and ordering before and after a Host connects. (PR #757)
- Open Chat faster and without layout jumps across visits and slow links: Heeler keeps each Agent's built timeline and measured row heights across visits, warms timelines after background prefetches, confirms unchanged saved transcripts from their size, start, and trailing bytes instead of re-downloading a `1 MiB` tail window, clears offline open backoff as soon as a Host reconnects, and gives foreground Chat priority ahead of background SFTP prefetches, Antigravity CLI title scans, and Git change reads. (PR #756)
- Retire Claude Code Workflows and Subagents in Chat's Background Work when they stop or abort without a `<task-notification>`, using `TaskStop` results, `turn_duration` pending background counts, off-chain ends, and `<session>/workflows/<runId>.json` run files, and hide the floating Background Work strip over the Composer once both the foreground turn and all Background Work have ended. (PR #755)
- Keep `[Image #n]` placeholders tappable and previewable in Claude Code Chat bubbles while a message is Queued, after it is absorbed mid-turn into a running turn, and when Claude Code resizes a pasted image and appends dimension metadata to its `[Image: source: …]` transcript note. (PR #754)
- Confirm live Antigravity CLI Background Work on the Host so multi-hour background commands and Subagents stay Running with a moving timer and keep the Agent Working instead of dropping to Idle and `No recent updates` after three hours of transcript silence, while tasks stopped in `/tasks`, Subagents finishing after an interrupted turn, or sessions exiting on the Host retire cleanly before Antigravity CLI writes to the parent transcript. Quiet or unconfirmed items in the Background Work sheet now group under `Not updating` rather than `Running`, and Background Work cards and Chat tool rows omit the disclosure chevron whenever they have no hidden details or truncated text to expand. (PR #747)
- Date the Usage widgets by when the Host last read its figures, not by when Heeler asked. The first answer after a quiet spell is the Host's cached report while it refreshes, which can be hours old, so a widget could show an earlier 5-hour window as current and skip the next re-read. The background refresh also waits up to 18 seconds for that refresh instead of 9. (PR #736)
- Start a new Live Activity when you open Heeler with Agents still working after iOS ended the last one, such as at its eight-hour limit. Heeler used to take over the ended activity, which shows no more updates, and wait for an Agent to change. Opening Heeler also retries a start iOS refused while Heeler was in the background. An activity you swipe away still stays away until an Agent changes. (PR #737)
- Keep the Workspace drawer handle clear of the message-jump buttons on an Agent terminal's trailing edge. With the keyboard open, the terminal was short enough for the two to overlap. The handle now steps above the buttons, or below them when they sit at the top, without landing on the Attach Links button, and goes back to where you left it once there is room. (PR #738)
- End Check Again's spinner in Chat on iPhone once Heeler has checked for the conversation, instead of leaving it spinning after SwiftUI's spurious disappear stops the view's task. (PR #728)
- Align Chat's notice rows, such as finished background commands, with its reasoning and tool rows: their icons and titles now share the same column and text size, their details indent under the title, and every inline row icon fits a uniform square so wide symbols match narrower ones. (PR #729)
- Keep an Antigravity CLI Chat on the main conversation while Antigravity CLI runs subagents. On Herdr TUI Hosts each subagent step reported the subagent's own session id, so Chat switched to the subagent's steps instead of the conversation shown in the terminal. (PR #721)
- Scroll the Agents list without stutter while an offline or slow Host retries in the background. Each connection attempt had re-evaluated the Console's tabs and every visible Agent row across Hosts, built lifted card previews upfront, and read credentials and Notification Keys from the Keychain on the main thread. Now other Hosts' rows stay untouched, row menus build only when opened, and Keychain reads stay off the main thread. (PR #717)
- Scroll the Agents list, and read or type in a Chat, without stutter while Agents change status or a Chat streams. Each status change had rebuilt the whole Console, every row of the list and the open Chat with it. Now only the rows that change are rebuilt, and an open Chat is left alone by other Agents' changes. (PR #715)
- Open a long Chat with less of a pause. It built about twenty messages, most of them long answers above the screen, where it now builds the few that show. (PR #715)
- Pull down in Chat for earlier messages and have the list bounce back when you let go, rather than snap to the top. Earlier messages that arrive while you still hold the pull no longer move what is under your finger, and arrive with a shorter pause. (PR #715)
- Keep a Host connected when a command, a file read or a terminal's exit is cut short as it finishes. Heeler could then send one message more for a channel the server had already closed, and OpenSSH dropped the connection, which showed as a reconnect. (PR #715)
- Draw the paste button in a Shell Terminal's input row and in Direct Input's keys in the terminal theme's light or dark. With a dark theme and the system in light mode, it showed as a white circle. (#703)
- List an Agent typed into a PowerShell terminal on a Windows herdr-core Host in Agents while it runs, and return it to Terminals when its exit puts PowerShell's path back in the title. Because PowerShell stays the terminal's foreground process on Windows, an Agent started at the prompt had stayed in Terminals. (PR #678)
- Open a herdr-core Agent or Terminal at its latest screen. A long session that never leaves the main screen, such as Antigravity's, scrolled through its history for seconds before it could be used, because that history was drawn piece by piece as it arrived. It now appears once it has all arrived, with Connecting… shown until then. (PR #684)
- Start a New Agent, New Terminal or Template in a Herdr desktop space on a herdr-core Host where the space's shell is now, as the desktop app does, rather than in the folder the space was made in. A space made while another was shown had started them in that other space's folder, and a new Worktree had come from that folder's repository. (PR #677)
- Hold a Chat message at once while Oh My Pi or OpenCode reports Working, instead of showing it as Sending until Heeler has read the Agent's screen. The notice clears on the next status change. (PR #705)
- On a herdr-core Host, a Chat that can't tell the conversation and shows none refuses a message at once, instead of showing it as Sending while Heeler checks the Host. (PR #705)
- Fade a Blocked card's options where they run past its scroll edge, and flash its scroll bar as they start to, instead of cutting an option off flat with no sign of the answers below it. (PR #705)
- Show why a Send or Retry was held even while an earlier message's failure shows. A held Retry keeps its own failure, instead of showing the passing reason as its error after the hold ended. (PR #705)
- Replace Chat's Composer with a progress indicator as soon as an Agent reports Blocked, or as soon as a new Antigravity CLI shows before herdr reports its status, until Chat has read the dialog for its card, instead of showing the Composer for a few seconds first, as before Antigravity CLI's trust prompt. (PR #705)
- When a Blocked card's answer can't read the Agent's screen, as a herdr-core Host's first read can miss its time limit over a slow link, read it once more instead of refusing the first tap. A second failure still says nothing was sent. (PR #705)
- Keep Chat's messages and its Collapse Steps and Jump to Latest buttons clear of the Workspace terminals handle, instead of the handle covering their right-hand ends, such as a tool's check mark or Allowed. (PR #705)
- Open the Workspace terminals handle, and pick from the panel it or the header's Terminals menu opens, on an Agent Ended, Terminal Ended or Session Ended page, instead of the page's dimmed background taking every tap and drag. (PR #705)
- On herdr-core Hosts, an Agent started by typing its command in a Terminal shows the directory it runs in, in its Agents row and its header, rather than the one the Terminal started in. Its Workspace still follows where the Terminal started. (PR #705)
- On herdr-core Hosts, the Core Environment notice also names a variable the core's Terminals inherit from its `herdr-core hold`, which can carry the environment of whoever started the core when the core's own process does not, as on a Mac whose core launchd runs. Heeler checks again when a Terminal starts, so a hold that came with the first Terminal is read without reconnecting. (PR #705)
- The Host Helper is set up on a Node.js install, passing over another program's bundled runtime that a version manager's shim or the `PATH` leads to first, as mise's did to cursor-agent's, for one later on the `PATH`. It names fnm's default alias, Homebrew's `bin`, `/usr/bin` or another manager's stable link where it finds one, rather than the versioned binary that link leads to, so an upgrade no longer strands it on a removed version. A plugin install likewise goes on past an `npm` on the `PATH` whose Node.js is too old. A Helper already installed changes at its next Install, Update or Repair. When the Node.js the Helper recorded has gone, Usage runs its query with the service's Node.js, but the Helper still starts its background refresh with the recorded one, so once the last refresh is a minute old Token Usage reads as failed and Usage counts nothing for that Host, until the Helper restarts, as a Repair makes it. Keeping that refresh running needs the Helper's next version. (PR #705)
- Usage counts a Host once however many of its Servers can read it. The Usage tab, its widgets and Accounts in Settings list the Host a single time instead of once for each Server, so All Hosts no longer adds the same tokens and estimated cost up again for every Server, and a Host is "Not included" only when none of its Servers can read Usage. (PR #741)

## [0.1.19]

### Added

- Open an image you sent to Claude Code or Codex by tapping its `[Image #N]` in your message, or with Preview Image in the message's menu, when it was pasted from a file, as Heeler's attached images are. (PR #674)
- Read Heeler in Traditional Chinese (Taiwan). On a Traditional Chinese device, or with Traditional Chinese chosen as Heeler's language, everything Japanese and Simplified Chinese cover presents in Traditional Chinese, permission prompts included. (PR #668)
- Read Heeler in Simplified Chinese. On a Simplified Chinese device, or with Simplified Chinese chosen as Heeler's language, everything Japanese covers presents in Chinese, permission prompts included. (PR #662)
- Find Heeler's language in Settings > Language, which names the language Heeler shows and opens Heeler's page in iOS Settings, where iOS keeps each app's language. (PR #662)
- Switch Claude Code's model and effort through Chat's title menu, under Model, with the current model on its second line beside a folder icon and the launch directory's last component. Permission mode stays beside the Composer. The native menu opens locally with fixed Opus, Sonnet, Haiku and Fable shortcuts, without probing the session or adding `/model` to the conversation merely by opening it. The title remains tappable while busy or switching; choices are enabled only while the Agent is Idle or Done and no send or switch is underway. Selecting sends `/model <alias>`; Claude Code resolves any user-configured third-party mapping and saves the selection as it normally does. Heeler does not configure mappings or verify provider availability. Permission modes cycle with Shift+Tab, bypass asks first, and effort uses `/effort`. The label changes only once the terminal confirms. (PR #647)
- Filter the Agents list from its filter icon, with a height-limited, independently scrolling Host section above Agent Status and a double-down chevron while more Hosts remain below. Hosts support multiple selections across Agents and Terminals; All Hosts clears only the Host selection. All Status clears only the status selection; Blocked, Working, Done and Idle show counts and allow multiple selections. The status filter is kept across launches, and a list it empties offers Show All. (PR #647)
- Pick up to 10 images at once in the Composer, staged one after another. The note that an image path was inserted and copied goes by itself after 2 seconds. (PR #647)
- Read Heeler in Japanese. On a Japanese device, or with Japanese chosen in the app's per-app language setting, the Console's tabs and lists, Chat, Changes, Usage, Settings, alerts, permission prompts, widgets, notifications and Live Activity labels present in Japanese. Terminal theme and font names, program names, commands, what Agents write, and the Agent rows a Host sends to a Live Activity keep their original form. Translations live in String Catalogs (`Localizable.xcstrings` and `InfoPlist.xcstrings`). (PR #652)
- Choose Voice Input languages independently of the device language, with automatic detection by default, multiple OpenAI hints and one optional DeepInfra language. Custom services gain per-URL/model request fields with multiple values, validation and migration of the previous Send Language setting. (PR #643)
- Rename an Agent's conversation from its existing More menu or the Agents list's long-press menu on Herdr TUI Hosts. Save a manual title for Claude Code, Codex, Pi, Oh My Pi, Grok Build, or OpenCode; generate and apply a new title with Claude Code, Codex, or Oh My Pi. Busy Agents, existing terminal drafts, changed conversations, and unconfirmed results are reported without retrying the command. (#645)

### Changed

- Lead the Host Helper sheet with its status and a prominent Install, and list what it writes as Helper, LaunchAgent or systemd Unit, and Pi & Oh My Pi with file counts. Each opens one folder at a time, subfolders first, with the folder's path below, instead of every absolute path in one list. (PR #661)
- Show each Host in Settings > Notifications as one row with its switch and a line saying what is on or what it needs. Done Notifications, Live Activity and their notes move to the Host's own page, which on a herdr-core Host also shows the Host Helper's status and opens its sheet on the Host's page in Hosts. (PR #661)
- Select terminal text inline with handles and the system edit menu, using libghostty-spm 2.2.2026103001. Chat's Select Text sheet is unchanged. (PR #650)
- Show user commands in Chat with the same right-aligned bubble and text size
  as other user messages, keeping command output below the bubble. (#648)

### Fixed

- Settle a Chat message whose attached image path stood on a line of its own. Claude Code records the image before the text, and Chat kept showing the message as sent but not yet in the conversation. (PR #674)
- Find links on an Agent's terminal after a line with a character such as Claude Code's `❯` prompt. The link button stayed hidden for any link printed after it. (PR #672)
- Center a checkout's icon on its title in the Agents list's By Workspace cards. A pinned Agent's card no longer lifts the icon above the title. (PR #669)
- Show in the app's language the text that stayed in English under Japanese: each Host's line in Settings > Notifications, the Host Helper sheet's file counts, and a finished Grok Build subagent's tool calls, turns and duration. Short lists, such as a Host's Agent counts, join with the language's own separator, and a sentence closes with its own full stop. (PR #662)
- Keep the sidebar hidden when Heeler returns from the background in portrait on an iPhone Duo's inner screen, an iPad, or another regular-width layout. It had slid back open on its own each time. (PR #663)
- Keep Settings > Notifications steady while Hosts reconnect. A Host being read again keeps showing its last state, and one Host's connection retries no longer read every other Host again. (PR #661)
- Show the Host detail's 30-day Usage cost on its own line with the token count beneath it, so a large figure no longer wraps its last digit. The Usage widgets keep every cost whole: a long Host or program name truncates first, and a cost that still does not fit shrinks, drops its cents, then reads in thousands or millions, rather than ending in an ellipsis. The large widget no longer lists the Hosts it leaves out. (PR #660)
- Switch between the Composer and Direct Input when the keyboard is slow to move: the switch now waits up to two seconds for the other input to take the keyboard, rather than dropping the tap after one, and a handoff that times out or is cancelled settles the input on the keyboard actually on screen instead of leaving it above or behind it. (PR #657)
- Size the Tools keyboard to the system keyboard on screen when switching to Tools while that keyboard is still changing height, rather than to the keyboard before it. (PR #657)
- Release a herdr-core terminal's focus when its window closes while the attach is still opening, so a retained terminal does not keep claiming the closed window's size. (PR #654)
- Keep Chat's task title in its original foreground color without a dropdown arrow, and increase the header glass opacity from 80% to 90%. The second line leads with the harness's Agent List mark in plain gray, without its background or status ring, followed by a middle dot, the folder and any reported model and effort in matching secondary gray. Compensate for the Claude Code mark's padding so its visible height matches the folder icon. Without model information, omit the model text and its separator rather than substituting the harness name or a placeholder. (PR #647)
- Align Chat's permission, model and effort menus with native selection checkmarks in a separate leading column, keeping unselected labels aligned. Match Claude Code's standard light and dark permission colors, label the default mode Manual, offer Auto, and hide bypass unless the running Claude Code process opts in or its live footer shows bypass. Permission switches show an inline loading indicator over the current mode's symbol until they finish, wait for each terminal update, and stop at the original mode when a full cycle cannot reach the requested mode. Launch flags are a hint, not a guarantee against runtime policy restrictions; unreadable launches stay hidden. (PR #647)
- Show a new Claude Code session's permission mode and welcome-banner model before its first reply. An unpainted terminal no longer reads as Manual, and Chat retries the screen without sending input. (PR #647)
- A Send of an image path followed by text settles once Claude Code records it, rather than staying as not yet in the conversation. (PR #647)
- A Claude Code scheduled task shows as a small notice opening its own turn, rather than its reply folding into the turn before, and no longer waits as an unsent message. (PR #647)
- Clear an unsaved Voice Input API key when its service or Custom URL changes, and report Keychain deletion failures without switching the saved destination or withdrawing its agreement. (PR #643)

## [0.1.18]

### Added

- Connect to herdr-core Hosts over SSH. Adding a Host by hand detects what the machine runs and offers herdr-core to confirm, without starting anything; a Linux Host whose core is not running offers Start herdr-core after a confirmation. The Console follows the Herdr desktop app's spaces and tabs, read-only, and places other Terminals by launch directory. Known coding programs, also when `npx` or `npm exec` starts them, and programs that report a status are Agents with their Program Status, and Pins are kept per Host. Live terminals share one connection, reach any number of viewers and pass every key to the program. A kept Terminal that loses its program shows Restarting and reattaches to the restored shell by itself, a program that exits shows ended with its exit code and no reattach, New Agent stays open and says so when an agent's program has already ended, another core answering at the same socket ends an open terminal rather than joining its Terminal at the same address and refuses what a detail still open on the old core sends by address, through a reconnect until its row is opened again, and Host detail names variables leaked into the core. Staged Images and Files work on macOS and Linux core Hosts. Agents cannot be renamed on these Hosts. (#535; PR #538)
- Agent List Fields on a herdr-core Host starts from the terminal's title, then its directory, and offers the Terminals' labels as fields, with no Sync from plugin. (#555; PR #538)
- Read a Claude Code Agent's conversation in Chat on a Linux herdr-core Host. Heeler finds the conversation from the Agent's own process when Chat opens and when its status, turn or foreground program changes, never on a timer and never by guessing, follows `/clear` and `/resume`, and reads from the `CLAUDE_CONFIG_DIR` the Agent itself runs with. Without that evidence Chat says it can't tell, and an Agent that keeps no conversation says which variable stops it. A Chat open when its Agent ends or restarts stays on the conversation, says what became of the Agent, and follows the next Claude Code at that address. (#579; PR #538)
- Open Chat for Codex and Grok Build on a Linux herdr-core Host, each of which passed its check there with a signed-in account (Codex 0.165.0 started with `--no-daemon` and Grok Build 1.0.70, on herdr-core 0.1.13). Heeler binds the conversation from the rollout a `--no-daemon` Codex holds open, Grok Build's one matching session row, or the id Heeler started OpenCode 2.1 or later with, reading under the Agent's own `CODEX_HOME` or `GROK_HOME`. A Codex on the shared daemon says to reopen it with `codex resume --no-daemon`, after `codex app-server daemon stop` if Codex says the conversation is open in another app, and anything without that exact evidence says Chat can't tell. Grok Build writes its session row just after it reports idle, so while Chat can't tell it checks once more a few seconds after that report. OpenCode stays off there, offering the terminal alone: 2.2.2 passed, but on OpenCode 1.19.5 a Send from Chat found no input box and Chat kept the last turn working. (#581; PR #538)
- Choose a conversation for Chat on a Linux herdr-core Host when Heeler can't tell it. Choose a Conversation lists what the Agent's process holds open, what its status names and the newest conversations in its directory. You read a conversation before choosing it, and your choice applies on every device that opens that Agent's Chat. It is dropped when another process takes over the terminal, when the program names a session for itself, or when a message you sent from Chat is missing from the conversation once the next turn ends. A choice whose save got no answer says so and is not sent again. Codex on its shared daemon gets no list, only `codex resume --no-daemon`, an OpenCode database Heeler can't read says why instead, and Herdr TUI Hosts offer none. Without the Host Helper's extension or OpenCode's plugin, a choice can't see a `/new` inside the program, and Chat shows the old conversation until a Send drops it. (#583; PR #538)
- When Chat can't tell an OpenCode Agent's conversation on a herdr-core Host, it can offer the one edit that loads Heeler's OpenCode plugin: a folder of its own under OpenCode's configuration and one entry in the plugin list of the OpenCode release the Agent itself runs. Shown exactly, written only on your word and undoable, and the folder's last Undo also takes the entry out of any other OpenCode file that came to name it. Removing the Host Helper from the device that applied it undoes it too, `cli.json` last so a running OpenCode 2.x has no `tui.json` entry to copy back, unless the file refuses, when the edit stays listed with its Undo. Offered over a conversation Chat keeps too. Off with OpenCode's Chat until it passes its check. (#584; PR #538)
- Open Chat for Pi and Oh My Pi on a Linux herdr-core Host, each of which passed its check there with a real model provider behind an API key (Pi 1.4.0 and Oh My Pi 18.13.3, on herdr-core 0.1.13). Chat binds from the extension the Host Helper installs and follows `/new`, reads from the folders the Agent's own environment names, and also binds a Pi Heeler started from its session id, which without the extension it drops, as it would a chosen conversation, once a message sent from Chat is missing after `/new`, and an Oh My Pi once its first message opens the file its breadcrumb names, checking once more about 10 seconds after it reports idle. Without that evidence Chat says it can't tell and points to installing the Host Helper, or, when the extension is installed but the Agent did not load it, as with `--no-extensions`, says so. Known limit: without the extension, an Oh My Pi whose title model gives no title never opens its file, so Chat can't tell its conversation until you choose it. (#582; PR #538)
- Open Chat on a native Windows herdr-core Host for Claude Code, Grok Build, Pi and Oh My Pi, which passed their check on a Windows machine (Windows build 26200, herdr-core 0.1.16, Claude Code 2.1.286 and 2.1.316, Grok Build 1.0.70, Pi 1.4.0, Oh My Pi 18.13.3): each showed its conversation and sent from Chat, and Stop and a Blocked card worked on Claude Code 2.1.316. Chat binds a conversation from the Agent's process and its creation time, and Grok Build's, which records no process start there, from when it opened its session row against that creation time. It reads the Transcript over SFTP and never offers the Host Helper: Pi and Oh My Pi get Heeler's extension from **Add Heeler's Extension…**, which names each folder before it writes. Codex and OpenCode stay without Chat there, as do native Windows Herdr TUI Hosts. A Claude Code started through `npx` now lists as an Agent and opens in Chat. (#590; PR #538)
- Open Chat on a macOS herdr-core Host for Claude Code, Codex, Grok Build, Pi and Oh My Pi, each of which passed its check on a Mac with SIP on and a signed-in account. OpenCode stays off there until it passes, and a Linux Host keeps its own list. Heeler binds each from the same evidence as on Linux, read the macOS way, with one exec per check and at most one read, past a Codex holding several conversation files, which reads the start of each, up to eight, and a Pi or Oh My Pi it can't tell, which also looks for Heeler's extension, by variable name only and never a `.key` file. A program whose evidence can't be read goes to Choose a Conversation, one behind an Apple binary macOS won't let Heeler read says to start it directly and offers no list, a Codex on its shared background server shows only `codex resume --no-daemon`, and the user guide lists each program. Binding was checked in a macOS 26.5 virtual machine with SIP off, then on a Mac with macOS 27, SIP on and signed-in programs; neither ran OpenCode 2.1 or later, a Template or Grok Build's `/new`. (#585; PR #538)
- Send, Stop and answer Blocked cards from Chat on a Linux herdr-core Host. Send checks the Agent's input box and which conversation it shows, pastes the message, and submits it only if the same Agent still holds the terminal within two seconds of the paste. Otherwise nothing is submitted, the draft stays and a notice says whether the text may still be in the terminal, and a Send the Host did not answer is never sent again. The first Send after Chat moved to another conversation by itself, as after `/clear`, is held once so you can check it, unless you changed the draft since. The next Send pastes nothing until the Host answers, then says the last message may still be in the Agent's input. Such a message shows as may or may not have reached the Agent, and settles once the conversation records it. Stop presses the program's stop keys, or the Template's on a Template's Terminal. A Blocked card answers only while its dialog is on screen and the Agent holds the terminal. Typing from Chat never changes the terminal's size. (#580; PR #538)
- Send from the Composer on a herdr-core Agent on macOS and Linux. Send pastes the draft into the terminal you are viewing, opening it if it has to, and submits it only if the same Agent still holds the terminal within two seconds of the paste. Otherwise nothing is submitted, the draft stays in the Composer and a notice says whether the text may still be in the terminal, or stayed in the Agent's input unsubmitted. A program that is not accepting a paste gets nothing, and neither does a Blocked Agent, whose dialog would take the next Enter as its answer, or an Agent that has ended: the draft stays at once with a notice saying why. A Send the Host did not answer is never sent again. The next Send pastes nothing until the Host answers, then says the last message may still be in the Agent's input. (#568; PR #538)
- See Done per device on a herdr-core Host: an Agent shows Done when it finished a turn this device was not showing and still reports idle or done. Opening it clears Done here, and your other devices still show it. A program that never reports done shows Done when it goes from Working to Idle, unless it is one Heeler knows reports done, such as Claude Code, Codex or Grok Build. (#561; PR #538)
- Start Agents and Terminals on a herdr-core Host. New Agent lists the programs your own shell can run, not its aliases or functions, and starts one through that shell, so it has the `PATH` and variables your startup files set, on bash, zsh and fish. A launch into a desktop space opens a new tab there; a launch into a directory's Workspace starts in that Workspace's directory; and both pickers browse the Host's folders. A Launch Preset's Account and variables apply there too. Known limit: with zsh and no startup files, a launch waits at zsh's new-user wizard until you answer it in the terminal. (#562; PR #538)
- Start a Template from New Agent on a herdr-core Host. The Host's saved roles appear beside the agents your shell can run, land where any other Agent would, and run as the core runs them, without your shell. A Template's first start can take up to 35 seconds, and New Agent shows it starting until the program first reports. A start the Host never answers reads as not confirmed and is not sent again, a program that ends right away reads as an error with its exit code, and a Template removed since the form opened is not started. (#564; PR #538)
- Create a Workspace on a herdr-core Host with New Workspace, from New Agent or New Terminal. Its first Terminal starts in the directory you pick, as a new space a running desktop app can show, and it is named for that Terminal's checkout folder until the desktop app names it. While the Herdr desktop app runs on a macOS or Linux Host, New Workspace takes a name, which the app gives the space once it shows it, and Rename Workspace in an Agent's More menu renames that Agent's space through the app, in its window and in the Console. Heeler never writes the desktop app's layout. (#565; PR #538)
- Close Agents and Terminals on a herdr-core Host, from a row, an Agent detail or a Shell Terminal. Closing a Tab or a Pane on a core Host ends its Terminals for good, so a kept Terminal does not come back as a shell, and an Agent closed from its row, with any Agent closed in the same Tab, loses its Pin. If the Host does not confirm a close, Heeler says so and does not send it again. (#563; PR #538)
- Start an Agent in a new Worktree on a macOS or Linux herdr-core Host. New Agent asks for a branch, checks it out at `~/.herdr/worktrees/<repository>/<branch>` as the Herdr desktop app does, and opens it as a new Workspace. Worktree Details removes it: Heeler ends every Terminal of that Workspace first, warns about uncommitted changes and submodules, keeps the branch, and leaves the checkout in place if a Terminal cannot be confirmed ended or the checkout holds something new once they have. Its confirmation names any other Workspace on that checkout, which keeps running. A removal or an Agent's Close that ends badly after its screen has gone, as when the connection drops, says so over the Console, and a removal whose connection drops before any Terminal ended says nothing was removed. (#566; PR #538)
- Stop a Working herdr-core Agent from the Composer. Stop takes Send's place on a blank draft and asks the core to press the Terminal's own stop key, the stop key of its Template where it has one, then reads whether the program still runs. It shows only while the Agent holds the terminal, and a Grok Build Agent keeps Send, as on Herdr TUI, since Esc does not stop its turns. (#569; PR #538)
- Install, check and remove the Host Helper on a Linux herdr-core Host from the Host's detail. The sheet lists every file the install writes, including the systemd user unit, and offers to turn on systemd linger. Heeler replaces a Helper only with a newer version, or when it is missing or damaged. Removal stops the service and deletes what the install recorded, and leaves systemd linger and the Grok Build edit as they are. The Helper follows the core of each session registered with it and never starts one: while none runs it waits. Native Windows Hosts offer no install. A first install that fails takes back what it wrote, what one cut off by a dropped link leaves is cleared at the Host's next check, and a Host with no hash tool still reads as installed. (#570, #571; PR #538)
- Install, check and remove the Host Helper on a macOS herdr-core Host from the same sheet, without the linger row. It runs as a LaunchAgent, which outlived an SSH session and a desktop logout in a macOS 26.5 virtual machine, keeps its files in `~/Library/Application Support/heeler/host-helper`, and logs to `helper.log` there. Checking takes about eleven seconds, since one look at launchd cannot tell a Helper that runs from one that keeps dying, and one that keeps failing, as after Node.js moved, reads **Service Failed** with **Repair**. If a restart of the Mac leaves it stopped, Heeler starts it again the next time it reads the Helper: from the Host's detail, or as the Host connects on a device that allows Heeler's notifications. Claude Code's Usage Limits there say they need your own login on the Mac, as neither the Helper nor SSH reached the login keychain in that virtual machine, with a dummy credential. On a real Mac with Claude Code signed in, the read over SSH said the same. (#577; PR #538)
- The Host Helper brings extensions for Pi and Oh My Pi, placed in `~/.pi/agent/extensions` and each Oh My Pi profile's `agent/extensions` folder with no configuration change, listed in the install sheet and deleted again on removal. They do nothing outside a herdr-core Terminal; inside one they label the Terminal with the program's session for Chat, and report status for Pi before 1.1.0. (#575; PR #538)
- See Usage for a herdr-core Host through its Host Helper, in the app and in the widgets. The Default Account comes from the core's own environment, read from the core process by variable name, so a `CLAUDE_CONFIG_DIR` the SSH login lacks counts. Heeler suggests the directories of the core's running Claude Code and Codex Agents as Accounts, and Settings › Agents & Accounts keeps the Host's Accounts with the Helper. A Host without the Helper says Usage needs it, and a native Windows Host says Usage comes with it and is not available there yet. A Helper still running on a Node.js that has since gone, as after a Homebrew upgrade, reads **Node.js Moved** with **Repair** on the Host's detail, and Usage asks for that repair instead of waiting for the core. (#574; PR #538)
- Get Agent Notifications from a herdr-core Host through its Host Helper, with Heeler killed. Turn them on per Host in Settings, as on any Host: Blocked, Error and Done reach each device registered for the Host's core session, encrypted with that device's key, and a tap opens the Agent. A device that has already seen a turn, because it had the Agent open or opened it since, gets no Done for it, and your other devices still do. A send the Push Relay did not take is tried again by itself a limited number of times, for the devices that missed it and only while it still holds. Settings shows what the Host Helper still needs when it is missing, failed or has no Node.js, and a native Windows Host says these come with the Helper and are not available there yet. Removing a Host whose core has stopped still removes this device's entry there. (#572; PR #538)
- See a herdr-core Host's Agents in the in-app banners and the Live Activity once this device is registered with its Host Helper, on the same switches as any Host. Banners cover Blocked, Error and this device's Done. After Heeler suspends, the Helper keeps the Live Activity current and ends it through the Push Relay, counting Done for this device; Error counts under Blocked there. A Host without the Helper, or without this device's registration, gets neither, and removing the Helper from the Host's page stops both. Terminal labels chosen as Agent List Fields show in the Live Activity too. (#573; PR #538)
- Tap **Unknown** on a herdr-core Agent to see why it has no status: the first release of each program that reports one, or that it has not reported a state yet. On a Grok Build Agent, the sheet offers the one edit that turns its status on, `program_status = "on"` under `[ui.notifications]`. It shows the exact change first, writes nothing if the file changed after Heeler read it, and can be undone there or from the Host's detail. (#535; PR #538)
- Connect to a herdr-core Host on native Windows, and see its Agents and Terminals in the Console with Direct Input and Shell Terminals. Heeler finds the core where its installer puts it, under your profile folder even when a PowerShell profile changes the start folder, and connects only once its named pipe exists, so a stopped core reads not running, with the command to start it in your desktop session. The one exception is a core that stops in the one round trip between that check and the connection, which the connection starts. A core that is there but does not answer is tried again rather than read as not installed, and the Host form refuses a session name the core's connection can't carry, saying why, before you save. Rename, Worktrees, Changes, Skills and Grok Build's status edit are not offered there yet, and Chat opens only for the programs that passed there. Host detail reads the core's environment for leaked variables by name. Heeler's own probe, connection and this read have run on one Windows machine so far (build 26200, herdr-core 0.1.16). (#587; PR #538)
- Start Agents, Terminals and Workspaces on a native Windows herdr-core Host. New Agent lists what Windows PowerShell can run and starts it through PowerShell, and its Terminal ends when the agent exits. New Workspace creates a space at the directory you pick, with no name field. Add in the Composer stages an image or file of up to 8 MiB through the core and puts its path in your draft; a larger one is refused before anything is sent. The file inherits its access from your profile, which on the one Windows machine checked so far was SYSTEM, Administrators and your account, and it stays after you close the Terminal. Heeler's own launch, discovery and staging have run on one Windows machine so far. (#588; PR #538)
- Send and Stop from the Composer on a native Windows herdr-core Host, built on the same steps as on macOS and Linux and run on one Windows machine so far, with Claude Code: Send pastes, checks that the same Agent still holds the terminal, and submits within two seconds or not at all, keeping the draft and saying whether the text may remain. A Terminal that keeps a shell open after its Agent exits, as one the Herdr desktop app started does, gets nothing from Send, and the notice says why, since Heeler sees that Agent leave only by the Terminal's title: once the title names PowerShell again, the Terminal lists under Terminals. If an Agent's bracketed paste does not reach Heeler through Windows' pseudo console, which has not been seen yet, every Send there says it is not accepting a paste and keeps the draft. Stop presses the Terminal's own stop key, and an Agent that finishes at the key leaves the list at once. (#589; PR #538)
- **Settings › Agents & Accounts** is the one place to keep Accounts and
  Launch Presets. Each Host lists its Accounts by harness; add one from the
  folders Heeler finds, or choose any folder, for Claude Code, Codex, Grok,
  Pi, Gemini CLI or any other harness Heeler supports. Usage and Chat both
  read them. (#632)
- Chat finds an Agent's conversation in any of its harness's Accounts, not
  only the Default one, so an Agent started with its own config folder opens
  in Chat. (#632)
- Usage counts Codex Accounts too, each with its own Token Usage and Usage
  Limits card. Needs plugin 0.9.0. (#632)
- Launch Presets save a harness with its Account, arguments and environment
  variables under a name, ready to pick in New Agent. `~` and `$HOME` in a
  preset are each Host's home folder. (#632)

### Changed

- Accounts moved out of Usage into Settings › Agents & Accounts. Usage's
  notice about Account folders it found opens the same screen. (#632)

- The banner warning that a Codex conversation may be another terminal's
  now offers **Read More**, which opens the guide on what is happening and
  how to fix it, instead of Show Agent Terminal. (#627)
- Keep a staged file's own name on the Host, with each character other than
  a letter, a digit, `.`, `-` or `_` replaced, instead of `file.<ext>`.
  Images still arrive as `image.<ext>`. (#567; PR #538)
- Read an OpenCode 1.x conversation in Chat from 1.x's own tables, where
  Chat said it reads only OpenCode 2.x. Checked against a live OpenCode
  1.19.5 session, whose last turn Chat still shows as working. (#584; PR #538)

### Fixed

- Herdr TUI terminals no longer lose bracketed paste, cursor keys, mouse
  tracking or the alternate screen when a program queries, saves or restores
  a mode. (#545; PR #538)
- Put a space between a staged path and the word before it in the draft,
  instead of running the path into that word. (#567; PR #538)
- Say why a draft came back when its Send was refused as the Agent's status
  changed, such as an OpenCode draft sent as its prompt appeared, instead of
  returning it with no notice. (#580; PR #538)
- End a refused Send's notice in Chat once Chat follows another
  conversation. (#583; PR #538)
- Keep Chat's placeholders, such as Conversation Not Found, clear of the
  Composer's status row while the keyboard is up, and keep VoiceOver from
  reading the rows they cover. (#583; PR #538)
- Add `codex app-server daemon stop` to Chat's advice for a Codex on its
  shared background server, for when Codex says the conversation is open in
  another app and won't resume it. (#581; PR #538)
- Name `C:\ProgramData\ssh\administrators_authorized_keys` for an
  administrator account on Windows wherever Heeler says where a Device Key's
  public key goes. (#587; PR #538)
- Show only Connecting… on a Host's page while it reconnects, without the
  last attempt's error. (#587; PR #538)
- Forget a removed Host's trusted host key, which Remove Host's confirmation
  now names, and the Workspace New Agent last chose there, and stop writing
  an empty Live Activity list for a Host that never had one. (#541; PR #538)
- Offer Refresh on an empty Skills list. (#558; PR #538)

- Launch Presets read the Host's current Account variables before starting;
  an unreadable Account file blocks the launch and shows the error. Accounts
  keeps the last loaded list visible when a refresh fails. (#632)
- Codex Chat continues to later Accounts when a matching rollout refuses
  reads. Token Usage matches copied forks to parents within the same Account
  and rebuilds older scan caches to correct cross-account totals. (#632)

## [0.1.17]

### Added

- Paste an image from the clipboard into a message: tap **+**, then **Paste
  Image**, or paste into the Composer from the keyboard or the edit menu.
  Heeler uploads it to the Host and adds its path, as Add Image does.
  (#617)
- Paths to images in Chat messages open the image. A path to a picture on the
  Host, written as code, as a link or in the text of your messages or the
  Agent's, shows in the tint color after a photo symbol; tap it, or choose
  Preview Image from the message's menu, to open it with zoom. Paths relative
  to the Agent's folder and paths starting at `~` open too. (#618)
- Touch and hold an Agent on a By Workspace card and tap New Agent to start
  one in its Workspace and directory, as the Agent's own New Agent does.
  (#616)
- Browse Directories hides folders whose names start with a dot. Tap the eye
  button beside Select to list them again; Heeler remembers the choice.
  (#609)
- The Shell Terminal can show the shortcut row from Direct Input (Esc, Tab,
  arrows, Backspace and Enter) above its input row, so you can reach those
  keys while typing on the iOS keyboard. Turn it on with the new button beside
  the keyboard button. It's off by default, and the row and its button
  hide in Keys mode. (#611)
- New Agent opens on the Agent you started last, when the Host has it
  installed. (#608)
- Chat shows the images Agents read or make as thumbnails under their rows;
  tap one to open it with zoom. Claude Code, Codex, Grok Build, Pi, Oh My Pi
  and OpenCode are covered, and image rows no longer fold into tool groups.
  Images over 8 MB load on a tap, and a deleted image or an offline Host says
  so in the thumbnail's place. (#600)
- Turn Usage off in Settings to hide its tab and each Host's Usage section and
  stop reading usage from your Hosts. Usage widgets clear their figures and say
  so until you turn it back on. (#597)
- Pull the grabber on the Composer's top edge down to hide the keyboard.
  (#594)
- Pair a herdr that runs with its own config home, such as a per-project
  instance or a profile started by a wrapper script. Its pairing popup now
  shows a Pairing Code v2 that names its socket and a launcher the plugin
  writes and tests itself, so the phone lists, attaches to and wakes that
  herdr instead of the one in `~/.config/herdr`. `launcher` in the plugin's
  `pair.json` overrides the generated one. Update the Heeler plugin to 0.7.1
  on the Host. (#521)
- Check a changed host key before trusting it: the Host's page shows the new
  key and a command to copy that prints it on the Host or Jump Host. (#531)
- Choose what ends each Agent row on the right in Agent List Fields: any
  field, the Host name, the status capsule (`status_badge`), or the
  Checkout's Changes totals, per Host. Sync from plugin keeps them. (#591)
- Give every Host the same Agent row fields: Apply to All Hosts on a Host's
  page in Agent List Fields copies its rows, right sides included, to the
  other Hosts. (#591)
- Count several Claude Code sign-ins on one Host. Usage shows each Claude
  Code Account, one config directory each, with its own Usage Limits and
  its share of Token Usage, in the app and in the Usage Limits widgets.
  Heeler suggests directories that running Agents or your home folder use,
  and you can choose another; a Host has up to four Accounts. When herdr's
  environment sets `CLAUDE_CONFIG_DIR`, `~/.claude` no longer counts toward
  it until you add it as an Account. Update the Heeler plugin to 0.8.0 on
  the Host. (#529; PR #533)
- Open the documentation from About in Settings. (#594)
- Speak to the Composer: tap the mic beside Send to record, tap again, and the
  text lands at the caret for you to review and send. While it listens, a bar
  shows your voice level and the time, with Cancel to drop the recording, and
  Send hides so a stray tap cannot send. AirPods record only when they support
  high-quality recording, otherwise the iPhone does, and Settings can keep it
  on the iPhone. Keywords and a Prompt in Settings help the service spell the
  names and terms you say. Voice Input uses your own API key with OpenAI,
  DeepInfra, SiliconFlow, or any service that takes OpenAI's
  audio/transcriptions request, set up in Settings › Voice Input. Recordings
  go only to the service you agree to. (#620)
- Find SSH machines on the local network with Bonjour when adding a Route;
  Heeler saves the machine's IP address. (#624)

### Changed

- Raise and lower the Shell Terminal's input row with the keyboard, in step
  with it, as the Composer does, instead of jumping ahead of it. (#611)
- Keep the answers on Claude Code's and Codex's folder trust cards in view
  below the folder, as a row of capsules with leaving on the left and
  trusting on the right, instead of below the card's fold on a phone.
  (#619)
- Show Chat's Show Agent Terminal and Check Again side by side as glass
  capsules while it waits for a conversation. (#619)
- Spin Check Again while Chat looks for the conversation, for at least a
  moment, then ease into what it found instead of switching at once.
  (#619)
- Give an Agent's title on a By Workspace card one size and color, whether
  the Agent shares its checkout or stands alone under the checkout's title,
  and set a repository's checkout titles apart from it in a quieter color.
  (#598)
- Raise and lower the Composer with the keyboard, in step with it, and move
  Chat's conversation and fold along instead of jumping ahead of it. (#594)
- Run animation at up to 120Hz on iPhones with ProMotion. (#594)
- Lead each Agents list row with its program's mark, such as Claude Code's
  or Codex's, inside a ring that shows its status, the Working ring turning,
  in place of the status capsule; add `status_badge` to a row's right side
  in Agent List Fields to bring the capsule back. A row no longer repeats
  the program's name beside other fields, or after a title it shares with
  another Agent's; programs without a mark show their initial and keep
  their name. (#591)
- Set the Agents list's rows closer together, without rules between them;
  By Workspace cards keep only the rules between checkouts. (#591)
- Show the Agents list By Workspace as cards, with Workspaces on a linked
  git worktree in their repository's card: the main checkout under its
  current branch, each worktree beneath it, and a collapsed card still
  shows which checkouts need you. (#522)
- On a hardware keyboard, Return sends the Composer draft, in Chat and above
  the Agent's terminal, and Shift-Return starts a new line. Command-Return
  still sends. (#512; PR #528)

### Fixed

- Show Codex's Folder access prompt in Chat as a card with Trust and continue
  and Quit. On a phone, where herdr reports Codex idle on that prompt, Chat
  used to wait for a conversation instead, and on a wider screen the generic
  card's `1` did nothing. (#619)
- By Workspace keeps each repository's card while Heeler connects: saved
  Chats from a main checkout and its worktrees open under the same card the
  running Agents had, instead of as separate cards that regroup once the Host
  answers. Each checkout keeps the branch it was last read on as its title
  until Heeler reads it again. (#618)
- Round the bottom corners of a collapsed By Workspace card with nothing to
  summarize, such as a Workspace whose Agents are all idle, instead of ending
  it in a square-cornered strip under its header. (#616)
- Put Show Chat or Show Agent Terminal and More with Back in iPhone Duo's
  side controls, using the system overflow menu instead of leaving their
  capsule over the content. Horizontal layouts keep their existing controls.
  (#612)
- Put Back with the system controls along an iPhone Duo's side on Agent Chat,
  Agent Terminal and Shell Terminal details, instead of leaving it floating at
  the opposite top corner. (#610)
- Give the website and bilingual docs clean search URLs, sitemaps, app metadata,
  browser icons, landscape sharing cards, and permanent canonical redirects.
  Keep error pages, raw guides, and search data out of search results, and add
  direct App Store links to both docs home pages. Explain remote Claude Code
  and Codex use on iPhone and iPad, with setup, Chat, notification, and Usage
  widget guidance on the existing pages, and identify Heeler as an independent
  herdr mobile client. (#605)
- Chat fills in earlier messages page by page and keeps up with the Agent while
  it does, so returning to a long conversation no longer shows a few old rows
  under a spinner and a blank screen until a whole turn has loaded. Messages
  above a compaction show as they load rather than all at once at the end, and
  one Load Earlier Messages is enough in a long conversation reopened from the
  device. (#598)
- An Agent's Changes totals end the line above when the card already shows the
  directory field beside them, instead of holding a line of their own. (#598)
- Keep the Host connection row atop the Agents and Terminals lists one
  height while Hosts connect, so the list below no longer jumps. Statuses
  stay on one line; those that do not fit fold into a count, and the row's
  sheet lists every Host. (#594)
- Keep an Agent's terminal and draft on screen while its connection recovers,
  with the status and a loading indicator in the title, even when the title is
  folded. New input waits until the Host is ready, and the keyboard stays up.
  A stall no longer replaces a connection that still answers, unless a request
  timed out opening a channel on it, and a send whose reply was lost is never
  sent twice. Scrolling still queued on the phone after 200 ms is dropped;
  rows already sent can arrive when the connection comes back. Typing or
  scrolling through a stall no longer reattaches the terminal when the link
  returns. A cut connection on a Unix Host now shows Reconnecting… on a Shell
  instead of flashing Session Ended, and a terminal that is reattaching ignores
  input until the new session paints. Chat shows a query lost to the link only
  when the next one is lost too. (#523; PR #595)
- Bring out the Agents list when swiping in from the left edge of an
  Agent or Shell Terminal beside a hidden sidebar, such as on an iPhone
  Duo's inner display or a Pro Max in landscape, instead of closing it to
  No Agent Selected. The sidebar now follows the finger, on iPad too. (#592)
- Remove a Saved Chat while its Host is not connected. Closing one always
  failed with "The Host is not connected"; its row and More menu now offer
  Remove, which takes it and its saved messages off this device and leaves
  the Host alone. (#594)
- Keep each row's fields in Agent List Fields on their own line. The last
  one, often the add button, could drop below the row onto the next.
  (#591)
- Keep the Composer, Direct Input and Shell Terminal input rows on top of
  the keyboard on an iPhone Duo's inner display, where the Console's tab
  bar stays below them. A gap the height of the tab bar opened between
  them. (#534)
- Keep the paste button on a terminal's keyboard row visible: it could
  appear as an empty space when the terminal opened. In light mode it is
  now a plain glyph like the row's other buttons, without a gray backing.
  (#536)
- Show a new Claude Code Agent's Chat, such as one started in a new
  worktree, as No Messages Yet until its first message, instead of
  Conversation Not Found. (#530)
- Ask to trust the new host key as soon as an edit to a Host's routes
  reaches a machine whose key changed, and show Trust New Host Key under
  the Host's connection status instead of at the bottom of its page. (#531)
- Offer to trust a Jump Host's new key after it changes, which Heeler had
  no way to accept before. (#531)
- Scroll the Agent and Shell terminals with a trackpad or a mouse wheel on
  iPad, not only by touch. (#512; PR #528)
- Reattach a terminal on its own when the Host's connection drops under it,
  such as on a stalled Tailscale route soon after returning to Heeler. The
  terminal shows Reconnecting… while Heeler redials, instead of Session
  Ended. (#523; PR #527)
- Stop a healthy Host from briefly showing Connecting… on its own. A
  background check that finished could sit unnoticed until it timed out,
  and Heeler then redialled the Host. (#523; PR #527)
- Play a sound with Agent Notifications instead of showing a silent banner.
  To silence them, turn off Sounds under Settings > Notifications > Heeler.
  (#526)
- Send from Chat while Claude Code shows a prompt suggestion in its input
  box, instead of holding the message with "Heeler can't find the Agent's
  input box on screen." (#525)
- On iPhone Duo, Heeler fills the inner display again, with the wide layout,
  instead of sitting in a phone-sized window in the middle of it. (#626)

## [0.1.16] - 2026-10-27

### Added

- See Usage Limits and Token Usage on a new Usage tab, across all Hosts or
  one at a time: reset times, up to 30 days of local token totals, a daily
  chart and calendar, model and directory breakdowns, and estimated API
  cost. Usage Limits stay per Host. On iPad, Usage is also a sidebar list.
  Requires plugin 0.7.0. (#506, #517)
- Add Usage and Usage Limits widgets to the Home Screen and Lock Screen:
  estimated cost or tokens on All Hosts or one Host, and a Host's Usage
  Limits with their time to reset. They update when Heeler returns to the
  foreground and, with Background App Refresh on, while it is closed. (#517)
- Update the Heeler plugin from a Host's page: when the plugin is missing,
  outdated or turned off, the plugin sheet runs the fix on the Host over SSH
  and says why when it cannot finish. The install finds Node.js from nvm,
  fnm, Volta, asdf, mise and other version managers, system packages, or the
  login shell's setup, and does not start over a plugin newer than the
  published one. (#516)
- Pairing Codes can advertise addresses the plugin cannot see on the
  machine's interfaces, such as a NAS address for herdr running in a Docker
  container behind a published port, via `addresses` in the plugin's
  `pair.json`. They are listed first in the checklist and pre-checked.
  Update the Heeler plugin to 0.6.2 on the Host. (#489)
- Read a guide on why SELinux blocks Heeler's herdr socket on Fedora, RHEL,
  CentOS Stream, AlmaLinux and Rocky Linux, how to confirm it from the audit
  log, and the small policy module that allows it, in English or Simplified
  Chinese. (#477)
- Read how to use Chat, including setting up the Host for each program,
  sending messages, and answering a Blocked Agent, and look up what each Chat
  message means, in English or Simplified Chinese. (#511)
- See the Agent's task title in the detail header, with its harness and
  working directory on a second line. (#480)
- Chat shows Grok Build conversations on macOS and Linux Hosts: messages,
  reasoning, tools with their file changes, subagents and compactions. Chat
  sends prompts and skills, stops a turn with Ctrl+C while Grok Build shows
  it working, answers its permission and single-choice question cards, and
  holds a message, with the reason, when Grok Build shows a draft, a menu,
  its dashboard or another session. In an agent opened from the dashboard,
  Chat sends only when the screen shows this conversation's newest message.
  A message Grok Build recorded in another session says so, and Chat holds
  later ones until you switch back. (#482)
- Read OpenCode 2.x conversations in Chat on macOS and Linux Hosts, with
  sends, Stop and cards for its permission and question dialogs. Chat reads
  OpenCode's own database with a short read-only query on the Host, which
  needs sqlite3 or python3, and says when OpenCode has left the
  conversation it shows. (#483)
- Reach a Mac through Cloudflare Tunnel instead of an overlay network: a
  Cloudflare client on the phone carries the connection, so the Mac opens no
  port, and a Host connects through either a private network route or a VPS
  running the tunnel client. English or Simplified Chinese. (#487)
- Chat says when a Codex Agent was started without `--no-daemon` while
  Codex's shared background server runs: Chat explains how to restart it,
  with a link to the guide, and a banner over a conversation warns that it
  may be another terminal's. (#513)

### Changed

- Install the Heeler plugin with
  `herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes`. It
  downloads about 3 MB instead of the whole 150 MB repository. The Setup
  Guide and the plugin update notice use the new command; a Host installed
  with the old one keeps updating from it until it runs the new one, which
  replaces the old install. (#514)
- A working Grok Build Agent's terminal Composer keeps Send instead of
  showing Stop, because Esc doesn't stop a Grok Build turn. Stop it with
  Chat's Stop, which presses Ctrl+C, or with Ctrl+C in the terminal. (#482)
- The Agent detail header shows one button for the surface not on screen,
  Chat or the Agent terminal, instead of a two-segment switch. (#480)
- The detail header's Workspace Terminals, Changes and Hide Header buttons
  move into a More menu at its trailing end, as Terminals, Changes and
  Collapse, so the header covers less output. (#480)
- Chat's Collapse Steps and Jump to Latest buttons are glass icons like the
  detail header's, and Collapse Steps uses a clearer collapse glyph. (#480)
- Saved Chats from a Host that is not connected read as saved in the
  Agents list: a Saved badge instead of a status, a quieter title, and the
  Host's name marked with its connection state, and they open on Chat. By
  Host headers say when their Host is connecting, reconnecting or
  unavailable. (#486)
- Chat loads earlier messages when you pull down past the top of a
  conversation and let go, instead of as soon as you scroll near the top.
  The top of the list says Pull, then Release with a tap of haptic
  feedback once the pull goes far enough, then shows a spinner while they
  load. Pushing back before you let go cancels it. A conversation too short
  to fill the screen still loads them by itself. (#507)
- Chat's Collapse Steps and Jump to Latest buttons are smaller, so they
  cover less of the conversation; they are as easy to tap. (#507)
- The expanded Agent title centres on the screen. (#485, #510)

### Fixed

- Leave Agent tabs available to automatic title plugins when the optional
  tab name is blank, including launches in new Workspaces and Worktrees.
  Explicit tab names are still applied. (#519)
- On iPad, Show Chat and the More menu at the top of an Agent or Shell
  Terminal respond to taps again; they now sit in the bar beside Show
  Sidebar, and Chat's buttons sit in the same place. Show Chat uses a
  single text bubble drawn at the bar's own icon size and weight, and
  Show Agent Terminal a chat bubble with code; Open Terminal now shows a
  window with a plus so the two stay apart in the More menu. (#510)
- Show Connecting and saved Chats on cold launch while configured Hosts
  start connecting, instead of briefly showing Agent Gone or No Agents.
  (#504)
- Keep Blocked card answers reachable by scrolling at large text sizes
  when the keyboard leaves less room, including from sidebar search. (#505)
- Line up a running tool's spinner in Chat with the first line of its
  title, instead of below it. (#507)
- Stop Chat from jumping when you pull past the newest message, the list
  bounces back from it, or you catch it mid-bounce, such as while the Agent
  is working. (#507, #510)
- Prevent a freeze when returning from a Shell Terminal to the Agent while
  the outgoing terminal surface is still updating. (#481)
- Center the subagent glyph on its Chat row's title instead of riding
  above it. (#480)
- Stop Chat freezing, then closing, when the keyboard comes up under a
  tall Composer and Background Work strip. (#480)
- Rest Chat's newest rows just above the Composer, instead of out of
  sight while the keyboard is up or partly under it once it goes down. (#480)
- Show five whole lines of a long Composer draft, with the line being
  typed clear of the edge, instead of the last line cut off; the draft
  fades out at the edge it scrolls past. (#480)
- Show long Composer notices whole, up to six lines, instead of cutting
  them after three, which could hide what to do next. (#482)
- Move the Agents and Terminals filter, presentation and new-item controls
  to the bottom right of the sidebar, on an iPhone Duo's inner display and in
  landscape on large iPhones, so they are within reach and the sidebar title
  stays whole. On those layouts, the sidebar can also be dragged wider, up
  to 600 points. (#485)

## [0.1.15] - 2026-10-19

### Added

- Collapse the current turn's expanded reasoning and tool details from a
  floating Chat button, bringing its header back into view without adding
  blank space below a short last turn. (#464)
- Extend native Chat to Pi and Oh My Pi Agents, with messages, reasoning,
  paired tool results, edit diffs, current-branch history and compaction
  boundaries. Reads the JSONL session path reported by herdr, including custom
  session directories, and shows a new conversation as empty until its first
  reply is saved, instead of as missing. Skill invocations show as `/name`
  commands; Oh My Pi questions keep their options and answers, denied
  approvals and dismissed questions read as declined, Stop during a Pi tool
  reads as an interruption, and an Oh My Pi plan proposal reads as ready for
  review. A message that steers a running turn shows inside it, marked Sent
  while working, and an Oh My Pi conversation survives Oh My Pi rewriting its
  session file. Oh My Pi's `$` Python runs show as notices, a file it writes
  shows its text as added lines ("Wrote 1 file"), its plan hand-off adds no
  file row, and compaction and branch summaries preview as plain text.
  Unrecognized input surfaces remain available in the terminal. Extends the
  Chat infrastructure in #425. (#464)
- Send to Pi and Oh My Pi from Chat. Chat recognizes Oh My Pi 18.11's
  nerd-font status band and Pi's editor in any project directory. Pi takes
  messages while it works, which steer the turn, and a steer that Stop puts
  back in the input box shows as not delivered; for Oh My Pi, Chat holds a
  message while a turn runs or an approval or question panel is open. Sending
  refuses Oh My Pi's exit words, `$` Python, Continue and queue shorthands,
  and pastes of 100 lines or more. The `/` menu and Skills list offer only
  skills, sent as `/skill:name`, including Oh My Pi's `.omp/skills`,
  `~/.omp/agent/skills`, `~/.agents/skills` and `~/.agent/skills`; prompt
  templates stay in the terminal. (#464)
- Answer Oh My Pi tool approvals and single-select questions from native
  Blocked cards. Approve presses ctrl+q once Oh My Pi accepts it and Deny
  presses Esc; questions are answered with arrow keys, page by page through
  the review, and the card says so when a draft in Oh My Pi's prompt would
  take the keys. Multi-select questions and typed answers stay in the
  terminal. (#464)
- Approve an Oh My Pi 18.12 tool for the rest of the session from its
  Blocked card when the approval offers it ("Approve edit for this session").
  The card moves to that row one arrow key at a time, checking the selection
  after each, and stops without answering if it doesn't move; a draft in Oh
  My Pi's prompt leaves this choice to the terminal. (#425)
- Chat for Claude Code and Codex Agents: the Agent's conversation as native
  rows in the terminal's place, read from the transcript its program writes on
  the Host, with nothing installed there. Chat folds finished turns, groups
  tool calls, shows file changes as diffs, answers Blocked dialogs with native
  cards, lists background agents and Workflows, and stays readable offline
  from its cache. Sending checks the Agent's input box before and after and
  never resends. Chat and the terminal swap from a pair of buttons beside
  Show Header. Settings › Appearance sets Chat's font (System, Rounded,
  Serif or Monospaced) and text size, a little smaller than the system's by
  default. (#425)
- Pair a Host whose herdr runs outside your own config, such as one bundled
  in a desktop app, from a version 2 Pairing Code. The Host keeps that
  herdr's socket and launcher, shows them in Host detail, and runs every
  connection and herdr command through them, including the commands Heeler
  suggests for plugin management and forced Worktree removal. macOS and
  Linux Hosts only. Such a code without a one-time key waits for you to tap
  Pair, since pairing runs its launcher on the Host. A Pairing Code version
  this app does not know now asks you to update Heeler. (#432)

### Changed

- Settings › Appearance gathers the app's theme, the terminal's font, text
  size and themes, and Chat's appearance, in place of the separate
  Appearance picker and Terminal Appearance page. (#425)
- The terminal font "System" is now named JetBrains Mono, the face it
  always drew, and the duplicate JetBrains Mono choice folds into it. Menlo
  and Courier New join IBM Plex Mono as other choices. (#425)
- Chat's conversation runs edge to edge: messages scroll under the status
  bar and behind the Composer down to the home indicator, softening under
  the chrome instead of stopping at a blank band. (#425)
- The Agent detail header's Agent Terminal segment shows a code glyph and
  Workspace Terminals shows stacked terminals, so the two buttons no longer
  share one icon. (#425)
- Where Agent detail is pushed over the list (iPhone, or a compact iPad
  window), Open Terminal in an Agent's More menu opens the Shell Terminal over
  the Agent, so Back in the terminal's header, or the edge swipe, returns to
  the Agent's Chat or terminal instead of the Agents list. The Agent's notifications still show as banners there, and
  tapping one returns to the Agent. Beside the list it still selects the
  terminal there. (#425)
- On a connected Host, Agent Gone says the Agent may have exited while its
  pane stays open, and that the Agent shows again once one starts in that
  pane. (#425)
- Chat shows Claude Code narration that its transcript records as thinking as
  the Agent's text, as the terminal does, rather than as a collapsed Reasoning
  row. (#425)
- Chat titles Claude Code task rows by their subject and status ("Task #2:
  completed") and ToolSearch rows by the tools they loaded ("Loaded
  WebFetch"). A spawned teammate reads Started, not Done, and choosing "Chat
  about this" reads Chat Instead, not Declined. (#425)
- Chat counts a directory listing as a listed folder rather than a search,
  counts images in a step group without calling them viewed, counts every
  file a Codex patch touched rather than one per patch, counts a file changed
  more than once in a group once, under its first change (a file created and
  then edited reads "Created 1 file"), and folds Codex's waits for subagents
  into the turn instead of pinning a row for each. (#425)
- A message that reached a running turn is marked Sent while working instead
  of Queued, which stays true once the turn ends or is stopped. (#425)

### Fixed

- Chat for an Agent whose Host is offline, with nothing of its conversation
  saved on the device, says it waits for the Host instead of looking for the
  conversation forever. (#425)
- Chat renders Markdown tables as aligned columns with wrapping cells, inline
  formatting and header styling; wide tables scroll within the message. (#464)
- Chat restores a saved conversation when a live Agent temporarily omits its
  session ID, including while the local directory is still loading. (#425)
- Chat keeps disclosure headers in place while expanding downward, including
  short conversations, and aligns tool icons with the first title line. (#425)
- Opening a short last turn no longer leaves its newest rows under the
  floating Collapse Steps button, where a tap meant for a row collapsed the
  turn; the list moves up just enough to show them above it. (#425)
- Chat preloads conversations after connecting, restores saved conversations
  before contacting the Host, and keeps them available from the Agent list
  after an offline relaunch while reconnecting. (#425)
- Chat previews recorded image files on long press, including images a Claude
  Code Read showed, opens them with zoom, and aligns tool icons with their
  titles above subtitles. (#425)
- Chat groups each Subagent's activity into one card per turn, with
  a Lucide Bot icon beside its title and expandable history, and no longer marks message exchanges
  as completed work. (#425)
- Chat explains a missing session ID without incorrectly suggesting that the
  integration needs installing, and shows failed session queries with a retry
  while keeping messages already loaded. (#425)
- Two Agents whose Agents list title or switcher chip reads the same, such as
  different programs in one Workspace, now show which program each one is
  ("proj · Pi"). (#425)
- The app no longer hangs when the Agent switcher reorders its chips after
  an Agent's status changes, and the strip keeps the open Agent's chip in
  view when it reorders, such as after an Agent restarts in its pane. (#425)
- The app no longer hangs on iPhone when going back to the Agents list from
  an Agent the app reopened at launch. (#425)
- Chat explains a `/` command the running Claude Code doesn't know, such as a
  skill added after the Agent started, instead of leaving the message waiting
  with no reason, and its `/` menu leaves out skills marked
  `user-invocable: false`, which Claude Code refuses as commands. A
  `/compact` that Pi or Oh My Pi refuses with nothing to compact now says so,
  and one still compacting no longer reads as not yet in the conversation.
  (#425)
- Context compacted previews skip Claude Code's fixed preamble, every
  program's compaction summary and Pi's branch summaries show without their
  Markdown marks, and VoiceOver reads only a compaction's preview lines. Inline
  code is tinted, so it stands out in Chinese text too. (#425)
- An expanded Declined, Interrupted or Stopped row no longer says "No output."
  for a call that never ran. (#425)
- Codex rows show a failed turn's API error message instead of its JSON, read
  a patch aborted before it applied as Interrupted instead of Failed, also
  when Codex 0.163 declines it in code mode without recording the patch, and
  show an answer's note without its `user_note:` key. (#425)
- Oh My Pi rows show a `write` as a written file with its text and line
  counts, show `$` Python runs as notices, and no longer show the plan
  hand-off to `xd://propose` as a created file. An edit of its plan file
  reads by its `local://` name rather than the account's session path.
  (#425)
- Blocked cards appear for Claude Code's question review page and questions
  with previews, which herdr reports as idle, with the question row reading
  Waiting rather than "No result", and Claude Code's Read file
  dialog gets its own card. After "The Agent hasn't responded yet." the
  answers stay off on the same dialog, so a second tap can't send the key
  again; Stop and the terminal still work. (#425)
- A Claude Code question form that stops on a page Heeler can't read names the
  next question rather than the one already answered, the folder-access option
  says it lasts the session instead of saving a rule, and the folded card's
  buttons stay on one line. (#425)
- Generic cards for Codex lists show only the option labels, an Oh My Pi
  panel's text shows without borders or private-use glyphs, an Oh My Pi
  question's answers are off while a draft would take the keys, and a Codex
  asynchronous answer confirms as soon as its question leaves the screen and
  is marked on the question asked in the running turn, not on an earlier
  turn's question with the same title. (#425)
- A send that Codex holds names its "Implement this plan?" selector or a
  message Stop put back in the input box, and Waiting for Conversation
  explains that Codex reports a resumed conversation after its first prompt.
  (#425)
- Chat follows Claude Code's `/clear` and Pi's and Oh My Pi's `/new` or
  `/resume` typed in the terminal within about ten seconds while the Agent
  stays idle, and a steer cleared in the terminal no
  longer stays under a newer turn. (#425)
- While the Host is away or the conversation comes from the cache, the newest
  turn no longer ticks "Working for" and running rows read Running when last
  seen instead of spinning; the connecting banner says it shows saved
  messages. (#425)
- The Console stops looking for a hidden Agent's missing conversation after a
  few tries, until the Agent's status or session changes, instead of searching
  the Host every half minute. (#425)
- A command Codex leaves running after a turn ends no longer unfolds that
  turn when it finishes, below the answer; it joins the turn's folded steps.
  (#425)
- Chat stops reading an Agent's conversation once you leave it on iPhone,
  instead of reading it every few seconds in the background until the app
  relaunches. (#425)
- Hosts no longer stay Paused after you return to Heeler while an overlay
  network is still shutting down from the previous trip to the background.
  Hosts reconnect right away. Hosts reached through that overlay network
  say it is still shutting down and keep retrying until it has, instead of
  waiting without a word. Heeler now closes its connections 15 seconds
  after you leave it instead of 20, so they finish closing before iOS
  takes back its background time. (#476)
- Closing a connection through a Tailscale network no longer risks shutting
  down an unrelated connection that reused its file descriptor. Tailscale
  networks now run libtailscale 0.2.0 with Tailscale v1.104.1. (#463)
- Gboard and other third-party keyboards no longer drop doubled letters
  (`https` became `htps`) or leave the misspelled word behind when they
  paste or autocorrect in Direct Input and shell terminals. (#461)
- On iOS 18, Heeler no longer crashes while it shows an Agent's Changes as
  file counts, as it does when the Checkout has changes but no added or
  removed lines (only untracked files, for example). (#473)
- Heeler no longer risks being terminated by iOS when it is still
  disconnecting from its Hosts as its time in the background runs out.
  (#473)

## [0.1.14] - 2026-10-15

### Added

- Read and search Heeler's connection guides in English or Simplified Chinese
  on the new documentation site, with navigation for overlay networks, Jump
  Hosts, Host Routes, and Windows setup, and copy any guide as Markdown. (#442)
- Group the Agents list By Workspace from its presentation menu. Collapse
  Workspaces to focus on one project while keeping status counts visible;
  the choice and collapsed Workspaces persist across launches. (refs #364)
- Return to the Console from an Agent's More menu. Back to Console does
  what swiping in from the left edge does, so the way back no longer
  depends on knowing the gesture; the Agent keeps running on the Host. (#439)
- Give a Host more than one route — its LAN address for home, say, and an
  overlay network or Jump Host for everywhere else. Add Route in Edit Host;
  Heeler tries every route each time it connects and keeps the first that
  reaches the Host, starting routes over this device's own network a moment
  ahead, so at home the LAN address wins without an overlay network ever
  starting. Pairing adds every address the Pairing Code offers. A Host's key
  is trusted once for all of its routes: another machine answering one of
  its addresses is refused, and adding an overlay address no longer asks to
  confirm the key again. (#437)
- See which route a Host is connected through. Its detail page opens with
  the connection's status and a Reconnect or Stop button, lists every route
  with the one in use marked, and when no route reaches the Host shows why
  each one failed. Edit Host lists routes as rows that each open their own
  page, and a new Host starts from Add Route. Run Checks Again moves beside
  the Preflight heading. (#438)
- Reach a Host through Tailscale, ZeroTier, or EasyTier without turning on a
  VPN. Add a network in Settings › Overlay Networks, then choose it under
  Network when editing the Host. Heeler joins the network itself while it is
  open, and only for its own connections. A network's screen shows this
  device's addresses and node ID (copyable, for authorizing on ZeroTier) and
  its peers; Tailscale networks can sign out, ZeroTier networks can orbit
  moons or use a custom planet of their own (so networks on ZeroTier Central
  and on self-hosted roots connect side by side), and EasyTier can use a
  fixed address or take its networks from an EasyTier config server (web
  console). Several EasyTier networks, manual or from config servers, run
  side by side, even on the same subnet; a config server may assign up to
  eight, listed on its network's screen, and a Host reaches the one its
  address or name is on. A config server must offer EasyTier's encrypted
  connection unless Require Encryption is turned off for it; the form warns
  about clear-text and unverified transports. ZeroTier networks that give
  this device the same address stay apart too, each Host reaching the peer
  on its own network. A Host address that is not on the tailnet, or that its
  ZeroTier network has no route to, fails at once instead of waiting for the
  connection timeout. (#426)
- Pick a Host from a Tailscale or EasyTier network instead of typing its
  address: Choose from Tailnet… in the Host form connects the network if
  needed and lists its peers to search, filling in the peer's IP address
  (or Tailscale machine name) and a blank Host name; the form then names
  the chosen machine and the list marks it. Add beside a machine on a
  network's screen in Settings adds it as a Host too, and machines that
  already are a Host say so. (#426)
- A ZeroTier network's screen has Diagnostics: the network's status,
  addresses, routes, roots and members with their paths, and recent events,
  with Copy All for reporting a problem. Its peers are listed as members and
  roots. A device awaiting authorization shows as Waiting and keeps trying
  until an admin approves it. (#426)
- Stop waiting for a network that is slow to connect: Connect on a
  network's screen, Choose from Tailnet…, a Host's checks, and a Host the
  Console is still connecting each offer Cancel (or Stop Connecting), which
  returns at once without a timeout error. A ZeroTier network stays joined
  so a later authorization still applies; a stopped Host stays paused until
  you reconnect it. (#426)

### Changed

- The solving orb on working Agents draws at 30 frames per second and pauses while it is off screen or Heeler is in the background, so a working Agent keeps the main thread far less busy and the phone cooler; the animation looks the same. (#436)
- Settings › About › Acknowledgements shows each component's source and, where recorded, its version, and a distributed build names the commit it was made from, with a link to that source. (#426)
- Redesign Settings › Overlay Networks: each network has a switch to connect or disconnect it (Cancel while it connects, Sign In before its first login), a status card with this device's address to copy, and its machines with Add or Host beside each, searchable. Adding a Tailscale network picks the kind from cards, keeps the coordination server and auth key under Advanced, and goes straight to browser sign-in (or connects with its auth key); Edit, Sign Out and Delete sit in the network's menu. A Tailscale device awaiting admin approval shows Waiting for approval and joins once approved, and the Host form puts Network first once an overlay network exists. ZeroTier and EasyTier networks connect as soon as they are added, keep moons, custom planets, fixed addresses and encryption under Advanced, and show the ZeroTier node ID or EasyTier machine ID to authorize on the status card (ZeroTier creates its node ID on the first connect, not when its form opens, so an unused one no longer sits in the network list); a ZeroTier network waiting for authorization offers Open ZeroTier Central, its roots move to Diagnostics, and an EasyTier config server's networks each list their address and peers, or why they don't run. (#426)

### Fixed

- Removing a Host now ends its Live Activity and forgets its Live Activity
  setting, and Heeler no longer keeps retrying Live Activity updates for the
  removed Host. (#444)
- Removing a connected Host now also stops its notifications to this
  device: Heeler first takes this device off the Host's notification list,
  then deletes the Host's Notification Key along with its saved password. If
  the Host isn't connected, the confirmation says so and suggests connecting
  first; a Host removed without being reached may keep sending this device
  generic "Agent update" notifications. (#445)
- When a Host's Heeler plugin is turned off, the steps on the Host's page
  now always end with the command that turns it back on: after updating an
  outdated plugin, which herdr 0.9.4 leaves off, and after removing a copy
  left under the plugin's former name. That command names the Host's herdr
  session, so it works when the default session isn't running.
  Notification settings now say the plugin is missing or turned off and
  point to the Host's page. (#458)
- Close Agent and Close Terminal now ask from the More button you tapped,
  instead of a bubble floating in the middle of the terminal. (#440)
- New Agent with long Arguments on a macOS Host running herdr 0.9.4 now
  waits for the new shell to take the launch command instead of failing at
  once and removing what it created. If the shell never takes it, as with
  dash, New Agent asks you to shorten the Arguments. (#458)
- When attaching to an Agent or terminal on a macOS or Linux Host fails
  because herdr exits, the message now quotes herdr's own error, such as an
  older herdr earlier on the SSH PATH losing its connection to the server,
  instead of only an exit status. (#443)
- On a macOS or Linux Host with herdr 0.9.4, opening an Agent or a Shell
  Terminal over a slow connection no longer types stray characters into
  the Agent or shell: Heeler no longer answers the terminal query herdr
  sends when it attaches, whose late answer herdr passed on as typing.
  (#458)
- Start Tailscale browser authorization with one Sign In button and reconnect automatically after returning from the browser. (#426)
- Show Connected and remove the sign-in prompt when Tailscale browser authorization completes, without requiring another Connect. (#426)
- Open a Host's connection checks after adding it from an overlay network's peer list, so its SSH host key can be trusted on the first connection. (#426)
- Agent cards keep a Host's herdr sidebar fields and Agent order when its
  herdr sidebar settings use the letta agent, the machine field, field
  rules, or a UTF-8 byte-order mark, instead of falling back to herdr's
  defaults. Update the Heeler plugin to 0.6.1 on each Host. Sync from
  plugin no longer blames herdr when the plugin can't read a Host's
  settings. (#458)
- Type Korean straight into the terminal with the iOS Korean keyboard:
  syllables now compose as typed instead of arriving as repeated or loose
  jamo ("한글 지원", not "한한한글글글글지지지원"), with the software keyboard
  and a hardware keyboard alike, including after Backspace. (#441)
- Removing a Worktree that has checked-out submodules now says that the
  submodules block it, instead of blaming modified or untracked files.
  Show Changes stays, and Copy Command hands you the herdr command that
  forces the removal. While herdr is still loading restored Worktrees
  after a restart, the message gives herdr's own reason instead of
  saying a worktree change is already underway. (#458)

## [0.1.13] - 2026-10-07

### Added

- Autocorrect and spell checking in native Composer drafts. Direct Input and
  shell terminals keep them off. (#407)
- Manual SSH connections to native Windows herdr 0.9.3 or newer, including
  default and named sessions, live Agent and shell terminals, and Windows
  directory navigation. Windows uses herdr's official API bridge and terminal
  controller. Pairing, Changes, Skills, file uploads, and notification
  registration remain unavailable on Windows. (#400)
- Long-press an Agent row to close its pane, tab, or workspace, with the same
  confirmation as the swipe action. (#408)
- Agent and terminal screens on iPhone have floating glass buttons for Back,
  the Workspace's terminals, and an Agent's Changes. They start folded to a
  single button and stay shown once the user opens them. Swiping back from
  either follows the finger like any other screen. (#409)
- Duplicate a Host from its long-press menu in Hosts. The add form opens
  with every field filled in from that Host, including its password, named
  the way Finder names copies ("laya-train copy", then "laya-train copy 2"),
  and saving adds a new Host that goes through onboarding like any other.
  (#413)
- Settings › About has a Star on GitHub row, replacing the plain GitHub
  link. Version shows an icon, and external links read like the other rows
  with a trailing arrow instead of blue text. (#421)
- A Setup Guide walks through preparing a macOS, Linux, or Windows machine
  and adding it as a Host, with copyable pairing commands. Open it from the
  empty Agents and Hosts screens, where it ends in Scan to Pair or Add
  Manually, or from Settings › About. (#421)
- Host details show the installed Heeler plugin version. When the plugin is
  missing, disabled, installed under its old name, or older than the version
  this app ships with, the version carries an icon that opens how to fix it,
  with copyable commands unless the plugin is linked from a local checkout.
  Notification and Agent List Fields settings say which features a Host's
  older plugin lacks, such as notification session isolation before plugin
  0.6.0. (#422)
- Agent and terminal screens beside the iPad sidebar have the floating glass
  buttons for the Workspace's terminals and an Agent's Changes, folding
  like on iPhone. They leave out Back, since the list is already beside
  them. (#421)
- Other apps can open an Agent in Heeler with a
  `heeler://agent?host=<address or name>&session=<name>&pane=<pane id>`
  link. Heeler looks for the saved Host with that address, or else that
  name, on that herdr session; leaving out `session` means the default one.
  Without a pane, or when no single Host matches, the link opens the
  Console. (#423)

### Fixed

- Fix Agent terminal connections failing when an older system herdr shadows the user's updated installation. (#404)
- Opening an Agent from the iPhone Agent list no longer shows the input bar
  a tab bar's height too high before it drops to the bottom of the screen.
  (#406)

- Preserve literal absolute Unix API endpoints without a HOME probe, and keep
  Windows API and terminal connections on the selected session when SSH
  inherits legacy socket overrides. (#400)
- Large diffs in Changes no longer wait for the Git timeout when the SSH
  connection briefly cannot send. (#402)
- After you trust a new Host's key in its detail view, the Host now
  connects as soon as the checks pass instead of staying failed until you
  tap Reconnect. (#413)
- Hosts that reach the same remote user no longer mix up their notification
  registrations. A Host's Notifications toggle shows only its own
  registration, and turning notifications off on one Host no longer stops
  another. Hosts on different herdr sessions get notifications and Live
  Activity updates only from their own session; Hosts on the same session
  share one registration, held by whichever turned notifications on last.
  Update the Heeler plugin to 0.6.0 on each Host: with an older plugin,
  Hosts on different sessions can still receive each other's notifications,
  which open the wrong pane, and one event can arrive twice. (#416)
- In a narrow iPad window, Agent and terminal screens now show the same
  floating Back button as on iPhone. The edge swipe was the only way back to
  the list there, and the window's resize edge took it. (#420)
- A shell terminal stays open when an iPad window is resized between
  narrow and wide. It used to fail with "This terminal is already open in
  another window", and Try Again kept failing until Heeler restarted.
  (#420)
- Buttons on terminal status cards (Couldn't Open Terminal, Session Ended)
  now use the terminal theme's foreground and background colors instead of
  its blue, which in light-accent themes such as the default Vesper left
  white labels on pale lavender. (#420)
- Widening an iPad window while an Agent or terminal is open no longer
  brings back the tab bar beside the sidebar, and narrowing it back to a
  list no longer leaves the list without its tab bar. (#420)
- Diffs in Changes open Unified by default. On an 11-inch iPad beside the
  sidebar, the Side by Side / Unified control showed neither choice and
  could not be switched; it now works there and in portrait, and lost the
  extra rings around it. A window too narrow for Side by Side hides it.
  (#421)

## [0.1.12] - 2026-10-02

### Added

- Changes shows what is uncommitted in the Checkout an Agent is working in.
  Open it from the Agent's More menu, or tap the branch or totals on the
  status line above the input; Back or a swipe to the right returns to the
  Agent. Files are grouped as in VS Code's Source Control
  (Conflicts, Staged, Changes, Untracked), one line each with its folder,
  line counts, and status letter. Tap a file for its diff, with changed
  words highlighted and side by side on iPad. Git runs on the Host over SSH
  without hooks, file-system monitors, or index writes. (#382)
- The Agents list and Agent detail's status line show each Checkout's line
  totals, such as +12 −7, or Tide's file counts, such as +1 !2 ?3, when no
  line changed. The status line also shows the branch and its upstream
  distance as Tide does, as main ⇣1 ⇡2. Both refresh when the Agent stops
  working or its Host reconnects. (#382)

### Changed

- The Dynamic Island says what its numbers mean: each status is a glyph with
  its count, an exclamation mark for Blocked, a check mark for Done, and an
  open ring for Working. The most urgent status sits left of the camera and
  the others sit right, so one status no longer shows the same number on both
  sides. Expanded, the island leads with that status spelled out and marks
  each Agent with the same glyph. (#398)
- An Agent's row in the Agents list ends its second line with the Host name
  rather than its last, making room for the Checkout's line totals there.
  (#382)

### Fixed

- On iPad, a short Agents list shown over the detail no longer starts with
  its first row under the search field. (#397)

## [0.1.11] - 2026-09-28

### Added

- The Console has Agents, Terminals, Hosts, and Settings tabs in a bottom
  tab bar, and reopens the list tab last shown. Hosts and Settings replace
  the toolbar's Hosts and Settings buttons, and a Host opened from a Host
  problem in another tab goes back to that tab. An iPad beside its sidebar
  has no tab bar: the sidebar switches between Agents and Terminals from a
  menu on its title, and opens Hosts and Settings as sheets from buttons at
  its foot.
  Terminals lists every Host's shell panes as one collapsible card per
  Workspace, By Workspace or By Host, sharing the Agents tab's Host filter.
  A shell in a named tab is listed by that name, and shells sharing a card
  show their tab beside the path. Each card ends in a New Terminal row that
  opens a shell tab in that Workspace, and the toolbar's New Terminal picks
  a Host, an existing or new Workspace, and an optional tab name. Swipe a
  terminal to close it after confirming, or long-press it to open another in
  its Workspace or copy its path. Pull the Terminals list down to search it
  by Host, Workspace, tab, title, or directory. (#316; PR #377)
- A Shell Terminal's input row ends in a keyboard button, as the Agent
  switcher does: it hides the keyboard, the Keys keyboard included, and
  brings the system keyboard back. (PR #381)

### Changed

- A Host's connection state reads at a glance: Host headers in the Agents
  and Terminals tabs lead with a server glyph instead of a line of text, and
  a badge on its corner marks the state: green once connected, an open ring
  while connecting, a spinning orange arc while reconnecting, orange when
  out of sync, and red once the Host stops on a failure, which also dims its
  name. The disclosure chevron moves to the trailing edge, and an expanded
  Host in the Agents tab states its condition as the Terminals tab does.
  (#316; PR #377)
- By Host, in the Agents and Terminals presentation menus, shows an
  indented list instead of the server glyph Hosts uses. (PR #381)
- A Host that is reconnecting or cannot connect no longer expands: tapping
  it opens a sheet with the failure, a Retry button, and Edit for its
  settings. In the flat Agents list and the By Workspace terminals, Hosts
  with a problem gather atop the list: one Host as a short line, several as
  a summary that counts them by state and opens them in a sheet, where each
  failing Host shows its failure and Retry Now. (#316; PR #377)
- The Hosts list groups Hosts by what they need, each group collapsible:
  Can't Connect first, naming each problem beside a refresh button that
  retries, then Hosts still trying, then connected ones with their latency.
  (#316; PR #377)
- On iPad, Agents and Terminals set their list beside the terminal, each
  keeping its own selection and sidebar; in portrait a pick returns to the
  terminal alone, and swiping in from the terminal's left edge brings the
  list back out instead of closing the terminal. The sidebar's buttons
  stand bare on it, with New and Hide Sidebar beside its title even in the
  narrowest window, its list menus sit at its foot, and its search field,
  as on an iPhone, stays out of sight until a list is pulled down. The terminal
  reaches the top of the window, and the status bar takes its colors,
  except beside a sidebar of the other appearance, where a band in the
  app's colors keeps it legible. Sidebar rows mark the
  selection and the keyboard focus with a quiet rounded fill and ring
  instead of a blue band, and long-pressing one lifts a card of it. An
  Agent opened from a notification or from a shell always shows on the
  Agents tab. ⌘N opens New Terminal on the Terminals tab, and the menu names
  each command for the tab on screen. A shell's loading, failure, and closed
  states draw on the terminal's own background. (PR #381)
- On iPad, Hosts and Settings open as centered sheets with Done, a Host
  problem opens its Host there, and a Host's status sheets, New Terminal,
  and New Agent open as centered forms sized to their content, with Done:
  New Agent grows to show its whole form, up to the window's height,
  instead of scrolling inside a fixed form. The buttons on an empty detail
  (Show Agents, New Agent, New Terminal) are full size and one width,
  instead of the small ones sized for a phone. (PR #381)
- The Hosts list marks a connected Host that cannot sync, and a Host with
  Retry opens like every other row. A Host header shows a sync issue ahead
  of loading, and the workspace drawer names shells as the Terminals list
  does. (PR #381)
- Agents search hides under the list's title until you pull the list down,
  and matches an Agent's Host and kind too. While searching, a Host without
  a match leaves the list even when it has a connection problem, and a
  collapsed Host opens to show its matches. (#316; PR #377)

### Fixed

- Pairing names Tailscale SSH when it answers the Pairing Code's port
  instead of OpenSSH, and points at `ssh_port` in the plugin's `pair.json`.
  It used to wait out a `check` policy and report that the Host did not
  answer, or run the enrollment command under an `accept` policy and blame a
  network hiccup; it now stops before authenticating. A pairing command
  that ends without answering is reported as such rather than as a network
  hiccup. (#358; PR #376)
- Rotating a Max iPhone or resizing an iPad window no longer rebuilds an
  open sheet such as Start Agent, which dropped what was typed in it and
  any page pushed inside it. (PR #381)
- In a narrow iPad window, an Agent's terminal and a shell start below the
  window's close and resize controls instead of under them. (PR #381)

## [0.1.10] - 2026-09-23

### Added

- Swipe an Agent row left to close it or right to pin it; a full swipe
  acts at once. Closing always asks first and takes only the Agent's
  pane when its tab holds others. (#366; PR #374)
- The New Agent sheet can create a Workspace from a name alone. A
  name-only launch defaults the directory to the Host's home and the
  workspace label is now a field on the form; a browsed directory still
  overrides it. (#362)
- The Agent terminal shows the session's model, prompt size (as a share of
  the model's context window, `11.0%`, once omp on the Host has named it),
  and spend in a strip above the terminal. These are the figures the Agent's own status line
  prints, but a phone-width terminal runs out of room for them and drops the
  last ones first. Heeler reads them from the Agent's session file on the Host,
  following only what the file gained since the last look, and the strip wears
  the terminal's theme. Only omp reports such a file today; a figure that
  cannot be read is left out rather than shown as a placeholder. When omp's
  own `tok/s` readout is on (`composer.tokenRate`), the strip shows the last
  turn's generation rate too. (#325)
- Pairing Codes can advertise a non-default SSH port via `pair.json`
  (`ssh_port`) in the plugin config directory, so OpenSSH can share a Host
  with Tailscale SSH on port 22. A `pair.json` the plugin cannot honor is
  named in the pair checklist instead of quietly reverting to 22, and a
  checked tailnet address on a Host that is serving Tailscale SSH is called
  out there too — before the QR appears, rather than as a failure on the
  phone. (#355)

### Fixed

- New Agent tabs take the agent's name. `tab.create` now carries it as
  the tab's label, and after a workspace or worktree launch the fresh
  tab is renamed once the agent is running, so the tab bar shows names
  instead of herdr's automatic "Tab N". An optional Tab Name field on
  the form overrides that default with free text, since herdr limits
  agent names to a lowercase slug but not tab labels. (#362)
- Pairing no longer defaults to a Docker bridge address when the Host's
  primary interface has no suitable private or VPN address. Docker bridge
  and veth addresses remain available for manual selection at the end of
  the checklist, without being pre-checked. Normal LAN bridges keep their
  existing selection behavior. (PR #357, refs #356)
- A message sent to an Agent the app had just launched no longer fails with
  "herdr rejected the message: agent wX:pY is not an active named agent".
  herdr 0.8.0+ answers `agent.start` while the pane's agent is still booting,
  and the Console's post-start wait only checks that the Agent's row exists —
  so the first prompt typed into the fresh Agent's tab could beat the agent's
  registration on the Host, and herdr refused the send even though the pane
  id was correct; leaving the Agent and returning was what made sending work.
  The composer now treats that rejection as the launch race it is and waits
  it out at a fixed pace inside the same bounded budget the transport already
  uses for a fresh pane's booting shell, still surfacing herdr's refusal once
  the budget is spent and never retrying a genuinely absent Agent
  (`agent_not_found`). (#368)
- A message sent to an Agent the app had just launched no longer fails with
  "The Host is not connected." Launching an Agent — a new Workspace's Agent in
  particular — makes the Console subscribe to that pane's status events, and
  when the Host's connection has gone quiet or degraded during the launch,
  that subscription swap silently replaces the SSH transport. The Console kept
  reporting the Host as connected while every Host-scoped request — the
  composer's send included — was refused for the seconds the replacement dial
  took, and the first message typed into the fresh Agent's tab died inside
  that window; leaving the Agent and returning was what made sending work.
  Host-scoped requests now wait for the replacement transport instead of
  failing against a gap the connection status never announced, and still fail
  at once with the real cause when the session is suspended, stopped on an
  action-required failure, or visibly reconnecting. A caller that reaches the
  degraded transport before the session notices also gets one redial-and-retry
  instead of a phantom "The Host is not connected." — the case the launch
  window kept producing. (#368)
- Manually adding a Host (or finishing Scan to Pair) no longer loses the
  "Trust this Host?" alert. Navigation into onboarding waits until the add
  sheet has finished dismissing, so preflight's TOFU prompt is not dropped
  mid-transition. (#359)
- Typing into an Agent with Direct Input no longer sends a word twice. The
  iOS keyboard no longer offers autocorrect or QuickType suggestions there or
  in Composer, so pressing Space cannot add a suggested word after the letters
  already typed. Chinese and other input methods keep their candidate bar.
  (PR #349)

## [0.1.9] - 2026-09-19

### Added

- Browse every terminal in the Workspace from a drawer docked to the edge of
  Agent detail. The list groups by Host and Workspace and shows Tab titles,
  paths, and which panes run Agents. A terminal you have opened keeps its
  connection and screen for five idle minutes, up to five per Host; the least
  recently viewed idle one gives way when a sixth is needed. New Terminal
  opens a fresh shell tab in the Workspace. Output stays readable under the
  drawer handle and the message-jump tabs. (#333)

- Choose an existing Workspace or New Workspace from the same dropdown in
  New Agent. New Workspace opens a remote directory browser. The latest directory stays at the
  bottom of the dropdown, with its name and full path shown when selected. (PR #305)
- Hosts can authenticate with a device-generated RSA Key using RSA-SHA2-512,
  including connections through a Jump Host. The private key remains in the
  Keychain and the public key can be copied from Host settings. (PR #347)

### Changed

- The message-jump buttons dock flush against the terminal's edge as a tab,
  matching the Workspace drawer handle. Long-press either to slide it along
  the edge; each stays where you leave it. (#333)
- The Shell Terminal drops its title bar so output runs up to the status bar.
  Back and Close Terminal moved into the More menu on its input row, which now
  stays visible while the keyboard is down. The row's Insert New Line button
  is gone; Shift+Enter on the Keys keyboard sends the same line break. (#333)
- The keyboard follows you between Agent detail and a Shell Terminal: up or
  down, it is the same on the other side, and it stays on screen through the
  switch instead of dropping and rising again. The terminal's Text/Keys row
  sits above it from the first frame, and the two screens dissolve into each
  other instead of cutting. (#333)
- Make the remote directory browser more compact, with full-row folder navigation,
  native filtering, empty states, and retry for failed navigation. (PR #305)

### Fixed

- Connecting to a Host no longer fails intermittently during post-quantum key
  exchange. Roughly one handshake in 256 was rejected by a defect in the SSH
  library, and about twice as often for a Host behind a Jump Host; the app now
  redials once. (#332)
- A saved Host with an authentication method this build does not understand is
  skipped without making the rest of the Host catalog unreadable. (PR #347)
- Show the directory browser on the first New Workspace tap. (PR #305)
- Viewing a Done Agent marks it seen on its Host and refreshes Console and
  Live Activity status, including other Agents in the same Tab. (#314)

## [0.1.8] - 2026-09-13

### Added

- iPad is a first-class target again. App Store builds include iPhone and
  iPad, iPad supports all four interface orientations, and `make sim-ipad` /
  `make test-ipad` run against the iPad simulator. (PR #323)
- Drag text and images into the Composer on iPad. Send stays disabled, with
  a visible "Waiting for image…" hint next to the button, until dropped
  images finish staging. (PR #323)
- Hardware keyboard shortcuts: ⌘1–9 selects visible Agents, ⌘[ / ⌘] switches
  Agents, ⌘F searches, ⌘N starts an Agent, ⌘, opens Settings, ⌘⇧H opens Hosts,
  ⌘E switches Direct Input / Composer, ⌘Return sends the focused Composer draft,
  and ⌘W closes the Agent view. (PR #323)
- On iPad, Heeler opens in more than one window and resizes freely under Stage
  Manager. Long-press an Agent and choose Open in New Window, or drag its row
  out; each window restores its own Agent after a relaunch. Windows on Agents
  of different Hosts are all live at once. A Host has one live terminal, so
  windows on the same Host hand it to the one you last touched or typed in,
  or to a window you just opened; the others show Live in Another Window
  with Take Over Here (not while that Host's Shell Terminal is open), and
  returning to the app leaves it where it was. A notification for an Agent
  already on screen brings that window forward instead of opening another,
  and a live window resize sends the Host one terminal resize once the
  window settles. (PR #323)

### Changed

- Direct Input's More button matches the arrow key size and shortcut spacing,
  with equal padding at the strip's outer edges. (PR #323)
- The Terminal keyboard fills its dock width on iPhone and iPad without
  increasing its height. Character keys share one width across staggered
  rows, with wider Shift, Backspace, and Space keys. Agent and Skills
  keyboard wells remain centered on wide screens. (PR #323)
- On iPad the Composer's tools dock, Direct Input's Keys dock, and the
  Shell terminal's Keys dock no longer leave the system keyboard's floating
  candidate and prediction bar over the dock. (PR #323)
- iPad adapts its two-column Console to landscape and portrait, with a Show Agents
  action in empty detail, form sheets for Hosts, Settings, New Agent, Skills,
  Rename, Snippets, and Worktree, plus Attach Links popovers. (PR #323)

### Fixed

- The pairing popup keeps startup errors on screen until a keypress, instead
  of exiting immediately and closing the Herdr pane. Missing SSH host keys
  now tell the user to enable Remote Login or run `sudo ssh-keygen -A`.
  (#319)
- Agent List Fields no longer refuses every edit after a build with a
  different field set saved on the same device: field names this build does
  not know are dropped on load instead of making the whole saved catalog
  unreadable. When the saved fields truly cannot be read, both Agent List
  Fields screens say so before any edit, keep the fields read-only, and offer
  Reset Saved Fields. (#320; PR #321)

## [0.1.7] - 2026-09-12

### Added

- Muse appears in Start Agent when the Host has `muse` on PATH. Notifications
  and Live Activities name it Muse, and the Heeler plugin accepts `muse`
  sidebar row overrides. (#297)
- Direct Input's shortcut row gains a Paste key after ⇧Enter, so pasting into
  an Agent no longer needs a hardware keyboard. The text goes through the
  same paste review as ⌘V. (#307)
- The Agents list has a search field. Typing filters Agents by working
  directory or title text, combines with the Host filter, and hides empty
  Host sections in grouped mode only while their Host is nominal; a
  reconnecting or failed Host keeps its section. (#292)
- In Compose, swipe between Agent controls and a full Terminal keyboard with
  letters, numbers, symbols, Ctrl/Alt/Shift, and F1–F12. The same keyboard is
  available in Open Terminal's Keys mode. Both pages match the iOS keyboard
  height and preserve the Composer draft. Tap a modifier to apply it to the
  next key; tap it again to cancel. (#270; PR #302)
- Skills and Snippets are available in Direct Input as well as Compose.
  Selecting one inserts it into the active input without pressing Enter.
  (PR #302)
- Hold Backspace for 0.3 seconds to keep deleting; release to stop. This works
  in the Agent controls, Direct Input shortcut row, and full Terminal keyboard.
  (PR #302)

### Changed

- Custom keyboards now use Ghostty's key encoding, which distinguishes more
  Ctrl/Shift combinations and supports enhanced keyboard reporting. Layouts
  and controls stay the same. (PR #298)
- Terminal character keys use larger labels and uppercase letter keycaps.
  Function key labels keep their existing size. (PR #302)
- Direct Input's tools dock opens the full Terminal keyboard without the
  Agent controls page, since those keys are already in the toolbar. (PR #302)
- Agent, Terminal, and Direct Input toolbar keys use a soft gray highlight
  and light haptic feedback when tapped. Agent controls put Backspace at the
  top right and Shift+Tab at the bottom left. The Direct Input shortcut row
  no longer duplicates the Terminal keyboard's Ctrl/Alt buttons. (PR #302)
### Fixed

- Switching Agents keeps the Terminal tools keyboard selected instead of opening
  the iOS keyboard over the controls. Returning from the Agent list no longer
  restores stale keyboard focus, and keyboard height tracking resumes correctly.
  (PR #302)
- Backspace keeps its full touch area while pressed and tolerates small finger
  movements, so holding near an edge no longer cancels deletion. (PR #302)
- Backspace highlights and repeats while held, even when surrounding gestures
  delay button events until release. This applies to Agent controls, the
  Direct Input shortcut row, and the Terminal keyboard. (PR #302)
- Modifier and keyboard layer keys keep their selection color while pressed,
  without flashing gray or shrinking. (PR #302)
- Fixed missed taps on terminal controls near the left edge, where the
  swipe-back gesture could intercept them. (PR #302)
- New Agent now discovers agents installed through mise. The discovery PATH
  includes mise's shims directory, resolved from `MISE_DATA_DIR` or
  `XDG_DATA_HOME` when either reaches the non-interactive SSH environment,
  otherwise `~/.local/share/mise/shims`. (#293)
- The Lock Screen Live Activity shows three Agents with three-row Agent List
  Fields instead of two before "+N more". The row budget overestimated card
  height and its test measured only frame minimums, not the rendered text.
  Four three-row cards exceed ActivityKit's 160 pt limit, so four rows remain
  only for two-row layouts. (#281)
- Console rows show a standard home directory as `~` again: an Agent launched
  in `/Users/aliefe/Code/bitbucket/opinnate-python` prints
  `~/Code/bitbucket/opinnate-python`. Only the SSH account's own `/root`,
  `/Users/<user>`, and `/home/<user>` homes are shortened, so a path that
  merely shares a prefix with a longer account name is left alone. (#311)

## [0.1.6] - 2026-09-09

### Added

- Agent cards and the keyboard switcher use herdr's sidebar fields and Agent
  order. Customize each Host's card layout in Settings > Agent List Fields:
  add, style, move, or remove herdr, Heeler, and plugin fields across up to
  three rows, with a Console preview and automatic saving. Sync from plugin
  refreshes the first two rows; the third defaults to `directory` and keeps
  your edits when syncing. (#277, #281)

- Live Activities follow each Host's Agent List Fields, including directory
  and plugin fields, on the Lock Screen and expanded Dynamic Island. Update
  the Heeler plugin on each Host to use these fields in background updates.
  (#281)

### Changed

- Relicensed the Heeler suite from AGPL-3.0 to Apache License 2.0. (#282)

### Fixed

- Hiding Composer keeps terminal links available through a floating link button
  above the latency indicator. It matches the scroll controls, opens the same
  link list, and does not reduce the terminal's height. (PR #284)

- Secondary field styles now render correctly in Agent cards and previews. (#281)

- Agent List Fields groups each Host's controls in one card, wraps field
  chips, and uses the Console card for its preview, including the status
  badge and Host name. (#281)
- Connecting to a Host whose login shell is nushell or another non-POSIX shell
  no longer fails with "The remote home directory could not be resolved". The
  home probe now runs under POSIX sh, matching the other setup probes. (#275;
  PR #276)

## [0.1.5] - 2026-09-04

### Added

- Agent detail now has up/down buttons for jumping between your messages and
  returning to the latest output. You can use them while the Agent is working,
  and manual scrolling stops a jump. (#268; PR #272)

### Fixed

- Pasting text with Windows-style line breaks now opens the paste review sheet
  instead of submitting each line separately. (#268)

- Terminal layout now updates immediately when the keyboard cannot open. (#263)

- New Agent now finds Agent CLIs installed with Bun, Cargo, Homebrew, or
  Linuxbrew, as well as standard user-local installs. (#254)

## [0.1.4] - 2026-09-01

### Changed

- Agent alerts consistently identify Agents by workspace plus friendly kind.
  Live Activities use compact aligned rows with a colored status dot beside the
  workspace and the friendly kind underneath, without terminal-title,
  custom-name, workdir, or special Blocked-row background noise. (#260)

- Agent cards consistently lead with the herdr workspace or Agent identity,
  followed by the launch directory and a shared Agent-type and Host line;
  terminal-generated titles and TUI metadata no longer compete with that
  hierarchy. (#259)

- When no size has been saved, Terminal Text Size now defaults to 8 pt instead
  of 14 pt. Existing saved sizes do not change. (#256; PR #257)

### Added

- HeelerSSH connections negotiate post-quantum hybrid key exchange
  (`mlkem768x25519-sha256`) against servers that offer it, via a libssh2
  snapshot that carries upstream ML-KEM support; servers without it keep
  using `curve25519-sha256`. (#261)

- Agent detail now offers Direct Input, which hides the Composer and routes iOS
  keyboard input directly to the live Attach PTY. A persistent row above the
  Agent switcher provides Esc, Tab, Shift-Tab, arrow keys, Backspace,
  Shift-Enter, and Enter; keyboard show/hide controls remain in the switcher.
  Composer remains the default. Switching modes preserves the draft and keeps
  a visible iOS keyboard in place. (#251; PR #253)

### Fixed

- Attach terminals begin restoring as soon as a reconnected Host's Transport
  is ready, without waiting for event subscription and snapshot recovery. (#264; PR #265)

## [0.1.3] - 2026-08-28

### Changed

- Live Activity Lock Screen uses system semantic colors and shares the Console
  status palette; it shows up to four Agents in a dense hierarchy, stale
  updates retain an out-of-date caption, and each visible Agent opens its
  detail while the surrounding activity opens the Console. An iOS 27
  ActivityKit regression can still force the Dark appearance and prevent an
  existing activity from refreshing after a system appearance change. (#247)

### Added

- Console can switch between the flat status-sorted Agent list and a by-Host
  grouped list with collapsible sections; collapsed Hosts show Live
  Activity-style Blocked, Working, and Done count pills, and both the
  presentation choice and per-Host collapse state persist across launches.
  (#245)

## [0.1.2] - 2026-08-26

### Added

- Cursor (2.4+) Agents get a Skills catalogue, probed from `.cursor/skills`
  and `.agents/skills` at the project root and home.

- Skills catalogues for thirteen more kinds, each probing its CLI's
  documented directories — Antigravity, Cline, GitHub Copilot CLI, Devin
  CLI, Droid, Grok Build, Hermes Agent, Kilo Code, Kimi CLI, OMP, Kiro CLI,
  Qoder CLI, Qwen Code; Gemini CLI, Amp, Mastra Code, and Maki stay out by
  design.

- Agent detail shows the Host's latest SSH API latency next to Agent status,
  on a status row that now follows the terminal theme's luminance. (#236)

- The Composer suggests discovered Skills inline while an invocation prefix
  is typed, and the More menu gains a searchable Skill picker — both insert
  the command into the draft without sending. (#234)

- Open Terminal in Agent detail's More menu: an interactive shell in the
  Agent's launch directory, one reused tab per Workspace, an IME-safe fixed
  input row, Back for desktop handoff, Close Terminal to reclaim the
  tab. (#231)

- New Agent can start in a new Workspace at a remote directory, with an
  optional label, even when the Host reports none. (#230)

- Console cards mark linked worktrees, whose repository, branch, and
  checkout path show in Agent detail alongside a confirmed remove that keeps
  the local branch. (#99)

### Changed

- Hosts get a distinct Connecting state, separate from automatic
  Reconnecting, a paused connection, and loading Agents on a live events
  path. (#155)

- Failures show a short summary, optional detail, and a recovery suggestion
  only when the error supports one. (#163)

- GhosttyTerminal 1.3.1 → 1.4.0 (Ghostty v1.3.1): surfaces survive window
  detaches, draws pace on a display link, and keyboard input rides the
  upstream key encoder with better IME handling. (#242)

### Fixed

- Covering a terminal with a presentation no longer risks a later crash
  from ghostty's orphaned content layer calling into freed renderer
  memory. (#242)

- A slow ordinary Host request no longer freezes a live Attach session. (#130)

## [0.1.1] - 2026-08-20

### Added

- Qwen Code appears in Start Agent when the Host has `qwen` on PATH. (#216)

- Pairing Codes can be copied from the Host popup with `c` and pasted in the
  app, so pairing no longer depends on scanning a QR that may overflow a
  small terminal. A failed copy prints the code for manual selection. (#204)

### Changed

- When the Agent is Blocked at an approval or question dialog, Composer Send
  types the draft into the live Attach terminal without pressing Enter, then
  shows the tools keyboard so Enter or Esc is one tap. If the Host rejects
  `agent.prompt` with `agent_blocked` after status lagged, Send takes the
  same path instead of showing a rejection. Idle, Working, Done, and Unknown
  still deliver through `agent.prompt`. (#217)

### Fixed

- Connecting to a herdr 0.8.2 Host no longer shows the "newer than this app
  was built against" notice. The committed schema snapshot now matches
  protocol 20. (#218)

## [0.1.0] - 2026-08-20

### Added

- Pin agents from the Console list with a long-press toggle. Pinned agents
  stay at the top, most recently pinned first. Long-press a chip in the Agent
  switcher on the detail screen to pin or unpin it there too. Lock-screen Live
  Activities show each Host's active agents: status counts plus the top
  agents (pinned eligible first, then blocked, done, working), updating in
  near real time while the app is open and via push after it suspends, ending
  when every agent goes idle. Agent names, titles, and host names stay
  end-to-end encrypted and are decrypted on device at render time; the relay
  sees only the counts. Opt in per Host from Notification Settings; requires
  the updated herdr plugin. (#212)

- Agent detail now places a plus menu to the left of Send. It can add an image
  from Photos or a file up to 64 MiB from Files, stages the selection privately
  on the Host over SFTP, and inserts the resulting path into the local draft
  without submitting it. Discovered Links appear beside the plus menu, while
  the former title-bar Agent actions live in a separate More menu immediately
  to its right. Agent detail omits the visible title bar so terminal output uses
  the full area below the system status bar, while preserving edge-swipe
  navigation and matching status-bar contrast to the terminal theme. (#182)

- Agent detail now combines the complete live libghostty terminal with a local
  Composer. The terminal preserves TUI rendering, scrollback, and PTY resize,
  including touch scrolling in alternate-screen TUIs, but no longer accepts
  direct keyboard, paste, or pointer-click input.
  Drafting makes no network requests;
  Send delivers the complete message once and shows delivery, Agent work, and
  Done states from acknowledgments and status pushes. Failed messages can be
  retried or returned to the draft without losing text, and drafts survive
  terminal recovery, backgrounding, and Host reconnects. The Agent switcher
  sits at the bottom of the Composer, keeping session changes and the keyboard
  toggle within reach without reopening the Console. While the keyboard is
  visible, a neighbouring control switches between the iOS keyboard and a
  tabbed tools keyboard. Its Agent controls send Esc, Tab, Shift-Tab, arrows,
  Enter, and Backspace directly to the Agent without changing the draft.
  The tools dock stays positioned behind the system keyboard and replaces it
  without exposing the disappearing native candidate row as an empty frame.
  Both modes share the same complete measured height, including the native iOS
  candidate and paste area and the Home Indicator area, so switching does not
  move the Composer or change the terminal's root geometry, grid size, or
  rendered frame.
  (#182)

- Settings > About now has Acknowledgements: every redistributed third-party
  component ships with its exact upstream licence notice, including libssh2
  and its secondary sources, OpenSSL, Ghostty and its stack, the monospaced
  fonts, and the rest of the audited inventory. The catalogue fails loudly
  when a notice is missing or malformed. (#161; PR #170)

- The Keys keyboard's three panes — control keys, Snippets, Appearance — now
  swipe. Dragging sideways anywhere on the pane moves it under the finger, the
  tab bar lights the pane being pulled in, and letting go snaps to it; the tabs
  still work as taps. Control keys now send when the finger lifts rather than
  when it lands, so a swipe that starts on Esc switches pane instead of sending
  Esc. Holding a key still repeats.

- Settings now carries an Appearance picker for the app itself: System, Light,
  or Dark. System follows iOS as before and remains the default; the other two
  pin the whole app — Console, sheets, and terminals — to one appearance, and
  the choice sticks across launches.

- Switch Agents without leaving the terminal: a row along the bottom of the
  terminal lists every Agent with its live status — Working agents pulse — and
  scrolls horizontally. It stays put whether the keyboard is up or down, so
  switching Agents no longer means raising the keyboard first, and tapping one
  attaches with the keyboard exactly as it was. A keyboard button pinned at
  the row's trailing edge raises and dismisses the keyboard.

- A dedicated newline button above the iOS keyboard inserts a line break into
  an Agent prompt without pressing Enter or submitting it.

- Hosts now show their live connection state and latest measured ping latency
  in the Hosts list.

- Start another Agent from the one you have open: "New Agent" in the Agent
  detail screen's More menu inherits that Agent's Host, workspace, and working
  directory, so the new Agent starts in a fresh tab in the same place instead
  of at the workspace root. Only the Agent, its name, and its arguments are
  left to fill in.

- Attach Links silently collect web and OSC 8 targets into a memory-only list
  for opening or copying. Links survive terminal recovery and are discarded
  when Attach ends. (#101, #102, #103, #104; PR #105)

- An iPad-fit Console: on regular widths the Agent list becomes a sidebar
  beside the open terminal (a split view) instead of stretching edge to edge,
  and the in-app notification banner caps at a system-banner width. iPhone
  navigation is unchanged.

- Filter the Agent list by Host: with more than one Host configured, a filter
  menu in the Console toolbar narrows the list (and its connection notices) to
  one machine.

- Per-appearance terminal themes: Light Mode and Dark Mode each have their own
  theme slot, so a dark terminal under a light system is one picker away. The
  previously selected theme carries over to both slots on upgrade.
- 20 more curated themes (30 total): Rosé Pine, Ayu, One Half, Kanagawa,
  Everforest, GitHub, Night Owl, Iceberg, Flexoki, Selenized, Modus, Tomorrow,
  Melange, Zenbones, One Dark, Snazzy, Oceanic Next, Poimandres, Horizon,
  Zenburn.
- The terminal theme now owns the whole Attach screen: its background extends
  under the navigation bar and into the home-indicator area, and bar/status-bar
  text follows the theme's luminance instead of the system appearance. (#95)
- An About section on the Settings root with the app version and build number
  plus links to the GitHub repository and the privacy policy.
- Rename Agents and workspaces from the Agent detail screen's menu. Agent
  names follow the server's rule (lowercase letters, digits, `-`/`_`, up to
  32 characters) with inline validation, and leaving the name empty falls
  back to the detected kind. (#98)
- Start an Agent in a fresh git worktree: a "Start in a new worktree" toggle
  on the New Agent form gives the task a clean checkout of the selected
  workspace's repository, with optional branch (validated inline) and base;
  empty fields use herdr's generated `worktree/` branch off HEAD. (#97)

### Changed

- Lock-screen Live Activities now headline the most urgent agent's task
  title and show no Host identity. Each agent row is a tap target that
  opens that agent's detail in the app; a tap outside the rows opens the
  Console. A reconnect no longer treats a transient empty Agent list as
  "all idle" and dismisses the activity.

- Live Activity agent lines now lead with the herdr agent name (e.g.
  `reviewer`) ahead of the task title. Unnamed agents and updates from
  older plugins render exactly as before.

- App Store builds now target iPhone only. The notification service uses the
  same device family, so App Store Connect no longer treats iPad screenshots as
  part of the release requirements.

- Heeler once again supports iOS 18 and later. The removed Dictation feature no
  longer holds the app at iOS 26, and the bundled OpenSSL/libssh2 artifacts now
  share the restored iOS 18 deployment target. (#35)

- Notification setup now distinguishes device registration from per-Host
  configuration, accurately describes relay-visible metadata and Notification
  Key custody, warns when a custom relay uses cleartext HTTP, and uses
  Heeler-branded generic fallback alerts. (PR #195)

- Opening an Agent now gives Heeler priority over an existing terminal client.
  Attach and Reattach use herdr's takeover mode, so a stale mobile connection
  or a desktop client can no longer prevent the Agent detail terminal from
  opening. The displaced client is disconnected.

- A Host whose SSH server has stream-local forwarding turned off now says so
  even when herdr isn't on the SSH session's `PATH`. Heeler tries to start
  herdr once before giving up; when that attempt itself failed, the checks
  used to report "the herdr server is not running" and drop the forwarding
  half of the diagnosis. Since a typical macOS Host keeps herdr at
  `~/.local/bin` or `/opt/homebrew/bin` — neither on the default `PATH` of an
  SSH command — that hit exactly the Hosts most likely to need the forwarding
  advice. (#125)

- Hosts no longer need `socat`. Heeler now reaches herdr's socket over an SSH
  stream-local forward instead of launching a remote helper per request, so
  SSH access and a running herdr server are the whole prerequisite. The socat
  path field is gone from Add/Edit Host, the onboarding checklist has dropped
  its "socat installed" row, and existing Hosts carry over untouched — nothing
  to reconfigure. If a Host's SSH server has stream-local forwarding turned
  off (it is on by default), the checks now say so. (#122)

- The app is now named **Heeler**: the home-screen name, the microphone and
  camera permission prompts, and the notification extension's display name
  all say Heeler instead of Herdr. herdr remains the name of the server it
  connects to; the App Store listing will be "Heeler for herdr". The GitHub
  repository moved to ZingerLittleBee/Heeler and the in-app repository and
  privacy-policy links follow (the old URLs redirect).
- The pairing plugin's id and display name are now both `heeler` (the id was
  `herdr-mobile.pairing`, the display name `Heeler Pairing`). Hosts still
  running the plugin under an old id keep working: Notification Registration
  matches the installed id — current first, then legacy — and writes into
  that plugin's own config directory, so updating the plugin
  (`herdr plugin install ZingerLittleBee/Heeler/plugin --ref main --yes`) can
  happen whenever convenient. After updating it, redo Notification
  Registration from the app once; pairing and SSH access are unaffected
  throughout.

- The pair popup now opens full-screen so the Pairing Code QR has the whole
  terminal to render in. The QR itself is unchanged, so every released app
  version keeps scanning it.

- The pair popup's address checklist now pre-selects a single default address
  instead of every likely one: the address on the platform's primary interface
  (`en0` on macOS, `eth0` on Linux), falling back to the best-ranked private
  LAN, Tailscale, or ULA candidate when that interface is absent.

- The pair popup's QR screen now renders the code starting at the top row and
  trims trailing text to the pane height, so the QR can no longer be clipped
  into scrollback on short terminals.

- Starting a new Agent now opens its terminal as soon as the launch lands,
  instead of dropping back to the Agent list to hunt for the new row.
  Launches made from another Agent's screen switch straight over too.
  (refs #12)

- The Agent detail screen's More menu no longer duplicates Settings; that
  entry stays in the Console toolbar.

- Working agents in the Console list now show a live "solving" orb — a
  dotted sphere whose bands twist and click back into place (ported from
  Jakub Antalik's MIT-licensed thinking-orbs) — instead of the static blue
  Working capsule. Reduced-motion users get a still frame. (PR #106)

- The Agent list now sorts Done above Working and Working above Idle, in the
  Console and in the terminal's Agent row alike, so finished work surfaces
  next to the Blocked agents that still lead the list. Status colours moved
  onto herdr's own palette — green for Done, yellow for Working, red for
  Blocked, grey for Idle — so the phone and the TUI agree on what a colour
  means.

- The Agent Name field on the New Agent form is now optional: empty names the
  agent after its kind (`claude`, `claude-2`, …), matching how the herdr TUI
  labels unnamed agents, and the suggested name shows as the placeholder.
  Typed names are validated inline against herdr's naming rule instead of
  bouncing off the server.
- The theme pickers under Terminal Appearance now show a colour swatch for
  every theme (like the keyboard's Appearance pane) and a live preview of the
  current pick at the top of each page. The preview moved there from the
  Terminal Appearance root, and each picker renders its own appearance's half
  of paired themes regardless of the current system appearance.
- The Settings sheet is now a shallow menu with two pages, Notifications and
  Terminal Appearance, instead of one long mixed form. Per-Host notification
  rows no longer push the appearance controls out of reach, and the
  self-builder Custom Push Relay field moved to the bottom of the
  Notifications page.

### Fixed

- Opening an Agent no longer dies with `exec: herdr: not found` (exit 127) on a
  Host that installed herdr via Homebrew or linuxbrew. The API socket never
  needed `herdr` on `PATH`, so the Console could already list Agents; Attach
  and the other CLI execs now append the usual install prefixes after the
  session `PATH` (`~/.local/bin`, `/opt/homebrew/bin`,
  `/home/linuxbrew/.linuxbrew/bin`). (#206)

- Malformed herdr API error responses that carry an empty id now fail the
  originating request immediately with the server's error instead of hanging
  until the request deadline. herdr answers unparseable requests with
  `id: ""`; because each API connection serves one request, that empty id is
  attributable to the sole in-flight request on the connection. (#177)

- On iPad, one window's keyboard no longer ends another window's keyboard
  handoff. Keyboard notifications are process-wide and each window can hold
  a live terminal, so a frame event from one window's keyboard transition
  could unfreeze the other terminal's grid before the keyboard had settled
  for it. A terminal now heeds a transition only for its own keyboard: it
  must be first responder, and a frame event must leave the keyboard
  covering its own window. Process-wide show/hide broadcasts no longer end a
  handoff. (#157; PR #175)

- Attach again withholds generic remote startup and SSH rc chatter until the
  attach command begins. The attach exec prints a short handshake marker
  immediately before `herdr agent attach`, and the client drops everything
  before it. A channel that dies before the handshake still emits the withheld
  text once as the diagnosis. (#166)

- An open Agent terminal no longer stays blank after the app may have suspended.
  Returning at or beyond the Background Grace Period, or after an observed
  suspension, now shows Connecting while the old PTY stops, then opens a new PTY
  Attach with a new terminal surface while preserving links, image actions, and
  pending Paste review. While the Host's replacement snapshot is still loading,
  the session screen also stays on Connecting instead of briefly claiming the
  Agent is gone. Brief trips out of the app keep the existing Attach and do not
  show Connecting. (#141)

- A Host that is reconnecting no longer tells you its Agent has gone. The
  session screen said "This Agent's pane is no longer reported" whenever the
  Agent list emptied, which a dropped connection does exactly as a closed
  pane does — so the app reported a permanent loss at the moment it was
  successfully recovering. It now says the connection dropped and is being
  re-established, and that there is nothing for you to do, which is the
  truth: nothing here needs you. A Host that failed for a reason only you
  can fix still shows what to do about it, and a pane that really did close
  still says so. (#154)

- The app no longer quits outright if two parts of the terminal screen read
  one Attach session at the same time — a stale view left behind by a screen
  transition was enough. The live terminal now keeps running untouched, and
  the duplicate reader is turned away with "Another terminal is already open
  on this Host." and a Reattach button, so the worst case is one surface that
  has to be reopened rather than the whole app disappearing. (#137)

- A turned-away duplicate terminal reader can no longer take the live
  terminal down with it. When the refused reader was a terminal screen, its
  cleanup ended the very session the refusal had just protected, so the
  working terminal went down anyway; and a duplicate reader whose task was
  already cancelled ended the working terminal's output silently, with no
  dialog at all. In both cases the live terminal now keeps running, and the
  refused surface alone shows "Another terminal is already open on this
  Host." with Reattach. (#151, #164; PR #174)

- A Host that fails while you have one of its Agents open now says why on the
  session screen. It used to read "This Agent's pane is no longer reported" —
  blaming the Agent for the Host's problem, and pointing you at the wrong
  thing to fix — because a failed Host empties the Agent list in exactly the
  way a closed pane does. The screen now carries the same connection guidance
  the Host list shows, so a stopped herdr reads as "herdr is not running on
  this Host…" where you are actually looking. A pane that really did close on
  a healthy Host still says so. (#146)

- Cancelling an image upload on a slow connection no longer kills the Host.
  The cleanup that follows a cancelled or failed upload ran on fixed
  two-second budgets, and running out of one was treated as evidence that the
  SSH connection was broken — so on a weak mobile link, cancelling an upload
  silently tore down Events, Attach, and everything else sharing that
  connection, and reported it as "The SSH connection is no longer reusable."
  on whatever you did next. Running out of time is no longer read as a broken
  connection, and the cleanup no longer opens a second connection it may not
  have time to finish. A connection that genuinely dies is still reported as
  dead. (#136)

- A Host that stopped with "herdr is not running on this Host" now recovers on
  its own once you fix it, however long you were away: restart herdr, come
  back to the app, and the Host reconnects without you doing anything else.
  Until now this depended on the length of the trip. Leaving the app for more
  than about twenty seconds tore the connection down, and coming back rebuilt
  it, so that route already worked; a quicker trip — or one where iOS froze
  the app before that teardown could run — did not, and the Host stayed failed
  with no way back but the Retry button. Every return now asks it once. A Host
  that is still broken simply says so again, with the same guidance and
  without flickering through a moment that looks like it reconnected. (#147)

- Coming back to a session after leaving the app no longer shows a connection
  that is already gone. Returning to the foreground now re-proves each Host,
  so one whose link died while you were away starts reconnecting — and says
  so — the moment you look at it, instead of appearing connected for up to
  another half a minute until the keepalive notices. (#142)

- A Host that drops off the network mid-request now reconnects on its own
  instead of stopping with the wrong advice. A severed link failed the same
  way a refused forward does, so Heeler blamed the Host's setup — "herdr is
  not running on this Host. If it is running, check SSH stream-local
  forwarding." — and treated it as something only the user could fix, which
  stops automatic reconnection. A dropped link now reports itself as an
  unavailable connection and retries, while a genuinely disabled forward or a
  stopped herdr still gets the setup advice. (#138)

- Hosts running herdr 0.8.0 connect again. The protocol check demanded the
  exact version this build was generated against, so herdr 0.8.0 (protocol
  19) failed preflight outright even though every method Heeler calls is
  unchanged. Heeler now requires a minimum protocol and accepts anything at
  or above it; a Host newer than this build still connects and simply notes,
  under the checklist, that features added after it may be unavailable. (#140)

- Host event updates now use herdr's socket directly over SSH, remain live
  while ordinary requests run, and recover cleanly when only the Events
  channel drops. Connection failures now lead with "herdr is not running"
  instead of exposing remote socket implementation language. (#117)

- Switching Agents — from the switcher strip, a notification, or right after
  starting a new one — no longer strands the terminal on "Connecting…"
  forever. The synchronous-departure fix let SwiftUI discard the departing
  screen's state before its teardown task ran, and the weakly-captured
  teardown then silently skipped itself: the old session was never closed,
  held the Host's single terminal channel, and every later attach queued
  behind it indefinitely. The teardown now keeps its store alive until the
  session is closed. Two hardenings ride along: a screen the Console no
  longer has on stage refuses to resurrect its terminal on a spurious
  reappearance, and teardown aborts a session still queued for the channel
  instead of waiting its turn.

- The Agent switcher strip and the keyboard toolbar no longer vanish when a
  raised keyboard comes back on its own — returning from the background or
  the lock screen with the keyboard up. Two causes, same round trip: the
  keyboard-height measure required a foreground-active scene while UIKit
  restores the keyboard just before activation, leaving the strip buried
  behind the keyboard; and the toolbar's hide animation was only ever undone
  on an explicit keyboard request, so a restored keyboard wore a transparent
  toolbar.

- The black-terminal-that-never-connects has lost its last hiding place. The
  earlier reattach fix assumed the spurious disappear/appear pair SwiftUI
  hands out arrives with a gap in between; when a notification deep link or
  the new-agent flow's push landed both in one transaction, the deferred
  teardown ran *after* the reattach had already decided there was nothing to
  undo, and the visible screen kept a permanently stopped terminal. The
  departure is now recorded synchronously in `onDisappear`, so the reattach
  on `onAppear` always sees it.

- Agent status colours are readable in light mode. The Working badge painted
  its text in Catppuccin Latte's yellow over a wash of the same yellow, which
  measured 2.3:1 — far under the 4.5:1 that small text needs — and Done's
  green fared little better; the keyboard switcher's status dot missed the
  3:1 an indicator needs on white. Badge text and the dot now use a darker
  ink of the same hue in light mode (dark mode already passed and keeps its
  pastels), so the phone still speaks herdr's colours, just legibly.

- A Host no longer gets stuck offline because one Agent's pane exited. The
  events subscription names each Agent's pane, and herdr rejects the whole
  subscription when a single one of those panes is gone, so a pane that ended
  while the Host was disconnected left every reconnect failing with
  "pane … not found" until the Host was edited or the app restarted. Pane
  subscriptions are now discarded on disconnect and reinstalled from the next
  sync, and a pane that exits mid-subscribe retries straight away instead of
  surfacing as a connection failure. Server rejections also read as herdr's
  own message now, not as a printed Swift value.

- Opening an Agent no longer flashes the Host's login shell across the screen
  first. The attach channel is a login shell, so its banner, its prompt, and
  its echo of the attach command all arrived before the Agent did, painted for
  as long as the attach took to come up, and were then wiped by the Agent's
  first frame. None of it reaches the terminal now, and "Connecting…" stays up
  until the Agent actually paints. If an attach dies before it starts, whatever
  the Host said is still shown — that message is the only diagnosis there is.

- Switching Agents with the keyboard up no longer starts the new terminal at
  full height and shrinks it a moment later, which also sent the "Connecting…"
  dialog jumping from the middle of the screen to the middle of the terminal.
  The keyboard's height now outlives the switch, like the raised keyboard
  itself already did.

- The terminal's status dialog wears the terminal theme instead of a system
  material card, so "Connecting…" and "Session Ended" stop looking like a
  piece of some other app over a Solarized or Nord grid.

- Opening an Agent from a notification no longer sometimes lands on a black
  terminal that never connects. The Attach screen tore its session down on
  every `onDisappear`, including the ones SwiftUI hands out for removals the
  user never made, and the screen that came back afterwards was the same,
  permanently stopped one: no output, no error, no way to reattach short of
  switching Agents. It now reattaches when it comes back, and a screen waiting
  for its terminal says so instead of showing nothing at all.

- The Agent list now removes rows from disconnected Hosts immediately, rejects
  stale snapshots that finish after a disconnect, and rechecks membership when
  an Agent process exits back to an ordinary shell.

- The terminal no longer arrives a beat late after the keyboard is dismissed.
  It now sizes itself to the keyboard directly instead of through SwiftUI's
  avoidance, which retracted in two stages and left the terminal resizing a
  second time — reflowing, resizing the remote PTY, and redrawing the whole
  TUI again — a third of a second after the keyboard had already gone. Raising
  the keyboard settles in one step too, and the app toolbar leaves in sync
  with the keyboard instead of lingering at the bottom of the screen.

- Attach no longer leaves a stale-width, non-interactive terminal on screen
  when an SSH input or resize write fails; the broken session now ends and
  preserves the underlying transport error.

- Terminal scrolling and typing stay responsive on lossy connections: touch
  momentum is coalesced and bounded, and fresh keyboard input no longer waits
  behind stale wheel events.

- Slow or stalled networks no longer leave SSH requests or Host lifecycle
  transitions stuck indefinitely. Request deadlines now return promptly,
  invalidate the unusable connection, and discard late connection attempts
  after the app suspends or reconnects.

- Holding the iOS keyboard's Backspace key now continues deleting instead of
  stopping after one character.

- Failed Host notices stay compact in the Agent list and open the affected
  Host directly, where an explicit reconnect action stays visible, animates
  while restarting, and leaves the latest connection error below it. (PR #107)

- Arguments typed on the New Agent form survive the iOS keyboard's smart
  punctuation: `--yolo` no longer reaches the Host as an em-dash garbage
  argument, and curly quotes normalize back to the straight quotes the
  argument parser understands.

- Taps forwarded to a mouse-tracking TUI now land on the cell Ghostty actually
  draws under the finger. The tap-to-cell mapper assumed a centred grid, but
  Ghostty anchors it at a fixed padding; the mismatch shifted reports by up to
  half a cell (worst on 3x screens) near cell boundaries.
- Tapping the terminal body no longer toggles the software keyboard. Ghostty's
  touch handling raised and dismissed the keyboard on any touch once it had
  been raised once, including after returning from a short backgrounding; both
  paths are now gated behind the input-row tap policy. (#95)
- The keyboard tap target in full-screen agent TUIs is now a wider caret band
  plus the bottom quarter of the screen, instead of the whole surface — output
  areas stay inert while every chat TUI's pinned input box remains hittable,
  whichever tool draws it. (#95, refs #90)
