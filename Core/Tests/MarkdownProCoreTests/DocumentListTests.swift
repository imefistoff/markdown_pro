import XCTest
@testable import MarkdownProCore

final class DocumentListTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("doclist-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: dir)
    }

    private func make(_ name: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "# hi".write(to: url, atomically: true, encoding: .utf8)
        return url.standardizedFileURL
    }

    func testOpeningAFileListsOnlyThatFileAndReturnsIt() throws {
        let file = try make("a.md")
        var list = DocumentList()
        let result = list.add([file])
        XCTAssertTrue(result.handled)
        XCTAssertEqual(result.files, [file.path])
        XCTAssertEqual(list, DocumentList(folders: [], files: [file.path]))
    }

    func testOpeningTheSameFileTwiceListsItOnceAndStillReturnsIt() throws {
        let file = try make("a.md")
        var list = DocumentList()
        _ = list.add([file])
        XCTAssertEqual(list.add([file]).files, [file.path])
        XCTAssertEqual(list.files, [file.path])
    }

    func testFileInsideAWatchedFolderGetsNoSecondRow() throws {
        let file = try make("docs/a.md")
        var list = DocumentList(folders: [dir.path])
        XCTAssertEqual(list.add([file]).files, [file.path])
        XCTAssertTrue(list.files.isEmpty)
    }

    func testFileInAHiddenOrTooDeepFolderIsListedOnItsOwn() throws {
        let hidden = try make(".claude/spec.md")
        let deep = try make("1/2/3/4/5/6/deep.md")
        var list = DocumentList(folders: [dir.path])
        _ = list.add([hidden, deep])
        XCTAssertEqual(list.files, [hidden.path, deep.path])
    }

    func testSiblingFolderWithTheSamePrefixIsNotCovered() throws {
        let list = DocumentList(folders: ["/x/docs"])
        XCTAssertFalse(list.isListedInFolder("/x/docs-old/a.md"))
        XCTAssertTrue(list.isListedInFolder("/x/docs/a.md"))
    }

    func testAddingAFolderAbsorbsItsFiles() throws {
        let file = try make("a.md")
        var list = DocumentList(files: [file.path, "/elsewhere/b.md"])
        let result = list.add([dir])
        XCTAssertTrue(result.handled)
        XCTAssertTrue(result.files.isEmpty)
        XCTAssertEqual(list, DocumentList(folders: [dir.path], files: ["/elsewhere/b.md"]))
    }

    func testOtherFilesAreRefused() throws {
        let image = try make("a.png")
        var list = DocumentList()
        let result = list.add([image, dir.appendingPathComponent("missing.md"), URL(string: "https://example.com/a.md")!])
        XCTAssertFalse(result.handled)
        XCTAssertEqual(list, DocumentList())
    }

    func testMixedDropKeepsTheMarkdownFiles() throws {
        let a = try make("a.md"), image = try make("b.png"), c = try make("c.MARKDOWN")
        var list = DocumentList()
        XCTAssertEqual(list.add([a, image, c]).files, [a.path, c.path])
        XCTAssertEqual(list.files, [a.path, c.path])
    }

    func testSearchMatchesEveryWordInTheFileNameOnly() {
        let paths = ["/notes/plan.md", "/x/Tabs-Design.md", "/x/design.md", "/x/résumé.md"]
        XCTAssertEqual(DocumentList.search("design", in: paths), ["/x/design.md", "/x/Tabs-Design.md"])
        XCTAssertEqual(DocumentList.search("design tabs", in: paths), ["/x/Tabs-Design.md"])
        XCTAssertEqual(DocumentList.search("resume", in: paths), ["/x/résumé.md"])
        XCTAssertEqual(DocumentList.search("notes", in: paths), [])
        XCTAssertEqual(DocumentList.search("  ", in: paths), [])
    }

    func testSearchListsAFileInTwoWatchedFoldersOnce() {
        XCTAssertEqual(DocumentList.search("a", in: ["/x/a.md", "/x/a.md"]), ["/x/a.md"])
    }
}
