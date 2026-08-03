import XCTest

/// Confirms the test target actually runs.
final class SmokeTests: XCTestCase {
    func testHarnessRuns() {
        XCTAssertTrue(true, "the test target is up")
    }
}
