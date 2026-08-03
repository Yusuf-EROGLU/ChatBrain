import XCTest
@testable import Chatbrain

final class FavoritesTests: XCTestCase {
    private var directory: URL!
    private var cache: SessionCache!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-fav-tests-\(UUID().uuidString)", isDirectory: true)
        cache = try XCTUnwrap(SessionCache.open(directory: directory))
    }

    override func tearDown() {
        cache = nil
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Cache round trip

    func testAddAndRemoveFavorite() throws {
        XCTAssertTrue(cache.favoriteSessionIds().isEmpty)
        XCTAssertFalse(cache.isFavorite("s1"))

        try cache.setFavorite("s1", isFavorite: true)
        XCTAssertEqual(cache.favoriteSessionIds(), ["s1"])
        XCTAssertTrue(cache.isFavorite("s1"))
        XCTAssertEqual(cache.favoriteCount(), 1)

        try cache.setFavorite("s1", isFavorite: false)
        XCTAssertTrue(cache.favoriteSessionIds().isEmpty)
        XCTAssertFalse(cache.isFavorite("s1"))
    }

    /// Favoriting twice must not create a second row.
    func testAddingTwiceIsIdempotent() throws {
        try cache.setFavorite("s1", isFavorite: true)
        try cache.setFavorite("s1", isFavorite: true)
        XCTAssertEqual(cache.favoriteCount(), 1)
    }

    /// Un-favoriting a session that was never a favorite must not throw.
    func testRemovingUnknownIsHarmless() {
        XCTAssertNoThrow(try cache.setFavorite("bilinmeyen", isFavorite: false))
        XCTAssertEqual(cache.favoriteCount(), 0)
    }

    func testMultipleFavorites() throws {
        for id in ["a", "b", "c"] {
            try cache.setFavorite(id, isFavorite: true)
        }
        XCTAssertEqual(cache.favoriteSessionIds(), ["a", "b", "c"])
        try cache.setFavorite("b", isFavorite: false)
        XCTAssertEqual(cache.favoriteSessionIds(), ["a", "c"])
    }

    // MARK: - Persistence

    /// Every scan rewrites the `sessions` table in full; because favorites live in a separate
    /// table they must be unaffected. That is the whole reason the flag is not a column on
    /// `sessions`.
    func testFavoriteSurvivesSessionsRewrite() throws {
        try cache.setFavorite("s1", isFavorite: true)
        try cache.save(
            sessions: [SessionFactory.make(id: "s1"), SessionFactory.make(id: "s2")],
            documents: [],
            historyFingerprint: "x"
        )
        XCTAssertEqual(cache.favoriteSessionIds(), ["s1"])
    }

    /// `loadSummaries` must apply the favorite flag to the row, so the first paint at launch
    /// shows the stars correctly too.
    func testLoadSummariesAppliesFavoriteFlag() throws {
        try cache.save(
            sessions: [SessionFactory.make(id: "s1"), SessionFactory.make(id: "s2")],
            documents: [],
            historyFingerprint: nil
        )
        try cache.setFavorite("s2", isFavorite: true)

        let loaded = cache.loadSummaries()
        XCTAssertEqual(loaded.count, 2)
        XCTAssertFalse(try XCTUnwrap(loaded.first { $0.id == "s1" }).isFavorite)
        XCTAssertTrue(try XCTUnwrap(loaded.first { $0.id == "s2" }).isFavorite)
    }

    func testFavoritesSurviveReopen() throws {
        try cache.setFavorite("persistent", isFavorite: true)
        cache = nil

        let reopened = try XCTUnwrap(SessionCache.open(directory: directory))
        XCTAssertEqual(reopened.favoriteSessionIds(), ["persistent"])
        cache = reopened
    }

    /// **Critical:** a schema version change drops the derivable tables, but favorites are user
    /// data and must survive. This is exercised by corrupting the stored schema version by hand
    /// and reopening the cache.
    func testFavoritesSurviveSchemaReset() throws {
        try cache.setFavorite("s1", isFavorite: true)
        try cache.save(sessions: [SessionFactory.make(id: "s1")], documents: [], historyFingerprint: "x")
        XCTAssertEqual(cache.sessionCount(), 1)
        cache = nil

        // Corrupt the stored schema version: the next open will trigger a reset.
        let fileURL = directory.appendingPathComponent("cache.sqlite")
        let raw = try Database(url: fileURL)
        try raw.run("UPDATE meta SET value = '0' WHERE key = 'schema_version'")

        let reopened = try XCTUnwrap(SessionCache.open(directory: directory))
        XCTAssertEqual(reopened.sessionCount(), 0, "the derivable table should have been reset")
        XCTAssertEqual(reopened.favoriteSessionIds(), ["s1"], "the favorite should have been preserved")
        cache = reopened
    }

    /// A favorite row is not pruned even when the session drops out of the index: the file may
    /// have moved, and the user marked it deliberately.
    func testFavoritesAreNotPrunedForMissingSessions() throws {
        try cache.setFavorite("vanished", isFavorite: true)
        try cache.save(sessions: [SessionFactory.make(id: "other")], documents: [], historyFingerprint: nil)
        XCTAssertEqual(cache.favoriteSessionIds(), ["vanished"])
    }

    // MARK: - Index build

    func testIndexBuilderAppliesFavoriteFlag() throws {
        let claudeRoot = directory.appendingPathComponent("claude", isDirectory: true)
        let projectDirectory = claudeRoot.appendingPathComponent("projects/-tmp-project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)

        let sessionId = "aaaaaaaa-1111-2222-3333-444444444444"
        let line = #"{"type":"user","promptSource":"typed","uuid":"u1","message":{"role":"user","content":"a question"}}"#
        try (line + "\n").write(
            to: projectDirectory.appendingPathComponent("\(sessionId).jsonl"),
            atomically: true, encoding: .utf8
        )

        let paths = ClaudePaths(root: claudeRoot)
        XCTAssertFalse(SessionIndexBuilder.build(paths: paths, cache: cache).sessions[0].isFavorite)

        try cache.setFavorite(sessionId, isFavorite: true)
        XCTAssertTrue(SessionIndexBuilder.build(paths: paths, cache: cache).sessions[0].isFavorite)

        // An unchanged transcript comes from the cache; the flag must be applied on that path too.
        let warm = SessionIndexBuilder.build(paths: paths, cache: cache)
        XCTAssertEqual(warm.reusedFromCacheCount, 1)
        XCTAssertTrue(warm.sessions[0].isFavorite, "the flag must be set on a row coming from the cache")
    }

    /// A favorited session must stay in the list even with nothing else to show.
    func testFavoriteKeepsOtherwiseEmptySessionVisible() {
        var empty = SessionFactory.make(
            title: "Untitled session",
            titleSource: .none,
            firstPrompt: nil,
            lastPrompt: nil,
            promptCount: 0
        )
        XCTAssertFalse(SessionIndexBuilder.hasSomethingToShow(empty))
        empty.isFavorite = true
        XCTAssertTrue(SessionIndexBuilder.hasSomethingToShow(empty))
    }

    // MARK: - Store

    @MainActor
    private func makeStore(with sessions: [SessionSummary]) -> SessionStore {
        let store = SessionStore(
            paths: ClaudePaths(root: directory.appendingPathComponent("missing")),
            cache: cache
        )
        store.setSessionsForTesting(sessions)
        return store
    }

    @MainActor
    func testToggleFavoriteUpdatesListAndCache() {
        let store = makeStore(with: [SessionFactory.make(id: "s1"), SessionFactory.make(id: "s2")])

        store.toggleFavorite("s1")
        XCTAssertTrue(store.isFavorite("s1"))
        XCTAssertFalse(store.isFavorite("s2"))
        XCTAssertEqual(cache.favoriteSessionIds(), ["s1"], "it must persist")

        store.toggleFavorite("s1")
        XCTAssertFalse(store.isFavorite("s1"))
        XCTAssertTrue(cache.favoriteSessionIds().isEmpty)
    }

    @MainActor
    func testTogglingUnknownSessionIsHarmless() {
        let store = makeStore(with: [SessionFactory.make(id: "s1")])
        store.toggleFavorite("bilinmeyen")
        XCTAssertEqual(cache.favoriteCount(), 0)
    }

    @MainActor
    func testFavoritesOnlyFilter() {
        let store = makeStore(with: [
            SessionFactory.make(id: "s1", projectLabel: "A"),
            SessionFactory.make(id: "s2", projectLabel: "B"),
            SessionFactory.make(id: "s3", projectLabel: "A"),
        ])
        store.toggleFavorite("s1")
        store.toggleFavorite("s3")

        XCTAssertEqual(store.filteredSessions.count, 3)
        XCTAssertFalse(store.hasActiveFilter)

        store.showFavoritesOnly = true
        XCTAssertEqual(store.filteredSessions.map(\.id), ["s1", "s3"])
        XCTAssertTrue(store.hasActiveFilter)
        XCTAssertEqual(store.favoriteSessions.count, 2)
    }

    /// The favorites filter must compose with search and the project filter.
    ///
    /// The store here is deliberately **cache-less**: with a cache, search goes to the FTS table
    /// and this test does not populate FTS documents. What is under test is filter composition,
    /// not the search backend — that is covered by `SessionCacheTests` and `--cachetest`.
    @MainActor
    func testFavoritesFilterComposesWithOthers() {
        let store = SessionStore(
            paths: ClaudePaths(root: directory.appendingPathComponent("missing")),
            cache: nil
        )
        store.setSessionsForTesting([
            SessionFactory.make(id: "s1", projectLabel: "A", title: "zenject error", isFavorite: true),
            SessionFactory.make(id: "s2", projectLabel: "B", title: "zenject error", isFavorite: true),
            SessionFactory.make(id: "s3", projectLabel: "A", title: "another topic"),
        ])

        store.showFavoritesOnly = true
        store.projectFilter = "A"
        XCTAssertEqual(store.filteredSessions.map(\.id), ["s1"])

        store.projectFilter = nil
        store.setSearchText("zenject")
        XCTAssertEqual(store.filteredSessions.map(\.id).sorted(), ["s1", "s2"])

        store.setSearchText("another")
        XCTAssertTrue(store.filteredSessions.isEmpty, "a non-favorite result must not pass the filter")
    }

    @MainActor
    func testClearFiltersResetsFavoritesOnly() {
        let store = makeStore(with: [SessionFactory.make(id: "s1")])
        store.showFavoritesOnly = true
        store.clearFilters()
        XCTAssertFalse(store.showFavoritesOnly)
        XCTAssertFalse(store.hasActiveFilter)
    }

    /// Favorites must spread across the time groups as usual — the favorites list is
    /// chronological too.
    @MainActor
    func testFavoritesAreStillGroupedByTime() {
        let store = makeStore(with: [
            SessionFactory.make(id: "s1", endedAt: SessionFactory.date(2026, 7, 28, 10, 0)),
            SessionFactory.make(id: "s2", endedAt: SessionFactory.date(2026, 6, 15, 10, 0)),
        ])
        store.toggleFavorite("s1")
        store.toggleFavorite("s2")
        store.showFavoritesOnly = true

        XCTAssertEqual(store.groupedSessions.flatMap(\.sessions).count, 2)
        XCTAssertGreaterThanOrEqual(store.groupedSessions.count, 1)
    }

    /// If the cache cannot be opened the favorite does not persist, but nothing may crash.
    @MainActor
    func testToggleWithoutCacheDoesNotCrash() {
        let store = SessionStore(
            paths: ClaudePaths(root: directory.appendingPathComponent("missing")),
            cache: nil
        )
        store.setSessionsForTesting([SessionFactory.make(id: "s1")])
        store.toggleFavorite("s1")
        XCTAssertTrue(store.isFavorite("s1"), "it must still change in memory")
    }
}
