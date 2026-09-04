import Foundation

/// Where the title came from. Not shown to the user, but needed for diagnostics and tests.
enum TitleSource: String {
    /// The name given via `/rename` (the `custom-title` line).
    case custom
    /// The title Claude Code generates itself (the `ai-title` line).
    case ai
    /// Derived from the first human prompt.
    case prompt
    /// From the `slug` field (first prompt plus two random words).
    case slug
    /// From the first substantive prompt in `history.jsonl` (archive sessions).
    case history
    /// The name the user typed inside Chatbrain. Beats every derived title.
    case renamed
    /// No source was found.
    case none
}

/// A session as represented by one row in the list.
struct SessionSummary: Identifiable {
    /// Session identifier (the UUID in the filename, or `sessionId` from `history.jsonl`).
    let id: String

    /// Absolute project path, resolved in this order: `cwd` → `history.jsonl.project` →
    /// folder-name matching. When the user has moved the session (`isProjectMoved`) this holds
    /// the **new** path; the derived one is kept in `originalProjectPath`.
    var projectPath: String?
    /// The short project name shown in the list — the last component of `projectPath`.
    var projectLabel: String

    /// The disambiguated label shown when two projects share a last component (e.g. an old and a
    /// new `YousicianCore`). Empty until stamped across the whole list by `ProjectDisambiguator`;
    /// `displayProjectLabel` falls back to `projectLabel` until then.
    var projectDisplayLabel: String = ""

    /// The path the transcript actually records, kept when the user has moved the session so the
    /// move can be shown ("was …") and undone.
    var originalProjectPath: String?
    /// Has the user reassigned this session's project folder inside Chatbrain?
    var isProjectMoved = false
    /// The transcript file; `nil` for archive sessions.
    var transcriptURL: URL?

    var title: String
    var titleSource: TitleSource

    var firstPrompt: String?
    var lastPrompt: String?
    /// The most recent turn recap Claude Code wrote itself, if any.
    var awaySummary: String?

    var promptCount: Int
    var assistantTextCount: Int
    var totalDurationMs: Int
    var gitBranch: String?
    var claudeVersions: [String]

    var startedAt: Date?
    var endedAt: Date?

    /// The name set with `/rename` **inside Claude Code** (the `custom-title` line), if any.
    ///
    /// Kept separately from the derived `title` so the detail view can state what Claude Code's
    /// own session list shows. `title` may well have been derived from the first prompt, which
    /// Claude Code never displays, so it cannot answer that question.
    var claudeCustomTitle: String?
    /// The title Claude Code generated for itself (the `ai-title` line), if any.
    var claudeAITitle: String?

    /// Transcript deleted; the session is known only from `history.jsonl`.
    var isArchive: Bool
    /// Extracted from a head+tail read; `promptCount` may be lower than the real number.
    var isPartialScan: Bool
    /// Information about a session running right now.
    var live: LiveSessionInfo?

    /// Has the user marked this session as a favorite? Stored in a separate `favorites`
    /// table rather than as a column here, because every scan rewrites `sessions` in full.
    var isFavorite = false

    /// The name the user gave this session inside Chatbrain, if any.
    ///
    /// Kept alongside the derived `title` rather than replacing it, so "reset name" can restore
    /// the original without re-parsing anything. Stored in the `custom_names` table for the same
    /// reason as favorites: every scan rewrites `sessions` in full.
    var customName: String?

    var fileSize: Int64?
    var fileModified: Date?

    /// Pre-folded text that search scans.
    ///
    /// Computed once while the index is built (`rebuildSearchBlob()`) so that long prompts are
    /// not re-folded on every keystroke. The same text is also written to the SQLite FTS5 table.
    var searchBlob: String = ""

    var isLive: Bool { live != nil }

    /// The label to show and group by: the disambiguated one when it has been computed, otherwise
    /// the plain last-component label.
    var displayProjectLabel: String { projectDisplayLabel.isEmpty ? projectLabel : projectDisplayLabel }

    /// Reassigns the project folder, or clears the reassignment when `path` is nil/empty.
    ///
    /// The derived path is stashed in `originalProjectPath` on the first move so "reset" and the
    /// "was …" note have something to show; clearing restores it. `projectLabel` and the search
    /// text follow the new path. `resumeCommand` reads `projectPath`, so the terminal `cd` moves
    /// with it automatically.
    mutating func applyProjectOverride(_ path: String?) {
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        guard let trimmed else {
            if let original = originalProjectPath {
                projectPath = original
                projectLabel = Self.label(forPath: original, fallback: projectLabel)
            }
            originalProjectPath = nil
            isProjectMoved = false
            rebuildSearchBlob()
            return
        }
        if originalProjectPath == nil { originalProjectPath = projectPath }
        projectPath = trimmed
        projectLabel = Self.label(forPath: trimmed, fallback: projectLabel)
        isProjectMoved = true
        rebuildSearchBlob()
    }

    /// The short label for a path: the last component, or `~` for the home folder.
    static func label(forPath path: String, fallback: String) -> String {
        if path.isEmpty { return fallback }
        if path == FileManager.default.homeDirectoryForCurrentUser.path { return "~" }
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }

    /// The name to show: what the user typed, otherwise the derived title.
    ///
    /// `title` deliberately keeps holding the **derived** title even after a rename. Stashing the
    /// old title away and overwriting `title` would mean carrying hidden state just so "reset
    /// name" could undo it; keeping the override separate makes clearing a name a one-liner and
    /// leaves nothing to get out of sync.
    var displayTitle: String { customName ?? title }

    /// Where `displayTitle` came from.
    var displayTitleSource: TitleSource { customName == nil ? titleSource : .renamed }

    var isRenamed: Bool { customName != nil }

    /// What Claude Code's own session list shows for this session, as far as the transcript says.
    ///
    /// `nil` means Claude Code recorded no title — either it never generated one, or the
    /// transcript is gone (archive sessions).
    var claudeCodeTitle: String? { claudeCustomTitle ?? claudeAITitle }

    /// Applies a user-typed name, or clears it. Empty and whitespace-only names clear.
    mutating func applyCustomName(_ name: String?) {
        customName = name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        rebuildSearchBlob()
    }

    /// The time used for sorting and grouping in the list.
    var sortDate: Date {
        endedAt ?? startedAt ?? fileModified ?? .distantPast
    }

    /// The command copied to the clipboard to return to the session in a terminal.
    ///
    /// Lives on the session rather than on `SessionDetail`: clicking a row copies this
    /// command, and that must not require parsing the transcript first.
    ///
    /// `claude --resume <id>` resolves the session globally — measured: a session recorded under
    /// one project folder resumes from any directory. So the `cd` is not needed to *find* the
    /// session; it is there to drop the terminal in the project's working directory, and it is what
    /// carries a reassigned folder (`applyProjectOverride`) through to the resumed session.
    var resumeCommand: String {
        let resume = "claude --resume \(id)"
        guard let projectPath else { return resume }
        return "cd \(Self.shellQuoted(projectPath)) && \(resume)"
    }

    /// Makes paths containing spaces or special characters safe for the shell
    /// (e.g. `~/Library/Application Support/…`).
    static func shellQuoted(_ path: String) -> String {
        guard path.contains(where: { !$0.isLetter && !$0.isNumber && $0 != "/" && $0 != "." && $0 != "-" && $0 != "_" })
        else { return path }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Short identifier — used in diagnostic output.
    var shortId: String { String(id.prefix(8)) }

    /// Upper bound for one prompt's contribution to the search text. The longest single prompt
    /// measured is 48 KB; leaving it unbounded would bloat the search text.
    static let searchFieldLimit = 4000

    /// Rebuilds the searchable text. Call it whenever the fields change.
    ///
    /// Only the first and last prompt are covered here; full-text search across **all** the
    /// prompts in a session goes through the FTS5 table.
    mutating func rebuildSearchBlob() {
        let fields: [String?] = [
            customName,
            title,
            projectLabel,
            gitBranch,
            firstPrompt.map { String($0.prefix(Self.searchFieldLimit)) },
            lastPrompt.map { String($0.prefix(Self.searchFieldLimit)) },
            awaySummary.map { String($0.prefix(Self.searchFieldLimit)) },
        ]
        searchBlob = SearchFold.fold(fields.compactMap { $0 }.joined(separator: "\n"))
    }
}

/// The rules for deriving a title for a session.
enum TitleResolver {
    static let maximumLength = 80

    /// Priority order: `/rename` → the title Claude Code generated → first human prompt →
    /// `slug` → first prompt from `history.jsonl`.
    ///
    /// The first prompt comes before `slug` because a slug has the shape "first prompt plus two
    /// random words" (`lutfen-kritiklere-once-vererek-glittery-allen`), so the prompt itself is
    /// always more informative.
    static func resolve(
        customTitle: String?,
        aiTitle: String?,
        firstPrompt: String?,
        slug: String?,
        historyPrompt: String?
    ) -> (title: String, source: TitleSource) {
        if let value = clean(customTitle) { return (value, .custom) }
        if let value = clean(aiTitle) { return (value, .ai) }
        if let value = summarize(firstPrompt) { return (value, .prompt) }
        if let value = clean(slug) { return (value, .slug) }
        if let value = summarize(historyPrompt) { return (value, .history) }
        return ("Untitled session", .none)
    }

    private static func clean(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Reduces a multi-line prompt to a single-line title.
    /// Markdown heading markers and list bullets are dropped, whitespace is collapsed.
    static func summarize(_ prompt: String?) -> String? {
        guard let prompt else { return nil }
        let firstMeaningfulLine = prompt
            .split(separator: "\n", omittingEmptySubsequences: true)
            .lazy
            .map { line -> String in
                var text = line.trimmingCharacters(in: .whitespaces)
                while let first = text.first, "#>-*•".contains(first) {
                    text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
                }
                return text
            }
            .first { $0.count >= 3 }

        guard let line = firstMeaningfulLine else { return nil }
        let collapsed = line.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return truncate(collapsed, to: maximumLength)
    }

    static func truncate(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        // Walk back to the last space so a word is not cut in half.
        let cut = text.index(text.startIndex, offsetBy: limit)
        let head = text[text.startIndex..<cut]
        if let lastSpace = head.lastIndex(of: " "), head.distance(from: lastSpace, to: head.endIndex) < 20 {
            return head[head.startIndex..<lastSpace] + "…"
        }
        return head + "…"
    }
}
