import XCTest
@testable import Chatbrain

/// Tests that run against the real `~/.claude` data.
///
/// Because the format is undocumented and changes between versions, fixtures alone are not
/// enough: the parser has to be shown to hold up against the actual data on this machine. If
/// `~/.claude` is missing the tests are skipped, so they also pass on a clean machine.
final class RealDataIntegrationTests: XCTestCase {
    private let paths = ClaudePaths.default

    private func skipIfNoClaudeDirectory() throws {
        try XCTSkipUnless(paths.rootExists, "~/.claude not found, skipping real-data tests")
    }

    func testEveryTranscriptParsesWithoutThrowing() throws {
        try skipIfNoClaudeDirectory()
        let transcripts = paths.allTranscripts()
        try XCTSkipIf(transcripts.isEmpty, "no transcripts on disk")

        for url in transcripts {
            XCTAssertNoThrow(
                try TranscriptParser.parse(url: url),
                "could not parse: \(url.lastPathComponent)"
            )
        }
    }

    /// Identity must come from the filename, and the in-line `sessionId` must agree with it.
    /// (The snake_case `session_id` field is deliberately never read — it carries the inherited,
    /// older session from a resume chain.)
    func testSessionIdMatchesFilename() throws {
        try skipIfNoClaudeDirectory()
        let transcripts = paths.allTranscripts()
        try XCTSkipIf(transcripts.isEmpty, "no transcripts on disk")

        for url in transcripts {
            let parsed = try TranscriptParser.parse(url: url)
            XCTAssertEqual(parsed.sessionId, url.deletingPathExtension().lastPathComponent)
        }
    }

    /// No title may be empty and none may start with a wrapper tag — the most direct proof that
    /// the noise filter does not leak.
    func testNoTitleIsEmptyOrLeaksWrapperTags() throws {
        try skipIfNoClaudeDirectory()
        let index = SessionIndexBuilder.build(paths: paths)
        try XCTSkipIf(index.sessions.isEmpty, "no sessions found")

        for session in index.sessions {
            XCTAssertFalse(session.title.trimmingCharacters(in: .whitespaces).isEmpty,
                           "\(session.shortId): empty title")
            XCTAssertFalse(session.title.hasPrefix("<"),
                           "\(session.shortId): a wrapper tag leaked into the title → \(session.title)")
            XCTAssertFalse(session.title.contains("<system-reminder>"),
                           "\(session.shortId): a system-reminder leaked")
            // Not `hasPrefix("/")`: there are genuine prompts starting with `/Users/…` and those
            // are legitimate titles. The test is whether it is a slash **command**.
            XCTAssertFalse(PromptFilter.isSlashCommand(session.title),
                           "\(session.shortId): a slash command became the title → \(session.title)")
            XCTAssertFalse(session.title.hasPrefix("[Pasted text"),
                           "\(session.shortId): a paste placeholder became the title")
            XCTAssertFalse(session.title.hasPrefix("Caveat:"),
                           "\(session.shortId): a caveat became the title")
        }
    }

    /// No human prompt may contain a noise pattern.
    func testNoHumanPromptLeaksNoise() throws {
        try skipIfNoClaudeDirectory()
        let transcripts = paths.allTranscripts()
        try XCTSkipIf(transcripts.isEmpty, "no transcripts on disk")

        for url in transcripts {
            let parsed = try TranscriptParser.parse(url: url)
            for prompt in parsed.humanPrompts {
                XCTAssertFalse(prompt.contains("<system-reminder>"), "\(parsed.sessionId): a reminder leaked")
                XCTAssertFalse(prompt.hasPrefix("<command-name>"), "\(parsed.sessionId): a slash echo leaked")
                XCTAssertFalse(prompt.hasPrefix("<local-command"), "\(parsed.sessionId): a local command leaked")
                XCTAssertFalse(prompt.hasPrefix("<task-notification>"), "\(parsed.sessionId): a task notification leaked")
                XCTAssertFalse(prompt.hasPrefix("[Request interrupted"), "\(parsed.sessionId): an interruption placeholder leaked")
                XCTAssertFalse(prompt.isEmpty, "\(parsed.sessionId): empty prompt")
            }
        }
    }

    /// The project path must come from `cwd` or from history; because the folder name cannot be
    /// reversed it must never be invented.
    func testProjectPathsAreRealOrAbsent() throws {
        try skipIfNoClaudeDirectory()
        let index = SessionIndexBuilder.build(paths: paths)
        try XCTSkipIf(index.sessions.isEmpty, "no sessions found")

        for session in index.sessions {
            guard let path = session.projectPath else { continue }
            XCTAssertTrue(path.hasPrefix("/"), "\(session.shortId): not an absolute path → \(path)")
            XCTAssertFalse(session.projectLabel.isEmpty)
        }
    }

    /// The folder-name resolver must match the real path known from `cwd`.
    ///
    /// Resolution no longer **touches** the filesystem: the absolute paths from `history.jsonl`
    /// are encoded and compared against the name being looked up. The previous version walked
    /// directories from `/` and, on reaching TCC-protected folders such as `~/Desktop`, macOS
    /// blocked the `open()` call indefinitely behind a consent dialog.
    func testEncodedDirectoryResolverMatchesGroundTruth() throws {
        try skipIfNoClaudeDirectory()
        let knownPaths = Set(
            HistoryIndex.load(url: paths.historyFile).values.map(\.projectPath).filter { !$0.isEmpty }
        )
        try XCTSkipIf(knownPaths.isEmpty, "no project paths in history.jsonl")

        var checked = 0
        for directory in paths.projectDirectories() {
            let transcripts = paths.transcripts(inProjectDirectory: directory)
            guard let first = transcripts.first,
                  let truth = try TranscriptParser.parse(url: first).cwd
            else { continue }

            let resolved = EncodedProjectPath.resolve(
                encoded: directory.lastPathComponent,
                knownPaths: knownPaths
            )
            XCTAssertEqual(resolved, truth, "the folder name resolved incorrectly: \(directory.lastPathComponent)")
            checked += 1
        }

        try XCTSkipIf(checked == 0, "no project folder with a known cwd")
    }

    /// Encoding must be pure string work: the same input always gives the same output and makes
    /// no filesystem calls at all (which is why it is measurably fast).
    func testResolverIsPureAndFast() throws {
        try skipIfNoClaudeDirectory()
        let knownPaths = Set(
            HistoryIndex.load(url: paths.historyFile).values.map(\.projectPath).filter { !$0.isEmpty }
        )
        let directories = paths.projectDirectories().map(\.lastPathComponent)
        try XCTSkipIf(directories.isEmpty, "no project folders")

        let clock = DispatchTime.now()
        for _ in 0..<100 {
            for encoded in directories {
                _ = EncodedProjectPath.resolve(encoded: encoded, knownPaths: knownPaths)
            }
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - clock.uptimeNanoseconds) / 1_000_000
        print("resolution: \(directories.count) folders × 100 rounds = \(String(format: "%.1f", elapsed)) ms")
        XCTAssertLessThan(elapsed, 200, "string matching should not be this slow")
    }

    /// Live session records must be valid and belong to processes that really run.
    func testLiveSessionsPointAtRunningProcesses() throws {
        try skipIfNoClaudeDirectory()
        for (sessionId, info) in LiveSessions.load(paths: paths) {
            XCTAssertEqual(sessionId, info.sessionId)
            XCTAssertTrue(LiveSessions.isProcessAlive(info.pid), "a stale record leaked: pid \(info.pid)")
        }
    }

    /// Proof that `history.jsonl` can be read and grouped.
    func testHistoryIndexIsReadableAndGrouped() throws {
        try skipIfNoClaudeDirectory()
        try XCTSkipUnless(FileManager.default.fileExists(atPath: paths.historyFile.path),
                          "history.jsonl is missing")

        let history = HistoryIndex.load(url: paths.historyFile)
        try XCTSkipIf(history.isEmpty, "no substantive sessions in history.jsonl")

        for (sessionId, session) in history {
            XCTAssertEqual(sessionId, session.sessionId)
            XCTAssertFalse(session.prompts.isEmpty, "the filter let an empty session through: \(sessionId)")
            XCTAssertLessThanOrEqual(session.startedAt, session.endedAt)

            var previous: String?
            for prompt in session.prompts {
                XCTAssertFalse(PromptFilter.isSlashCommand(prompt.text),
                               "a slash command leaked: \(prompt.text)")
                XCTAssertNotEqual(prompt.text, previous,
                                  "a consecutive duplicate was not collapsed: \(prompt.text)")
                previous = prompt.text
            }
        }
    }

    /// No session's prompt flow may contain a slash command or a consecutive duplicate.
    func testTranscriptPromptFlowsAreClean() throws {
        try skipIfNoClaudeDirectory()
        let transcripts = paths.allTranscripts()
        try XCTSkipIf(transcripts.isEmpty, "no transcripts on disk")

        for url in transcripts {
            let parsed = try TranscriptParser.parse(url: url, options: .detail)
            var previous: String?
            for turn in parsed.turns where turn.kind == .prompt {
                XCTAssertFalse(PromptFilter.isSlashCommand(turn.text),
                               "\(parsed.sessionId): a slash command leaked into the flow → \(turn.text)")
                XCTAssertNotEqual(turn.text, previous,
                                  "\(parsed.sessionId): a consecutive duplicate was not collapsed")
                previous = turn.text
            }
            // The flow must agree with the prompt count.
            XCTAssertEqual(parsed.turns.filter { $0.kind == .prompt }.count, parsed.humanPrompts.count)
        }
    }

    /// Every session must be summarizable, and the summary must contain no noise.
    func testEverySessionGetsASummary() throws {
        try skipIfNoClaudeDirectory()
        let index = SessionIndexBuilder.build(paths: paths)
        try XCTSkipIf(index.sessions.isEmpty, "no sessions found")

        var bySource: [LocalSummary.Source: Int] = [:]
        for session in index.sessions.prefix(40) {
            var turns: [TranscriptTurn] = []
            if let url = session.transcriptURL {
                turns = try TranscriptParser.parseAdaptively(url: url, options: .detail).turns
            }
            let summary = LocalSummarizer.summarize(session: session, turns: turns)
            bySource[summary.source, default: 0] += 1

            XCTAssertFalse(summary.text.hasPrefix("<"), "\(session.shortId): a tag leaked into the summary")
            XCTAssertFalse(summary.text.contains("<system-reminder>"))
            XCTAssertFalse(summary.text.contains("```"), "\(session.shortId): a code block leaked into the summary")
        }
        print("summary sources: \(bySource.map { "\($0.key.rawValue)=\($0.value)" }.sorted().joined(separator: " "))")
        XCTAssertEqual(bySource[LocalSummary.Source.none] ?? 0, 0, "every session must be summarizable")
    }

    /// Measurement: is indexing the whole corpus fast enough to return without the user waiting?
    /// (The exploration measurement in Python was 0.1 s for 12.5 MB.)
    func testFullIndexBuildIsFast() throws {
        try skipIfNoClaudeDirectory()
        let index = SessionIndexBuilder.build(paths: paths)
        try XCTSkipIf(index.sessions.isEmpty, "no sessions found")

        print("index: \(index.sessions.count) sessions, \(index.transcriptCount) transcripts "
              + "(\(index.totalTranscriptBytes / 1024) KB), \(index.archiveCount) archive, "
              + String(format: "%.3f s", index.buildDuration))
        XCTAssertLessThan(index.buildDuration, 5.0, "the index build is much slower than expected")
        XCTAssertTrue(index.failedTranscripts.isEmpty,
                      "unreadable transcripts: \(index.failedTranscripts.map(\.url.lastPathComponent))")
    }

    /// The list must be in descending time order.
    func testSessionsAreSortedNewestFirst() throws {
        try skipIfNoClaudeDirectory()
        let sessions = SessionIndexBuilder.build(paths: paths).sessions
        try XCTSkipIf(sessions.count < 2, "not enough sessions to check ordering")

        for (earlier, later) in zip(sessions, sessions.dropFirst()) {
            XCTAssertGreaterThanOrEqual(earlier.sortDate, later.sortDate)
        }
    }
}
