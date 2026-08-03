import XCTest
@testable import Chatbrain

final class SearchFoldTests: XCTestCase {

    /// The core issue: `ı` is not an accented `i`, it is a separate letter, and
    /// `.diacriticInsensitive` does not fold it. Hence the explicit Turkish mapping.
    func testDotlessIFoldsToI() {
        XCTAssertEqual(SearchFold.fold("araştır"), "arastir")
        XCTAssertEqual(SearchFold.fold("ARAŞTIR"), "arastir")
        XCTAssertEqual(SearchFold.fold("arastir"), "arastir")
    }

    /// Lowercasing with a Turkish locale would give `I` → `ı`; both must become `i`.
    func testBothCapitalIVariantsFoldToI() {
        XCTAssertEqual(SearchFold.fold("İstanbul"), "istanbul")
        XCTAssertEqual(SearchFold.fold("ISTANBUL"), "istanbul")
        XCTAssertEqual(SearchFold.fold("Istanbul"), "istanbul")
    }

    func testAllTurkishSpecificLettersFold() {
        XCTAssertEqual(SearchFold.fold("çĞİıÖşÜ"), "cgiiosu")
        XCTAssertEqual(SearchFold.fold("güncelle"), "guncelle")
        XCTAssertEqual(SearchFold.fold("değişiklik"), "degisiklik")
        XCTAssertEqual(SearchFold.fold("çubuğu"), "cubugu")
    }

    /// Non-Turkish diacritics must fold too.
    func testNonTurkishDiacriticsAlsoFold() {
        XCTAssertEqual(SearchFold.fold("café"), "cafe")
        XCTAssertEqual(SearchFold.fold("naïve"), "naive")
    }

    func testAsciiTextIsUnchangedApartFromCase() {
        XCTAssertEqual(SearchFold.fold("Fix Zenject EntryPointNotFoundException"),
                       "fix zenject entrypointnotfoundexception")
    }

    func testFoldingIsIdempotent() {
        let once = SearchFold.fold("Sepet toplamı hesaplamasını araştır")
        XCTAssertEqual(SearchFold.fold(once), once)
    }

    // MARK: - Matching

    func testMatchesFindsAsciiQueryInTurkishText() {
        let haystack = SearchFold.fold("mevcut claude versionumu nasil guncellerim")
        XCTAssertTrue(SearchFold.matches(foldedHaystack: haystack, query: "güncelle"))
        XCTAssertTrue(SearchFold.matches(foldedHaystack: haystack, query: "GUNCELLE"))
    }

    func testMatchesFindsTurkishQueryInAsciiText() {
        let haystack = SearchFold.fold("status bara kalan kullanimlari ekler misin")
        XCTAssertTrue(SearchFold.matches(foldedHaystack: haystack, query: "kullanımları"))
    }

    func testEmptyQueryMatchesEverything() {
        XCTAssertTrue(SearchFold.matches(foldedHaystack: "any text at all", query: ""))
        XCTAssertTrue(SearchFold.matches(foldedHaystack: "any text at all", query: "   "))
    }

    func testUnrelatedQueryDoesNotMatch() {
        let haystack = SearchFold.fold("Review branch changes")
        XCTAssertFalse(SearchFold.matches(foldedHaystack: haystack, query: "zenject"))
    }

    // MARK: - A session's search text

    func testSearchBlobCoversTitleProjectBranchAndPrompts() {
        var session = SessionFactory.make(
            projectLabel: "AcmeCore",
            title: "Sepet toplamı hesaplamasını araştır",
            firstPrompt: "projede sepet toplami nerelerde kullaniliyor",
            gitBranch: "fix/cartTotalForDetail"
        )
        session.awaySummary = "Ran the security review"
        session.rebuildSearchBlob()

        for query in ["arastir", "acmecore", "cartTotal", "nerelerde", "security"] {
            XCTAssertTrue(
                SearchFold.matches(foldedHaystack: session.searchBlob, query: query),
                "\(query) was not found"
            )
        }
    }

    /// Very long prompts must not bloat the search text (the longest single prompt measured is
    /// 48 KB).
    func testSearchBlobTruncatesVeryLongPrompts() {
        var session = SessionFactory.make(
            title: "a title",
            firstPrompt: String(repeating: "a", count: 50_000),
            lastPrompt: nil
        )
        session.awaySummary = nil
        session.rebuildSearchBlob()
        XCTAssertLessThan(session.searchBlob.count, SessionSummary.searchFieldLimit + 200)
    }
}
