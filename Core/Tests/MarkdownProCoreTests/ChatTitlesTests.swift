import XCTest
@testable import MarkdownProCore

final class ChatTitlesTests: XCTestCase {
    private var root: URL!
    private let t0 = Date(timeIntervalSince1970: 1_000)

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mdpro-titles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("a/b"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func write(_ file: String, _ text: String) throws {
        try text.write(to: root.appendingPathComponent("a/b/\(file)"), atomically: true, encoding: .utf8)
    }

    func testFindsTheTitleAndSkipsBrokenFiles() throws {
        try write("local_1.json", "not json")
        try write("local_2.json", #"{"cliSessionId":"s2","title":" Fix login 🐛 "}"#)
        try write("local_3.json", #"{"cliSessionId":"s3","title":"  "}"#)
        try write("other.json", #"{"cliSessionId":"s4","title":"Not a chat file"}"#)
        let titles = ChatTitles(directory: root)
        XCTAssertEqual(titles.title(forSession: "s2", now: t0), "Fix login 🐛")
        XCTAssertNil(titles.title(forSession: "s3", now: t0), "a blank title is no title")
        XCTAssertNil(titles.title(forSession: "s4", now: t0))
    }

    func testAMissingFolderGivesNoTitle() {
        XCTAssertNil(ChatTitles(directory: root.appendingPathComponent("gone")).title(forSession: "s", now: t0))
    }

    func testLooksAgainAfterThirtySeconds() throws {
        try write("local_1.json", #"{"cliSessionId":"s1","title":"Old"}"#)
        let titles = ChatTitles(directory: root)
        XCTAssertEqual(titles.title(forSession: "s1", now: t0), "Old")
        XCTAssertNil(titles.title(forSession: "late", now: t0))
        try write("local_1.json", #"{"cliSessionId":"s1","title":"New"}"#)
        try write("local_2.json", #"{"cliSessionId":"late","title":"Late"}"#)
        XCTAssertEqual(titles.title(forSession: "s1", now: t0.addingTimeInterval(29)), "Old")
        XCTAssertEqual(titles.title(forSession: "s1", now: t0.addingTimeInterval(30)), "New")
        XCTAssertEqual(titles.title(forSession: "late", now: t0.addingTimeInterval(30)), "Late")
    }
}
