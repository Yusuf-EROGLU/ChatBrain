import XCTest
@testable import Chatbrain

/// Which sessions get a green dot.
///
/// The interesting case is a **stale record whose pid has been recycled**. `kill(pid, 0)` only asks
/// whether some process holds that number, and macOS reuses numbers, so a session that ended long
/// ago would light up as running. Claude Code records `procStart`, which makes the record
/// verifiable.
final class LiveSessionsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-live-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("sessions", isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        root = nil
    }

    private var paths: ClaudePaths { ClaudePaths(root: root) }

    /// Writes `sessions/<pid>.json` the way Claude Code does.
    private func writeRecord(
        pid: pid_t,
        sessionId: String,
        procStart: String?,
        status: String = "idle"
    ) throws {
        var object: [String: Any] = [
            "pid": Int(pid),
            "sessionId": sessionId,
            "cwd": "/Users/ada.lovelace/Desktop/Proje",
            "status": status,
            "kind": "interactive",
            "entrypoint": "cli",
            "name": "proje-ab",
            "version": "2.1.220",
            "startedAt": 1_785_000_000_000,
        ]
        if let procStart { object["procStart"] = procStart }

        let data = try JSONSerialization.data(withJSONObject: object)
        try data.write(to: paths.sessionsDirectory.appendingPathComponent("\(pid).json"))
    }

    /// `ps -o lstart` format, as `procStart` uses.
    private func lstart(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter.string(from: date)
    }

    // MARK: - Reading procStart

    /// Measured on a real record: `"Mon Aug  3 11:47:14 2026"` — note the padded day.
    func testProcessStartIsReadInBothUTCAndLocalTime() throws {
        let candidates = LiveSessions.parseProcessStart("Mon Aug  3 11:47:14 2026")
        XCTAssertFalse(candidates.isEmpty)

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let asUTC = try XCTUnwrap(utc.date(from: DateComponents(
            year: 2026, month: 8, day: 3, hour: 11, minute: 47, second: 14
        )))
        XCTAssertTrue(candidates.contains { abs($0.timeIntervalSince(asUTC)) < 1 },
                      "the UTC reading is the one measured on a real machine")

        // Both readings are offered because nothing documents which one Claude Code writes.
        if TimeZone.current.secondsFromGMT() != 0 {
            XCTAssertEqual(candidates.count, 2)
        }
    }

    func testUnreadableProcessStartYieldsNothing() {
        XCTAssertTrue(LiveSessions.parseProcessStart("").isEmpty)
        XCTAssertTrue(LiveSessions.parseProcessStart("   ").isEmpty)
        XCTAssertTrue(LiveSessions.parseProcessStart("1785000000000").isEmpty)
        XCTAssertTrue(LiveSessions.parseProcessStart("yesterday").isEmpty)
    }

    // MARK: - Matching a record to a process

    func testAMatchingStartTimeIsAccepted() {
        let started = Date(timeIntervalSince1970: 1_785_000_000)
        for zone in [TimeZone(identifier: "UTC")!, TimeZone.current] {
            XCTAssertTrue(
                LiveSessions.processMatches(recordedStart: lstart(started, timeZone: zone),
                                            actualStart: started),
                "the \(zone.identifier) reading should match"
            )
        }
    }

    /// `procStart` has one-second granularity, so the comparison needs a small window.
    func testSubSecondDifferencesStillMatch() {
        let started = Date(timeIntervalSince1970: 1_785_000_000)
        let recorded = lstart(started, timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertTrue(LiveSessions.processMatches(recordedStart: recorded,
                                                  actualStart: started.addingTimeInterval(0.8)))
    }

    /// The bug this exists for: the pid is alive, but it belongs to something else now.
    func testARecycledPidIsRejected() {
        let sessionStarted = Date(timeIntervalSince1970: 1_785_000_000)
        let recorded = lstart(sessionStarted, timeZone: TimeZone(identifier: "UTC")!)
        // Something else picked up the number two hours later.
        let other = sessionStarted.addingTimeInterval(7200)

        XCTAssertFalse(LiveSessions.processMatches(recordedStart: recorded, actualStart: other))
    }

    /// Missing or unreadable information means "cannot tell", and an unverifiable record is kept.
    /// An older Claude Code that writes no `procStart` must not lose every green dot.
    func testUnverifiableRecordsAreKept() {
        let now = Date(timeIntervalSince1970: 1_785_000_000)
        XCTAssertTrue(LiveSessions.processMatches(recordedStart: nil, actualStart: now))
        XCTAssertTrue(LiveSessions.processMatches(recordedStart: "Mon Aug  3 11:47:14 2026", actualStart: nil))
        XCTAssertTrue(LiveSessions.processMatches(recordedStart: "not a date", actualStart: now))
    }

    // MARK: - Loading the directory

    /// This process is the one certainly-live pid a test can use, and its real start time is
    /// readable, so a correct record for it must survive the whole path.
    func testARecordForThisProcessIsLoaded() throws {
        let pid = getpid()
        let started = try XCTUnwrap(LiveSessions.startTime(of: pid),
                                   "the start time of our own process should be readable")
        try writeRecord(pid: pid, sessionId: "s1",
                        procStart: lstart(started, timeZone: TimeZone(identifier: "UTC")!),
                        status: "busy")

        let live = LiveSessions.load(paths: paths)
        XCTAssertEqual(live.count, 1)
        XCTAssertEqual(live["s1"]?.pid, pid)
        XCTAssertTrue(try XCTUnwrap(live["s1"]).isBusy)
    }

    /// A live pid with the wrong start time is exactly a recycled number, and must not appear.
    func testARecordWhosePidWasRecycledIsDropped() throws {
        let pid = getpid()
        let wrong = try XCTUnwrap(LiveSessions.startTime(of: pid)).addingTimeInterval(-86_400)
        try writeRecord(pid: pid, sessionId: "s1",
                        procStart: lstart(wrong, timeZone: TimeZone(identifier: "UTC")!))

        XCTAssertTrue(LiveSessions.load(paths: paths).isEmpty)
    }

    func testARecordWithoutProcStartIsStillLoaded() throws {
        try writeRecord(pid: getpid(), sessionId: "s1", procStart: nil)
        XCTAssertEqual(LiveSessions.load(paths: paths).count, 1)
    }

    func testADeadPidIsDropped() throws {
        // Reaped children and pid 0 are never alive; a very high number is not in use.
        try writeRecord(pid: 999_999, sessionId: "s1", procStart: nil)
        XCTAssertTrue(LiveSessions.load(paths: paths).isEmpty)
    }

    func testMalformedFilesAreSkippedRatherThanFailing() throws {
        try "not json".write(to: paths.sessionsDirectory.appendingPathComponent("1.json"),
                             atomically: true, encoding: .utf8)
        try JSONSerialization.data(withJSONObject: ["pid": Int(getpid())])
            .write(to: paths.sessionsDirectory.appendingPathComponent("2.json"))
        try JSONSerialization.data(withJSONObject: ["sessionId": "no-pid"])
            .write(to: paths.sessionsDirectory.appendingPathComponent("3.json"))

        XCTAssertTrue(LiveSessions.load(paths: paths).isEmpty)
    }

    /// Two records for one session collapse to one row rather than two green dots.
    func testOneSessionIdCannotProduceTwoEntries() throws {
        let pid = getpid()
        let started = try XCTUnwrap(LiveSessions.startTime(of: pid))
        let procStart = lstart(started, timeZone: TimeZone(identifier: "UTC")!)
        try writeRecord(pid: pid, sessionId: "same", procStart: procStart)
        // A second file naming the same session — written under a different pid filename.
        var object: [String: Any] = [
            "pid": Int(pid), "sessionId": "same", "procStart": procStart, "status": "idle",
        ]
        object["cwd"] = "/Users/ada.lovelace/Desktop/Proje"
        try JSONSerialization.data(withJSONObject: object)
            .write(to: paths.sessionsDirectory.appendingPathComponent("99999.json"))

        XCTAssertEqual(LiveSessions.load(paths: paths).count, 1)
    }

    func testMissingSessionsDirectoryIsNotAnError() {
        let empty = ClaudePaths(root: root.appendingPathComponent("nope", isDirectory: true))
        XCTAssertTrue(LiveSessions.load(paths: empty).isEmpty)
    }

    // MARK: - The "running only" filter

    @MainActor
    private func makeStore(_ sessions: [SessionSummary]) -> SessionStore {
        let store = SessionStore(paths: paths, cache: nil)
        store.setSessionsForTesting(sessions)
        return store
    }

    @MainActor
    func testLiveOnlyFilter() {
        let store = makeStore([
            SessionFactory.make(id: "s1", live: SessionFactory.live(busy: true, sessionId: "s1")),
            SessionFactory.make(id: "s2"),
            SessionFactory.make(id: "s3", live: SessionFactory.live(busy: false, sessionId: "s3")),
        ])

        XCTAssertEqual(store.filteredSessions.count, 3)
        XCTAssertFalse(store.hasActiveFilter)

        store.showLiveOnly = true
        XCTAssertEqual(store.filteredSessions.map(\.id), ["s1", "s3"])
        XCTAssertTrue(store.hasActiveFilter)
        XCTAssertEqual(store.liveSessions.count, 2)
    }

    /// Both busy and idle sessions are running; only one of them is mid-turn.
    @MainActor
    func testIdleSessionsCountAsRunning() {
        let store = makeStore([
            SessionFactory.make(id: "s1", live: SessionFactory.live(busy: false, sessionId: "s1")),
        ])
        store.showLiveOnly = true
        XCTAssertEqual(store.filteredSessions.map(\.id), ["s1"])
    }

    @MainActor
    func testLiveFilterComposesWithFavoritesAndProject() {
        let store = makeStore([
            SessionFactory.make(id: "s1", projectLabel: "A",
                                live: SessionFactory.live(busy: true, sessionId: "s1"),
                                isFavorite: true),
            SessionFactory.make(id: "s2", projectLabel: "B",
                                live: SessionFactory.live(busy: true, sessionId: "s2")),
            SessionFactory.make(id: "s3", projectLabel: "A", isFavorite: true),
        ])

        store.showLiveOnly = true
        XCTAssertEqual(store.filteredSessions.map(\.id), ["s1", "s2"])

        store.showFavoritesOnly = true
        XCTAssertEqual(store.filteredSessions.map(\.id), ["s1"], "running AND favorite")

        store.showFavoritesOnly = false
        store.projectFilter = "B"
        XCTAssertEqual(store.filteredSessions.map(\.id), ["s2"])
    }

    @MainActor
    func testClearFiltersResetsLiveOnly() {
        let store = makeStore([SessionFactory.make(id: "s1")])
        store.showLiveOnly = true
        store.clearFilters()
        XCTAssertFalse(store.showLiveOnly)
        XCTAssertFalse(store.hasActiveFilter)
    }
}
