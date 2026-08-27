import AppKit
import Foundation
import UniformTypeIdentifiers

/// `--termtest`: verifies the double-click path — the row click routing, the generated launch
/// script, and that LaunchServices really hands a `.command` file to a terminal that runs it.
///
/// What it deliberately does **not** do is start a real Claude Code session. Instead:
/// - every session's generated script is checked with `zsh -n`, which parses without executing,
///   so quoting bugs (paths with spaces, apostrophes) are caught for the whole corpus;
/// - the LaunchServices → terminal → script hop is proven with a throwaway script that writes a
///   marker file and exits.
///
/// One terminal window will open and close on its own — that window *is* the proof.
@MainActor
enum TerminalTest {
    static func run() {
        Task { @MainActor in
            await measure()
        }
    }

    private static func measure() async {
        var failures: [String] = []

        let launcher = TerminalLauncher.shared
        print("=== DOUBLE CLICK → TERMINAL ===")
        print("handler for .command : \(launcher.appName)  (\(handlerPath()))")
        print("script directory     : \(launcher.directory.path)")
        print("")

        failures += checkRouting()
        failures += await checkScripts(launcher: launcher)
        failures += checkNewSessionScripts()
        failures += await checkLiveSessionsAreHeldBack()
        failures += await checkNewSessionTarget()
        failures += checkUnsafeIdsRefused(launcher: launcher)
        failures += await checkEndToEnd()

        print("")
        if failures.isEmpty {
            print("TERMTEST: PASSED")
            exit(0)
        }
        print("TERMTEST: FAILED")
        for failure in failures { print("  ! \(failure)") }
        exit(1)
    }

    private static func handlerPath() -> String {
        guard let type = UTType("com.apple.terminal.shell-script"),
              let url = NSWorkspace.shared.urlForApplication(toOpen: type)
        else { return "none registered" }
        return url.path
    }

    // MARK: - Click routing

    private static func checkRouting() -> [String] {
        var failures: [String] = []
        let expected: [(String, Int?, RowClickRouter.Action)] = [
            ("1 click ", 1, .copyResumeCommand),
            ("2 clicks", 2, .openInTerminal),
            ("3 clicks", 3, .ignore),
            ("keyboard", nil, .copyResumeCommand),
        ]

        print("click routing")
        for (label, count, want) in expected {
            let got = RowClickRouter.action(clickCount: count)
            print("  \(label) → \(got)")
            if got != want {
                failures.append("\(label) routed to \(got), expected \(want)")
            }
        }
        print("")
        return failures
    }

    // MARK: - The generated scripts

    private static func checkScripts(launcher: TerminalLauncher) async -> [String] {
        var failures: [String] = []

        let index = await Task.detached(priority: .userInitiated) {
            SessionIndexBuilder.build(paths: .default, cache: nil)
        }.value
        let sessions = index.sessions
        guard let sample = sessions.first(where: { !$0.isArchive }) ?? sessions.first else {
            return ["no session was found to build a script for"]
        }

        print("script for \(sample.shortId)  (\(sample.displayTitle))")
        let script = TerminalLauncher.script(for: sample)
        for line in script.split(separator: "\n", omittingEmptySubsequences: false) {
            print("  │ \(line)")
        }
        if !script.contains(sample.resumeCommand) {
            failures.append("the script does not run the resume command verbatim")
        }
        print("  runs exactly what a single click copies: \(script.contains(sample.resumeCommand) ? "yes" : "NO")")
        print("")

        // Write one for real (without opening it) to confirm the file lands executable.
        let silent = TerminalLauncher(directory: launcher.directory) { _ in true }
        do {
            let url = try silent.launch(sample)
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let mode = (attributes[.posixPermissions] as? NSNumber)?.int16Value ?? 0
            let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
            print(String(format: "written: %@  mode %o  %d bytes", url.lastPathComponent, mode, size))
            if mode != TerminalLauncher.scriptPermissions {
                failures.append(String(
                    format: "the script is mode %o, a terminal needs %o and nothing wider",
                    mode, TerminalLauncher.scriptPermissions
                ))
            }
            try? FileManager.default.removeItem(at: url)
        } catch {
            failures.append("could not write the script: \(error)")
        }

        // Syntax-check every session's script. This is where a quoting bug would surface. The
        // real corpus currently holds no path with a space in it, so awkward paths are added
        // explicitly rather than being left untested.
        let checked = sessions + Self.awkwardPaths.map { Self.syntheticSession(projectPath: $0) }

        var invalid: [String] = []
        for session in checked {
            guard TerminalLauncher.isShellSafe(sessionId: session.id) else {
                invalid.append("\(session.shortId): id refused")
                continue
            }
            if let error = syntaxError(in: TerminalLauncher.script(for: session)) {
                invalid.append("\(session.shortId): \(error)")
            }
        }
        print("zsh -n over \(checked.count) generated scripts "
              + "(\(sessions.count) real + \(Self.awkwardPaths.count) awkward paths): "
              + "\(checked.count - invalid.count) valid, \(invalid.count) rejected")
        for problem in invalid.prefix(5) { print("  ! \(problem)") }
        failures += invalid.map { "invalid script — \($0)" }

        // A syntax check cannot tell a quoted path from an executed one, so the command line is
        // also run against stubbed `cd` and `claude` to see the argv the shell actually builds.
        print("")
        print("argv the shell builds (cd and claude stubbed out, nothing real runs)")
        for path in Self.awkwardPaths {
            let session = Self.syntheticSession(projectPath: path)
            let shown = Self.printable(path)
            switch actualArguments(of: session.resumeCommand) {
            case .success(let lines):
                // The argument **count** is the property that matters: one for cd, two for
                // claude. Comparing only the text cannot tell "one argument containing a space"
                // from "two arguments".
                let expected = ["CD|1|\(Self.escapedForHarness(path))", "CLAUDE|2|--resume \(session.id)"]
                let ok = lines == expected
                print("  \(ok ? "ok " : "!! ") \(shown)")
                if !ok {
                    print("        got     : \(lines)")
                    print("        expected: \(expected)")
                    failures.append("the shell mangled \(shown): \(lines)")
                }
            case .failure(let reason):
                print("  !!  \(shown) — \(reason)")
                failures.append("could not check \(shown): \(reason)")
            }
        }
        print("")
        return failures
    }

    /// Paths a shell would trip over. `Application Support` is a real Claude Code project location
    /// (CodexBar's probe lives there); the rest are the characters that break naive quoting. A
    /// newline is legal in a path and is the one that can escape a `#` comment line.
    private static let awkwardPaths = [
        "/Users/x/Library/Application Support/CodexBar/ClaudeProbe",
        "/Users/x/Desktop/it's here",
        "/Users/x/Desktop/a b; echo pwned",
        "/Users/x/Desktop/$(whoami)",
        "/Users/x/Desktop/şğüöçı Türkçe",
        "/Users/x/Desktop/two\nlines",
    ]

    /// A newline would otherwise break this diagnostic's own output into two rows.
    private static func printable(_ path: String) -> String {
        path.replacingOccurrences(of: "\n", with: "\\n")
    }

    /// What the shell stub prints for a value: newlines become a marker, so one argument holding a
    /// newline stays one line of output.
    private static func escapedForHarness(_ path: String) -> String {
        path.replacingOccurrences(of: "\n", with: "<LF>")
    }

    /// How the launcher writes a path into a `#` comment: on one line.
    private static func flattened(_ path: String) -> String {
        path.components(separatedBy: .newlines).joined(separator: " ")
    }

    private static func syntheticSession(projectPath: String) -> SessionSummary {
        SessionSummary(
            id: "11111111-2222-3333-4444-555555555555",
            projectPath: projectPath,
            projectLabel: "synthetic",
            transcriptURL: nil,
            title: "synthetic",
            titleSource: .none,
            firstPrompt: nil,
            lastPrompt: nil,
            awaySummary: nil,
            promptCount: 0,
            assistantTextCount: 0,
            totalDurationMs: 0,
            gitBranch: nil,
            claudeVersions: [],
            startedAt: nil,
            endedAt: nil,
            isArchive: true,
            isPartialScan: false,
            live: nil
        )
    }

    /// Runs the command line with `cd` and `claude` replaced by stubs that print their arguments.
    ///
    /// Nothing real is executed, but the shell does all of its own word splitting and expansion —
    /// which is the only way to see whether a path arrives as one argument and whether anything
    /// embedded in it would have run.
    private enum ArgumentCheck {
        case success([String])
        case failure(String)
    }

    private static func actualArguments(of command: String) -> ArgumentCheck {
        // `$#` is printed because the argument count is the real question. Newlines inside an
        // argument are replaced so that one argument always produces exactly one line — without
        // that, a path containing a newline is indistinguishable from two arguments.
        let harness = """
            cd() { print -r -- "CD|$#|${1//$'\\n'/<LF>}"; return 0 }
            claude() { print -r -- "CLAUDE|$#|${*//$'\\n'/<LF>}"; return 0 }
            \(command)
            """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", "-c", harness]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(data: data, encoding: .utf8) ?? ""
            return .success(text.split(separator: "\n").map(String.init))
        } catch {
            return .failure("could not run zsh: \(error)")
        }
    }

    /// Parses the script with `zsh -n`: syntax only, nothing is executed.
    private static func syntaxError(in script: String) -> String? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-syntax-\(UUID().uuidString).zsh")
        defer { try? FileManager.default.removeItem(at: url) }
        guard (try? script.write(to: url, atomically: true, encoding: .utf8)) != nil else {
            return "could not write the file to check"
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-n", url.path]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = Pipe()
        do {
            try process.run()
            let data = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus != 0 else { return nil }
            return String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(process.terminationStatus)"
        } catch {
            return "could not run zsh: \(error)"
        }
    }

    // MARK: - Starting a new session

    /// The "new chat" script, put through the same two checks as the resume script: `zsh -n` for
    /// syntax and stubbed builtins for the argv the shell really produces.
    private static func checkNewSessionScripts() -> [String] {
        var failures: [String] = []
        print("new-session script (no --resume)")

        let sample = FileManager.default.homeDirectoryForCurrentUser.path
        for line in TerminalLauncher.script(newSessionIn: sample).split(separator: "\n", omittingEmptySubsequences: false) {
            print("  │ \(line)")
        }

        for path in Self.awkwardPaths {
            let command = TerminalLauncher.newSessionCommand(in: path)
            let script = TerminalLauncher.script(newSessionIn: path)

            var problems: [String] = []
            if let error = syntaxError(in: script) { problems.append("zsh -n: \(error)") }

            // A newline in the path must not end the comment line and leave the rest of it
            // standing as a command. Checked on the header — the lines before the first blank —
            // because the command line itself legitimately spans two lines when the quoted path
            // contains a newline, and `zsh -n` would happily parse a leaked fragment as a command.
            let header = script
                .split(separator: "\n", omittingEmptySubsequences: false)
                .prefix { !$0.isEmpty }
            if let leaked = header.first(where: { !$0.hasPrefix("#") }) {
                problems.append("the header line \"\(leaked)\" is not a comment — a newline escaped")
            }
            if !header.contains(where: { $0.contains(Self.flattened(path)) }) {
                problems.append("the folder is not named in the header comment")
            }
            switch actualArguments(of: command) {
            case .success(let lines):
                // `claude` with no arguments at all: a new session, not a resumed one.
                let expected = ["CD|1|\(Self.escapedForHarness(path))", "CLAUDE|0|"]
                if lines != expected {
                    problems.append("argv was \(lines), expected \(expected)")
                }
            case .failure(let reason):
                problems.append(reason)
            }

            let shown = Self.printable(path)
            print("  \(problems.isEmpty ? "ok " : "!! ") \(shown)")
            for problem in problems { print("        \(problem)") }
            failures += problems.map { "new-session script for \(shown): \($0)" }
        }
        print("")
        return failures
    }

    /// What the button would offer for each project on this machine, through the real store.
    private static func checkNewSessionTarget() async -> [String] {
        let store = SessionStore(paths: .default, cache: nil)
        store.loadIfNeeded()
        await store.waitForLoadForTesting()
        defer { store.stopWatching() }

        var failures: [String] = []

        print("new chat button, per project")
        if store.newSessionTarget != nil {
            failures.append("the button appeared with no project selected")
            print("  !! offered a folder with no project selected")
        } else {
            print("  ok  hidden while no project is selected")
        }

        for option in store.projectOptions.prefix(8) {
            store.projectFilter = option.label
            guard let target = store.newSessionTarget else {
                failures.append("no target for the selected project \(option.label)")
                print("  !! \(option.label): nothing offered")
                continue
            }
            if target.projectLabel != option.label {
                failures.append("\(option.label): the target names \(target.projectLabel)")
            }
            let state: String
            if let first = target.directories.first {
                state = target.directories.count == 1
                    ? "→ \(first)"
                    : "→ \(target.directories.count) folders, first \(first)"
            } else {
                state = target.hasMissingDirectory ? "(folder is gone — disabled)" : "(folder unknown — disabled)"
            }
            print("  ok  \(option.label)  \(state)")

            // Every offered folder has to exist, otherwise the button would open a terminal in
            // the wrong place.
            for directory in target.directories {
                var isDirectory: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory)
                if !exists || !isDirectory.boolValue {
                    failures.append("\(option.label): offered \(directory), which is not a folder")
                }
            }
        }
        store.projectFilter = nil
        print("")
        return failures
    }

    // MARK: - Live sessions

    /// Runs the real store against the real `~/.claude` to confirm a session that is running right
    /// now is held back, and that the `⋯` menu's path still gets through.
    ///
    /// Nothing is launched: the store is given a launcher that only records the request.
    private static func checkLiveSessionsAreHeldBack() async -> [String] {
        var launched: [TerminalLauncher.LaunchRequest] = []
        let recording = TerminalLauncher(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-termtest-\(getpid())", isDirectory: true)) { request in
            launched.append(request)
            return true
        }
        defer { try? FileManager.default.removeItem(at: recording.directory) }

        let store = SessionStore(paths: .default, cache: nil, terminal: recording)
        store.loadIfNeeded()
        await store.waitForLoadForTesting()
        defer { store.stopWatching() }

        print("live sessions on this machine: \(store.liveSessions.count)")
        guard let live = store.liveSessions.first else {
            print("  (none running, so the double-click guard could not be exercised)")
            return []
        }
        print("  \(live.shortId)  \(live.displayTitle)  [\(live.live?.status ?? "?")]")

        var failures: [String] = []

        store.rowClicked(live.id, clickCount: 2)
        let warned = store.notice(for: live.id) == .sessionAlreadyOpen(isBusy: live.live?.isBusy ?? false)
        print("  double click → launched: \(launched.count), warned: \(warned ? "yes" : "NO")")
        if !launched.isEmpty {
            failures.append("a double click resumed a live session instead of warning")
        }
        if !warned {
            failures.append("a double click on a live session did not warn")
        }

        store.openInTerminal(for: live.id, force: true)
        print("  ⋯ › second window → launched: \(launched.count)")
        if launched.count != 1 {
            failures.append("the deliberate path did not open a live session")
        }

        // And a finished session is not held back.
        if let finished = store.allSessions.first(where: { !$0.isLive }) {
            let before = launched.count
            store.rowClicked(finished.id, clickCount: 2)
            print("  double click on a finished session → launched: \(launched.count - before)")
            if launched.count != before + 1 {
                failures.append("a finished session was held back as though it were live")
            }
        }
        print("")
        return failures
    }

    // MARK: - Unsafe ids

    private static func checkUnsafeIdsRefused(launcher: TerminalLauncher) -> [String] {
        let candidates = ["", "abc; rm -rf /", "abc$(whoami)", "abc`id`", "abc def", "-rf"]
        let refused = candidates.filter { !TerminalLauncher.isShellSafe(sessionId: $0) }.count
        print("unsafe ids refused: \(refused)/\(candidates.count)")
        return refused == candidates.count ? [] : ["an unsafe session id would have reached the shell"]
    }

    // MARK: - LaunchServices → terminal → script

    /// How long one attempt waits for the terminal to run the script.
    private static let markerTimeout: TimeInterval = 25

    /// Proves the hop that cannot be unit tested: handing a file we wrote to LaunchServices and
    /// having a terminal actually execute it. The payload writes a marker and exits, so nothing
    /// of consequence runs.
    private static func checkEndToEnd() async -> [String] {
        let directory = TerminalLauncher.shared.directory
        let marker = directory.appendingPathComponent("termtest-marker-\(getpid()).txt")
        // Unique per run, for the same reason the real scripts are: a terminal may not read the
        // file until seconds after the launch, by which time a stable name would have been
        // rewritten by the next run.
        let script = directory
            .appendingPathComponent("chatbrain-resume-termtest-probe-\(getpid()).command")

        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: TerminalLauncher.directoryPermissions]
        )
        try? FileManager.default.removeItem(at: marker)

        let body = """
            #!/bin/zsh -il
            # Chatbrain self-test. Writes one line and exits; this window closes itself.
            echo "Chatbrain --termtest: a terminal ran this script."
            { echo "ran"; echo "pwd=$PWD"; echo "claude=$(command -v claude || echo NOTFOUND)"; } \
            > '\(marker.path)'
            exit 0
            """
        do {
            try body.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: TerminalLauncher.scriptPermissions], ofItemAtPath: script.path
            )
        } catch {
            return ["could not write the probe script: \(error)"]
        }

        // Goes through the app's own routing rather than calling NSWorkspace directly, so this
        // measures the route the user's terminal will actually take. Getting that wrong is what
        // produced a permission dialog on every launch.
        let request = TerminalLauncher.launchRequest(script: script, terminal: TerminalLauncher.resolvedTerminal)
        let routeName: String
        switch request {
        case .openDocument:
            routeName = "document (NSWorkspace.open)"
        case .runProgram(_, let arguments):
            routeName = "program (open -na … --args \(arguments.first ?? "") …)"
        }

        print("end-to-end: Chatbrain → \(TerminalLauncher.shared.appName) → script")
        print("  route : \(routeName)")
        print("  script: \(script.lastPathComponent)")

        defer {
            try? FileManager.default.removeItem(at: script)
            try? FileManager.default.removeItem(at: marker)
        }

        // Two attempts, because how long a terminal takes to service a launch is not the app's to
        // control and it varies a lot: measured 0.8 s for Terminal against 2.4–8.7 s for Ghostty,
        // and longer still if the terminal is waiting on a permission dialog. A retry is reported
        // rather than hidden — if this line appears, the launch path is slower than it looks.
        let clock = DispatchTime.now()
        var attempts = 0
        while attempts < 2, !FileManager.default.fileExists(atPath: marker.path) {
            attempts += 1
            if attempts > 1 {
                print("  RETRY : no marker after \(Int(Self.markerTimeout)) s, launching once more")
            }
            guard TerminalLauncher.performWithLaunchServices(request) else {
                return ["the launch was refused (\(routeName))"]
            }
            print("  opened: yes\(attempts > 1 ? " (attempt \(attempts))" : "")")

            let deadline = Date().addingTimeInterval(Self.markerTimeout)
            while !FileManager.default.fileExists(atPath: marker.path), Date() < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }

        guard let contents = try? String(contentsOf: marker, encoding: .utf8) else {
            return ["the terminal never ran the script "
                    + "(no marker after \(attempts) attempts of \(Int(Self.markerTimeout)) s)"]
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - clock.uptimeNanoseconds) / 1_000_000
        print(String(format: "  marker: appeared after %.0f ms%@ → the terminal executed it",
                     elapsed, attempts > 1 ? " over \(attempts) attempts" : ""))
        for line in contents.split(separator: "\n") {
            print("    \(line)")
        }
        // The script has to be able to find `claude`, otherwise the real thing would open a
        // terminal that immediately says "command not found".
        if contents.contains("claude=NOTFOUND") {
            return ["a script run by the terminal cannot find `claude` on PATH"]
        }
        return []
    }
}
