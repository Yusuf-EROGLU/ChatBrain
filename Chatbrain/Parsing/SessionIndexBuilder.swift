import Foundation

/// The result and measurements of one index build.
struct SessionIndex {
    var sessions: [SessionSummary] = []
    /// Search documents for the sessions re-parsed in this pass. Unchanged sessions get no
    /// document — their rows in the FTS table are still current.
    var searchDocuments: [SessionSearchDocument] = []

    var transcriptCount = 0
    var archiveCount = 0
    var liveCount = 0
    var projectDirectoryCount = 0
    var totalTranscriptBytes: Int64 = 0

    /// Number of transcripts taken from the cache as-is.
    var reusedFromCacheCount = 0
    /// Number of transcripts re-parsed.
    var parsedCount = 0

    var historyFingerprint: String?
    var historyChanged = true

    var buildDuration: TimeInterval = 0
    /// Transcripts that could not be read (permissions, corrupt file, and so on).
    var failedTranscripts: [(url: URL, error: String)] = []
    /// Cache write failure — the index is still valid, only the next launch will be slow.
    var cacheWriteError: String?
}

/// Merges the transcripts on disk, the `history.jsonl` archive and the live sessions into a
/// single list.
///
/// Merge rule: for the same `sessionId` the transcript wins; `history.jsonl` only fills in
/// missing fields (project path, first prompt). Sessions with no transcript are added as
/// archive entries.
enum SessionIndexBuilder {
    /// Upper bound for one search-document column. The largest session measured holds 145 KB
    /// of reply text; leaving it unbounded would bloat the FTS table for no benefit.
    static let documentColumnLimit = 256 * 1024

    static func build(paths: ClaudePaths = .default, cache: SessionCache? = nil) -> SessionIndex {
        let startTime = DispatchTime.now()
        var index = SessionIndex()

        guard paths.rootExists else { return index }

        let cachedById = Dictionary(
            (cache?.loadSummaries() ?? []).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        index.historyFingerprint = fingerprint(of: paths.historyFile)
        index.historyChanged = cache?.historyFingerprint != index.historyFingerprint

        let history = HistoryIndex.load(url: paths.historyFile)
        let live = LiveSessions.load(paths: paths)
        index.liveCount = live.count

        // `history.jsonl` carries absolute project paths. If a transcript has no `cwd` and the
        // session is not in history either, the folder name is resolved by matching it against
        // the encodings of these paths — without touching the filesystem.
        let knownProjectPaths = Set(history.values.map(\.projectPath).filter { !$0.isEmpty })
            .union(live.values.compactMap(\.cwd))

        // Favorites live in a separate table; the `sessions` table is rewritten in full on
        // every scan, so the flag is applied from there each time.
        let favorites = cache?.favoriteSessionIds() ?? []
        let customNames = cache?.customNames() ?? [:]

        var summaries: [SessionSummary] = []
        var seenSessionIds: Set<String> = []

        let projectDirectories = paths.projectDirectories()
        index.projectDirectoryCount = projectDirectories.count

        for directory in projectDirectories {
            for transcriptURL in paths.transcripts(inProjectDirectory: directory) {
                let sessionId = transcriptURL.deletingPathExtension().lastPathComponent
                seenSessionIds.insert(sessionId)
                index.transcriptCount += 1

                // If the file has not changed at all there is no need to re-parse it — that is
                // where most of the scan time goes.
                if let cached = cachedById[sessionId],
                   isUnchanged(cached: cached, url: transcriptURL) {
                    var reused = cached
                    reused.live = live[sessionId]
                    reused.isFavorite = favorites.contains(sessionId)
                    reused.applyCustomName(customNames[sessionId])
                    summaries.append(reused)
                    index.reusedFromCacheCount += 1
                    index.totalTranscriptBytes += cached.fileSize ?? 0
                    continue
                }

                do {
                    let parsed = try TranscriptParser.parseAdaptively(url: transcriptURL)
                    let historyMatch = history[parsed.sessionId]
                    var summary = makeSummary(
                        parsed: parsed,
                        history: historyMatch,
                        live: live,
                        knownProjectPaths: knownProjectPaths
                    )
                    summary.isFavorite = favorites.contains(parsed.sessionId)
                    summary.applyCustomName(customNames[parsed.sessionId])

                    // A session with nothing to show does not belong in the list: an empty or
                    // entirely corrupt file used to produce an "Untitled session" row. The
                    // archive side has the same rule (a session with no substantive prompt is
                    // dropped). Live sessions are the exception: no prompt may have been typed
                    // yet, but the session is open right now.
                    guard hasSomethingToShow(summary) else {
                        seenSessionIds.remove(parsed.sessionId)
                        index.transcriptCount -= 1
                        continue
                    }

                    summaries.append(summary)
                    index.searchDocuments.append(makeDocument(
                        parsed: parsed, history: historyMatch, customName: customNames[parsed.sessionId]
                    ))
                    index.parsedCount += 1
                    index.totalTranscriptBytes += parsed.fileSize
                } catch {
                    index.failedTranscripts.append((transcriptURL, error.localizedDescription))
                    index.transcriptCount -= 1
                }
            }
        }

        for (sessionId, historySession) in history where !seenSessionIds.contains(sessionId) {
            var summary = makeSummary(history: historySession, live: live)
            summary.isFavorite = favorites.contains(sessionId)
            summary.applyCustomName(customNames[sessionId])
            summaries.append(summary)
            if index.historyChanged {
                index.searchDocuments.append(
                    makeDocument(history: historySession, customName: customNames[sessionId])
                )
            }
            index.archiveCount += 1
        }

        summaries.sort { $0.sortDate > $1.sortDate }
        index.sessions = summaries

        if let cache {
            do {
                try cache.save(
                    sessions: index.sessions,
                    documents: index.searchDocuments,
                    historyFingerprint: index.historyFingerprint
                )
            } catch {
                index.cacheWriteError = error.localizedDescription
            }
        }

        index.buildDuration = Double(DispatchTime.now().uptimeNanoseconds - startTime.uptimeNanoseconds) / 1_000_000_000
        return index
    }

    // MARK: - Cache validity

    /// Do the file's size and modification date match the cached values?
    ///
    /// Note: a transcript is not re-parsed unless it changed on its own, even if
    /// `history.jsonl` changed. Tying it to `history.jsonl` would make the cache useless,
    /// because that file changes on every prompt. The only cost is that a session with no human
    /// prompts may keep an older title sourced from history — that session fixes itself the
    /// next time it changes.
    static func isUnchanged(cached: SessionSummary, url: URL) -> Bool {
        guard !cached.isArchive, let stamp = FileStamp.read(url) else { return false }
        return stamp.matches(size: cached.fileSize, modified: cached.fileModified)
    }

    static func fingerprint(of url: URL) -> String? {
        FileStamp.read(url)?.fingerprint
    }

    /// Does the session have anything to show in the list?
    ///
    /// A session whose title came from no source at all **and** which has no prompts has
    /// nothing to put on a row. Live sessions are the exception: a freshly opened session may
    /// have no prompts yet, but the user needs to see it.
    static func hasSomethingToShow(_ summary: SessionSummary) -> Bool {
        if summary.isLive { return true }
        // The user marked or named it deliberately, so we don't drop it from the list.
        if summary.isFavorite || summary.isRenamed { return true }
        if summary.titleSource != .none { return true }
        return summary.promptCount > 0
    }

    // MARK: - Session with a transcript

    static func makeSummary(
        parsed: ParsedTranscript,
        history: HistorySession?,
        live: [String: LiveSessionInfo],
        knownProjectPaths: Set<String> = []
    ) -> SessionSummary {
        // Project path: `cwd` from the transcript → history's absolute `project` → matching the
        // folder name against the encodings of known paths.
        let projectPath = parsed.cwd
            ?? history?.projectPath.nilIfEmpty
            ?? EncodedProjectPath.resolve(
                encoded: parsed.projectDirectoryName,
                knownPaths: knownProjectPaths
            )

        // In a head+tail read the prompts in the middle are not seen, so history's first prompt
        // is the more reliable fallback.
        let firstPrompt = parsed.firstHumanPrompt ?? history?.firstPrompt

        let (title, titleSource) = TitleResolver.resolve(
            customTitle: parsed.customTitle,
            aiTitle: parsed.aiTitle,
            firstPrompt: firstPrompt,
            slug: parsed.slug,
            historyPrompt: history?.firstPrompt
        )

        var summary = SessionSummary(
            id: parsed.sessionId,
            projectPath: projectPath,
            projectLabel: projectLabel(path: projectPath, encodedDirectory: parsed.projectDirectoryName),
            transcriptURL: parsed.url,
            title: title,
            titleSource: titleSource,
            firstPrompt: firstPrompt,
            lastPrompt: parsed.lastHumanPrompt ?? history?.lastPrompt,
            awaySummary: parsed.lastAwaySummary,
            // The transcript is the only correct source for the number of prompts we can show.
            // `history.jsonl` can hold more entries (a prompt resent after an API error appears
            // twice there and once in the transcript), so it is only used as a fallback for a
            // partial scan.
            promptCount: parsed.isPartialScan
                ? max(parsed.humanPrompts.count, history?.prompts.count ?? 0)
                : parsed.humanPrompts.count,
            assistantTextCount: parsed.assistantTexts.count,
            totalDurationMs: parsed.totalDurationMs,
            gitBranch: parsed.gitBranch,
            claudeVersions: parsed.versions,
            startedAt: parsed.firstTimestamp ?? history?.startedAt,
            endedAt: parsed.lastTimestamp ?? history?.endedAt,
            claudeCustomTitle: parsed.customTitle,
            claudeAITitle: parsed.aiTitle,
            isArchive: false,
            isPartialScan: parsed.isPartialScan,
            live: live[parsed.sessionId],
            fileSize: parsed.fileSize,
            fileModified: parsed.fileModified
        )
        summary.rebuildSearchBlob()
        return summary
    }

    // MARK: - Archive session (transcript deleted)

    static func makeSummary(
        history: HistorySession,
        live: [String: LiveSessionInfo]
    ) -> SessionSummary {
        let (title, titleSource) = TitleResolver.resolve(
            customTitle: nil,
            aiTitle: nil,
            firstPrompt: nil,
            slug: nil,
            historyPrompt: history.firstPrompt
        )
        let projectPath = history.projectPath.nilIfEmpty

        var summary = SessionSummary(
            id: history.sessionId,
            projectPath: projectPath,
            projectLabel: projectLabel(path: projectPath, encodedDirectory: nil),
            transcriptURL: nil,
            title: title,
            titleSource: titleSource,
            firstPrompt: history.firstPrompt,
            lastPrompt: history.lastPrompt,
            awaySummary: nil,
            promptCount: history.prompts.count,
            assistantTextCount: 0,
            totalDurationMs: 0,
            gitBranch: nil,
            claudeVersions: [],
            startedAt: history.startedAt,
            endedAt: history.endedAt,
            isArchive: true,
            isPartialScan: false,
            live: live[history.sessionId],
            fileSize: nil,
            fileModified: nil
        )
        summary.rebuildSearchBlob()
        return summary
    }

    // MARK: - Search documents

    static func makeDocument(
        parsed: ParsedTranscript,
        history: HistorySession?,
        customName: String? = nil
    ) -> SessionSearchDocument {
        // If the transcript was scanned partially the prompts in the middle were not seen;
        // history fills that gap.
        let prompts = parsed.isPartialScan
            ? Array(Set(parsed.humanPrompts + (history?.promptTexts ?? []))).sorted()
            : parsed.humanPrompts

        return SessionSearchDocument(
            sessionId: parsed.sessionId,
            prompts: fold(
                [customName, parsed.customTitle, parsed.aiTitle, parsed.gitBranch, parsed.cwd] + prompts
            ),
            replies: fold(parsed.assistantTexts + parsed.awaySummaries)
        )
    }

    static func makeDocument(history: HistorySession, customName: String? = nil) -> SessionSearchDocument {
        SessionSearchDocument(
            sessionId: history.sessionId,
            prompts: fold([customName, history.projectPath] + history.promptTexts),
            replies: ""
        )
    }

    private static func fold(_ parts: [String?]) -> String {
        let joined = parts.compactMap { $0 }.joined(separator: "\n")
        let bounded = joined.count > documentColumnLimit
            ? String(joined.prefix(documentColumnLimit))
            : joined
        return SearchFold.fold(bounded)
    }

    /// The short project name shown in the list: the last path component.
    static func projectLabel(path: String?, encodedDirectory: String?) -> String {
        if let path, !path.isEmpty {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            if path == home { return "~" }
            let name = (path as NSString).lastPathComponent
            return name.isEmpty ? path : name
        }
        if let encodedDirectory {
            return EncodedProjectPath.fallbackLabel(encoded: encodedDirectory)
        }
        return "unknown project"
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
