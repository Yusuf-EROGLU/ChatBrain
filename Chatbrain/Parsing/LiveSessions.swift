import Foundation

/// A Claude Code session that is running right now.
///
/// Source: `~/.claude/sessions/<pid>.json`. Measured fields: `pid`, `sessionId`, `cwd`,
/// `startedAt` (epoch ms), `version`, `kind`, `name`, `nameSource`, `status`, `updatedAt`.
struct LiveSessionInfo {
    let pid: pid_t
    let sessionId: String
    let cwd: String?
    /// Either `"idle"` or `"busy"`.
    let status: String?
    /// The short name Claude Code derives (e.g. `chatbrain-ab`).
    let name: String?
    let startedAt: Date?
    let version: String?

    var isBusy: Bool { status == "busy" }
}

enum LiveSessions {
    /// Returns the live sessions keyed by `sessionId`.
    ///
    /// A file can be left behind when a process crashes, so every record is verified with
    /// `kill(pid, 0)`; stale files are dropped.
    static func load(paths: ClaudePaths) -> [String: LiveSessionInfo] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: paths.sessionsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        )) ?? []

        var result: [String: LiveSessionInfo] = [:]
        for file in files where file.pathExtension == "json" {
            guard
                let data = try? Data(contentsOf: file),
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let sessionId = object["sessionId"] as? String, !sessionId.isEmpty,
                let pidNumber = object["pid"] as? NSNumber
            else { continue }

            let pid = pid_t(pidNumber.int32Value)
            guard isProcessAlive(pid) else { continue }

            let startedAt = (object["startedAt"] as? NSNumber).map {
                Date(timeIntervalSince1970: $0.doubleValue / 1000)
            }
            result[sessionId] = LiveSessionInfo(
                pid: pid,
                sessionId: sessionId,
                cwd: object["cwd"] as? String,
                status: object["status"] as? String,
                name: object["name"] as? String,
                startedAt: startedAt,
                version: object["version"] as? String
            )
        }
        return result
    }

    /// `kill(pid, 0)` sends no signal; it only asks whether the process exists.
    /// `EPERM` means "exists but isn't ours", which still counts as alive.
    static func isProcessAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }
}
