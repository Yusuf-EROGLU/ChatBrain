import XCTest
@testable import Chatbrain

final class FolderWatcherTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-watch-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("projects/-tmp-project", isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Path filter

    /// Under `~/.claude` there are folders that change often and have nothing to do with the
    /// list; they must not cause a refresh.
    func testRelevantPaths() {
        for path in [
            "/Users/x/.claude/history.jsonl",
            "/Users/x/.claude/projects/-tmp-p/aaa.jsonl",
            "/Users/x/.claude/projects/-tmp-p/aaa/subagents/agent-1.jsonl",
            "/Users/x/.claude/projects/-tmp-p/aaa/tool-results/b.txt",
            "/Users/x/.claude/sessions/1234.json",
            "/Users/x/.claude/projects",
            "/Users/x/.claude/sessions",
        ] {
            XCTAssertTrue(FolderWatcher.isRelevant(path), "should be considered relevant: \(path)")
        }
    }

    func testIrrelevantPaths() {
        for path in [
            "/Users/x/.claude/telemetry/1p_failed_events.json",
            "/Users/x/.claude/shell-snapshots/snapshot-zsh-1.sh",
            "/Users/x/.claude/paste-cache/abc",
            "/Users/x/.claude/settings.json",
            "/Users/x/.claude/file-history/abc/1.bak",
            "/Users/x/.claude/plugins/repos/x",
            "/Users/x/.claude/session-env/abc",
        ] {
            XCTAssertFalse(FolderWatcher.isRelevant(path), "should be considered irrelevant: \(path)")
        }
    }

    // MARK: - Throttling behaviour

    /// The first change must be reflected without waiting.
    func testFirstEventFiresImmediately() {
        let expectation = expectation(description: "the first event fires immediately")
        let watcher = FolderWatcher(root: directory, minimumInterval: 5) {
            expectation.fulfill()
        }
        watcher.simulateEventsForTesting(paths: ["\(directory.path)/projects/-tmp-proje/a.jsonl"])
        wait(for: [expectation], timeout: 0.5)
    }

    /// **The core issue:** an active Claude Code session writes continuously for minutes. A
    /// classic trailing-edge debounce fires "once the changes stop", so in that situation it
    /// never fires and the list is never updated.
    func testContinuousWritesKeepFiring() {
        let lock = NSLock()
        var fires = 0
        let watcher = FolderWatcher(root: directory, minimumInterval: 0.2) {
            lock.lock(); fires += 1; lock.unlock()
        }

        let deadline = Date().addingTimeInterval(0.9)
        var events = 0
        while Date() < deadline {
            watcher.simulateEventsForTesting(paths: ["\(directory.path)/projects/-tmp-proje/a.jsonl"])
            events += 1
            usleep(15_000)
        }
        usleep(300_000) // let the last scheduled fire run

        lock.lock()
        let fireCount = fires
        lock.unlock()

        XCTAssertGreaterThan(events, 20, "the test must produce enough events")
        XCTAssertGreaterThanOrEqual(fireCount, 3, "it must still refresh regularly under continuous writes")
        XCTAssertLessThan(fireCount, events / 3, "it must not refresh once per event")
    }

    /// Irrelevant paths must never fire.
    func testIrrelevantEventsDoNotFire() {
        let lock = NSLock()
        var fires = 0
        let watcher = FolderWatcher(root: directory, minimumInterval: 0.1) {
            lock.lock(); fires += 1; lock.unlock()
        }

        watcher.simulateEventsForTesting(paths: [
            "\(directory.path)/telemetry/a.json",
            "\(directory.path)/shell-snapshots/b.sh",
        ])
        usleep(300_000)

        lock.lock()
        XCTAssertEqual(fires, 0)
        lock.unlock()
        XCTAssertEqual(watcher.ignoredEventCount, 2)
    }

    // MARK: - Real FSEvents

    /// Not a simulated event but a real filesystem one: writing a file must fire the watcher.
    func testRealFileSystemEventTriggersCallback() {
        let expectation = expectation(description: "a real FSEvents event")
        expectation.assertForOverFulfill = false

        let watcher = FolderWatcher(root: directory, minimumInterval: 0.2, eventLatency: 0.1) {
            expectation.fulfill()
        }
        watcher.start()
        XCTAssertTrue(watcher.isRunning)
        defer { watcher.stop() }

        // A brief moment for the FSEvents stream to be set up.
        usleep(400_000)

        let file = directory.appendingPathComponent("projects/-tmp-project/new.jsonl")
        try? "{\"type\":\"user\"}\n".write(to: file, atomically: true, encoding: .utf8)

        wait(for: [expectation], timeout: 6)
    }

    func testStopEndsWatching() {
        let watcher = FolderWatcher(root: directory) {}
        watcher.start()
        XCTAssertTrue(watcher.isRunning)
        watcher.stop()
        XCTAssertFalse(watcher.isRunning)
    }

    /// Starting the same watcher twice must not create a second stream.
    func testStartIsIdempotent() {
        let watcher = FolderWatcher(root: directory) {}
        watcher.start()
        watcher.start()
        XCTAssertTrue(watcher.isRunning)
        watcher.stop()
    }

    // MARK: - Together with the store

    /// A real file change must update the list — live refresh, end to end.
    @MainActor
    func testStoreRefreshesOnRealFileChange() async throws {
        let paths = ClaudePaths(root: directory)
        let store = SessionStore(paths: paths, cache: nil)

        let projectDirectory = directory.appendingPathComponent("projects/-tmp-project", isDirectory: true)
        let firstLine = #"{"type":"user","promptSource":"typed","uuid":"u1","message":{"role":"user","content":"first session question"}}"#
        try (firstLine + "\n").write(
            to: projectDirectory.appendingPathComponent("aaaaaaaa-1111-2222-3333-444444444444.jsonl"),
            atomically: true, encoding: .utf8
        )

        store.loadIfNeeded()
        await store.waitForLoadForTesting()
        XCTAssertEqual(store.allSessions.count, 1)

        // Let the FSEvents stream come up.
        try await Task.sleep(for: .milliseconds(600))

        // A new session file: the watcher must see it and refresh the list.
        let secondLine = #"{"type":"user","promptSource":"typed","uuid":"u2","message":{"role":"user","content":"second session question"}}"#
        try (secondLine + "\n").write(
            to: projectDirectory.appendingPathComponent("bbbbbbbb-1111-2222-3333-444444444444.jsonl"),
            atomically: true, encoding: .utf8
        )

        // The target is 1-2 seconds; the test tolerates up to 8.
        let deadline = Date().addingTimeInterval(8)
        while store.allSessions.count < 2, Date() < deadline {
            try await Task.sleep(for: .milliseconds(150))
        }

        XCTAssertEqual(store.allSessions.count, 2, "the new session must appear in the list on its own")
        XCTAssertGreaterThan(store.watcherFireCount, 0, "the watcher must have fired")
        store.stopWatching()
    }

    /// A change arriving mid-scan must not be lost.
    @MainActor
    func testReloadRequestedDuringScanIsNotLost() async throws {
        let paths = ClaudePaths(root: directory)
        let store = SessionStore(paths: paths, cache: nil)

        store.reload()
        // A second request mid-scan: it must be recorded on the flag, not dropped.
        store.reload()
        await store.waitForLoadForTesting()

        // The second scan must have run too; wait for it to finish.
        let deadline = Date().addingTimeInterval(3)
        while store.isRefreshing, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(store.isRefreshing, "the pending refresh must have run and finished")
    }

    /// With no `~/.claude` the watcher must never be created.
    @MainActor
    func testWatcherIsNotStartedWithoutClaudeDirectory() async {
        let store = SessionStore(
            paths: ClaudePaths(root: URL(fileURLWithPath: "/tmp/chatbrain-definitely-missing")),
            cache: nil
        )
        store.loadIfNeeded()
        await store.waitForLoadForTesting()

        XCTAssertEqual(store.state, .claudeDirectoryMissing)
        XCTAssertEqual(store.watcherFireCount, 0)
    }
}
