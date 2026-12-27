import XCTest
@testable import MarkdownProCore

final class DocumentTabsTests: XCTestCase {
    private func make(_ paths: String..., active: String? = nil, pinned: [String] = []) -> DocumentTabs {
        var tabs = DocumentTabs()
        paths.forEach { tabs.open($0) }
        pinned.forEach { tabs.setPinned($0, true) }
        if let active { tabs.activate(active) }
        return tabs
    }

    private func paths(_ tabs: DocumentTabs) -> [String] { tabs.tabs.map(\.path) }

    // MARK: Opening

    func testShowReplacesTheCurrentTab() {
        var tabs = make("a", "b", "c", active: "b")
        tabs.show("d")
        XCTAssertEqual(paths(tabs), ["a", "d", "c"])
        XCTAssertEqual(tabs.active, "d")
    }

    func testShowWithNoTabsOpensOne() {
        var tabs = DocumentTabs()
        tabs.show("a")
        XCTAssertEqual(paths(tabs), ["a"])
        XCTAssertEqual(tabs.active, "a")
    }

    func testAnOpenFileSwitchesToItsTab() {
        var tabs = make("a", "b")
        tabs.show("a")
        XCTAssertEqual(paths(tabs), ["a", "b"])
        XCTAssertEqual(tabs.active, "a")
        tabs.open("b")
        XCTAssertEqual(paths(tabs), ["a", "b"])
        XCTAssertEqual(tabs.active, "b")
    }

    func testShowNeverReplacesAPinnedTab() {
        var tabs = make("a", "b", active: "a", pinned: ["a"])
        tabs.show("c")
        XCTAssertEqual(paths(tabs), ["a", "c", "b"])
        XCTAssertEqual(tabs.active, "c")
    }

    func testOpenPutsTheTabNextToTheCurrentOneButAfterPinned() {
        var tabs = make("a", "b", "c", active: "a")
        tabs.open("d")
        XCTAssertEqual(paths(tabs), ["a", "d", "b", "c"])
        var pinned = make("a", "b", "c", active: "a", pinned: ["a", "b"])
        pinned.open("d")
        XCTAssertEqual(paths(pinned), ["a", "b", "d", "c"])
    }

    // MARK: Closing

    func testClosingTheActiveTabPicksTheRightNeighbourThenTheLeft() {
        var tabs = make("a", "b", "c", active: "b")
        tabs.close(.tab, around: "b")
        XCTAssertEqual(tabs.active, "c")
        tabs.close(.tab, around: "c")
        XCTAssertEqual(tabs.active, "a")
        tabs.close(.tab, around: "a")
        XCTAssertNil(tabs.active)
        XCTAssertTrue(tabs.tabs.isEmpty)
    }

    func testClosingAnInactiveTabKeepsTheActiveOne() {
        var tabs = make("a", "b", active: "a")
        tabs.close(.tab, around: "b")
        XCTAssertEqual(tabs.active, "a")
    }

    func testCloseScopes() {
        let tabs = make("a", "b", "c", "d")
        XCTAssertEqual(tabs.closable(.others, around: "b"), ["a", "c", "d"])
        XCTAssertEqual(tabs.closable(.all, around: "b"), ["a", "b", "c", "d"])
        XCTAssertEqual(tabs.closable(.left, around: "c"), ["a", "b"])
        XCTAssertEqual(tabs.closable(.right, around: "c"), ["d"])
        XCTAssertEqual(tabs.closable(.left, around: "a"), [])
        XCTAssertEqual(tabs.closable(.all, around: "missing"), [])
    }

    func testClosingAroundAnInactiveTabActivatesItWhenTheActiveOneGoes() {
        var tabs = make("a", "b", "c", "d", active: "a")
        tabs.close(.left, around: "c")
        XCTAssertEqual(paths(tabs), ["c", "d"])
        XCTAssertEqual(tabs.active, "c")
        var kept = make("a", "b", "c", active: "a")
        kept.close(.right, around: "b")
        XCTAssertEqual(kept.active, "a")
    }

    func testPinnedTabsSurviveMultiCloseButNotClose() {
        var tabs = make("a", "b", "c", active: "c", pinned: ["a"])
        tabs.close(.all, around: "c")
        XCTAssertEqual(paths(tabs), ["a"])
        XCTAssertEqual(tabs.active, "a")
        XCTAssertEqual(tabs.closable(.all, around: "a"), [])
        tabs.close(.tab, around: "a")
        XCTAssertTrue(tabs.tabs.isEmpty)
    }

    func testReopenClosedGoesBackwardsAndSkipsMissingFiles() {
        var tabs = make("a", "b", "c", "d", active: "a")
        tabs.close(.right, around: "a")
        tabs.reopenClosed { $0 != "d" }
        XCTAssertEqual(tabs.active, "c")
        tabs.reopenClosed { _ in true }
        XCTAssertEqual(tabs.active, "b")
        XCTAssertTrue(tabs.closed.isEmpty)
        tabs.reopenClosed { _ in true }
        XCTAssertEqual(tabs.active, "b")
    }

    func testRemovingAMissingActiveFilePicksAnother() {
        var tabs = make("a", "b", "c", active: "b")
        tabs.remove { $0 == "b" || $0 == "c" }
        XCTAssertEqual(tabs.active, "a")
        XCTAssertTrue(tabs.closed.isEmpty)
    }

    // MARK: Order

    func testStepWrapsAround() {
        var tabs = make("a", "b", active: "b")
        tabs.step(1)
        XCTAssertEqual(tabs.active, "a")
        tabs.step(-1)
        XCTAssertEqual(tabs.active, "b")
        var empty = DocumentTabs()
        empty.step(1)
        XCTAssertNil(empty.active)
    }

    func testPinningMovesTheTabAndMovesStayInTheirGroup() {
        var tabs = make("a", "b", "c")
        tabs.setPinned("c", true)
        XCTAssertEqual(paths(tabs), ["c", "a", "b"])
        tabs.move("b", to: 0)
        XCTAssertEqual(paths(tabs), ["c", "b", "a"])
        tabs.move("c", to: 2)
        XCTAssertEqual(paths(tabs), ["c", "b", "a"])
        tabs.move("b", to: 99)
        XCTAssertEqual(paths(tabs), ["c", "a", "b"])
        tabs.setPinned("c", false)
        XCTAssertEqual(paths(tabs), ["c", "a", "b"])
    }

    // MARK: Names and storage

    func testSameNameIsToldApartByFolder() {
        let tabs = make("/x/app/README.md", "/x/core/README.md", "/y/core/README.md", "/x/notes.md")
        XCTAssertEqual(tabs.folderHint(for: "/x/app/README.md"), "app")
        XCTAssertEqual(tabs.folderHint(for: "/x/core/README.md"), "x/core")
        XCTAssertNil(tabs.folderHint(for: "/x/notes.md"))
    }

    func testStoredTabsKeepOrderPinsAndActiveButNotClosedOnes() throws {
        var tabs = make("a", "b", "c", active: "a", pinned: ["b"])
        tabs.close(.tab, around: "c")
        let restored = try JSONDecoder().decode(DocumentTabs.self, from: JSONEncoder().encode(tabs))
        XCTAssertEqual(restored.tabs, tabs.tabs)
        XCTAssertEqual(restored.active, "a")
        XCTAssertTrue(restored.closed.isEmpty)
    }
}
