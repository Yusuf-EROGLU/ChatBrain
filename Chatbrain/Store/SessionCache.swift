import Foundation

/// A summary that came from the API and was cached.
struct AISummary: Equatable {
    let sessionId: String
    let text: String
    let model: String
    let createdAt: Date
    /// SHA256 of the input that was summarized. If the session changes and the input differs,
    /// the summary goes stale.
    let inputFingerprint: String
}

/// The full-text search content of one session.
///
/// `SessionSummary` carries only the first and last prompt (enough for a list row); search
/// covers **every** prompt in the session. So the search text is produced as a separate
/// document and written to the FTS table.
struct SessionSearchDocument {
    let sessionId: String
    /// Folded: title + project + branch + all human prompts.
    let prompts: String
    /// Folded: Claude's reply texts and turn recaps.
    let replies: String
}

/// The on-disk cache of the session index.
///
/// It does two jobs:
/// 1. **Making launch fast.** The cached rows are shown immediately while the scan runs in the
///    background. On top of that, transcripts whose `(size, modification date)` has not changed
///    are never re-parsed — measured, that was ~85% of the scan.
/// 2. **Full-text search.** The FTS5 table covers every prompt in a session, whereas the
///    in-memory search text in `SessionSummary` only sees the first and last prompt.
///
/// The cache is fully reproducible: if the schema version changes or the file is corrupted it
/// is dropped and rebuilt with no data loss.
final class SessionCache {
    /// When the schema changes, the derivable tables are dropped and rebuilt.
    /// `ai_summaries`, `favorites` and `custom_names` are **not** affected — that data cannot be
    /// reproduced.
    static let schemaVersion = 3

    private let database: Database
    private let fileURL: URL

    /// Default location: `~/Library/Application Support/Chatbrain/cache.sqlite`.
    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Chatbrain", isDirectory: true)
    }

    /// `rwx------` / `rw-------`. The cache holds every prompt in every session in plain text —
    /// it is the most private thing this app owns, and SQLite creates its file with the process
    /// umask, which on macOS means `0o644`.
    ///
    /// Defence in depth, not a live hole: the enclosing `~/Library/Application Support` is
    /// `0o700` on a stock macOS, so today the content is unreadable to other accounts anyway.
    /// This stops that from being the *only* thing standing between another local user and the
    /// full text of the user's sessions.
    static let directoryPermissions = 0o700
    static let filePermissions = 0o600

    /// Returns `nil` if it cannot be opened — the app still works without a cache, it just
    /// launches more slowly and search falls back to the in-memory path.
    static func open(directory: URL = SessionCache.defaultDirectory()) -> SessionCache? {
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: directoryPermissions]
            )
            // `createDirectory` only applies attributes to a directory it creates, so a folder
            // left by an earlier version keeps its old mode until it is set again here.
            try? FileManager.default.setAttributes(
                [.posixPermissions: directoryPermissions], ofItemAtPath: directory.path
            )
            let url = directory.appendingPathComponent("cache.sqlite")
            return try SessionCache(fileURL: url)
        } catch {
            return nil
        }
    }

    init(fileURL: URL) throws {
        self.fileURL = fileURL
        database = try Database(url: fileURL)
        // Tightened between opening the database and `prepareSchema()`, which is what switches on
        // WAL: SQLite gives `-wal` and `-shm` the mode of the main database file, so doing it here
        // means the two sidecars — which hold the same prompt text — are born `0o600` as well.
        Self.restrictPermissions(of: fileURL)
        try prepareSchema()
    }

    /// Applies `filePermissions` to the database and to any sidecar left by an earlier run.
    ///
    /// Failure is ignored on purpose: a cache that is readable is still better than no cache, and
    /// this runs on a path the user can always delete outright from Settings › Diagnostics.
    private static func restrictPermissions(of fileURL: URL) {
        for path in [fileURL.path, fileURL.path + "-wal", fileURL.path + "-shm"]
        where FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.setAttributes([.posixPermissions: filePermissions], ofItemAtPath: path)
        }
    }

    // MARK: - Schema

    private func prepareSchema() throws {
        // `meta`, `ai_summaries`, `favorites`, `custom_names` and `project_overrides` are created
        // **outside** the schema reset. `meta` carries the version; the others hold data that
        // cannot be reproduced from local data — summaries that cost money at the API, the
        // favorites the user marked, the names the user typed, the folders the user reassigned —
        // so they survive a schema version change.
        try database.executeScript("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;

            CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);

            CREATE TABLE IF NOT EXISTS ai_summaries (
                session_id        TEXT PRIMARY KEY,
                summary           TEXT NOT NULL,
                model             TEXT NOT NULL,
                created_at        REAL NOT NULL,
                input_fingerprint TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS favorites (
                session_id TEXT PRIMARY KEY,
                created_at REAL NOT NULL
            );

            CREATE TABLE IF NOT EXISTS custom_names (
                session_id TEXT PRIMARY KEY,
                name       TEXT NOT NULL,
                created_at REAL NOT NULL
            );

            -- Project folders the user reassigned inside Chatbrain (e.g. after moving a repo).
            -- Keyed by session; the transcript on disk is never touched.
            CREATE TABLE IF NOT EXISTS project_overrides (
                session_id   TEXT PRIMARY KEY,
                project_path TEXT NOT NULL,
                created_at   REAL NOT NULL
            );
            """)

        if storedSchemaVersion() != Self.schemaVersion {
            try resetSchema()
        }
    }

    private func storedSchemaVersion() -> Int? {
        var value: Int?
        try? database.query("SELECT value FROM meta WHERE key = 'schema_version'") { row in
            value = row.text(0).flatMap(Int.init)
        }
        return value
    }

    private func resetSchema() throws {
        try database.executeScript("""
            DROP TABLE IF EXISTS sessions;
            DROP TABLE IF EXISTS sessions_fts;

            CREATE TABLE sessions (
                id                   TEXT PRIMARY KEY,
                project_path         TEXT,
                project_label        TEXT NOT NULL,
                transcript_path      TEXT,
                title                TEXT NOT NULL,
                title_source         TEXT NOT NULL,
                first_prompt         TEXT,
                last_prompt          TEXT,
                away_summary         TEXT,
                prompt_count         INTEGER NOT NULL,
                assistant_text_count INTEGER NOT NULL,
                duration_ms          INTEGER NOT NULL,
                git_branch           TEXT,
                claude_versions      TEXT,
                started_at           REAL,
                ended_at             REAL,
                claude_custom_title  TEXT,
                claude_ai_title      TEXT,
                is_archive           INTEGER NOT NULL,
                is_partial_scan      INTEGER NOT NULL,
                file_size            INTEGER,
                file_mtime           REAL,
                search_blob          TEXT NOT NULL
            );

            CREATE INDEX sessions_ended_at ON sessions (ended_at DESC);

            -- The text is written already folded by `SearchFold`, so the tokenizer does not
            -- need to fold diacritics; Turkish ı/İ arrive pre-folded.
            CREATE VIRTUAL TABLE sessions_fts USING fts5(
                session_id UNINDEXED,
                prompts,
                replies,
                tokenize = 'unicode61'
            );
            """)
        try setMeta("schema_version", String(Self.schemaVersion))
    }

    // MARK: - Meta

    private func setMeta(_ key: String, _ value: String) throws {
        try database.run(
            "INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            [.text(key), .text(value)]
        )
    }

    private func meta(_ key: String) -> String? {
        var value: String?
        try? database.query("SELECT value FROM meta WHERE key = ?", [.text(key)]) { row in
            value = row.text(0)
        }
        return value
    }

    /// The last seen state of `history.jsonl`. If it changed, the search content of the archive
    /// rows is rewritten.
    var historyFingerprint: String? { meta("history_fingerprint") }

    // MARK: - Reading

    /// Every session in the cache, newest first.
    /// The `live` field is not persisted (it is runtime information); the caller adds it.
    func loadSummaries() -> [SessionSummary] {
        // The favorite flag lives in a separate table: `sessions` is rewritten in full on every
        // scan, and favorites are user data that must survive that write.
        let favorites = favoriteSessionIds()
        let names = customNames()

        var result: [SessionSummary] = []
        try? database.query("""
            SELECT id, project_path, project_label, transcript_path, title, title_source,
                   first_prompt, last_prompt, away_summary, prompt_count, assistant_text_count,
                   duration_ms, git_branch, claude_versions, started_at, ended_at,
                   claude_custom_title, claude_ai_title,
                   is_archive, is_partial_scan, file_size, file_mtime, search_blob
            FROM sessions
            ORDER BY ended_at DESC
            """) { row in
            var summary = Self.summary(from: row)
            summary.isFavorite = favorites.contains(summary.id)
            summary.applyCustomName(names[summary.id])
            result.append(summary)
        }
        return result
    }

    private static func summary(from row: SQLRow) -> SessionSummary {
        var summary = SessionSummary(
            id: row.requiredText(0),
            projectPath: row.text(1),
            projectLabel: row.requiredText(2),
            transcriptURL: row.text(3).map { URL(fileURLWithPath: $0) },
            title: row.requiredText(4),
            titleSource: TitleSource(rawValue: row.requiredText(5)) ?? .none,
            firstPrompt: row.text(6),
            lastPrompt: row.text(7),
            awaySummary: row.text(8),
            promptCount: row.requiredInt(9),
            assistantTextCount: row.requiredInt(10),
            totalDurationMs: row.requiredInt(11),
            gitBranch: row.text(12),
            claudeVersions: row.text(13).map { $0.isEmpty ? [] : $0.components(separatedBy: ",") } ?? [],
            startedAt: row.date(14),
            endedAt: row.date(15),
            claudeCustomTitle: row.text(16),
            claudeAITitle: row.text(17),
            isArchive: row.bool(18),
            isPartialScan: row.bool(19),
            live: nil,
            fileSize: row.int64(20),
            fileModified: row.date(21)
        )
        summary.searchBlob = row.requiredText(22)
        return summary
    }

    // MARK: - Search

    /// Session identifiers matching the query. `nil` means the query contains no usable word,
    /// or search could not run; the caller then falls back to the in-memory path.
    func search(_ query: String) -> Set<String>? {
        guard let expression = FTSQuery.expression(for: query) else { return nil }

        var ids: Set<String> = []
        do {
            try database.query(
                "SELECT session_id FROM sessions_fts WHERE sessions_fts MATCH ?",
                [.text(expression)]
            ) { row in
                if let id = row.text(0) { ids.insert(id) }
            }
        } catch {
            return nil
        }
        return ids
    }

    // MARK: - Custom names

    /// Names the user gave sessions inside Chatbrain, keyed by session id.
    ///
    /// Stored here rather than written back into `~/.claude`, for two measured reasons: when this was
    /// decided 139 of 148 sessions were archive-only, so there is no transcript file to write a `custom-title`
    /// line into at all; and for a session that is running, Claude Code re-appends its own title
    /// every turn (100 identical lines measured in one session) and would supersede ours.
    ///
    /// For a *stopped* session a written name would stick — Claude Code reads the last
    /// `custom-title` back at startup. So writing there stays possible as an explicit per-session
    /// action; it is simply not what this table is for.
    func customNames() -> [String: String] {
        var result: [String: String] = [:]
        try? database.query("SELECT session_id, name FROM custom_names") { row in
            if let id = row.text(0), let name = row.text(1) { result[id] = name }
        }
        return result
    }

    func customName(for sessionId: String) -> String? {
        var result: String?
        try? database.query(
            "SELECT name FROM custom_names WHERE session_id = ?", [.text(sessionId)]
        ) { row in result = row.text(0) }
        return result
    }

    /// Passing `nil` (or an empty name) clears the custom name and restores the derived title.
    func setCustomName(_ name: String?, for sessionId: String) throws {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty {
            try database.run(
                """
                INSERT INTO custom_names (session_id, name, created_at) VALUES (?, ?, ?)
                ON CONFLICT(session_id) DO UPDATE SET name = excluded.name
                """,
                [.text(sessionId), .text(trimmed), SQLValue(date: Date())]
            )
        } else {
            try database.run("DELETE FROM custom_names WHERE session_id = ?", [.text(sessionId)])
        }
        try? database.executeScript("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    func customNameCount() -> Int {
        var count = 0
        try? database.query("SELECT COUNT(*) FROM custom_names") { row in count = row.requiredInt(0) }
        return count
    }

    // MARK: - Favorites

    /// The session identifiers the user marked as favorites.
    func favoriteSessionIds() -> Set<String> {
        var result: Set<String> = []
        try? database.query("SELECT session_id FROM favorites") { row in
            if let id = row.text(0) { result.insert(id) }
        }
        return result
    }

    func setFavorite(_ sessionId: String, isFavorite: Bool) throws {
        if isFavorite {
            try database.run(
                "INSERT INTO favorites (session_id, created_at) VALUES (?, ?) "
                    + "ON CONFLICT(session_id) DO NOTHING",
                [.text(sessionId), SQLValue(date: Date())]
            )
        } else {
            try database.run("DELETE FROM favorites WHERE session_id = ?", [.text(sessionId)])
        }
        try? database.executeScript("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    func isFavorite(_ sessionId: String) -> Bool {
        var found = false
        try? database.query(
            "SELECT 1 FROM favorites WHERE session_id = ?", [.text(sessionId)]
        ) { _ in found = true }
        return found
    }

    func favoriteCount() -> Int {
        var count = 0
        try? database.query("SELECT COUNT(*) FROM favorites") { row in count = row.requiredInt(0) }
        return count
    }

    // MARK: - Project overrides

    /// Project folders the user reassigned, keyed by session id.
    func projectOverrides() -> [String: String] {
        var result: [String: String] = [:]
        try? database.query("SELECT session_id, project_path FROM project_overrides") { row in
            if let id = row.text(0), let path = row.text(1) { result[id] = path }
        }
        return result
    }

    /// Passing `nil` (or an empty path) clears the override and restores the derived folder.
    func setProjectOverride(_ path: String?, for sessionId: String) throws {
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty {
            try database.run(
                """
                INSERT INTO project_overrides (session_id, project_path, created_at) VALUES (?, ?, ?)
                ON CONFLICT(session_id) DO UPDATE SET project_path = excluded.project_path
                """,
                [.text(sessionId), .text(trimmed), SQLValue(date: Date())]
            )
        } else {
            try database.run("DELETE FROM project_overrides WHERE session_id = ?", [.text(sessionId)])
        }
        try? database.executeScript("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    func projectOverrideCount() -> Int {
        var count = 0
        try? database.query("SELECT COUNT(*) FROM project_overrides") { row in count = row.requiredInt(0) }
        return count
    }

    // MARK: - AI summaries

    /// The cached AI summary. When a `fingerprint` is given, returns `nil` if the input has
    /// changed (the summary has gone stale and needs regenerating).
    func aiSummary(for sessionId: String, matching fingerprint: String? = nil) -> AISummary? {
        var result: AISummary?
        try? database.query("""
            SELECT summary, model, created_at, input_fingerprint
            FROM ai_summaries WHERE session_id = ?
            """, [.text(sessionId)]) { row in
            result = AISummary(
                sessionId: sessionId,
                text: row.requiredText(0),
                model: row.requiredText(1),
                createdAt: row.date(2) ?? Date(timeIntervalSince1970: 0),
                inputFingerprint: row.requiredText(3)
            )
        }

        guard let result else { return nil }
        if let fingerprint, result.inputFingerprint != fingerprint { return nil }
        return result
    }

    func storeAISummary(_ summary: AISummary) throws {
        try database.run("""
            INSERT INTO ai_summaries (session_id, summary, model, created_at, input_fingerprint)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(session_id) DO UPDATE SET
                summary = excluded.summary,
                model = excluded.model,
                created_at = excluded.created_at,
                input_fingerprint = excluded.input_fingerprint
            """, [
                .text(summary.sessionId),
                .text(summary.text),
                .text(summary.model),
                SQLValue(date: summary.createdAt),
                .text(summary.inputFingerprint),
            ])
        try? database.executeScript("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    func deleteAISummary(for sessionId: String) throws {
        try database.run("DELETE FROM ai_summaries WHERE session_id = ?", [.text(sessionId)])
    }

    func aiSummaryCount() -> Int {
        var count = 0
        try? database.query("SELECT COUNT(*) FROM ai_summaries") { row in count = row.requiredInt(0) }
        return count
    }

    // MARK: - Writing

    /// Writes the whole index. `documents` is supplied only for the sessions re-parsed in this
    /// pass; the search content of unchanged sessions is left in the table as-is.
    func save(
        sessions: [SessionSummary],
        documents: [SessionSearchDocument],
        historyFingerprint: String?
    ) throws {
        try database.transaction {
            // At this scale — measured 161 rows — rewriting everything is both simpler and faster than
            // computing a row-by-row diff.
            try database.run("DELETE FROM sessions")
            for session in sessions {
                try insert(session)
            }

            for document in documents {
                try database.run("DELETE FROM sessions_fts WHERE session_id = ?", [.text(document.sessionId)])
                try database.run(
                    "INSERT INTO sessions_fts (session_id, prompts, replies) VALUES (?, ?, ?)",
                    [.text(document.sessionId), .text(document.prompts), .text(document.replies)]
                )
            }

            // We don't keep search content for sessions that no longer exist.
            // `ai_summaries`, `favorites`, `custom_names` and `project_overrides` are deliberately
            // not pruned: a session can drop out of the index temporarily (file moved, cleanup),
            // regenerating a summary costs money, and a favorite or a reassigned folder was
            // decided on purpose.
            try database.run("DELETE FROM sessions_fts WHERE session_id NOT IN (SELECT id FROM sessions)")

            if let historyFingerprint {
                try setMeta("history_fingerprint", historyFingerprint)
            }
        }

        // Move the WAL into the main file. Both the app and the diagnostic modes exit via
        // `exit()`, so the connection never closes cleanly; without a checkpoint the WAL kept
        // growing and staying behind (measured: 1.9 MB after three runs).
        try? database.executeScript("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    private func insert(_ session: SessionSummary) throws {
        try database.run("""
            INSERT INTO sessions (
                id, project_path, project_label, transcript_path, title, title_source,
                first_prompt, last_prompt, away_summary, prompt_count, assistant_text_count,
                duration_ms, git_branch, claude_versions, started_at, ended_at,
                claude_custom_title, claude_ai_title,
                is_archive, is_partial_scan, file_size, file_mtime, search_blob
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [
                .text(session.id),
                SQLValue(session.projectPath),
                .text(session.projectLabel),
                SQLValue(session.transcriptURL?.path),
                .text(session.title),
                .text(session.titleSource.rawValue),
                SQLValue(session.firstPrompt),
                SQLValue(session.lastPrompt),
                SQLValue(session.awaySummary),
                SQLValue(session.promptCount),
                SQLValue(session.assistantTextCount),
                SQLValue(session.totalDurationMs),
                SQLValue(session.gitBranch),
                .text(session.claudeVersions.joined(separator: ",")),
                SQLValue(date: session.startedAt),
                SQLValue(date: session.endedAt),
                SQLValue(session.claudeCustomTitle),
                SQLValue(session.claudeAITitle),
                SQLValue(session.isArchive),
                SQLValue(session.isPartialScan),
                SQLValue(session.fileSize),
                SQLValue(date: session.fileModified),
                .text(session.searchBlob),
            ])
    }

    /// For tests and `--dump`: the number of rows in the cache.
    func sessionCount() -> Int {
        var count = 0
        try? database.query("SELECT COUNT(*) FROM sessions") { row in count = row.requiredInt(0) }
        return count
    }

    func searchDocumentCount() -> Int {
        var count = 0
        try? database.query("SELECT COUNT(*) FROM sessions_fts") { row in count = row.requiredInt(0) }
        return count
    }
}
