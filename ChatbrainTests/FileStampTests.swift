import XCTest
@testable import Chatbrain

/// The pair that decides whether a transcript is re-parsed.
///
/// `FileStamp.matches` is the whole of cache invalidation: `SessionIndexBuilder` calls it once per
/// transcript, and a `true` means "reuse the cached row, do not read the file". A mutation round
/// found that the comparison tolerance could be loosened from 0.001 s to **100 s** without a single
/// test noticing — which in practice means a transcript edited moments ago would be served from the
/// cache as though nothing had changed.
final class FileStampTests: XCTestCase {
    private let size: Int64 = 4096
    private let modified = Date(timeIntervalSince1970: 1_785_000_000)

    private var stamp: FileStamp { FileStamp(size: size, modified: modified) }

    // MARK: - The tolerance

    /// The modification date goes through SQLite as `REAL`, so an exact comparison would fail on
    /// rounding alone. Sub-millisecond differences have to match.
    func testSubMillisecondDifferenceMatches() {
        XCTAssertTrue(stamp.matches(size: size, modified: modified.addingTimeInterval(0.0005)))
        XCTAssertTrue(stamp.matches(size: size, modified: modified.addingTimeInterval(-0.0005)))
        XCTAssertTrue(stamp.matches(size: size, modified: modified))
    }

    /// Anything a person could cause must not match. These are the cases the loose tolerance let
    /// through: a file saved a moment ago, treated as unchanged.
    func testARealEditDoesNotMatch() {
        for drift in [0.01, 0.5, 1.0, 60.0, 3600.0] {
            XCTAssertFalse(
                stamp.matches(size: size, modified: modified.addingTimeInterval(drift)),
                "\(drift)s newer must be re-parsed"
            )
            XCTAssertFalse(
                stamp.matches(size: size, modified: modified.addingTimeInterval(-drift)),
                "\(drift)s older must be re-parsed"
            )
        }
    }

    /// The boundary itself, so the constant cannot drift without a test failing.
    func testToleranceBoundary() {
        XCTAssertTrue(stamp.matches(size: size, modified: modified.addingTimeInterval(0.0009)))
        XCTAssertFalse(stamp.matches(size: size, modified: modified.addingTimeInterval(0.002)))
    }

    // MARK: - Size

    /// An append that happens to land within the date tolerance still changes the size, which is
    /// exactly the case of an active session writing to its transcript.
    func testADifferentSizeDoesNotMatch() {
        XCTAssertFalse(stamp.matches(size: size + 1, modified: modified))
        XCTAssertFalse(stamp.matches(size: size - 1, modified: modified))
        XCTAssertFalse(stamp.matches(size: 0, modified: modified))
    }

    // MARK: - Missing information

    /// A cached row with no stamp cannot be trusted, so it is re-parsed rather than assumed fresh.
    func testMissingValuesDoNotMatch() {
        XCTAssertFalse(stamp.matches(size: nil, modified: modified))
        XCTAssertFalse(stamp.matches(size: size, modified: nil))
        XCTAssertFalse(stamp.matches(size: nil, modified: nil))
    }

    // MARK: - Reading a real file

    /// `FileStamp.read` exists because `URL.resourceValues` caches and returns stale values through
    /// the same `URL` — including for a file that has been deleted.
    func testReadSeesAChangeThroughTheSameURL() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-stamp-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }

        try "first".write(to: url, atomically: true, encoding: .utf8)
        let before = try XCTUnwrap(FileStamp.read(url))

        try "first and more".write(to: url, atomically: true, encoding: .utf8)
        let after = try XCTUnwrap(FileStamp.read(url))

        XCTAssertNotEqual(before.size, after.size)
        XCTAssertFalse(after.matches(size: before.size, modified: before.modified),
                       "a changed file must not match its earlier stamp")
    }

    func testReadReturnsNilForAMissingFile() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-absent-\(UUID().uuidString).txt")
        XCTAssertNil(FileStamp.read(url))
    }

    /// The fingerprint is used as a cache key, so two different files must not share one.
    func testFingerprintDistinguishesStamps() {
        XCTAssertEqual(stamp.fingerprint, FileStamp(size: size, modified: modified).fingerprint)
        XCTAssertNotEqual(stamp.fingerprint, FileStamp(size: size + 1, modified: modified).fingerprint)
        XCTAssertNotEqual(
            stamp.fingerprint,
            FileStamp(size: size, modified: modified.addingTimeInterval(1)).fingerprint
        )
    }
}
