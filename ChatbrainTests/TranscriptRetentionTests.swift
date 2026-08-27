import XCTest
@testable import Chatbrain

/// When Claude Code deletes a transcript, and how the app warns before it does.
final class TranscriptRetentionTests: XCTestCase {
    private let now = SessionFactory.date(2026, 8, 27, 12, 0)
    private let retention = TranscriptRetention.standard

    private func daysAgo(_ days: Double) -> Date {
        now.addingTimeInterval(-days * TranscriptExpiry.day)
    }

    // MARK: - The expiry of one session

    /// Measured: the clock is the last modification, not the creation date. A transcript born in
    /// June but resumed a week ago survived the cleanup that ran this morning.
    func testExpiryIsPeriodDaysAfterTheLastModification() throws {
        let session = SessionFactory.make(fileModified: daysAgo(10))
        let expiry = try XCTUnwrap(retention.expiry(of: session, now: now))
        XCTAssertEqual(expiry.date, now.addingTimeInterval(20 * TranscriptExpiry.day))
        XCTAssertEqual(expiry.daysLeft, 20)
        XCTAssertFalse(expiry.isSoon)
    }

    func testAnArchiveSessionHasNothingLeftToDelete() {
        var session = SessionFactory.archive(endedAt: daysAgo(25))
        session.fileModified = daysAgo(25)
        XCTAssertNil(retention.expiry(of: session, now: now))
    }

    func testAnUnknownModificationDateGivesNoExpiry() {
        XCTAssertNil(retention.expiry(of: SessionFactory.make(fileModified: nil), now: now))
    }

    // MARK: - The warning window

    func testSevenDaysLeftIsTheEdgeOfTheWindow() throws {
        let inside = try XCTUnwrap(retention.expiry(of: SessionFactory.make(fileModified: daysAgo(23)), now: now))
        XCTAssertTrue(inside.isSoon)
        XCTAssertEqual(inside.daysLeft, 7)

        let outside = try XCTUnwrap(retention.expiry(of: SessionFactory.make(fileModified: daysAgo(22.9)), now: now))
        XCTAssertFalse(outside.isSoon)
        XCTAssertEqual(outside.daysLeft, 7, "still seven whole days, but more than seven days in total")
    }

    /// Down, not to the nearest: a deletion warning must not promise time that is not there.
    func testDaysLeftRoundsDown() throws {
        let expiry = try XCTUnwrap(retention.expiry(of: SessionFactory.make(fileModified: daysAgo(27.4)), now: now))
        XCTAssertEqual(expiry.daysLeft, 2)
        XCTAssertEqual(expiry.label, "expires in 2 days")
    }

    /// The cleanup runs when Claude Code starts, so a transcript can sit past its date for a
    /// while. It is reported as due now, never as a negative number.
    func testAnOverdueTranscriptExpiresToday() throws {
        let expiry = try XCTUnwrap(retention.expiry(of: SessionFactory.make(fileModified: daysAgo(31)), now: now))
        XCTAssertEqual(expiry.daysLeft, 0)
        XCTAssertTrue(expiry.isSoon)
        XCTAssertEqual(expiry.label, "expires today")
    }

    func testLabelsForTheLastTwoDays() throws {
        let today = try XCTUnwrap(retention.expiry(of: SessionFactory.make(fileModified: daysAgo(29.5)), now: now))
        XCTAssertEqual(today.label, "expires today")
        let tomorrow = try XCTUnwrap(retention.expiry(of: SessionFactory.make(fileModified: daysAgo(28.5)), now: now))
        XCTAssertEqual(tomorrow.label, "expires tomorrow")
    }

    /// A longer retention moves the whole window; the warning is still the last week of it.
    func testACustomPeriodMovesTheWindow() throws {
        let long = TranscriptRetention(periodDays: 90)
        let session = SessionFactory.make(fileModified: daysAgo(25))
        XCTAssertFalse(try XCTUnwrap(long.expiry(of: session, now: now)).isSoon)
        XCTAssertTrue(try XCTUnwrap(long.expiry(of: SessionFactory.make(fileModified: daysAgo(85)), now: now)).isSoon)
    }

    // MARK: - Reading cleanupPeriodDays

    func testPeriodIsReadFromSettings() {
        let data = Data(#"{"cleanupPeriodDays": 90, "model": "x"}"#.utf8)
        XCTAssertEqual(TranscriptRetention.fromSettings(data)?.periodDays, 90)
    }

    /// Read from Claude Code's own cleanup: a period of zero returns before touching any file.
    func testZeroSwitchesTheCleanupOff() throws {
        let retention = try XCTUnwrap(TranscriptRetention.fromSettings(Data(#"{"cleanupPeriodDays": 0}"#.utf8)))
        XCTAssertEqual(retention, .disabled)
        XCTAssertTrue(retention.isDisabled)
        XCTAssertNil(retention.expiry(of: SessionFactory.make(fileModified: daysAgo(400)), now: now),
                     "nothing expires when nothing is deleted")
    }

    func testMissingOrUnusableValuesFallBackToTheDefault() {
        for json in [
            #"{"model": "x"}"#,
            #"{"cleanupPeriodDays": "30"}"#,
            #"{"cleanupPeriodDays": -5}"#,
            #"{"cleanupPeriodDays": 2.5}"#,
            #"not json"#,
            #"[1, 2]"#,
        ] {
            XCTAssertNil(TranscriptRetention.fromSettings(Data(json.utf8)), json)
        }
    }

    func testLoadReadsTheUsersSettingsFile() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-retention-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = ClaudePaths(root: root)

        XCTAssertEqual(TranscriptRetention.load(paths: paths), .standard, "no file yet")

        try Data(#"{"cleanupPeriodDays": 60}"#.utf8).write(to: paths.settingsFile)
        XCTAssertEqual(TranscriptRetention.load(paths: paths).periodDays, 60)
    }

    // MARK: - The row

    private var timeLabel: SessionTimeLabel { SessionTimeLabel(now: now, calendar: SessionGrouper.defaultCalendar()) }

    func testARowInsideTheWindowSaysSo() {
        let session = SessionFactory.make(projectLabel: "Chatbrain", promptCount: 3, fileModified: daysAgo(27))
        let row = SessionRowPresentation(session: session, timeLabel: timeLabel, retention: retention)
        XCTAssertEqual(row.subtitle, "Chatbrain · 3 prompts · expires in 3 days")
        XCTAssertTrue(row.accessibilityLabel.hasSuffix("transcript expires in 3 days"))
        XCTAssertTrue(row.tooltip.contains("30 days after their last activity"))
        XCTAssertTrue(row.tooltip.contains("Resuming it resets the clock"))
    }

    /// Weeks away is not something to act on, so the row stays as it was.
    func testARowOutsideTheWindowIsUnchanged() {
        let session = SessionFactory.make(projectLabel: "Chatbrain", promptCount: 3, fileModified: daysAgo(5))
        let row = SessionRowPresentation(session: session, timeLabel: timeLabel, retention: retention)
        XCTAssertEqual(row.subtitle, "Chatbrain · 3 prompts")
        XCTAssertFalse(row.accessibilityLabel.contains("expires"))
        XCTAssertFalse(row.tooltip.contains("expires"))
    }

    // MARK: - The filter

    @MainActor
    private func makeStore(_ sessions: [SessionSummary]) -> SessionStore {
        let store = SessionStore(
            paths: ClaudePaths(root: FileManager.default.temporaryDirectory),
            cache: nil,
            retention: retention,
            now: { [now] in now }
        )
        store.setSessionsForTesting(sessions)
        return store
    }

    @MainActor
    func testExpiringOnlyFilter() {
        let store = makeStore([
            SessionFactory.make(id: "fresh", fileModified: daysAgo(2)),
            SessionFactory.make(id: "soon", fileModified: daysAgo(25)),
            SessionFactory.archive(id: "gone", endedAt: daysAgo(40)),
            SessionFactory.make(id: "overdue", fileModified: daysAgo(31)),
        ])

        XCTAssertEqual(store.filteredSessions.count, 4)
        XCTAssertFalse(store.hasActiveFilter)
        XCTAssertEqual(store.expiringSessions.map(\.id), ["soon", "overdue"])

        store.showExpiringOnly = true
        XCTAssertEqual(store.filteredSessions.map(\.id), ["soon", "overdue"])
        XCTAssertTrue(store.hasActiveFilter)
    }

    @MainActor
    func testExpiringFilterComposesWithFavoritesAndProject() {
        let store = makeStore([
            SessionFactory.make(id: "s1", projectLabel: "A", isFavorite: true, fileModified: daysAgo(25)),
            SessionFactory.make(id: "s2", projectLabel: "B", fileModified: daysAgo(26)),
            SessionFactory.make(id: "s3", projectLabel: "A", isFavorite: true, fileModified: daysAgo(1)),
        ])

        store.showExpiringOnly = true
        XCTAssertEqual(store.filteredSessions.map(\.id), ["s1", "s2"])

        store.showFavoritesOnly = true
        XCTAssertEqual(store.filteredSessions.map(\.id), ["s1"], "expiring AND favorite")

        store.showFavoritesOnly = false
        store.projectFilter = "B"
        XCTAssertEqual(store.filteredSessions.map(\.id), ["s2"])
    }

    @MainActor
    func testClearFiltersResetsExpiringOnly() {
        let store = makeStore([SessionFactory.make(id: "s1", fileModified: daysAgo(25))])
        store.showExpiringOnly = true
        store.clearFilters()
        XCTAssertFalse(store.showExpiringOnly)
        XCTAssertFalse(store.hasActiveFilter)
    }

    @MainActor
    func testTheStoreExposesTheExpiryForARow() throws {
        let store = makeStore([SessionFactory.make(id: "s1", fileModified: daysAgo(28))])
        let expiry = try XCTUnwrap(store.expiry(of: store.allSessions[0]))
        XCTAssertEqual(expiry.daysLeft, 2)
        XCTAssertNil(store.expiry(of: SessionFactory.archive(endedAt: now)))
    }
}
