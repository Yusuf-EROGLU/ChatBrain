import Foundation

/// `--hardening`: verifies the app survives corrupt, truncated, missing and unreadable files.
///
/// The scenarios run on **copies** of a real transcript; no file under `~/.claude` is touched.
enum HardeningTest {
    static func run(paths: ClaudePaths = .default) -> Never {
        var failures: [String] = []

        let workDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-hardening-\(getpid())", isDirectory: true)
        try? FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)

        failures += checkCorruptedCopies(paths: paths, workDirectory: workDirectory)
        failures += checkMissingClaudeDirectory(workDirectory: workDirectory)
        failures += checkPartialDirectoryLayouts(workDirectory: workDirectory)
        failures += checkWatcherFiltering()
        failures += checkWatcherThrottle()

        try? FileManager.default.removeItem(at: workDirectory)

        print("")
        if failures.isEmpty {
            print("HARDENING: PASSED")
            exit(0)
        }
        print("HARDENING: FAILED")
        for failure in failures { print("  ! \(failure)") }
        exit(1)
    }

    // MARK: - Corrupt files

    private static func checkCorruptedCopies(paths: ClaudePaths, workDirectory: URL) -> [String] {
        print("=== CORRUPT TRANSCRIPT COPIES ===")
        var failures: [String] = []

        guard paths.rootExists,
              let source = paths.allTranscripts()
                  .filter({ (FileStamp.read($0)?.size ?? 0) > 50_000 })
                  .min(by: { (FileStamp.read($0)?.size ?? 0) < (FileStamp.read($1)?.size ?? 0) }),
              let original = try? String(contentsOf: source, encoding: .utf8)
        else {
            print("(no suitable source transcript found, skipped)")
            return []
        }

        let lines = original.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        print("source: \(source.lastPathComponent)  \(lines.count) lines")

        // A clean copy: the baseline for comparison.
        guard let baseline = parseCopy(named: "baseline", text: original, in: workDirectory) else {
            return ["could not parse the clean copy"]
        }
        print("clean copy: \(baseline.humanPrompts.count) prompts, \(baseline.assistantTexts.count) replies")

        let scenarios: [(name: String, text: String, expectation: String)] = [
            ("last line truncated",
             lines.dropLast().joined(separator: "\n") + "\n" + String(lines[max(0, lines.count - 2)].prefix(120)),
             "the file may be read while being written"),
            ("garbage line in the middle",
             insert("this line is not JSON {{{", into: lines, at: lines.count / 2),
             "one line must not cost us the file"),
            ("empty JSON array in the middle", insert("[]", into: lines, at: lines.count / 3),
             "non-dictionary JSON must be skipped"),
            ("null in the middle", insert("null", into: lines, at: lines.count / 4),
             "null must be skipped"),
            ("first line corrupt", insert("{\"type\":", into: lines, at: 0),
             "the rest must still be read"),
            ("binary garbage inserted", insert("\u{0000}\u{FFFD}\u{0001}", into: lines, at: lines.count / 2),
             "binary data must be skipped"),
            ("blank lines everywhere", lines.joined(separator: "\n\n\n"),
             "blank lines must be skipped"),
            ("no trailing newline", lines.joined(separator: "\n"),
             "must still be read without a final \\n"),
        ]

        for scenario in scenarios {
            guard let parsed = parseCopy(name: scenario.name, text: scenario.text, in: workDirectory) else {
                failures.append("\(scenario.name): parsing threw — \(scenario.expectation)")
                print("  \(pad(scenario.name)) → THREW")
                continue
            }

            // Corruption may cost one line, but the content must be largely preserved.
            let promptRatio = baseline.humanPrompts.isEmpty
                ? 1.0
                : Double(parsed.humanPrompts.count) / Double(baseline.humanPrompts.count)
            let status = promptRatio >= 0.9 ? "ok" : "CONTENT LOST"
            print("  \(pad(scenario.name)) → \(parsed.humanPrompts.count)/\(baseline.humanPrompts.count) prompts, "
                  + "\(parsed.assistantTexts.count) replies  [\(status)]")

            if promptRatio < 0.9 {
                failures.append("\(scenario.name): only \(Int(promptRatio * 100))% of the prompts could be read")
            }
            if parsed.sessionId.isEmpty {
                failures.append("\(scenario.name): the session identifier was lost")
            }
        }

        // One huge line: the memory guard must kick in.
        let hugeLine = "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\""
            + String(repeating: "x", count: JSONLReader.maxLineBytes + 1000) + "\"}}"
        if let parsed = parseCopy(name: "one huge line", text: hugeLine + "\n" + original, in: workDirectory) {
            print("  \(pad("one huge line")) → \(parsed.humanPrompts.count) prompts  "
                  + "[limit \(JSONLReader.maxLineBytes / 1024 / 1024) MB]")
            if parsed.humanPrompts.count < baseline.humanPrompts.count {
                failures.append("the huge line cost us the remaining content")
            }
        } else {
            failures.append("one huge line broke parsing")
        }

        // The head+tail path against a line longer than its window, at both ends. This used to
        // return nothing at all — no newline in the window meant no complete line — so the head
        // lost the `cwd` and the first prompt and the tail lost the title, in silence. Exercised on
        // a real transcript with a small window, which is the same shape as a huge pasted prompt in
        // a file big enough to take this path.
        let padded = "{\"type\":\"user\",\"promptSource\":\"typed\",\"uuid\":\"pad-1\","
            + "\"message\":{\"role\":\"user\",\"content\":\""
            + String(repeating: "y", count: 60_000) + "\"}}"

        for (name, text) in [
            ("over-long first line", padded + "\n" + original),
            ("over-long last line", original + "\n" + padded),
        ] {
            let url = workDirectory.appendingPathComponent("window-\(name.hashValue).jsonl")
            try? text.write(to: url, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: url) }

            // A window far smaller than the padded line, so it cannot contain a boundary.
            guard let parsed = try? TranscriptParser.quickScan(url: url, headBytes: 2_048, tailBytes: 2_048) else {
                failures.append("\(name): the head+tail read threw")
                continue
            }
            print("  \(pad(name)) → \(parsed.humanPrompts.count) prompts"
                  + ", title \(parsed.customTitle ?? parsed.aiTitle ?? "—")"
                  + ", cwd \(parsed.cwd == nil ? "LOST" : "kept")")
            if parsed.humanPrompts.isEmpty && parsed.cwd == nil {
                failures.append("\(name): the window returned nothing usable")
            }
        }

        // A file with no read permission: the error must be caught and reported, not crash.
        let unreadable = workDirectory.appendingPathComponent("unreadable.jsonl")
        try? original.write(to: unreadable, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
        let unreadableResult = (try? TranscriptParser.parse(url: unreadable)) != nil
        print("  \(pad("no read permission")) → \(unreadableResult ? "read anyway (may be root)" : "error caught, no crash")")
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable.path)

        // A file deleted before parsing.
        let vanishing = workDirectory.appendingPathComponent("vanished.jsonl")
        try? original.write(to: vanishing, atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: vanishing)
        let vanishedHandled = (try? TranscriptParser.parse(url: vanishing)) == nil
        print("  \(pad("file deleted")) → \(vanishedHandled ? "error caught" : "PASSED SILENTLY")")
        if !vanishedHandled { failures.append("a deleted file must throw") }

        return failures
    }

    private static func insert(_ line: String, into lines: [String], at index: Int) -> String {
        var copy = lines
        copy.insert(line, at: min(index, copy.count))
        return copy.joined(separator: "\n")
    }

    private static func parseCopy(
        name: String = "copy",
        named: String? = nil,
        text: String,
        in directory: URL
    ) -> ParsedTranscript? {
        let projectDirectory = directory.appendingPathComponent("-tmp-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)
        let url = projectDirectory.appendingPathComponent("11111111-2222-3333-4444-555555555555.jsonl")
        guard (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil else { return nil }
        return try? TranscriptParser.parse(url: url, options: .detail)
    }

    // MARK: - Incomplete directory layouts

    private static func checkMissingClaudeDirectory(workDirectory: URL) -> [String] {
        print("")
        print("=== WITH NO ~/.claude ===")
        var failures: [String] = []

        let missing = ClaudePaths(root: workDirectory.appendingPathComponent("does-not-exist", isDirectory: true))
        print("rootExists          : \(missing.rootExists)")
        print("projectDirectories  : \(missing.projectDirectories().count)")
        print("allTranscripts      : \(missing.allTranscripts().count)")
        print("history             : \(HistoryIndex.load(url: missing.historyFile).count) sessions")
        print("live                : \(LiveSessions.load(paths: missing).count)")

        let index = SessionIndexBuilder.build(paths: missing, cache: nil)
        print("index               : \(index.sessions.count) sessions, \(index.failedTranscripts.count) errors")

        if missing.rootExists { failures.append("a non-existent root reported as existing") }
        if !index.sessions.isEmpty { failures.append("sessions were produced from an empty root") }
        if !index.failedTranscripts.isEmpty { failures.append("errors were reported for an empty root") }

        return failures
    }

    private static func checkPartialDirectoryLayouts(workDirectory: URL) -> [String] {
        print("")
        print("=== INCOMPLETE DIRECTORY LAYOUTS ===")
        var failures: [String] = []

        struct Layout {
            let name: String
            let build: (URL) -> Void
        }

        let layouts: [Layout] = [
            Layout(name: "root exists, no projects") { root in
                try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            },
            Layout(name: "projects exists, empty") { root in
                try? FileManager.default.createDirectory(
                    at: root.appendingPathComponent("projects"), withIntermediateDirectories: true
                )
            },
            Layout(name: "project folder, no jsonl") { root in
                try? FileManager.default.createDirectory(
                    at: root.appendingPathComponent("projects/-tmp-empty/memory"),
                    withIntermediateDirectories: true
                )
            },
            Layout(name: "empty jsonl file") { root in
                let directory = root.appendingPathComponent("projects/-tmp-emptyfile")
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? "".write(
                    to: directory.appendingPathComponent("aaaaaaaa-1111-2222-3333-444444444444.jsonl"),
                    atomically: true, encoding: .utf8
                )
            },
            Layout(name: "corrupt history, sound projects") { root in
                let directory = root.appendingPathComponent("projects/-tmp-proje")
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let line = #"{"type":"user","promptSource":"typed","uuid":"u1","message":{"role":"user","content":"a question"}}"#
                try? (line + "\n").write(
                    to: directory.appendingPathComponent("bbbbbbbb-1111-2222-3333-444444444444.jsonl"),
                    atomically: true, encoding: .utf8
                )
                try? "this is not JSON\n[[[\n".write(
                    to: root.appendingPathComponent("history.jsonl"), atomically: true, encoding: .utf8
                )
            },
        ]

        for layout in layouts {
            let root = workDirectory.appendingPathComponent("layout-\(UUID().uuidString)", isDirectory: true)
            layout.build(root)

            let paths = ClaudePaths(root: root)
            let index = SessionIndexBuilder.build(paths: paths, cache: nil)
            print("  \(pad(layout.name, to: 34)) → \(index.sessions.count) sessions, "
                  + "\(index.failedTranscripts.count) errors, \(index.projectDirectoryCount) project folders")

            if !index.failedTranscripts.isEmpty {
                failures.append("\(layout.name): unexpected error — \(index.failedTranscripts.map(\.error))")
            }
        }

        // The last layout must yield one session: a corrupt history must not block a sound
        // transcript.
        let root = workDirectory.appendingPathComponent("layout-final", isDirectory: true)
        layouts.last!.build(root)
        let index = SessionIndexBuilder.build(paths: ClaudePaths(root: root), cache: nil)
        if index.sessions.count != 1 {
            failures.append("a corrupt history blocked a sound transcript (\(index.sessions.count) sessions)")
        }

        // An empty file must not produce a row in the list.
        let emptyRoot = workDirectory.appendingPathComponent("layout-empty", isDirectory: true)
        layouts[3].build(emptyRoot)
        let emptyIndex = SessionIndexBuilder.build(paths: ClaudePaths(root: emptyRoot), cache: nil)
        if !emptyIndex.sessions.isEmpty {
            failures.append("an empty jsonl file produced \(emptyIndex.sessions.count) rows, expected none")
        }

        return failures
    }

    // MARK: - Watcher

    private static func checkWatcherFiltering() -> [String] {
        print("")
        print("=== WATCHER PATH FILTER ===")
        var failures: [String] = []

        let relevant = [
            "/Users/x/.claude/history.jsonl",
            "/Users/x/.claude/projects/-tmp-p/aaa.jsonl",
            "/Users/x/.claude/projects/-tmp-p/aaa/subagents/agent-1.jsonl",
            "/Users/x/.claude/sessions/1234.json",
            "/Users/x/.claude/projects",
        ]
        let irrelevant = [
            "/Users/x/.claude/telemetry/1p_failed_events.json",
            "/Users/x/.claude/shell-snapshots/snapshot-zsh-1.sh",
            "/Users/x/.claude/paste-cache/abc",
            "/Users/x/.claude/settings.json",
            "/Users/x/.claude/file-history/abc/1.bak",
        ]

        for path in relevant where !FolderWatcher.isRelevant(path) {
            failures.append("should have been considered relevant: \(path)")
        }
        for path in irrelevant where FolderWatcher.isRelevant(path) {
            failures.append("should have been considered irrelevant: \(path)")
        }
        print("relevant  : \(relevant.filter(FolderWatcher.isRelevant).count)/\(relevant.count)")
        print("irrelevant: \(irrelevant.filter { !FolderWatcher.isRelevant($0) }.count)/\(irrelevant.count)")
        print("(telemetry, shell-snapshots and paste-cache change often but do not affect the list)")

        return failures
    }

    /// An active session writes continuously; the watcher must still update in that case,
    /// without drowning the refresh.
    private static func checkWatcherThrottle() -> [String] {
        print("")
        print("=== WATCHER THROTTLE (continuous writes) ===")
        var failures: [String] = []

        let lock = NSLock()
        var fires = 0
        let watcher = FolderWatcher(
            root: URL(fileURLWithPath: "/tmp"),
            minimumInterval: 0.3,
            onChange: {
                lock.lock(); fires += 1; lock.unlock()
            }
        )

        // One event every 20 ms for a second — the write cadence of an active session.
        let deadline = Date().addingTimeInterval(1.0)
        var events = 0
        while Date() < deadline {
            watcher.simulateEventsForTesting(paths: ["/tmp/.claude/projects/-p/a.jsonl"])
            events += 1
            usleep(20_000)
        }
        // Wait for the last scheduled fire to run.
        usleep(400_000)

        lock.lock()
        let fireCount = fires
        lock.unlock()

        print("events    : \(events)")
        print("refreshes : \(fireCount)  (~4 expected at a 0.3 s interval)")

        if fireCount == 0 {
            failures.append("no refresh happened under continuous writes — the trailing-debounce trap")
        }
        if fireCount > events / 2 {
            failures.append("the refresh was not throttled: \(fireCount) refreshes / \(events) events")
        }

        return failures
    }

    // MARK: - Formatting

    private static func pad(_ text: String, to width: Int = 24) -> String {
        let padding = max(0, width - text.count)
        return text + String(repeating: " ", count: padding)
    }
}
