import XCTest
@testable import Chatbrain

final class FTSQueryTests: XCTestCase {

    func testSingleTokenGetsPrefixMatching() {
        XCTAssertEqual(FTSQuery.expression(for: "zenject"), "\"zenject\"*")
    }

    func testTokensAreJoinedWithAnd() {
        XCTAssertEqual(FTSQuery.expression(for: "press play"), "\"press\"* AND \"play\"*")
    }

    /// The query must be folded like the FTS table, otherwise "guncelle" would not match
    /// "güncelle".
    func testQueryIsFoldedLikeTheIndex() {
        XCTAssertEqual(FTSQuery.expression(for: "güncelle"), "\"guncelle\"*")
        XCTAssertEqual(FTSQuery.expression(for: "ARAŞTIR"), "\"arastir\"*")
    }

    /// Handed to FTS5 directly this would be a syntax error; it must be split into words.
    func testSyntaxCharactersDoNotLeakIntoExpression() {
        XCTAssertEqual(
            FTSQuery.expression(for: "fix/cartTotalForDetail"),
            "\"fix\"* AND \"carttotalfordetail\"*"
        )
        XCTAssertEqual(FTSQuery.expression(for: "search/count"), "\"search\"* AND \"count\"*")
        XCTAssertEqual(FTSQuery.expression(for: "a-b"), "\"a\"* AND \"b\"*")
    }

    func testQuotesAreEscaped() {
        // A quote acts as a separator, so it is split into tokens; the expression stays valid.
        let expression = FTSQuery.expression(for: "\"alıntı\"")
        XCTAssertEqual(expression, "\"alinti\"*")
    }

    func testNoAlphanumericTokensYieldsNil() {
        XCTAssertNil(FTSQuery.expression(for: ""))
        XCTAssertNil(FTSQuery.expression(for: "   "))
        XCTAssertNil(FTSQuery.expression(for: "..."))
        XCTAssertNil(FTSQuery.expression(for: "!@#$%"))
    }

    func testDigitsAreKept() {
        XCTAssertEqual(FTSQuery.expression(for: "2.1.220"), "\"2\"* AND \"1\"* AND \"220\"*")
    }
}
