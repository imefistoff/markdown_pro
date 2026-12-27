import XCTest
@testable import MarkdownProCore

final class HiddenClaudeRunTests: XCTestCase {
    private func run(_ path: String) -> HiddenClaudeRun {
        HiddenClaudeRun(document: LinkedDocument(id: 7, taskId: nil, projectId: nil, path: path, title: "n", createdAt: Date()),
                        serverPath: "/App/markdownpro-mcp", databasePath: "/db.sqlite", serverName: "markdownpro")
    }

    private func value(_ flag: String, in run: HiddenClaudeRun) throws -> String {
        run.arguments[try XCTUnwrap(run.arguments.firstIndex(of: flag)) + 1]
    }

    private func allowed(_ run: HiddenClaudeRun) throws -> [String] {
        let settings = try JSONSerialization.jsonObject(with: Data(value("--settings", in: run).utf8)) as? [String: [String: [String]]]
        return try XCTUnwrap(settings?["permissions"]?["allow"])
    }

    func testAllowsOnlyTheFileAndTheToolsOfTheJob() throws {
        let run = run("/nowhere/notes.md")
        XCTAssertEqual(try allowed(run), ["Edit(//nowhere/notes.md)"]
            + HiddenClaudeRun.mcpTools.map { "mcp__markdownpro__\($0)" })
        XCTAssertEqual(try value("--permission-mode", in: run), "dontAsk")
        XCTAssertEqual(try value("--tools", in: run), "Read,Edit")
        XCTAssertTrue(run.arguments.contains("--restricted"))
        XCTAssertTrue(run.arguments.contains("--strict-mcp-config"))
        XCTAssertTrue(try value("--mcp-config", in: run).contains(#""MARKDOWNPRO_DB":"/db.sqlite""#))
        XCTAssertEqual(run.folder, "/nowhere")
    }

    func testPatternCharactersInThePathAreLiteral() throws {
        XCTAssertEqual(try allowed(run("/nowhere/a (v1) [b] *c, d!?.md")).first,
                       #"Edit(//nowhere/a (v1) \[b\] \*c, d\!\?.md)"#)
    }

    func testAllowsTheResolvedPathToo() throws {
        let folder = URL(fileURLWithPath: "/tmp/hidden-run-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.path + "/a.md"
        try "x".write(toFile: file, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let run = run(file)
        XCTAssertEqual(Array(try allowed(run).prefix(2)), ["Edit(//private\(file))", "Edit(/\(file))"])
        XCTAssertEqual(run.folder, "/private" + folder.path)
        XCTAssertEqual(try value("--tools", in: run), "Read,Edit,Glob,Grep")
    }

    func testFailureIsInClaudesWords() {
        func failure(_ output: String, _ errors: String = "", _ code: Int32 = 0) -> String? {
            HiddenClaudeRun.failure(output: Data(output.utf8), errors: Data(errors.utf8), exitCode: code)
        }
        XCTAssertNil(failure(#"{"is_error":false,"result":"Done"}"#))
        XCTAssertEqual(failure(#"{"is_error":true,"subtype":"success","result":"Usage limit reached"}"#), "Usage limit reached")
        XCTAssertEqual(failure("", "error: unknown option\n", 1), "error: unknown option")
        XCTAssertEqual(failure("Not logged in", "", 1), "Not logged in")
        XCTAssertEqual(failure("", "", 143), "Claude stopped with code 143")
    }
}
