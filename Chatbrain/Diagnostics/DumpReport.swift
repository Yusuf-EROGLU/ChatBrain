import Foundation

/// `--dump`: scans the real `~/.claude` data and prints the result.
///
/// The point is being able to compare the parser's output against the exploration measurements
/// from a terminal. It runs entirely independently of the UI.
enum DumpReport {
    static func run(paths: ClaudePaths = .default) -> Never {
        guard paths.rootExists else {
            print("~/.claude not found: \(paths.root.path)")
            exit(1)
        }

        let index = SessionIndexBuilder.build(paths: paths, cache: SessionCache.open())

        print("=== SOURCE ===")
        print("root                : \(paths.root.path)")
        print("project folders     : \(index.projectDirectoryCount)")
        print("transcript sessions : \(index.transcriptCount)  (\(bytes(index.totalTranscriptBytes)))")
        print("archive sessions    : \(index.archiveCount)")
        print("live sessions       : \(index.liveCount)")
        print("total               : \(index.sessions.count)")
        print(String(format: "index duration      : %.3f s", index.buildDuration))
        if !index.failedTranscripts.isEmpty {
            print("unreadable          : \(index.failedTranscripts.count)")
            for failure in index.failedTranscripts {
                print("  ! \(failure.url.lastPathComponent): \(failure.error)")
            }
        }

        print("")
        print("=== SESSIONS WITH A TRANSCRIPT (full data) ===")
        for session in index.sessions where !session.isArchive {
            printDetailed(session)
        }

        print("")
        print("=== LIVE SESSIONS ===")
        let liveSessions = index.sessions.filter(\.isLive)
        if liveSessions.isEmpty {
            print("(none)")
        }
        for session in liveSessions {
            let live = session.live!
            print("● \(session.shortId)  pid=\(live.pid)  status=\(live.status ?? "-")  name=\(live.name ?? "-")  \(session.projectLabel)")
        }

        print("")
        print("=== ARCHIVE SESSIONS (first 15, newest first) ===")
        let archives = index.sessions.filter(\.isArchive)
        for session in archives.prefix(15) {
            let date = SessionGrouper
                .formatter("d MMM yyyy HH:mm", calendar: SessionGrouper.defaultCalendar())
                .string(from: session.sortDate)
            print("○ \(session.shortId)  \(date)  \(session.projectLabel)  [\(session.promptCount) prompts]")
            print("     \(session.title)")
        }
        if archives.count > 15 {
            print("… and \(archives.count - 15) more archive sessions")
        }

        print("")
        print("=== TITLE SOURCE DISTRIBUTION ===")
        let grouped = Dictionary(grouping: index.sessions, by: \.displayTitleSource)
        for source in [TitleSource.renamed, .custom, .ai, .prompt, .slug, .history, .none] {
            let count = grouped[source]?.count ?? 0
            if count > 0 { print("\(source.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0)): \(count)") }
        }

        print("")
        print("=== PROJECT DISTRIBUTION ===")
        let byProject = Dictionary(grouping: index.sessions, by: \.projectLabel)
            .map { (label: $0.key, count: $0.value.count) }
            .sorted { $0.count > $1.count }
        for entry in byProject {
            print("\(String(entry.count).leftPadded(to: 5)) × \(entry.label)")
        }

        print("")
        print("=== FOLDER NAME RESOLUTION CHECK ===")
        print("(the encoding is lossy; the real path comes from cwd. This table shows how")
        print(" accurate the string matching is for folders that have no cwd. The filesystem")
        print(" is never walked — deliberately, to avoid touching TCC-protected folders.)")

        let knownPaths = Set(
            HistoryIndex.load(url: paths.historyFile).values.map(\.projectPath).filter { !$0.isEmpty }
        )
        print("paths known from history: \(knownPaths.count)")
        print("")

        for directory in paths.projectDirectories() {
            let encoded = directory.lastPathComponent
            let clock = DispatchTime.now()
            let resolved = EncodedProjectPath.resolve(encoded: encoded, knownPaths: knownPaths)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - clock.uptimeNanoseconds) / 1_000_000
            let truth = paths.transcripts(inProjectDirectory: directory)
                .lazy
                .compactMap { try? TranscriptParser.quickScan(url: $0, headBytes: 64 * 1024, tailBytes: 4 * 1024).cwd }
                .first
            let verdict: String
            switch (resolved, truth) {
            case let (resolved?, truth?): verdict = resolved == truth ? "MATCHED" : "DIFFERENT (actual: \(truth))"
            case (_?, nil): verdict = "no cwd, cannot verify"
            case (nil, let truth?): verdict = "UNRESOLVED (actual: \(truth))"
            case (nil, nil): verdict = "UNRESOLVED, and no cwd either"
            }
            print("  \(encoded)")
            print(String(format: "    → %@   [%@]  (%.3f ms)", resolved ?? "nil", verdict, elapsed))
        }

        exit(0)
    }

    private static func printDetailed(_ session: SessionSummary) {
        let marker = session.isLive ? "●" : "⭐"
        print("\(marker) \(session.shortId)  \(session.projectLabel)\(session.isFavorite ? "  ★" : "")")
        print("    title       : \(session.title)   [source: \(session.titleSource.rawValue)]")
        print("    prompts/replies: \(session.promptCount) / \(session.assistantTextCount)\(session.isPartialScan ? "  (partial scan)" : "")")
        print("    duration    : \(duration(session.totalDurationMs))")
        print("    time        : \(stamp(session.startedAt)) → \(stamp(session.endedAt))")
        print("    branch / ver: \(session.gitBranch ?? "-") / \(session.claudeVersions.joined(separator: ", ").nilIfEmpty ?? "-")")
        print("    path        : \(session.projectPath ?? "(unresolved)")")
        print("    file        : \(bytes(session.fileSize ?? 0))")
        if let first = session.firstPrompt {
            print("    first prompt: \(oneLine(first, limit: 100))")
        }
        if let away = session.awaySummary {
            print("    turn recap  : \(oneLine(away, limit: 140))")
        }
    }

    // MARK: - Formatting

    private static func oneLine(_ text: String, limit: Int) -> String {
        let collapsed = text
            .replacingOccurrences(of: "\n", with: "⏎")
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
        return TitleResolver.truncate(collapsed, to: limit)
    }

    private static func stamp(_ date: Date?) -> String {
        guard let date else { return "-" }
        let formatter = DateFormatter()
        formatter.locale = SessionGrouper.locale
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private static func duration(_ milliseconds: Int) -> String {
        guard milliseconds > 0 else { return "-" }
        let totalSeconds = milliseconds / 1000
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m \(seconds)s" }
        return "\(seconds)s"
    }

    private static func bytes(_ value: Int64) -> String {
        guard value > 0 else { return "-" }
        let megabytes = Double(value) / 1_048_576
        if megabytes >= 1 { return String(format: "%.1f MB", megabytes) }
        return String(format: "%.0f KB", Double(value) / 1024)
    }
}

extension String {
    func leftPadded(to width: Int) -> String {
        count >= width ? self : String(repeating: " ", count: width - count) + self
    }
}
