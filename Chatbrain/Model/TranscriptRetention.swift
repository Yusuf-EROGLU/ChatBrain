import Foundation

/// How long Claude Code keeps a transcript, and when a given session's runs out.
///
/// Claude Code deletes a transcript `cleanupPeriodDays` after its **last activity** — not after
/// it was created. Measured on this machine (2026-08-27): two transcripts born in early June, 84
/// and 83 days old, survived that morning's cleanup because they had been resumed since (last
/// modified 7 and 27 days earlier), while every file on disk had been modified within the last
/// 30 days. So the clock is the file's modification date, and resuming a session resets it.
///
/// Only the transcript goes; the prompts stay in `history.jsonl` and the session lives on as an
/// archive row (`○`). What is lost is everything else — replies, recaps, durations, the full
/// prompt list — which is exactly what makes a session worth going back to.
///
/// The period is read from `~/.claude/settings.json`. Nothing is written there; when the key is
/// absent or unusable Claude Code's own default of 30 days applies.
///
/// Read from Claude Code 2.1.247 itself, not guessed: the cutoff is `now − cleanupPeriodDays × 24 h`,
/// a transcript is deleted when its `stat().mtime` is older than that, and **`cleanupPeriodDays: 0`
/// switches the cleanup off** — the sweep returns before looking at a single file.
struct TranscriptRetention: Equatable {
    /// Days of inactivity after which Claude Code deletes the transcript. `nil` when the cleanup
    /// is switched off, in which case nothing ever expires.
    let periodDays: Int?

    /// Claude Code's default when `cleanupPeriodDays` is not set.
    static let defaultPeriodDays = 30

    /// A session inside this many days of deletion counts as expiring soon.
    ///
    /// A week: long enough to notice on a normal working rhythm, short enough that the filter
    /// does not fill up with sessions nobody needs to act on yet.
    static let warningDays = 7

    /// The retention with no settings file at all.
    static let standard = TranscriptRetention(periodDays: defaultPeriodDays)
    /// `cleanupPeriodDays: 0` — Claude Code never deletes a transcript.
    static let disabled = TranscriptRetention(periodDays: nil)

    var isDisabled: Bool { periodDays == nil }

    // MARK: - Reading the setting

    /// Reads `cleanupPeriodDays` from the user's settings file, falling back to the default.
    static func load(paths: ClaudePaths) -> TranscriptRetention {
        guard let data = try? Data(contentsOf: paths.settingsFile),
              let retention = fromSettings(data)
        else { return .standard }
        return retention
    }

    /// The retention a settings file asks for, or `nil` when it does not set one.
    ///
    /// Zero is the documented-in-code way to switch the cleanup off. Anything else that is not a
    /// positive whole number is treated as unset: Claude Code validates its settings and skips the
    /// cleanup when they fail, so there is nothing sensible to warn about.
    static func fromSettings(_ data: Data) -> TranscriptRetention? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let number = object["cleanupPeriodDays"] as? NSNumber
        else { return nil }
        let value = number.doubleValue
        if value == 0 { return .disabled }
        guard value >= 1, value == value.rounded() else { return nil }
        return TranscriptRetention(periodDays: Int(value))
    }

    // MARK: - Expiry of one session

    /// When this session's transcript is due to be deleted, or `nil` if there is nothing to
    /// delete — the cleanup is off, the session is archive-only, or its modification date is
    /// unknown.
    func expiry(of session: SessionSummary, now: Date) -> TranscriptExpiry? {
        guard let periodDays, !session.isArchive, let modified = session.fileModified else { return nil }
        let date = modified.addingTimeInterval(TimeInterval(periodDays) * TranscriptExpiry.day)
        return TranscriptExpiry(date: date, now: now)
    }
}

/// The deletion date of one transcript, and how far off it is.
struct TranscriptExpiry: Equatable {
    static let day: TimeInterval = 24 * 60 * 60

    /// When Claude Code will remove the transcript.
    let date: Date
    /// Whole days left, rounded **down** and never negative.
    ///
    /// Down rather than to the nearest: a deletion warning should understate the time left, not
    /// overstate it. Zero also covers a transcript already past its date — the cleanup only runs
    /// when Claude Code starts, so a file can outlive its deadline by a while.
    let daysLeft: Int
    /// Inside the warning window — see `TranscriptRetention.warningDays`.
    let isSoon: Bool

    init(date: Date, now: Date) {
        self.date = date
        let remaining = date.timeIntervalSince(now)
        daysLeft = max(0, Int((remaining / Self.day).rounded(.down)))
        isSoon = remaining <= TimeInterval(TranscriptRetention.warningDays) * Self.day
    }

    /// For the row subtitle: `expires today` / `expires tomorrow` / `expires in N days`.
    var label: String {
        switch daysLeft {
        case 0: return "expires today"
        case 1: return "expires tomorrow"
        default: return "expires in \(daysLeft) days"
        }
    }
}
