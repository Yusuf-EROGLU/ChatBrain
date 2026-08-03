import AppKit
import XCTest
@testable import Chatbrain

/// A single click copies, a double click opens the session in a terminal.
///
/// No test here opens a terminal window: `TerminalLauncher` takes an injectable `openFile`, so
/// the real script writing is exercised while LaunchServices is never called.
final class TerminalLaunchTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-term-tests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
    }

    /// Records what would have been handed to LaunchServices.
    private final class OpenRecorder {
        var opened: [URL] = []
        var result = true
    }

    private func makeLauncher(_ recorder: OpenRecorder) -> TerminalLauncher {
        TerminalLauncher(directory: directory) { url in
            recorder.opened.append(url)
            return recorder.result
        }
    }

    // MARK: - Reading the click count

    func testOneClickCopiesAndTwoOpenATerminal() {
        XCTAssertEqual(RowClickRouter.action(clickCount: 1), .copyResumeCommand)
        XCTAssertEqual(RowClickRouter.action(clickCount: 2), .openInTerminal)
    }

    /// A third click must not open a second window. Once the pair has fired, the rest of the
    /// burst is dropped.
    func testFurtherClicksInOneBurstAreIgnored() {
        XCTAssertEqual(RowClickRouter.action(clickCount: 3), .ignore)
        XCTAssertEqual(RowClickRouter.action(clickCount: 4), .ignore)
    }

    /// Keyboard activation has no mouse event behind it, and it should behave like a plain click
    /// rather than doing nothing.
    func testNoMouseEventCountsAsASingleClick() {
        XCTAssertEqual(RowClickRouter.action(clickCount: nil), .copyResumeCommand)
        XCTAssertEqual(RowClickRouter.action(clickCount: 0), .copyResumeCommand)
    }

    func testClickCountComesFromMouseEvents() throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 2,
            pressure: 1
        ))
        XCTAssertEqual(RowClickRouter.clickCount(of: event), 2)
    }

    /// `NSEvent.clickCount` **raises** on a non-mouse event, so the type has to be checked before
    /// it is read. Without that guard, activating a row from the keyboard would take the app down.
    func testKeyEventsYieldNoClickCount() throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: " ",
            charactersIgnoringModifiers: " ",
            isARepeat: false,
            keyCode: 49
        ))
        XCTAssertNil(RowClickRouter.clickCount(of: event))
        XCTAssertNil(RowClickRouter.clickCount(of: nil))
    }

    // MARK: - The script

    /// The promise: what a double click runs is exactly what a single click copies.
    func testScriptRunsTheResumeCommandVerbatim() {
        let session = SessionFactory.make(id: "s1", projectPath: "/Users/x/Desktop/Proje")
        let script = TerminalLauncher.script(for: session)

        XCTAssertTrue(script.contains(session.resumeCommand),
                      "the script must run the same command the clipboard gets")
        XCTAssertTrue(script.hasPrefix("#!/bin/zsh\n"))
    }

    /// Quoting is inherited from `resumeCommand`, so a path with spaces stays one argument.
    func testScriptKeepsPathsWithSpacesQuoted() {
        let session = SessionFactory.make(
            id: "s1",
            projectPath: "/Users/x/Library/Application Support/CodexBar/ClaudeProbe"
        )
        XCTAssertTrue(TerminalLauncher.script(for: session)
            .contains("cd '/Users/x/Library/Application Support/CodexBar/ClaudeProbe' && claude --resume s1"))
    }

    /// When the session ends the window should hold a usable shell rather than a dead
    /// "[Process completed]" — and an error from the command above stays readable.
    func testScriptHandsTheWindowToAnInteractiveShell() {
        let script = TerminalLauncher.script(for: SessionFactory.make())
        XCTAssertTrue(script.contains(#"exec "${SHELL:-/bin/zsh}" -i"#))
    }

    func testScriptNameIsStablePerSession() {
        let session = SessionFactory.make(id: "7c1f2ae0-9b34-4d61-a0e2-5f8c31b47d92")
        XCTAssertEqual(TerminalLauncher.scriptName(for: session),
                       "chatbrain-resume-7c1f2ae0-9b34-4d61-a0e2-5f8c31b47d92.command")
        XCTAssertEqual(TerminalLauncher.scriptName(for: session),
                       TerminalLauncher.scriptName(for: session),
                       "clicking the same row twice must reuse one file")
    }

    /// A name is derived rather than trusted, so an id that never reaches the shell still cannot
    /// reach outside the script directory either.
    func testScriptNameCannotEscapeTheDirectory() {
        let name = TerminalLauncher.scriptName(for: SessionFactory.make(id: "../../etc/passwd"))
        XCTAssertFalse(name.contains("/"))
        XCTAssertFalse(name.contains(".."))
        XCTAssertTrue(name.hasSuffix(".command"))
    }

    // MARK: - Refusing unsafe ids

    /// The id is interpolated into the script unquoted, as part of `resumeCommand`. Every real id
    /// is a UUID; anything a shell could act on is refused rather than escaped.
    func testShellSafetyOfSessionIds() {
        XCTAssertTrue(TerminalLauncher.isShellSafe(sessionId: "7c1f2ae0-9b34-4d61-a0e2-5f8c31b47d92"))
        XCTAssertTrue(TerminalLauncher.isShellSafe(sessionId: "abc_123.4"))

        XCTAssertFalse(TerminalLauncher.isShellSafe(sessionId: ""))
        XCTAssertFalse(TerminalLauncher.isShellSafe(sessionId: "abc; rm -rf /"))
        XCTAssertFalse(TerminalLauncher.isShellSafe(sessionId: "abc$(whoami)"))
        XCTAssertFalse(TerminalLauncher.isShellSafe(sessionId: "abc`id`"))
        XCTAssertFalse(TerminalLauncher.isShellSafe(sessionId: "abc def"))
        XCTAssertFalse(TerminalLauncher.isShellSafe(sessionId: "abc\ndone"))
        XCTAssertFalse(TerminalLauncher.isShellSafe(sessionId: "abc'"))
        // Would be read as an option rather than a value.
        XCTAssertFalse(TerminalLauncher.isShellSafe(sessionId: "-rf"))
    }

    func testUnsafeIdWritesNothingAndOpensNothing() {
        let recorder = OpenRecorder()
        let launcher = makeLauncher(recorder)

        XCTAssertThrowsError(try launcher.launch(SessionFactory.make(id: "abc; rm -rf /"))) { error in
            XCTAssertEqual(error as? TerminalLauncher.Failure, .unsafeSessionId("abc; rm -rf /"))
        }
        XCTAssertTrue(recorder.opened.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path),
                       "nothing should have been written at all")
    }

    // MARK: - Launching

    func testLaunchWritesAnExecutableScriptAndOpensIt() throws {
        let recorder = OpenRecorder()
        let session = SessionFactory.make(id: "s1", projectPath: "/Users/x/Proje")

        let url = try makeLauncher(recorder).launch(session)

        XCTAssertEqual(recorder.opened, [url])
        XCTAssertEqual(url.lastPathComponent, TerminalLauncher.scriptName(for: session))

        let contents = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(contents.contains(session.resumeCommand))

        // Terminal will not run a file it cannot execute.
        let permissions = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        )
        XCTAssertEqual(permissions.int16Value, 0o755)
    }

    func testRelaunchingOverwritesTheSameFile() throws {
        let recorder = OpenRecorder()
        let launcher = makeLauncher(recorder)
        let session = SessionFactory.make(id: "s1")

        let first = try launcher.launch(session)
        let second = try launcher.launch(session)

        XCTAssertEqual(first, second)
        let scripts = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(scripts.count, 1, "double-clicking a row repeatedly must not pile up files")

        // The permissions have to survive the atomic rewrite, which replaces the file.
        let permissions = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: second.path)[.posixPermissions] as? NSNumber
        )
        XCTAssertEqual(permissions.int16Value, 0o755)
    }

    func testLaunchReportsWhenNothingHandlesTheFile() {
        let recorder = OpenRecorder()
        recorder.result = false

        XCTAssertThrowsError(try makeLauncher(recorder).launch(SessionFactory.make(id: "s1"))) { error in
            guard case .couldNotOpen = error as? TerminalLauncher.Failure else {
                return XCTFail("expected .couldNotOpen, got \(error)")
            }
        }
    }

    // MARK: - Housekeeping

    func testStaleScriptsAreRemovedAndOtherFilesLeftAlone() throws {
        let recorder = OpenRecorder()
        let launcher = makeLauncher(recorder)
        let fresh = try launcher.launch(SessionFactory.make(id: "fresh"))

        let old = directory.appendingPathComponent("chatbrain-resume-old.command")
        try "#!/bin/zsh\n".write(to: old, atomically: true, encoding: .utf8)
        let foreign = directory.appendingPathComponent("someone-elses.txt")
        try "keep me".write(to: foreign, atomically: true, encoding: .utf8)

        // Two hours on, with a one-hour lifetime.
        launcher.removeStaleScripts(now: Date().addingTimeInterval(7200))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path),
                      "only files this launcher wrote may be deleted")

        // A script written moments ago is still needed: Terminal may not have read it yet.
        let current = try launcher.launch(SessionFactory.make(id: "current"))
        launcher.removeStaleScripts(now: Date())
        XCTAssertTrue(FileManager.default.fileExists(atPath: current.path))
    }

    func testRemovingStaleScriptsToleratesAMissingDirectory() {
        let recorder = OpenRecorder()
        makeLauncher(recorder).removeStaleScripts()
    }

    // MARK: - Through the store

    @MainActor
    private func makeStore(
        _ sessions: [SessionSummary],
        recorder: OpenRecorder,
        copied: @escaping (String) -> Void = { _ in }
    ) -> SessionStore {
        let store = SessionStore(
            paths: ClaudePaths(root: URL(fileURLWithPath: "/tmp/chatbrain-none")),
            cache: nil,
            copyToClipboard: copied,
            terminal: makeLauncher(recorder)
        )
        store.setSessionsForTesting(sessions)
        return store
    }

    @MainActor
    func testSingleClickCopiesAndOpensNothing() {
        var copied: [String] = []
        let recorder = OpenRecorder()
        let session = SessionFactory.make(id: "s1", projectPath: "/Users/x/Proje")
        let store = makeStore([session], recorder: recorder, copied: { copied.append($0) })

        store.rowClicked("s1", clickCount: 1)

        XCTAssertEqual(copied, [session.resumeCommand])
        XCTAssertTrue(recorder.opened.isEmpty, "one click must never launch a terminal")
        XCTAssertEqual(store.notice(for: "s1"), .resumeCommandCopied)
    }

    @MainActor
    func testDoubleClickOpensATerminal() throws {
        let recorder = OpenRecorder()
        let session = SessionFactory.make(id: "s1", projectPath: "/Users/x/Proje")
        let store = makeStore([session], recorder: recorder)

        store.rowClicked("s1", clickCount: 2)

        XCTAssertEqual(recorder.opened.count, 1)
        let script = try String(contentsOf: try XCTUnwrap(recorder.opened.first), encoding: .utf8)
        XCTAssertTrue(script.contains(session.resumeCommand))

        guard case .openingInTerminal = store.notice(for: "s1") else {
            return XCTFail("expected the row to say it is opening a terminal")
        }
    }

    /// The two halves of one double click: the first fires the copy, the second the terminal.
    /// Copying as well is harmless and deliberate — the command is on the clipboard either way.
    @MainActor
    func testTheClicksOfADoubleClickBothLand() {
        var copied: [String] = []
        let recorder = OpenRecorder()
        let store = makeStore([SessionFactory.make(id: "s1")], recorder: recorder,
                              copied: { copied.append($0) })

        store.rowClicked("s1", clickCount: 1)
        store.rowClicked("s1", clickCount: 2)

        XCTAssertEqual(copied.count, 1)
        XCTAssertEqual(recorder.opened.count, 1)
    }

    @MainActor
    func testATripleClickStillOpensOnlyOneWindow() {
        let recorder = OpenRecorder()
        let store = makeStore([SessionFactory.make(id: "s1")], recorder: recorder)

        store.rowClicked("s1", clickCount: 1)
        store.rowClicked("s1", clickCount: 2)
        store.rowClicked("s1", clickCount: 3)
        store.rowClicked("s1", clickCount: 4)

        XCTAssertEqual(recorder.opened.count, 1)
    }

    @MainActor
    func testFailureIsReportedOnTheRow() {
        let recorder = OpenRecorder()
        recorder.result = false
        let store = makeStore([SessionFactory.make(id: "s1")], recorder: recorder)

        XCTAssertFalse(store.openInTerminal(for: "s1"))

        guard case .terminalLaunchFailed(let reason) = store.notice(for: "s1") else {
            return XCTFail("a failed launch has to say so, since nothing else takes focus")
        }
        XCTAssertFalse(reason.isEmpty)
    }

    @MainActor
    func testOpeningAnUnknownSessionDoesNothing() {
        let recorder = OpenRecorder()
        let store = makeStore([SessionFactory.make(id: "s1")], recorder: recorder)

        XCTAssertFalse(store.openInTerminal(for: "does-not-exist"))
        XCTAssertTrue(recorder.opened.isEmpty)
        XCTAssertNil(store.notice(for: "does-not-exist"))
    }

    /// Archive sessions have no transcript, so `claude --resume` will fail — but that failure
    /// belongs to Claude Code, in a window where the user can read it. Refusing to open would
    /// just hide the reason.
    @MainActor
    func testArchiveSessionsCanBeOpenedToo() {
        let recorder = OpenRecorder()
        var archive = SessionFactory.archive(id: "a1", endedAt: Date())
        archive.projectPath = "/Users/x/Desktop/Proje"
        let store = makeStore([archive], recorder: recorder)

        XCTAssertTrue(store.openInTerminal(for: "a1"))
        XCTAssertEqual(recorder.opened.count, 1)
    }

    // MARK: - Live sessions

    /// Resuming a session that is running right now leaves two Claude Code processes appending to
    /// one transcript, so a double click warns instead of launching.
    @MainActor
    func testDoubleClickingALiveSessionWarnsInsteadOfOpening() {
        let recorder = OpenRecorder()
        let live = SessionFactory.make(id: "s1", live: SessionFactory.live(busy: false, sessionId: "s1"))
        let store = makeStore([live], recorder: recorder)

        store.rowClicked("s1", clickCount: 2)

        XCTAssertTrue(recorder.opened.isEmpty, "a live session must not be resumed by accident")
        XCTAssertEqual(store.notice(for: "s1"), .sessionAlreadyOpen(isBusy: false))
    }

    /// Whether Claude Code is mid-turn changes the wording, so the state is carried in the notice.
    @MainActor
    func testTheWarningSaysWhetherTheSessionIsBusy() {
        let recorder = OpenRecorder()
        let busy = SessionFactory.make(id: "s1", live: SessionFactory.live(busy: true, sessionId: "s1"))
        let store = makeStore([busy], recorder: recorder)

        store.openInTerminal(for: "s1")

        XCTAssertEqual(store.notice(for: "s1"), .sessionAlreadyOpen(isBusy: true))
    }

    /// The `⋯` menu and the detail button pass `force`, and their labels say a second window is
    /// what you get — so that path goes through.
    @MainActor
    func testForcingOpensALiveSessionAnyway() {
        let recorder = OpenRecorder()
        let live = SessionFactory.make(id: "s1", live: SessionFactory.live(busy: true, sessionId: "s1"))
        let store = makeStore([live], recorder: recorder)

        XCTAssertTrue(store.openInTerminal(for: "s1", force: true))
        XCTAssertEqual(recorder.opened.count, 1)
        guard case .openingInTerminal = store.notice(for: "s1") else {
            return XCTFail("a forced launch reports like any other")
        }
    }

    /// Only live sessions are held back; a finished one opens on the first double click.
    @MainActor
    func testANonLiveSessionNeedsNoConfirmation() {
        let recorder = OpenRecorder()
        let store = makeStore([SessionFactory.make(id: "s1")], recorder: recorder)

        store.rowClicked("s1", clickCount: 2)

        XCTAssertEqual(recorder.opened.count, 1)
    }

    /// A single click on a live row still copies — the warning belongs to the double click only.
    @MainActor
    func testSingleClickOnALiveSessionStillCopies() {
        var copied: [String] = []
        let recorder = OpenRecorder()
        let live = SessionFactory.make(id: "s1", live: SessionFactory.live(busy: true, sessionId: "s1"))
        let store = makeStore([live], recorder: recorder, copied: { copied.append($0) })

        store.rowClicked("s1", clickCount: 1)

        XCTAssertEqual(copied, [live.resumeCommand])
        XCTAssertEqual(store.notice(for: "s1"), .resumeCommandCopied)
    }

    @MainActor
    func testTheTerminalNoticeClearsItself() async {
        let recorder = OpenRecorder()
        let store = makeStore([SessionFactory.make(id: "s1")], recorder: recorder)

        store.openInTerminal(for: "s1")
        XCTAssertNotNil(store.notice(for: "s1"))

        await store.waitForNoticeForTesting()
        XCTAssertNil(store.notice(for: "s1"))
    }

    // MARK: - Affordance

    /// A double click is not discoverable, so the tooltip and the ⋯ menu both have to mention it.
    func testTooltipMentionsBothClicks() {
        let tooltip = SessionRowPresentation(
            session: SessionFactory.make(),
            timeLabel: SessionTimeLabel()
        ).tooltip
        XCTAssertTrue(tooltip.contains("copy the resume command"))
        XCTAssertTrue(tooltip.contains("Double-click"))
        XCTAssertTrue(tooltip.contains("terminal"))
    }
}
