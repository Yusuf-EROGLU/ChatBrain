import Foundation

/// Everything the detail view needs about one session.
struct SessionDetail {
    let session: SessionSummary
    var summary: LocalSummary = .empty
    /// The ordered conversation flow. For archive sessions it is built from the prompts in
    /// `history.jsonl`.
    var turns: [TranscriptTurn] = []

    var turnCount = 0
    var compactBoundaryCount = 0
    var apiErrorCount = 0
    var claudeVersions: [String] = []
    /// Only the head and tail of a very large file were read; the flow may be incomplete.
    var isPartial = false
    /// How long parsing the transcript took.
    var loadDuration: TimeInterval = 0

    var prompts: [TranscriptTurn] { turns.filter { $0.kind == .prompt } }
    var lastReply: TranscriptTurn? { turns.last { $0.kind == .reply } }

    /// The command copied to the clipboard to return to the session in a terminal.
    /// Defined on `SessionSummary` so a list row can copy it without parsing the transcript.
    var resumeCommand: String { session.resumeCommand }
}
