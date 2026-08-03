import Foundation

/// A time heading in the list plus the sessions under it.
struct SessionGroup: Identifiable {
    /// Stable key, so SwiftUI can reuse rows.
    let id: String
    let title: String
    var sessions: [SessionSummary]
}

/// Splits sessions into time headings.
///
/// `now` and `calendar` are injectable: grouping depends on calendar boundaries, so the tests
/// run against a fixed "now" rather than the machine's clock.
struct SessionGrouper {
    /// Dates are formatted with a fixed English locale so that headings never depend on the
    /// machine's region settings — which also keeps the tests deterministic.
    static let locale = Locale(identifier: "en_US")

    let now: Date
    var calendar: Calendar

    init(now: Date = Date(), calendar: Calendar = SessionGrouper.defaultCalendar()) {
        self.now = now
        self.calendar = calendar
    }

    static func defaultCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.firstWeekday = 2 // Monday
        return calendar
    }

    /// Sessions already arrive newest-first, so groups form in first-seen order; no extra
    /// sorting is required.
    func group(_ sessions: [SessionSummary]) -> [SessionGroup] {
        var groups: [SessionGroup] = []
        var indexByKey: [String: Int] = [:]

        for session in sessions {
            let bucket = self.bucket(for: session)
            if let existing = indexByKey[bucket.key] {
                groups[existing].sessions.append(session)
            } else {
                indexByKey[bucket.key] = groups.count
                groups.append(SessionGroup(id: bucket.key, title: bucket.title, sessions: [session]))
            }
        }
        return groups
    }

    // MARK: - Bucket selection

    private func bucket(for session: SessionSummary) -> (key: String, title: String) {
        let date = session.sortDate
        guard date > Date.distantPast else { return ("undated", "Undated") }

        // Careful: `Calendar.isDateInToday` / `isDateInYesterday` use the system's **real**
        // clock, not the injected `now`. Relying on them made grouping untestable, so the
        // day comparison goes through `now` instead.
        if calendar.isDate(date, inSameDayAs: now) { return ("today", "Today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return ("yesterday", "Yesterday")
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) {
            return ("this-week", "This week")
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .month) {
            return ("this-month", "This month")
        }

        let components = calendar.dateComponents([.year, .month], from: date)
        let key = "\(components.year ?? 0)-\(components.month ?? 0)"
        return (key, Self.monthTitle(for: date, now: now, calendar: calendar))
    }

    /// Just the month name within the same year, month plus year otherwise.
    static func monthTitle(for date: Date, now: Date, calendar: Calendar) -> String {
        let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        return formatter(sameYear ? "MMMM" : "MMMM yyyy", calendar: calendar).string(from: date)
    }

    /// Formats are written out explicitly rather than going through
    /// `setLocalizedDateFormatFromTemplate`, which rewrites patterns according to locale
    /// preferences (it would turn `HH` into a 12-hour `h a`). The list is narrow, so a
    /// 24-hour clock and a compact day/month order are deliberate choices.
    static func formatter(_ format: String, calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.dateFormat = format
        return formatter
    }
}

/// The time label on the trailing edge of a row. The group heading already provides the
/// context, so the shortest possible form is used.
struct SessionTimeLabel {
    let now: Date
    var calendar: Calendar

    init(now: Date = Date(), calendar: Calendar = SessionGrouper.defaultCalendar()) {
        self.now = now
        self.calendar = calendar
    }

    func text(for session: SessionSummary) -> String {
        let date = session.sortDate
        guard date > Date.distantPast else { return "—" }

        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)
        let isTodayOrYesterday = calendar.isDate(date, inSameDayAs: now)
            || (yesterday.map { calendar.isDate(date, inSameDayAs: $0) } ?? false)

        let format: String
        if isTodayOrYesterday {
            format = "HH:mm"
        } else if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) {
            format = "EEE HH:mm"
        } else if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            format = "d MMM"
        } else {
            format = "d MMM yyyy"
        }
        return SessionGrouper.formatter(format, calendar: calendar).string(from: date)
    }
}
