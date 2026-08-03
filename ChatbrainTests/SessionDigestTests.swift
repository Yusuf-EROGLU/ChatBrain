import XCTest
@testable import Chatbrain

final class SessionDigestTests: XCTestCase {

    private func turns(prompts: [String], replies: [String] = []) -> [TranscriptTurn] {
        var result: [TranscriptTurn] = []
        for prompt in prompts {
            result.append(TranscriptTurn(id: result.count, kind: .prompt, text: prompt, timestamp: nil))
        }
        for reply in replies {
            result.append(TranscriptTurn(id: result.count, kind: .reply, text: reply, timestamp: nil))
        }
        return result
    }

    // MARK: - What gets sent

    func testIncludesContextFields() {
        var session = SessionFactory.make(
            projectPath: "/Users/test/Desktop/Project",
            title: "A title",
            gitBranch: "feature/x",
            startedAt: SessionFactory.date(2026, 7, 28, 10, 0),
            endedAt: SessionFactory.date(2026, 7, 28, 11, 0)
        )
        session.awaySummary = "Claude Code's turn recap"

        let digest = SessionDigest(session: session, turns: turns(prompts: ["question"], replies: ["reply"]))

        XCTAssertTrue(digest.text.contains("A title"))
        XCTAssertTrue(digest.text.contains("/Users/test/Desktop/Project"))
        XCTAssertTrue(digest.text.contains("feature/x"))
        XCTAssertTrue(digest.text.contains("2026-07-28"))
        XCTAssertTrue(digest.text.contains("question"))
        XCTAssertTrue(digest.text.contains("reply"))
        XCTAssertTrue(digest.text.contains("Claude Code's turn recap"))
    }

    func testArchiveSessionsAreLabelled() {
        let digest = SessionDigest(
            session: SessionFactory.archive(endedAt: Date()),
            turns: turns(prompts: ["question"])
        )
        XCTAssertTrue(digest.text.contains("transcript was deleted"))
    }

    // MARK: - First 3 + last 2 selection

    func testSelectsHeadAndTailPrompts() {
        let prompts = (1...10).map { "prompt-\($0)" }
        let digest = SessionDigest(session: SessionFactory.make(), turns: turns(prompts: prompts))

        for kept in ["prompt-1", "prompt-2", "prompt-3", "prompt-9", "prompt-10"] {
            XCTAssertTrue(digest.text.contains(kept), "\(kept) should have been sent")
        }
        for skipped in ["prompt-5", "prompt-6", "prompt-7"] {
            XCTAssertFalse(digest.text.contains(skipped), "\(skipped) should not have been sent")
        }
        XCTAssertTrue(digest.text.contains("5 intermediate steps skipped"))
    }

    /// In a session with few prompts nothing must be skipped.
    func testShortSessionsKeepEveryPrompt() {
        let prompts = ["one", "two", "three", "four"]
        let digest = SessionDigest(session: SessionFactory.make(), turns: turns(prompts: prompts))
        for prompt in prompts {
            XCTAssertTrue(digest.text.contains(prompt))
        }
        XCTAssertFalse(digest.text.contains("skipped"))
    }

    func testHeadAndTailHelper() {
        let selection = SessionDigest.headAndTail((1...8).map(String.init), head: 3, tail: 2)
        XCTAssertEqual(selection.map(\.label), ["1", "2", "3", "…", "7", "8"])
        XCTAssertEqual(selection.map(\.text).first, "1")
        XCTAssertEqual(selection.map(\.text).last, "8")
        XCTAssertTrue(selection[3].text.contains("3 intermediate steps"))
    }

    func testHeadAndTailWithEmptyInput() {
        XCTAssertTrue(SessionDigest.headAndTail([], head: 3, tail: 2).isEmpty)
    }

    // MARK: - Trimming

    /// The longest single prompt measured is 48 KB; it must be clipped per field.
    func testLongFieldsAreClipped() {
        let huge = String(repeating: "a", count: 50_000)
        let digest = SessionDigest(session: SessionFactory.make(), turns: turns(prompts: [huge]))
        XCTAssertLessThanOrEqual(digest.byteCount, SessionDigest.byteLimit)
    }

    /// The total must be capped too: 20 long prompts are individually under the limit but exceed
    /// it together.
    func testTotalIsCappedAcrossFields() {
        let prompts = (1...20).map { _ in String(repeating: "b", count: 1400) }
        let replies = (1...5).map { _ in String(repeating: "c", count: 1400) }
        let digest = SessionDigest(
            session: SessionFactory.make(),
            turns: turns(prompts: prompts, replies: replies)
        )
        XCTAssertLessThanOrEqual(digest.byteCount, SessionDigest.byteLimit)
    }

    /// Turkish characters are multi-byte; trimming must not cut one in half and corrupt the text.
    func testClippingDoesNotBreakMultiByteCharacters() {
        let turkish = String(repeating: "şğüöçİı", count: 5000)
        let digest = SessionDigest(session: SessionFactory.make(), turns: turns(prompts: [turkish]))
        XCTAssertLessThanOrEqual(digest.byteCount, SessionDigest.byteLimit)
        XCTAssertFalse(digest.text.isEmpty)
        // It must still decode as valid UTF-8.
        XCTAssertNotNil(String(data: Data(digest.text.utf8), encoding: .utf8))
    }

    func testWhitespaceIsCollapsedInFields() {
        let digest = SessionDigest(
            session: SessionFactory.make(),
            turns: turns(prompts: ["multi\n\n\nline     prompt"])
        )
        XCTAssertTrue(digest.text.contains("multi line prompt"))
    }

    // MARK: - Fingerprint

    func testFingerprintIsStableForSameInput() {
        let session = SessionFactory.make()
        let input = turns(prompts: ["same"])
        XCTAssertEqual(
            SessionDigest(session: session, turns: input).fingerprint,
            SessionDigest(session: session, turns: input).fingerprint
        )
    }

    func testFingerprintChangesWhenPromptsChange() {
        let session = SessionFactory.make()
        XCTAssertNotEqual(
            SessionDigest(session: session, turns: turns(prompts: ["one"])).fingerprint,
            SessionDigest(session: session, turns: turns(prompts: ["one", "two"])).fingerprint
        )
    }

    func testFingerprintChangesWhenTitleChanges() {
        let input = turns(prompts: ["same"])
        XCTAssertNotEqual(
            SessionDigest(session: SessionFactory.make(title: "A"), turns: input).fingerprint,
            SessionDigest(session: SessionFactory.make(title: "B"), turns: input).fingerprint
        )
    }

    func testFingerprintIsSha256Hex() {
        let digest = SessionDigest(session: SessionFactory.make(), turns: turns(prompts: ["x"]))
        XCTAssertEqual(digest.fingerprint.count, 64)
        XCTAssertTrue(digest.fingerprint.allSatisfy { $0.isHexDigit })
    }
}
