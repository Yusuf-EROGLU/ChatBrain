import XCTest
@testable import Chatbrain

final class LocalSummarizerTests: XCTestCase {

    private func turn(_ kind: TranscriptTurn.Kind, _ text: String, id: Int = 0) -> TranscriptTurn {
        TranscriptTurn(id: id, kind: kind, text: text, timestamp: nil)
    }

    // MARK: - Source order

    /// The recap Claude Code writes itself comes before everything: it is a full sentence in the
    /// shape "what was done + next step", better than anything we could derive.
    func testRecapWinsOverReplyAndPrompts() {
        var session = SessionFactory.make(firstPrompt: "a question")
        session.awaySummary = "Ran the security review: no critical issues."

        let summary = LocalSummarizer.summarize(session: session, turns: [
            turn(.prompt, "a question"),
            turn(.reply, "A long reply text goes here."),
        ])
        XCTAssertEqual(summary.source, .recap)
        XCTAssertEqual(summary.text, "Ran the security review: no critical issues.")
    }

    /// When the recap is not on `SessionSummary` it must still be found in the flow's `recap` turn.
    func testRecapIsFoundInTurnsWhenNotOnSummary() {
        let summary = LocalSummarizer.summarize(
            session: SessionFactory.make(),
            turns: [turn(.recap, "First recap"), turn(.reply, "reply"), turn(.recap, "Last recap", id: 2)]
        )
        XCTAssertEqual(summary.source, .recap)
        XCTAssertEqual(summary.text, "Last recap", "the most recently written recap must be used")
    }

    func testFallsBackToLastReply() {
        let summary = LocalSummarizer.summarize(
            session: SessionFactory.make(),
            turns: [
                turn(.prompt, "question"),
                turn(.reply, "First reply"),
                turn(.reply, "This is the last reply.", id: 2),
            ]
        )
        XCTAssertEqual(summary.source, .reply)
        XCTAssertEqual(summary.text, "This is the last reply.")
    }

    /// Archive sessions have no replies; the summary must come from the prompts.
    func testFallsBackToPromptsWhenNoReply() {
        let summary = LocalSummarizer.summarize(
            session: SessionFactory.make(),
            turns: [turn(.prompt, "my first question"), turn(.prompt, "my last question", id: 1)]
        )
        XCTAssertEqual(summary.source, .prompts)
        XCTAssertTrue(summary.text.contains("my first question"))
        XCTAssertTrue(summary.text.contains("my last question"))
    }

    /// In a single-prompt session there is no point writing the same text twice.
    func testSinglePromptIsNotRepeated() {
        let summary = LocalSummarizer.summarize(
            session: SessionFactory.make(),
            turns: [turn(.prompt, "my only question")]
        )
        XCTAssertEqual(summary.text, "my only question")
        XCTAssertFalse(summary.text.contains("→"))
    }

    /// With an empty flow it must fall back to `SessionSummary`'s first/last prompt (archive path).
    func testUsesSummaryPromptsWhenTurnsAreEmpty() {
        let session = SessionFactory.make(firstPrompt: "first from the summary", lastPrompt: "last from the summary")
        let summary = LocalSummarizer.summarize(session: session, turns: [])
        XCTAssertEqual(summary.source, .prompts)
        XCTAssertTrue(summary.text.contains("first from the summary"))
    }

    func testEmptyWhenNothingToSummarize() {
        let session = SessionFactory.make(firstPrompt: nil, lastPrompt: nil)
        let summary = LocalSummarizer.summarize(session: session, turns: [])
        XCTAssertEqual(summary.source, .none)
        XCTAssertTrue(summary.isEmpty)
    }

    // MARK: - Processing the reply text

    /// Replies often open with a markdown heading; the marker goes, the text stays.
    func testMarkdownHeadingBecomesPlainSummary() {
        let reply = """
        ## Milestone 5 complete — the API bridge (streaming + caching) ✅

        The core of the app is built and verified.
        """
        let text = try? XCTUnwrap(LocalSummarizer.leadingSentences(of: reply))
        XCTAssertNotNil(text)
        XCTAssertTrue(text!.hasPrefix("Milestone 5 complete"))
        XCTAssertFalse(text!.contains("#"))
    }

    /// A summary starting with a code block tells you nothing; it must be skipped.
    func testCodeFencesAreSkipped() throws {
        let reply = """
        ```swift
        let x = 1
        print(x)
        ```
        The actual explanation after the code block.
        """
        let text = try XCTUnwrap(LocalSummarizer.leadingSentences(of: reply))
        XCTAssertEqual(text, "The actual explanation after the code block.")
        XCTAssertFalse(text.contains("let x"))
    }

    func testInlineMarkdownMarkersAreRemoved() {
        XCTAssertEqual(
            LocalSummarizer.stripMarkdownMarkers("- a line with **bold** and `code`"),
            "a line with bold and code"
        )
        XCTAssertEqual(LocalSummarizer.stripMarkdownMarkers("### Heading"), "Heading")
        XCTAssertEqual(LocalSummarizer.stripMarkdownMarkers("> quote"), "quote")
        XCTAssertEqual(LocalSummarizer.stripMarkdownMarkers("• bullet"), "bullet")
    }

    func testSummaryIsTruncatedToLimit() {
        let long = String(repeating: "word ", count: 200)
        let summary = LocalSummarizer.summarize(
            session: SessionFactory.make(),
            turns: [turn(.reply, long)]
        )
        XCTAssertLessThanOrEqual(summary.text.count, LocalSummarizer.characterLimit + 1)
        XCTAssertTrue(summary.text.hasSuffix("…"))
    }

    func testReplyWithOnlyCodeYieldsNil() {
        let reply = """
        ```
        sadece kod
        ```
        """
        XCTAssertNil(LocalSummarizer.leadingSentences(of: reply))
    }

    /// Claude Code appends a hint to the recap; it must not be shown as part of the summary.
    func testRecapHintSuffixIsStrippedByParser() {
        XCTAssertEqual(
            AwaySummary.clean("Did something. (disable recaps in /config)"),
            "Did something."
        )
    }
}
