import XCTest
@testable import MarkdownProCore

final class LegacyDataMoveTests: XCTestCase {
    private var root: URL!
    private var legacy: URL { root.appendingPathComponent("MarkdownPro") }
    private var dev: URL { root.appendingPathComponent("MarkdownPro-Dev") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("mdpro-move-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func write(_ name: String, in dir: URL, _ body: String) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(body.utf8).write(to: dir.appendingPathComponent(name))
    }

    private func read(_ name: String, in dir: URL) -> String? {
        (try? Data(contentsOf: dir.appendingPathComponent(name))).map { String(decoding: $0, as: UTF8.self) }
    }

    func testMovesDevAndTestDatabasesWithSidecars() throws {
        for name in ["markdownpro-dev.sqlite", "markdownpro-dev.sqlite-wal", "markdownpro-dev.sqlite-shm",
                     "markdownpro-test.sqlite", "markdownpro-test.sqlite-wal"] {
            try write(name, in: legacy, name)
        }
        XCTAssertEqual(LegacyDataMove.run(root: root), [])
        for name in ["markdownpro-dev.sqlite", "markdownpro-dev.sqlite-wal", "markdownpro-dev.sqlite-shm",
                     "markdownpro-test.sqlite", "markdownpro-test.sqlite-wal"] {
            XCTAssertEqual(read(name, in: dev), name)
            XCTAssertNil(read(name, in: legacy))
        }
    }

    func testNeverTouchesTheProdDatabase() throws {
        try write("markdownpro.sqlite", in: legacy, "prod")
        _ = LegacyDataMove.run(root: root)
        XCTAssertEqual(read("markdownpro.sqlite", in: legacy), "prod")
        XCTAssertNil(read("markdownpro.sqlite", in: dev))
    }

    func testExistingDestinationIsNeverOverwritten() throws {
        try write("markdownpro-dev.sqlite", in: legacy, "old")
        try write("markdownpro-dev.sqlite", in: dev, "new")
        let log = LegacyDataMove.run(root: root)
        XCTAssertEqual(read("markdownpro-dev.sqlite", in: dev), "new")
        XCTAssertEqual(read("markdownpro-dev.sqlite", in: legacy), "old")
        XCTAssertEqual(log.count, 1)
    }

    func testExistingDestinationMainKeepsAllLegacySidecarsWithTheirMain() throws {
        for suffix in ["", "-wal", "-shm"] {
            try write("markdownpro-dev.sqlite" + suffix, in: legacy, "old" + suffix)
        }
        try write("markdownpro-dev.sqlite", in: dev, "new")
        let log = LegacyDataMove.run(root: root)
        for suffix in ["", "-wal", "-shm"] {
            XCTAssertEqual(read("markdownpro-dev.sqlite" + suffix, in: legacy), "old" + suffix)
        }
        XCTAssertEqual(read("markdownpro-dev.sqlite", in: dev), "new")
        XCTAssertNil(read("markdownpro-dev.sqlite-wal", in: dev))
        XCTAssertNil(read("markdownpro-dev.sqlite-shm", in: dev))
        XCTAssertEqual(log.count, 1)
    }

    func testDestinationSidecarAloneBlocksTheWholeEnvironment() throws {
        try write("markdownpro-dev.sqlite", in: legacy, "old")
        try write("markdownpro-dev.sqlite-shm", in: legacy, "old-shm")
        try write("markdownpro-dev.sqlite-wal", in: dev, "new-wal")
        let log = LegacyDataMove.run(root: root)
        XCTAssertEqual(read("markdownpro-dev.sqlite", in: legacy), "old")
        XCTAssertEqual(read("markdownpro-dev.sqlite-shm", in: legacy), "old-shm")
        XCTAssertNil(read("markdownpro-dev.sqlite", in: dev))
        XCTAssertNil(read("markdownpro-dev.sqlite-shm", in: dev))
        XCTAssertEqual(read("markdownpro-dev.sqlite-wal", in: dev), "new-wal")
        XCTAssertEqual(log.count, 1)
    }

    func testLegacySidecarsWithoutMainFileStay() throws {
        try write("markdownpro-test.sqlite-wal", in: legacy, "orphan")
        XCTAssertEqual(LegacyDataMove.run(root: root), [])
        XCTAssertEqual(read("markdownpro-test.sqlite-wal", in: legacy), "orphan")
        XCTAssertNil(read("markdownpro-test.sqlite-wal", in: dev))
    }

    func testRemovesTheLegacyPointer() throws {
        try write("active-environment", in: legacy, "dev")
        _ = LegacyDataMove.run(root: root)
        XCTAssertNil(read("active-environment", in: legacy))
    }

    func testSecondRunIsANoOp() throws {
        try write("markdownpro-test.sqlite", in: legacy, "t")
        _ = LegacyDataMove.run(root: root)
        XCTAssertEqual(LegacyDataMove.run(root: root), [])
        XCTAssertEqual(read("markdownpro-test.sqlite", in: dev), "t")
    }

    func testNoLegacyFolderIsFine() throws {
        try FileManager.default.removeItem(at: legacy)
        XCTAssertEqual(LegacyDataMove.run(root: root), [])
    }
}
