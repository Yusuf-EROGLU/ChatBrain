import XCTest
@testable import Chatbrain

final class TitleResolverTests: XCTestCase {

    func testCustomTitleWinsOverEverything() {
        let (title, source) = TitleResolver.resolve(
            customTitle: "release-checklist",
            aiTitle: "signup-form-bug-fixes",
            firstPrompt: "could you review the PR from this branch to master, the last 30 commits?",
            slug: "lutfen-kritiklere-once-vererek-glittery-allen",
            historyPrompt: "something else"
        )
        XCTAssertEqual(title, "release-checklist")
        XCTAssertEqual(source, .custom)
    }

    func testAiTitleWinsWhenNoCustomTitle() {
        let (title, source) = TitleResolver.resolve(
            customTitle: nil,
            aiTitle: "Fix Zenject EntryPointNotFoundException in the installer",
            firstPrompt: "temp",
            slug: nil,
            historyPrompt: nil
        )
        XCTAssertEqual(title, "Fix Zenject EntryPointNotFoundException in the installer")
        XCTAssertEqual(source, .ai)
    }

    /// A slug has the shape "first prompt plus two random words", so the prompt itself is more
    /// informative and comes first in the order.
    func testFirstPromptPreferredOverSlug() {
        let (title, source) = TitleResolver.resolve(
            customTitle: nil,
            aiTitle: nil,
            firstPrompt: "how do I update my current claude version",
            slug: "how-do-i-update-glittery-allen",
            historyPrompt: nil
        )
        XCTAssertEqual(title, "how do I update my current claude version")
        XCTAssertEqual(source, .prompt)
    }

    func testFallsBackToSlugThenHistoryThenNone() {
        XCTAssertEqual(
            TitleResolver.resolve(customTitle: nil, aiTitle: nil, firstPrompt: nil,
                                  slug: "a-slug", historyPrompt: "a prompt from history").source,
            .slug
        )
        XCTAssertEqual(
            TitleResolver.resolve(customTitle: nil, aiTitle: nil, firstPrompt: nil,
                                  slug: nil, historyPrompt: "a prompt from history").source,
            .history
        )
        let empty = TitleResolver.resolve(customTitle: nil, aiTitle: nil, firstPrompt: nil,
                                         slug: nil, historyPrompt: nil)
        XCTAssertEqual(empty.source, TitleSource.none)
        XCTAssertEqual(empty.title, "Untitled session")
    }

    /// A multi-line brief opening with a markdown heading must produce a readable single line:
    /// the `#` is dropped and later lines do not bleed into the title.
    func testMultilineMarkdownPromptCollapsesToSingleLine() throws {
        let prompt = """
        # Project: "Artifact Comments" — a desktop app for commenting on Claude artifacts

        I want you to help me build a desktop application from scratch.
        """
        let title = try XCTUnwrap(TitleResolver.summarize(prompt))
        XCTAssertEqual(title, #"Project: "Artifact Comments" — a desktop app for commenting on Claude artifacts"#)
        XCTAssertFalse(title.contains("\n"))
        XCTAssertFalse(title.hasPrefix("#"))
        XCTAssertFalse(title.contains("desktop application from scratch"))
    }

    /// A first line longer than 80 characters must be truncated.
    func testLongFirstLineIsTruncatedWithEllipsis() throws {
        let prompt = "## before you can fix or document the problem you need to review the growth of the search feature and the bundle exercise flow"
        let title = try XCTUnwrap(TitleResolver.summarize(prompt))
        XCTAssertTrue(title.hasSuffix("…"))
        XCTAssertLessThanOrEqual(title.count, TitleResolver.maximumLength + 1)
        XCTAssertTrue(title.hasPrefix("before you can fix"))
    }

    func testWhitespaceIsCollapsed() {
        XCTAssertEqual(TitleResolver.summarize("  lots    of     whitespace  "), "lots of whitespace")
    }

    func testVeryShortLinesAreSkippedWhenFindingTitleLine() {
        XCTAssertEqual(TitleResolver.summarize("-\n\nthe actual content is here"), "the actual content is here")
    }

    func testTruncationDoesNotCutMidWord() {
        let text = "words words words words words words words words words words words words"
        let truncated = TitleResolver.truncate(text, to: 40)
        XCTAssertTrue(truncated.hasSuffix("…"))
        XCTAssertLessThanOrEqual(truncated.count, 41)
        XCTAssertFalse(truncated.dropLast().hasSuffix(" "))
    }

    func testShortTextIsNotTruncated() {
        XCTAssertEqual(TitleResolver.truncate("short", to: 80), "short")
    }
}
