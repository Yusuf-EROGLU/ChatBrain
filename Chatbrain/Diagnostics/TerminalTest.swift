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
        failures += await checkLiveSessionsAreHeldBack()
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
            if mode != 0o755 {
                failures.append(String(format: "the script is mode %o, a terminal needs 755", mode))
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
            switch actualArguments(of: session.resumeCommand) {
            case .success(let lines):
                let expected = ["CD|\(path)", "CLAUDE|--resume \(session.id)"]
                let ok = lines == expected
                print("  \(ok ? "ok " : "!! ") \(path)")
                if !ok {
                    print("        got: \(lines)")
                    failures.append("the shell mangled \(path): \(lines)")
                }
            case .failure(let reason):
                print("  !!  \(path) — \(reason)")
                failures.append("could not check \(path): \(reason)")
            }
        }
        print("")
        return failures
    }

    /// Paths a shell would trip over. `Application Support` is a real Claude Code project location
    /// (CodexBar's probe lives there); the rest are the characters that break naive quoting.
    private static let awkwardPaths = [
        "/Users/x/Library/Application Support/CodexBar/ClaudeProbe",
        "/Users/x/Desktop/it's here",
        "/Users/x/Desktop/a b; echo pwned",
        "/Users/x/Desktop/$(whoami)",
        "/Users/x/Desktop/şğüöçı Türkçe",
    ]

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
        let harness = """
            cd() { print -r -- "CD|$1"; return 0 }
            claude() { print -r -- "CLAUDE|$*"; return 0 }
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

    // MARK: - Live sessions

    /// Runs the real store against the real `~/.claude` to confirm a session that is running right
    /// now is held back, and that the `⋯` menu's path still gets through.
    ///
    /// Nothing is launched: the store is given a launcher whose `openFile` only records.
    private static func checkLiveSessionsAreHeldBack() async -> [String] {
        var launched: [URL] = []
        let recording = TerminalLauncher(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-termtest-\(getpid())", isDirectory: true)) { url in
            launched.append(url)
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

    /// Proves the hop that cannot be unit tested: handing a file we wrote to LaunchServices and
    /// having a terminal actually execute it. The payload writes a marker and exits, so nothing
    /// of consequence runs.
    private static func checkEndToEnd() async -> [String] {
        let directory = TerminalLauncher.shared.directory
        let marker = directory.appendingPathComponent("termtest-marker-\(getpid()).txt")
        let script = directory.appendingPathComponent("chatbrain-resume-termtest-probe.command")

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: marker)

        let body = """
            #!/bin/zsh
            # Chatbrain self-test. Writes one line and exits; this window closes itself.
            echo "Chatbrain --termtest: a terminal ran this script."
            { echo "ran"; echo "pwd=$PWD"; echo "claude=$(command -v claude || echo NOTFOUND)"; } \
            > '\(marker.path)'
            exit 0
            """
        do {
            try body.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        } catch {
            return ["could not write the probe script: \(error)"]
        }

        print("end-to-end: LaunchServices → \(TerminalLauncher.shared.appName) → script")
        print("  script: \(script.lastPathComponent)")

        let opened = NSWorkspace.shared.open(script)
        print("  opened: \(opened ? "yes" : "NO")")
        guard opened else { return ["LaunchServices refused the .command file"] }

        let clock = DispatchTime.now()
        let deadline = Date().addingTimeInterval(20)
        while !FileManager.default.fileExists(atPath: marker.path), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        defer {
            try? FileManager.default.removeItem(at: script)
            try? FileManager.default.removeItem(at: marker)
        }

        guard let contents = try? String(contentsOf: marker, encoding: .utf8) else {
            return ["the terminal never ran the script (no marker after 20 s)"]
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - clock.uptimeNanoseconds) / 1_000_000
        print(String(format: "  marker: appeared after %.0f ms → the terminal executed it", elapsed))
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
