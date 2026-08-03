import CryptoKit
import Foundation

/// The trimmed session input sent to the API.
///
/// Trimming is mandatory: one session measured holds 155 KB of raw text (including a single
/// 48 KB prompt). Sending all of it would be both expensive and pointless — what the session
/// was about is already clear from the opening prompts and the last reply.
///
/// What is sent: title, project path, branch, time range, the **first 3 and last 2 prompts**,
/// the **first and last reply text**, and Claude Code's own turn recap. Tool outputs, code
/// blocks, `thinking` blocks and file contents are not sent.
struct SessionDigest {
    /// Overall upper bound. Roughly 3,000 tokens.
    static let byteLimit = 12 * 1024
    /// Upper bound for one prompt or reply fragment.
    static let fieldLimit = 1500

    let text: String
    /// SHA256 of the input. Deciding whether a cached summary has gone stale rests on this.
    let fingerprint: String

    init(session: SessionSummary, turns: [TranscriptTurn]) {
        var lines: [String] = []

        lines.append("Title: \(session.title)")
        if let path = session.projectPath { lines.append("Project: \(path)") }
        if let branch = session.gitBranch { lines.append("Git branch: \(branch)") }
        if let range = Self.timeRange(session) { lines.append("Time: \(range)") }
        lines.append("Prompt count: \(session.promptCount)")
        if session.isArchive {
            lines.append("Note: The transcript was deleted; only the user's prompts remain.")
        }

        let prompts = turns.filter { $0.kind == .prompt }.map(\.text)
        let selected = Self.headAndTail(prompts, head: 3, tail: 2)
        if !selected.isEmpty {
            lines.append("")
            lines.append("--- The user's prompts ---")
            for (label, text) in selected {
                lines.append("[\(label)] \(Self.clip(text))")
            }
        }

        let replies = turns.filter { $0.kind == .reply }.map(\.text)
        let selectedReplies = Self.headAndTail(replies, head: 1, tail: 1)
        if !selectedReplies.isEmpty {
            lines.append("")
            lines.append("--- Claude's replies ---")
            for (label, text) in selectedReplies {
                lines.append("[\(label)] \(Self.clip(text))")
            }
        }

        if let recap = session.awaySummary ?? turns.last(where: { $0.kind == .recap })?.text {
            lines.append("")
            lines.append("--- Claude Code's own turn recap ---")
            lines.append(Self.clip(recap))
        }

        var joined = lines.joined(separator: "\n")
        if joined.utf8.count > Self.byteLimit {
            joined = Self.clipToBytes(joined, limit: Self.byteLimit)
        }

        text = joined
        fingerprint = Self.sha256(joined)
    }

    var byteCount: Int { text.utf8.count }

    // MARK: - Selection and trimming

    /// The first `head` items and the last `tail` items. Skipped middle items are noted with a
    /// label.
    static func headAndTail(
        _ items: [String],
        head: Int,
        tail: Int
    ) -> [(label: String, text: String)] {
        guard !items.isEmpty else { return [] }
        guard items.count > head + tail else {
            return items.enumerated().map { (label: "\($0.offset + 1)", text: $0.element) }
        }

        var result: [(label: String, text: String)] = []
        for index in 0..<head {
            result.append((label: "\(index + 1)", text: items[index]))
        }
        let skipped = items.count - head - tail
        result.append((label: "…", text: "(\(skipped) intermediate steps skipped)"))
        for index in (items.count - tail)..<items.count {
            result.append((label: "\(index + 1)", text: items[index]))
        }
        return result
    }

    static func clip(_ text: String) -> String {
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard collapsed.count > fieldLimit else { return collapsed }
        return String(collapsed.prefix(fieldLimit)) + "…"
    }

    /// Trims to a UTF-8 byte limit without cutting a multi-byte character in half.
    static func clipToBytes(_ text: String, limit: Int) -> String {
        var result = text
        while result.utf8.count > limit, !result.isEmpty {
            result = String(result.dropLast(max(1, (result.utf8.count - limit) / 4)))
        }
        return result + "\n…(trimmed)"
    }

    static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func timeRange(_ session: SessionSummary) -> String? {
        guard let started = session.startedAt else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime]
        guard let ended = session.endedAt else { return formatter.string(from: started) }
        return "\(formatter.string(from: started)) → \(formatter.string(from: ended))"
    }
}
