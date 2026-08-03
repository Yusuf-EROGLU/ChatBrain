# Contributing to Chatbrain

Chatbrain reads an undocumented on-disk format that changes between Claude Code releases, so the
conventions below are less about style and more about not shipping something that breaks silently
on somebody else's machine.

## Ground rules

**No third-party dependencies.** `Foundation`, `SwiftUI`, `AppKit`, `SQLite3`, `URLSession`,
`CoreServices`, `Security`, `UniformTypeIdentifiers`. That is the whole list. A dependency-free menu
bar app can be built and audited by anyone in one command, and nothing in the problem needs more.

**Never write to `~/.claude`.** The app is read-only there, and that is a hard invariant rather than
a preference — see the "Why the rename is not written back" section of the README. If you think you
need to write, open an issue first.

**Parse defensively, per field.** No `Codable` structs over the transcript lines: version drift
happens *inside a single file*. Read `[String: Any]`, treat every field as optional, skip unknown
line types instead of failing. A line you cannot understand must never take down the file it is in.

**Look at real data before writing a parser rule.** Claims like "the title is always in the last 20
lines" belong in a comment with the measurement behind them. This project's comments carry the
numbers on purpose; keep that up.

**Terminal behaviour is measured, not assumed.** `TerminalLauncher.programRouteTerminals` decides
which terminals get the launch script as a program rather than as a document, and an entry there
means someone watched that terminal do it. Ghostty is on the list because it asks
"Allow Ghostty to execute…?" for a document, every time, with no setting to disable it — a fact that
cost a long detour to find, because the resulting dialog looks exactly like a launch that silently
failed. If you add a terminal, say in the comment what you saw.

## Before you open a pull request

```bash
# 1. Both configurations must build. Release breakage has slipped in twice from `#if DEBUG`
#    hooks that the diagnostic modes rely on.
xcodebuild -project Chatbrain.xcodeproj -scheme Chatbrain -configuration Debug   build
xcodebuild -project Chatbrain.xcodeproj -scheme Chatbrain -configuration Release build

# 2. The test suite.
xcodebuild -project Chatbrain.xcodeproj -scheme Chatbrain -configuration Debug \
           -derivedDataPath build test

# 3. The diagnostics that cover what unit tests cannot.
APP=build/Build/Products/Debug/Chatbrain.app/Contents/MacOS/Chatbrain
$APP --selftest && $APP --paneltest && $APP --cachetest && $APP --hardening && $APP --termtest
```

If your change touches the UI, `--rows` prints the list exactly as the panel renders it, and
`--paneltest` proves the panel opens and fills. Neither needs screen recording or accessibility
permission, which is the reason they exist.

## Writing tests

- `SessionFactory` builds a `SessionSummary` with sensible defaults; `TranscriptFixture` writes
  transcript files.
- Never touch the user's real state: `SessionStore` takes an injectable clipboard and terminal
  launcher, `SessionCache.open(directory:)` takes a path, and `AppSettings`/`KeychainStore` take a
  service name. Tests that reach the real pasteboard, the real Keychain or the real cache will be
  asked to change.
- No network in tests. `AnthropicClient` goes through an `HTTPTransport` protocol for exactly this.
- Inject time rather than reading the clock. `SessionGrouper` takes a `now`, which is why
  "Yesterday" is testable at all.

## Commit messages

Say what changed and why it is not obvious. The body is the right place for a measurement:

```
Read the click count from NSApp.currentEvent instead of TapGesture

TapGesture(count: 2) cannot admit a single tap until the double-click
interval expires, which would delay the copy by ~500 ms. Measured that a
.plain Button fires once per click with clickCount 1 then 2, so the copy
stays instant and the terminal is added on the second click.
```

## Diagnostic output contains your sessions

`--dump`, `--rows`, `--detail`, `--live` and `--cachetest` print real titles, prompts, project paths
and session identifiers from the machine they run on. That is the point of them, but it means their
output is **not** safe to paste into an issue or a pull request unedited. Redact before sharing, the
same as for a transcript line.

## Reporting a parser bug

Claude Code's format changes, and the most useful bug report is a line it could not handle. Please
**redact it first** — transcript lines contain your prompts, your file paths and your code. What
matters is the shape: field names, nesting, which values are null, the `type` value, and the
`version` field. Replace the text and paths with placeholders and keep everything else.
