import Foundation

/// Extracts the **real human prompts** from `type: "user"` lines in a transcript.
///
/// Derived by scanning the 9 transcripts present in July 2026 (2,719 message lines). Measured
/// distribution: 732 tool-result lines, 118 string-content lines, 8 `isMeta` lines, 7 task
/// notifications. The critical observations:
///
/// - **"string means human, array means noise" is wrong.** Prompts with a pasted image arrive
///   in array form (`[text, image]`, `imagePasteIds: [1]`, `promptSource: "typed"`).
/// - **`isMeta` alone is not enough.** Slash-command echoes (`/clear`, `/model`, `/effort`)
///   are written with `isMeta: false`, so the prefix check is required.
/// - **`promptSource == "typed"` is the strongest signal.** None of the 85 measured examples
///   contained an embedded `<system-reminder>`. Present from 2.1.162 onward; because older
///   versions lack the field entirely, its absence is never grounds for rejection.
enum PromptFilter {
    /// Content starting with any of these prefixes is never a human prompt.
    static let rejectedPrefixes = [
        "<command-name>",
        "<command-message>",
        "<command-args>",
        "<local-command-stdout>",
        "<local-command-stderr>",
        "<local-command-caveat>",
        "<system-reminder>",
        "<task-notification>",
        "<user-prompt-submit-hook>",
        "<pre-tool-use-hook>",
        "<post-tool-use-hook>",
        "Caveat:",
        "This session is being continued from a previous conversation",
    ]

    /// Placeholder texts produced by Claude Code itself.
    static let rejectedPlaceholders = [
        "[Request interrupted by user",
        "[Image: source:",
        "[Pasted text #",
    ]

    /// Accepted `promptSource` values. `nil` covers older versions that lack the field.
    /// `"system"` is rejected: all 7 measured examples were `<task-notification>` bodies.
    static let acceptedPromptSources: Set<String> = ["typed", "suggestion_accepted"]

    /// Returns the cleaned text if the line is a real human prompt, otherwise `nil`.
    static func humanPrompt(from line: TranscriptLine) -> String? {
        guard line.type == "user" else { return nil }
        guard !line.isSidechain, !line.isMeta, !line.isCompactSummary else { return nil }
        guard !line.hasToolUseResult else { return nil }

        if let source = line.promptSource, !acceptedPromptSources.contains(source) {
            return nil
        }
        // In newer versions `origin.kind` gives an extra confirmation when present.
        if let origin = line.originKind, origin != "human" {
            return nil
        }

        guard let rawText = line.content.joinedText else { return nil }
        return clean(rawText)
    }

    /// Strips wrapper blocks and decides whether the text is really human writing.
    ///
    /// Order matters: block stripping **first**, prefix checks **second**. That handles both
    /// lines containing nothing but a `<system-reminder>` (empty after stripping) and
    /// reminders appended to the end of a genuine prompt.
    static func clean(_ text: String) -> String? {
        var stripped = text
        for tag in ["system-reminder", "local-command-caveat"] {
            stripped = removeBlocks(tag: tag, in: stripped)
        }
        stripped = stripped.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !stripped.isEmpty else { return nil }
        for prefix in rejectedPrefixes where stripped.hasPrefix(prefix) { return nil }
        for placeholder in rejectedPlaceholders where stripped.hasPrefix(placeholder) { return nil }
        guard !isSlashCommand(stripped) else { return nil }
        return stripped
    }

    /// Is the text a slash-command invocation?
    ///
    /// Slash commands are usually written inside a `<command-name>` wrapper, but they can also
    /// appear as plain text: the only example in this machine's corpus is `type: "user"` with
    /// no `isMeta`, no `promptSource`, and `/compact` as the entire content. Checks that look
    /// at the wrapper missed it, and the command showed up in the session's prompt flow as if
    /// it were a question.
    ///
    /// The test is deliberately narrow: the first token must start with `/`, continue with a
    /// **lowercase** letter, and contain no further `/`. That rejects `/compact`, `/clear` and
    /// `/plugin:skill` while preserving genuine prompts containing paths, such as
    /// `/Users/ada/… take a look at this file`. The only remaining risk is a prompt starting
    /// with a single-segment path like `/tmp look`; the cost is that one prompt not appearing
    /// in the flow, the gain is removing command noise that repeats in every session.
    static func isSlashCommand(_ text: String) -> Bool {
        guard text.hasPrefix("/") else { return false }
        let firstToken = text
            .prefix { !$0.isWhitespace }
            .dropFirst()
        guard let first = firstToken.first, first.isLowercase else { return false }
        return firstToken.allSatisfy { character in
            character.isLowercase && character.isLetter
                || character.isNumber
                || character == "-"
                || character == "_"
                || character == ":"
        }
    }

    /// Removes `<tag>…</tag>` blocks, spanning line breaks and taking the shortest match.
    /// An unterminated block (truncated file) is left untouched; the prefix check catches
    /// that case.
    private static func removeBlocks(tag: String, in text: String) -> String {
        let open = "<\(tag)>"
        let close = "</\(tag)>"
        guard text.contains(open) else { return text }

        var result = ""
        var remainder = Substring(text)
        while let openRange = remainder.range(of: open) {
            guard let closeRange = remainder.range(of: close, range: openRange.upperBound..<remainder.endIndex) else {
                break
            }
            result += remainder[remainder.startIndex..<openRange.lowerBound]
            remainder = remainder[closeRange.upperBound...]
        }
        result += remainder
        return result
    }
}

/// A separate noise filter for the `display` field in `history.jsonl`.
///
/// Measured distribution across 2,125 lines: 850 slash commands (`/usage` 330, `/status` 151,
/// `/clear` 104, `/resume` 99), 171 paste placeholders, 10 images, 209 very short entries;
/// the remaining 1,644 lines are substantive prompts.
enum HistoryPromptFilter {
    static let minimumLength = 4

    static func substantive(display: String, pastedContent: String?) -> String? {
        let trimmed = display.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Paste placeholder: if the real content is still in `pastedContents`, use it.
        // (Some versions only write a `contentHash`, in which case it cannot be recovered.)
        if trimmed.hasPrefix("[Pasted text #") || trimmed.hasPrefix("[Image #") {
            guard let pastedContent else { return nil }
            let pasted = pastedContent.trimmingCharacters(in: .whitespacesAndNewlines)
            return pasted.count >= minimumLength ? pasted : nil
        }

        // The slash-command test is shared with the transcript filter so that genuine prompts
        // containing paths ("/Users/… take a look") are not discarded.
        guard !PromptFilter.isSlashCommand(trimmed) else { return nil }
        guard trimmed.count >= minimumLength else { return nil }
        return trimmed
    }
}
