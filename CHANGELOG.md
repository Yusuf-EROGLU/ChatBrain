# Changelog

## Unreleased

First public version. Everything below is the initial feature set rather than a list of changes.

### The list
- Every Claude Code session in one menu bar panel, newest first, grouped by day and month.
- Sessions whose transcript was deleted are recovered from `history.jsonl`.
- Titles from Claude Code's own `/rename`, else its generated title, else your first prompt.
- Search across every prompt in every session (SQLite FTS5), with Turkish-aware folding: `guncelle`
  finds `güncelle`, `arastir` finds `araştır`.
- Filters for running sessions, favourites and project, all composable.
- A filter for the sessions whose transcript Claude Code will delete within a week, with the days
  left on each row — resume one to keep it.
- Live sessions marked with a pulsing dot, verified against the process that claims them.

### Getting back in
- Click a row to copy its resume command, double-click to open it in a terminal.
- "New chat in \<project\>" starts a session in the selected project's folder.
- A running session warns instead of being resumed twice.

### Summaries
- Local summaries with no key and no network, preferring the recap Claude Code writes itself.
- Optional AI summary through the Anthropic API, one session at a time, only when asked.

### Housekeeping
- An app icon — the menu bar's brain, large — so Finder and the Gatekeeper dialog no longer show
  the generic one.
- Move a project: reassign a session, or a whole moved repo's sessions at once, to a new folder —
  the resume command follows, and same-named folders are disambiguated by their parent. Stored in
  Chatbrain's own database, never written under `~/.claude`.
- Renaming, favourites, AI summaries and project moves survive a schema reset; they cannot be
  re-derived.
- The app says so when the cache is unavailable or unwritable, rather than degrading silently.
- Keyboard navigation and accessibility labels throughout.
- The cache and the launch scripts are owner-only on disk — `0600` in `0700` folders, sidecars
  included — so on a shared Mac they do not rest on the enclosing folder alone.
