import XCTest
@testable import MarkdownProCore

/// Comments on files opened in Documents: request, finish, rounds, and the request text.
final class ChangeRequestTests: XCTestCase {
    private var folder: URL!
    private var repo: Repository!
    private var path: String { folder.appendingPathComponent("notes.md").path }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("mdpro-changes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        repo = Repository(db: try Database.open(path: folder.appendingPathComponent("db.sqlite").path))
        try write("one\n\ntwo\n")
    }

    override func tearDownWithError() throws {
        repo = nil
        try FileManager.default.removeItem(at: folder)
    }

    private func write(_ text: String) throws { try text.write(toFile: path, atomically: true, encoding: .utf8) }
    private func comment(_ text: String = "change this") throws -> Int64 {
        try repo.commentOnFile(path: path, quote: "two", comment: text)
    }
    private func answerAll(_ id: Int64) throws {
        for a in try repo.annotations(documentId: id) where a.state == .open {
            try repo.resolveAnnotation(id: a.id, reply: "done")
        }
    }

    func testCommentsShareOneDocumentAndRecordNoSyncOps() throws {
        let first = try comment(), second = try comment("and this")
        XCTAssertEqual(first, second)
        XCTAssertEqual(try repo.fileDocuments().map(\.path), [path])
        XCTAssertEqual(try repo.annotations(documentId: first).count, 2)
        XCTAssertEqual(try repo.db.query("SELECT COUNT(*) AS n FROM ops").first?.int("n"), 0)
    }

    func testFileCommentsStayApartFromATasksDocument() throws {
        let project = try repo.createProject(name: "P")
        let task = try repo.createTask(projectId: project, title: "T")
        let spec = try repo.submitForReview(taskId: task, path: path, kind: .spec)
        let id = try comment()
        XCTAssertNotEqual(id, spec)
        XCTAssertEqual(try repo.fileDocuments().map(\.id), [id])
        XCTAssertThrowsError(try repo.finishChanges(documentId: spec))
    }

    func testRequestNeedsAnOpenComment() throws {
        let id = try comment()
        try answerAll(id)
        XCTAssertThrowsError(try repo.requestFileChanges(documentId: id))
    }

    func testFinishIsRefusedUntilEveryCommentIsAnswered() throws {
        let id = try comment()
        XCTAssertThrowsError(try repo.finishChanges(documentId: id), "nothing requested yet")
        try repo.requestFileChanges(documentId: id)
        try answerAll(id)
        _ = try comment("added while the agent works")
        XCTAssertThrowsError(try repo.finishChanges(documentId: id))
        XCTAssertEqual(try repo.document(id: id)?.state, .changesRequested)
        try answerAll(id)
        try repo.finishChanges(documentId: id)
        XCTAssertEqual(try repo.document(id: id)?.state, .changesDone)
        XCTAssertEqual(try repo.document(id: id)?.round, 2)
    }

    func testEachRoundComparesWithTheTextThatWasSent() throws {
        let id = try comment()
        try repo.requestFileChanges(documentId: id)
        try write("one\n\nTWO\n")
        try answerAll(id)
        try repo.finishChanges(documentId: id)
        XCTAssertEqual(try repo.roundChanges(documentId: id).ranges.map(\.startLine), [3])

        try write("my own edit\n\nTWO\n")
        _ = try comment("again")
        try repo.requestFileChanges(documentId: id)
        try write("my own edit\n\nTWO\n\nthree\n")
        try answerAll(id)
        try repo.finishChanges(documentId: id)
        let changes = try repo.roundChanges(documentId: id)
        XCTAssertFalse(changes.ranges.isEmpty)
        XCTAssertFalse(changes.ranges.contains { $0.startLine == 1 }, "the user's own edit came before the request")
    }

    func testMissingFileStillGoesOutWithoutHighlights() throws {
        let id = try comment()
        try FileManager.default.removeItem(atPath: path)
        try repo.requestFileChanges(documentId: id)
        try answerAll(id)
        try repo.finishChanges(documentId: id)
        XCTAssertTrue(try repo.roundChanges(documentId: id).ranges.isEmpty)
    }

    func testCancelKeepsCommentsAndDoneIsDismissedAfterBeingSeen() throws {
        let id = try comment()
        try repo.requestFileChanges(documentId: id)
        try repo.cancelFileChanges(documentId: id)
        XCTAssertNil(try repo.document(id: id)?.state)
        XCTAssertEqual(try repo.openAnnotationCount(documentId: id), 1)

        try repo.requestFileChanges(documentId: id)
        try repo.markChangesSeen(documentId: id)
        XCTAssertEqual(try repo.document(id: id)?.state, .changesRequested, "only finished changes can be seen")
        try answerAll(id)
        try repo.finishChanges(documentId: id)
        try repo.markChangesSeen(documentId: id)
        XCTAssertEqual(try repo.document(id: id)?.state, .changesSeen)
        try repo.dismissChanges(documentId: id)
        XCTAssertNil(try repo.document(id: id)?.state)
    }

    func testRequestedChangesCoversFilesAndOpenReviewTasks() throws {
        let project = try repo.createProject(name: "P")
        let task = try repo.createTask(projectId: project, title: "T")
        let spec = try repo.submitForReview(taskId: task, path: "/tmp/spec.md", kind: .spec)
        try repo.addAnnotation(documentId: spec, quote: "x", comment: "y")
        try repo.applyVerdict(.requestChanges, documentId: spec)
        let id = try comment()
        try repo.requestFileChanges(documentId: id)
        XCTAssertEqual(Set(try repo.requestedChanges().map(\.id)), [spec, id])
        try repo.updateTask(id: task, changes: .init(status: .canceled))
        XCTAssertEqual(try repo.requestedChanges().map(\.id), [id])
    }

    func testRequestAndLinkSurviveAnAwkwardPath() throws {
        let doc = LinkedDocument(id: 7, taskId: nil, projectId: nil, path: "/nowhere/A & B + C#1/заметки 100%.md",
                                 title: "n", createdAt: Date())
        let request = ChangeRequest(document: doc, serverName: "markdownpro")
        XCTAssertTrue(request.text.contains(doc.path))
        XCTAssertTrue(request.text.contains("document_id 7"))
        XCTAssertTrue(request.text.contains("finish_changes"))
        XCTAssertTrue(request.claudeURL.absoluteString.hasPrefix("claude://code/new?q="))
        XCTAssertFalse(request.claudeURL.absoluteString.contains("+"))
        let items = URLComponents(url: request.claudeURL, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(items?.first { $0.name == "q" }?.value, request.text)
        XCTAssertEqual(items?.first { $0.name == "folder" }?.value, "/nowhere/A & B + C#1")

        var review = doc
        review.taskId = 3
        XCTAssertTrue(ChangeRequest(document: review).text.contains("submit_for_review"))
    }

    func testFolderIsTheGitRepositoryWhenThereIsOne() throws {
        let docs = folder.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let file = docs.appendingPathComponent("a.md").path
        XCTAssertEqual(ChangeRequest.folder(for: file), docs.path)
        try "gitdir: elsewhere".write(to: folder.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        XCTAssertEqual(ChangeRequest.folder(for: file), folder.path)
    }
}
