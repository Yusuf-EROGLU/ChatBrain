import AppKit
import XCTest
@testable import Chatbrain

/// A single click copies, a double click opens the session in a terminal.
///
/// No test here opens a terminal window: `TerminalLauncher` performs launches through an
/// injectable closure, so the real script writing is exercised and the exact request can be
/// asserted while LaunchServices is never called.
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

    /// Records the launch requests instead of performing them.
    private final class OpenRecorder {
        var requests: [TerminalLauncher.LaunchRequest] = []
        var result = true

        /// The script paths, whichever route each request took.
        var opened: [URL] {
            requests.map { request in
                switch request {
                case .openDocument(let url): return url
                case .runProgram(_, let arguments): return URL(fileURLWithPath: arguments.last ?? "")
                }
            }
        }
    }

    private func makeLauncher(_ recorder: OpenRecorder) -> TerminalLauncher {
        TerminalLauncher(directory: directory) { request in
            recorder.requests.append(request)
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
        XCTAssertTrue(script.hasPrefix("#!/bin/zsh -il\n"),
                      "login + interactive, so .zprofile/.zshrc put claude on PATH")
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

    /// Every launch gets its own file.
    ///
    /// A terminal may not read the script until seconds after it was handed over — measured 0.8 s
    /// for Terminal, 2.4–8.7 s for Ghostty, longer while a permission dialog waits. With one stable
    /// name per session, three launches produced two runs that **both ran the third launch's
    /// command**: clicking row A then row B could open B twice and A never.
    func testEachLaunchGetsItsOwnScriptName() {
        let session = SessionFactory.make(id: "7c1f2ae0-9b34-4d61-a0e2-5f8c31b47d92")
        let first = TerminalLauncher.scriptName(for: session)
        let second = TerminalLauncher.scriptName(for: session)

        XCTAssertNotEqual(first, second)
        // The session stays legible in the name, so the file is recognisable on disk and the
        // terminal's window title says something useful.
        for name in [first, second] {
            XCTAssertTrue(name.hasPrefix("chatbrain-resume-7c1f2ae0-9b34-4d61-a0e2-5f8c31b47d92-"))
            XCTAssertTrue(name.hasSuffix(".command"))
            XCTAssertTrue(name.hasPrefix(TerminalLauncher.scriptPrefix),
                          "housekeeping only sweeps files with this prefix")
        }
    }

    /// A name is derived rather than trusted, so an id that never reaches the shell still cannot
    /// reach outside the script directory either.
    func testScriptNameCannotEscapeTheDirectory() {
        let name = TerminalLauncher.scriptName(for: SessionFactory.make(id: "../../etc/passwd"))
        XCTAssertFalse(name.contains("/"))
        XCTAssertFalse(name.contains(".."))
        XCTAssertTrue(name.hasSuffix(".command"))
    }

    // MARK: - Which route the script takes

    private let script = URL(fileURLWithPath: "/tmp/chatbrain/launch/x.command")

    /// Terminal.app runs a `.command` handed to it as a document, silently. That is the route
    /// macOS is built around, so it is the default.
    func testAnOrdinaryTerminalGetsTheScriptAsADocument() {
        let terminal = TerminalLauncher.TerminalApp(
            url: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
            bundleIdentifier: "com.apple.Terminal"
        )
        XCTAssertEqual(TerminalLauncher.launchRequest(script: script, terminal: terminal),
                       .openDocument(script))
    }

    /// Ghostty asks "Allow Ghostty to execute …?" every time it is handed a script as a document,
    /// with no setting to disable it. Given the script as its program it just runs.
    func testGhosttyGetsTheScriptAsAProgram() {
        let ghostty = TerminalLauncher.TerminalApp(
            url: URL(fileURLWithPath: "/Applications/Ghostty.app"),
            bundleIdentifier: "com.mitchellh.ghostty"
        )
        XCTAssertEqual(
            TerminalLauncher.launchRequest(script: script, terminal: ghostty),
            .runProgram(app: ghostty.url, arguments: ["-e", script.path])
        )
    }

    /// `-e` takes one program. `-e /bin/sh -c "…"` opened a window showing a launch error, which
    /// is why a single executable file is what gets passed.
    func testTheProgramRoutePassesExactlyOneArgumentAfterDashE() {
        let ghostty = TerminalLauncher.TerminalApp(
            url: URL(fileURLWithPath: "/Applications/Ghostty.app"),
            bundleIdentifier: "com.mitchellh.ghostty"
        )
        guard case .runProgram(_, let arguments) =
                TerminalLauncher.launchRequest(script: script, terminal: ghostty)
        else { return XCTFail("expected the program route") }

        XCTAssertEqual(arguments.count, 2)
        XCTAssertEqual(arguments.first, "-e")
    }

    /// An unknown terminal, or none registered at all, falls back to the document route rather
    /// than guessing at a command-line flag it may not have.
    func testUnknownTerminalsFallBackToTheDocumentRoute() {
        let unknown = TerminalLauncher.TerminalApp(
            url: URL(fileURLWithPath: "/Applications/SomeTerminal.app"),
            bundleIdentifier: "com.example.someterminal"
        )
        XCTAssertEqual(TerminalLauncher.launchRequest(script: script, terminal: unknown),
                       .openDocument(script))
        XCTAssertEqual(TerminalLauncher.launchRequest(script: script, terminal: nil),
                       .openDocument(script))
        XCTAssertEqual(
            TerminalLauncher.launchRequest(
                script: script,
                terminal: .init(url: URL(fileURLWithPath: "/Applications/X.app"), bundleIdentifier: nil)
            ),
            .openDocument(script)
        )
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
        XCTAssertTrue(url.lastPathComponent.hasPrefix("chatbrain-resume-s1-"))

        let contents = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(contents.contains(session.resumeCommand))

        // Terminal will not run a file it cannot execute — and nobody but this user needs to read
        // it, so the owner bits are the only ones set.
        let permissions = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        )
        XCTAssertEqual(permissions.int16Value, 0o700)
    }

    /// The scripts name project folders and session ids, so the folder holding them is the user's
    /// alone. A directory left behind by an earlier version is tightened rather than trusted.
    func testLaunchDirectoryIsOwnerOnly() throws {
        let launcher = makeLauncher(OpenRecorder())
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755]
        )

        _ = try launcher.launch(SessionFactory.make(id: "s1"))

        let permissions = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber
        )
        XCTAssertEqual(permissions.int16Value, 0o700)
    }

    /// Relaunching the same session writes a second file rather than reopening the first, and both
    /// are executable — so the second click runs instead of merely focusing an old window.
    func testRelaunchingWritesASecondFile() throws {
        let recorder = OpenRecorder()
        let launcher = makeLauncher(recorder)
        let session = SessionFactory.make(id: "s1")

        let first = try launcher.launch(session)
        let second = try launcher.launch(session)

        XCTAssertNotEqual(first, second)
        XCTAssertEqual(recorder.opened, [first, second])

        let scripts = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(scripts.count, 2)

        for url in [first, second] {
            let permissions = try XCTUnwrap(
                FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
            )
            XCTAssertEqual(permissions.int16Value, 0o700)
            XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains(session.resumeCommand))
        }
    }

    /// The files do accumulate, which is only acceptable because housekeeping sweeps them.
    func testAccumulatedScriptsAreSweptWhenStale() throws {
        let recorder = OpenRecorder()
        let launcher = makeLauncher(recorder)
        for _ in 1...5 {
            _ = try launcher.launch(SessionFactory.make(id: "s1"))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 5)

        launcher.removeStaleScripts(now: Date().addingTimeInterval(7200))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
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

    // MARK: - Starting a new session

    func testNewSessionScriptRunsClaudeInTheFolder() {
        let script = TerminalLauncher.script(newSessionIn: "/Users/x/Desktop/Proje")
        XCTAssertTrue(script.contains("cd /Users/x/Desktop/Proje && claude"))
        // No --resume: this is a new session, not a continuation of one.
        XCTAssertFalse(script.contains("--resume"))
        XCTAssertTrue(script.hasPrefix("#!/bin/zsh -il\n"),
                      "login + interactive, so .zprofile/.zshrc put claude on PATH")
    }

    func testNewSessionQuotesAwkwardFolders() {
        XCTAssertEqual(
            TerminalLauncher.newSessionCommand(in: "/Users/x/Desktop/a b; echo pwned"),
            "cd '/Users/x/Desktop/a b; echo pwned' && claude"
        )
    }

    /// A path may legally contain a newline. In a `#` comment that would end the line and leave
    /// the rest of the path standing as a command.
    ///
    /// Checked on the header — every line before the first blank one — because the command line
    /// itself legitimately spans two lines when the quoted path contains a newline.
    func testNewlineInAPathCannotEscapeTheComment() {
        let script = TerminalLauncher.script(newSessionIn: "/Users/x/we\nird")
        let header = script
            .split(separator: "\n", omittingEmptySubsequences: false)
            .prefix { !$0.isEmpty }

        XCTAssertFalse(header.isEmpty)
        for line in header {
            XCTAssertTrue(line.hasPrefix("#"), "\"\(line)\" is in the header but is not a comment")
        }
        XCTAssertTrue(header.contains { $0.contains("/Users/x/we ird") },
                      "the newline should have been flattened, not dropped")

        // The command still receives the real path, newline and all, as one quoted argument.
        XCTAssertTrue(script.contains("cd '/Users/x/we\nird' && claude"))
    }

    func testLaunchingANewSessionWritesAnExecutableScript() throws {
        let recorder = OpenRecorder()
        let folder = directory.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let url = try makeLauncher(recorder).launchNewSession(in: folder.path)

        XCTAssertEqual(recorder.opened, [url])
        XCTAssertTrue(url.lastPathComponent.hasPrefix("chatbrain-new-"))
        let contents = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(contents.contains("cd \(folder.path) && claude"))

        let permissions = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        )
        XCTAssertEqual(permissions.int16Value, 0o700)
    }

    /// Without this check a deleted folder would fail the `cd` and drop the user into a shell in
    /// their home directory — which reads as "it opened the wrong project", not as an error.
    func testLaunchingInAMissingFolderIsRefused() {
        let recorder = OpenRecorder()
        let missing = directory.appendingPathComponent("gone", isDirectory: true).path

        XCTAssertThrowsError(try makeLauncher(recorder).launchNewSession(in: missing)) { error in
            XCTAssertEqual(error as? TerminalLauncher.Failure, .directoryMissing(missing))
        }
        XCTAssertTrue(recorder.opened.isEmpty)
    }

    func testAFileIsNotAValidFolder() throws {
        let recorder = OpenRecorder()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("not-a-folder.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)

        XCTAssertThrowsError(try makeLauncher(recorder).launchNewSession(in: file.path))
        XCTAssertTrue(recorder.opened.isEmpty)
    }

    /// Both kinds of script share the housekeeping prefix, so a `chatbrain-new-` file left behind
    /// is cleaned up too.
    func testStaleNewSessionScriptsAreAlsoRemoved() throws {
        let recorder = OpenRecorder()
        let launcher = makeLauncher(recorder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let old = directory.appendingPathComponent("chatbrain-new-old.command")
        try "#!/bin/zsh\n".write(to: old, atomically: true, encoding: .utf8)

        launcher.removeStaleScripts(now: Date().addingTimeInterval(7200))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
    }

    // MARK: - Which folder "new chat" would use

    @MainActor
    func testNoProjectFilterMeansNoNewChatButton() {
        let recorder = OpenRecorder()
        let store = makeStore([SessionFactory.make(id: "s1")], recorder: recorder)

        XCTAssertNil(store.newSessionTarget, "without a project there is no folder to start in")
    }

    @MainActor
    func testTheTargetIsTheFilteredProjectsFolder() throws {
        let recorder = OpenRecorder()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let store = makeStore(
            [SessionFactory.make(id: "s1", projectPath: directory.path, projectLabel: "Proje")],
            recorder: recorder
        )
        store.projectFilter = "Proje"

        let target = try XCTUnwrap(store.newSessionTarget)
        XCTAssertEqual(target.projectLabel, "Proje")
        XCTAssertEqual(target.directories, [directory.path])
        XCTAssertTrue(target.isAvailable)
        XCTAssertFalse(target.hasMissingDirectory)
    }

    /// The label is the last path component, so two projects in different parents share it. The
    /// button offers both instead of guessing.
    @MainActor
    /// Two folders that share a last component are no longer merged under one ambiguous "Core"
    /// entry with a folder menu — the disambiguator splits them into separate projects
    /// ("a/Core", "b/Core"), and each starts a new session in its own folder.
    func testTwoFoldersWithTheSameNameBecomeSeparateProjects() throws {
        let recorder = OpenRecorder()
        let first = directory.appendingPathComponent("a/Core", isDirectory: true)
        let second = directory.appendingPathComponent("b/Core", isDirectory: true)
        for url in [first, second] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        let store = makeStore([
            SessionFactory.make(id: "older", projectPath: first.path, projectLabel: "Core",
                                endedAt: Date(timeIntervalSince1970: 1000)),
            SessionFactory.make(id: "newer", projectPath: second.path, projectLabel: "Core",
                                endedAt: Date(timeIntervalSince1970: 2000)),
        ], recorder: recorder)

        XCTAssertEqual(Set(store.projectOptions.map(\.label)), ["a/Core", "b/Core"])

        store.projectFilter = "b/Core"
        XCTAssertEqual(try XCTUnwrap(store.newSessionTarget).directories, [second.path])
        store.projectFilter = "a/Core"
        XCTAssertEqual(try XCTUnwrap(store.newSessionTarget).directories, [first.path])
    }

    @MainActor
    func testADeletedFolderIsReportedRatherThanOffered() throws {
        let recorder = OpenRecorder()
        let store = makeStore(
            [SessionFactory.make(id: "s1",
                                 projectPath: directory.appendingPathComponent("gone").path,
                                 projectLabel: "Proje")],
            recorder: recorder
        )
        store.projectFilter = "Proje"

        let target = try XCTUnwrap(store.newSessionTarget)
        XCTAssertTrue(target.directories.isEmpty)
        XCTAssertTrue(target.hasMissingDirectory)
        XCTAssertFalse(target.isAvailable)
    }

    /// Archive sessions often have no path at all; that is a different reason from "deleted", and
    /// the button explains each differently.
    @MainActor
    func testAnUnknownFolderIsNotReportedAsDeleted() throws {
        let recorder = OpenRecorder()
        let store = makeStore(
            [SessionFactory.make(id: "s1", projectPath: nil, projectLabel: "Proje")],
            recorder: recorder
        )
        store.projectFilter = "Proje"

        let target = try XCTUnwrap(store.newSessionTarget)
        XCTAssertTrue(target.directories.isEmpty)
        XCTAssertFalse(target.hasMissingDirectory)
    }

    @MainActor
    func testStartingANewSessionOpensATerminal() throws {
        let recorder = OpenRecorder()
        let folder = directory.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = makeStore([], recorder: recorder)

        XCTAssertTrue(store.startNewSession(in: folder.path))

        XCTAssertEqual(recorder.opened.count, 1)
        let script = try String(contentsOf: try XCTUnwrap(recorder.opened.first), encoding: .utf8)
        XCTAssertTrue(script.contains("cd \(folder.path) && claude"))
        XCTAssertFalse(script.contains("--resume"))
    }

    /// The notice belongs to the button, not to a row — otherwise a failure would be invisible.
    @MainActor
    func testTheNewSessionNoticeIsNotAttachedToAnyRow() {
        let recorder = OpenRecorder()
        let store = makeStore([SessionFactory.make(id: "s1")], recorder: recorder)

        XCTAssertFalse(store.startNewSession(in: directory.appendingPathComponent("gone").path))

        guard case .terminalLaunchFailed = store.notice(for: .newSession) else {
            return XCTFail("the button has to report its own failure")
        }
        XCTAssertNil(store.notice(for: "s1"), "no row should light up for it")
    }

    /// One notice slot: starting a new session must not leave a row still claiming it copied.
    @MainActor
    func testANewSessionReplacesARowNotice() throws {
        let recorder = OpenRecorder()
        let folder = directory.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = makeStore([SessionFactory.make(id: "s1")], recorder: recorder)

        store.rowClicked("s1", clickCount: 1)
        XCTAssertEqual(store.notice(for: "s1"), .resumeCommandCopied)

        store.startNewSession(in: folder.path)
        XCTAssertNil(store.notice(for: "s1"))
        XCTAssertNotNil(store.notice(for: .newSession))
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
