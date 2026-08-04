import XCTest
@testable import Chatbrain

final class HistoryIndexTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-history-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A `history.jsonl` line: `timestamp` is **epoch milliseconds**, not ISO.
    private func entry(
        session: String,
        display: String,
        millis: Double,
        project: String = "/Users/test/Desktop/Project",
        pastedContent: String? = nil
    ) -> [String: Any] {
        var pasted: [String: Any] = [:]
        if let pastedContent {
            pasted = ["1": ["id": 1, "type": "text", "content": pastedContent]]
        }
        return [
            "display": display,
            "pastedContents": pasted,
            "timestamp": millis,
            "project": project,
            "sessionId": session,
        ]
    }

    @discardableResult
    private func write(_ entries: [[String: Any]]) throws -> URL {
        let url = directory.appendingPathComponent("history.jsonl")
        let text = try entries
            .map { try String(data: JSONSerialization.data(withJSONObject: $0), encoding: .utf8)! }
            .joined(separator: "\n")
        try (text + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // MARK: - Grouping

    func testEntriesAreGroupedBySession() throws {
        let url = try write([
            entry(session: "a", display: "birinci soru", millis: 1_000_000),
            entry(session: "b", display: "another session", millis: 2_000_000),
            entry(session: "a", display: "ikinci soru", millis: 3_000_000),
        ])
        let sessions = HistoryIndex.load(url: url)

        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sessions["a"]?.promptTexts, ["birinci soru", "ikinci soru"])
        XCTAssertEqual(sessions["b"]?.promptTexts, ["another session"])
    }

    /// Epoch milliseconds must convert correctly and aggregate as min/max.
    func testTimestampsAreParsedFromMilliseconds() throws {
        let url = try write([
            entry(session: "a", display: "second", millis: 3_000_000),
            entry(session: "a", display: "first", millis: 1_000_000),
        ])
        let session = try XCTUnwrap(HistoryIndex.load(url: url)["a"])

        XCTAssertEqual(session.startedAt.timeIntervalSince1970, 1000, accuracy: 0.001)
        XCTAssertEqual(session.endedAt.timeIntervalSince1970, 3000, accuracy: 0.001)
        // Each prompt's own timestamp must be carried too — the detail flow shows it.
        XCTAssertEqual(session.prompts.first?.timestamp.timeIntervalSince1970 ?? 0, 3000, accuracy: 0.001)
        XCTAssertEqual(session.prompts.last?.timestamp.timeIntervalSince1970 ?? 0, 1000, accuracy: 0.001)
    }

    /// Sessions containing only slash commands must not be listed — measured July 2026, 540 of 688 on
    /// this machine are like that (474 of them from an automated probe calling `/usage`).
    func testSessionsWithoutSubstantivePromptsAreDropped() throws {
        let url = try write([
            entry(session: "sadece-komut", display: "/usage", millis: 1_000_000),
            entry(session: "sadece-komut", display: "/status", millis: 2_000_000),
            entry(session: "real", display: "a real question", millis: 3_000_000),
        ])
        let sessions = HistoryIndex.load(url: url)

        XCTAssertNil(sessions["sadece-komut"])
        XCTAssertNotNil(sessions["real"])
    }

    /// The same prompt twice in a row means a resend. Measured example: in session `6d02b8fe` a
    /// prompt was sent, "Login expired" came back, and after `/login` the same prompt again.
    func testConsecutiveDuplicatesAreCollapsed() throws {
        let url = try write([
            entry(session: "a", display: "the same question", millis: 1_000_000),
            entry(session: "a", display: "/login", millis: 2_000_000),
            entry(session: "a", display: "the same question", millis: 3_000_000),
        ])
        let session = try XCTUnwrap(HistoryIndex.load(url: url)["a"])

        // `/login` is filtered out, so the two identical questions become adjacent → one row.
        XCTAssertEqual(session.promptTexts, ["the same question"])
        XCTAssertEqual(session.totalEntryCount, 3, "the raw entry count must be preserved")
    }

    func testPastedContentIsRecoveredWhenAvailable() throws {
        let url = try write([
            entry(session: "a", display: "[Pasted text #1 +19 lines]", millis: 1_000_000,
                  pastedContent: "the real pasted text"),
            entry(session: "a", display: "[Pasted text #2 +5 lines]", millis: 2_000_000),
        ])
        let session = try XCTUnwrap(HistoryIndex.load(url: url)["a"])
        XCTAssertEqual(session.promptTexts, ["the real pasted text"],
                       "a paste with no content cannot be recovered")
    }

    func testProjectPathIsFilledFromAnyEntry() throws {
        let url = try write([
            entry(session: "a", display: "question", millis: 1_000_000, project: ""),
            entry(session: "a", display: "ikinci soru", millis: 2_000_000, project: "/Users/test/Proje"),
        ])
        XCTAssertEqual(HistoryIndex.load(url: url)["a"]?.projectPath, "/Users/test/Proje")
    }

    // MARK: - Reading a single session

    /// The detail view reads only the session it is after, rather than grouping the whole file.
    func testLoadSessionReadsOnlyRequestedSession() throws {
        let url = try write([
            entry(session: "a", display: "a oturumu sorusu", millis: 1_000_000),
            entry(session: "b", display: "b oturumu sorusu", millis: 2_000_000),
            entry(session: "a", display: "a oturumu ikinci", millis: 3_000_000),
        ])
        let session = try XCTUnwrap(HistoryIndex.loadSession("a", url: url))

        XCTAssertEqual(session.sessionId, "a")
        XCTAssertEqual(session.promptTexts, ["a oturumu sorusu", "a oturumu ikinci"])
        XCTAssertFalse(session.promptTexts.contains("b oturumu sorusu"))
    }

    func testLoadSessionReturnsNilForUnknownSession() throws {
        let url = try write([entry(session: "a", display: "question", millis: 1_000_000)])
        XCTAssertNil(HistoryIndex.loadSession("bilinmeyen", url: url))
    }

    func testLoadSessionCarriesTimestamps() throws {
        // Note: `display` must be at least 4 characters; shorter entries count as noise.
        let url = try write([
            entry(session: "a", display: "first question", millis: 1_785_000_000_000),
            entry(session: "a", display: "last question", millis: 1_785_000_060_000),
        ])
        let session = try XCTUnwrap(HistoryIndex.loadSession("a", url: url))
        XCTAssertEqual(session.prompts.count, 2)
        XCTAssertEqual(
            session.prompts[1].timestamp.timeIntervalSince(session.prompts[0].timestamp),
            60, accuracy: 0.001
        )
    }

    // MARK: - Resilience

    func testMissingFileYieldsEmptyIndex() {
        let missing = directory.appendingPathComponent("missing.jsonl")
        XCTAssertTrue(HistoryIndex.load(url: missing).isEmpty)
        XCTAssertNil(HistoryIndex.loadSession("a", url: missing))
    }

    func testMalformedLinesAreSkipped() throws {
        let url = directory.appendingPathComponent("history.jsonl")
        let good = try String(
            data: JSONSerialization.data(withJSONObject: entry(session: "a", display: "sound", millis: 1_000_000)),
            encoding: .utf8
        )!
        try ("this is not JSON\n[]\n" + good + "\n{\"eksik\":\n").write(to: url, atomically: true, encoding: .utf8)

        XCTAssertEqual(HistoryIndex.load(url: url)["a"]?.promptTexts, ["sound"])
    }

    func testEntriesWithoutSessionIdAreIgnored() throws {
        let url = try write([
            ["display": "kimliksiz", "pastedContents": [:], "timestamp": 1_000_000.0, "project": "/x"],
            entry(session: "a", display: "sound", millis: 2_000_000),
        ])
        XCTAssertEqual(HistoryIndex.load(url: url).count, 1)
    }
}
