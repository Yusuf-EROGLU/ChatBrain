import XCTest
@testable import Chatbrain

@MainActor
final class SessionStoreTests: XCTestCase {

    /// A cache-less store pointed at an empty directory.
    ///
    /// `cache: nil` is deliberate: it keeps the real cache clean and exercises the in-memory
    /// search path (the fallback used when the cache cannot be opened).
    private func makeStore(with sessions: [SessionSummary]) -> SessionStore {
        let store = SessionStore(
            paths: ClaudePaths(root: URL(fileURLWithPath: "/tmp/chatbrain-missing")),
            cache: nil
        )
        store.setSessionsForTesting(sessions)
        return store
    }

    private var sampleSessions: [SessionSummary] {
        [
            SessionFactory.make(
                projectLabel: "AcmeCore",
                title: "Fix Zenject EntryPointNotFoundException in the installer",
                firstPrompt: "I get this error when I press play to run the project",
                gitBranch: "master",
                endedAt: SessionFactory.date(2026, 7, 27, 13, 31)
            ),
            SessionFactory.make(
                projectLabel: "AcmeCore",
                title: "Sepet toplamı hesaplamasını araştır",
                firstPrompt: "projede sepet toplami nerelerde kullaniliyor",
                gitBranch: "fix/cartTotalForDetail",
                endedAt: SessionFactory.date(2026, 7, 28, 9, 49)
            ),
            SessionFactory.make(
                projectLabel: "Chatbrain",
                title: "claude-sessions-menubar",
                firstPrompt: "I want you to build me a macOS menu bar app",
                endedAt: SessionFactory.date(2026, 7, 28, 14, 2),
                live: SessionFactory.live(busy: true)
            ),
            SessionFactory.archive(endedAt: SessionFactory.date(2026, 6, 23)),
        ]
    }

    func testNoFilterReturnsEverything() {
        let store = makeStore(with: sampleSessions)
        XCTAssertEqual(store.filteredSessions.count, 4)
        XCTAssertFalse(store.hasActiveFilter)
    }

    func testProjectFilterNarrowsList() {
        let store = makeStore(with: sampleSessions)
        store.projectFilter = "AcmeCore"
        XCTAssertEqual(store.filteredSessions.count, 2)
        XCTAssertTrue(store.hasActiveFilter)
    }

    func testSearchMatchesTitle() {
        let store = makeStore(with: sampleSessions)
        store.setSearchText("zenject")
        XCTAssertEqual(store.filteredSessions.count, 1)
        XCTAssertTrue(store.filteredSessions[0].title.contains("Zenject"))
    }

    func testSearchMatchesFirstPromptNotOnlyTitle() {
        let store = makeStore(with: sampleSessions)
        store.setSearchText("press play")
        XCTAssertEqual(store.filteredSessions.count, 1)
    }

    func testSearchMatchesBranch() {
        let store = makeStore(with: sampleSessions)
        store.setSearchText("cartTotal")
        XCTAssertEqual(store.filteredSessions.count, 1)
    }

    /// In-memory search folds Turkish letters: "arastir" → "araştır".
    func testSearchFoldsTurkishCharacters() {
        let store = makeStore(with: sampleSessions)
        store.setSearchText("arastir")
        XCTAssertEqual(store.filteredSessions.count, 1, "the unaccented spelling must match too")
    }

    func testSearchAndProjectFilterCombine() {
        let store = makeStore(with: sampleSessions)
        store.projectFilter = "Chatbrain"
        store.setSearchText("zenject")
        XCTAssertTrue(store.filteredSessions.isEmpty)
    }

    func testClearFiltersRestoresFullList() {
        let store = makeStore(with: sampleSessions)
        store.projectFilter = "Chatbrain"
        store.setSearchText("menu bar")
        store.clearFilters()
        XCTAssertEqual(store.filteredSessions.count, 4)
        XCTAssertFalse(store.hasActiveFilter)
    }

    func testProjectOptionsAreSortedByCountThenName() {
        let store = makeStore(with: sampleSessions)
        let options = store.projectOptions
        XCTAssertEqual(options.first?.label, "AcmeCore")
        XCTAssertEqual(options.first?.count, 2)
        // Ties are sorted by name, ascending.
        let tied = options.dropFirst().map(\.label)
        XCTAssertEqual(tied, tied.sorted())
    }

    func testLiveSessionsAreExposedSeparately() {
        let store = makeStore(with: sampleSessions)
        XCTAssertEqual(store.liveSessions.count, 1)
        XCTAssertEqual(store.liveSessions[0].projectLabel, "Chatbrain")
    }

    func testGroupingUsesFilteredList() {
        let store = makeStore(with: sampleSessions)
        store.projectFilter = "Chatbrain"
        let groups = store.groupedSessions
        XCTAssertEqual(groups.flatMap(\.sessions).count, 1)
    }

    /// With no `~/.claude` this is its own state — an empty state, not an error.
    func testMissingClaudeDirectoryIsReportedAsDedicatedState() async {
        let store = SessionStore(
            paths: ClaudePaths(root: URL(fileURLWithPath: "/tmp/chatbrain-definitely-missing")),
            cache: nil
        )
        store.reload()
        await store.waitForLoadForTesting()
        XCTAssertEqual(store.state, .claudeDirectoryMissing)
        XCTAssertTrue(store.allSessions.isEmpty)
    }
}
