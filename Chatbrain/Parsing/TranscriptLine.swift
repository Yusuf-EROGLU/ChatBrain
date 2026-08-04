import Foundation

/// A tolerant envelope around one transcript line.
///
/// `Codable` is deliberately avoided: the format is undocumented, the line types are
/// heterogeneous, and **version drift happens even inside a single file** (measured example:
/// `3fd9a1c8.jsonl` spans 2.1.162 → 2.1.187). So we keep the raw dictionary and read every
/// field individually, tolerating absence. Unknown fields and unknown line types are not
/// errors — they are normal.
struct TranscriptLine {
    let raw: [String: Any]

    init(raw: [String: Any]) {
        self.raw = raw
    }

    // MARK: - Line type

    var type: String? { raw["type"] as? String }
    var subtype: String? { raw["subtype"] as? String }

    // MARK: - Identity

    /// The line's own identifier.
    var uuid: String? { raw["uuid"] as? String }
    var parentUuid: String? { raw["parentUuid"] as? String }

    // A `sessionId` accessor used to live here, with a long comment about the `session_id`
    // (snake_case) trap. It was removed because **nothing read it**: identity comes from the
    // filename in `TranscriptParser`, so neither in-line field is consulted at all. An unused
    // accessor made it look as though the trap were handled by reading the right field, when it is
    // really avoided by reading neither. The measurement now lives where identity is decided.
    // Found by a mutation round: pointing this accessor at `session_id` broke no test, because no
    // code path reached it.

    // MARK: - Flags

    var isSidechain: Bool { raw["isSidechain"] as? Bool ?? false }
    var isMeta: Bool { raw["isMeta"] as? Bool ?? false }
    var isCompactSummary: Bool { raw["isCompactSummary"] as? Bool ?? false }
    var isApiErrorMessage: Bool { raw["isApiErrorMessage"] as? Bool ?? false }

    /// `nil` (older versions), `"typed"`, `"system"` or `"suggestion_accepted"`.
    var promptSource: String? { raw["promptSource"] as? String }

    /// `origin.kind` found in newer versions (2.1.186+): `"human"` / `"task-notification"`.
    var originKind: String? { (raw["origin"] as? [String: Any])?["kind"] as? String }

    /// Populated on tool-result lines; never on real user prompts.
    var hasToolUseResult: Bool { raw["toolUseResult"] != nil }

    // MARK: - Context

    var cwd: String? { raw["cwd"] as? String }
    var gitBranch: String? { (raw["gitBranch"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    var version: String? { raw["version"] as? String }
    var slug: String? { raw["slug"] as? String }

    /// ISO8601 with milliseconds and `Z`. Seven line types **never** carry this field
    /// (`mode`, `last-prompt`, `permission-mode`, `ai-title`, `agent-name`, `custom-title`,
    /// `file-history-snapshot`), so it is never treated as required.
    var timestampString: String? { raw["timestamp"] as? String }

    // MARK: - Message

    private var message: [String: Any]? { raw["message"] as? [String: Any] }
    var messageRole: String? { message?["role"] as? String }

    /// If this is `"<synthetic>"` the line is an API error message produced by Claude Code.
    var messageModel: String? { message?["model"] as? String }

    var content: MessageContent {
        guard let value = message?["content"] else { return .absent }
        if let text = value as? String { return .text(text) }
        if let array = value as? [Any] {
            return .blocks(array.compactMap { element in
                guard let dictionary = element as? [String: Any] else { return nil }
                return ContentBlock(
                    type: dictionary["type"] as? String ?? "",
                    text: dictionary["text"] as? String,
                    thinking: dictionary["thinking"] as? String,
                    toolName: dictionary["name"] as? String
                )
            })
        }
        return .absent
    }

    // MARK: - Payloads of metadata lines

    var aiTitle: String? { nonEmpty(raw["aiTitle"]) }
    var customTitle: String? { nonEmpty(raw["customTitle"]) }
    var agentName: String? { nonEmpty(raw["agentName"]) }
    var lastPrompt: String? { nonEmpty(raw["lastPrompt"]) }
    var mode: String? { nonEmpty(raw["mode"]) }
    var permissionMode: String? { nonEmpty(raw["permissionMode"]) }

    /// Plain-text body of `system` lines (for `away_summary`, `local_command`,
    /// `compact_boundary`).
    var systemContent: String? { nonEmpty(raw["content"]) }

    /// Turn duration from a `system/turn_duration` line.
    var durationMs: Int? { (raw["durationMs"] as? NSNumber)?.intValue }
    var messageCount: Int? { (raw["messageCount"] as? NSNumber)?.intValue }

    private func nonEmpty(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return string
    }
}

enum MessageContent {
    case text(String)
    case blocks([ContentBlock])
    case absent

    /// Only the `text` blocks joined together. `thinking` and `tool_use` blocks are dropped.
    var joinedText: String? {
        switch self {
        case .text(let value):
            return value
        case .blocks(let blocks):
            let texts = blocks.compactMap { block -> String? in
                guard block.type == "text", let text = block.text, !text.isEmpty else { return nil }
                return text
            }
            return texts.isEmpty ? nil : texts.joined(separator: "\n")
        case .absent:
            return nil
        }
    }

    var isBlocks: Bool {
        if case .blocks = self { return true }
        return false
    }
}

struct ContentBlock {
    let type: String
    let text: String?
    let thinking: String?
    let toolName: String?
}

/// Parses transcript timestamps.
///
/// Timestamps are **not monotonic** — 8 of the 9 files measured contain out-of-order lines
/// (usually by 1 ms, occasionally by seconds). So we use the file's `min` and `max` rather
/// than "the timestamp of the last line".
struct TimestampParser {
    private let withFraction: ISO8601DateFormatter
    private let withoutFraction: ISO8601DateFormatter

    init() {
        withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        withoutFraction = ISO8601DateFormatter()
        withoutFraction.formatOptions = [.withInternetDateTime]
    }

    func date(from string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        return withFraction.date(from: string) ?? withoutFraction.date(from: string)
    }
}
