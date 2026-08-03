import XCTest
@testable import Chatbrain

/// The cache's validity decision and how the index builder uses it.
final class SessionIndexCacheTests: XCTestCase {
    private var fixture: TranscriptFixture!

    override func setUpWithError() throws {
        fixture = try TranscriptFixture()
    }

    override func tearDown() {
        fixture.cleanUp()
    }

    // MARK: - Validity decision

    func testUnchangedFileIsReusable() throws {
        let url = try fixture.write(lines: [TranscriptFixture.typedPrompt("a prompt")])
        let parsed = try TranscriptParser.parse(url: url)
        let cached = SessionIndexBuilder.makeSummary(parsed: parsed, history: nil, live: [:])

        XCTAssertTrue(SessionIndexBuilder.isUnchanged(cached: cached, url: url))
    }

    func testChangedFileIsNotReusable() throws {
        let url = try fixture.write(lines: [TranscriptFixture.typedPrompt("a prompt")])
        let cached = SessionIndexBuilder.makeSummary(
            parsed: try TranscriptParser.parse(url: url), history: nil, live: [:]
        )

        // Append a line to the file: both the size and the modification date change.
        try fixture.write(lines: [
            TranscriptFixture.typedPrompt("a prompt"),
            TranscriptFixture.typedPrompt("second prompt"),
        ])
        XCTAssertFalse(SessionIndexBuilder.isUnchanged(cached: cached, url: url))
    }

    /// Archive rows have no file; they must never be treated as "unchanged".
    func testArchiveSummaryIsNeverReusableAsTranscript() throws {
        let url = try fixture.write(lines: [TranscriptFixture.typedPrompt("a prompt")])
        let archive = SessionFactory.archive(endedAt: Date(timeIntervalSince1970: 0))
        XCTAssertFalse(SessionIndexBuilder.isUnchanged(cached: archive, url: url))
    }

    func testMissingFileIsNotReusable() throws {
        let url = try fixture.write(lines: [TranscriptFixture.typedPrompt("a prompt")])
        let cached = SessionIndexBuilder.makeSummary(
            parsed: try TranscriptParser.parse(url: url), history: nil, live: [:]
        )
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(SessionIndexBuilder.isUnchanged(cached: cached, url: url))
    }

    func testSummaryWithoutFileMetadataIsNotReusable() throws {
        let url = try fixture.write(lines: [TranscriptFixture.typedPrompt("a prompt")])
        let cached = SessionFactory.make(fileSize: nil, fileModified: nil)
        XCTAssertFalse(SessionIndexBuilder.isUnchanged(cached: cached, url: url))
    }

    // MARK: - Fingerprint

    func testFingerprintChangesWithContent() throws {
        let url = try fixture.write(lines: [TranscriptFixture.typedPrompt("first")])
        let first = SessionIndexBuilder.fingerprint(of: url)
        XCTAssertNotNil(first)

        try fixture.write(lines: [
            TranscriptFixture.typedPrompt("first"),
            TranscriptFixture.typedPrompt("second"),
        ])
        XCTAssertNotEqual(SessionIndexBuilder.fingerprint(of: url), first)
    }

    func testFingerprintIsNilForMissingFile() {
        let missing = fixture.directory.appendingPathComponent("missing.jsonl")
        XCTAssertNil(SessionIndexBuilder.fingerprint(of: missing))
    }

    // MARK: - Search documents

    /// The document must cover **all** of a session's prompts; `SessionSummary.searchBlob` only
    /// sees the first and last. That is the real gain of the FTS table.
    func testDocumentCoversMiddlePromptsThatSearchBlobMisses() throws {
        let url = try fixture.write(lines: [
            TranscriptFixture.typedPrompt("first prompt"),
            TranscriptFixture.typedPrompt("a distinctive word sits here in the middle"),
            TranscriptFixture.typedPrompt("last prompt"),
        ])
        let parsed = try TranscriptParser.parse(url: url)
        let summary = SessionIndexBuilder.makeSummary(parsed: parsed, history: nil, live: [:])
        let document = SessionIndexBuilder.makeDocument(parsed: parsed, history: nil)

        XCTAssertTrue(document.prompts.contains("distinctive"))
        XCTAssertFalse(summary.searchBlob.contains("distinctive"),
                       "the in-memory text must not see the middle prompt")
    }

    func testDocumentIsFoldedForTurkishSearch() throws {
        let url = try fixture.write(lines: [
            TranscriptFixture.typedPrompt("mevcut claude versionumu nasıl güncellerim"),
            TranscriptFixture.assistantText("Güncelleme için bu komutu çalıştır"),
        ])
        let parsed = try TranscriptParser.parse(url: url)
        let document = SessionIndexBuilder.makeDocument(parsed: parsed, history: nil)

        XCTAssertTrue(document.prompts.contains("guncellerim"))
        XCTAssertTrue(document.replies.contains("guncelleme"))
        XCTAssertTrue(document.replies.contains("calistir"))
    }

    func testArchiveDocumentUsesHistoryPrompts() {
        let history = HistorySession(
            sessionId: "s1",
            projectPath: "/Users/test/Desktop/Project",
            prompts: [
                HistoryPrompt(text: "first archive prompt", timestamp: Date(timeIntervalSince1970: 100)),
                HistoryPrompt(text: "second archive prompt", timestamp: Date(timeIntervalSince1970: 200)),
            ],
            totalEntryCount: 2,
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 200)
        )
        let document = SessionIndexBuilder.makeDocument(history: history)

        XCTAssertEqual(document.sessionId, "s1")
        XCTAssertTrue(document.prompts.contains("archive"))
        XCTAssertTrue(document.prompts.contains("second"))
        XCTAssertTrue(document.replies.isEmpty, "an archive session has no reply text")
    }

    // MARK: - End to end: builder + cache

    func testSecondBuildReusesUnchangedTranscripts() throws {
        let claudeRoot = fixture.directory.appendingPathComponent("claude", isDirectory: true)
        let projectDirectory = claudeRoot
            .appendingPathComponent("projects/-tmp-project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)

        let sessionId = "aaaaaaaa-1111-2222-3333-444444444444"
        let text = try [
            TranscriptFixture.typedPrompt("first prompt", timestamp: "2026-07-28T10:00:00.000Z"),
            TranscriptFixture.assistantText("cevap", timestamp: "2026-07-28T10:00:01.000Z"),
        ]
        .map { try String(data: JSONSerialization.data(withJSONObject: $0), encoding: .utf8)! }
        .joined(separator: "\n")
        try (text + "\n").write(
            to: projectDirectory.appendingPathComponent("\(sessionId).jsonl"),
            atomically: true,
            encoding: .utf8
        )

        let paths = ClaudePaths(root: claudeRoot)
        let cacheDirectory = fixture.directory.appendingPathComponent("cache", isDirectory: true)
        let cache = try XCTUnwrap(SessionCache.open(directory: cacheDirectory))

        let first = SessionIndexBuilder.build(paths: paths, cache: cache)
        XCTAssertEqual(first.transcriptCount, 1)
        XCTAssertEqual(first.parsedCount, 1)
        XCTAssertEqual(first.reusedFromCacheCount, 0)
        XCTAssertEqual(first.searchDocuments.count, 1)

        let second = SessionIndexBuilder.build(paths: paths, cache: cache)
        XCTAssertEqual(second.parsedCount, 0, "an unchanged transcript must not be re-parsed")
        XCTAssertEqual(second.reusedFromCacheCount, 1)
        XCTAssertEqual(second.sessions.map(\.id), first.sessions.map(\.id))
        XCTAssertEqual(second.sessions.first?.title, first.sessions.first?.title)

        // Search must keep working even though nothing was re-parsed.
        XCTAssertEqual(cache.search("first prompt"), [sessionId])
    }

    /// A build with no cache must work fully — the app still functions if the cache won't open.
    func testBuildWorksWithoutCache() throws {
        let claudeRoot = fixture.directory.appendingPathComponent("claude2", isDirectory: true)
        let projectDirectory = claudeRoot
            .appendingPathComponent("projects/-tmp-project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)

        let line = try String(
            data: JSONSerialization.data(withJSONObject: TranscriptFixture.typedPrompt("a prompt with no cache")),
            encoding: .utf8
        )!
        try (line + "\n").write(
            to: projectDirectory.appendingPathComponent("bbbbbbbb-1111-2222-3333-444444444444.jsonl"),
            atomically: true,
            encoding: .utf8
        )

        let index = SessionIndexBuilder.build(paths: ClaudePaths(root: claudeRoot), cache: nil)
        XCTAssertEqual(index.transcriptCount, 1)
        XCTAssertEqual(index.parsedCount, 1)
        XCTAssertEqual(index.sessions.first?.title, "a prompt with no cache")
        XCTAssertNil(index.cacheWriteError)
    }
}
