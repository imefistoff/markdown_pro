import XCTest
@testable import MarkdownProCore

final class SessionStateTests: XCTestCase {

    func testParsesEveryStateFromAFullStatusLine() {
        for state in SessionState.allCases {
            XCTAssertEqual(SessionState.parse("\(state.rawValue) 2026-09-01T10:45:12Z"), state,
                           "failed for \(state.rawValue)")
        }
    }

    func testTrailingNewlineIsIgnored() {
        XCTAssertEqual(SessionState.parse("working 2026-09-01T10:45:12Z\n"), .working)
    }

    func testStateWordAloneIsEnough() {
        XCTAssertEqual(SessionState.parse("idle"), .idle)
    }

    func testUnknownWordIsNotAState() {
        XCTAssertNil(SessionState.parse("running 2026-09-01T10:45:12Z"))
    }

    func testTruncatedWriteIsNotAState() {
        XCTAssertNil(SessionState.parse("work"))
    }

    func testEmptyAndBlankAreNotAState() {
        XCTAssertNil(SessionState.parse(""))
        XCTAssertNil(SessionState.parse("   \n"))
    }
}
