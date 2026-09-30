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
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch, flavor: .release), .prod)
    }

    func testEmptyOrGarbagePointerDefaultsToProd() throws {
        let pointer = scratch.appendingPathComponent("active-environment")
        try Data("staging\n".utf8).write(to: pointer)
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch, flavor: .release), .prod)
        try Data("".utf8).write(to: pointer)
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch, flavor: .release), .prod)
    }

    func testPointerToleratesSurroundingWhitespace() throws {
        let pointer = scratch.appendingPathComponent("active-environment")
        try Data("  test\n".utf8).write(to: pointer)
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch, flavor: .dev), .test)
    }

    func testSetActiveEnvironmentRoundTrips() throws {
        let cases: [(AppFlavor, AppEnvironment)] = [(.dev, .dev), (.dev, .test), (.release, .prod)]
        for (flavor, env) in cases {
            try Database.setActiveEnvironment(env, supportDir: scratch)
            XCTAssertEqual(Database.activeEnvironment(supportDir: scratch, flavor: flavor), env)
        }
    }

    func testEnvVarOverrideWinsOverPointer() throws {
        try Database.setActiveEnvironment(.dev, supportDir: scratch)
        XCTAssertEqual(
            Database.resolvedPath(envOverride: "/tmp/override.sqlite", supportDir: scratch, flavor: .dev),
            "/tmp/override.sqlite")
    }

    func testEmptyEnvVarIsIgnored() throws {
        try Database.setActiveEnvironment(.dev, supportDir: scratch)
        XCTAssertEqual(
            Database.resolvedPath(envOverride: "", supportDir: scratch, flavor: .dev),
            scratch.appendingPathComponent("markdownpro-dev.sqlite").path)
    }

    func testPointerSelectsDatabaseFile() throws {
        XCTAssertEqual(
            Database.resolvedPath(envOverride: nil, supportDir: scratch, flavor: .release),
            scratch.appendingPathComponent("markdownpro.sqlite").path)
        try Database.setActiveEnvironment(.test, supportDir: scratch)
        XCTAssertEqual(
            Database.resolvedPath(envOverride: nil, supportDir: scratch, flavor: .dev),
            scratch.appendingPathComponent("markdownpro-test.sqlite").path)
    }

    func testEnvironmentsAreIndependent() throws {
        try Database.setActiveEnvironment(.dev, supportDir: scratch)
        let dev = try Database.open(path: Database.resolvedPath(envOverride: nil, supportDir: scratch, flavor: .dev))
        try dev.execute("CREATE TABLE marker(x INTEGER)")
        dev.close()
        try Database.setActiveEnvironment(.test, supportDir: scratch)
        let test = try Database.open(path: Database.resolvedPath(envOverride: nil, supportDir: scratch, flavor: .dev))
        XCTAssertTrue(try test.query("SELECT name FROM sqlite_master WHERE name = 'marker'").isEmpty,
                      "a table created in Dev must not exist in Test")
        test.close()
    }

    func testReleaseIgnoresAStaleDevPointer() throws {
        try Database.setActiveEnvironment(.dev, supportDir: scratch)
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch, flavor: .release), .prod)
        XCTAssertEqual(Database.resolvedPath(envOverride: nil, supportDir: scratch, flavor: .release),
                       scratch.appendingPathComponent("markdownpro.sqlite").path)
    }

    func testDevIgnoresAProdPointerAndDefaultsToDev() throws {
        try Database.setActiveEnvironment(.prod, supportDir: scratch)
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch, flavor: .dev), .dev)
        try FileManager.default.removeItem(at: scratch.appendingPathComponent("active-environment"))
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch, flavor: .dev), .dev)
    }

    func testDevHonoursATestPointer() throws {
        try Database.setActiveEnvironment(.test, supportDir: scratch)
        XCTAssertEqual(Database.resolvedPath(envOverride: nil, supportDir: scratch, flavor: .dev),
                       scratch.appendingPathComponent("markdownpro-test.sqlite").path)
    }
}
