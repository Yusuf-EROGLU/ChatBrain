import XCTest
@testable import Chatbrain

/// Reading only the head or tail of a transcript.
///
/// The interesting case is a line longer than the window. Before, no newline in the window meant
/// "no complete line", and both functions returned nothing — so `head` lost the `cwd` and the first
/// prompt and `tail` lost the title, without a word. A single pasted prompt bigger than the chunk
/// was enough to trigger it, and only on files large enough to take this path in the first place.
final class ChunkedReadTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-chunk-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
    }

    private func write(_ text: String, name: String = "t.jsonl") throws -> URL {
        let url = directory.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func lines(in data: Data) -> [String] {
        var result: [String] = []
        try? JSONLReader.forEachObject(in: data) { object in
            result.append((object["id"] as? String) ?? "?")
            return true
        }
        return result
    }

    private func line(id: String, padding: Int = 0) -> String {
        #"{"id":"\#(id)","pad":"\#(String(repeating: "x", count: padding))"}"#
    }

    // MARK: - Ordinary files

    func testHeadDropsTheTrailingPartialLine() throws {
        let url = try write([line(id: "a"), line(id: "b"), line(id: "c")].joined(separator: "\n") + "\n")
        // A window that lands inside the second line.
        let head = try ChunkedRead.head(of: url, byteCount: line(id: "a").count + 8)
        XCTAssertEqual(lines(in: head), ["a"], "the cut line must not be handed to the parser")
    }

    func testTailDropsTheLeadingPartialLine() throws {
        let url = try write([line(id: "a"), line(id: "b"), line(id: "c")].joined(separator: "\n") + "\n")
        let tail = try ChunkedRead.tail(of: url, byteCount: line(id: "c").count + 8)
        XCTAssertEqual(lines(in: tail), ["c"])
    }

    /// A window bigger than the file reads all of it, with nothing dropped at either end.
    func testAWindowLargerThanTheFileReadsEverything() throws {
        let url = try write([line(id: "a"), line(id: "b")].joined(separator: "\n") + "\n")
        XCTAssertEqual(lines(in: try ChunkedRead.head(of: url, byteCount: 1_000_000)), ["a", "b"])
        XCTAssertEqual(lines(in: try ChunkedRead.tail(of: url, byteCount: 1_000_000)), ["a", "b"])
    }

    // MARK: - A line longer than the window

    /// The head must still reach the lines after an over-long first line.
    func testHeadGrowsPastAHugeFirstLine() throws {
        let huge = line(id: "huge", padding: 40_000)
        let url = try write([huge, line(id: "second"), line(id: "third")].joined(separator: "\n") + "\n")

        let head = try ChunkedRead.head(of: url, byteCount: 1_024)
        let ids = lines(in: head)
        XCTAssertFalse(ids.isEmpty, "returning nothing would lose the cwd and the first prompt")
        XCTAssertTrue(ids.contains("second"), "the lines after the long one must be reached")
    }

    /// The tail must still reach the title lines before an over-long last line.
    func testTailGrowsPastAHugeLastLine() throws {
        let huge = line(id: "huge", padding: 40_000)
        let url = try write([line(id: "first"), line(id: "title"), huge].joined(separator: "\n") + "\n")

        let tail = try ChunkedRead.tail(of: url, byteCount: 1_024)
        let ids = lines(in: tail)
        XCTAssertFalse(ids.isEmpty, "returning nothing would lose the title")
        XCTAssertTrue(ids.contains("title"), "the lines before the long one must be reached")
    }

    /// Growth is bounded. A file that is one line and nothing else has no boundary to find, and the
    /// loop has to end rather than read forever.
    func testAFileWithNoNewlineAtAllTerminates() throws {
        let url = try write(line(id: "only", padding: 5_000))
        // No trailing newline, and the window is smaller than the single line.
        XCTAssertNoThrow(try ChunkedRead.head(of: url, byteCount: 64))
        XCTAssertNoThrow(try ChunkedRead.tail(of: url, byteCount: 64))
        // The whole file fits inside the growth bound, so it is read rather than abandoned.
        XCTAssertEqual(lines(in: try ChunkedRead.head(of: url, byteCount: 64)), ["only"])
    }

    // MARK: - Empty and missing

    func testEmptyFileYieldsNothing() throws {
        let url = try write("")
        XCTAssertTrue(try ChunkedRead.head(of: url, byteCount: 1_024).isEmpty)
        XCTAssertTrue(try ChunkedRead.tail(of: url, byteCount: 1_024).isEmpty)
    }

    /// A missing file must **throw**, so the index build counts it as a failed transcript. Returning
    /// empty would turn a deleted file into a session with nothing in it, and nobody would be told.
    func testMissingFileThrows() {
        let missing = directory.appendingPathComponent("nope.jsonl")
        XCTAssertThrowsError(try ChunkedRead.head(of: missing, byteCount: 1_024))
        XCTAssertThrowsError(try ChunkedRead.tail(of: missing, byteCount: 1_024))
    }

    // MARK: - Choosing the head+tail path

    /// The size threshold that sends a file down the head+tail path had never run on real data —
    /// the largest transcript measured is under 10 MB against a 32 MB limit — so the branch that
    /// decides how most of a huge file is skipped was only reachable in production. Injecting the
    /// limit exercises it with a small fixture.
    func testALargeFileTakesTheHeadAndTailPath() throws {
        let url = try writePrompts(first: "the first prompt", middle: 40, last: "the last prompt")
        let size = TranscriptParser.fileSize(of: url)
        XCTAssertGreaterThan(size, 0)

        // Below the limit: everything is read.
        let full = try TranscriptParser.parseAdaptively(url: url, sizeLimit: size + 1)
        XCTAssertFalse(full.isPartialScan)
        XCTAssertEqual(full.humanPrompts.count, 42)

        // Above the limit: the head and tail only, and the result says so.
        let partial = try TranscriptParser.parseAdaptively(url: url, sizeLimit: size / 2)
        XCTAssertTrue(partial.isPartialScan, "the row has to know its prompt count is a lower bound")
        XCTAssertLessThanOrEqual(partial.humanPrompts.count, full.humanPrompts.count)
        XCTAssertEqual(partial.humanPrompts.first, "the first prompt")
        XCTAssertEqual(partial.humanPrompts.last, "the last prompt",
                       "the ends are what the head+tail path exists to get")
    }

    /// A window small enough to leave the middle out proves prompts really are skipped, which is the
    /// whole trade the partial path makes.
    func testTheMiddleIsSkippedWithASmallWindow() throws {
        let url = try writePrompts(first: "the first prompt", middle: 40, last: "the last prompt")
        let partial = try TranscriptParser.quickScan(url: url, headBytes: 400, tailBytes: 400)

        XCTAssertTrue(partial.isPartialScan)
        XCTAssertLessThan(partial.humanPrompts.count, 42)
        XCTAssertEqual(partial.humanPrompts.first, "the first prompt")
        XCTAssertEqual(partial.humanPrompts.last, "the last prompt")
    }

    /// The threshold is `size > limit`, so a file exactly at the limit is read in full.
    func testAFileExactlyAtTheLimitIsReadInFull() throws {
        let url = try writePrompts(first: "first", middle: 5, last: "last")
        let size = TranscriptParser.fileSize(of: url)
        XCTAssertFalse(try TranscriptParser.parseAdaptively(url: url, sizeLimit: size).isPartialScan)
        XCTAssertTrue(try TranscriptParser.parseAdaptively(url: url, sizeLimit: size - 1).isPartialScan)
    }

    private func writePrompts(first: String, middle: Int, last: String) throws -> URL {
        var objects = [TranscriptFixture.typedPrompt(first)]
        for index in 1...middle {
            objects.append(TranscriptFixture.typedPrompt("middle prompt \(index)"))
        }
        objects.append(TranscriptFixture.typedPrompt(last))

        let text = try objects
            .map { try String(data: JSONSerialization.data(withJSONObject: $0), encoding: .utf8) ?? "" }
            .joined(separator: "\n") + "\n"
        return try write(text, name: "big.jsonl")
    }

    // MARK: - Line endings

    /// Claude Code writes `\n`. This is defensive: a `\r` left at the end of a line must not stop
    /// the line being understood.
    func testCarriageReturnsDoNotBreakParsing() throws {
        let url = try write([line(id: "a"), line(id: "b")].joined(separator: "\r\n") + "\r\n")
        let head = try ChunkedRead.head(of: url, byteCount: 1_000_000)
        XCTAssertEqual(lines(in: head), ["a", "b"], "a trailing \\r must be tolerated")
    }
}
