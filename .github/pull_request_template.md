**What this changes, and why**

**How it was verified**

Both configurations, because Release has broken twice in this project from `#if DEBUG` hooks that
the diagnostic modes rely on, and only building Debug hid it:

- [ ] `xcodebuild … -configuration Debug build`
- [ ] `xcodebuild … -configuration Release build`
- [ ] `xcodebuild … test` — say the count
- [ ] no new warnings

Diagnostics relevant to the change (see README):

- [ ] `--rows` / `--dump` / `--detail` — anything touching the list, parser or detail
- [ ] `--cachetest` — cache, search or index changes
- [ ] `--hardening` — parser or file-reading changes
- [ ] `--termtest` — terminal launching or click routing
- [ ] `--live` — live-session detection
- [ ] `--paneltest` — UI changes

**Measurements**

If the change rests on a claim about behaviour or timing, say what you measured and how. Comments in
this project carry their numbers on purpose.

**Checklist**

- [ ] No third-party dependencies added
- [ ] Nothing writes under `~/.claude`
- [ ] No test touches the real pasteboard, Keychain, cache or network
- [ ] Diagnostic output pasted here is redacted
