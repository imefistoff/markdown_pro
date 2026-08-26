import XCTest
@testable import MarkdownProCore

final class SkillInstallTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mdpro-skills-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // Install is the only writer, so the three states are decided by comparing
    // content: a hand-edited file is an update available, not an install.
    func testInstallStateMachine() throws {
        let bundled = "---\nname: round-table\n---\n"
        let name = "round-table"
        XCTAssertEqual(SkillInstall.state(bundled: bundled, root: root, skillName: name),
                       .notInstalled)

        try SkillInstall.install(bundled: bundled, root: root, skillName: name)
        let installed = root.appendingPathComponent("round-table/SKILL.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: installed.path),
                      "installs as SKILL.md inside a round-table directory")
        XCTAssertEqual(SkillInstall.state(bundled: bundled, root: root, skillName: name),
                       .installed)

        try "stale".write(to: installed, atomically: true, encoding: .utf8)
        XCTAssertEqual(SkillInstall.state(bundled: bundled, root: root, skillName: name),
                       .updateAvailable)

        try SkillInstall.install(bundled: bundled, root: root, skillName: name)
        XCTAssertEqual(SkillInstall.state(bundled: bundled, root: root, skillName: name),
                       .installed)
    }

    // ~/.claude/skills does not exist on a fresh machine.
    func testInstallCreatesMissingIntermediateDirectories() throws {
        let deep = root.appendingPathComponent("a/b/c")
        try SkillInstall.install(bundled: "x", root: deep, skillName: "round-table")
        XCTAssertEqual(SkillInstall.state(bundled: "x", root: deep, skillName: "round-table"),
                       .installed)
    }
}
