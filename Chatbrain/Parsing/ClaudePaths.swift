import Foundation

/// Known locations under `~/.claude`.
struct ClaudePaths {
    let root: URL

    init(root: URL) {
        self.root = root
    }

    static let `default` = ClaudePaths(
        root: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude", isDirectory: true)
    )

    var projectsDirectory: URL { root.appendingPathComponent("projects", isDirectory: true) }
    var historyFile: URL { root.appendingPathComponent("history.jsonl", isDirectory: false) }
    var sessionsDirectory: URL { root.appendingPathComponent("sessions", isDirectory: true) }
    /// The user's Claude Code settings — read for `cleanupPeriodDays`, never written.
    var settingsFile: URL { root.appendingPathComponent("settings.json", isDirectory: false) }

    var rootExists: Bool {
        FileManager.default.fileExists(atPath: root.path)
    }

    /// Project folders under `projects/`. Returns empty if the folder is missing.
    func projectDirectories() -> [URL] {
        let contents = try? FileManager.default.contentsOfDirectory(
            at: projectsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        return (contents ?? []).filter { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
    }

    /// Session transcripts in a project folder — top level `*.jsonl` only.
    ///
    /// Deliberately excluded:
    /// - `<sessionId>/subagents/*.jsonl` — all `isSidechain: true`, subagent transcripts
    /// - `<sessionId>/tool-results/*.txt` — externalized large tool outputs
    /// - `memory/*.md` — not sessions, these are project memory files
    func transcripts(inProjectDirectory directory: URL) -> [URL] {
        let contents = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        )
        return (contents ?? [])
            .filter { $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Every session transcript across every project.
    func allTranscripts() -> [URL] {
        projectDirectories().flatMap { transcripts(inProjectDirectory: $0) }
    }
}

/// The relationship between a project folder name and the real filesystem path.
///
/// When Claude Code turns a `cwd` into a folder name it replaces **all** of `/`, `.` and
/// space with `-`:
///
///     /Users/ada.lovelace/Desktop/Acme-App/AcmeCore
///     → -Users-ada-lovelace-Desktop-Acme-App-AcmeCore
///
/// Note that the dot in `ada.lovelace` also became `-`, and the literal hyphen in
/// `Acme-App` stayed `-`. The encoding is therefore **lossy** and one-way — it cannot
/// be reversed.
///
/// That is why the project path always comes from the `cwd` field inside the transcript, or
/// from the `project` field in `history.jsonl`. When neither is available, the fallback is to
/// **encode the known absolute paths** and compare them against the name we are looking for:
/// since encoding is a pure string transform, that approach never touches the filesystem.
///
/// **Why the filesystem is not walked:** an earlier version resolved names by starting at `/`
/// and listing directories with `contentsOfDirectory`. That tried to list TCC-protected
/// folders such as `~/Desktop`, `~/Documents` and `~/Downloads`; in an app whose code
/// signature changed, macOS opens a consent dialog and blocks the `open()` call
/// **indefinitely** (measured: a test process hung at 0% CPU for 8 minutes). Freezing the app
/// for a cosmetic label is not an acceptable trade, and none of the nine sessions on this
/// machine needs that path anyway.
enum EncodedProjectPath {
    /// Converts an absolute path into Claude Code's folder-name form. Pure string work.
    static func encode(_ path: String) -> String {
        String(path.map { character in
            switch character {
            case "/", ".", " ": return Character("-")
            default: return character
            }
        })
    }

    /// Looks the encoded name up among known absolute paths.
    ///
    /// - Parameter knownPaths: absolute project paths coming from `history.jsonl`.
    /// - Returns: the path whose encoding matches the name exactly, otherwise `nil`.
    static func resolve(encoded: String, knownPaths: some Collection<String>) -> String? {
        knownPaths.first { encode($0) == encoded }
    }

    /// The honest label to show when resolution fails: drop the leading `-` and leave the
    /// rest as-is (better than inventing a wrong path).
    static func fallbackLabel(encoded: String) -> String {
        encoded.hasPrefix("-") ? String(encoded.dropFirst()) : encoded
    }
}
