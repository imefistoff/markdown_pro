import XCTest
@testable import MarkdownProCore

/// Environment switching (docs/superpowers/specs/2026-07-27-environment-switching-design.md).
/// Every test runs against a throwaway scratch directory so the real
/// Application Support dir is never touched.
final class EnvironmentTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("mdpro-env-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    func testCloseIsIdempotentAndDataSurvivesReopen() throws {
        let path = scratch.appendingPathComponent("close.sqlite").path
        let db = try Database.open(path: path)
        try db.execute("CREATE TABLE t(x INTEGER)")
        try db.execute("INSERT INTO t(x) VALUES (1)")
        db.close()
        db.close() // second close must be a no-op, not a crash
        let reopened = try Database.open(path: path)
        XCTAssertEqual(try reopened.query("SELECT COUNT(*) AS n FROM t").first?.int("n"), 1)
        reopened.close()
    }

    func testDbFileNames() {
        XCTAssertEqual(Database.dbFileName(for: .prod), "markdownpro.sqlite")
        XCTAssertEqual(Database.dbFileName(for: .dev), "markdownpro-dev.sqlite")
        XCTAssertEqual(Database.dbFileName(for: .test), "markdownpro-test.sqlite")
    }

    func testMissingPointerDefaultsToProd() {
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch), .prod)
    }

    func testEmptyOrGarbagePointerDefaultsToProd() throws {
        let pointer = scratch.appendingPathComponent("active-environment")
        try Data("staging\n".utf8).write(to: pointer)
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch), .prod)
        try Data("".utf8).write(to: pointer)
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch), .prod)
    }

    func testPointerToleratesSurroundingWhitespace() throws {
        let pointer = scratch.appendingPathComponent("active-environment")
        try Data("  dev\n".utf8).write(to: pointer)
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch), .dev)
    }

    func testSetActiveEnvironmentRoundTrips() throws {
        for env in AppEnvironment.allCases {
            try Database.setActiveEnvironment(env, supportDir: scratch)
            XCTAssertEqual(Database.activeEnvironment(supportDir: scratch), env)
        }
    }
}
