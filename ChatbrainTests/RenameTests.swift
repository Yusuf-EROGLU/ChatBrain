import XCTest
@testable import Chatbrain

final class RenameTests: XCTestCase {
    private var directory: URL!
    private var cache: SessionCache!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-rename-tests-\(UUID().uuidString)", isDirectory: true)
        cache = try XCTUnwrap(SessionCache.open(directory: directory))
    }

    override func tearDown() {
        cache = nil
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - The model

    /// `title` keeps holding the derived title; the user's name is an override on top. That is
    /// what makes "reset name" a one-liner with no stashed state to go stale.
    func testCustomNameOverridesTitleWithoutLosingIt() {
        var session = SessionFactory.make(title: "Derived title", titleSource: .ai)
        XCTAssertEqual(session.displayTitle, "Derived title")
        XCTAssertEqual(session.displayTitleSource, .ai)
        XCTAssertFalse(session.isRenamed)

        session.applyCustomName("My name")
        XCTAssertEqual(session.displayTitle, "My name")
        XCTAssertEqual(session.displayTitleSource, .renamed)
        XCTAssertEqual(session.title, "Derived title", "the derived title must survive")
        XCTAssertTrue(session.isRenamed)

        session.applyCustomName(nil)
        XCTAssertEqual(session.displayTitle, "Derived title")
        XCTAssertEqual(session.displayTitleSource, .ai)
        XCTAssertFalse(session.isRenamed)
    }

    func testEmptyOrWhitespaceNameClearsTheOverride() {
        var session = SessionFactory.make(title: "Derived")
        session.applyCustomName("Something")
        session.applyCustomName("   \n ")
        XCTAssertFalse(session.isRenamed)
        XCTAssertEqual(session.displayTitle, "Derived")
    }

    func testNameIsTrimmed() {
        var session = SessionFactory.make()
        session.applyCustomName("  padded name  ")
        XCTAssertEqual(session.customName, "padded name")
    }

    /// The name has to be searchable, so it goes into the in-memory search text.
    func testNameEntersTheSearchText() {
        var session = SessionFactory.make(title: "Derived title")
        session.applyCustomName("Zenject araştırması")

        XCTAssertTrue(session.searchBlob.contains("arastirmasi"), "folded for Turkish search")
        XCTAssertTrue(session.searchBlob.contains("derived title"), "derived title stays searchable")
    }

    // MARK: - The cache

    func testNameRoundTripsThroughSQLite() throws {
        try cache.setCustomName("A name", for: "s1")
        XCTAssertEqual(cache.customName(for: "s1"), "A name")
        XCTAssertEqual(cache.customNames(), ["s1": "A name"])
        XCTAssertEqual(cache.customNameCount(), 1)
    }

    func testSettingNilClearsTheName() throws {
        try cache.setCustomName("A name", for: "s1")
        try cache.setCustomName(nil, for: "s1")
        XCTAssertNil(cache.customName(for: "s1"))
        XCTAssertEqual(cache.customNameCount(), 0)
    }

    func testSettingEmptyClearsTheName() throws {
        try cache.setCustomName("A name", for: "s1")
        try cache.setCustomName("   ", for: "s1")
        XCTAssertNil(cache.customName(for: "s1"))
    }

    func testRenamingTwiceReplacesRatherThanDuplicates() throws {
        try cache.setCustomName("First", for: "s1")
        try cache.setCustomName("Second", for: "s1")
        XCTAssertEqual(cache.customName(for: "s1"), "Second")
        XCTAssertEqual(cache.customNameCount(), 1)
    }

    /// Every scan rewrites `sessions` in full; the name lives in its own table so it survives.
    func testNameSurvivesSessionsRewrite() throws {
        try cache.setCustomName("Keep me", for: "s1")
        try cache.save(sessions: [SessionFactory.make(id: "s1")], documents: [], historyFingerprint: "x")
        XCTAssertEqual(cache.customName(for: "s1"), "Keep me")
    }

    /// **Critical:** a schema version bump drops the derivable tables. A name the user typed is
    /// not derivable, so it must not be dropped.
    func testNameSurvivesSchemaReset() throws {
        try cache.setCustomName("Keep me", for: "s1")
        try cache.save(sessions: [SessionFactory.make(id: "s1")], documents: [], historyFingerprint: "x")
        cache = nil

        let raw = try Database(url: directory.appendingPathComponent("cache.sqlite"))
        try raw.run("UPDATE meta SET value = '0' WHERE key = 'schema_version'")

        let reopened = try XCTUnwrap(SessionCache.open(directory: directory))
        XCTAssertEqual(reopened.sessionCount(), 0, "the derivable table should have been reset")
        XCTAssertEqual(reopened.customName(for: "s1"), "Keep me", "the name must survive")
        cache = reopened
    }

    func testLoadSummariesAppliesTheName() throws {
        try cache.save(
            sessions: [
                SessionFactory.make(id: "s1", title: "Derived one"),
                SessionFactory.make(id: "s2", title: "Derived two"),
            ],
            documents: [],
            historyFingerprint: nil
        )
        try cache.setCustomName("Renamed", for: "s2")

        let loaded = cache.loadSummaries()
        XCTAssertEqual(try XCTUnwrap(loaded.first { $0.id == "s1" }).displayTitle, "Derived one")
        XCTAssertEqual(try XCTUnwrap(loaded.first { $0.id == "s2" }).displayTitle, "Renamed")
    }

    // MARK: - The index

    func testIndexAppliesTheNameOnBothPaths() throws {
        let claudeRoot = directory.appendingPathComponent("claude", isDirectory: true)
        let projectDirectory = claudeRoot.appendingPathComponent("projects/-tmp-proje", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)

        let sessionId = "aaaaaaaa-1111-2222-3333-444444444444"
        let line = #"{"type":"user","promptSource":"typed","uuid":"u1","message":{"role":"user","content":"a question"}}"#
        try (line + "\n").write(
            to: projectDirectory.appendingPathComponent("\(sessionId).jsonl"),
            atomically: true, encoding: .utf8
        )

        let paths = ClaudePaths(root: claudeRoot)
        _ = SessionIndexBuilder.build(paths: paths, cache: cache)
        try cache.setCustomName("Hand-picked name", for: sessionId)

        // Freshly parsed path.
        let parsed = SessionIndexBuilder.build(paths: paths, cache: cache)
        XCTAssertEqual(parsed.sessions[0].displayTitle, "Hand-picked name")

        // Reused-from-cache path.
        let warm = SessionIndexBuilder.build(paths: paths, cache: cache)
        XCTAssertEqual(warm.reusedFromCacheCount, 1)
        XCTAssertEqual(warm.sessions[0].displayTitle, "Hand-picked name")
    }

    /// A named session stays in the list even if it would otherwise have nothing to show.
    func testNameKeepsAnOtherwiseEmptySessionVisible() {
        var empty = SessionFactory.make(
            title: "Untitled session",
            titleSource: .none,
            firstPrompt: nil,
            lastPrompt: nil,
            promptCount: 0
        )
        XCTAssertFalse(SessionIndexBuilder.hasSomethingToShow(empty))
        empty.applyCustomName("Worth keeping")
        XCTAssertTrue(SessionIndexBuilder.hasSomethingToShow(empty))
    }

    // MARK: - The store

    @MainActor
    private func makeStore(_ sessions: [SessionSummary]) -> SessionStore {
        let store = SessionStore(
            paths: ClaudePaths(root: directory.appendingPathComponent("none")),
            cache: cache,
            copyToClipboard: { _ in }
        )
        store.setSessionsForTesting(sessions)
        return store
    }

    /// A live session fires a rescan about once a second. If that rebuilt the list under the open
    /// rename field, the field's focus-loss commit would fire on the half-typed draft and the
    /// rename would appear to do nothing. The refresh must be held until the edit ends.
    @MainActor
    func testRefreshIsHeldWhileRenamingThenRunsAfter() async {
        let store = makeStore([SessionFactory.make(id: "s1", title: "Derived")])
        store.beginRename("s1")
        XCTAssertTrue(store.isInlineEditing)

        store.reload()                       // a watcher-driven refresh arriving mid-edit
        await store.waitForLoadForTesting()
        XCTAssertEqual(store.allSessions.map(\.id), ["s1"], "the refresh was held back")
        XCTAssertTrue(store.isRenaming("s1"), "the editor is still open")

        store.renameDraft = "New name"
        store.commitRename()
        XCTAssertEqual(cache.customName(for: "s1"), "New name", "the rename persisted")
        await store.waitForLoadForTesting()  // the held-back refresh now runs
        XCTAssertTrue(store.allSessions.isEmpty, "with no real ~/.claude the deferred rebuild empties the list")
    }

    /// Editing a project folder counts as inline editing too, so refreshes are held for it as well.
    @MainActor
    func testProjectFolderEditingAlsoCountsAsInlineEditing() {
        let store = makeStore([SessionFactory.make(id: "s1")])
        XCTAssertFalse(store.isInlineEditing)
        store.beginEditProjectFolder("s1")
        XCTAssertTrue(store.isInlineEditing)
        store.cancelEditProjectFolder()
        XCTAssertFalse(store.isInlineEditing)
    }

    @MainActor
    func testRenameFlowCommits() {
        let store = makeStore([SessionFactory.make(id: "s1", title: "Derived")])

        store.beginRename("s1")
        XCTAssertTrue(store.isRenaming("s1"))
        XCTAssertEqual(store.renameDraft, "Derived", "the draft starts from what is on screen")

        store.renameDraft = "New name"
        store.commitRename()

        XCTAssertFalse(store.isRenaming("s1"))
        XCTAssertEqual(store.allSessions[0].displayTitle, "New name")
        XCTAssertEqual(cache.customName(for: "s1"), "New name", "it must persist")
    }

    @MainActor
    func testCancelLeavesTheNameAlone() {
        let store = makeStore([SessionFactory.make(id: "s1", title: "Derived")])

        store.beginRename("s1")
        store.renameDraft = "Discard me"
        store.cancelRename()

        XCTAssertFalse(store.isRenaming("s1"))
        XCTAssertEqual(store.allSessions[0].displayTitle, "Derived")
        XCTAssertNil(cache.customName(for: "s1"))
    }

    /// Renaming an already-renamed session starts from the current name, not the derived title.
    @MainActor
    func testDraftSeedsFromTheCurrentName() {
        let store = makeStore([SessionFactory.make(id: "s1", title: "Derived")])
        store.beginRename("s1")
        store.renameDraft = "First name"
        store.commitRename()

        store.beginRename("s1")
        XCTAssertEqual(store.renameDraft, "First name")
    }

    @MainActor
    func testCommittingAnEmptyDraftRestoresTheDerivedTitle() {
        let store = makeStore([SessionFactory.make(id: "s1", title: "Derived")])
        store.beginRename("s1")
        store.renameDraft = "Temporary"
        store.commitRename()

        store.beginRename("s1")
        store.renameDraft = ""
        store.commitRename()

        XCTAssertEqual(store.allSessions[0].displayTitle, "Derived")
        XCTAssertNil(cache.customName(for: "s1"))
    }

    @MainActor
    func testResetName() {
        let store = makeStore([SessionFactory.make(id: "s1", title: "Derived")])
        store.beginRename("s1")
        store.renameDraft = "Temporary"
        store.commitRename()
        XCTAssertTrue(store.allSessions[0].isRenamed)

        store.resetName(for: "s1")
        XCTAssertFalse(store.allSessions[0].isRenamed)
        XCTAssertEqual(store.allSessions[0].displayTitle, "Derived")
        XCTAssertNil(cache.customName(for: "s1"))
    }

    @MainActor
    func testRenamingAnUnknownSessionIsHarmless() {
        let store = makeStore([SessionFactory.make(id: "s1")])
        store.beginRename("does-not-exist")
        XCTAssertFalse(store.isRenaming("does-not-exist"))
        store.commitRename()
        XCTAssertEqual(cache.customNameCount(), 0)
    }

    @MainActor
    func testOnlyOneSessionIsEditedAtATime() {
        let store = makeStore([SessionFactory.make(id: "s1"), SessionFactory.make(id: "s2")])
        store.beginRename("s1")
        store.beginRename("s2")
        XCTAssertFalse(store.isRenaming("s1"))
        XCTAssertTrue(store.isRenaming("s2"))
    }

    @MainActor
    func testRenamedSessionsAreExposed() {
        let store = makeStore([SessionFactory.make(id: "s1"), SessionFactory.make(id: "s2")])
        store.beginRename("s2")
        store.renameDraft = "Named"
        store.commitRename()
        XCTAssertEqual(store.renamedSessions.map(\.id), ["s2"])
    }

    /// Setting the same name again must not write or churn the search index.
    @MainActor
    func testSettingTheSameNameIsANoOp() {
        let store = makeStore([SessionFactory.make(id: "s1", title: "Derived")])
        store.beginRename("s1")
        store.renameDraft = "Same"
        store.commitRename()

        store.beginRename("s1")
        store.renameDraft = "Same"
        store.commitRename()

        XCTAssertEqual(cache.customNameCount(), 1)
        XCTAssertEqual(store.allSessions[0].displayTitle, "Same")
    }

    @MainActor
    func testRenameWorksWithoutCache() {
        let store = SessionStore(
            paths: ClaudePaths(root: directory.appendingPathComponent("none")),
            cache: nil,
            copyToClipboard: { _ in }
        )
        store.setSessionsForTesting([SessionFactory.make(id: "s1", title: "Derived")])

        store.beginRename("s1")
        store.renameDraft = "In memory only"
        store.commitRename()

        XCTAssertEqual(store.allSessions[0].displayTitle, "In memory only")
    }

    // MARK: - Search

    /// A rename does not rewrite the FTS row, so without the in-memory union a freshly renamed
    /// session would be unfindable by its new name.
    @MainActor
    func testRenamedSessionIsFindableByItsNewName() throws {
        try cache.save(
            sessions: [SessionFactory.make(id: "s1", title: "Derived title")],
            documents: [SessionSearchDocument(sessionId: "s1", prompts: "derived title", replies: "")],
            historyFingerprint: nil
        )
        let store = makeStore([SessionFactory.make(id: "s1", title: "Derived title")])

        store.setSearchText("mercury")
        XCTAssertTrue(store.filteredSessions.isEmpty, "not there yet")

        store.beginRename("s1")
        store.renameDraft = "Mercury notes"
        store.commitRename()

        store.setSearchText("mercury")
        XCTAssertEqual(store.filteredSessions.map(\.id), ["s1"])
    }

    /// The name must be searchable with Turkish folding, like everything else.
    @MainActor
    func testRenamedSessionIsFindableWithFoldedQuery() {
        let store = makeStore([SessionFactory.make(id: "s1", title: "Derived")])
        store.beginRename("s1")
        store.renameDraft = "Güncelleme işleri"
        store.commitRename()

        store.setSearchText("guncelleme")
        XCTAssertEqual(store.filteredSessions.map(\.id), ["s1"])
    }

    /// Clearing a name must also drop it out of search results.
    @MainActor
    func testResetNameRemovesItFromSearch() {
        let store = makeStore([SessionFactory.make(id: "s1", title: "Derived")])
        store.beginRename("s1")
        store.renameDraft = "Mercury"
        store.commitRename()
        store.setSearchText("mercury")
        XCTAssertEqual(store.filteredSessions.count, 1)

        store.resetName(for: "s1")
        XCTAssertTrue(store.filteredSessions.isEmpty)
    }

    // MARK: - What Claude Code shows

    /// `/rename` inside Claude Code beats its generated title; with neither there is nothing to
    /// report, and the detail view says so rather than guessing.
    func testClaudeCodeTitlePrefersItsOwnRename() {
        var session = SessionFactory.make()
        XCTAssertNil(session.claudeCodeTitle)

        session.claudeAITitle = "generated-title"
        XCTAssertEqual(session.claudeCodeTitle, "generated-title")

        session.claudeCustomTitle = "hand-renamed"
        XCTAssertEqual(session.claudeCodeTitle, "hand-renamed")
    }

    /// The derived title is not a substitute: it is often built from the first prompt, which
    /// Claude Code never displays, so it cannot answer "what does Claude Code call this".
    func testDerivedTitleIsNotMistakenForClaudeCodeTitle() {
        let session = SessionFactory.make(title: "derived from the first prompt", titleSource: .prompt)
        XCTAssertNil(session.claudeCodeTitle)
        XCTAssertEqual(session.displayTitle, "derived from the first prompt")
    }

    func testClaudeTitlesRoundTripThroughTheCache() throws {
        var session = SessionFactory.make(id: "s1", title: "derived")
        session.claudeCustomTitle = "claude-rename"
        session.claudeAITitle = "claude-generated"
        try cache.save(sessions: [session], documents: [], historyFingerprint: nil)

        let loaded = try XCTUnwrap(cache.loadSummaries().first)
        XCTAssertEqual(loaded.claudeCustomTitle, "claude-rename")
        XCTAssertEqual(loaded.claudeAITitle, "claude-generated")
        XCTAssertEqual(loaded.claudeCodeTitle, "claude-rename")
    }

    func testIndexCapturesClaudeTitlesFromTheTranscript() throws {
        let claudeRoot = directory.appendingPathComponent("claude-titles", isDirectory: true)
        let projectDirectory = claudeRoot.appendingPathComponent("projects/-tmp-proje", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)

        let lines = [
            #"{"type":"user","promptSource":"typed","uuid":"u1","message":{"role":"user","content":"a question"}}"#,
            #"{"type":"ai-title","aiTitle":"generated by claude","sessionId":"cccccccc-1111-2222-3333-444444444444"}"#,
            #"{"type":"custom-title","customTitle":"renamed in claude","sessionId":"cccccccc-1111-2222-3333-444444444444"}"#,
        ]
        try (lines.joined(separator: "\n") + "\n").write(
            to: projectDirectory.appendingPathComponent("cccccccc-1111-2222-3333-444444444444.jsonl"),
            atomically: true, encoding: .utf8
        )

        let index = SessionIndexBuilder.build(paths: ClaudePaths(root: claudeRoot), cache: nil)
        let session = try XCTUnwrap(index.sessions.first)
        XCTAssertEqual(session.claudeCustomTitle, "renamed in claude")
        XCTAssertEqual(session.claudeAITitle, "generated by claude")
        XCTAssertEqual(session.claudeCodeTitle, "renamed in claude")
    }

    /// Archive sessions have no transcript, so nothing can be claimed about Claude Code's name.
    func testArchiveSessionsReportNoClaudeTitle() {
        let archive = SessionFactory.archive(endedAt: Date())
        XCTAssertNil(archive.claudeCodeTitle)
        XCTAssertTrue(archive.isArchive)
    }

    // MARK: - The "Chatbrain only" notice

    @MainActor
    func testRenamingShowsTheChatbrainOnlyNotice() {
        let store = makeStore([SessionFactory.make(id: "s1", title: "derived")])

        XCTAssertNil(store.notice(for: "s1"))

        store.beginRename("s1")
        store.renameDraft = "My name"
        store.commitRename()

        XCTAssertEqual(store.notice(for: "s1"), .renamedInChatbrainOnly)
    }

    @MainActor
    func testTheNoticeClearsItself() async {
        let store = makeStore([SessionFactory.make(id: "s1")])
        store.beginRename("s1")
        store.renameDraft = "My name"
        store.commitRename()

        await store.waitForNoticeForTesting()
        XCTAssertNil(store.notice(for: "s1"))
    }

    /// Clearing a name needs no warning — nothing Chatbrain-only was created.
    @MainActor
    func testClearingANameShowsNoNotice() {
        let store = makeStore([SessionFactory.make(id: "s1", title: "derived")])
        store.beginRename("s1")
        store.renameDraft = "Temporary"
        store.commitRename()

        store.beginRename("s1")
        store.renameDraft = ""
        store.commitRename()

        XCTAssertNil(store.notice(for: "s1"))
    }

    @MainActor
    func testCancellingShowsNoNotice() {
        let store = makeStore([SessionFactory.make(id: "s1")])
        store.beginRename("s1")
        store.renameDraft = "Discarded"
        store.cancelRename()
        XCTAssertNil(store.notice(for: "s1"))
    }

    /// A copy confirmation is an acknowledgement of a click, so it wins over the standing rename
    /// notice — the user needs to know their click landed.
    @MainActor
    func testCopyConfirmationTakesPrecedenceOverTheRenameNotice() {
        let store = makeStore([SessionFactory.make(id: "s1")])
        store.beginRename("s1")
        store.renameDraft = "My name"
        store.commitRename()
        XCTAssertEqual(store.notice(for: "s1"), .renamedInChatbrainOnly)

        store.copyResumeCommand(for: "s1")
        XCTAssertEqual(store.notice(for: "s1"), .resumeCommandCopied)
    }

    @MainActor
    func testOnlyTheRenamedRowShowsTheNotice() {
        let store = makeStore([SessionFactory.make(id: "s1"), SessionFactory.make(id: "s2")])
        store.beginRename("s1")
        store.renameDraft = "My name"
        store.commitRename()

        XCTAssertEqual(store.notice(for: "s1"), .renamedInChatbrainOnly)
        XCTAssertNil(store.notice(for: "s2"))
    }
}
