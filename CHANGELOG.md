# Changelog

All notable changes to NotchMan. Versions follow [semantic versioning](https://semver.org), and each one is an
annotated git tag (`git checkout v0.5.0`). Versions before 1.0.0 were tagged after the fact at the commit that
finished each milestone; their `Info.plist` still says 0.1.0.

## [Unreleased]

### Fixed
- Connecting or waking a second display could crash NotchMan when the selected app wasn't the first in the dock: the
  new display's notch saved a setting while it was being made, which started making it again, without end.

## [1.9.1] — 2026-12-28

### Fixed
- Submenus really stay open now (a job's Set Status, Reschedule, Move to Folder, Ask ChatGPT…, Archived resumes). 1.9.0
  only covered the row you clicked, but anything redrawing in the notch as the pointer moved rebuilt the open menu and
  closed its submenu. These menus are now separate from the notch's own drawing.

## [1.9.0] — 2026-12-28

### Added
- **Job chats stay with the job (Jobs).** A ChatGPT chat started from a job's ✨ prompt (fit, tailoring) is linked
  to that job in JobManager once you send it, named after the prompt. The ✨ menu on the job, its right-click menu
  and the This Page card list the job's chats and open them in the notch. Needs JobManager 0.33.0.
- **✨ on the This Page card (Jobs).** The job open in your browser has the same ✨ menu as its row in the list: ask
  ChatGPT with your prompts, or open the job's chats.
- **Add a question the drafts missed (Jobs).** "+" beside Draft answers: pick another of the form's text boxes
  (drafted and inserted like the rest), or type the question in (drafted, then Copy). Questions you add come back on
  the next Autofill of that job; ✕ on hover takes one out.
- **Scott can start Claude Code sessions on this Mac.** "Clone my distance marker repo and start a Claude Code session"
  clones it beside your other projects and starts the session there, instead of
  opening claude.ai/code in the browser. "Cloud code" is heard as Claude Code.
  Sessions Scott starts, this way or with "start an agent to …", run in Auto mode: they stop only for risky actions.
- **Talk to a Claude Code session by voice.** "Switch to bus-tracker", and what you say goes to that session, its answers
  read out, until "go back" (or ten minutes without a word to it). Say something else while it works and its answer is
  read out when it comes.
- **"Stop bus-tracker"** interrupts what that session is doing and leaves it open.
- **Scott says when a session needs you**: "bus-tracker wants to push to git", "orbit is done", "bus-tracker looks stuck".
  Never while you're talking or an answer is being read out. Settings → General → Voice → Say when a session needs you.

### Fixed
- Right-click submenus (a job's Set Status, a task's or event's Reschedule, Ask ChatGPT…) no longer vanish as you move
  the pointer onto them.
- Clicking away while Scott was working could leave the notch frozen on screen for seconds, showing the app underneath
  with the voice icon in its corner and ignoring more clicks. Closing swapped that app in just to fade it out, which is
  slow with a live terminal in it. The voice panel now fades out itself, and reopening goes straight back to it.
- Do it finds `gh` and other Homebrew tools.
- "Make a session in coachbot" uses the coachbot you already have, wherever it is, instead of cloning another.
- "Hey Scott" is heard far more often: right after you've said something else (it was only looked for at the start of a
  phrase), when you're quiet or across the room, and when it's misheard ("Face got open Spotify").
- Closing the voice panel while you're still talking no longer has the same words open it again.

## [1.8.2] — 2026-12-20

### Fixed
- Do it waits for your claude.ai connectors to connect before it starts, so Trello, Notion and the rest are there the
  first time (about a second more at startup).

## [1.8.1] — 2026-12-20

### Fixed
- Talking to Scott for more than 12 seconds without a pause no longer ends your request mid-sentence: the words
  after the cut were dropped and the request finished there. Long requests now carry on until you stop.
- Do it reconnects a claude.ai connector (Trello, Notion, …) that didn't connect, then tries once more, instead of
  answering without it. No more running `/mcp` or `claude mcp list` in a terminal by hand.

## [1.8.0] — 2026-12-20

### Changed
- **A new look.** The open notch stays pure black where it meets the hardware and picks up a soft glow of the app's
  color from the bottom, with a hairline edge that catches it and a deeper shadow. Every app has its own color
  (Now Playing takes it from the album art). The closed notch swells slightly under the pointer before it opens;
  opening springs, closing settles without a bounce, and content rises into focus. The dock's selection slides
  between apps and lights up in the app's color. Tabs (Agents, Chats, Clock, Shelf) slide too. Buttons, cards and
  fields share one style (`NotchStyle` in NotchKit): lit cards, pill buttons, one accent-colored primary action,
  Apple's continuous corners, rounded numerals. The command bar shows results on small icon tiles with a tinted
  selection. The Agents tab lost a row: the chats' states live on their tabs, and Terminal, Usage and New agent
  sit beside the search.
- **The dock is the same everywhere:** Today, your three most recently used apps (like ⌘Tab), then All Apps,
  whichever app is open. The order is set when the notch opens and stays put while it's open.
- **Voice:**
  - The panel shows everything you said, not one cut-off line.
  - A spoken answer stays on screen until you close it (✕ or Esc). A click elsewhere while it's talking (or
    listening for more) only stops it, and gives your clicks and typing back to the app you clicked; the next click
    closes the notch, with the answer kept behind the voice chip.
  - Scott talks as the reply comes in: each sentence is read out as soon as it's written, and the next one is made
    while the last plays (any reply read out now starts after its first sentence, not after all of it). The reply
    shows as it's written too.
  - All Apps opens while the voice panel is up.
  - The dock row stays above the voice panel, so the rest of the notch is still a click away. Picking an app
    tucks the answer behind a waveform chip in the top row; click the chip to see it again.
  - Do it lists each tool call as it goes, with the call underneath (the command, the page, the Trello call).
    Once it answers, the steps fold into one line you can open.
- **Jobs:** the pipeline column counts every stage (To apply, Applied, OA, Interview, Pending, Offer, Rejected),
  four to a row, with empty ones dimmed.

### Fixed
- A right-click menu in the notch (Jobs → Set Status) closed as you moved into its submenu: NotchMan was giving the
  keyboard to the menu's own window, which dismisses it. Menus are left alone now.
- Opening the notch or switching apps no longer shows content outside the notch for a moment: native views (lists,
  text fields, web views) ignored the rounded clip, and content faded in before the shape had grown.
- Tables in a Session reply that's still being written: they were read off the terminal as box drawings and came out
  garbled. They're turned back into tables now (both of Claude Code's layouts, with wrapped cells joined), and a
  wide table's row separators no longer cut the reply short.

### Added
- **Talk to the notch.** Hold ⌥Space, speak, let go, or say "Scott, …" (Listen for "Scott" in Settings → General →
  Voice: an always-on mic with on-device speech detection; only phrases starting with the name are acted on). A tap
  still opens the command bar. The notch opens small with a Listening waveform and your words as you say them;
  then one status line while it works ("Reading Trello"), then the reply, lighting up as it's spoken. Esc cancels;
  a click outside hides it and lets a task finish (a badge and the spoken reply say when it's done). "Scott" while
  it's talking interrupts it and listens. After every answer it listens a few seconds for more: an answer to its
  question goes straight back (Do it or the same ChatGPT conversation), anything else carries the conversation on.
  Do it can see your screen: a screenshot of the display the mouse is on when you ask about it ("the problem on my
  screen"), or one it takes itself when it needs to; deleted when the request is done. ChatGPT named anywhere in a request ("the resume I
  made on chat") opens that conversation by its title, or asks ChatGPT; Do it hands back requests about your
  ChatGPT history. What you say is transcribed on this Mac by Parakeet (a one-time download of about 500 MB) and then:
  - "open Spotify", "quit Slack": instantly, matched against your installed apps (apps are in the command bar now
    too).
  - "hey chat, …" or "ChatGPT, …" sends it in the ChatGPT tab (in your default ChatGPT project, if you set one), so
    your ChatGPT connectors work, and its reply is read out when it lands. A request that mentions a service listed
    in Settings → Voice (one only ChatGPT is connected to) goes there too, without "hey chat".
  - "ask Claude …" answers in the bar; "start an agent to …" starts a Claude Code agent (still asks for Return).
  - "yes" / "no" answers the approval that's waiting. A bare "yes" never allows a risky command (deleting, pushing,
    installing, sudo); say "approve <project>" for those.
  - Anything else: Jev (if connected) gets 0.6 s to match it to one of NotchMan's own actions; otherwise **Do it**.
  Replies to what you said are spoken (first sentence or two) by Kokoro-82M on this Mac (a one-time download of
  about 425 MB; the system voice speaks until it's ready), with a voice you can pick in Settings.
- **Do it** (command bar, and the default for voice): Claude Code acts on your Mac with `open`, AppleScript and your
  Shortcuts, and on your online services through the connectors you added on claude.ai (Trello, Notion, Google
  Drive, …): "what's next on my Coachbot Trello?". Opening things, running Shortcuts, read-only commands and
  connector reads (search, read, list) just run; anything else waits in the bar with Allow, Always and Deny,
  unless Do it runs without asking is on (then only destructive things ask: deleting, sudo, pushing, installing). It
  can't edit files, and it skips your skills and slash commands so it starts sooner. A request within five minutes
  of the last one continues it ("now make it louder").

### Changed
- **Ask in a ChatGPT / Claude chat** from the command bar starts in your default project for that site, if you set one.
- **Every project shows as its folder on the Overview.** A project with one session used to show as just that
  session, with the project's name in small text under it. Now it shows as its folder, open, with the session inside.

## [1.7.1] — 2026-12-05

### Fixed
- **The Claude tab kept spinning when nothing was being written.** Any streamed response claude.ai kept open (not
  just a reply) counted as Claude writing, and never ended. Only each site's own reply stream counts now. A page
  that reloads mid-reply also drops the old "writing", and the page-loading spinner gives up after 8 seconds.

## [1.7.0] — 2026-11-29

### Added
- **Claude's plan beside the session (Agents):** when Claude asks you to approve a plan, the whole plan file renders
  as Markdown in a panel next to the conversation, and goes away once you answer. A Plan button in the session
  footer opens it any time, and it follows Claude's edits. No more `/plan` or ctrl+g to read it.
- **Your unsent message stays:** text and images in a session's message box survive the notch closing or switching
  sessions, like Claude Code's own input box.

### Changed
- **Stuck agents get a short notch toast** ("fix-build · swift test keeps failing") instead of two wordy
  notifications. The row says "Stuck · …"; the explanation of why shows on hover.
- The message box placeholder is "Message Claude…", not the session's name (often the whole first prompt).
- The task strip reads "Tasks 3/6", so it isn't confused with the plan.

### Fixed
- **Sessions showed "working" after they'd finished.** `claude agents` reports a finished background session as
  working but idle; NotchMan now goes by idle, and by the session file's end-of-turn marker over a stale busy.
  This also stops false "quiet for five minutes" stuck alerts.
- **Question menus:** a question in several parts showed its tab row as a garbled title; multiple-choice boxes and
  the Submit row were lost; and the "Review your answers" screen and the plan approval (neither has an
  "Esc to cancel" footer) never showed as cards. All now match Claude Code 2.1.330's screens.
- **Prompts you sent while Claude worked** (typed, or a notification reply) were missing from the session view.
- **Approved plans didn't seed the task strip:** Claude Code now keeps the plan in its plan file rather than the
  approval call, so the steps are read from there.

## [1.6.1] — 2026-11-24

### Fixed
- **Session view stopped updating** until you closed and reopened it. Claude Code moves a session's transcript to
  another folder when the session's working directory changes (a background session entering or leaving a
  worktree, which it does before every code change), and the view kept reading the old path. It now follows the
  file to its new folder and carries on where it was.
- **The notch jumped back to Jobs** on a job's page after you'd switched to another app (Chat, say): Jobs claimed
  every opening there. Switching away yourself (dock, ⌘-number, a command) now stops that for the job you're on,
  until you're on a different job or pick Jobs again.

## [1.6.0] — 2026-11-24

### Added
- **A resume to drag anywhere (Jobs):** the side column has a resume chip under the counts, on any page, tracked
  job or not. Drag it onto any upload box; the chevron picks another resume (archived ones included). It starts on
  your newest resume and remembers your pick. Picking here doesn't change any job's resume.

## [1.5.0] — 2026-11-24

### Added
- **Notes on answer drafts:** give any open question your own pointers ("use the rover project, 3 sentences,
  mention ROS"). Hover a question and click the note button, type, and Return redrafts just that question. The note
  goes with the question to Claude, which follows it over the general guidance. Notes are kept per job and question,
  across Autofills and launches.
- **Redraft one question** (↻ on hover) without touching the others.

### Changed
- **A calmer This Page card (Jobs):** one header row (the job, the documents it has, one paperclip menu for picking
  the resume and cover letter, Autofill), one status line ("14 filled · 2 to write · 1 needs you"), with Draft
  answers and a Details toggle beside it, then the questions. The Safari icon, the "No cover letter" placeholder,
  the separate open-questions row, and the work-experience line (now in Details) are gone. Questions are listed as
  soon as Autofill finishes, so notes can go in before drafting. Insert stays visible; note, redraft and copy show
  on hover.

## [1.4.0] — 2026-11-24

### Changed
- **Answer drafts use Claude by default:** Haiku (or Sonnet) writes them through your own `claude` command, with
  your Claude Code sign-in and no API key. It runs with no tools, no MCP servers and no saved session, from an empty
  folder, so it only sees the job, its description, your resume and the questions. It reads the whole posting and
  resume, not the trimmed copy a small local model gets. Two answers take about 5 seconds. Ollama is still there:
  Settings → Jobs → Answer drafts → Write drafts with.

## [1.3.0] — 2026-11-24

### Added
- **Settings → Prompts:** every prompt NotchMan sends to a model, in one place, each editable with Restore Default:
  answer drafts (Jobs), answering a command-bar request, why an agent looks stuck, explaining a permission request,
  and the guide and repair note for making notch apps. Edits apply from the next request. `{placeholders}` are
  filled in when sent, and a required one you delete is added at the end.
- **Answer drafts (Jobs):** after Autofill, a form's open questions ("Why us?", "A project you're proud of")
  get **Draft answers** on the This Page card. A model in Ollama on this Mac writes them from the job's saved
  description and its resume (read locally with PDFKit), streaming in as it writes. Click a draft to edit it,
  then **Insert** types it into its field or **Copy** copies it. Nothing goes into the page on its own, and nothing
  leaves your Mac. Drafts read like a person wrote them: the prompt bans dashes, semicolons and stock AI phrases
  ("passionate", "leverage", "delve"…), and any em or en dash the model writes anyway becomes a comma.
- Light on battery: the model only runs when you press Draft, one request covers every question, the context and
  answer lengths are capped, reasoning is off, and Ollama unloads the model a minute later (Settings → Jobs →
  Answer drafts: model, default `gemma3:4b`, and how long to keep it loaded).

## [1.2.3] — 2026-11-23

### Changed
- **More than one display:** the notches act as one. Opening a notch closes any other, switching apps or
  Keep Open on one applies to all, a new display's notch starts on what the others show, and notification clicks
  go to the notch already open instead of opening a second. Volume and brightness still show on the cursor's display.

## [1.2.2] — 2026-11-23

### Changed
- **New agent:** start an agent in any folder, new or not, without Claude Code asking whether you trust it
  (NotchMan records the trust in `~/.claude.json` the way Claude Code does). The folder menu leads with
  "Choose or Make a Folder…", you can drop a folder from Finder onto the form, and folders you started agents in
  stay under Recent.

### Fixed
- **Folder picker:** it opens above the notch instead of under it, the notch stays open behind it, and the
  folder you pick sticks in the New agent form (it used to reset when the notch closed).
- **Two notches:** clicking a notification could launch a second copy of NotchMan (another build on disk) with
  its own notch. A second copy now passes the click to the running one and quits.

## [1.2.1] — 2026-11-23

### Fixed
- **Two displays:** an open notch could stop taking clicks — they went to the app behind — while it kept drawing.
  A notch window left over from a display change (a monitor waking or reconnecting) is now closed, and a click
  that falls through repairs the notch under it. Each case is logged.

## [1.2.0] — 2026-11-22

### Added
- **Agents — Session view:** a background agent's session drawn natively, half terminal and half chat:
  Markdown replies, grouped tool steps, the reply as Claude writes it, and the terminal a tab away.
  - Everything Claude Code asks or opens shows as a card you can click or drive from the keyboard: folder trust,
    questions, permissions, plans, rewind, and its menus (`/model`, `/config`, `/permissions`, `/mcp`, `/memory`,
    `/hooks`, `/status`, `/usage`, `/effort`, `/theme`, `/export`, `/resume`, background tasks).
  - Message box: `/` command and `@` file autocomplete, ↑/↓ prompt history, paste or drop images, Shift-Tab
    and a chip for the permission mode, Stop/Esc (an unanswered prompt comes back to the box), Esc Esc to rewind.
  - A prompt rail to jump through your prompts, a pinned plan from Claude's to-do list, quick commands saved per
    project (`make run` in one click), ⌘-click a command in a reply to run it, recaps above your next prompt,
    and Claude Code's notices folded into one line.
- **Agents:** stuck-agent alerts from plain rules (a call failing or looping, a hung command, no progress), with
  a one-line reason from Haiku; "What does this do?" on approval cards; approvals with Always, and
  notifications you can answer from.
- **Command bar (⌥Space):** find anything or say what to do; Ask Claude and Ask ChatGPT answer right in the bar
  (ChatGPT through the Codex CLI), or start a Claude Code agent.
- **Notch apps you make:** Claude writes small apps that run in the notch.
- **Claude Code bridge mod:** shows what each session is doing.
- **Shelf:** suggested drop folders, find and expiry, Quick Look previews and thumbnails.
- **Intelligence:** Jev (TypeSafe) for command routing, with an on-device redactor.

### Changed
- Hovering opens the notch ready to type; typing keeps it open; leaving gives the keyboard back.
- The notch opens to an app only when something needs you (an approval, a meeting, a stuck agent).
- Shelf ranks folders by your own history first; Jev only nudges, for file types you've never filed.
- Quieter notch: a single ⋯ menu in the top bar, no empty summaries, lighter Shelf rows.

### Fixed
- **Agents:** clicks in an open session no longer get lost or fall through to the app behind; no freeze while
  Claude writes; Enter in the message box submits; "Working…" clears when the turn ends.

## [1.1.0] — 2026-11-06

### Added
- MIT license.
- Downloadable app: every release, including the earlier ones, now has a universal `NotchMan-vX.Y.Z.zip`, and
  `make zip` builds one.
- **Agents:** a Chats list — your ChatGPT, Claude and Muse conversations in one searchable list by date, with
  pins, so you can open any of them in the notch without the site's sidebar. Sync reads every chat (all pages
  and ChatGPT projects) and removes ones deleted on the site.

### Changed
- **Jobs:** with no server set, the default is `http://localhost:3000` (a local JobManager).

### Fixed
- **Agents:** "writing" / "replied" for ChatGPT, Claude and Muse is more accurate: it follows the reply's
  network stream, counts reasoning models' thinking, ignores other Stop buttons (dictation, voice), doesn't end
  between a reply's steps, and doesn't notify when you stop a reply.
- **Agents:** switching chats mid-reply no longer loses the "replied" notification: NotchMan keeps following
  that chat (in a hidden page if needed) and the notification opens it.

## [1.0.0] — 2026-11-04

First public release.

### Added
- **Agents:** a terminal of your own in the notch (Terminal pill or ⌘T), with tabs per folder that follow `cd`,
  Open in VS Code/Cursor, and Open Terminal Here on folders and sessions.
- **Agents:** a progress pill for `git clone` in any notch terminal, then Open in VS Code or `cd` into the clone.
- **Agents:** New Agent Here… on a project folder's or session's right-click menu, with the project already picked.
- **Dock:** shows as many apps as fit left of the notch; the rest are under ▦ All Apps, a grid with ⌘-numbers.
  The current app always keeps a place.
- Detailed README, this changelog, and version tags.

## [0.8.0] — 2026-11-02

### Added
- **Clock:** world clocks, timers with notifications, and a stopwatch, with chips while the notch is closed.
- **Jobs:** pick the resume and cover letter for the job in the browser, linked back to JobManager.
- **Jobs:** mark a job Applied automatically when the site confirms you submitted, with Undo.
- **Jobs:** Autofill adds Work Experience entries, one per Profile job the resume mentions, in its order.
- **Agents:** pick New Agent's mode (Plan, Ask first, Accept edits, Auto) and start it with Return.
- **Agents:** sessions listed by project in foldable folders, folders of your own, and moving sessions between them.
- **Agents:** ⌘-click a file path in a terminal to preview it in a popup.

### Changed
- Settings, file pickers and alerts open in front of the notch.
- Worktree sessions are listed as their repo.

## [0.7.0] — 2026-10-27

### Added
- **Tasks:** select several tasks (⌘/⇧-click, Select per section, ⌘A) and reschedule them at once.
- **Tasks & Calendar:** edit titles, dates and times (and event location and notes) in place.
- **Shelf:** drop into any folder — recents, Claude Code projects and places — and browse the whole file tree,
  with Copy/Move and conflict handling.

### Fixed
- Calendar keeps the last good events when a refresh fails.
- Shelf accepts drags from any app, not just Finder.

## [0.6.0] — 2026-10-25

### Added
- **Jobs:** on a tracked job's page, a This page card to drag its resume and cover letter, and rules-based
  Autofill of the application form (never submits).
- **Jobs:** following, remembering and linking pages that aren't the exact saved link.

### Fixed
- Autofill no longer hangs on big forms; it has a time limit and a Stop button.
- `make run` restarts NotchMan reliably, even from a shell inside NotchMan.

## [0.5.0] — 2026-10-23

### Added
- **Today:** the day at a glance in two columns, with natural-language quick add that creates Notion tasks or
  Google Calendar events.
- **Keyboard:** a global hotkey (⌥Space), ⌘1–9 to switch apps, and arrow/Return/Space control in lists.
- **Agents:** allow or deny Claude Code tool permissions from the notch via an approval hook.
- **Shelf:** hold files, drop them into Claude Code projects, watch downloads and long commands (`notchman-run`).
- **System HUDs:** volume, brightness, battery and headphones in the notch.
- **Calendar:** meeting heads-up with countdown and Join; double-booking warnings.
- **Jobs:** change an application's status from the notch, and add the job open in your browser.
- **NotchKit:** shared board, transient status, background messages and list keyboard selection for apps.

### Fixed
- Launch crash when Bluetooth headphones are connected.

## [0.4.0] — 2026-10-23

### Added
- **Agents:** Claude Code usage card with a breakdown and Claude's own plan limits.
- **Chat:** copy-link and add-project buttons.

### Fixed
- Password AutoFill and other page pop-ups can take the keyboard from the notch, and close when you click back.

## [0.3.0] — 2026-10-21

### Added
- **Agents:** Claude Code session monitor combined with the chats, and an interactive terminal in the notch for
  background agents, with split shells; stop, delete and search sessions.
- **Tasks & Calendar:** reschedule from the notch.
- **Calendar:** clearer day sections; today's finished events fold away.
- **Chat:** opens threads at the newest message and remembers where you were.
- **Agents:** load and rename ChatGPT/Claude projects.

### Changed
- Wait a little longer before opening the notch on hover.

## [0.2.0] — 2026-10-20

### Added
- **Jobs:** applications from a JobManager server, with stage filter, search and ChatGPT prompt presets.
- **Chat:** ChatGPT, Claude and Muse embedded in the notch, with reply notifications and pop-out windows.
- **Ask from anywhere:** right-click an event, task, job or song to ask a chat about it.
- **Now Playing:** browse Spotify playlists and play songs.
- Several notch activities at once, as self-contained chips.

## [0.1.0] — 2026-10-20

### Added
- The notch engine: notch window and shape, hover to expand and collapse, the dock, and Settings.
- The NotchKit SDK, with OAuth loopback/PKCE helpers and Keychain storage.
- **Calendar:** Google Calendar events with Join links.
- **Now Playing:** Spotify controls.
- **Tasks:** Notion task boards.
- A notch on every display.

[Unreleased]: https://github.com/VamanR06/NotchMan/compare/v1.1.0...main
[1.1.0]: https://github.com/VamanR06/NotchMan/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/VamanR06/NotchMan/compare/v0.8.0...v1.0.0
[0.8.0]: https://github.com/VamanR06/NotchMan/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/VamanR06/NotchMan/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/VamanR06/NotchMan/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/VamanR06/NotchMan/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/VamanR06/NotchMan/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/VamanR06/NotchMan/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/VamanR06/NotchMan/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/VamanR06/NotchMan/releases/tag/v0.1.0
