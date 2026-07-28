import XCTest
@testable import MarkdownProCore

final class LineDiffTests: XCTestCase {
    private func diff(_ old: String, _ new: String) -> LineDiff.Changes {
        LineDiff.changes(old: old, new: new)
    }

    func testIdenticalHasNoChanges() {
        XCTAssertEqual(diff("a\nb\nc", "a\nb\nc"), .none)
    }
    func testAppendedLinesAreAdded() {
        let c = diff("a\nb", "a\nb\nc\nd")
        XCTAssertEqual(c.ranges, [ChangedRange(startLine: 3, endLine: 4, kind: .added)])
        XCTAssertEqual(c.removedAfter, [])
    }
    func testChangedMiddleLineIsModified() {
        let c = diff("a\nb\nc", "a\nB\nc")
        XCTAssertEqual(c.ranges, [ChangedRange(startLine: 2, endLine: 2, kind: .modified)])
        XCTAssertEqual(c.removedAfter, [], "replacement is not a removal")
    }
    func testInsertionInMiddleIsAdded() {
        XCTAssertEqual(diff("a\nc", "a\nb\nc").ranges,
                       [ChangedRange(startLine: 2, endLine: 2, kind: .added)])
    }
    func testRemovedOnlyReportsAnchor() {
        let c = diff("a\nb\nc", "a\nc")
        XCTAssertEqual(c.ranges, [])
        XCTAssertEqual(c.removedAfter, [1], "b removed after new line 1")
    }
    func testRemovalBeforeFirstLine() {
        let c = diff("x\na", "a")
        XCTAssertEqual(c.ranges, [])
        XCTAssertEqual(c.removedAfter, [0])
    }
    func testTrailingRemoval() {
        XCTAssertEqual(diff("a\nb", "a").removedAfter, [1])
    }
    func testEmptyOldMarksAllAdded() {
        XCTAssertEqual(diff("", "a\nb").ranges,
                       [ChangedRange(startLine: 1, endLine: 2, kind: .added)])
    }
    func testDisjointEdits() {
        let c = diff("a\nb\nc\nd\ne", "a\nB\nc\nd\ne\nf")
        XCTAssertEqual(c.ranges, [ChangedRange(startLine: 2, endLine: 2, kind: .modified),
                                  ChangedRange(startLine: 6, endLine: 6, kind: .added)])
    }
}
