import XCTest
@testable import Chatbrain

final class SessionRowPresentationTests: XCTestCase {
    private let calendar = SessionGrouper.defaultCalendar()
    private var now: Date { SessionFactory.date(2026, 7, 28, 14, 0) }
    private var timeLabel: SessionTimeLabel { SessionTimeLabel(now: now, calendar: calendar) }

    private func present(_ session: SessionSummary) -> SessionRowPresentation {
        SessionRowPresentation(session: session, timeLabel: timeLabel)
    }

    // MARK: - Status marker

    func testStatusKindReflectsSessionNature() {
        XCTAssertEqual(
            SessionRowPresentation.statusKind(for: SessionFactory.make(live: SessionFactory.live(busy: true))),
            .liveBusy
        )
        XCTAssertEqual(
            SessionRowPresentation.statusKind(for: SessionFactory.make(live: SessionFactory.live(busy: false))),
            .liveIdle
        )
        XCTAssertEqual(
            SessionRowPresentation.statusKind(for: SessionFactory.make()),
            .transcript
        )
        XCTAssertEqual(
            SessionRowPresentation.statusKind(for: SessionFactory.archive(endedAt: now)),
            .archive
        )
    }

    /// A live session must not be marked as archived — being live takes precedence.
    func testLiveWinsOverArchive() {
        var session = SessionFactory.archive(endedAt: now)
        session.live = SessionFactory.live(busy: false)
        XCTAssertEqual(SessionRowPresentation.statusKind(for: session), .liveIdle)
    }

    // MARK: - Subtitle

    func testSubtitleForRunningSession() {
        let session = SessionFactory.make(
            projectLabel: "Chatbrain",
            promptCount: 3,
            live: SessionFactory.live(busy: true)
        )
        XCTAssertEqual(present(session).subtitle, "Chatbrain · 3 prompts · working")
    }

    func testSubtitleForIdleLiveSession() {
        let session = SessionFactory.make(projectLabel: "Daily", promptCount: 1, live: SessionFactory.live(busy: false))
        XCTAssertEqual(present(session).subtitle, "Daily · 1 prompt · open")
    }

    func testSubtitleForArchiveSession() {
        var session = SessionFactory.archive(endedAt: SessionFactory.date(2026, 6, 23), promptCount: 5)
        session.projectLabel = "AcmeCore"
        XCTAssertEqual(present(session).subtitle, "AcmeCore · 5 prompts · archived")
    }

    func testSubtitleShowsDurationForTranscriptSession() {
        let session = SessionFactory.make(
            projectLabel: "AcmeCore",
            promptCount: 8,
            totalDurationMs: 38 * 60_000 + 38_000
        )
        XCTAssertEqual(present(session).subtitle, "AcmeCore · 8 prompts · 38m")
    }

    /// `master` / `main` / `HEAD` carry no information, so they stay out of the subtitle.
    func testUninterestingBranchesAreOmitted() {
        for branch in ["master", "main", "HEAD"] {
            let session = SessionFactory.make(projectLabel: "P", promptCount: 1, gitBranch: branch)
            XCTAssertFalse(present(session).subtitle.contains(branch), "\(branch) should not be shown")
        }
    }

    func testFeatureBranchIsShown() {
        let session = SessionFactory.make(
            projectLabel: "AcmeCore",
            promptCount: 8,
            totalDurationMs: 38 * 60_000,
            gitBranch: "fix/cartTotalForDetail"
        )
        XCTAssertEqual(
            present(session).subtitle,
            "AcmeCore · 8 prompts · 38m · fix/cartTotalForDetail"
        )
    }

    func testZeroPromptCountIsOmitted() {
        let session = SessionFactory.make(projectLabel: "P", promptCount: 0, totalDurationMs: 0)
        XCTAssertEqual(present(session).subtitle, "P")
    }

    /// One prompt is singular, more than one is plural.
    func testPromptCountIsPluralized() {
        XCTAssertEqual(present(SessionFactory.make(promptCount: 1)).subtitle, "Project · 1 prompt")
        XCTAssertEqual(present(SessionFactory.make(promptCount: 2)).subtitle, "Project · 2 prompts")
    }

    // MARK: - Duration format

    func testDurationFormatting() {
        XCTAssertNil(SessionRowPresentation.formattedDuration(0))
        XCTAssertEqual(SessionRowPresentation.formattedDuration(20_000), "20s")
        XCTAssertEqual(SessionRowPresentation.formattedDuration(500), "1s", "half a second should still show")
        XCTAssertEqual(SessionRowPresentation.formattedDuration(2 * 60_000 + 49_000), "2m")
        XCTAssertEqual(SessionRowPresentation.formattedDuration(175 * 60_000), "2h 55m")
    }

    // MARK: - Tooltip

    func testTooltipIncludesPathAndArchiveWarning() {
        var session = SessionFactory.archive(endedAt: now)
        session.title = "a title"
        session.projectPath = "/Users/test/Desktop/Project"
        let tooltip = present(session).tooltip
        XCTAssertTrue(tooltip.contains("a title"))
        XCTAssertTrue(tooltip.contains("/Users/test/Desktop/Project"))
        XCTAssertTrue(tooltip.contains("Transcript deleted"))
    }

    func testTooltipMentionsPartialScan() {
        let session = SessionFactory.make(isPartialScan: true)
        XCTAssertTrue(present(session).tooltip.contains("head and tail"))
    }

    func testTooltipOmitsPathWhenUnknown() {
        let session = SessionFactory.make(projectPath: nil)
        XCTAssertFalse(present(session).tooltip.contains("/"))
    }
    // MARK: - What a screen reader reads

    /// The row's text is assembled from several views, so without one label it is read piece by
    /// piece. This is deliberately **not** the tooltip: the tooltip ends with click hints, useful
    /// once and noise on all 161 rows.
    func testAccessibilityLabelStatesTheFactsNotTheClickHints() {
        let session = SessionFactory.make(
            projectLabel: "AcmeCore",
            title: "Fix the flaky checkout test",
            promptCount: 11
        )
        let label = SessionRowPresentation.accessibilityLabel(for: session)

        XCTAssertTrue(label.contains("Fix the flaky checkout test"))
        XCTAssertTrue(label.contains("AcmeCore"))
        XCTAssertTrue(label.contains("11 prompts"))
        XCTAssertFalse(label.contains("Click"), "click hints belong in the tooltip, not read aloud")
        XCTAssertFalse(label.contains("⋯"))
    }

    func testAccessibilityLabelNamesTheRunningState() {
        let busy = SessionFactory.make(live: SessionFactory.live(busy: true))
        XCTAssertTrue(SessionRowPresentation.accessibilityLabel(for: busy).contains("running, working"))

        let idle = SessionFactory.make(live: SessionFactory.live(busy: false))
        let idleLabel = SessionRowPresentation.accessibilityLabel(for: idle)
        XCTAssertTrue(idleLabel.contains("running"))
        XCTAssertFalse(idleLabel.contains("working"))
    }

    /// An archived session has no transcript, and a screen reader user has no dot to look at.
    func testAccessibilityLabelExplainsAnArchivedSession() {
        let archive = SessionFactory.archive(endedAt: Date())
        XCTAssertTrue(SessionRowPresentation.accessibilityLabel(for: archive)
            .contains("archived, transcript deleted"))
    }

    func testAccessibilityLabelMentionsFavouriteAndRenamed() {
        var session = SessionFactory.make(isFavorite: true)
        session.applyCustomName("My name for it")
        let label = SessionRowPresentation.accessibilityLabel(for: session)

        XCTAssertTrue(label.hasPrefix("My name for it"), "the shown name comes first")
        XCTAssertTrue(label.contains("favorite"))
        XCTAssertTrue(label.contains("renamed in Chatbrain"))
    }

    /// A partial scan means the count is a lower bound, which the eye reads from the tooltip and a
    /// screen reader would otherwise never learn.
    func testAccessibilityLabelFlagsAPartialScan() {
        var session = SessionFactory.make(promptCount: 12)
        session.isPartialScan = true
        XCTAssertTrue(SessionRowPresentation.accessibilityLabel(for: session)
            .contains("lower bound"))
    }

    func testAccessibilityLabelOmitsAnEmptyPromptCount() {
        let session = SessionFactory.make(promptCount: 0)
        XCTAssertFalse(SessionRowPresentation.accessibilityLabel(for: session).contains("0 prompts"))
    }

}
