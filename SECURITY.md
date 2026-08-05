# Security

## What Chatbrain touches

**`~/.claude` — read only.** Not one line of code writes there. That is a hard invariant, not a
preference: it is what keeps the app out of TCC-protected territory and makes it impossible for a bug
here to damage conversation history. The README explains why a rename is stored in Chatbrain's own
database rather than written back.

**Its own data** lives in `~/Library/Application Support/Chatbrain/`:

- `cache.sqlite` — the index, including your prompts, which is what makes them searchable. Fully
  reproducible: delete it and it rebuilds. Settings › Diagnostics shows the path and reveals it.
- `launch/*.command` — a few hundred bytes each, holding a `cd` and a `claude --resume`. Written when
  you open a session in a terminal, swept after an hour.

Both are created `0600`, in directories created `0700`, and a directory left behind by an earlier
version is tightened on the next launch rather than trusted. On a stock macOS this changes nothing —
`~/Library/Application Support` is already `0700`, so the enclosing folder was doing the work. It
matters on a Mac with more than one account, where the cache is the full text of every prompt you
have written and the launch scripts name the folders you work in. The database's `-wal` and `-shm`
sidecars carry the same text, so they are covered too: the mode is set before WAL is switched on,
which is what makes SQLite create them the same way.

**The network.** Nothing leaves the machine unless you press "Summarize with AI". There is no
telemetry, no analytics and no crash reporting. The request goes to `api.anthropic.com` and nowhere
else.

## The API key

Stored in the Keychain (`kSecClassGenericPassword`), never in a settings file or in the cache, and
never in a request body — only in the `x-api-key` header. `--apitest` verifies the whole summary path
with zero network requests, including that no request is built when there is no key.

## App Sandbox is off

The app reads `~/.claude`, which a sandboxed app cannot reach without a security-scoped bookmark and
a folder picker. `~/.claude` is not a TCC-protected location, so nothing prompts. The README
documents the sandboxed alternative and what it would cost.

The app is **ad-hoc signed**. It is not notarized, so Gatekeeper will ask once, and the Keychain
treats each rebuild as a different app.

## Shell safety

Opening a session in a terminal writes an executable `.command` file. Project paths are quoted, and
session identifiers — which land in the command unquoted — are **refused** rather than escaped if
they contain anything a shell could act on. `--termtest` checks this from both sides: `zsh -n` parses
every generated script, and the command line is run against stubbed `cd`/`claude` that report their
argument count, so `a b; echo pwned` is shown arriving as one argument with the `echo` never running.

## Diagnostic output contains your data

`--dump`, `--rows`, `--detail`, `--live` and `--cachetest` print real titles, prompts, paths and
identifiers from the machine they run on. That is what they are for, and it means their output is not
safe to paste into an issue unedited.

## Reporting something

Open a GitHub issue for anything that is not itself sensitive. If a report would require including
your own transcript content, redact it first — the shape of a line is almost always enough.
