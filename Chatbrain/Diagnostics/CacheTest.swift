import Foundation

/// `--cachetest`: measures that the cache actually helps and that search returns the right
/// results.
///
/// It works in a temporary directory so the real cache is untouched, which also lets the "cold"
/// and "warm" scans be compared within a single run.
enum CacheTest {
    static func run(paths: ClaudePaths = .default) -> Never {
        guard paths.rootExists else {
            print("~/.claude not found: \(paths.root.path)")
            exit(1)
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-cachetest-\(getpid())", isDirectory: true)

        guard let cache = SessionCache.open(directory: directory) else {
            print("CACHETEST: FAILED — could not open the temporary cache (\(directory.path))")
            exit(1)
        }

        var failures: [String] = []

        // 1) Cold scan: the cache is empty, every transcript is parsed.
        let cold = SessionIndexBuilder.build(paths: paths, cache: cache)
        print("=== COLD SCAN (empty cache) ===")
        report(cold)
        if cold.reusedFromCacheCount != 0 {
            failures.append("\(cold.reusedFromCacheCount) rows were reused from an empty cache")
        }
        if cold.parsedCount != cold.transcriptCount {
            failures.append("cold scan parsed \(cold.parsedCount)/\(cold.transcriptCount) transcripts, all were expected")
        }
        if let error = cold.cacheWriteError {
            failures.append("could not write to the cache: \(error)")
        }

        // 2) Warm scan: unchanged transcripts must not be re-parsed.
        let warm = SessionIndexBuilder.build(paths: paths, cache: cache)
        print("")
        print("=== WARM SCAN (populated cache) ===")
        report(warm)

        // A live session's transcript may have grown between the two scans; re-parsing those is
        // correct behaviour, so the tolerance equals the number of live sessions.
        let tolerated = max(1, warm.liveCount)
        let expectedReuse = max(0, warm.transcriptCount - tolerated)
        if warm.reusedFromCacheCount < expectedReuse {
            failures.append("warm scan reused only \(warm.reusedFromCacheCount)/\(warm.transcriptCount) "
                            + "transcripts from the cache, at least \(expectedReuse) expected")
        }
        if warm.sessions.count != cold.sessions.count {
            failures.append("session count changed: cold \(cold.sessions.count), warm \(warm.sessions.count)")
        }

        let speedup = cold.buildDuration / max(warm.buildDuration, 0.0001)
        print(String(format: "speedup: %.1f×  (%.0f ms → %.0f ms)",
                     speedup, cold.buildDuration * 1000, warm.buildDuration * 1000))
        if warm.buildDuration >= cold.buildDuration {
            failures.append("the warm scan is not faster than the cold one")
        }

        // 3) The rows read from the cache must match the scan.
        print("")
        print("=== READING FROM CACHE ===")
        let loadStart = DispatchTime.now()
        let loaded = cache.loadSummaries()
        let loadDuration = Double(DispatchTime.now().uptimeNanoseconds - loadStart.uptimeNanoseconds) / 1_000_000
        print(String(format: "%d rows, %.1f ms  (the path the panel takes at launch)", loaded.count, loadDuration))
        print("search documents: \(cache.searchDocumentCount())")

        if loaded.count != warm.sessions.count {
            failures.append("the cache has \(loaded.count) rows, the scan has \(warm.sessions.count)")
        }
        if let first = loaded.first, let expected = warm.sessions.first {
            if first.id != expected.id { failures.append("cache ordering does not match the scan") }
            if first.title != expected.title { failures.append("the cached title differs") }
            if first.searchBlob != expected.searchBlob { failures.append("the cached search text differs") }
        }
        if cache.searchDocumentCount() != warm.sessions.count {
            failures.append("search document count (\(cache.searchDocumentCount())) does not match session count (\(warm.sessions.count))")
        }

        // 4a) The folding rules, pinned down against text this diagnostic writes itself. Nothing
        // here depends on which sessions happen to exist, so it means the same on any machine.
        print("")
        print("=== SEARCH: FOLDING RULES (synthetic documents) ===")
        failures.append(contentsOf: checkFoldingRules())

        // 4b) The same rules against whatever is really on this machine. The queries are derived
        // from each session's own text rather than hardcoded, so no session identifier has to be
        // named here — and the check stays meaningful after cleanup deletes transcripts.
        print("")
        print("=== SEARCH: REAL SESSIONS (queries derived from their own text) ===")
        failures.append(contentsOf: checkSearchAgainstRealSessions(cache: cache, sessions: warm.sessions))

        // 5) Empty and meaningless queries must not empty the list.
        if FTSQuery.expression(for: "...") != nil {
            failures.append("a query with no letters must not produce a filter")
        }
        if FTSQuery.expression(for: "fix/some-branch") == nil {
            failures.append("a query containing a slash could not be turned into an FTS expression")
        }

        // 6) The real gain: FTS also covers prompts in the **middle** of a session. The
        // in-memory search text (`searchBlob`) only sees the first and last prompt.
        print("")
        print("=== MIDDLE PROMPTS (where FTS differs from in-memory search) ===")
        failures.append(contentsOf: checkMiddlePrompts(paths: paths, cache: cache, sessions: warm.sessions))

        // 7) Favorites: user data, must survive the `sessions` table being rewritten on every
        // scan, and must be applied to the index as a flag.
        print("")
        print("=== FAVORITES ===")
        failures.append(contentsOf: checkFavorites(paths: paths, cache: cache, sessions: warm.sessions))

        // 8) Custom names: same contract as favorites — user data, must survive the rewrite.
        print("")
        print("=== CUSTOM NAMES ===")
        failures.append(contentsOf: checkCustomNames(paths: paths, cache: cache, sessions: warm.sessions))

        try? FileManager.default.removeItem(at: directory)

        print("")
        if failures.isEmpty {
            print("CACHETEST: PASSED")
            exit(0)
        }
        print("CACHETEST: FAILED")
        for failure in failures { print("  ! \(failure)") }
        exit(1)
    }

    /// The folding rules, against documents written for this check in a cache of their own.
    ///
    /// This is the part that must hold everywhere, so it names no session and depends on no
    /// transcript. Turkish is covered because `ı` is the case FTS5 cannot handle by itself:
    /// `remove_diacritics 2` treats it as a letter unrelated to `i`, so without the app's own
    /// folding "arastir" would never find "araştır".
    private static func checkFoldingRules() -> [String] {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-foldtest-\(getpid())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        guard let cache = SessionCache.open(directory: directory) else {
            return ["could not open a temporary cache for the folding check"]
        }

        let documents: [(id: String, text: String)] = [
            ("fold-tr", "değişiklikleri araştır ve çubuğu güncelle"),
            ("fold-en", "investigate the failing migration"),
            ("fold-mixed", "İstanbul ŞUBESİ raporu"),
        ]
        let sessions = documents.map { document in
            var summary = SessionSummary(
                id: document.id, projectPath: nil, projectLabel: "folding", transcriptURL: nil,
                title: document.text, titleSource: .prompt, firstPrompt: document.text,
                lastPrompt: nil, awaySummary: nil, promptCount: 1, assistantTextCount: 0,
                totalDurationMs: 0, gitBranch: nil, claudeVersions: [], startedAt: nil,
                endedAt: nil, isArchive: true, isPartialScan: false, live: nil
            )
            summary.rebuildSearchBlob()
            return summary
        }
        do {
            try cache.save(
                sessions: sessions,
                documents: documents.map {
                    SessionSearchDocument(sessionId: $0.id, prompts: SearchFold.fold($0.text), replies: "")
                },
                historyFingerprint: nil
            )
        } catch {
            return ["could not write the folding documents: \(error)"]
        }

        // (query, the document it must find, why the case matters)
        let cases: [(query: String, expected: String?, note: String)] = [
            ("arastir", "fold-tr", "ı and ş fold: araştır"),
            ("araştır", "fold-tr", "the accented spelling finds it too"),
            ("guncelle", "fold-tr", "ü folds: güncelle"),
            ("ÇUBUĞU", "fold-tr", "uppercase ç/ğ/ü fold"),
            ("degisiklik", "fold-tr", "ğ and ş inside one word, prefix match"),
            ("istanbul", "fold-mixed", "İ folds to i, not to ı"),
            ("subesi", "fold-mixed", "uppercase Ş in the source"),
            ("migration", "fold-en", "plain ASCII still works"),
            ("investigate migration", "fold-en", "two words join with AND"),
            ("investigate nonexistentword", nil, "AND means both must be present"),
        ]

        var failures: [String] = []
        for check in cases {
            guard let ids = cache.search(check.query) else {
                failures.append("the query \"\(check.query)\" could not be run")
                continue
            }
            let found = check.expected.map(ids.contains) ?? ids.isEmpty
            let result = ids.isEmpty ? "no results" : ids.sorted().joined(separator: ", ")
            print("  \(found ? "ok " : "!! ") \"\(check.query)\" → \(result)   [\(check.note)]")
            if !found {
                failures.append("\"\(check.query)\" should have found \(check.expected ?? "nothing")")
            }
        }
        return failures
    }

    /// Search against the real corpus, with each query taken from the session it is meant to find.
    ///
    /// Hardcoding "this query must find session 6d02b8fe" would tie the diagnostic to one machine
    /// and put someone's session identifiers in the source. Deriving the query keeps it honest —
    /// the text really is in that session — and keeps it working after a cleanup deletes files.
    private static func checkSearchAgainstRealSessions(
        cache: SessionCache,
        sessions: [SessionSummary]
    ) -> [String] {
        var failures: [String] = []
        var checked = 0

        for session in sessions where checked < 4 {
            guard let word = distinctiveWord(in: session) else { continue }
            checked += 1

            let ids = cache.search(word) ?? []
            let found = ids.contains(session.id)
            print("  \(found ? "ok " : "!! ") \(session.shortId)  \"\(word)\" → \(ids.count) result(s)")
            if !found {
                failures.append("\(session.shortId): searching for its own word \"\(word)\" did not find it")
            }
        }
        if checked == 0 {
            print("  (no session has a long enough word to search for, skipped)")
        }

        // The Turkish path, against real text rather than the synthetic documents above: find a
        // session whose text actually contains one of those letters and search the ASCII spelling.
        if let (session, original, folded) = turkishSample(in: sessions) {
            let ids = cache.search(folded) ?? []
            let found = ids.contains(session.id)
            print("  \(found ? "ok " : "!! ") \(session.shortId)  \"\(folded)\" → finds \"\(original)\" in real text")
            if !found {
                failures.append("\(session.shortId): the ASCII spelling \"\(folded)\" did not find \"\(original)\"")
            }
        } else {
            print("  (no session on this machine contains ı/İ/ğ/ş/ç/ö/ü, real-text folding skipped)")
        }
        return failures
    }

    /// A word long enough to be worth searching for, taken from the session's own search text
    /// (which is already folded, so it can be used as a query as-is).
    private static func distinctiveWord(in session: SessionSummary, minimumLength: Int = 7) -> String? {
        session.searchBlob
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .first { $0.count >= minimumLength }
    }

    /// A real word containing a Turkish-specific letter, together with its ASCII folding.
    /// Only returned when the folding actually changes the word — otherwise it proves nothing.
    private static func turkishSample(in sessions: [SessionSummary]) -> (SessionSummary, String, String)? {
        let turkishLetters = Set("ıİğĞşŞçÇöÖüÜ")
        for session in sessions {
            let text = [session.title, session.firstPrompt, session.lastPrompt]
                .compactMap { $0 }
                .joined(separator: " ")
            let candidate = text
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .first { word in
                    word.count >= 5 && word.contains(where: turkishLetters.contains)
                }
            guard let candidate else { continue }
            let folded = SearchFold.fold(candidate)
            if folded != candidate.lowercased() {
                return (session, candidate, folded)
            }
        }
        return nil
    }

    /// Picks a distinctive word from the middle prompts and shows that FTS finds it while the
    /// in-memory search text does not.
    private static func checkMiddlePrompts(
        paths: ClaudePaths,
        cache: SessionCache,
        sessions: [SessionSummary]
    ) -> [String] {
        var failures: [String] = []
        var checked = 0

        for session in sessions where session.transcriptURL != nil && session.promptCount > 3 {
            guard checked < 3,
                  let url = session.transcriptURL,
                  let parsed = try? TranscriptParser.parse(url: url),
                  parsed.humanPrompts.count > 3
            else { continue }

            let middle = parsed.humanPrompts[1..<(parsed.humanPrompts.count - 1)]
            // Look for a long enough word that does not appear in the first/last prompt or title.
            let candidate = middle
                .joined(separator: " ")
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .map(SearchFold.fold)
                .first { token in
                    token.count >= 8 && !session.searchBlob.contains(token)
                }

            guard let candidate else { continue }
            checked += 1

            let ids = cache.search(candidate) ?? []
            let foundByFTS = ids.contains(session.id)
            let foundByBlob = session.searchBlob.contains(candidate)

            print("\(session.shortId)  \"\(candidate)\" (in a middle prompt)")
            print("    FTS         : \(foundByFTS ? "found" : "NOT FOUND")")
            print("    in-memory   : \(foundByBlob ? "found" : "not found — expected, not in the first/last prompt")")

            if !foundByFTS {
                failures.append("\(session.shortId): FTS did not find \"\(candidate)\" from a middle prompt")
            }
        }

        if checked == 0 {
            print("(no transcript with more than three prompts, check skipped)")
        }
        return failures
    }

    /// Favorite round trip: add → scan → flag → remove.
    private static func checkFavorites(
        paths: ClaudePaths,
        cache: SessionCache,
        sessions: [SessionSummary]
    ) -> [String] {
        var failures: [String] = []
        guard let target = sessions.first else {
            print("(no sessions, skipped)")
            return []
        }

        let alreadyFavorite = cache.isFavorite(target.id)
        try? cache.setFavorite(target.id, isFavorite: true)
        print("added             : \(cache.isFavorite(target.id) ? "yes" : "NO")  (\(target.shortId))")
        if !cache.isFavorite(target.id) { failures.append("could not add the favorite") }

        // Every scan rewrites the `sessions` table in full; because favorites live in a separate
        // table they must be unaffected. That is the whole reason the flag is not a column.
        try? cache.save(sessions: sessions, documents: [], historyFingerprint: "favorite-check")
        print("after a scan      : \(cache.isFavorite(target.id) ? "preserved" : "LOST")")
        if !cache.isFavorite(target.id) { failures.append("the favorite was deleted when the sessions table was rewritten") }

        // The index build must read the flag and apply it to the row — both for parsed rows and
        // for rows coming from the cache.
        let reindexed = SessionIndexBuilder.build(paths: paths, cache: cache)
        let flagged = reindexed.sessions.first { $0.id == target.id }?.isFavorite ?? false
        print("flagged in index  : \(flagged ? "yes" : "NO")  "
              + "(\(reindexed.reusedFromCacheCount) cached, \(reindexed.parsedCount) parsed)")
        if !flagged { failures.append("the index did not apply the favorite flag") }

        // The first paint at launch must show the star correctly too.
        let fromCache = cache.loadSummaries().first { $0.id == target.id }?.isFavorite ?? false
        print("cache read        : \(fromCache ? "flagged" : "NOT FLAGGED")")
        if !fromCache { failures.append("loadSummaries did not apply the favorite flag") }

        print("total favorites   : \(cache.favoriteCount())")

        // Restore the pre-test state: we are not on the real cache, but leave it clean anyway.
        try? cache.setFavorite(target.id, isFavorite: alreadyFavorite)
        print("reverted          : \(cache.isFavorite(target.id) == alreadyFavorite ? "yes" : "NO")")
        if cache.isFavorite(target.id) != alreadyFavorite { failures.append("could not revert the favorite") }

        return failures
    }

    /// Rename round trip: set → scan → applied → search → reset.
    private static func checkCustomNames(
        paths: ClaudePaths,
        cache: SessionCache,
        sessions: [SessionSummary]
    ) -> [String] {
        var failures: [String] = []
        guard let target = sessions.first else {
            print("(no sessions, skipped)")
            return []
        }

        let previousName = cache.customName(for: target.id)
        let probe = "chatbrain-cachetest-\(getpid())"
        try? cache.setCustomName(probe, for: target.id)
        print("set               : \(cache.customName(for: target.id) == probe ? "yes" : "NO")  (\(target.shortId))")
        if cache.customName(for: target.id) != probe { failures.append("could not set the name") }

        // Every scan rewrites `sessions` in full; the name lives in its own table.
        try? cache.save(sessions: sessions, documents: [], historyFingerprint: "name-check")
        print("after a scan      : \(cache.customName(for: target.id) == probe ? "kept" : "LOST")")
        if cache.customName(for: target.id) != probe { failures.append("the rewrite dropped the name") }

        let reindexed = SessionIndexBuilder.build(paths: paths, cache: cache)
        let applied = reindexed.sessions.first { $0.id == target.id }
        print("shown in the list : \(applied?.displayTitle ?? "—")")
        print("derived title     : \(applied?.title ?? "—")")
        if applied?.displayTitle != probe { failures.append("the index did not apply the name") }
        if applied?.title == probe { failures.append("the name overwrote the derived title") }

        let fromCache = cache.loadSummaries().first { $0.id == target.id }?.displayTitle
        print("cache read        : \(fromCache ?? "—")")
        if fromCache != probe { failures.append("loadSummaries did not apply the name") }

        print("total named       : \(cache.customNameCount())")

        try? cache.setCustomName(previousName, for: target.id)
        let restored = cache.customName(for: target.id) == previousName
        print("restored          : \(restored ? "yes" : "NO")")
        if !restored { failures.append("could not restore the previous name") }

        return failures
    }

    private static func report(_ index: SessionIndex) {
        print("sessions        : \(index.sessions.count)  "
              + "(transcripts \(index.transcriptCount), archive \(index.archiveCount), live \(index.liveCount))")
        print("parsed          : \(index.parsedCount)")
        print("from cache      : \(index.reusedFromCacheCount)")
        print("search docs     : \(index.searchDocuments.count)")
        print("history changed : \(index.historyChanged)")
        print(String(format: "duration        : %.0f ms", index.buildDuration * 1000))
        if !index.failedTranscripts.isEmpty {
            print("unreadable      : \(index.failedTranscripts.map(\.url.lastPathComponent))")
        }
    }
}
