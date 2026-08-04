import XCTest
@testable import Chatbrain

/// Moving through the list with the keyboard.
///
/// The logic lives in the store rather than in the view, so it can be tested without synthesising
/// key events — the same reason `RowClickRouter` is a separate type. What the view contributes is
/// only the binding of a key to a call.
final class KeyboardSelectionTests: XCTestCase {
    @MainActor
    private func makeStore(_ ids: [String]) -> SessionStore {
        let store = SessionStore(
            paths: ClaudePaths(root: URL(fileURLWithPath: "/tmp/chatbrain-none")),
            cache: nil
        )
        // Newest first, matching how the list is ordered.
        store.setSessionsForTesting(ids.enumerated().map { offset, id in
            SessionFactory.make(
                id: id,
                projectLabel: offset.isMultiple(of: 2) ? "A" : "B",
                endedAt: Date(timeIntervalSince1970: 2_000_000 - Double(offset))
            )
        })
        return store
    }

    // MARK: - Where the first press lands

    /// Down with nothing selected starts at the top rather than in the middle of the list.
    @MainActor
    func testFirstDownSelectsTheFirstRow() {
        let store = makeStore(["a", "b", "c"])
        XCTAssertNil(store.selectedSessionId)

        store.moveSelection(by: 1)
        XCTAssertEqual(store.selectedSessionId, "a")
    }

    /// Up with nothing selected starts at the bottom, which is what "up from nowhere" means.
    @MainActor
    func testFirstUpSelectsTheLastRow() {
        let store = makeStore(["a", "b", "c"])
        store.moveSelection(by: -1)
        XCTAssertEqual(store.selectedSessionId, "c")
    }

    // MARK: - Moving

    @MainActor
    func testSelectionMovesOneRowAtATime() {
        let store = makeStore(["a", "b", "c"])
        store.moveSelection(by: 1)
        store.moveSelection(by: 1)
        XCTAssertEqual(store.selectedSessionId, "b")
        store.moveSelection(by: -1)
        XCTAssertEqual(store.selectedSessionId, "a")
    }

    /// Clamping, not wrapping. In a list of 161 rows, wrapping from the top to the bottom loses the
    /// user's place entirely.
    @MainActor
    func testSelectionClampsAtBothEnds() {
        let store = makeStore(["a", "b", "c"])
        store.select("a")
        store.moveSelection(by: -1)
        XCTAssertEqual(store.selectedSessionId, "a", "up from the first row stays put")

        store.select("c")
        store.moveSelection(by: 1)
        XCTAssertEqual(store.selectedSessionId, "c", "down from the last row stays put")
    }

    @MainActor
    func testMovingInAnEmptyListSelectsNothing() {
        let store = makeStore([])
        store.moveSelection(by: 1)
        XCTAssertNil(store.selectedSessionId)
    }

    // MARK: - Selection and filters

    /// The selection is held by identifier, not by index: the list is rebuilt about once a second
    /// while a session is live, and an index would quietly point at a different row.
    @MainActor
    func testSelectionSurvivesTheListBeingRebuilt() {
        let store = makeStore(["a", "b", "c"])
        store.select("b")

        store.setSessionsForTesting([
            SessionFactory.make(id: "new", endedAt: Date()),
            SessionFactory.make(id: "a", endedAt: Date(timeIntervalSince1970: 2_000_000)),
            SessionFactory.make(id: "b", endedAt: Date(timeIntervalSince1970: 1_999_999)),
        ])
        XCTAssertEqual(store.selectedSessionId, "b", "still the same session, not the same position")
    }

    /// Arrow keys must walk the list the user can see, not the unfiltered one.
    @MainActor
    func testMovementFollowsTheActiveFilter() {
        let store = makeStore(["a", "b", "c", "d"])
        store.projectFilter = "A" // a and c

        store.moveSelection(by: 1)
        XCTAssertEqual(store.selectedSessionId, "a")
        store.moveSelection(by: 1)
        XCTAssertEqual(store.selectedSessionId, "c", "b is filtered out and must be skipped")
        store.moveSelection(by: 1)
        XCTAssertEqual(store.selectedSessionId, "c", "clamped at the end of the filtered list")
    }

    /// A row hidden by a filter change must stop being the keyboard's target, or Return would act
    /// on something that is not on screen.
    @MainActor
    func testASelectionHiddenByAFilterIsDropped() {
        let store = makeStore(["a", "b"])
        store.select("b")

        store.projectFilter = "A" // b is in B
        store.clearSelectionIfHidden()
        XCTAssertNil(store.selectedSessionId)
        XCTAssertNil(store.selectedSession)
    }

    @MainActor
    func testAStillVisibleSelectionIsKept() {
        let store = makeStore(["a", "b"])
        store.select("a")
        store.projectFilter = "A"
        store.clearSelectionIfHidden()
        XCTAssertEqual(store.selectedSessionId, "a")
    }

    // MARK: - Escape

    /// Two presses, two effects. Clearing the selection and the filters together would make it
    /// impossible to drop the selection while keeping a filter.
    @MainActor
    func testEscapeGivesUpTheSelectionBeforeTheFilters() {
        let store = makeStore(["a", "b"])
        store.showFavoritesOnly = true
        store.select("a")

        store.escape()
        XCTAssertNil(store.selectedSessionId)
        XCTAssertTrue(store.showFavoritesOnly, "the filter survives the first press")

        store.escape()
        XCTAssertFalse(store.showFavoritesOnly)
        XCTAssertFalse(store.hasActiveFilter)
    }

    @MainActor
    func testEscapeHasNothingToDoWhenIdle() {
        let store = makeStore(["a"])
        XCTAssertFalse(store.canClearFilters)
        store.escape()
        XCTAssertNil(store.selectedSessionId)
        XCTAssertFalse(store.hasActiveFilter)
    }

    @MainActor
    func testCanClearFiltersReflectsBothSelectionAndFilters() {
        let store = makeStore(["a"])
        XCTAssertFalse(store.canClearFilters)

        store.select("a")
        XCTAssertTrue(store.canClearFilters)

        store.escape()
        store.showLiveOnly = true
        XCTAssertTrue(store.canClearFilters)
    }

    // MARK: - What Return acts on

    @MainActor
    func testSelectedSessionIsTheOneReturnWouldActOn() {
        let store = makeStore(["a", "b"])
        store.select("b")
        XCTAssertEqual(store.selectedSession?.id, "b")

        store.select(nil)
        XCTAssertNil(store.selectedSession, "with nothing selected the shortcut has no target")
    }
}
