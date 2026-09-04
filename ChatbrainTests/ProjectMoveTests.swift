import XCTest
@testable import Chatbrain

/// Reassigning a session's project folder (after a repo move) and telling same-named folders apart.
final class ProjectMoveTests: XCTestCase {
    private let oldPath = "/Users/yusuf.eroglu/Desktop/Yousician-App/YousicianCore"
    private let newPath = "/Users/yusuf.eroglu/Desktop/yousician/apps/YousicianCore"
    private let worktree = "/Users/yusuf.eroglu/Desktop/WorkTree/YousicianCore"

    private func sess(_ id: String, _ path: String) -> SessionSummary {
        SessionFactory.make(id: id, projectPath: path,
                            projectLabel: (path as NSString).lastPathComponent)
    }

    // MARK: - applyProjectOverride on the model

    func testApplyOverrideMovesPathLabelAndResume() {
        var s = sess("s1", oldPath)
        XCTAssertFalse(s.isProjectMoved)

        s.applyProjectOverride(newPath)
        XCTAssertTrue(s.isProjectMoved)
        XCTAssertEqual(s.projectPath, newPath)
        XCTAssertEqual(s.projectLabel, "YousicianCore")
        XCTAssertEqual(s.originalProjectPath, oldPath)
        XCTAssertTrue(s.resumeCommand.contains("cd \(newPath) && claude --resume s1"),
                      "resume must cd to the new folder")
    }

    func testClearingOverrideRestoresTheDerivedFolder() {
        var s = sess("s1", oldPath)
        s.applyProjectOverride(newPath)
        s.applyProjectOverride(nil)
        XCTAssertFalse(s.isProjectMoved)
        XCTAssertEqual(s.projectPath, oldPath)
        XCTAssertNil(s.originalProjectPath)
        XCTAssertTrue(s.resumeCommand.contains("cd \(oldPath)"))
    }

    func testEmptyOverrideIsTreatedAsClear() {
        var s = sess("s1", oldPath)
        s.applyProjectOverride("   ")
        XCTAssertFalse(s.isProjectMoved)
        XCTAssertEqual(s.projectPath, oldPath)
    }

    func testMovingTwiceKeepsTheOriginalDerivedFolder() {
        var s = sess("s1", oldPath)
        s.applyProjectOverride(newPath)
        s.applyProjectOverride("/Users/yusuf.eroglu/Desktop/somewhere/YousicianCore")
        XCTAssertEqual(s.originalProjectPath, oldPath, "the derived folder, not the first move, is kept")
    }

    // MARK: - Disambiguation

    func testDistinctLastComponentsAreLeftPlain() {
        var sessions = [sess("a", "/Users/x/Desktop/Chatbrain"), sess("b", "/Users/x/Desktop/Daily")]
        ProjectDisambiguator.stamp(&sessions)
        XCTAssertEqual(sessions[0].displayProjectLabel, "Chatbrain")
        XCTAssertEqual(sessions[1].displayProjectLabel, "Daily")
    }

    func testCollidingFoldersGetTheShortestDistinguishingSuffix() {
        var sessions = [sess("a", oldPath), sess("b", worktree), sess("c", newPath)]
        ProjectDisambiguator.stamp(&sessions)
        XCTAssertEqual(sessions[0].displayProjectLabel, "Yousician-App/YousicianCore")
        XCTAssertEqual(sessions[1].displayProjectLabel, "WorkTree/YousicianCore")
        XCTAssertEqual(sessions[2].displayProjectLabel, "apps/YousicianCore")
    }

    func testSameFolderSharesOneLabel() {
        var sessions = [sess("a", oldPath), sess("b", oldPath), sess("c", worktree)]
        ProjectDisambiguator.stamp(&sessions)
        XCTAssertEqual(sessions[0].displayProjectLabel, sessions[1].displayProjectLabel)
        XCTAssertEqual(sessions[0].displayProjectLabel, "Yousician-App/YousicianCore")
    }

    func testMovingASessionRegroupsItWithTheNewFolder() {
        // Old-path session moved onto the new path joins a genuine new-path session under one label.
        var sessions = [sess("old", oldPath), sess("new", newPath), sess("wt", worktree)]
        sessions[0].applyProjectOverride(newPath)
        ProjectDisambiguator.stamp(&sessions)
        XCTAssertEqual(sessions[0].displayProjectLabel, sessions[1].displayProjectLabel,
                       "moved session groups with the new-path session")
        XCTAssertEqual(sessions[0].displayProjectLabel, "apps/YousicianCore")
        XCTAssertEqual(sessions[2].displayProjectLabel, "WorkTree/YousicianCore")
    }

    // MARK: - Cache storage

    func testCacheStoresAndClearsOverrides() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-move-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = try XCTUnwrap(SessionCache.open(directory: dir))

        XCTAssertTrue(cache.projectOverrides().isEmpty)
        try cache.setProjectOverride(newPath, for: "s1")
        XCTAssertEqual(cache.projectOverrides(), ["s1": newPath])
        XCTAssertEqual(cache.projectOverrideCount(), 1)

        try cache.setProjectOverride(nil, for: "s1")
        XCTAssertTrue(cache.projectOverrides().isEmpty)
    }

    func testOverridesSurviveARewriteAndSchemaReset() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-move-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var cache: SessionCache? = try XCTUnwrap(SessionCache.open(directory: dir))
        try cache!.setProjectOverride(newPath, for: "s1")
        try cache!.save(sessions: [SessionFactory.make(id: "s1")], documents: [], historyFingerprint: "x")
        XCTAssertEqual(cache!.projectOverrides(), ["s1": newPath])

        cache = nil
        let fileURL = dir.appendingPathComponent("cache.sqlite")
        try Database(url: fileURL).run("UPDATE meta SET value = '0' WHERE key = 'schema_version'")
        let reopened = try XCTUnwrap(SessionCache.open(directory: dir))
        XCTAssertEqual(reopened.sessionCount(), 0, "the derivable table was reset")
        XCTAssertEqual(reopened.projectOverrides(), ["s1": newPath], "the override survived")
    }

    // MARK: - Store

    @MainActor
    private func makeStore() throws -> (SessionStore, SessionCache, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-move-store-\(UUID().uuidString)", isDirectory: true)
        let cache = try XCTUnwrap(SessionCache.open(directory: dir))
        let store = SessionStore(paths: ClaudePaths(root: dir.appendingPathComponent("claude")), cache: cache)
        return (store, cache, dir)
    }

    @MainActor
    func testSetProjectFolderPersistsAndUpdatesTheRow() throws {
        let (store, cache, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.setSessionsForTesting([sess("s1", oldPath)])

        store.setProjectFolder(newPath, for: "s1")

        let row = try XCTUnwrap(store.allSessions.first)
        XCTAssertTrue(row.isProjectMoved)
        XCTAssertEqual(row.projectPath, newPath)
        XCTAssertEqual(cache.projectOverrides(), ["s1": newPath], "it must persist")

        store.resetProjectFolder(for: "s1")
        XCTAssertFalse(try XCTUnwrap(store.allSessions.first).isProjectMoved)
        XCTAssertEqual(try XCTUnwrap(store.allSessions.first).projectPath, oldPath)
        XCTAssertTrue(cache.projectOverrides().isEmpty)
    }

    @MainActor
    func testBulkMoveMovesEveryoneUnderThePath() throws {
        let (store, cache, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.setSessionsForTesting([
            sess("a", oldPath), sess("b", oldPath), sess("keep", worktree), sess("new", newPath),
        ])

        let moved = store.moveProject(from: oldPath, to: newPath)
        XCTAssertEqual(moved, 2)
        XCTAssertEqual(store.allSessions.first { $0.id == "a" }?.projectPath, newPath)
        XCTAssertEqual(store.allSessions.first { $0.id == "b" }?.projectPath, newPath)
        XCTAssertEqual(store.allSessions.first { $0.id == "keep" }?.projectPath, worktree, "untouched")
        XCTAssertEqual(cache.projectOverrideCount(), 2)

        // a, b and the genuine new-path session now share one disambiguated label.
        let labels = Set(store.allSessions.filter { ["a", "b", "new"].contains($0.id) }.map(\.displayProjectLabel))
        XCTAssertEqual(labels, ["apps/YousicianCore"])
    }

    @MainActor
    func testBulkMoveIsANoOpForSameOrEmptyTarget() throws {
        let (store, _, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.setSessionsForTesting([sess("a", oldPath)])
        XCTAssertEqual(store.moveProject(from: oldPath, to: oldPath), 0)
        XCTAssertEqual(store.moveProject(from: oldPath, to: "  "), 0)
        XCTAssertFalse(try XCTUnwrap(store.allSessions.first).isProjectMoved)
    }

    @MainActor
    func testResetProjectAtPathClearsTheGroup() throws {
        let (store, cache, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.setSessionsForTesting([sess("a", oldPath), sess("b", oldPath)])
        store.moveProject(from: oldPath, to: newPath)
        XCTAssertEqual(cache.projectOverrideCount(), 2)

        let reset = store.resetProject(at: newPath)
        XCTAssertEqual(reset, 2)
        XCTAssertTrue(cache.projectOverrides().isEmpty)
        XCTAssertEqual(store.allSessions.first { $0.id == "a" }?.projectPath, oldPath)
    }

    @MainActor
    func testProjectLocationsReportsCountsAndMoves() throws {
        let (store, _, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.setSessionsForTesting([sess("a", oldPath), sess("b", oldPath), sess("wt", worktree)])
        store.moveProject(from: oldPath, to: newPath)

        let locations = store.projectLocations
        let moved = try XCTUnwrap(locations.first { $0.path == newPath })
        XCTAssertEqual(moved.count, 2)
        XCTAssertEqual(moved.movedCount, 2)
        XCTAssertEqual(moved.originalPaths, [oldPath])
        XCTAssertTrue(moved.isMoved)
        XCTAssertEqual(locations.first { $0.path == worktree }?.movedCount, 0)
    }

    // MARK: - Inline editor

    @MainActor
    func testInlineEditorSeedsWithCurrentPathAndCommits() throws {
        let (store, _, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.setSessionsForTesting([sess("s1", oldPath)])

        store.beginEditProjectFolder("s1")
        XCTAssertTrue(store.isEditingProjectFolder("s1"))
        XCTAssertEqual(store.projectDraft, oldPath, "seeded with the current folder")

        store.projectDraft = newPath
        store.commitEditProjectFolder()
        XCTAssertFalse(store.isEditingProjectFolder("s1"))
        XCTAssertEqual(store.allSessions.first?.projectPath, newPath)
    }

    @MainActor
    func testCancellingTheInlineEditorChangesNothing() throws {
        let (store, _, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.setSessionsForTesting([sess("s1", oldPath)])
        store.beginEditProjectFolder("s1")
        store.projectDraft = newPath
        store.cancelEditProjectFolder()
        XCTAssertFalse(store.isEditingProjectFolder("s1"))
        XCTAssertFalse(try XCTUnwrap(store.allSessions.first).isProjectMoved)
    }

    /// The project filter groups by the disambiguated label, so a moved session filters under its
    /// new project.
    @MainActor
    func testFilteringUsesTheDisambiguatedLabel() throws {
        let (store, _, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.setSessionsForTesting([sess("a", oldPath), sess("wt", worktree), sess("new", newPath)])
        store.moveProject(from: oldPath, to: newPath)

        store.projectFilter = "apps/YousicianCore"
        XCTAssertEqual(Set(store.filteredSessions.map(\.id)), ["a", "new"])
        store.projectFilter = "WorkTree/YousicianCore"
        XCTAssertEqual(store.filteredSessions.map(\.id), ["wt"])
    }
}
