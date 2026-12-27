import Foundation

/// One `claude -p` run that applies a file's comments with nobody there to
/// answer a permission prompt. It can edit that one file, read the folder
/// around it, and call the four MCP tools the job needs. No shell, no web, no
/// hooks or settings of the user or the repository; anything else is refused.
public struct HiddenClaudeRun: Sendable {
    public let arguments: [String]
    /// Reading is confined to this folder.
    public let folder: String

    static let mcpTools = ["list_requested_changes", "get_review_feedback", "resolve_annotation", "finish_changes"]

    /// - Parameters:
    ///   - serverPath: the `markdownpro-mcp` binary to start for the run.
    ///   - databasePath: pinned, so switching environments can't redirect a run.
    public init(document: LinkedDocument, serverPath: String, databasePath: String,
                serverName: String = AppFlavor.current.mcpServerName) {
        let file = Self.realPath(document.path)
        let requestFolder = Self.realPath(ChangeRequest.folder(for: document.path))
        folder = requestFolder

        // The agent may use the path as given or resolved, as with /tmp and /private/tmp.
        var allow = Set([document.path, file]).sorted().map { "Edit(/\(Self.escaped($0)))" }
        allow += Self.mcpTools.map { "mcp__\(serverName)__\($0)" }
        let inRepository = FileManager.default.fileExists(atPath: requestFolder + "/.git")

        arguments = [
            "-p", ChangeRequest(document: document, serverName: serverName).text + """
                 This runs in the background with nobody to answer questions: you can edit only this file, \
                and read others in its folder. When a comment is unclear, or you can't or shouldn't make a change, say so in \
                the reply to that comment.
                """,
            "--restricted",
            "--strict-mcp-config",
            "--mcp-config", Self.json(["mcpServers": [serverName: [
                "command": serverPath, "env": ["MARKDOWNPRO_DB": databasePath],
            ] as [String: Any]]]),
            // Searching is for repositories; a loose file can sit in the home folder.
            "--tools", inRepository ? "Read,Edit,Glob,Grep" : "Read,Edit",
            "--permission-mode", "dontAsk",
            // As settings: `--allowedTools` splits a path that has commas.
            "--settings", Self.json(["permissions": ["allow": allow]]),
            "--disable-slash-commands",
            "--no-session-persistence",
            "--output-format", "json",
        ]
    }

    /// Why the run failed in Claude's words, or nil if it ended normally.
    public static func failure(output: Data, errors: Data, exitCode: Int32) -> String? {
        let result = (try? JSONSerialization.jsonObject(with: output)) as? [String: Any]
        if exitCode == 0, let result, result["is_error"] as? Bool != true { return nil }
        let candidates = [result?["result"] as? String,
                          String(data: errors, encoding: .utf8),
                          result == nil ? String(data: output, encoding: .utf8) : nil]
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "Claude stopped with code \(exitCode)"
    }

    /// Permission paths are gitignore patterns, where these characters have a meaning.
    static func escaped(_ path: String) -> String {
        path.reduce(into: "") { result, character in
            if "\\*?[]!".contains(character) { result.append("\\") }
            result.append(character)
        }
    }

    /// Not `resolvingSymlinksInPath`, which turns /private/tmp back into /tmp.
    private static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func json(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}
