import XCTest
@testable import Chatbrain

final class SessionGrouperTests: XCTestCase {
    private let calendar = SessionGrouper.defaultCalendar()

    /// Tuesday, 28 July 2026, 14:00 — the Monday of that week is 27 July.
    private var now: Date { SessionFactory.date(2026, 7, 28, 14, 0) }
    private var grouper: SessionGrouper { SessionGrouper(now: now, calendar: calendar) }

    func testBucketsAreAssignedByCalendarBoundaries() {
        let sessions = [
            SessionFactory.make(title: "today", endedAt: SessionFactory.date(2026, 7, 28, 9, 30)),
            SessionFactory.make(title: "yesterday", endedAt: SessionFactory.date(2026, 7, 27, 18, 0)),
            SessionFactory.make(title: "this month", endedAt: SessionFactory.date(2026, 7, 3, 17, 10)),
            SessionFactory.make(title: "june", endedAt: SessionFactory.date(2026, 6, 25, 12, 0)),
            SessionFactory.make(title: "last year", endedAt: SessionFactory.date(2025, 11, 2, 12, 0)),
        ]
        let titles = grouper.group(sessions).map(\.title)
        XCTAssertEqual(titles, ["Today", "Yesterday", "This month", "June", "November 2025"])
    }

    /// A day in this week that is neither today nor yesterday falls into the "This week" bucket.
    /// This test also proves the `now` injection really works: `Calendar.isDateInToday` uses the
    /// system's real clock and would be useless here.
    func testThisWeekBucketAppearsMidWeek() {
        let friday = SessionFactory.date(2026, 7, 31, 14, 0)
        let grouper = SessionGrouper(now: friday, calendar: calendar)
        let sessions = [
            SessionFactory.make(title: "friday", endedAt: friday),
            SessionFactory.make(title: "thursday", endedAt: SessionFactory.date(2026, 7, 30, 10, 0)),
            SessionFactory.make(title: "monday", endedAt: SessionFactory.date(2026, 7, 27, 10, 0)),
        ]
        XCTAssertEqual(grouper.group(sessions).map(\.title), ["Today", "Yesterday", "This week"])
    }

    func testSameMonthDifferentDaysShareOneGroup() {
        let sessions = [
            SessionFactory.make(endedAt: SessionFactory.date(2026, 6, 25)),
            SessionFactory.make(endedAt: SessionFactory.date(2026, 6, 10)),
            SessionFactory.make(endedAt: SessionFactory.date(2026, 6, 1)),
        ]
        let groups = grouper.group(sessions)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].title, "June")
        XCTAssertEqual(groups[0].sessions.count, 3)
    }

    /// Groups must form in first-seen order; the input already arrives newest-first.
    func testGroupOrderFollowsInputOrder() {
        let sessions = [
            SessionFactory.make(endedAt: SessionFactory.date(2026, 6, 25)),
            SessionFactory.make(endedAt: SessionFactory.date(2026, 7, 28, 9, 0)),
            SessionFactory.make(endedAt: SessionFactory.date(2026, 5, 4)),
        ]
        XCTAssertEqual(grouper.group(sessions).map(\.title), ["June", "Today", "May"])
    }

    /// A session with no timestamp at all must land in its own bucket, not disappear.
    func testUndatedSessionsGetOwnBucket() {
        let sessions = [SessionFactory.make(startedAt: nil, endedAt: nil, fileModified: nil)]
        let groups = grouper.group(sessions)
        XCTAssertEqual(groups.map(\.title), ["Undated"])
        XCTAssertEqual(groups[0].sessions.count, 1)
    }

    func testEmptyInputProducesNoGroups() {
        XCTAssertTrue(grouper.group([]).isEmpty)
    }

    func testGroupIdentifiersAreStable() {
        let first = grouper.group([SessionFactory.make(endedAt: SessionFactory.date(2026, 6, 25))])
        let second = grouper.group([SessionFactory.make(endedAt: SessionFactory.date(2026, 6, 10))])
        XCTAssertEqual(first[0].id, second[0].id, "the same month must produce the same key")
    }

    /// Month names come from a pinned English locale, so headings never depend on the machine's
    /// region settings.
    func testMonthTitlesUsePinnedEnglishLocale() {
        XCTAssertEqual(
            SessionGrouper.monthTitle(for: SessionFactory.date(2026, 6, 1), now: now, calendar: calendar),
            "June"
        )
        XCTAssertEqual(
            SessionGrouper.monthTitle(for: SessionFactory.date(2025, 1, 1), now: now, calendar: calendar),
            "January 2025"
        )
    }

    // MARK: - Time label

    func testTimeLabelUsesA24HourClockForTodayAndYesterday() {
        let label = SessionTimeLabel(now: now, calendar: calendar)
        XCTAssertEqual(label.text(for: SessionFactory.make(endedAt: SessionFactory.date(2026, 7, 28, 9, 5))), "09:05")
        XCTAssertEqual(label.text(for: SessionFactory.make(endedAt: SessionFactory.date(2026, 7, 27, 18, 42))), "18:42")
    }

    func testTimeLabelUsesDayAndMonthWithinSameYear() {
        let label = SessionTimeLabel(now: now, calendar: calendar)
        XCTAssertEqual(label.text(for: SessionFactory.make(endedAt: SessionFactory.date(2026, 6, 23))), "23 Jun")
    }

    func testTimeLabelIncludesYearForOlderSessions() {
        let label = SessionTimeLabel(now: now, calendar: calendar)
        XCTAssertEqual(
            label.text(for: SessionFactory.make(endedAt: SessionFactory.date(2025, 11, 2))),
            "2 Nov 2025"
        )
    }

    func testTimeLabelForUndatedSession() {
        let label = SessionTimeLabel(now: now, calendar: calendar)
        XCTAssertEqual(label.text(for: SessionFactory.make(startedAt: nil, endedAt: nil, fileModified: nil)), "—")
    }
}
