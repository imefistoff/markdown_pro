import XCTest
@testable import MarkdownProCore

/// The tag vocabulary offered in the app's create/edit UI: a built-in starter
/// set plus whatever the board already uses, ranked for type-ahead.
final class LabelCatalogTests: XCTestCase {

    func testBuiltInVocabularyCoversTheLabelsInUse() {
        let names = LabelCatalog.builtIn.map(\.name)
        for expected in ["bug", "feature", "spec", "core", "ui", "mcp", "sync", "tests"] {
            XCTAssertTrue(names.contains(expected), "built-in catalog should offer “\(expected)”")
        }
        XCTAssertEqual(names, names.map { $0.lowercased() }, "tags are lower-case by convention")
        for entry in LabelCatalog.builtIn {
            XCTAssertTrue(entry.color.hasPrefix("#") && entry.color.count == 7,
                          "\(entry.name) needs a #RRGGBB colour, got \(entry.color)")
        }
    }

    func testColorLookupIsCaseInsensitiveAndFallsBack() {
        XCTAssertEqual(LabelCatalog.color(for: "bug"), LabelCatalog.color(for: "BUG"))
        XCTAssertNotEqual(LabelCatalog.color(for: "bug"), LabelCatalog.color(for: "feature"),
                          "distinct built-ins should be visually distinguishable")
        XCTAssertEqual(LabelCatalog.color(for: "something-new"), LabelCatalog.defaultColor)
    }

    // Empty query: offer the vocabulary, minus what the task already carries.
    func testEmptyQueryOffersUnappliedVocabulary() {
        let s = LabelCatalog.suggestions(query: "", known: ["review-center"], applied: ["bug"], limit: 50)
        XCTAssertTrue(s.contains("review-center"), "labels already on the board are offered too")
        XCTAssertTrue(s.contains("feature"))
        XCTAssertFalse(s.contains("bug"), "an applied label is not offered again")
    }

    func testPrefixMatchesRankAboveSubstringMatches() {
        let s = LabelCatalog.suggestions(query: "spec", known: ["needs-spec"], applied: [], limit: 10)
        XCTAssertEqual(s.first, "spec")
        XCTAssertTrue(s.contains("needs-spec"))
        XCTAssertLessThan(s.firstIndex(of: "spec")!, s.firstIndex(of: "needs-spec")!)
    }

    func testMatchingIsCaseInsensitiveAndDeduped() {
        // The same tag reaching the picker from both the DB and the built-ins
        // must be offered once.
        let s = LabelCatalog.suggestions(query: "BU", known: ["Bug"], applied: [], limit: 10)
        XCTAssertEqual(s.filter { $0.caseInsensitiveCompare("bug") == .orderedSame }.count, 1)
    }

    func testAppliedExclusionIsCaseInsensitive() {
        let s = LabelCatalog.suggestions(query: "", known: [], applied: ["BUG"], limit: 50)
        XCTAssertFalse(s.contains { $0.caseInsensitiveCompare("bug") == .orderedSame })
    }

    func testLimitIsHonoured() {
        XCTAssertEqual(LabelCatalog.suggestions(query: "", known: [], applied: [], limit: 3).count, 3)
    }

    func testNonMatchingQueryReturnsNothing() {
        XCTAssertTrue(LabelCatalog.suggestions(query: "zzzz", known: [], applied: [], limit: 10).isEmpty)
    }
}
