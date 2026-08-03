import Foundation

/// A Claude Code session that is running right now.
///
/// Source: `~/.claude/sessions/<pid>.json`. Measured fields: `pid`, `procStart`, `sessionId`,
/// `cwd`, `startedAt` (epoch ms), `statusUpdatedAt`, `updatedAt`, `version`, `kind`, `entrypoint`,
/// `name`, `nameSource`, `status`, `peerProtocol`.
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
    /// A file can be left behind when a process crashes, so every record is checked against the
    /// process it claims. `kill(pid, 0)` alone is **not** enough: it only asks whether *some*
    /// process holds that pid, and macOS recycles pids, so a stale file whose number has been
    /// reused by anything at all would light up a green dot on a session that ended long ago.
    ///
    /// Claude Code records `procStart` — its own process's start time — which makes the record
    /// verifiable: a recycled pid belongs to a process that started at a different moment.
    static func load(paths: ClaudePaths, now: Date = Date()) -> [String: LiveSessionInfo] {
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
            guard processMatches(recordedStart: object["procStart"] as? String,
                                actualStart: startTime(of: pid))
            else { continue }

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

    /// When the process holding this pid actually started, from `sysctl`.
    ///
    /// `nil` when it cannot be read — another user's process, or the pid is gone. That is treated
    /// as "cannot tell" rather than "stale", so the check never removes a session it merely failed
    /// to inspect.
    static func startTime(of pid: pid_t) -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }

        let started = info.kp_proc.p_starttime
        guard started.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(started.tv_sec) + Double(started.tv_usec) / 1_000_000)
    }

    /// The seconds either side of `procStart` that still count as the same process. `procStart` has
    /// one-second granularity, so a small window is required rather than optional.
    static let startTimeTolerance: TimeInterval = 2

    /// Does the process holding the pid look like the one the file was written for?
    ///
    /// Absent or unparseable information means the check cannot be made, and an unverifiable
    /// record is kept: older Claude Code versions may not write `procStart` at all, and dropping
    /// every session on a machine running one of those would be a far worse bug than the one this
    /// guards against.
    static func processMatches(recordedStart: String?, actualStart: Date?) -> Bool {
        guard let recordedStart, let actualStart else { return true }
        let candidates = parseProcessStart(recordedStart)
        guard !candidates.isEmpty else { return true }
        return candidates.contains { abs($0.timeIntervalSince(actualStart)) <= startTimeTolerance }
    }

    /// Reads `procStart`, which is in `ps -o lstart` format: `"Mon Aug  3 11:47:14 2026"`.
    ///
    /// Measured on this machine it is **UTC** while `ps` prints local time, but nothing documents
    /// that, so both readings are returned and either may match. A recycled pid matches neither.
    static func parseProcessStart(_ text: String) -> [Date] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }

        return [TimeZone(identifier: "UTC"), TimeZone.current].compactMap { zone -> Date? in
            guard let zone else { return nil }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = zone
            // `ps` pads the day of month, which this format string tolerates.
            formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
            return formatter.date(from: trimmed)
        }
    }
}
