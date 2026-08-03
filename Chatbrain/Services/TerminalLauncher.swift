import AppKit
import UniformTypeIdentifiers

/// Opens a session in a terminal window, with its resume command already running.
///
/// macOS has no "run this command in Terminal" API, so the command is written to a small
/// executable `.command` file which is then handed to LaunchServices — exactly what
/// double-clicking a script in Finder does.
///
/// The obvious alternative, `tell application "Terminal" to do script …`, is deliberately not
/// used: sending Apple Events needs Automation consent, which means a TCC prompt keyed to the
/// app's code signature. This project is ad-hoc signed and the signature changes on every build,
/// so that prompt would come back every time — and a stuck TCC prompt has already cost this
/// project an eight-minute hang once. Opening a file needs no permission at all.
///
/// Measured on this machine: Terminal runs a `.command` file from a **login** shell (the script's
/// parent process is `-zsh`), so the script inherits a PATH that has been through `.zprofile` and
/// `.zshrc`. `claude` is therefore found without Chatbrain having to locate the binary itself.
struct TerminalLauncher {
    enum Failure: Error, Equatable {
        /// The session id would land unquoted in the script, and it holds characters a shell
        /// would interpret. No real id does; this is a wall, not a workaround.
        case unsafeSessionId(String)
        case couldNotWriteScript(String)
        /// LaunchServices refused the file — no application is registered for `.command`.
        case couldNotOpen(String)

        var message: String {
            switch self {
            case .unsafeSessionId:
                return "This session's id can't be used in a shell command."
            case .couldNotWriteScript(let reason):
                return "Couldn't write the launch script: \(reason)"
            case .couldNotOpen:
                return "No app is set up to open .command files."
            }
        }
    }

    /// Where the scripts are written. Temporary by design — the file is a courier, not a document.
    let directory: URL
    /// Hands the file to LaunchServices. Injected so tests exercise the real script writing
    /// without a terminal window appearing.
    let openFile: (URL) -> Bool

    static let shared = TerminalLauncher()

    init(
        directory: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("Chatbrain", isDirectory: true),
        openFile: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) {
        self.directory = directory
        self.openFile = openFile
    }

    // MARK: - Launching

    /// Writes the launch script and opens it. Returns the script's location.
    @discardableResult
    func launch(_ session: SessionSummary) throws -> URL {
        guard Self.isShellSafe(sessionId: session.id) else {
            throw Failure.unsafeSessionId(session.id)
        }

        removeStaleScripts()

        let url = directory.appendingPathComponent(Self.scriptName(for: session))
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Self.script(for: session).write(to: url, atomically: true, encoding: .utf8)
            // Written after the file, not before: an atomic write replaces the file, which would
            // drop permissions set on an earlier one.
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        } catch {
            throw Failure.couldNotWriteScript(error.localizedDescription)
        }

        guard openFile(url) else { throw Failure.couldNotOpen(url.path) }
        return url
    }

    /// The name of the app that will open the script — for buttons and messages.
    ///
    /// Resolved from the `.command` file type rather than hardcoded, so someone who has pointed
    /// `.command` at iTerm sees the truth. Falls back to "Terminal", the system default.
    var appName: String { Self.resolvedAppName }

    /// Resolved once. Every row's `⋯` menu names the app, and measured at 0.069 ms a lookup that
    /// is 10 ms per full list render — enough to feel while typing in the search field. The
    /// handler does not change while the app is running.
    private static let resolvedAppName: String = {
        guard let type = UTType("com.apple.terminal.shell-script"),
              let url = NSWorkspace.shared.urlForApplication(toOpen: type)
        else { return "Terminal" }
        return displayName(ofApplicationAt: url)
    }()

    /// `FileManager.displayName` honours Finder's "show all filename extensions", which would put
    /// "Open in Terminal.app" on a button. The localized name is kept, the extension is not.
    static func displayName(ofApplicationAt url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    // MARK: - The script

    /// The script contents.
    ///
    /// The command line is `session.resumeCommand` **verbatim**, which makes a promise worth
    /// keeping: what a double click runs is character for character what a single click copies.
    static func script(for session: SessionSummary) -> String {
        """
        #!/bin/zsh
        # Written by Chatbrain to reopen a Claude Code session. Safe to delete.
        # Session: \(session.id)

        \(session.resumeCommand)

        # Hand the window to an interactive shell when the session ends, instead of leaving a
        # dead "[Process completed]" window behind. This also keeps the error visible if the
        # command above fails.
        exec "${SHELL:-/bin/zsh}" -i
        """
    }

    /// One file per session, so double-clicking the same row repeatedly reuses a single script
    /// instead of littering the temporary directory.
    static func scriptName(for session: SessionSummary) -> String {
        "chatbrain-resume-\(sanitizedForFilename(session.id)).command"
    }

    static let scriptPrefix = "chatbrain-resume-"

    /// The session id is interpolated into the script unquoted (it is part of `resumeCommand`),
    /// so anything a shell could act on is refused outright.
    static func isShellSafe(sessionId: String) -> Bool {
        guard !sessionId.isEmpty, sessionId.count <= 128 else { return false }
        return sessionId.allSatisfy { $0.isASCII && (($0.isLetter || $0.isNumber) || "-_.".contains($0)) }
            && !sessionId.hasPrefix("-")
    }

    private static func sanitizedForFilename(_ id: String) -> String {
        let allowed = id.map { character -> Character in
            character.isASCII && (character.isLetter || character.isNumber) ? character : "-"
        }
        return String(allowed.prefix(64))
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
