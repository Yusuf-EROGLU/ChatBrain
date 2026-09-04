import Foundation

/// The texts to display for one row.
///
/// Kept apart from the view: it can be covered by unit tests, and the `--rows` diagnostic can
/// print exactly what the UI prints without duplicating the logic.
struct SessionRowPresentation {
    let title: String
    /// `project · N prompts · state · branch`
    let subtitle: String
    let timeLabel: String
    let statusKind: StatusKind
    let tooltip: String
    /// What a screen reader reads for the row — facts only, no click hints.
    let accessibilityLabel: String

    enum StatusKind {
        /// A session running right now.
        case liveBusy
        case liveIdle
        /// A session whose transcript is still on disk — full detail available.
        case transcript
        /// Transcript deleted, only the prompt history remains.
        case archive

        var symbol: String {
            switch self {
            case .liveBusy, .liveIdle: return "●"
            case .transcript: return "◆"
            case .archive: return "○"
            }
        }
    }

    /// `retention` decides whether the row warns that its transcript is about to be deleted; the
    /// moment it is judged against is `timeLabel.now`, so the whole row reads one clock.
    init(
        session: SessionSummary,
        timeLabel: SessionTimeLabel = SessionTimeLabel(),
        retention: TranscriptRetention = .standard
    ) {
        title = session.displayTitle
        self.timeLabel = timeLabel.text(for: session)
        statusKind = Self.statusKind(for: session)
        let expiry = retention.expiry(of: session, now: timeLabel.now)
        subtitle = Self.subtitle(for: session, statusKind: statusKind, expiry: expiry)
        tooltip = Self.tooltip(for: session, expiry: expiry, retention: retention)
        accessibilityLabel = Self.accessibilityLabel(for: session, expiry: expiry)
    }

    static func statusKind(for session: SessionSummary) -> StatusKind {
        if let live = session.live { return live.isBusy ? .liveBusy : .liveIdle }
        return session.isArchive ? .archive : .transcript
    }

    /// `expiry` only shows when it is close: a date weeks away is not something to act on, and
    /// printing it on every row would bury the ones that matter.
    static func subtitle(
        for session: SessionSummary,
        statusKind: StatusKind,
        expiry: TranscriptExpiry? = nil
    ) -> String {
        var parts: [String] = [session.displayProjectLabel]

        if session.promptCount > 0 {
            parts.append(session.promptCount == 1 ? "1 prompt" : "\(session.promptCount) prompts")
        }

        switch statusKind {
        case .liveBusy:
            parts.append("working")
        case .liveIdle:
            parts.append("open")
        case .archive:
            parts.append("archived")
        case .transcript:
            if let duration = formattedDuration(session.totalDurationMs) {
                parts.append(duration)
            }
        }

        // The main branch carries no information; only a branch being worked on is shown.
        if let branch = session.gitBranch, !Self.uninterestingBranches.contains(branch) {
            parts.append(branch)
        }
        if let expiry, expiry.isSoon {
            parts.append(expiry.label)
        }
        return parts.joined(separator: " · ")
    }

    static let uninterestingBranches: Set<String> = ["master", "main", "HEAD"]

    static func formattedDuration(_ milliseconds: Int) -> String? {
        guard milliseconds > 0 else { return nil }
        let totalMinutes = milliseconds / 60_000
        if totalMinutes >= 60 { return "\(totalMinutes / 60)h \(totalMinutes % 60)m" }
        if totalMinutes >= 1 { return "\(totalMinutes)m" }
        return "\(max(1, milliseconds / 1000))s"
    }

    /// What the row's own click does, spelled out. The click copies rather than opens, which is
    /// the opposite of the usual list convention, so the affordance is stated explicitly — and a
    /// double click is not something anyone discovers by accident.
    static let clickHint = "Click to copy the resume command"
    static let doubleClickHint = "Double-click to open the session in a terminal"
    static let menuHint = "⋯ for details and more"

    /// What a screen reader says for the row.
    ///
    /// Separate from `tooltip` on purpose. The tooltip ends with the click hints, which a sighted
    /// user reads once and then ignores; read aloud on every row they would bury the content. This
    /// is the facts only, in the order they matter: what it is about, where, how much, and whether
    /// it is running.
    static func accessibilityLabel(for session: SessionSummary, expiry: TranscriptExpiry? = nil) -> String {
        var parts = [session.displayTitle, session.displayProjectLabel]

        switch statusKind(for: session) {
        case .liveBusy: parts.append("running, working")
        case .liveIdle: parts.append("running")
        case .archive: parts.append("archived, transcript deleted")
        case .transcript: break
        }

        if session.promptCount > 0 {
            parts.append(session.promptCount == 1 ? "1 prompt" : "\(session.promptCount) prompts")
        }
        if session.isPartialScan {
            parts.append("prompt count is a lower bound")
        }
        if session.isFavorite { parts.append("favorite") }
        if session.isRenamed { parts.append("renamed in Chatbrain") }
        if session.isProjectMoved { parts.append("project folder changed in Chatbrain") }
        if let expiry, expiry.isSoon { parts.append("transcript \(expiry.label)") }

        return parts.joined(separator: ", ")
    }

    /// What the expiry means and what to do about it. Only on rows inside the warning window —
    /// the subtitle says *when*, this says *why* and *how to stop it*.
    static func expiryHint(_ expiry: TranscriptExpiry, retention: TranscriptRetention) -> String {
        // An expiry only exists when the cleanup is on, so the period is there to print.
        let days = retention.periodDays ?? TranscriptRetention.defaultPeriodDays
        return "Claude Code deletes transcripts \(days) days after their last activity; "
            + "this one \(expiry.label). Resuming it resets the clock."
    }

    static func tooltip(
        for session: SessionSummary,
        expiry: TranscriptExpiry? = nil,
        retention: TranscriptRetention = .standard
    ) -> String {
        var lines = [session.displayTitle]
        if let path = session.projectPath { lines.append(path) }
        if session.isArchive {
            lines.append("Transcript deleted — only the prompt history remains.")
        }
        if session.isPartialScan {
            lines.append("Large file: only the head and tail were scanned.")
        }
        if let expiry, expiry.isSoon {
            lines.append(expiryHint(expiry, retention: retention))
        }
        if session.isProjectMoved {
            if let original = session.originalProjectPath {
                lines.append("Project folder set in Chatbrain (transcript records \(original)).")
            } else {
                lines.append("Project folder set in Chatbrain.")
            }
        }
        lines.append(clickHint)
        lines.append(doubleClickHint)
        lines.append(menuHint)
        return lines.joined(separator: "\n")
    }
}
