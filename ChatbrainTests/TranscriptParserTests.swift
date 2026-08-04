import XCTest
@testable import Chatbrain

final class TranscriptParserTests: XCTestCase {
    private var fixture: TranscriptFixture!

    override func setUpWithError() throws {
        fixture = try TranscriptFixture()
    }

    override func tearDown() {
        fixture.cleanUp()
    }

    // MARK: - Identity

    /// Identity is the filename, and **neither** in-line field is consulted.
    ///
    /// `session_id` (snake_case) carries the inherited, older session from a resume chain, but the
    /// camelCase `sessionId` is not trusted either: both are made to disagree with the filename
    /// here, so this fails if the parser starts reading either one. The earlier version set the
    /// camelCase field to the *same* value as the filename, so it could not tell the two apart —
    /// a mutation round caught that.
    func testSessionIdComesFromFilenameNotSnakeCaseField() throws {
        let filenameId = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
        var prompt = TranscriptFixture.typedPrompt("a prompt")
        prompt["session_id"] = "00000000-0000-0000-0000-000000000000" // inherited, misleading
        prompt["sessionId"] = "11111111-1111-1111-1111-111111111111" // also not the filename

        let url = try fixture.write(sessionId: filenameId, lines: [prompt])
        let parsed = try TranscriptParser.parse(url: url)

        XCTAssertEqual(parsed.sessionId, filenameId)
        XCTAssertNotEqual(parsed.sessionId, "00000000-0000-0000-0000-000000000000")
        XCTAssertNotEqual(parsed.sessionId, "11111111-1111-1111-1111-111111111111")
    }

    // MARK: - Time

    /// Timestamps are not monotonic (8 of the 9 files measured contain out-of-order lines), so
    /// `min`/`max` must be used rather than "the first/last line".
    func testTimestampsUseMinAndMaxNotFileOrder() throws {
        let url = try fixture.write(lines: [
            TranscriptFixture.typedPrompt("second", timestamp: "2026-07-28T10:00:05.500Z"),
            TranscriptFixture.assistantText("reply", timestamp: "2026-07-28T10:00:01.100Z"), // goes backwards
            TranscriptFixture.typedPrompt("third", timestamp: "2026-07-28T10:00:09.900Z"),
            TranscriptFixture.assistantText("last", timestamp: "2026-07-28T10:00:03.000Z"), // backwards again
        ])
        let parsed = try TranscriptParser.parse(url: url)

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        XCTAssertEqual(parsed.firstTimestamp, formatter.date(from: "2026-07-28T10:00:01.100Z"))
        XCTAssertEqual(parsed.lastTimestamp, formatter.date(from: "2026-07-28T10:00:09.900Z"))
    }

    /// Seven line types never carry a `timestamp`; those lines must not produce an error.
    func testMetadataLinesWithoutTimestampDoNotBreakParsing() throws {
        let url = try fixture.write(lines: [
            TranscriptFixture.metadata("mode", key: "mode", value: "normal"),
            TranscriptFixture.metadata("permission-mode", key: "permissionMode", value: "auto"),
            TranscriptFixture.metadata("agent-name", key: "agentName", value: "an-agent"),
            TranscriptFixture.metadata("ai-title", key: "aiTitle", value: "A Generated Title"),
            TranscriptFixture.metadata("custom-title", key: "customTitle", value: "hand-named"),
            TranscriptFixture.metadata("last-prompt", key: "lastPrompt", value: "last prompt truncated…"),
            ["type": "file-history-snapshot", "messageId": "x", "snapshot": ["trackedFileBackups": [:]]],
        ])
        let parsed = try TranscriptParser.parse(url: url)

        XCTAssertNil(parsed.firstTimestamp)
        XCTAssertEqual(parsed.aiTitle, "A Generated Title")
        XCTAssertEqual(parsed.customTitle, "hand-named")
        XCTAssertEqual(parsed.lastPromptHint, "last prompt truncated…")
        XCTAssertTrue(parsed.humanPrompts.isEmpty)
    }

    // MARK: - Content extraction

    func testOnlyTextBlocksAreKeptFromAssistant() throws {
        let url = try fixture.write(lines: [
            TranscriptFixture.assistantText("visible reply"),
            [
                "type": "assistant",
                "uuid": UUID().uuidString,
                "isSidechain": false,
                "message": [
                    "role": "assistant",
                    "model": "claude-opus-5",
                    "content": [["type": "tool_use", "name": "Bash", "input": ["command": "ls"]]],
                ],
            ],
        ])
        let parsed = try TranscriptParser.parse(url: url)
        XCTAssertEqual(parsed.assistantTexts, ["visible reply"])
    }

    /// `model: "<synthetic>"` lines are API error messages produced by Claude Code.
    func testSyntheticApiErrorLinesAreCountedNotShown() throws {
        let url = try fixture.write(lines: [
            [
                "type": "assistant",
                "uuid": UUID().uuidString,
                "isSidechain": false,
                "isApiErrorMessage": true,
                "apiErrorStatus": 529,
                "message": [
                    "role": "assistant",
                    "model": "<synthetic>",
                    "content": [["type": "text", "text": "API Error: 529 Overloaded."]],
                ],
            ],
            TranscriptFixture.assistantText("a real reply"),
        ])
        let parsed = try TranscriptParser.parse(url: url)
        XCTAssertEqual(parsed.apiErrorCount, 1)
        XCTAssertEqual(parsed.assistantTexts, ["a real reply"])
    }

    func testSystemSubtypesAreAggregated() throws {
        let url = try fixture.write(lines: [
            ["type": "system", "subtype": "turn_duration", "durationMs": 20440, "messageCount": 15, "uuid": UUID().uuidString],
            ["type": "system", "subtype": "turn_duration", "durationMs": 3401, "messageCount": 5, "uuid": UUID().uuidString],
            ["type": "system", "subtype": "away_summary", "uuid": UUID().uuidString,
             "content": "Ran the security review: no critical issues. (disable recaps in /config)"],
            ["type": "system", "subtype": "compact_boundary", "uuid": UUID().uuidString, "content": "Conversation compacted"],
            ["type": "system", "subtype": "local_command", "uuid": UUID().uuidString, "content": "noise"],
        ])
        let parsed = try TranscriptParser.parse(url: url)

        XCTAssertEqual(parsed.totalDurationMs, 23841)
        XCTAssertEqual(parsed.turnCount, 2)
        XCTAssertEqual(parsed.compactBoundaryCount, 1)
        // The hint at the end of the recap must be stripped.
        XCTAssertEqual(parsed.lastAwaySummary, "Ran the security review: no critical issues.")
    }

    /// One file can contain several Claude Code versions (measured: 2.1.162 → 2.1.220).
    func testMultipleVersionsInOneFileAreCollected() throws {
        var first = TranscriptFixture.typedPrompt("first")
        first["version"] = "2.1.162"
        var second = TranscriptFixture.typedPrompt("second")
        second["version"] = "2.1.220"
        var third = TranscriptFixture.typedPrompt("third")
        third["version"] = "2.1.162"

        let url = try fixture.write(lines: [first, second, third])
        let parsed = try TranscriptParser.parse(url: url)
        XCTAssertEqual(parsed.versions, ["2.1.162", "2.1.220"])
    }

    /// The first `cwd` wins (where the session began) and the last `gitBranch` wins (most
    /// recent branch).
    func testCwdTakesFirstAndBranchTakesLast() throws {
        var first = TranscriptFixture.typedPrompt("first")
        first["cwd"] = "/Users/x/Desktop/Project"
        first["gitBranch"] = "master"
        var second = TranscriptFixture.typedPrompt("second")
        second["cwd"] = "/Users/x/Desktop/Project/Sub"
        second["gitBranch"] = "feature/new"

        let url = try fixture.write(lines: [first, second])
        let parsed = try TranscriptParser.parse(url: url)
        XCTAssertEqual(parsed.cwd, "/Users/x/Desktop/Project")
        XCTAssertEqual(parsed.gitBranch, "feature/new")
    }

    // MARK: - Resilience

    /// A corrupt line must not cost us the whole file.
    func testMalformedLinesAreSkipped() throws {
        let good = try String(data: JSONSerialization.data(
            withJSONObject: TranscriptFixture.typedPrompt("a sound prompt")
        ), encoding: .utf8)!
        let text = """
        {"type":"user","message":{"role":"user","content":"truncated line
        this is not JSON at all
        []
        \(good)
        {"type":
        """
        let url = try fixture.writeRaw(text: text + "\n")
        let parsed = try TranscriptParser.parse(url: url)
        XCTAssertEqual(parsed.humanPrompts, ["a sound prompt"])
    }

    /// An empty file must not throw.
    func testEmptyFileParsesToEmptyResult() throws {
        let url = try fixture.writeRaw(text: "")
        let parsed = try TranscriptParser.parse(url: url)
        XCTAssertTrue(parsed.humanPrompts.isEmpty)
        XCTAssertNil(parsed.firstTimestamp)
    }

    /// A line taken from real data — every field, nesting level and null is as Claude Code wrote
    /// it; only the paths, identifiers and message text are replaced. It must decode correctly at
    /// the JSON level too, and it carries the `session_id` / `sessionId` mismatch that the parser
    /// has to get right.
    func testVerbatimRealLineFromDisk() throws {
        let raw = #"{"parentUuid":"41d7be09-6c2a-4f83-b715-9e0d2c86af54","isSidechain":false,"message":{"model":"claude-opus-5","id":"msg_01AbCdEfGhIjKlMnOpQrStUv","type":"message","role":"assistant","content":[{"type":"text","text":"I'll look at how the cart total is calculated."}],"stop_reason":"tool_use","stop_sequence":null,"stop_details":null,"usage":{"input_tokens":2,"cache_creation_input_tokens":9267,"cache_read_input_tokens":21098,"output_tokens":531,"service_tier":"standard"},"diagnostics":null},"requestId":"req_01AbCdEfGhIjKlMnOpQrStUv","type":"assistant","uuid":"9ab5e2c7-40d1-4a6e-8c93-27f0b1d64e85","timestamp":"2026-07-27T10:45:18.036Z","effort":"xhigh","session_id":"8e30c7a5-51fd-4b28-83a9-c47e6d150fb3","userType":"external","entrypoint":"cli","cwd":"/Users/ada.lovelace/Desktop/Acme-App/AcmeCore","sessionId":"2f6b91d4-38ac-4e07-9c51-6ad83b2ef145","version":"2.1.220","gitBranch":"master"}"#

        let url = try fixture.writeRaw(sessionId: "2f6b91d4-38ac-4e07-9c51-6ad83b2ef145", text: raw + "\n")
        let parsed = try TranscriptParser.parse(url: url)

        XCTAssertEqual(parsed.sessionId, "2f6b91d4-38ac-4e07-9c51-6ad83b2ef145")
        XCTAssertEqual(parsed.assistantTexts, ["I'll look at how the cart total is calculated."])
        XCTAssertEqual(parsed.cwd, "/Users/ada.lovelace/Desktop/Acme-App/AcmeCore")
        XCTAssertEqual(parsed.gitBranch, "master")
        XCTAssertEqual(parsed.versions, ["2.1.220"])
        XCTAssertNotNil(parsed.firstTimestamp)
    }

    // MARK: - Head + tail read

    /// In small files the head and tail chunks overlap; lines must not be counted twice.
    func testQuickScanDeduplicatesOverlappingChunks() throws {
        let url = try fixture.write(lines: [
            TranscriptFixture.typedPrompt("first prompt", timestamp: "2026-07-28T10:00:00.000Z"),
            TranscriptFixture.assistantText("reply", timestamp: "2026-07-28T10:00:01.000Z"),
            TranscriptFixture.typedPrompt("second prompt", timestamp: "2026-07-28T10:00:02.000Z"),
            TranscriptFixture.metadata("ai-title", key: "aiTitle", value: "A Title"),
        ])
        let quick = try TranscriptParser.quickScan(url: url)
        let full = try TranscriptParser.parse(url: url)

        XCTAssertEqual(quick.humanPrompts, full.humanPrompts)
        XCTAssertEqual(quick.aiTitle, "A Title")
        XCTAssertTrue(quick.isPartialScan)
        XCTAssertFalse(full.isPartialScan)
    }
}
