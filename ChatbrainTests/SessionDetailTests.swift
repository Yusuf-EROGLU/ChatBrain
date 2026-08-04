import XCTest
@testable import Chatbrain

final class SessionDetailTests: XCTestCase {
    private var fixture: TranscriptFixture!

    override func setUpWithError() throws {
        fixture = try TranscriptFixture()
    }

    override func tearDown() {
        fixture.cleanUp()
    }

    // MARK: - Slash-command test

    /// The one plain `/compact` line seen in the corpus: no wrapper tag, no `isMeta`, no
    /// `promptSource`. The prefix checks used to miss it.
    func testBareSlashCommandIsRejected() {
        for command in ["/compact", "/clear", "/model", "/plugin:skill", "/compact with an argument"] {
            XCTAssertTrue(PromptFilter.isSlashCommand(command), "\(command) should count as a command")
        }
    }

    /// Genuine prompts containing paths must not be filtered out.
    func testPathsAreNotMistakenForCommands() {
        for text in [
            "/Users/ada.lovelace/Desktop/file.swift take a look at this",
            "/usr/bin/env why can this not be found?",
            "/ a single slash",
            "an ordinary prompt",
        ] {
            XCTAssertFalse(PromptFilter.isSlashCommand(text), "\(text) should not count as a command")
        }
    }

    func testSlashCommandIsFilteredFromTranscript() throws {
        var line = TranscriptFixture.typedPrompt("/compact")
        line.removeValue(forKey: "promptSource")
        let url = try fixture.write(lines: [
            line,
            TranscriptFixture.typedPrompt("a real question"),
        ])
        let parsed = try TranscriptParser.parse(url: url)
        XCTAssertEqual(parsed.humanPrompts, ["a real question"])
    }

    func testSlashCommandIsFilteredFromHistory() {
        XCTAssertNil(HistoryPromptFilter.substantive(display: "/compact", pastedContent: nil))
        XCTAssertNotNil(
            HistoryPromptFilter.substantive(display: "/Users/x/y.swift take a look", pastedContent: nil),
            "a prompt containing a path must be preserved"
        )
    }

    // MARK: - Consecutive duplicates

    /// The same prompt written back to back (API error, interruption, resend) counts once.
    /// Measured example: inside `3fd9a1c8` the same long prompt appears three times between
    /// 13:16 and 13:17.
    func testConsecutiveDuplicatePromptsAreCollapsed() throws {
        let url = try fixture.write(lines: [
            TranscriptFixture.typedPrompt("the same prompt"),
            TranscriptFixture.typedPrompt("the same prompt"),
            TranscriptFixture.typedPrompt("the same prompt"),
            TranscriptFixture.typedPrompt("another prompt"),
        ])
        let parsed = try TranscriptParser.parse(url: url)
        XCTAssertEqual(parsed.humanPrompts, ["the same prompt", "another prompt"])
    }

    /// With another prompt in between, a repeat is a genuine turn and must not be removed.
    func testNonConsecutiveRepeatsAreKept() throws {
        let url = try fixture.write(lines: [
            TranscriptFixture.typedPrompt("continue"),
            TranscriptFixture.typedPrompt("an interrupting question"),
            TranscriptFixture.typedPrompt("continue"),
        ])
        let parsed = try TranscriptParser.parse(url: url)
        XCTAssertEqual(parsed.humanPrompts, ["continue", "an interrupting question", "continue"])
    }

    // MARK: - Conversation flow

    /// The flow is collected only for the detail view; holding the turns of every session in
    /// memory during an index build would be pointless.
    func testTurnsAreOnlyCollectedForDetailOption() throws {
        let url = try fixture.write(lines: [
            TranscriptFixture.typedPrompt("question"),
            TranscriptFixture.assistantText("reply"),
        ])

        XCTAssertTrue(try TranscriptParser.parse(url: url).turns.isEmpty)
        XCTAssertFalse(try TranscriptParser.parse(url: url, options: .detail).turns.isEmpty)
    }

    func testTurnsPreserveOrderAndKind() throws {
        let url = try fixture.write(lines: [
            TranscriptFixture.typedPrompt("first question", timestamp: "2026-07-28T10:00:00.000Z"),
            TranscriptFixture.assistantText("first reply", timestamp: "2026-07-28T10:00:05.000Z"),
            ["type": "system", "subtype": "away_summary", "uuid": UUID().uuidString,
             "timestamp": "2026-07-28T10:00:06.000Z", "content": "a turn recap"],
            TranscriptFixture.typedPrompt("ikinci soru", timestamp: "2026-07-28T10:01:00.000Z"),
            ["type": "system", "subtype": "compact_boundary", "uuid": UUID().uuidString,
             "timestamp": "2026-07-28T10:02:00.000Z", "content": "Conversation compacted"],
        ])
        let turns = try TranscriptParser.parse(url: url, options: .detail).turns

        XCTAssertEqual(turns.map(\.kind), [.prompt, .reply, .recap, .prompt, .compactBoundary])
        XCTAssertEqual(turns.map(\.text).prefix(3), ["first question", "first reply", "a turn recap"])
        XCTAssertEqual(turns.map(\.id), [0, 1, 2, 3, 4])
        XCTAssertNotNil(turns[0].timestamp)
    }

    /// `thinking` and `tool_use` blocks must not enter the flow.
    func testThinkingAndToolUseAreNotTurns() throws {
        let url = try fixture.write(lines: [
            TranscriptFixture.assistantText("visible reply"),
            [
                "type": "assistant", "uuid": UUID().uuidString, "isSidechain": false,
                "message": ["role": "assistant", "model": "claude-opus-5",
                            "content": [["type": "tool_use", "name": "Bash", "input": [:]]]],
            ],
        ])
        let turns = try TranscriptParser.parse(url: url, options: .detail).turns
        XCTAssertEqual(turns.count, 1)
        XCTAssertEqual(turns[0].kind, .reply)
    }

    // MARK: - Resume command
    //
    // The command itself and the row's copy action are covered in `ResumeCommandTests`;
    // it moved to `SessionSummary` so a row can copy it without parsing the transcript.

    // MARK: - Detail helpers

    func testPromptsAndLastReplyAreExtractedFromTurns() {
        var detail = SessionDetail(session: SessionFactory.make())
        detail.turns = [
            TranscriptTurn(id: 0, kind: .prompt, text: "s1", timestamp: nil),
            TranscriptTurn(id: 1, kind: .reply, text: "y1", timestamp: nil),
            TranscriptTurn(id: 2, kind: .prompt, text: "s2", timestamp: nil),
            TranscriptTurn(id: 3, kind: .reply, text: "y2", timestamp: nil),
            TranscriptTurn(id: 4, kind: .recap, text: "recap", timestamp: nil),
        ]
        XCTAssertEqual(detail.prompts.map(\.text), ["s1", "s2"])
        XCTAssertEqual(detail.lastReply?.text, "y2")
    }
}

/// Folder-name encoding and resolution — pure string work, never touching the filesystem.
final class EncodedProjectPathTests: XCTestCase {

    /// Claude Code turns **all** of `/`, `.` and space into `-`.
    func testEncodingMatchesObservedFolderNames() {
        XCTAssertEqual(
            EncodedProjectPath.encode("/Users/ada.lovelace/Desktop/Acme-App/AcmeCore"),
            "-Users-ada-lovelace-Desktop-Acme-App-AcmeCore"
        )
        XCTAssertEqual(
            EncodedProjectPath.encode("/Users/ada.lovelace/Desktop/c-shar-oemer"),
            "-Users-ada-lovelace-Desktop-c-shar-oemer"
        )
        XCTAssertEqual(
            EncodedProjectPath.encode("/Users/x/Library/Application Support/CodexBar/ClaudeProbe"),
            "-Users-x-Library-Application-Support-CodexBar-ClaudeProbe"
        )
    }

    func testResolveFindsMatchingKnownPath() {
        let known: Set<String> = [
            "/Users/ada.lovelace/Desktop/Notes",
            "/Users/ada.lovelace/Desktop/Acme-App/AcmeCore",
        ]
        XCTAssertEqual(
            EncodedProjectPath.resolve(
                encoded: "-Users-ada-lovelace-Desktop-Acme-App-AcmeCore",
                knownPaths: known
            ),
            "/Users/ada.lovelace/Desktop/Acme-App/AcmeCore"
        )
    }

    /// For an unknown name a path must **never be invented**.
    func testResolveReturnsNilForUnknownName() {
        XCTAssertNil(EncodedProjectPath.resolve(
            encoded: "-Users-x-Desktop-UnknownProject",
            knownPaths: ["/Users/ada.lovelace/Desktop/Notes"]
        ))
        XCTAssertNil(EncodedProjectPath.resolve(encoded: "-anything", knownPaths: [] as Set<String>))
    }

    /// The encoding is lossy: two different paths can collapse onto the same folder name. In
    /// such a collision it is enough that the result is one of the known paths — but the test
    /// states the collision explicitly so it is not forgotten.
    func testEncodingIsLossyAndCanCollide() {
        XCTAssertEqual(
            EncodedProjectPath.encode("/Users/a/b-c"),
            EncodedProjectPath.encode("/Users/a/b/c")
        )
        XCTAssertEqual(
            EncodedProjectPath.encode("/Users/a.b"),
            EncodedProjectPath.encode("/Users/a-b")
        )
    }

    func testFallbackLabelStripsLeadingDash() {
        XCTAssertEqual(
            EncodedProjectPath.fallbackLabel(encoded: "-Users-x-Desktop-Project"),
            "Users-x-Desktop-Project"
        )
        XCTAssertEqual(EncodedProjectPath.fallbackLabel(encoded: "nodash"), "nodash")
    }
}
