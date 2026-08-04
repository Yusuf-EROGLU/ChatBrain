---
name: Parser mismatch
about: A session is missing, mis-titled, or its prompts look wrong
labels: parser
---

Claude Code's on-disk format is undocumented and changes between versions, sometimes **inside a
single file**. So the most useful report is a line the parser could not handle.

**What the app shows, and what it should show**

**Claude Code version(s) involved** — `version` appears on most transcript lines, and one file can
contain several.

**The line, redacted**

⚠️ A transcript line contains your prompts, your file paths and your code. **Do not paste it as is.**

What matters is the *shape*, not the content:
- keep every field name, the nesting, and which values are `null`
- keep `type`, `promptSource`, `isMeta`, `isSidechain`, `version`, `subtype`
- replace message text, paths and identifiers with placeholders

```json
{"type": "...", "version": "...", "message": {"role": "...", "content": "PLACEHOLDER"}}
```

**Which file it came from** — `~/.claude/projects/<folder>/<sessionId>.jsonl`, `history.jsonl`, or
`sessions/<pid>.json`. The filename itself is a session identifier; `<sessionId>` is fine as a
placeholder.
