import AppKit
import UniformTypeIdentifiers

/// Opens a session in a terminal window, with its resume command already running.
///
/// macOS has no "run this command in Terminal" API, so the command is written to a small
/// executable `.command` file. **How that file reaches the terminal decides whether the user gets
/// a permission dialog**, and there are two routes:
///
/// - **As a document** — `NSWorkspace.open(script)`, exactly what double-clicking it in Finder
///   does. Terminal.app runs it silently, from a login shell, in 0.8 s.
/// - **As a program** — launch the terminal with the script as its command. Ghostty asks
///   *"Allow Ghostty to execute …?"* every single time it is handed a script as a document, and
///   has no setting to turn that off; given the script as a program instead, it just runs it.
///
/// So the route is chosen per terminal. Only Ghostty is on the program list, because it is the
/// only one measured to need it — see `programRouteTerminals`.
///
/// The obvious alternative, `tell application "Terminal" to do script …`, is deliberately not
/// used: sending Apple Events needs Automation consent, which means a TCC prompt keyed to the
/// app's code signature. This project is ad-hoc signed and the signature changes on every build,
/// so that prompt would come back every time — and a stuck TCC prompt has already cost this
/// project an eight-minute hang once.
///
/// The script runs under `zsh -il`, so `.zprofile` and `.zshrc` are read and `claude` is found
/// without Chatbrain having to locate the binary — see `script(running:describedAs:note:)`.
struct TerminalLauncher {
    enum Failure: Error, Equatable {
        /// The session id would land unquoted in the script, and it holds characters a shell
        /// would interpret. No real id does; this is a wall, not a workaround.
        case unsafeSessionId(String)
        /// Starting a new session needs a directory to start it in.
        case directoryMissing(String)
        case couldNotWriteScript(String)
        /// LaunchServices refused the file — no application is registered for `.command`.
        case couldNotOpen(String)

        var message: String {
            switch self {
            case .unsafeSessionId:
                return "This session's id can't be used in a shell command."
            case .directoryMissing:
                return "That project folder no longer exists."
            case .couldNotWriteScript(let reason):
                return "Couldn't write the launch script: \(reason)"
            case .couldNotOpen:
                return "No app is set up to open .command files."
            }
        }
    }

    /// How the script gets to the terminal.
    enum LaunchRequest: Equatable {
        /// Hand the script to LaunchServices as a document, for the app registered for
        /// `.command`.
        case openDocument(URL)
        /// Launch the terminal and give it the script as the command to run.
        case runProgram(app: URL, arguments: [String])
    }

    /// Where the scripts are written.
    let directory: URL
    /// Performs the launch. Injected so tests exercise the real script writing, and can assert the
    /// exact request, without a terminal window appearing.
    let perform: (LaunchRequest) -> Bool

    static let shared = TerminalLauncher()

    /// `~/Library/Application Support/Chatbrain/launch/`.
    ///
    /// **Not** `NSTemporaryDirectory()`, which is where these scripts used to go. The terminal
    /// window's title and working directory showed the opaque per-user temporary path,
    /// which tells the user nothing and reads as though the app opened the wrong place. A stable,
    /// app-owned folder is also easier to reason about: `removeStaleScripts()` owns everything in
    /// it and nothing else writes there.
    ///
    /// It does **not** avoid a permission dialog. Ghostty asks *"Allow Ghostty to execute …?"* for a
    /// script handed to it as a document wherever that script lives; that is what the program route
    /// in `launchRequest(script:terminal:)` is for.
    static func defaultDirectory() -> URL {
        // Shares the app's support folder with the cache, so there is one place to delete.
        SessionCache.defaultDirectory().appendingPathComponent("launch", isDirectory: true)
    }

    /// `rwx------`. The script is executed by a terminal running as **this** user, so the group
    /// and other bits buy nothing — and every script names a project folder the user is working
    /// in. On a shared Mac `0o755` handed that list of paths to every other local account.
    ///
    /// This is defence in depth rather than a fix for a live hole: the enclosing
    /// `~/Library/Application Support` is already `0o700` on a stock macOS, and the folder was
    /// never group-writable, so no other account could swap a script out. Only reading was open.
    static let scriptPermissions = 0o700
    /// Same reasoning for the folder itself — the file names alone leak session ids and paths.
    static let directoryPermissions = 0o700

    init(
        directory: URL = TerminalLauncher.defaultDirectory(),
        perform: @escaping (LaunchRequest) -> Bool = TerminalLauncher.performWithLaunchServices
    ) {
        self.directory = directory
        self.perform = perform
    }

    /// Terminals that must be given the script as a **program** rather than as a document.
    ///
    /// Ghostty is here because handing it a `.command` as a document makes it ask *"Allow Ghostty
    /// to execute …?"* on every launch, with no setting to disable it. Given the same script as its
    /// command it runs without asking.
    ///
    /// Everything else stays on the document route, which is the one macOS is built around.
    /// Entries are added only after measuring, not from documentation.
    static let programRouteTerminals: Set<String> = ["com.mitchellh.ghostty"]

    /// Which route this script takes.
    ///
    /// `arguments` is `["-e", <path>]`: Ghostty's `-e` takes **one** program. Passing a command
    /// with its own arguments (`-e /bin/sh -c "…"`) opens a window showing a launch error, which
    /// is why the script — a single executable file — is what gets passed.
    static func launchRequest(script: URL, terminal: TerminalApp?) -> LaunchRequest {
        guard let terminal,
              let identifier = terminal.bundleIdentifier,
              programRouteTerminals.contains(identifier)
        else { return .openDocument(script) }
        return .runProgram(app: terminal.url, arguments: ["-e", script.path])
    }

    /// The terminal registered for `.command` files.
    struct TerminalApp: Equatable {
        let url: URL
        let bundleIdentifier: String?

        var displayName: String { TerminalLauncher.displayName(ofApplicationAt: url) }
    }

    /// Resolved once: the handler does not change while the app runs, and the lookup is measured at
    /// 0.069 ms, which is 10 ms across a full list render.
    static let resolvedTerminal: TerminalApp? = {
        guard let type = UTType("com.apple.terminal.shell-script"),
              let url = NSWorkspace.shared.urlForApplication(toOpen: type)
        else { return nil }
        return TerminalApp(url: url, bundleIdentifier: Bundle(url: url)?.bundleIdentifier)
    }()

    /// The real launch.
    ///
    /// The program route goes through `/usr/bin/open -na`, which is the invocation Ghostty's own
    /// `--help` documents for passing arguments on macOS, and unlike
    /// `NSWorkspace.openApplication` it reports its outcome synchronously.
    static func performWithLaunchServices(_ request: LaunchRequest) -> Bool {
        switch request {
        case .openDocument(let url):
            return NSWorkspace.shared.open(url)

        case .runProgram(let app, let arguments):
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-na", app.path, "--args"] + arguments
            do {
                try process.run()
                process.waitUntilExit()
                return process.terminationStatus == 0
            } catch {
                return false
            }
        }
    }

    // MARK: - Launching

    /// Resumes an existing session. Returns the script's location.
    @discardableResult
    func launch(_ session: SessionSummary) throws -> URL {
        guard Self.isShellSafe(sessionId: session.id) else {
            throw Failure.unsafeSessionId(session.id)
        }
        return try write(
            script: Self.script(for: session),
            named: Self.scriptName(for: session)
        )
    }

    /// Starts a **new** session in a directory — `claude` with no `--resume`.
    ///
    /// The directory is checked here rather than trusted: without it a deleted folder would fail
    /// the `cd` and drop the user into a shell in their home directory, which looks like the app
    /// opened the wrong project rather than like an error.
    @discardableResult
    func launchNewSession(in path: String) throws -> URL {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else { throw Failure.directoryMissing(path) }

        return try write(
            script: Self.script(newSessionIn: path),
            named: Self.newSessionScriptName(for: path)
        )
    }

    private func write(script: String, named name: String) throws -> URL {
        removeStaleScripts()

        let url = directory.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: Self.directoryPermissions]
            )
            // `createDirectory` only applies attributes to a directory it creates, so a folder left
            // by an earlier version keeps its old, laxer mode until it is set again here.
            try? FileManager.default.setAttributes(
                [.posixPermissions: Self.directoryPermissions], ofItemAtPath: directory.path
            )
            try script.write(to: url, atomically: true, encoding: .utf8)
            // Written after the file, not before: an atomic write replaces the file, which would
            // drop permissions set on an earlier one.
            try FileManager.default.setAttributes(
                [.posixPermissions: Self.scriptPermissions], ofItemAtPath: url.path
            )
        } catch {
            throw Failure.couldNotWriteScript(error.localizedDescription)
        }

        let request = Self.launchRequest(script: url, terminal: Self.resolvedTerminal)
        guard perform(request) else { throw Failure.couldNotOpen(url.path) }
        return url
    }

    /// The name of the app that will open the script — for buttons and messages.
    ///
    /// Resolved from the `.command` file type rather than hardcoded, so someone who has pointed
    /// `.command` at iTerm sees the truth. Falls back to "Terminal", the system default.
    var appName: String { Self.resolvedTerminal?.displayName ?? "Terminal" }

    /// `FileManager.displayName` honours Finder's "show all filename extensions", which would put
    /// "Open in Terminal.app" on a button. The localized name is kept, the extension is not.
    static func displayName(ofApplicationAt url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    // MARK: - The script

    /// Resuming a session.
    ///
    /// The command line is `session.resumeCommand` **verbatim**, which makes a promise worth
    /// keeping: what a double click runs is character for character what a single click copies.
    static func script(for session: SessionSummary) -> String {
        script(running: session.resumeCommand,
               describedAs: "Reopens a Claude Code session.",
               note: "Session: \(session.id)")
    }

    /// Starting a new session in a directory.
    static func script(newSessionIn path: String) -> String {
        script(running: newSessionCommand(in: path),
               describedAs: "Starts a new Claude Code session.",
               note: "Folder: \(path)")
    }

    /// The command a new session runs. Deliberately just `claude`: any flag here would be a
    /// preference the app never asked the user about.
    static func newSessionCommand(in path: String) -> String {
        "cd \(SessionSummary.shellQuoted(path)) && claude"
    }

    /// `-il` makes the script run as a login **and** interactive shell, so `.zprofile` and `.zshrc`
    /// are read before the command. Without it the script inherits whatever PATH the app itself
    /// had — and an app opened from Finder or the Dock has the bare system PATH. Claude Code's
    /// native installer puts `claude` in `~/.local/bin` and adds that folder to PATH in `.zshrc`
    /// only, so a plain `#!/bin/zsh` ends in `command not found: claude`.
    private static func script(running command: String, describedAs purpose: String, note: String) -> String {
        """
        #!/bin/zsh -il
        # Written by Chatbrain. \(purpose) Safe to delete.
        # \(singleLine(note))

        \(command)

        # Hand the window to an interactive shell when the session ends, instead of leaving a
        # dead "[Process completed]" window behind. This also keeps the error visible if the
        # command above fails.
        exec "${SHELL:-/bin/zsh}" -i
        """
    }

    /// Keeps a comment on one line. A path may legally contain a newline, which would otherwise
    /// end the comment and turn the rest of it into a command.
    private static func singleLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ")
    }

    /// A fresh file for every launch.
    ///
    /// One stable file per session would be tidier, and that is how this started. What settled it
    /// was a measurement: three launches of one identical path produced two runs, **and both ran
    /// the third launch's command**, because the terminal did not read the file until after it had
    /// been rewritten. That is a wrong-command bug, not just a lost click — clicking row A and then
    /// row B could open B twice and A never.
    ///
    /// The delay that makes it possible is real and outside the app's control: a terminal may sit
    /// on a permission dialog, or simply take seconds (measured 0.8 s for Terminal, 2.4–8.7 s for
    /// Ghostty). A unique name per launch removes the whole class of problem for the price of a few
    /// 450-byte files, which `removeStaleScripts()` sweeps within the hour.
    ///
    /// The session or folder stays in the name, so the file is recognisable on disk and the
    /// terminal's window title says something useful.
    static func scriptName(for session: SessionSummary) -> String {
        "chatbrain-resume-\(sanitizedForFilename(session.id))-\(uniqueToken()).command"
    }

    static func newSessionScriptName(for path: String) -> String {
        "chatbrain-new-\(sanitizedForFilename(path))-\(uniqueToken()).command"
    }

    private static func uniqueToken() -> String {
        String(UUID().uuidString.prefix(8)).lowercased()
    }

    /// Covers both `chatbrain-resume-…` and `chatbrain-new-…`, so housekeeping does not have to
    /// know how many kinds of script there are.
    static let scriptPrefix = "chatbrain-"

    /// The session id is interpolated into the script unquoted (it is part of `resumeCommand`),
    /// so anything a shell could act on is refused outright.
    static func isShellSafe(sessionId: String) -> Bool {
        guard !sessionId.isEmpty, sessionId.count <= 128 else { return false }
        return sessionId.allSatisfy { $0.isASCII && (($0.isLetter || $0.isNumber) || "-_.".contains($0)) }
            && !sessionId.hasPrefix("-")
    }

    /// The **tail** is kept when the value is too long: for a path that is the distinctive part,
    /// and for a UUID-shaped id nothing is dropped either way. Two values that still collide are
    /// harmless — the file's contents are rewritten before it is opened.
    private static func sanitizedForFilename(_ value: String) -> String {
        let allowed = value.map { character -> Character in
            character.isASCII && (character.isLetter || character.isNumber) ? character : "-"
        }
        return String(allowed.suffix(64))
    }

    // MARK: - Housekeeping

    /// How long a script is kept. It is only needed for the seconds between the click and
    /// Terminal reading it; an hour is generous and keeps the directory from growing forever.
    static let scriptLifetime: TimeInterval = 3600

    /// Deletes scripts left from earlier launches. Only files this launcher wrote are considered.
    func removeStaleScripts(now: Date = Date()) {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return }

        for url in entries where url.lastPathComponent.hasPrefix(Self.scriptPrefix)
            && url.pathExtension == "command" {
            // Read the timestamp with a fresh stat: `URL.resourceValues` caches, which has
            // already bitten this project once.
            guard let stamp = FileStamp.read(url.path) else { continue }
            if now.timeIntervalSince(stamp.modified) > Self.scriptLifetime {
                try? manager.removeItem(at: url)
            }
        }
    }
}
