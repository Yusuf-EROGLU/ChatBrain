import Foundation

/// A session summary produced without touching the network.
struct LocalSummary: Equatable {
    enum Source: String {
        /// The turn recap Claude Code wrote itself (`system/away_summary`) — the best source.
        case recap
        /// Derived from the opening sentences of the last reply.
        case reply
        /// Derived from prompts alone (archive sessions, or sessions with no reply).
        case prompts
        /// Nothing to summarize was found.
        case none
    }

    let text: String
    let source: Source

    static let empty = LocalSummary(text: "", source: .none)
    var isEmpty: Bool { text.isEmpty }
}

/// Summarizes a session without touching the network.
///
/// The source order follows which data really is a summary:
///
/// 1. **`away_summary`** — Claude Code writes its own recap at the end of every turn, usually
///    as a full sentence in the shape "what was done + next step". We cannot do better than
///    that.
/// 2. **Last reply** — most sessions end with a concluding message from Claude, and its first
///    line is often a markdown heading stating the outcome directly ("## Milestone 5 complete
///    — …").
/// 3. **Prompts** — for archive sessions whose transcript was deleted, that is all we have.
enum LocalSummarizer {
    /// Upper bound for the summary — two or three lines in the panel.
    static let characterLimit = 320

    static func summarize(session: SessionSummary, turns: [TranscriptTurn]) -> LocalSummary {
        if let recap = session.awaySummary?.trimmed.nilIfEmpty
            ?? turns.last(where: { $0.kind == .recap })?.text.trimmed.nilIfEmpty {
            return LocalSummary(text: truncate(collapse(recap)), source: .recap)
        }

        if let reply = turns.last(where: { $0.kind == .reply })?.text,
           let derived = leadingSentences(of: reply) {
            return LocalSummary(text: derived, source: .reply)
        }

        if let fromPrompts = summarizeFromPrompts(session: session, turns: turns) {
            return LocalSummary(text: fromPrompts, source: .prompts)
        }

        return .empty
    }

    // MARK: - From prompts

    private static func summarizeFromPrompts(session: SessionSummary, turns: [TranscriptTurn]) -> String? {
        let prompts = turns.filter { $0.kind == .prompt }.map(\.text)
        let first = (prompts.first ?? session.firstPrompt)?.trimmed.nilIfEmpty
        let last = (prompts.last ?? session.lastPrompt)?.trimmed.nilIfEmpty

        guard let first else { return nil }
        let opening = collapse(first)

        // In a single-prompt session there is no point repeating the last prompt.
        guard let last, collapse(last) != opening else {
            return truncate(opening)
        }
        return truncate("\(opening)  →  \(collapse(last))")
    }

    // MARK: - From the reply text

    /// Takes the first meaningful sentences of a reply.
    ///
    /// Markdown heading markers and list bullets are dropped and code blocks are skipped — a
    /// summary starting with a snippet of code tells you nothing.
    static func leadingSentences(of reply: String) -> String? {
        var insideCodeFence = false
        var collected: [String] = []
        var length = 0

        for rawLine in reply.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)

            if line.hasPrefix("```") {
                insideCodeFence.toggle()
                continue
            }
            if insideCodeFence { continue }

            let stripped = stripMarkdownMarkers(line)
            guard stripped.count >= 3 else { continue }

            collected.append(stripped)
            length += stripped.count
            if length >= characterLimit { break }
        }

        guard !collected.isEmpty else { return nil }
        return truncate(collapse(collected.joined(separator: " ")))
    }

    /// Drops leading markdown markers (`#`, `-`, `*`, `>`, `•`) and inline emphasis markers.
    static func stripMarkdownMarkers(_ line: String) -> String {
        var text = line
        while let first = text.first, "#>-*•".contains(first) {
            text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        // Inline `**bold**` and `` `code` `` markers hurt readability.
        text = text.replacingOccurrences(of: "**", with: "")
        text = text.replacingOccurrences(of: "`", with: "")
        return text.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Helpers

    private static func collapse(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func truncate(_ text: String) -> String {
        TitleResolver.truncate(text, to: characterLimit)
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
