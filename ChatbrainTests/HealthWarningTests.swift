import XCTest
@testable import Chatbrain

/// What the app tells the user when it is working, but working worse.
///
/// These conditions were being collected into `IndexStats` and thrown away. The one that matters
/// most is a missing cache: search silently drops from "every prompt in every session" to the title
/// and the first and last prompt, which looks exactly like search being bad rather than degraded.
final class HealthWarningTests: XCTestCase {
    private func stats(cacheWriteError: String? = nil, failedCount: Int = 0) -> IndexStats {
        var stats = IndexStats()
        stats.cacheWriteError = cacheWriteError
        stats.failedCount = failedCount
        return stats
    }

    func testNothingToReportWhenEverythingWorks() {
        XCTAssertTrue(SessionStore.healthWarnings(cacheAvailable: true, stats: stats()).isEmpty)
    }

    func testMissingCacheIsReported() {
        XCTAssertEqual(
            SessionStore.healthWarnings(cacheAvailable: false, stats: stats()),
            [.cacheUnavailable]
        )
    }

    func testWriteFailureIsReported() {
        XCTAssertEqual(
            SessionStore.healthWarnings(cacheAvailable: true, stats: stats(cacheWriteError: "disk full")),
            [.cacheWriteFailed("disk full")]
        )
    }

    /// With no cache there is nothing to fail to write, so reporting both would be noise that
    /// contradicts itself.
    func testAMissingCacheDoesNotAlsoReportAWriteFailure() {
        let warnings = SessionStore.healthWarnings(
            cacheAvailable: false,
            stats: stats(cacheWriteError: "disk full")
        )
        XCTAssertEqual(warnings, [.cacheUnavailable])
    }

    func testUnreadableTranscriptsAreReportedAlongsideACacheProblem() {
        let warnings = SessionStore.healthWarnings(
            cacheAvailable: false,
            stats: stats(failedCount: 3)
        )
        XCTAssertEqual(warnings, [.cacheUnavailable, .unreadableTranscripts(3)])
        XCTAssertEqual(warnings.first?.summary, "Search is limited",
                       "the most serious problem comes first, because the footer shows only one")
    }

    func testTranscriptCountIsSingularForOne() {
        XCTAssertEqual(SessionStore.HealthWarning.unreadableTranscripts(1).summary,
                       "1 unreadable transcript")
        XCTAssertEqual(SessionStore.HealthWarning.unreadableTranscripts(2).summary,
                       "2 unreadable transcripts")
    }

    /// Every warning has to say what it means for the user, not just what failed. A cause with no
    /// consequence is the silent-degradation bug in a longer sentence.
    func testEveryWarningExplainsItsConsequence() {
        let all: [SessionStore.HealthWarning] = [
            .cacheUnavailable,
            .cacheWriteFailed("disk full"),
            .unreadableTranscripts(2),
        ]
        for warning in all {
            XCTAssertFalse(warning.summary.isEmpty)
            XCTAssertFalse(warning.cause.isEmpty)
            XCTAssertFalse(warning.consequence.isEmpty)
            XCTAssertGreaterThan(warning.consequence.count, warning.summary.count,
                                 "the consequence is the part worth reading")
        }
        // The one the user is most likely to misread as "search is broken".
        XCTAssertTrue(SessionStore.HealthWarning.cacheUnavailable.consequence.contains("Search covers"))
    }

    // MARK: - Through a real store

    @MainActor
    func testAStoreWithoutACacheReportsIt() {
        let store = SessionStore(
            paths: ClaudePaths(root: URL(fileURLWithPath: "/tmp/chatbrain-none")),
            cache: nil
        )
        XCTAssertFalse(store.isCacheAvailable)
        XCTAssertEqual(store.healthWarnings, [.cacheUnavailable])
    }

    @MainActor
    func testAStoreWithACacheReportsNothing() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-health-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let cache = try XCTUnwrap(SessionCache.open(directory: directory))
        let store = SessionStore(
            paths: ClaudePaths(root: URL(fileURLWithPath: "/tmp/chatbrain-none")),
            cache: cache
        )
        XCTAssertTrue(store.isCacheAvailable)
        XCTAssertTrue(store.healthWarnings.isEmpty)
    }
}
