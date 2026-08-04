import Foundation

/// A single step in the conversation flow.
///
/// Collected only for the detail view (`TranscriptParseOptions.detail`); holding the turns of
/// every session's flow in memory during an index build would be pointless.
struct TranscriptTurn: Identifiable {
    enum Kind {
        /// A prompt the user typed.
        case prompt
        /// Claude's reply text (`text` blocks; `thinking` and `tool_use` dropped).
        case reply
        /// `system/away_summary` — the recap Claude Code writes itself.
        case recap
        /// `system/compact_boundary` — the context was compacted.
        case compactBoundary
    }

    let id: Int
    let kind: Kind
    let text: String
    let timestamp: Date?
}

/// How much data the parser should collect.
struct TranscriptParseOptions {
    /// Collect the ordered, timestamped conversation flow.
    var collectTurns: Bool

    init(collectTurns: Bool = false) {
        self.collectTurns = collectTurns
    }

    /// Index build: the minimum needed for a list row.
    static let indexing = TranscriptParseOptions()
    /// Detail view: including the conversation flow.
    static let detail = TranscriptParseOptions(collectTurns: true)
}
