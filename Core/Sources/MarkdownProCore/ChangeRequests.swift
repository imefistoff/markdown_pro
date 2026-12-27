import Foundation

/// Comments on a Markdown file opened in Documents. Each commented file has one
/// `documents` row with no task and no project, so annotations, rounds and
/// snapshots work as in Review. With no project, nothing is synced or exported.
///
/// State: nil → changes_requested → changes_done → changes_seen → nil.
extension Repository {
    private static let isFileDocument = "task_id IS NULL AND project_id IS NULL"

    public func fileDocuments() throws -> [LinkedDocument] {
        try db.query("SELECT * FROM documents WHERE \(Self.isFileDocument) ORDER BY id")
            .map(linkedDocument(from:))
    }

    /// Adds a comment, registering the file with its first one. Returns the document id.
    @discardableResult
    public func commentOnFile(path: String, quote: String, prefix: String = "",
                              suffix: String = "", comment: String) throws -> Int64 {
        let existing = try db.query(
            "SELECT id FROM documents WHERE path = ? AND \(Self.isFileDocument) ORDER BY id LIMIT 1",
            [.text(path)]).first?.int("id")
        let documentId = try existing ?? attachDocument(taskId: nil, projectId: nil, path: path, title: nil)
        try addAnnotation(documentId: documentId, quote: quote, prefix: prefix, suffix: suffix, comment: comment)
        return documentId
    }

    /// Marks the file as waiting for an agent and keeps its text, to show later what changed.
    public func requestFileChanges(documentId: Int64) throws {
        let doc = try fileDocument(documentId)
        guard try openAnnotationCount(documentId: documentId) > 0 else {
            throw RepositoryError.invalidArgument("there are no open comments on “\(doc.title)”")
        }
        try db.transaction {
            try saveSnapshot(of: doc, round: doc.round)
            try setFileState(.changesRequested, documentId: documentId)
        }
    }

    /// Takes the file out of waiting. Its comments stay.
    public func cancelFileChanges(documentId: Int64) throws {
        guard try fileDocument(documentId).state == .changesRequested else { return }
        try setFileState(nil, documentId: documentId)
    }

    /// Called for the agent once the file is edited and every comment answered.
    public func finishChanges(documentId: Int64) throws {
        let doc = try fileDocument(documentId)
        guard doc.state == .changesRequested else {
            throw RepositoryError.invalidArgument("no changes are requested on “\(doc.title)”")
        }
        let open = try openAnnotationCount(documentId: documentId)
        guard open == 0 else {
            throw RepositoryError.invalidArgument(
                "\(open) comment\(open == 1 ? " has" : "s have") no reply yet; read them with "
                + "get_review_feedback and answer each with resolve_annotation first")
        }
        try db.transaction {
            try saveSnapshot(of: doc, round: doc.round + 1)
            try db.execute("UPDATE documents SET round = ? WHERE id = ?",
                           [.integer(Int64(doc.round + 1)), .integer(documentId)])
            try setFileState(.changesDone, documentId: documentId)
        }
    }

    public func markChangesSeen(documentId: Int64) throws {
        guard try fileDocument(documentId).state == .changesDone else { return }
        try setFileState(.changesSeen, documentId: documentId)
    }

    /// Stops showing what changed.
    public func dismissChanges(documentId: Int64) throws {
        guard [.changesDone, .changesSeen].contains(try fileDocument(documentId).state) else { return }
        try setFileState(nil, documentId: documentId)
    }

    /// Every document waiting for an agent's changes, from Documents and from Review.
    public func requestedChanges() throws -> [LinkedDocument] {
        try db.query("""
            SELECT d.* FROM documents d LEFT JOIN tasks t ON t.id = d.task_id
            WHERE d.state = 'changes_requested' AND (t.id IS NULL OR t.status NOT IN ('done', 'canceled'))
            ORDER BY COALESCE(d.updated_at, d.created_at) DESC, d.id DESC
            """).map(linkedDocument(from:))
    }

    private func fileDocument(_ id: Int64) throws -> LinkedDocument {
        guard let doc = try document(id: id) else { throw RepositoryError.notFound("document \(id)") }
        guard doc.taskId == nil, doc.projectId == nil else {
            throw RepositoryError.invalidArgument(
                "document \(id) belongs to a task; send it back with submit_for_review instead")
        }
        return doc
    }

    private func setFileState(_ state: DocumentState?, documentId: Int64) throws {
        try db.execute("UPDATE documents SET state = ?, updated_at = ? WHERE id = ?",
                       [state.map { .text($0.rawValue) } ?? .null, .text(now()), .integer(documentId)])
    }

    /// Best effort: without a readable file there is just nothing to highlight.
    private func saveSnapshot(of doc: LinkedDocument, round: Int) throws {
        // An older snapshot of this round would show the wrong changes.
        try db.execute("DELETE FROM document_rounds WHERE document_id = ? AND round = ?",
                       [.integer(doc.id), .integer(Int64(round))])
        guard let content = try? String(contentsOfFile: doc.path, encoding: .utf8) else { return }
        try db.execute("INSERT INTO document_rounds (document_id, round, content, created_at) VALUES (?, ?, ?, ?)",
                       [.integer(doc.id), .integer(Int64(round)), .text(content), .text(now())])
    }
}

/// What the user hands to an agent. It names the document but not the comments:
/// the agent reads those through MCP, so later ones are included.
public struct ChangeRequest: Sendable {
    public let text: String
    /// Opens a new Claude Desktop chat with the text filled in; the user sends it.
    public let claudeURL: URL

    public init(document: LinkedDocument, serverName: String = AppFlavor.current.mcpServerName) {
        let lastStep = document.taskId.map { "call `submit_for_review` (task_id \($0)) with the same path" }
            ?? "call `finish_changes`"
        text = """
            Apply my review comments to `\(document.path)`. Use the \(serverName) MCP server: read them with \
            `get_review_feedback` (document_id \(document.id)), edit the file, answer each open comment with \
            `resolve_annotation`, then \(lastStep).
            """
        var components = URLComponents()
        components.scheme = "claude"
        components.host = "code"
        components.path = "/new"
        // Stricter than URLQueryItem, which leaves "+" for the receiver to read as a space.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        func encode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        components.percentEncodedQuery = "q=\(encode(text))&folder=\(encode(Self.folder(for: document.path)))"
        claudeURL = components.url!
    }

    /// The file's git repository, or its own folder outside one.
    static func folder(for path: String) -> String {
        let own = URL(fileURLWithPath: path).deletingLastPathComponent()
        var folder = own
        while folder.path != "/" {
            // A file rather than a folder in a worktree.
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { return folder.path }
            folder.deleteLastPathComponent()
        }
        return own.path
    }
}

extension AppFlavor {
    /// The name the README and install script register this install's server under.
    public var mcpServerName: String {
        switch self {
        case .release: "markdownpro"
        case .dev: "markdownpro-dev"
        }
    }
}
