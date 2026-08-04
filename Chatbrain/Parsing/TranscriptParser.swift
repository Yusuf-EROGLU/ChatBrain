import Foundation

/// Everything extracted from one session transcript.
struct ParsedTranscript {
    /// Session identifier — taken from the **filename**, not from any field in the lines.
    let sessionId: String
    let url: URL
    let projectDirectoryName: String

    var cwd: String?
    var gitBranch: String?
    var versions: [String] = []

    var customTitle: String?
    var aiTitle: String?
    var slug: String?
    /// The truncated last prompt from the `last-prompt` line (Claude Code truncates it).
    var lastPromptHint: String?

    var humanPrompts: [String] = []
    var assistantTexts: [String] = []
    /// `system/away_summary` bodies — the turn recaps Claude Code writes itself.
    var awaySummaries: [String] = []

    var totalDurationMs: Int = 0
    var turnCount: Int = 0
    var compactBoundaryCount: Int = 0
    var apiErrorCount: Int = 0

    var firstTimestamp: Date?
    var lastTimestamp: Date?

    var fileSize: Int64 = 0
    var fileModified: Date?
    var parsedLineCount: Int = 0
    /// Was the whole file scanned, or only its head and tail?
    var isPartialScan: Bool = false

    /// The ordered conversation flow. Populated only with `TranscriptParseOptions.detail`.
    var turns: [TranscriptTurn] = []

    var firstHumanPrompt: String? { humanPrompts.first }
    var lastHumanPrompt: String? { humanPrompts.last ?? lastPromptHint }
    var lastAwaySummary: String? { awaySummaries.last }
}

/// Turns transcript files into a `ParsedTranscript`.
///
/// There are two paths, and because both feed the same accumulator their behaviour is
/// identical:
/// - `parse(url:)` — full scan. The default path; parsing alone measured at 0.1 s for a 12.5 MB
///   corpus during the July 2026 exploration.
/// - `quickScan(url:)` — only the head and tail of the file, for very large files
///   (`ai-title` / `custom-title` / `last-prompt` are always within the last ~20 lines).
struct TranscriptParser {
    /// Above this size the head+tail read is used instead of a full scan.
    static let fullScanSizeLimit: Int64 = 32 * 1024 * 1024
    static let headBytes = 256 * 1024
    static let tailBytes = 128 * 1024

    /// Picks the appropriate path based on file size.
    ///
    /// `sizeLimit` is a parameter rather than only a constant so the head+tail path can be tested
    /// without a 32 MB fixture. It had never run on real data — the largest transcript measured is
    /// under 10 MB — so the branch that decides how most of a huge file is skipped was, in effect,
    /// only reachable in production.
    static func parseAdaptively(
        url: URL,
        options: TranscriptParseOptions = .indexing,
        sizeLimit: Int64 = TranscriptParser.fullScanSizeLimit
    ) throws -> ParsedTranscript {
        let size = fileSize(of: url)
        return size > sizeLimit
            ? try quickScan(url: url, options: options)
            : try parse(url: url, options: options)
    }

    /// Scans the entire file.
    static func parse(
        url: URL,
        options: TranscriptParseOptions = .indexing
    ) throws -> ParsedTranscript {
        var accumulator = Accumulator(url: url, options: options)
        try JSONLReader.forEachObject(in: url) { object in
            accumulator.consume(TranscriptLine(raw: object))
            return true
        }
        return accumulator.finish(isPartial: false)
    }

    /// Scans only the head and tail of the file. Prompts in the middle are not seen, so
    /// `humanPrompts` is incomplete; the title, first prompt, `cwd` and time range are correct.
    static func quickScan(
        url: URL,
        headBytes: Int = TranscriptParser.headBytes,
        tailBytes: Int = TranscriptParser.tailBytes,
        options: TranscriptParseOptions = .indexing
    ) throws -> ParsedTranscript {
        var accumulator = Accumulator(url: url, options: options)
        let head = try ChunkedRead.head(of: url, byteCount: headBytes)
        try JSONLReader.forEachObject(in: head) { object in
            accumulator.consume(TranscriptLine(raw: object))
            return true
        }
        let tail = try ChunkedRead.tail(of: url, byteCount: tailBytes)
        try JSONLReader.forEachObject(in: tail) { object in
            accumulator.consume(TranscriptLine(raw: object))
            return true
        }
        return accumulator.finish(isPartial: true)
    }

    static func fileSize(of url: URL) -> Int64 {
        FileStamp.read(url)?.size ?? 0
    }

    // MARK: - Accumulator

    private struct Accumulator {
        let url: URL
        private let options: TranscriptParseOptions
        private let timestamps = TimestampParser()
        private var result: ParsedTranscript
        private var currentTimestamp: Date?
        private var seenVersions: Set<String> = []
        /// The head and tail chunks can contain the same line twice (they overlap in small
        /// files), so lines are de-duplicated by uuid.
        private var seenUuids: Set<String> = []

        init(url: URL, options: TranscriptParseOptions) {
            self.url = url
            self.options = options
            // **Identity is the filename; neither in-line field is consulted.**
            //
            // A line carries `sessionId` (camelCase) and may also carry `session_id` (snake_case).
            // The snake_case one holds the **inherited, older** session from a resume or fork
            // chain: measured, one file contained two different `session_id` values, neither of
            // which was that file's own identity. Rather than pick the right field, the parser
            // reads neither — the name of the file it was handed cannot be inherited from
            // anything. `testSessionIdComesFromFilenameNotSnakeCaseField` holds this down.
            let sessionId = url.deletingPathExtension().lastPathComponent
            let projectDirectory = url.deletingLastPathComponent().lastPathComponent
            result = ParsedTranscript(
                sessionId: sessionId,
                url: url,
                projectDirectoryName: projectDirectory
            )
            let stamp = FileStamp.read(url)
            result.fileSize = stamp?.size ?? 0
            result.fileModified = stamp?.modified
        }

        mutating func consume(_ line: TranscriptLine) {
            // Subagent transcripts live in separate files, but we drop them here too as a
            // defensive measure.
            guard !line.isSidechain else { return }

            if let uuid = line.uuid {
                guard seenUuids.insert(uuid).inserted else { return }
            }
            result.parsedLineCount += 1

            currentTimestamp = timestamps.date(from: line.timestampString)
            if let date = currentTimestamp {
                if result.firstTimestamp == nil || date < result.firstTimestamp! {
                    result.firstTimestamp = date
                }
                if result.lastTimestamp == nil || date > result.lastTimestamp! {
                    result.lastTimestamp = date
                }
            }

            if let cwd = line.cwd, result.cwd == nil { result.cwd = cwd }
            if let branch = line.gitBranch { result.gitBranch = branch }
            if let version = line.version, seenVersions.insert(version).inserted {
                result.versions.append(version)
            }
            if let slug = line.slug { result.slug = slug }

            switch line.type {
            case "custom-title":
                result.customTitle = line.customTitle
            case "ai-title":
                result.aiTitle = line.aiTitle
            case "last-prompt":
                result.lastPromptHint = line.lastPrompt
            case "user":
                if let prompt = PromptFilter.humanPrompt(from: line) {
                    // The same prompt twice in a row means a resend (API error, interruption,
                    // or the user sending it again). Measured example: inside `3fd9a1c8` the
                    // same long prompt was written three times between 13:16 and 13:17. It
                    // belongs in the flow, and in the count, exactly once.
                    guard result.humanPrompts.last != prompt else { break }
                    result.humanPrompts.append(prompt)
                    appendTurn(.prompt, prompt)
                }
            case "assistant":
                consumeAssistant(line)
            case "system":
                consumeSystem(line)
            default:
                // mode, permission-mode, agent-name, attachment, queue-operation,
                // file-history-snapshot, file-history-delta, plus any unknown types added
                // later: noise, skipped.
                break
            }
        }

        private mutating func consumeAssistant(_ line: TranscriptLine) {
            if line.isApiErrorMessage || line.messageModel == "<synthetic>" {
                result.apiErrorCount += 1
                return
            }
            // Only `text` blocks; `thinking` and `tool_use` are dropped.
            if let text = line.content.joinedText?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                result.assistantTexts.append(text)
                appendTurn(.reply, text)
            }
        }

        private mutating func consumeSystem(_ line: TranscriptLine) {
            switch line.subtype {
            case "away_summary":
                if let content = line.systemContent {
                    let cleaned = AwaySummary.clean(content)
                    result.awaySummaries.append(cleaned)
                    appendTurn(.recap, cleaned)
                }
            case "turn_duration":
                result.totalDurationMs += line.durationMs ?? 0
                result.turnCount += 1
            case "compact_boundary":
                result.compactBoundaryCount += 1
                appendTurn(.compactBoundary, "Context compacted")
            default:
                // local_command and unknown subtypes: noise.
                break
            }
        }

        private mutating func appendTurn(_ kind: TranscriptTurn.Kind, _ text: String) {
            guard options.collectTurns else { return }
            result.turns.append(TranscriptTurn(
                id: result.turns.count,
                kind: kind,
                text: text,
                timestamp: currentTimestamp
            ))
        }

        mutating func finish(isPartial: Bool) -> ParsedTranscript {
            result.isPartialScan = isPartial
            result.versions.sort()
            return result
        }
    }
}

/// Claude Code appends a hint to the end of an `away_summary` body
/// (`(disable recaps in /config)`); it is stripped before the recap is shown.
enum AwaySummary {
    static func clean(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = "(disable recaps in /config)"
        if result.hasSuffix(suffix) {
            result = String(result.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }
}
