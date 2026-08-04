import Foundation

/// A single prompt entry from `history.jsonl`.
struct HistoryPrompt {
    let text: String
    let timestamp: Date
}

/// A session recovered from `~/.claude/history.jsonl` whose transcript is no longer on disk.
///
/// This file is the app's long-term index: measured July 2026 it held 2,125 lines across 688
/// sessions, while only 9 sessions still have a `.jsonl` under `projects/`. In other words it
/// is the only record of 98% of the history. Fields: `display`, `pastedContents`,
/// `timestamp` (**epoch milliseconds**, not ISO), `project` (**absolute path**), `sessionId`.
struct HistorySession {
    let sessionId: String
    /// Absolute project path — lossless, unlike the folder-name encoding.
    var projectPath: String
    var prompts: [HistoryPrompt] = []
    /// Total number of entries before filtering (slash commands included).
    var totalEntryCount: Int = 0
    var startedAt: Date
    var endedAt: Date

    var promptTexts: [String] { prompts.map(\.text) }
    var firstPrompt: String? { prompts.first?.text }
    var lastPrompt: String? { prompts.last?.text }
}

enum HistoryIndex {
    /// Reads `history.jsonl` and groups it by session.
    /// Sessions with no substantive prompt at all (only entries such as `/usage`, `/status`)
    /// are left out — there would be nothing to show in the list.
    static func load(url: URL) -> [String: HistorySession] {
        var sessions: [String: HistorySession] = [:]

        try? JSONLReader.forEachObject(in: url) { object in
            guard let entry = parseEntry(object) else { return true }

            if var existing = sessions[entry.sessionId] {
                append(entry, to: &existing)
                sessions[entry.sessionId] = existing
            } else {
                var session = HistorySession(
                    sessionId: entry.sessionId,
                    projectPath: entry.project,
                    startedAt: entry.date,
                    endedAt: entry.date
                )
                append(entry, to: &session)
                sessions[entry.sessionId] = session
            }
            return true
        }

        return sessions.filter { !$0.value.prompts.isEmpty }
    }

    /// Reads the history entries of a single session.
    ///
    /// For the detail view: instead of grouping every session in the file, it collects only the prompts
    /// of the session being looked for.
    static func loadSession(_ sessionId: String, url: URL) -> HistorySession? {
        var session: HistorySession?

        try? JSONLReader.forEachObject(in: url) { object in
            guard let entry = parseEntry(object), entry.sessionId == sessionId else { return true }

            if session == nil {
                session = HistorySession(
                    sessionId: sessionId,
                    projectPath: entry.project,
                    startedAt: entry.date,
                    endedAt: entry.date
                )
            }
            append(entry, to: &session!)
            return true
        }

        return session
    }

    // MARK: - Line decoding

    private struct Entry {
        let sessionId: String
        let display: String
        let pastedContent: String?
        let project: String
        let date: Date
    }

    private static func parseEntry(_ object: [String: Any]) -> Entry? {
        guard let sessionId = object["sessionId"] as? String, !sessionId.isEmpty,
              let display = object["display"] as? String,
              let milliseconds = (object["timestamp"] as? NSNumber)?.doubleValue
        else { return nil }

        return Entry(
            sessionId: sessionId,
            display: display,
            pastedContent: firstPastedContent(from: object["pastedContents"]),
            project: (object["project"] as? String) ?? "",
            date: Date(timeIntervalSince1970: milliseconds / 1000)
        )
    }

    private static func append(_ entry: Entry, to session: inout HistorySession) {
        session.totalEntryCount += 1
        if entry.date < session.startedAt { session.startedAt = entry.date }
        if entry.date > session.endedAt { session.endedAt = entry.date }
        if session.projectPath.isEmpty, !entry.project.isEmpty { session.projectPath = entry.project }

        guard let text = HistoryPromptFilter.substantive(
            display: entry.display,
            pastedContent: entry.pastedContent
        ) else { return }

        // The same prompt twice in a row means a resend. Measured example: in session
        // `6d02b8fe` the user sent a prompt, got "Login expired", ran `/login`, then sent the
        // same prompt again — two entries in history, one in the transcript.
        guard session.prompts.last?.text != text else { return }
        session.prompts.append(HistoryPrompt(text: text, timestamp: entry.date))
    }

    /// Depending on the version, `pastedContents` carries either the full `content` or only a
    /// `contentHash`. If the content is there it can be recovered; otherwise it cannot.
    private static func firstPastedContent(from value: Any?) -> String? {
        guard let dictionary = value as? [String: Any], !dictionary.isEmpty else { return nil }
        // Keys are "1", "2"… — take the first one in numeric order.
        let sortedKeys = dictionary.keys.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
        for key in sortedKeys {
            if let entry = dictionary[key] as? [String: Any],
               let content = entry["content"] as? String,
               !content.isEmpty {
                return content
            }
        }
        return nil
    }
}
