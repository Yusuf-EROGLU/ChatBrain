import Foundation

/// `--detail [sessionId-prefix]`: prints the content the detail view will show.
///
/// It uses the same `TranscriptParser`, `LocalSummarizer` and `SessionDetail` types, so the
/// summary and flow seen here match the panel. With no argument it picks three sessions: the
/// largest transcript (to measure load time), a session that has a turn recap, and an archive
/// session.
enum DetailReport {
    static func run(paths: ClaudePaths = .default, sessionIdPrefix: String?) -> Never {
        guard paths.rootExists else {
            print("~/.claude not found: \(paths.root.path)")
            exit(1)
        }

        let index = SessionIndexBuilder.build(paths: paths, cache: SessionCache.open())
        let selection = pick(from: index.sessions, prefix: sessionIdPrefix)

        guard !selection.isEmpty else {
            print("No matching session: \(sessionIdPrefix ?? "-")")
            exit(1)
        }

        for (reason, session) in selection {
            print("═══════════════════════════════════════════════════════════════")
            print("\(session.shortId)  [\(reason)]")
            print("═══════════════════════════════════════════════════════════════")
            printDetail(for: session, paths: paths)
            print("")
        }

        exit(0)
    }

    /// Selection: the session matching the given prefix, or three interesting examples.
    private static func pick(
        from sessions: [SessionSummary],
        prefix: String?
    ) -> [(reason: String, session: SessionSummary)] {
        if let prefix, !prefix.isEmpty {
            return sessions
                .filter { $0.id.hasPrefix(prefix) }
                .map { (reason: "requested", session: $0) }
        }

        var picked: [(String, SessionSummary)] = []
        var seen: Set<String> = []

        func add(_ reason: String, _ session: SessionSummary?) {
            guard let session, seen.insert(session.id).inserted else { return }
            picked.append((reason, session))
        }

        add("largest transcript", sessions
            .filter { $0.transcriptURL != nil }
            .max { ($0.fileSize ?? 0) < ($1.fileSize ?? 0) })
        add("has a turn recap", sessions.first { $0.awaySummary != nil })
        add("archive with most prompts", sessions
            .filter(\.isArchive)
            .max { $0.promptCount < $1.promptCount })

        return picked.map { (reason: $0.0, session: $0.1) }
    }

    private static func printDetail(for session: SessionSummary, paths: ClaudePaths) {
        let clock = DispatchTime.now()
        let detail = buildDetailSynchronously(for: session, paths: paths)
        let wallClock = Double(DispatchTime.now().uptimeNanoseconds - clock.uptimeNanoseconds) / 1_000_000

        print("shown  : \(detail.session.displayTitle)   [source: \(detail.session.displayTitleSource.rawValue)]")
        if detail.session.isRenamed {
            print("renamed: yes — the name below is Chatbrain-only")
            print("derived: \(detail.session.title)")
        }
        print("in Claude Code: \(detail.session.claudeCodeTitle ?? "(no name recorded)")")
        print("project : \(detail.session.projectPath ?? detail.session.projectLabel)")
        print("state   : \(detail.session.isArchive ? "archived" : "transcript present")"
              + (detail.isPartial ? "  (partial scan)" : ""))
        print(String(format: "loading : %.0f ms  (file %@)", wallClock, bytes(session.fileSize)))
        print("")

        if detail.summary.isEmpty {
            print("SUMMARY : (could not be produced)")
        } else {
            print("SUMMARY [\(detail.summary.source.rawValue)]")
            print(wrap(detail.summary.text, indent: "          "))
        }
        print("")

        print("WHAT I ASKED (\(detail.prompts.count))")
        for (offset, turn) in detail.prompts.enumerated() {
            let time = turn.timestamp.map { clockString($0) } ?? "--:--"
            let text = TitleResolver.truncate(collapse(turn.text), to: 100)
            print("  \(String(offset + 1).leftPadded(to: 3)). \(time)  \(text)")
        }
        print("")

        if let reply = detail.lastReply {
            print("CLAUDE'S LAST REPLY")
            print(wrap(LocalSummarizer.leadingSentences(of: reply.text) ?? collapse(reply.text),
                       indent: "  "))
            print("")
        }

        print("RESUME COMMAND")
        print("  \(detail.resumeCommand)")

        var notes: [String] = []
        if detail.compactBoundaryCount > 0 { notes.append("context compacted \(detail.compactBoundaryCount)×") }
        if detail.apiErrorCount > 0 { notes.append("\(detail.apiErrorCount) API errors skipped") }
        if !detail.claudeVersions.isEmpty { notes.append("version \(detail.claudeVersions.joined(separator: ", "))") }
        if detail.turnCount > 0 { notes.append("\(detail.turnCount) turns") }
        if !notes.isEmpty {
            print("")
            print("NOTES   : \(notes.joined(separator: " · "))")
        }
    }

    /// The equivalent of what `SessionDetailLoader` does in the background; synchronous here.
    private static func buildDetailSynchronously(
        for session: SessionSummary,
        paths: ClaudePaths
    ) -> SessionDetail {
        var detail = SessionDetail(session: session)

        if let url = session.transcriptURL,
           let parsed = try? TranscriptParser.parseAdaptively(url: url, options: .detail) {
            detail.turns = parsed.turns
            detail.turnCount = parsed.turnCount
            detail.compactBoundaryCount = parsed.compactBoundaryCount
            detail.apiErrorCount = parsed.apiErrorCount
            detail.claudeVersions = parsed.versions
            detail.isPartial = parsed.isPartialScan
        } else {
            let history = HistoryIndex.loadSession(session.id, url: paths.historyFile)
            detail.turns = (history?.prompts ?? []).enumerated().map { offset, prompt in
                TranscriptTurn(id: offset, kind: .prompt, text: prompt.text, timestamp: prompt.timestamp)
            }
            detail.claudeVersions = session.claudeVersions
        }

        detail.summary = LocalSummarizer.summarize(session: session, turns: detail.turns)
        return detail
    }

    // MARK: - Formatting

    private static func collapse(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func wrap(_ text: String, indent: String, width: Int = 76) -> String {
        var lines: [String] = []
        var current = indent
        for word in collapse(text).split(separator: " ") {
            if current.count + word.count + 1 > width {
                lines.append(current)
                current = indent + word
            } else {
                current += (current == indent ? "" : " ") + word
            }
        }
        if current != indent { lines.append(current) }
        return lines.joined(separator: "\n")
    }

    private static func clockString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = SessionGrouper.locale
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private static func bytes(_ value: Int64?) -> String {
        guard let value, value > 0 else { return "none" }
        let megabytes = Double(value) / 1_048_576
        return megabytes >= 1
            ? String(format: "%.1f MB", megabytes)
            : String(format: "%.0f KB", Double(value) / 1024)
    }
}
