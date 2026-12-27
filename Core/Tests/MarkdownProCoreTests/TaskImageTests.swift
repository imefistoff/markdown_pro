import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import MarkdownProCore

final class TaskImageTests: XCTestCase {
    private func image(_ type: UTType) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func makeTask(_ repo: Repository, title: String = "T") throws -> Int64 {
        let project = try repo.createProject(name: "P")
        return try repo.createTask(projectId: project, title: title)
    }

    func testImagesAreNumberedAndStoredNextToTheDatabase() throws {
        let t = try TestDatabase()
        let task = try makeTask(t.repo)
        let png = try image(.png)
        XCTAssertEqual(try t.repo.addTaskImage(taskId: task, data: png).marker, "[image 1]")
        XCTAssertEqual(try t.repo.addTaskImage(taskId: task, data: png).number, 2)
        let images = try t.repo.taskImages(taskId: task)
        XCTAssertEqual(images.map(\.number), [1, 2])
        XCTAssertEqual(images[0].url.deletingLastPathComponent().deletingLastPathComponent().resolvingSymlinksInPath().path,
                       t.directory.appendingPathComponent("attachments").resolvingSymlinksInPath().path)
        XCTAssertEqual(try Data(contentsOf: images[0].url), png)
    }

    func testOrderIsNumericPastNine() throws {
        let t = try TestDatabase()
        let task = try makeTask(t.repo)
        for _ in 1...11 { try t.repo.addTaskImage(taskId: task, data: image(.png)) }
        XCTAssertEqual(try t.repo.taskImages(taskId: task).map(\.number), Array(1...11))
    }

    func testARemovedFileDoesNotShiftOrReuseNumbers() throws {
        let t = try TestDatabase()
        let task = try makeTask(t.repo)
        let first = try t.repo.addTaskImage(taskId: task, data: image(.png))
        try t.repo.addTaskImage(taskId: task, data: image(.png))
        try FileManager.default.removeItem(at: first.url)
        XCTAssertEqual(try t.repo.addTaskImage(taskId: task, data: image(.png)).number, 3)
        XCTAssertEqual(try t.repo.taskImages(taskId: task).map(\.number), [2, 3])
    }

    func testFormats() throws {
        let t = try TestDatabase()
        let task = try makeTask(t.repo)
        XCTAssertEqual(try t.repo.addTaskImage(taskId: task, data: image(.jpeg)).url.pathExtension, "jpg")
        let converted = try t.repo.addTaskImage(taskId: task, data: image(.tiff))
        XCTAssertEqual(converted.url.pathExtension, "png")
        XCTAssertEqual(try Data(contentsOf: converted.url).prefix(4), Data([0x89, 0x50, 0x4E, 0x47]))
    }

    func testRejectsNonImagesAndUnknownTasks() throws {
        let t = try TestDatabase()
        let task = try makeTask(t.repo)
        XCTAssertThrowsError(try t.repo.addTaskImage(taskId: task, data: Data("hello".utf8))) {
            XCTAssertEqual($0 as? TaskImageError, .notAnImage)
        }
        XCTAssertThrowsError(try t.repo.addTaskImage(taskId: 999, data: image(.png))) {
            XCTAssertEqual($0 as? TaskImageError, .taskNotFound(999))
        }
        XCTAssertEqual(try t.repo.taskImages(taskId: task), [])
    }

    func testAttachingIsLoggedForTheActor() throws {
        let t = try TestDatabase()
        let task = try makeTask(t.repo)
        try t.repo.addTaskImage(taskId: task, data: image(.png), actor: "claude")
        let entry = try XCTUnwrap(t.repo.getTask(id: task)?.activity.first)
        XCTAssertEqual(entry.actor, "claude")
        XCTAssertEqual(entry.message, "attached image 1")
    }

    func testDeletingATaskRemovesItsImagesAndANewTaskStartsClean() throws {
        let t = try TestDatabase()
        let task = try makeTask(t.repo)
        let saved = try t.repo.addTaskImage(taskId: task, data: image(.png))
        try t.repo.deleteTask(id: task)
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.url.path))
        let next = try makeTask(t.repo)
        XCTAssertEqual(next, task, "SQLite reuses the id; the images must not follow it")
        XCTAssertEqual(try t.repo.taskImages(taskId: next), [])
    }

    func testDeletingAProjectRemovesItsTasksImages() throws {
        let t = try TestDatabase()
        let project = try t.repo.createProject(name: "P")
        let task = try t.repo.createTask(projectId: project, title: "T")
        let saved = try t.repo.addTaskImage(taskId: task, data: image(.png))
        try t.repo.deleteProject(id: project)
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.url.path))
    }
}
