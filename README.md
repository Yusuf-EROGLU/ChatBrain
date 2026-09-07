# Chatbrain

**A macOS menu bar app for your Claude Code sessions.** It reads the session records Claude Code
already keeps under `~/.claude`, shows them as a time-ordered, searchable list, tells you what each
one was about, and gets you back into any of them with one click.

Read-only, no third-party dependencies, no account, no telemetry. Nothing leaves your machine unless
you explicitly ask for an AI summary.

<img src="docs/screenshot.png" width="544"
     alt="The Chatbrain panel. A search field across the top with filters for live sessions,
          favourites and project. Below it the sessions, grouped under TODAY and JUNE, each row a
          title with its project, prompt count and either a duration or its state — working,
          archived. A dot on the left marks the live one. The footer counts 52 sessions, 1 live,
          and the 72 ms the list took to build.">

*(`--rows` prints the same list in your terminal.)*

## Why

Claude Code writes every session to disk, but there is no way to look at those records from outside
a terminal. `/resume` only lists recent sessions in the project you happen to be in, and after 30
days the transcripts are cleaned up.

On the machine this was built against, the numbers were stark: **9 transcripts left on disk, while
`history.jsonl` still remembered 688 sessions** — almost all of the history unreachable. (That was
the state in July 2026, before the app existed. Sessions created since then still have their
transcripts, which is why the current corpus reads 21 and 140.)

Chatbrain answers one question — *what was I working on, and where?* — for both kinds of session: the
ones with a full transcript and the ones only the prompt history remembers.

## Features

- **Every session in one list**, newest first, grouped by Today / Yesterday / This week / month.
- **Sessions whose transcript was deleted are recovered** from `history.jsonl`, so a 30-day cleanup
  no longer erases your history. They are marked `○` so you know detail is limited.
- **Titles that mean something** — Claude Code's own `/rename` value, else the title it generated
  for itself, else the first thing you actually asked.
- **Summaries with no API key and no network**: preferring the recap Claude Code writes at the end
  of each turn, then the last reply, then the prompts.
- **Search across every prompt in every session** via SQLite FTS5 — including prompts in the middle
  of a session, not just the first and last.
- **Accent- and Turkish-aware search**: `guncelle` finds `güncelle`, `arastir` finds `araştır`.
  `ı`/`İ` are folded correctly, which `remove_diacritics` cannot do.
- **Live sessions** appear with a pulsing dot while Claude Code is mid-turn, and a filter button
  narrows the list to just those.
- **Expiring sessions** — Claude Code deletes a transcript 30 days after its last activity. A
  filter button shows the sessions inside the last week of that window, each row saying how many
  days are left, so the ones worth keeping can be resumed (which resets the clock) before they go.
- **One click copies the resume command**, a double click **opens the session in a terminal**.
- **Start a new session** in the selected project's folder, straight from the list.
- **Favorites** — star the sessions you keep coming back to and filter to just those.
- **Rename** any session, including archived ones, without touching Claude Code's own records.
- **Move a project** — reassign a session (or a whole moved repo's worth at once) to its new folder,
  so old sessions resume in the right place after a move; same-named folders are told apart.
- **Optional AI summary** through the Anthropic API, one session at a time, only when you ask.
- **Updates itself live** as you work, via FSEvents.

## Requirements

| | |
| --- | --- |
| macOS | 14.0 or later |
| Xcode | 16 or later (for `objectVersion 77` / filesystem-synchronized groups) |
| Claude Code | any recent version; the app has been run against 2.1.16x – 2.1.22x records |
| Dependencies | none |

## Build and run

```bash
git clone <this repo> Chatbrain && cd Chatbrain

xcodebuild -project Chatbrain.xcodeproj -scheme Chatbrain -configuration Debug \
           -derivedDataPath build build

open build/Build/Products/Debug/Chatbrain.app
```

A 🧠 appears in the menu bar. There is no Dock icon and no window — `LSUIElement` is set, so the
panel is the whole interface. The app icon Finder shows is the same `brain` symbol, rendered by
`Scripts/render-app-icon.swift` into `Chatbrain/Assets.xcassets`; the output is committed, so the
script only runs when the icon changes. Quit from the ⏻ button in the panel footer, or with ⌘Q while it is
open.

Run the tests:

```bash
xcodebuild -project Chatbrain.xcodeproj -scheme Chatbrain -configuration Debug \
           -derivedDataPath build test
```

**468 tests**, no network access, no writes outside temporary directories.

> The project is ad-hoc signed. macOS may ask once whether you are sure you want to open an app
> from an unidentified developer; the Keychain will also ask again after each rebuild if you use the
> optional API key, because a changed signature makes it a different app as far as the Keychain is
> concerned.

## Using it

### Rows

| | |
| --- | --- |
| **click** | copy the resume command (`cd <project> && claude --resume <id>`) |
| **double click** | open the session in a terminal, with that command already running |
| **New chat in \<project\>** | start a fresh session in the selected project's folder (shown while a project is selected) |
| ★ | toggle favorite (appears on hover; always visible once set) |
| ✎ | shown when you have renamed the session |
| ⋯ | details, rename, open in terminal, project folder, reveal transcript, favorite |

A click that copies rather than opens is the opposite of the usual list convention, and nobody
guesses a double click, so the row tooltip spells out both and the `⋯` menu lists them as well.

Double-clicking a session that is **running right now** deliberately does nothing but warn: it is
already open in a terminal somewhere, and resuming it again would leave two Claude Code processes
appending to one transcript. The `⋯` menu offers the way through, labelled *"Open a second window in
Terminal"* so the consequence is stated rather than hidden.

### Status marks

The dot on the leading edge of a row:

| In the panel | In `--rows` | |
| --- | --- | --- |
| filled green | `●` | running right now (it pulses while Claude Code is working) |
| filled grey | `◆` | finished; the transcript is on disk, full detail available |
| hollow outline | `○` | archived — the transcript was deleted, only the prompt history remains |

### Detail view

`⋯ › Open details` shows the summary and its source, the prompt flow, metrics (prompt count,
duration, Claude Code versions, git branch), and buttons for copying the resume command, opening a
terminal, opening the project folder and revealing the transcript in Finder.

### Keyboard

| | |
| --- | --- |
| the search field is focused when the panel opens | typing is what it is opened for |
| ↑ / ↓ | move through the list as currently filtered |
| Return | copy the selected row's resume command |
| ⌘Return | open the selected session in a terminal |
| Esc | give up the selection, then (a second press) clear the filters |
| ⌘Q | quit |

Selection is held by **identifier, not index**: the list is rebuilt about once a second while a
session is live, and an index would quietly point at a different row after every scan. It clamps at
both ends rather than wrapping — in a list this long, wrapping loses your place. A row hidden by a
filter change stops being the target, so Return never acts on something off screen.

Escape does one thing per press. Clearing the selection and the filters together would make it
impossible to drop the selection while keeping a filter. A rename in progress has its own Escape
handler, and the innermost one wins, so it cancels the edit first.

Every icon-only control carries an `accessibilityLabel`, and the ones with state carry an
`accessibilityValue` — a tooltip is not a label, and there were 17 tooltips and no labels. Rows read
as one element with the facts in order (title, project, running state, prompt count, favourite,
renamed) rather than the tooltip text, whose click hints are useful once and noise on every row.

> Honest limitation: the label **text** is unit-tested, but that the labels reach the accessibility
> tree is not verified automatically. SwiftUI does not expose its controls through
> `NSAccessibilityProtocol` in a hosted-but-unshown hierarchy, and a panel launched from a terminal
> is not always granted activation, so `--paneltest` prints what it can see and says plainly that it
> cannot assert. Checking it for real means turning VoiceOver on and walking the panel.

### Search and filters

Type in the search field to match titles, project names, branches and **every prompt** in every
session. The ● button restricts the list to the sessions running right now, the ★ button to
favorites, the ⌛ button to the sessions whose transcript is about to be deleted, and the project
menu to one project; all five compose.

The ● and ⌛ buttons are hidden when they have nothing to show — a control that can only ever empty
the list is worse than no control, and unlike favorites there is no way to create a running or an
expiring session on demand.

### Keeping a session alive

Claude Code deletes a transcript **`cleanupPeriodDays` after its last activity** — 30 days unless
`~/.claude/settings.json` says otherwise — not after it was created. Measured on 2026-08-27: two
transcripts created in early June, 84 and 83 days old, had survived that morning's cleanup because
they had been resumed since, while every transcript on disk had been modified within the last 30
days. Only the transcript goes; the prompts stay in `history.jsonl` and the session lives on as an
archived `○` row, without replies, recaps or durations.

So the clock is the file's modification date, and **resuming a session resets it**. The ⌛ filter
lists the sessions with seven days or fewer left, each row saying `expires in N days` (rounded
down, so it never promises time that is not there), and a double click on any of them buys another
30 days. The setting is read once at launch and never written.

This is not inferred from the survivors alone — it is what Claude Code 2.1.247's own cleanup does:
the cutoff is `now − cleanupPeriodDays × 24 h`, a transcript goes when its `stat().mtime` is older
than that, and nothing reads the file's contents to decide. Two consequences: **`cleanupPeriodDays:
0` switches the cleanup off entirely**, so with it set nothing expires and the ⌛ button never
appears; and a session's `<sessionId>/` side folder (tool results, subagent transcripts) is swept
file by file on the same rule, so resuming a transcript does not bring back old tool output.

**The simplest protection is the setting itself.** `"cleanupPeriodDays": 3650` in
`~/.claude/settings.json` keeps every transcript for ten years, side folders included, whether or
not this app is running, with nothing written under `~/.claude` by anyone but Claude Code. At the
measured rate — 54 transcripts, 104 MB, for a month — that is about 1.5 GB a year. Chatbrain reads
the value, so with it set the ⌛ button simply never has anything to show. An alternative that was
built and then dropped: having the app refresh the modification date of kept transcripts daily. It
worked, but it rested on undocumented behaviour, needed the app to run at least monthly, left the
side folders to expire, and made the app write under `~/.claude` for the first time — every one of
which the one-line setting avoids.

### Starting a new session

Pick a project from the filter menu and a **"New chat in \<project\>"** button appears above the
list. It opens a terminal in that folder and runs `claude`. The button only exists while a project is
selected, because that is the only moment the app knows which folder you mean — with no filter the
list spans every project and there would be nothing to pass to `cd`.

The project label is the last path component, so two projects in different parents can share it
(`~/a/Core` and `~/b/Core`). When that happens they are told apart by the shortest parent that makes
them unique (`a/Core`, `b/Core`) rather than merged — see [Moving a project](#moving-a-project).

### Moving a project

Move a repo and its old sessions keep pointing at where they were created: Claude Code freezes the
first `cwd` into the transcript, so a session started at `~/Desktop/Yousician-App/YousicianCore`
still lists — and resumes — there even after the folder moves into a monorepo at
`~/Desktop/yousician/apps/YousicianCore`.

**`⋯ › Change project folder…`** reassigns one session; **Settings › Project folders** moves a whole
folder's worth at once (pick the old location, type the new path, and every session under it
follows). The row's resume command then `cd`s to the new folder, the tooltip and grouping show it,
and a small folder mark and a `⋯ › Reset project folder` remember that it was moved. Nothing is
written under `~/.claude` — the reassignment lives in Chatbrain's own database, like a rename.

This works because `claude --resume <id>` resolves the session **globally** (measured: a transcript
filed under one project folder resumes from any directory), so pointing the `cd` at the new folder
lands you there with the same session. The transcript file itself stays where Claude Code put it;
only Chatbrain's view of it changes.

**Same-named folders are disambiguated.** A repo can exist in several places at once — an old
checkout, a worktree, the new monorepo copy, all ending in `YousicianCore`. Rather than collapse
them into one "YousicianCore" entry, the list shows the shortest distinguishing parent
(`Yousician-App/YousicianCore`, `WorkTree/YousicianCore`, `apps/YousicianCore`); unique names stay
short. A moved session is disambiguated against its **new** home, so it groups with the sessions
already there.

## Privacy

- **`~/.claude` is only ever read.** Not one line of code writes there. Renames, favorites and
  [project-folder reassignments](#moving-a-project) all live in Chatbrain's own database, never in
  the transcript. See [Why the rename is not written back](#why-the-rename-is-not-written-back-into-claude).
- **No network by default.** The list, titles and summaries are produced entirely on your machine.
  The only outbound request the app can make is an AI summary you asked for by clicking a button.
- **No telemetry, no analytics, no crash reporting.**
- **The API key, if you set one, lives in the Keychain** (`kSecClassGenericPassword`), never in a
  settings file and never in a request body — only in the `x-api-key` header.
- **The cache holds your prompts** (that is what makes them searchable). It lives at
  `~/Library/Application Support/Chatbrain/cache.sqlite`, is reproducible, and can be deleted at any
  time.

## How it works

### Architecture

```
~/.claude/
├── projects/<encoded-cwd>/<sessionId>.jsonl   the transcripts        → TranscriptParser
├── history.jsonl                              every prompt ever sent → HistoryIndex
├── sessions/<pid>.json                        what is running now    → LiveSessions
└── settings.json                              cleanupPeriodDays      → TranscriptRetention
                        │
                        ▼
              SessionIndexBuilder ──── merges the three, reuses unchanged rows from the cache
                        │
                        ▼
     SessionCache (SQLite + FTS5) ◄──► SessionStore (@Observable, @MainActor)
                        │                          ▲
                        │                          │ FolderWatcher (FSEvents, throttled)
                        ▼
                    MenuBarView — list · detail · settings
```

| Layer | Directory | What lives there |
| --- | --- | --- |
| Parsing | `Chatbrain/Parsing` | the tolerant JSONL reader, prompt filter, path decoding, live sessions |
| Model | `Chatbrain/Model` | `SessionSummary`, title resolution, grouping, row presentation, search folding, project-label disambiguation |
| Store | `Chatbrain/Store` | SQLite cache, FTS5 query building, the observable store, settings |
| Summarize | `Chatbrain/Summarize` | local summarizer, digest builder, Anthropic client, Keychain |
| Watch | `Chatbrain/Watch` | the FSEvents watcher |
| Services | `Chatbrain/Services` | clipboard, terminal launcher, click routing |
| UI | `Chatbrain/UI` | the panel, rows, detail, settings |
| Diagnostics | `Chatbrain/Diagnostics` | the `--flag` modes described below |

### The record format

Claude Code's `~/.claude/projects/<folder>/<sessionId>.jsonl` format is **undocumented by Anthropic
and changes between versions — even inside a single file** (measured: 2.1.162 → 2.1.220 in one
file). So the parser is written field by field and tolerant of absence rather than per-version.
Unknown line types and unknown fields are not errors.

Every trap it has to handle is documented next to the code that handles it:

| Topic | File |
| --- | --- |
| The folder-name encoding is lossy; mapping it back onto real paths | `Parsing/ClaudePaths.swift` |
| The `session_id` (snake_case) trap; non-monotonic timestamps | `Parsing/TranscriptLine.swift` |
| Telling a real human prompt from the noise around it | `Parsing/PromptFilter.swift` |
| Head/tail reading, skipping noise lines | `Parsing/TranscriptParser.swift` |
| Recovering sessions whose transcript was deleted | `Parsing/HistoryIndex.swift` |
| The caching trap in `URL.resourceValues` | `Parsing/FileStamp.swift` |
| Turkish search folding (ı/İ/ğ/ş/ç/ö/ü) | `Model/SearchFold.swift` |
| When a transcript is deleted, and why the clock is the modification date | `Model/TranscriptRetention.swift` |
| Turning user input into FTS5 syntax | `Store/FTSQuery.swift` |
| Cache validity and the two-stage launch | `Store/SessionCache.swift` |
| Why favorites and names live in their own tables | `Store/SessionCache.swift` |
| Throttle, not debounce | `Watch/FolderWatcher.swift` |
| Summary source order, markdown cleanup | `Summarize/LocalSummarizer.swift` |
| What is sent to the API, trimming and fingerprinting | `Summarize/SessionDigest.swift` |

Three findings worth pulling out of the comments:

- **The session id is the filename, never the `session_id` field.** A resumed session carries the
  *previous* session's id in `session_id` (snake_case) while `sessionId` (camelCase) holds the
  current one. One measured file contains both values.
- **Timestamps are not monotonic.** Eight of nine measured files have out-of-order lines, and seven
  line types carry no timestamp at all, so `startedAt`/`endedAt` are the min and max rather than the
  first and last.
- **`isMeta` is not enough to filter noise.** Slash-command echoes arrive with `isMeta: false`. The
  reliable signal is `promptSource == "typed"`, which was clean across all 85 measured samples.

### Titles

In priority order: the `/rename` value (`custom-title`) → the title Claude Code generated
(`ai-title`) → the first human prompt, reduced to one line → the `slug` → for archived sessions, the
first substantive prompt in `history.jsonl`.

The first prompt beats the slug on purpose: a slug is "first prompt plus two random words"
(`lutfen-kritiklere-once-vererek-glittery-allen`), so the prompt itself is always more informative.

### Recovering deleted sessions

`history.jsonl` holds every prompt ever sent, with `sessionId`, `project` and an epoch-millisecond
timestamp. Grouping by session recovers sessions whose transcript is long gone.

Most of what is in there is not worth showing. Measured July 2026, of 688 recovered sessions,
**540 contained nothing but slash commands** — 474 of those came from an automated `/usage` probe by
another tool. After filtering slash commands, `[Pasted text #N]`, `[Image #N]` and prompts shorter
than four characters, 139 archived sessions remained, alongside the 9 with transcripts.

### Search

Two paths, same folding function:

- **With the cache**: SQLite FTS5, covering every prompt and every reply text in the session.
- **Without it**: an in-memory match against a precomputed `searchBlob` — title, project, branch,
  first and last prompt.

FTS5's `remove_diacritics 2` does not fold Turkish `ı`/`İ` (they are separate letters, not accented
`i`), so the folding is done in Swift — `ı İ→i`, `ğ→g`, `ş→s`, `ç→c`, `ö→o`, `ü→u` plus an
*invariant* lowercase, because a Turkish-locale lowercase turns `I` into `ı`, the wrong direction.
Both the indexed text and the query go through the same function.

### The cache

`~/Library/Application Support/Chatbrain/cache.sqlite`, via the SQLite3 C API. Fully reproducible —
delete it and it rebuilds; bump the schema and it resets itself.

Launch is two-stage: cached rows are on screen immediately while the full scan runs behind them.
A transcript is re-parsed only when its own `(size, modification time)` pair changes — not when
`history.jsonl` changes, because that file changes on every prompt.

**When the cache is not available the app says so.** It keeps working — the list is built by
scanning — but search silently drops from "every prompt in every session" to the title, project,
branch and the first and last prompt, which looks like search being bad rather than degraded. A
warning appears in the footer and Settings › Diagnostics states the cause *and the consequence*: the
sentence that matters is what it means for you, not which call failed. The same applies to a cache
that cannot be written and to transcripts that cannot be read. `--paneltest` prints the health
warnings and fails if any appear on a machine where none should.

Three tables sit **outside** the schema reset, because nothing local can regenerate them:
`favorites`, `custom_names` and `ai_summaries` (that last one cost money to produce).

### Summaries, without a key

In an order based on which data really is a summary:

1. **Claude Code's own recap** — it writes one at the end of each turn, usually in the shape "what
   was done + what is next". Nothing we could compute beats it.
2. **The last reply** — its first line is often a heading stating the result. Code blocks are
   skipped and markdown markers stripped.
3. **The prompts** — for archived sessions this is all there is.

Across a 40-session sample the distribution was recap 4, reply 5, prompts 31 — no session was left
without a summary. The panel labels which source was used, so a derived summary is never mistaken
for one Claude wrote.

### AI summary (optional, off by default)

Enter an Anthropic API key in Settings and the "Summarize with AI" button in the detail view becomes
live.

- **Only on an explicit click, only for that one session.** There is no bulk or background
  summarizing; fragments of your sessions never quietly go to an API.
- **What is sent**: title, project path, git branch, time range, the first 3 and last 2 prompts, the
  first and last reply text, Claude Code's own recap. Capped at 12 KB — one measured session's raw
  text reaches 155 KB.
- **What is not**: tool output, file contents, `thinking` blocks, intermediate prompts.
- **The result is cached** against a SHA-256 of the exact input, so nothing is paid for twice unless
  the session changed.
- Model selectable: Sonnet 5 (default), Opus 5, Haiku 4.5.

### Live refresh

`~/.claude` is watched with FSEvents; refreshes are incremental, so unchanged transcripts come from
the cache.

**Throttle, not debounce.** A trailing-edge debounce fires "N seconds after the changes stop" — but
an active session writes continuously for minutes, so the changes never stop, the debounce never
fires and the list never updates. Instead the first change is reflected immediately and further
refreshes happen at most once every 1.5 seconds. Folders that churn but do not matter
(`telemetry/`, `shell-snapshots/`, `paste-cache/`) are filtered out.

### Which sessions count as running

`~/.claude/sessions/<pid>.json` is written by each interactive Claude Code process, and the green
dot follows it. The record cannot be trusted on its own:

- **The process may be gone** — a crash leaves the file behind. `kill(pid, 0)` catches that.
- **The pid may have been recycled.** macOS reuses process numbers, so `kill(pid, 0)` succeeding
  only means *something* holds that number. A stale record whose number was picked up by any other
  process would light up a green dot on a session that ended weeks ago.

Claude Code records `procStart`, its own process's start time, which makes the record verifiable: a
recycled pid belongs to a process that started at a different moment. It is a string in
`ps -o lstart` format (`"Mon Aug  3 11:47:14 2026"`), and measured on this machine it is **UTC**
while `ps` prints local time — nothing documents that, so both readings are accepted and a recycled
pid matches neither.

A record that cannot be verified — no `procStart`, or a start time that cannot be read — is
**kept**. An older Claude Code may not write the field at all, and losing every green dot on such a
machine would be a worse bug than the one this guards against.

Two things that are *not* causes of an extra dot, having been checked: subagents do not get their
own session record (their transcripts live in `<sessionId>/subagents/` and the parser skips them),
and two records naming one session collapse to a single row. One thing that *is* expected: a session
you have just opened and not typed in yet appears as a running row with no prompts.

`--live` prints every record, what the pid actually is, and the verdict for each.

### Opening a terminal

There is no "run this command in Terminal" API, so `Services/TerminalLauncher.swift` writes the
command to a small executable `.command` file. `tell application "Terminal" to do script …` is
deliberately avoided: Apple Events need Automation consent, which is a TCC prompt keyed to the code
signature, and an ad-hoc signature changes on every build, so the prompt would return every time.

The script runs `session.resumeCommand` **verbatim**, which keeps a promise worth having: what a
double click runs is character for character what a single click copies. Its shebang is
`#!/bin/zsh -il`: a login, interactive shell reads `.zprofile` and `.zshrc`, so `claude` is found
without the app having to locate the binary. A plain `#!/bin/zsh` inherits the app's own PATH
instead — and an app opened from Finder or the Dock has the bare system PATH, which does not include
the `~/.local/bin` that Claude Code's native installer uses. When the session ends the script hands the window to an
interactive shell rather than leaving a dead "[Process completed]" behind — which also keeps an error
from the command above readable.

Which app opens is resolved from the `.command` file type, not hardcoded, so it says "Open in iTerm"
for anyone who has set that as the handler.

The session id is interpolated unquoted, so ids containing anything a shell could act on are
**refused** rather than escaped. `--termtest` checks this from both sides: `zsh -n` parses every
generated script, and the command line is run against stubbed `cd`/`claude` that report their
argument count — `a b; echo pwned` arrives as **one** argument and the `echo` never runs.

#### Two routes, because one of them prompts

How the script reaches the terminal decides whether the user gets a permission dialog:

| Route | How | Used for |
| --- | --- | --- |
| **document** | `NSWorkspace.open(script)` — what double-clicking it in Finder does | Terminal.app and anything unknown |
| **program** | `open -na <app> --args -e <script>` — the terminal runs the script as its command | Ghostty |

Ghostty asks **"Allow Ghostty to execute …?"** every single time it is handed a script as a
document, wherever that script lives, and has no setting to turn it off. Given the same script as
its command, it just runs it. Measured difference: 4/4 launches at ~900 ms on the program route,
against 0/3 and 2.4–8.7 s on the document route — the "slowness" was the dialog waiting for an
answer.

Ghostty's `-e` takes **one** program. `-e /bin/sh -c "…"` opens a window reading *"Oh, no. The
terminal failed to initialize"*, which is why a single executable file is what gets passed.
`programRouteTerminals` holds the bundle identifiers on the program route; entries go in only after
measuring, never from documentation.

#### One file per launch, not per session

A stable filename per session was tidier and wrong. A terminal may not read the script until seconds
after the launch, and three launches of one identical path produced two runs that **both ran the
third launch's command** — so clicking row A then row B could open B twice and A never. Each launch
now writes its own file, and `removeStaleScripts()` sweeps anything older than an hour.

Scripts live in `~/Library/Application Support/Chatbrain/launch/` rather than the temporary
directory, so the terminal's window title and working directory show something meaningful instead of
the opaque per-user temporary path.

### Single click vs. double click

Both come from the mouse event's `clickCount`, read from `NSApp.currentEvent` inside the button's
action (`Services/RowClickRouter.swift`).

SwiftUI's `TapGesture(count: 2)` — with `exclusively(before:)` or stacked as a second
`onTapGesture` — cannot admit a single tap until the double-click interval expires, because until
then the tap might still become a double. Copying, the commonest action, would lag half a second.

Measured instead: a `.plain` SwiftUI `Button` fires its action **once per click**, and in the action
`NSApp.currentEvent` is the `leftMouseUp` that ran it, carrying `clickCount` 1 and then 2. So the
first click copies immediately and the second adds the terminal on top. A double click therefore
copies *and* opens, deliberately — the command is on the clipboard either way. Third and later
clicks of a burst are dropped so a triple click cannot stack up windows.

`NSEvent.clickCount` **raises an exception** on a non-mouse event, so the type is checked first: a
row activated from the keyboard would otherwise take the app down.

## Renaming

`⋯ › Rename…` turns the row's title into a text field: Enter saves, Esc cancels, clicking away
saves, an empty name restores the original. The pencil in the detail header opens the same edit —
both views share one editing session in `SessionStore`. Renamed rows carry a small `✎`.

While that field (or the project-folder one) is open, the live refresh is **held** and the row's
Return shortcut is **disabled**. A live session writes to `~/.claude` every second, so without this
the once-a-second rescan would rebuild the list under the open field — its focus-loss handler would
commit the half-typed draft — and Return could be swallowed by the row's copy shortcut instead of
saving. The held refresh runs once, as soon as the edit ends.

The derived title is **not** overwritten. `SessionSummary.title` keeps whatever the index derived and
`displayTitle` layers your name on top; stashing the old title away would mean carrying hidden state
purely so "reset name" could undo it.

After a rename the row says **"Renamed in Chatbrain only — Claude Code keeps its own name"** for four
seconds, and the detail view carries a standing note showing what Claude Code's own session list
calls it. The obvious expectation is that renaming here renames it everywhere, so both places say
plainly that it does not. To answer that accurately the index carries Claude Code's own titles
(`custom-title` and `ai-title`) alongside the derived one — the derived title is no substitute, since
it is often built from the first prompt, which Claude Code never displays.

### Why the rename is not written back into `~/.claude`

Claude Code stores its titles as `custom-title` lines in the transcript, so writing one there would
make the rename show up in `/resume` too. Three measurements ruled it out:

- **Most sessions are archive-only.** Measured when this was decided: 139 of 148 had no transcript
  left, so there was nothing to write to and only 9 could have been renamed this way. The ratio
  moves as sessions age out, but the conclusion does not.
- **A running session would overwrite it.** Claude Code re-appends its current title every turn (100
  identical `custom-title` lines measured in one session, 54 in another), so a name written into a
  live session is superseded on the next turn.
- **The read-only guarantee is load-bearing.** It is what keeps the app out of TCC-protected
  territory and makes it impossible for a bug here to damage conversation history.

For a session that is **not** running, a written name would actually stick: one session carries the
same `custom-title` across multiple resumes and five Claude Code versions, which only works if Claude
Code reads the last one back at startup. So the option is open if it is ever wanted — as an explicit
per-session action, disabled for live and archived sessions.

Names therefore live in Chatbrain's own `custom_names` table. Because a rename does not regenerate
the FTS document (those are only rebuilt when the transcript changes), search unions FTS hits with an
in-memory match on the custom name — otherwise a freshly renamed session would be unfindable by its
new name.

## Performance

Re-measured 2026-08-04 on the development machine: **161 sessions** (21 with a transcript, 38.6 MB
in total; 140 archive), Apple silicon. Every number here comes from a diagnostic you can run
yourself, named beside it — none is an estimate, and none should be expected to match your machine.

| | first paint | full scan | |
| --- | --- | --- | --- |
| First launch (empty cache) | 1313 ms | 1313 ms, 21 transcripts parsed | `--cachetest` |
| Later launches | **8.5 ms** (161 rows from cache) | 82 ms, 21 reused | `--cachetest` |

The warm scan is **16× faster** than the cold one, which is the whole point of the cache.

| | | |
| --- | --- | --- |
| Write → list updated (FSEvents) | 892–1516 ms, average 1358 ms | `--watchtest` |
| Detail view for a 9.7 MB transcript | 240 ms | `--detail` |
| Full index build | 413 ms | `--dump` |
| Terminal launch (program route) | ~900 ms, 4/4 | `--termtest` |

One number is a before-and-after rather than an ongoing measurement: folder-name resolution went
from **9.7 s to ~0.05 ms** when filesystem walking was removed. See the sandbox section below.

## Diagnostic modes

The app can be run from a terminal, which is how it is verified without screen recording or
accessibility permission. Normal use never triggers these.

```bash
APP=build/Build/Products/Debug/Chatbrain.app/Contents/MacOS/Chatbrain

$APP --selftest            # is LSUIElement in effect, did the menu bar item install
$APP --dump                # raw result of the ~/.claude scan: sessions, title sources, durations
$APP --rows                # the list exactly as the UI will render it
$APP --paneltest           # clicks the menu bar button, measures that the panel opened and filled
$APP --cachetest           # cold/warm scans and FTS5 search against a temporary cache
$APP --detail [id-prefix]  # the detail view's summary and prompt flow
$APP --apitest             # the whole AI summary path WITHOUT TOUCHING THE NETWORK
$APP --summarize <prefix>  # a real API call with the stored key
$APP --hardening           # survival against corrupt, truncated and missing files
$APP --watchtest           # write → list-updated latency
$APP --termtest            # the double click → terminal path (opens one terminal window)
$APP --live                # every session record, and why it does or does not get a green dot
```

`--dump`, `--rows` and `--detail` go through the very same types the UI uses
(`SessionIndexBuilder`, `SessionGrouper`, `SessionRowPresentation`, `LocalSummarizer`), so what you
see in the terminal is what the panel shows.

`--cachetest`'s search expectations name transcripts from the development machine; on yours it will
report them as skipped rather than failed.

## Design decisions

### Why App Sandbox is off

The app reads `~/.claude`. With the sandbox on there is no access to that path at all; it would mean
making the user pick the folder and holding a security-scoped bookmark.

`~/.claude` is **not** a TCC-protected location (unlike Desktop, Documents and Downloads), so with
the sandbox off no permission prompt appears.

**That guarantee rests on the app never leaving `~/.claude`.** An early version's folder resolver
walked the real filesystem and stepped into `~/Desktop`. On an app whose signature has changed macOS
opens a consent dialog and blocks the `open()` call indefinitely — measured: the process hung for
**eight minutes at 0% CPU**. Resolution is now pure string matching against the paths already
recorded in `history.jsonl`, which also took it from 9.7 s to 0.05 ms.

**The sandbox-on alternative** (not implemented): on first launch the user picks `~/.claude` via
`NSOpenPanel` → `URL.bookmarkData(options: .withSecurityScope)` goes into `UserDefaults` → every
launch resolves it and brackets access with `startAccessingSecurityScopedResource()` /
`stopAccessing…`, with the `com.apple.security.files.user-selected.read-only` entitlement. The cost
is a mandatory folder picker on first launch, keeping the file watcher inside scoped access, and a
re-pick flow when the bookmark goes stale. Unnecessary unless Mac App Store distribution is needed.

### Why no dependencies

`Foundation`, `SwiftUI`, `AppKit`, `SQLite3`, `URLSession`, `CoreServices`, `Security`. An app that
reads your conversation history should be auditable in one `git clone`, and nothing in the problem
needs more.

### Why the Xcode project is hand-written

`project.pbxproj` uses `objectVersion = 77` with `PBXFileSystemSynchronizedRootGroup`, so source
files are not listed one by one. Adding a file needs no project edit, and diffs stay readable.

## Limitations

- **The format is undocumented and moves.** A Claude Code update can change it; the parser is built
  to degrade rather than break, but a new line type may simply be ignored until it is taught.
- **Renaming affects Chatbrain only** — see [above](#why-the-rename-is-not-written-back-into-claude).
- **Archived sessions have no transcript.** Prompt history only: no replies, no durations, and
  `claude --resume` on them will fail (in a terminal window where you can read why).
- **Not signed or notarized.** Gatekeeper will ask once; the Keychain will ask again after each
  rebuild.
- **Not tested against a `~/.claude` in a non-default location.**
- **Single machine only.** No syncing.

## Roadmap

Nothing here is promised; it is the list of things deliberately left out.

- Writing the name back into Claude Code as an explicit per-session action (the measurements say it
  would work for stopped sessions).
- A terminal-app preference, instead of following the `.command` handler.
- More terminals on the program route; only Ghostty has been measured to need it.
- Exporting a transcript to Markdown.
- Keyboard navigation of the list.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md), [SECURITY.md](SECURITY.md) for what the app touches, and
[CHANGELOG.md](CHANGELOG.md).

CI runs on every push and pull request: Debug and Release builds, the test suite, the `--hardening`
diagnostic, and a check that the warning count stays at zero. The other diagnostics need a menu bar
item, a window server or a real `~/.claude`, none of which a runner has — so they stay a local step,
and the PR template lists which one to run for which kind of change.

In short: no dependencies, never write to `~/.claude`, parse defensively per field, measure before
you claim, and both Debug **and** Release must build.

## License

[MIT](LICENSE).

## Disclaimer

Chatbrain is an unofficial, independent project. It is not affiliated with, endorsed by or supported
by Anthropic. It reads a file format that Anthropic does not document and may change at any time.
Claude and Claude Code are trademarks of Anthropic.
