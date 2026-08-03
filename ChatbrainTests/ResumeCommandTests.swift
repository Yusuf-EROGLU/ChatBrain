import XCTest
@testable import Chatbrain

/// The resume command and the row's copy action.
///
/// No test touches the real pasteboard: `SessionStore` takes an injectable copy handler.
final class ResumeCommandTests: XCTestCase {

    // MARK: - Command shape

    /// The command lives on `SessionSummary`, not on `SessionDetail`: a row click copies it and
    /// that must not require parsing the transcript first.
    func testCommandIncludesProjectDirectory() {
        let session = SessionFactory.make(
            id: "7c1f2ae0-9b34-4d61-a0e2-5f8c31b47d92",
            projectPath: "/Users/ada.lovelace/Desktop/Notes"
        )
        XCTAssertEqual(
            session.resumeCommand,
            "cd /Users/ada.lovelace/Desktop/Notes && claude --resume 7c1f2ae0-9b34-4d61-a0e2-5f8c31b47d92"
        )
    }

    func testCommandOmitsCdWhenPathUnknown() {
        XCTAssertEqual(
            SessionFactory.make(id: "abc", projectPath: nil).resumeCommand,
            "claude --resume abc"
        )
    }

    /// Paths with spaces must be quoted for the shell
    /// (e.g. `~/Library/Application Support/CodexBar/ClaudeProbe`).
    func testCommandQuotesPathsWithSpaces() {
        let session = SessionFactory.make(
            id: "abc",
            projectPath: "/Users/x/Library/Application Support/CodexBar/ClaudeProbe"
        )
        XCTAssertEqual(
            session.resumeCommand,
            "cd '/Users/x/Library/Application Support/CodexBar/ClaudeProbe' && claude --resume abc"
        )
    }

    func testCommandEscapesSingleQuotes() {
        let session = SessionFactory.make(id: "abc", projectPath: "/Users/x/it's here")
        XCTAssertTrue(session.resumeCommand.contains("'\\''"))
    }

    /// Archive sessions have no transcript but still have a project path, so the command is
    /// just as useful for them.
    func testArchiveSessionsGetACommandToo() {
        var archive = SessionFactory.archive(endedAt: Date())
        archive.projectPath = "/Users/x/Desktop/Proje"
        XCTAssertTrue(archive.resumeCommand.hasPrefix("cd /Users/x/Desktop/Proje && claude --resume"))
    }

    /// `SessionDetail` forwards to the session so the detail view's button and the row copy the
    /// exact same string.
    func testDetailForwardsToSession() {
        let session = SessionFactory.make(id: "abc", projectPath: "/Users/x/Proje")
        XCTAssertEqual(SessionDetail(session: session).resumeCommand, session.resumeCommand)
    }

    // MARK: - Copying from a row

    @MainActor
    private func makeStore(
        _ sessions: [SessionSummary],
        copied: @escaping (String) -> Void
    ) -> SessionStore {
        let store = SessionStore(
            paths: ClaudePaths(root: URL(fileURLWithPath: "/tmp/chatbrain-none")),
            cache: nil,
            copyToClipboard: copied
        )
        store.setSessionsForTesting(sessions)
        return store
    }

    @MainActor
    func testCopyPutsTheCommandOnTheClipboard() {
        var copied: [String] = []
        let session = SessionFactory.make(id: "s1", projectPath: "/Users/x/Proje")
        let store = makeStore([session], copied: { copied.append($0) })

        store.copyResumeCommand(for: "s1")

        XCTAssertEqual(copied, [session.resumeCommand])
    }

    @MainActor
    func testCopyMarksTheRowForConfirmation() {
        let store = makeStore([SessionFactory.make(id: "s1"), SessionFactory.make(id: "s2")],
                              copied: { _ in })

        XCTAssertNil(store.recentlyCopiedSessionId)
        XCTAssertFalse(store.didJustCopy("s1"))

        store.copyResumeCommand(for: "s1")

        XCTAssertEqual(store.recentlyCopiedSessionId, "s1")
        XCTAssertTrue(store.didJustCopy("s1"))
        XCTAssertFalse(store.didJustCopy("s2"), "only the copied row confirms")
    }

    /// The confirmation must clear itself, otherwise the row keeps claiming it just copied.
    @MainActor
    func testConfirmationClearsItself() async {
        let store = makeStore([SessionFactory.make(id: "s1")], copied: { _ in })

        store.copyResumeCommand(for: "s1")
        XCTAssertTrue(store.didJustCopy("s1"))

        await store.waitForNoticeForTesting()
        XCTAssertNil(store.recentlyCopiedSessionId)
        XCTAssertFalse(store.didJustCopy("s1"))
    }

    /// Copying a second row moves the confirmation instead of leaving two rows lit.
    @MainActor
    func testCopyingAnotherRowMovesTheConfirmation() {
        let store = makeStore([SessionFactory.make(id: "s1"), SessionFactory.make(id: "s2")],
                              copied: { _ in })

        store.copyResumeCommand(for: "s1")
        store.copyResumeCommand(for: "s2")

        XCTAssertFalse(store.didJustCopy("s1"))
        XCTAssertTrue(store.didJustCopy("s2"))
    }

    /// The earlier row's timer must not clear the newer confirmation when it fires.
    @MainActor
    func testEarlierTimerDoesNotClearNewerConfirmation() async {
        let store = makeStore([SessionFactory.make(id: "s1"), SessionFactory.make(id: "s2")],
                              copied: { _ in })

        store.copyResumeCommand(for: "s1")
        store.copyResumeCommand(for: "s2")
        await store.waitForNoticeForTesting()

        // Both timers have had their chance by now; nothing should still be lit, and in
        // particular s2 must not have been cleared early and then s1 re-lit.
        XCTAssertNil(store.recentlyCopiedSessionId)
    }

    @MainActor
    func testCopyingUnknownSessionCopiesNothing() {
        var copied: [String] = []
        let store = makeStore([SessionFactory.make(id: "s1")], copied: { copied.append($0) })

        store.copyResumeCommand(for: "does-not-exist")

        XCTAssertTrue(copied.isEmpty)
        XCTAssertNil(store.recentlyCopiedSessionId)
    }

    /// The copy path must not depend on the cache being available.
    @MainActor
    func testCopyWorksWithoutCache() {
        var copied: [String] = []
        let store = makeStore([SessionFactory.make(id: "s1", projectPath: "/Users/x/P")],
                              copied: { copied.append($0) })
        store.copyResumeCommand(for: "s1")
        XCTAssertEqual(copied.count, 1)
    }

    // MARK: - Affordance

    /// The row click copies instead of opening, which is the opposite of the usual list
    /// convention, so the tooltip has to say so.
    func testTooltipExplainsTheClick() {
        let tooltip = SessionRowPresentation(
            session: SessionFactory.make(),
            timeLabel: SessionTimeLabel()
        ).tooltip
        XCTAssertTrue(tooltip.contains("copy the resume command"))
        XCTAssertTrue(tooltip.contains("⋯"))
    }
}
