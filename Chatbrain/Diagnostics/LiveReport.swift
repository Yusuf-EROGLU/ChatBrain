import Foundation

/// `--live`: prints every record in `~/.claude/sessions/` and whether it survives verification,
/// then the rows that would carry a green dot.
///
/// This exists for one question: *why is that session marked as running?* A record is only trusted
/// when the process holding its pid is the process the record was written for. `kill(pid, 0)` alone
/// cannot tell, because macOS recycles pids, and the failure mode is silent — a session that ended
/// weeks ago quietly showing a green dot.
enum LiveReport {
    static func run(paths: ClaudePaths = .default) -> Never {
        guard paths.rootExists else {
            print("~/.claude not found: \(paths.root.path)")
            exit(1)
        }

        var failures: [String] = []

        print("=== SESSION RECORDS ===")
        print("directory: \(paths.sessionsDirectory.path)")

        let files = ((try? FileManager.default.contentsOfDirectory(
            at: paths.sessionsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        )) ?? []).filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }

        print("files    : \(files.count)")
        print("")

        var trusted = 0
        for file in files {
            guard let data = try? Data(contentsOf: file),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                print("\(file.lastPathComponent): unreadable — skipped, which is the intended behaviour")
                continue
            }

            let sessionId = (object["sessionId"] as? String) ?? "—"
            let pid = (object["pid"] as? NSNumber).map { pid_t($0.int32Value) }
            let recordedStart = object["procStart"] as? String

            print("\(file.lastPathComponent)")
            print("  session    : \(String(sessionId.prefix(8)))  "
                  + "\(object["status"] as? String ?? "?")  "
                  + "\(object["kind"] as? String ?? "?")/\(object["entrypoint"] as? String ?? "?")")
            print("  name       : \(object["name"] as? String ?? "—")")
            print("  cwd        : \(object["cwd"] as? String ?? "—")")

            guard let pid else {
                print("  ! no pid — skipped")
                continue
            }

            let alive = LiveSessions.isProcessAlive(pid)
            let actualStart = LiveSessions.startTime(of: pid)
            let matches = LiveSessions.processMatches(recordedStart: recordedStart, actualStart: actualStart)

            print("  pid        : \(pid)  \(alive ? "alive" : "gone")")
            print("  procStart  : \(recordedStart ?? "not recorded (older Claude Code — unverifiable)")")
            print("  actual     : \(actualStart.map(Self.describe) ?? "unreadable")")
            if let recordedStart {
                let readings = LiveSessions.parseProcessStart(recordedStart).map(Self.describe)
                print("  readings   : \(readings.isEmpty ? "could not be parsed" : readings.joined(separator: "  |  "))")
            }

            let verdict: String
            if !alive {
                verdict = "NOT shown — the process is gone"
            } else if !matches {
                verdict = "NOT shown — the pid was recycled, this record is stale"
            } else if recordedStart == nil || actualStart == nil {
                verdict = "shown — could not be verified, so it is trusted"
                trusted += 1
            } else {
                verdict = "shown — verified against the running process"
                trusted += 1
            }
            print("  verdict    : \(verdict)")
            print("")
        }

        // What the app actually does with the same directory.
        let live = LiveSessions.load(paths: paths)
        print("=== WHAT GETS A GREEN DOT ===")
        print("records trusted by this report : \(trusted)")
        print("sessions returned by the app   : \(live.count)")
        if trusted != live.count {
            failures.append("this report trusts \(trusted) records but the app returns \(live.count)")
        }

        let index = SessionIndexBuilder.build(paths: paths, cache: nil)
        let liveRows = index.sessions.filter(\.isLive)
        print("rows marked live in the list    : \(liveRows.count)")
        print("")
        for row in liveRows.sorted(by: { $0.sortDate > $1.sortDate }) {
            print("  \(SessionRowPresentation.statusKind(for: row).symbol) \(row.shortId)  "
                  + "\(row.displayTitle)")
            print("      \(row.projectLabel) · \(row.promptCount) prompts · "
                  + "\(row.live?.status ?? "?") · pid \(row.live?.pid ?? 0)")
            // A running session with nothing typed in it yet is shown on purpose: it is the chat
            // you just opened. Worth naming, because it is the row most likely to look wrong.
            if row.promptCount == 0 {
                print("      (no prompts yet — shown because it is running)")
            }
        }

        if liveRows.count != live.count {
            failures.append("\(live.count) live records but \(liveRows.count) rows are marked live")
        }

        // Every live row must correspond to a record, and vice versa.
        let rowIds = Set(liveRows.map(\.id))
        for id in live.keys where !rowIds.contains(id) {
            failures.append("session \(String(id.prefix(8))) is running but has no row")
        }

        print("")
        if failures.isEmpty {
            print("LIVE: PASSED")
            exit(0)
        }
        print("LIVE: FAILED")
        for failure in failures { print("  ! \(failure)") }
        exit(1)
    }

    private static func describe(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy zzz"
        return formatter.string(from: date)
    }
}
