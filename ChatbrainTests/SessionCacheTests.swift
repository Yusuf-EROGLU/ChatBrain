import XCTest
@testable import Chatbrain

final class SessionCacheTests: XCTestCase {
    private var directory: URL!
    private var cache: SessionCache!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-cache-tests-\(UUID().uuidString)", isDirectory: true)
        cache = try XCTUnwrap(SessionCache.open(directory: directory))
    }

    override func tearDown() {
        cache = nil
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - On-disk privacy

    private func mode(of path: String) throws -> Int16 {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).int16Value
    }

    /// The cache holds every prompt in plain text, so nothing about it is readable to another
    /// local account. The `-wal` sidecar is checked too: it carries the same text, and SQLite —
    /// not this code — is what creates it.
    func testCacheAndItsSidecarsAreOwnerOnly() throws {
        try cache.setFavorite("aaaa-bbbb", isFavorite: true)

        XCTAssertEqual(try mode(of: directory.path), 0o700)

        let database = directory.appendingPathComponent("cache.sqlite")
        XCTAssertEqual(try mode(of: database.path), 0o600)

        let wal = database.path + "-wal"
        XCTAssertTrue(FileManager.default.fileExists(atPath: wal), "expected WAL mode to be on")
        XCTAssertEqual(try mode(of: wal), 0o600)
    }

    /// A cache written by an earlier version is tightened on open rather than left as it was.
    func testAnExistingLaxCacheIsTightenedOnOpen() throws {
        let database = directory.appendingPathComponent("cache.sqlite")
        cache = nil
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: database.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)

        cache = try XCTUnwrap(SessionCache.open(directory: directory))

        XCTAssertEqual(try mode(of: directory.path), 0o700)
        XCTAssertEqual(try mode(of: database.path), 0o600)
    }

    // MARK: - Write / read round trip

    func testSummaryRoundTripsThroughSQLite() throws {
        var original = SessionFactory.make(
            id: "aaaaaaaa-1111-2222-3333-444444444444",
            projectPath: "/Users/test/Desktop/Project",
            projectLabel: "Project",
            title: "Sepet toplamı hesaplamasını araştır",
            titleSource: .ai,
            firstPrompt: "first prompt",
            lastPrompt: "last prompt",
            promptCount: 8,
            assistantTextCount: 19,
            totalDurationMs: 2_318_000,
            gitBranch: "fix/cartTotalForDetail",
            claudeVersions: ["2.1.162", "2.1.220"],
            startedAt: SessionFactory.date(2026, 7, 27, 13, 36),
            endedAt: SessionFactory.date(2026, 7, 28, 9, 49),
            fileSize: 1_058_259,
            fileModified: SessionFactory.date(2026, 7, 28, 9, 49)
        )
        original.awaySummary = "Ran the security review"
        original.rebuildSearchBlob()

        try cache.save(sessions: [original], documents: [], historyFingerprint: "1:2")
        let loaded = try XCTUnwrap(cache.loadSummaries().first)

        XCTAssertEqual(loaded.id, original.id)
        XCTAssertEqual(loaded.projectPath, original.projectPath)
        XCTAssertEqual(loaded.projectLabel, original.projectLabel)
        XCTAssertEqual(loaded.transcriptURL, original.transcriptURL)
        XCTAssertEqual(loaded.title, original.title)
        XCTAssertEqual(loaded.titleSource, original.titleSource)
        XCTAssertEqual(loaded.firstPrompt, original.firstPrompt)
        XCTAssertEqual(loaded.lastPrompt, original.lastPrompt)
        XCTAssertEqual(loaded.awaySummary, original.awaySummary)
        XCTAssertEqual(loaded.promptCount, original.promptCount)
        XCTAssertEqual(loaded.assistantTextCount, original.assistantTextCount)
        XCTAssertEqual(loaded.totalDurationMs, original.totalDurationMs)
        XCTAssertEqual(loaded.gitBranch, original.gitBranch)
        XCTAssertEqual(loaded.claudeVersions, original.claudeVersions)
        XCTAssertEqual(loaded.isArchive, original.isArchive)
        XCTAssertEqual(loaded.isPartialScan, original.isPartialScan)
        XCTAssertEqual(loaded.fileSize, original.fileSize)
        XCTAssertEqual(loaded.searchBlob, original.searchBlob)
        XCTAssertEqual(loaded.startedAt?.timeIntervalSince1970 ?? 0,
                       original.startedAt?.timeIntervalSince1970 ?? 0, accuracy: 0.001)
        XCTAssertEqual(loaded.fileModified?.timeIntervalSince1970 ?? 0,
                       original.fileModified?.timeIntervalSince1970 ?? 0, accuracy: 0.001)
    }

    /// `live` is runtime information; it must not persist, or closed sessions would look live.
    func testLiveInfoIsNotPersisted() throws {
        let session = SessionFactory.make(live: SessionFactory.live(busy: true))
        try cache.save(sessions: [session], documents: [], historyFingerprint: nil)
        XCTAssertNil(try XCTUnwrap(cache.loadSummaries().first).live)
    }

    func testNilFieldsSurviveAsNil() throws {
        let archive = SessionFactory.archive(endedAt: SessionFactory.date(2026, 6, 23))
        try cache.save(sessions: [archive], documents: [], historyFingerprint: nil)

        let loaded = try XCTUnwrap(cache.loadSummaries().first)
        XCTAssertNil(loaded.transcriptURL)
        XCTAssertNil(loaded.fileSize)
        XCTAssertNil(loaded.fileModified)
        XCTAssertNil(loaded.awaySummary)
        XCTAssertTrue(loaded.isArchive)
    }

    func testSummariesAreOrderedNewestFirst() throws {
        let sessions = [
            SessionFactory.make(id: "old", endedAt: SessionFactory.date(2026, 5, 1)),
            SessionFactory.make(id: "new", endedAt: SessionFactory.date(2026, 7, 28)),
            SessionFactory.make(id: "middle", endedAt: SessionFactory.date(2026, 6, 15)),
        ]
        try cache.save(sessions: sessions, documents: [], historyFingerprint: nil)
        XCTAssertEqual(cache.loadSummaries().map(\.id), ["new", "middle", "old"])
    }

    /// Saving rewrites the table in full; deleted sessions must not linger.
    func testSaveReplacesPreviousRows() throws {
        try cache.save(sessions: [SessionFactory.make(id: "a"), SessionFactory.make(id: "b")],
                       documents: [], historyFingerprint: nil)
        XCTAssertEqual(cache.sessionCount(), 2)

        try cache.save(sessions: [SessionFactory.make(id: "b")], documents: [], historyFingerprint: nil)
        XCTAssertEqual(cache.loadSummaries().map(\.id), ["b"])
    }

    // MARK: - Search

    func testSearchFindsSessionByPromptText() throws {
        let session = SessionFactory.make(id: "s1", title: "a title")
        let document = SessionSearchDocument(
            sessionId: "s1",
            prompts: SearchFold.fold("projede sepet toplami nerelerde kullaniliyor"),
            replies: SearchFold.fold("Research complete")
        )
        try cache.save(sessions: [session], documents: [document], historyFingerprint: nil)

        XCTAssertEqual(cache.search("nerelerde"), ["s1"])
        XCTAssertEqual(cache.search("kullaniliyor"), ["s1"])
        XCTAssertEqual(cache.search("research"), ["s1"], "reply text must be searchable too")
        XCTAssertEqual(cache.search("nonexistent"), [])
    }

    func testSearchFoldsTurkishCharacters() throws {
        let session = SessionFactory.make(id: "s1")
        let document = SessionSearchDocument(
            sessionId: "s1",
            prompts: SearchFold.fold("mevcut claude versionumu nasil güncellerim"),
            replies: ""
        )
        try cache.save(sessions: [session], documents: [document], historyFingerprint: nil)

        XCTAssertEqual(cache.search("guncelle"), ["s1"], "the unaccented spelling must match")
        XCTAssertEqual(cache.search("GÜNCELLERİM"), ["s1"], "uppercase and İ must match")
    }

    func testSearchRequiresAllTokens() throws {
        let session = SessionFactory.make(id: "s1")
        let document = SessionSearchDocument(
            sessionId: "s1",
            prompts: SearchFold.fold("I get an error when I press play"),
            replies: ""
        )
        try cache.save(sessions: [session], documents: [document], historyFingerprint: nil)

        XCTAssertEqual(cache.search("press play"), ["s1"])
        XCTAssertEqual(cache.search("press nonexistent"), [], "words must be joined with AND")
    }

    /// Must not crash even when the user's input contains FTS5 syntax.
    func testSearchSurvivesSyntaxCharacters() throws {
        let session = SessionFactory.make(id: "s1")
        let document = SessionSearchDocument(
            sessionId: "s1",
            prompts: SearchFold.fold("fix/cartTotalForDetail dalinda"),
            replies: ""
        )
        try cache.save(sessions: [session], documents: [document], historyFingerprint: nil)

        XCTAssertEqual(cache.search("fix/cartTotal"), ["s1"])
        XCTAssertNil(cache.search("*"), "a query with no letters must not produce a filter")
        XCTAssertNil(cache.search("\"\"\""))
    }

    /// The search content of sessions that were not re-parsed must be preserved.
    func testDocumentsSurviveASaveWithoutDocuments() throws {
        let session = SessionFactory.make(id: "s1")
        let document = SessionSearchDocument(sessionId: "s1", prompts: "persistent text", replies: "")
        try cache.save(sessions: [session], documents: [document], historyFingerprint: nil)

        // The second save supplies no document (the session did not change).
        try cache.save(sessions: [session], documents: [], historyFingerprint: nil)
        XCTAssertEqual(cache.search("persistent"), ["s1"])
        XCTAssertEqual(cache.searchDocumentCount(), 1)
    }

    /// The search content of sessions that no longer exist must be pruned.
    func testDocumentsArePrunedForRemovedSessions() throws {
        let first = SessionFactory.make(id: "s1")
        let second = SessionFactory.make(id: "s2")
        try cache.save(
            sessions: [first, second],
            documents: [
                SessionSearchDocument(sessionId: "s1", prompts: "first", replies: ""),
                SessionSearchDocument(sessionId: "s2", prompts: "second", replies: ""),
            ],
            historyFingerprint: nil
        )
        XCTAssertEqual(cache.searchDocumentCount(), 2)

        try cache.save(sessions: [first], documents: [], historyFingerprint: nil)
        XCTAssertEqual(cache.searchDocumentCount(), 1)
        XCTAssertEqual(cache.search("second"), [])
    }

    func testDocumentIsReplacedNotDuplicatedOnRewrite() throws {
        let session = SessionFactory.make(id: "s1")
        try cache.save(sessions: [session],
                       documents: [SessionSearchDocument(sessionId: "s1", prompts: "oldtext", replies: "")],
                       historyFingerprint: nil)
        try cache.save(sessions: [session],
                       documents: [SessionSearchDocument(sessionId: "s1", prompts: "newtext", replies: "")],
                       historyFingerprint: nil)

        XCTAssertEqual(cache.searchDocumentCount(), 1)
        XCTAssertEqual(cache.search("newtext"), ["s1"])
        XCTAssertEqual(cache.search("oldtext"), [], "the old content must be gone")
    }

    // MARK: - Meta

    func testHistoryFingerprintPersists() throws {
        XCTAssertNil(cache.historyFingerprint)
        try cache.save(sessions: [], documents: [], historyFingerprint: "637098:1785233667.3")
        XCTAssertEqual(cache.historyFingerprint, "637098:1785233667.3")
    }

    /// The cache must be fully reproducible: reopening the same directory keeps the data.
    func testCacheReopensWithData() throws {
        try cache.save(sessions: [SessionFactory.make(id: "persistent")],
                       documents: [SessionSearchDocument(sessionId: "persistent", prompts: "text", replies: "")],
                       historyFingerprint: "abc")
        cache = nil

        let reopened = try XCTUnwrap(SessionCache.open(directory: directory))
        XCTAssertEqual(reopened.loadSummaries().map(\.id), ["persistent"])
        XCTAssertEqual(reopened.search("text"), ["persistent"])
        XCTAssertEqual(reopened.historyFingerprint, "abc")
        cache = reopened
    }
}
