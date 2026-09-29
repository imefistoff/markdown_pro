import Foundation

/// All reads/writes used by the app and the MCP server.
/// Mutations that matter (status/priority/due date changes, creation)
/// automatically write activity-log entries attributed to `actor`.
public final class Repository {
    public let db: SQLiteConnection

    public init(db: SQLiteConnection) {
        self.db = db
    }

    private var _sync: SyncState?

    /// Lazily bootstrapped so `init(db:)` stays unchanged for the app, the MCP
    /// server, and tests. First mutation of a synced project pays the cost.
    /// Public so the app layer can read `deviceId` when constructing a
    /// `GitHubTransport` for `SyncEngine` (Task 15).
    public func syncState() throws -> SyncState {
        if let s = _sync { return s }
        let s = try SyncState(db: db)
        _sync = s
        return s
    }

    private func now() -> String { DateCoding.encode(Date()) }

    public enum RepositoryError: Error, CustomStringConvertible {
        case notFound(String)
        case invalidArgument(String)

        public var description: String {
            switch self {
            case .notFound(let m): return "not found: \(m)"
            case .invalidArgument(let m): return "invalid argument: \(m)"
            }
        }
    }

    // MARK: - Projects

    public func listProjects(includeArchived: Bool = false) throws -> [Project] {
        let filter = includeArchived ? "" : "WHERE p.archived = 0"
        let rows = try db.query("""
            SELECT p.*,
                   (SELECT COUNT(*) FROM tasks t WHERE t.project_id = p.id AND t.status != 'canceled') AS task_count,
                   (SELECT COUNT(*) FROM tasks t WHERE t.project_id = p.id AND t.status = 'done') AS done_count
            FROM projects p \(filter)
            ORDER BY p.name COLLATE NOCASE
            """)
        return rows.map { r in
            Project(id: r.int("id"), name: r.string("name"), color: r.string("color"),
                    archived: r.bool("archived"), createdAt: r.date("created_at"),
                    updatedAt: r.date("updated_at"),
                    taskCount: Int(r.int("task_count")), doneCount: Int(r.int("done_count")),
                    synced: r.bool("synced"))
        }
    }

    @discardableResult
    public func createProject(name: String, color: String = "#5E6AD2") throws -> Int64 {
        try db.transaction {
            let uuid = UUID().uuidString
            try db.execute("""
                INSERT INTO projects (name, color, created_at, updated_at, uuid) VALUES (?, ?, ?, ?, ?)
                """,
                [.text(name), .text(color), .text(now()), .text(now()), .text(uuid)])
            // A brand-new project defaults to synced = 0, so this records nothing
            // until setProjectSynced(true) flips it on and snapshots current state.
            return db.lastInsertRowId
        }
    }

    public func renameProject(id: Int64, name: String) throws {
        try db.transaction {
            try db.execute("UPDATE projects SET name = ?, updated_at = ? WHERE id = ?",
                           [.text(name), .text(now()), .integer(id)])
            if let uuid = try entityUUID(.project, id: id) {
                try recordUpdate(.project, uuid: uuid, projectId: id, field: "name", value: .text(name))
            }
        }
    }

    public func setProjectArchived(id: Int64, archived: Bool) throws {
        try db.transaction {
            try db.execute("UPDATE projects SET archived = ?, updated_at = ? WHERE id = ?",
                           [.integer(archived ? 1 : 0), .text(now()), .integer(id)])
            if let uuid = try entityUUID(.project, id: id) {
                try recordUpdate(.project, uuid: uuid, projectId: id,
                                 field: "archived", value: .integer(archived ? 1 : 0))
            }
        }
    }

    public func deleteProject(id: Int64) throws {
        try db.transaction {
            if let uuid = try entityUUID(.project, id: id) {
                try recordDelete(.project, uuid: uuid, projectId: id)
            }
            try db.execute("DELETE FROM projects WHERE id = ?", [.integer(id)])
        }
    }

    /// Turns sync on or off for a project. Turning it ON snapshots the project's
    /// current state into the op log (an insert + a field op per column) so a
    /// machine adopting it later can rebuild it. Turning it OFF stops emission
    /// but leaves already-published ops in place.
    public func setProjectSynced(id: Int64, synced: Bool) throws {
        try db.transaction {
            try db.execute("UPDATE projects SET synced = ?, updated_at = ? WHERE id = ?",
                           [.integer(synced ? 1 : 0), .text(now()), .integer(id)])
            guard synced, let uuid = try entityUUID(.project, id: id),
                  let row = try db.query("SELECT * FROM projects WHERE id = ?", [.integer(id)]).first else { return }
            // projectIsSynced is now true, so this snapshot records.
            try recordInsert(.project, uuid: uuid, projectId: id, parentUUID: nil, fields: [
                ("name", .text(row.string("name"))),
                ("color", .text(row.string("color"))),
                ("archived", .integer(row.int("archived")))
            ])
            try snapshotProjectContents(projectId: id)
        }
    }

    /// Emits insert+field ops for everything already inside a project when it is
    /// first synced. Extended as each entity gains recording.
    private func snapshotProjectContents(projectId: Int64) throws {
        guard let projectUUID = try entityUUID(.project, id: projectId) else { return }
        let tasks = try db.query("SELECT * FROM tasks WHERE project_id = ?", [.integer(projectId)])
        for t in tasks {
            let uuid = t.string("uuid")
            try recordInsert(.task, uuid: uuid, projectId: projectId, parentUUID: projectUUID, fields: [
                ("title", .text(t.string("title"))), ("details", .text(t.string("details"))),
                ("status", .text(t.string("status"))), ("priority", .text(t.string("priority"))),
                ("due_date", t.stringOrNil("due_date").map { .text($0) } ?? .null),
                ("sort_order", .real(t.double("sort_order")))
            ])
            let taskId = t.int("id")
            for s in try db.query("SELECT * FROM subtasks WHERE task_id = ?", [.integer(taskId)]) {
                try recordInsert(.subtask, uuid: s.string("uuid"), projectId: projectId, parentUUID: uuid, fields: [
                    ("title", .text(s.string("title"))), ("done", .integer(s.int("done"))),
                    ("sort_order", .real(s.double("sort_order")))
                ])
            }
            for l in try db.query("""
                SELECT l.uuid, l.name, l.color FROM task_labels tl
                JOIN labels l ON l.id = tl.label_id WHERE tl.task_id = ?
                """, [.integer(taskId)]) {
                try recordInsert(.label, uuid: l.string("uuid"), projectId: projectId, parentUUID: nil, fields: [
                    ("name", .text(l.string("name"))), ("color", .text(l.string("color")))
                ])
                try recordUpdate(.taskLabel, uuid: "\(uuid):\(l.string("name"))", projectId: projectId,
                                 field: "attached", value: .text("1"))
            }
            for a in try db.query("SELECT * FROM activity WHERE task_id = ?", [.integer(taskId)]) {
                try recordInsert(.activity, uuid: a.string("uuid"), projectId: projectId, parentUUID: uuid, fields: [
                    ("actor", .text(a.string("actor"))), ("kind", .text(a.string("kind"))), ("message", .text(a.string("message")))
                ])
            }
            for d in try db.query("SELECT * FROM documents WHERE task_id = ?", [.integer(taskId)]) {
                try recordInsert(.document, uuid: d.string("uuid"), projectId: projectId, parentUUID: uuid, fields: [
                    ("title", .text(d.string("title"))), ("kind", .text(d.string("kind"))),
                    ("state", d.stringOrNil("state").map { .text($0) } ?? .null),
                    ("round", .integer(d.int("round")))
                ])
                for an in try db.query("SELECT * FROM annotations WHERE document_id = ?", [.integer(d.int("id"))]) {
                    try recordInsert(.annotation, uuid: an.string("uuid"), projectId: projectId, parentUUID: d.string("uuid"), fields: [
                        ("round", .integer(an.int("round"))), ("quote", .text(an.string("quote"))),
                        ("prefix", .text(an.string("prefix"))), ("suffix", .text(an.string("suffix"))),
                        ("comment", .text(an.string("comment"))), ("author", .text(an.string("author"))),
                        ("state", .text(an.string("state")))
                    ])
                    if let reply = an.stringOrNil("reply") {
                        try recordUpdate(.annotation, uuid: an.string("uuid"), projectId: projectId, field: "reply", value: .text(reply))
                    }
                }
            }
        }
        for d in try db.query("SELECT * FROM documents WHERE project_id = ?", [.integer(projectId)]) {
            try recordInsert(.document, uuid: d.string("uuid"), projectId: projectId, parentUUID: projectUUID, fields: [
                ("title", .text(d.string("title"))), ("kind", .text(d.string("kind"))),
                ("state", d.stringOrNil("state").map { .text($0) } ?? .null),
                ("round", .integer(d.int("round")))
            ])
            for an in try db.query("SELECT * FROM annotations WHERE document_id = ?", [.integer(d.int("id"))]) {
                try recordInsert(.annotation, uuid: an.string("uuid"), projectId: projectId, parentUUID: d.string("uuid"), fields: [
                    ("round", .integer(an.int("round"))), ("quote", .text(an.string("quote"))),
                    ("prefix", .text(an.string("prefix"))), ("suffix", .text(an.string("suffix"))),
                    ("comment", .text(an.string("comment"))), ("author", .text(an.string("author"))),
                    ("state", .text(an.string("state")))
                ])
                if let reply = an.stringOrNil("reply") {
                    try recordUpdate(.annotation, uuid: an.string("uuid"), projectId: projectId, field: "reply", value: .text(reply))
                }
            }
        }
    }

    // MARK: - Tasks

    private func taskItem(from r: SQLRow) -> TaskItem {
        TaskItem(id: r.int("id"), projectId: r.int("project_id"), title: r.string("title"),
                 details: r.string("details"),
                 status: TaskStatus(rawValue: r.string("status")) ?? .todo,
                 priority: TaskPriority(rawValue: r.string("priority")) ?? .none,
                 dueDate: r.dateOrNil("due_date"), sortOrder: r.double("sort_order"),
                 createdAt: r.date("created_at"), updatedAt: r.date("updated_at"),
                 labels: [], subtaskCount: Int(r.int("subtask_count")),
                 subtaskDoneCount: Int(r.int("subtask_done_count")),
                 documentCount: Int(r.int("document_count")),
                 attention: r.stringOrNil("attention").flatMap(TaskAttention.init(rawValue:)),
                 launchKind: r.stringOrNil("launch_kind").flatMap(DocumentKind.init(rawValue:)))
    }

    /// A document is launchable when it is a plan (any state — the spec review
    /// was the gate) or an approved brief/spec. Used verbatim by both
    /// `taskSelect`'s launch_kind and `latestLaunchableDocument`; a test
    /// asserts they agree.
    static let launchablePredicate =
        "(kind = 'plan' OR (kind IN ('brief','spec') AND state = 'approved'))"

    private static let taskSelect = """
        SELECT t.*,
               (SELECT COUNT(*) FROM subtasks s WHERE s.task_id = t.id) AS subtask_count,
               (SELECT COUNT(*) FROM subtasks s WHERE s.task_id = t.id AND s.done = 1) AS subtask_done_count,
               (SELECT COUNT(*) FROM documents d WHERE d.task_id = t.id) AS document_count,
               (SELECT d.kind FROM documents d
                  WHERE d.task_id = t.id AND \(launchablePredicate)
                  ORDER BY COALESCE(d.updated_at, d.created_at) DESC, d.id DESC LIMIT 1) AS launch_kind
        FROM tasks t
        """

    public func listTasks(projectId: Int64? = nil, status: TaskStatus? = nil,
                          labelName: String? = nil, attention: TaskAttention? = nil) throws -> [TaskItem] {
        var clauses: [String] = []
        var bindings: [SQLValue] = []
        if let projectId {
            clauses.append("t.project_id = ?")
            bindings.append(.integer(projectId))
        }
        if let status {
            clauses.append("t.status = ?")
            bindings.append(.text(status.rawValue))
        }
        if let labelName {
            clauses.append("""
                t.id IN (SELECT tl.task_id FROM task_labels tl
                         JOIN labels l ON l.id = tl.label_id WHERE l.name = ? COLLATE NOCASE)
                """)
            bindings.append(.text(labelName))
        }
        if let attention {
            clauses.append("t.attention = ?")
            bindings.append(.text(attention.rawValue))
        }
        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let rows = try db.query("\(Self.taskSelect) \(whereSQL) ORDER BY t.sort_order, t.id", bindings)
        var tasks = rows.map(taskItem(from:))
        try attachLabels(to: &tasks)
        return tasks
    }

    private func attachLabels(to tasks: inout [TaskItem]) throws {
        guard !tasks.isEmpty else { return }
        let ids = tasks.map { String($0.id) }.joined(separator: ",")
        let rows = try db.query("""
            SELECT tl.task_id, l.id, l.name, l.color FROM task_labels tl
            JOIN labels l ON l.id = tl.label_id WHERE tl.task_id IN (\(ids))
            ORDER BY l.name COLLATE NOCASE
            """)
        var byTask: [Int64: [Label]] = [:]
        for r in rows {
            byTask[r.int("task_id"), default: []].append(
                Label(id: r.int("id"), name: r.string("name"), color: r.string("color")))
        }
        for i in tasks.indices {
            tasks[i].labels = byTask[tasks[i].id] ?? []
        }
    }

    public func getTask(id: Int64) throws -> TaskDetail? {
        guard let row = try db.query("\(Self.taskSelect) WHERE t.id = ?", [.integer(id)]).first else {
            return nil
        }
        var tasks = [taskItem(from: row)]
        try attachLabels(to: &tasks)
        let subtasks = try db.query("SELECT * FROM subtasks WHERE task_id = ? ORDER BY sort_order, id", [.integer(id)])
            .map { Subtask(id: $0.int("id"), taskId: $0.int("task_id"), title: $0.string("title"),
                           done: $0.bool("done"), sortOrder: $0.double("sort_order")) }
        let activity = try db.query("SELECT * FROM activity WHERE task_id = ? ORDER BY id DESC", [.integer(id)])
            .map { ActivityEntry(id: $0.int("id"), taskId: $0.int("task_id"), actor: $0.string("actor"),
                                 kind: $0.string("kind"), message: $0.string("message"), createdAt: $0.date("created_at")) }
        let documents = try db.query("SELECT * FROM documents WHERE task_id = ? ORDER BY id DESC", [.integer(id)])
            .map(linkedDocument(from:))
        return TaskDetail(task: tasks[0], subtasks: subtasks, activity: activity, documents: documents)
    }

    @discardableResult
    public func createTask(projectId: Int64, title: String, details: String = "",
                           status: TaskStatus = .todo, priority: TaskPriority = .none,
                           dueDate: String? = nil, labels: [String] = [],
                           subtasks: [String] = [], actor: String = "user") throws -> Int64 {
        try db.transaction {
            let maxOrder = try db.query("SELECT COALESCE(MAX(sort_order), 0) AS m FROM tasks WHERE project_id = ?",
                                        [.integer(projectId)]).first?.double("m") ?? 0
            let uuid = UUID().uuidString
            try db.execute("""
                INSERT INTO tasks (project_id, title, details, status, priority, due_date, uuid, sort_order, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [.integer(projectId), .text(title), .text(details), .text(status.rawValue),
                 .text(priority.rawValue), dueDate.map { .text($0) } ?? .null,
                 .text(uuid), .real(maxOrder + 1), .text(now()), .text(now())])
            let taskId = db.lastInsertRowId
            if let projectUUID = try entityUUID(.project, id: projectId) {
                try recordInsert(.task, uuid: uuid, projectId: projectId, parentUUID: projectUUID, fields: [
                    ("title", .text(title)), ("details", .text(details)),
                    ("status", .text(status.rawValue)), ("priority", .text(priority.rawValue)),
                    ("due_date", dueDate.map { .text($0) } ?? .null),
                    ("sort_order", .real(maxOrder + 1))
                ])
            }
            for name in labels {
                try addLabel(taskId: taskId, name: name)
            }
            for (index, subtaskTitle) in subtasks.enumerated() {
                let subUUID = UUID().uuidString
                try db.execute("INSERT INTO subtasks (task_id, title, sort_order, uuid) VALUES (?, ?, ?, ?)",
                               [.integer(taskId), .text(subtaskTitle), .real(Double(index)), .text(subUUID)])
                if let taskUUID = try entityUUID(.task, id: taskId) {
                    try recordInsert(.subtask, uuid: subUUID, projectId: projectId, parentUUID: taskUUID, fields: [
                        ("title", .text(subtaskTitle)), ("done", .integer(0)), ("sort_order", .real(Double(index)))
                    ])
                }
            }
            try logActivity(taskId: taskId, actor: actor, kind: "created", message: "created this task")
            return taskId
        }
    }

    public struct TaskChanges {
        public var title: String?
        public var details: String?
        public var status: TaskStatus?
        public var priority: TaskPriority?
        /// .some(nil) clears the due date; nil leaves it untouched.
        public var dueDate: String??
        public var projectId: Int64?

        public init(title: String? = nil, details: String? = nil, status: TaskStatus? = nil,
                    priority: TaskPriority? = nil, dueDate: String?? = nil, projectId: Int64? = nil) {
            self.title = title
            self.details = details
            self.status = status
            self.priority = priority
            self.dueDate = dueDate
            self.projectId = projectId
        }
    }

    /// Applies the given changes and logs human-readable activity entries.
    public func updateTask(id: Int64, changes: TaskChanges, actor: String = "user") throws {
        guard let current = try getTask(id: id)?.task else { return }
        var sets: [String] = []
        var bindings: [SQLValue] = []
        var logs: [(kind: String, message: String)] = []
        var syncFields: [(String, SQLValue)] = []

        if let title = changes.title, title != current.title {
            sets.append("title = ?")
            bindings.append(.text(title))
            logs.append(("field", "renamed to “\(title)”"))
            syncFields.append(("title", .text(title)))
        }
        if let details = changes.details, details != current.details {
            sets.append("details = ?")
            bindings.append(.text(details))
            logs.append(("field", "updated the description"))
            syncFields.append(("details", .text(details)))
        }
        if let status = changes.status, status != current.status {
            sets.append("status = ?")
            bindings.append(.text(status.rawValue))
            logs.append(("status", "moved from \(current.status.displayName) to \(status.displayName)"))
            syncFields.append(("status", .text(status.rawValue)))
        }
        if let priority = changes.priority, priority != current.priority {
            sets.append("priority = ?")
            bindings.append(.text(priority.rawValue))
            logs.append(("field", "set priority to \(priority.displayName)"))
            syncFields.append(("priority", .text(priority.rawValue)))
        }
        if let dueDate = changes.dueDate {
            let currentDay = current.dueDate.map(DateCoding.encodeDay)
            if dueDate != currentDay {
                sets.append("due_date = ?")
                bindings.append(dueDate.map { .text($0) } ?? .null)
                logs.append(("field", dueDate.map { "set due date to \($0)" } ?? "cleared the due date"))
                syncFields.append(("due_date", dueDate.map { .text($0) } ?? .null))
            }
        }
        if let projectId = changes.projectId, projectId != current.projectId {
            sets.append("project_id = ?")
            bindings.append(.integer(projectId))
            logs.append(("field", "moved to another project"))
            // Local ids are device-local: record the destination project's UUID so
            // the replayer on the peer can translate it back to ITS local id.
            syncFields.append(("project_id", .text(try entityUUID(.project, id: projectId) ?? "")))
        }
        guard !sets.isEmpty else { return }
        sets.append("updated_at = ?")
        bindings.append(.text(now()))
        bindings.append(.integer(id))
        try db.transaction {
            try db.execute("UPDATE tasks SET \(sets.joined(separator: ", ")) WHERE id = ?", bindings)
            for log in logs {
                try logActivity(taskId: id, actor: actor, kind: log.kind, message: log.message)
            }
            if let uuid = try entityUUID(.task, id: id) {
                // Record against the CURRENT project (a move records under the new one).
                let owningProject = changes.projectId ?? current.projectId
                for (field, value) in syncFields {
                    try recordUpdate(.task, uuid: uuid, projectId: owningProject, field: field, value: value)
                }
            }
        }
    }

    /// Board drag & drop: move into a status column, ordered before nothing (append).
    public func moveTask(id: Int64, to status: TaskStatus, actor: String = "user") throws {
        try updateTask(id: id, changes: TaskChanges(status: status), actor: actor)
    }

    public func deleteTask(id: Int64) throws {
        try db.transaction {
            if let uuid = try entityUUID(.task, id: id),
               let projectId = try db.query("SELECT project_id FROM tasks WHERE id = ?", [.integer(id)])
                .first?.int("project_id") {
                try recordDelete(.task, uuid: uuid, projectId: projectId)
            }
            try db.execute("DELETE FROM tasks WHERE id = ?", [.integer(id)])
        }
    }

    // MARK: - Subtasks

    @discardableResult
    public func addSubtask(taskId: Int64, title: String) throws -> Int64 {
        try db.transaction {
            let maxOrder = try db.query("SELECT COALESCE(MAX(sort_order), 0) AS m FROM subtasks WHERE task_id = ?",
                                        [.integer(taskId)]).first?.double("m") ?? 0
            let uuid = UUID().uuidString
            try db.execute("INSERT INTO subtasks (task_id, title, sort_order, uuid) VALUES (?, ?, ?, ?)",
                           [.integer(taskId), .text(title), .real(maxOrder + 1), .text(uuid)])
            let subId = db.lastInsertRowId
            try touchTask(taskId)
            if let projectId = try projectId(forTask: taskId), let taskUUID = try entityUUID(.task, id: taskId) {
                try recordInsert(.subtask, uuid: uuid, projectId: projectId, parentUUID: taskUUID, fields: [
                    ("title", .text(title)), ("done", .integer(0)), ("sort_order", .real(maxOrder + 1))
                ])
            }
            return subId
        }
    }

    public func setSubtaskDone(id: Int64, done: Bool) throws {
        try db.transaction {
            try db.execute("UPDATE subtasks SET done = ? WHERE id = ?", [.integer(done ? 1 : 0), .integer(id)])
            guard let taskId = try db.query("SELECT task_id FROM subtasks WHERE id = ?", [.integer(id)])
                .first?.int("task_id") else { return }
            try touchTask(taskId)
            if let uuid = try entityUUID(.subtask, id: id), let projectId = try projectId(forTask: taskId) {
                try recordUpdate(.subtask, uuid: uuid, projectId: projectId,
                                 field: "done", value: .integer(done ? 1 : 0))
            }
        }
    }

    public func deleteSubtask(id: Int64) throws {
        try db.transaction {
            let row = try db.query("SELECT uuid, task_id FROM subtasks WHERE id = ?", [.integer(id)]).first
            if let row, let projectId = try projectId(forTask: row.int("task_id")) {
                try recordDelete(.subtask, uuid: row.string("uuid"), projectId: projectId)
            }
            try db.execute("DELETE FROM subtasks WHERE id = ?", [.integer(id)])
        }
    }

    private func touchTask(_ id: Int64) throws {
        try db.execute("UPDATE tasks SET updated_at = ? WHERE id = ?", [.text(now()), .integer(id)])
    }

    // MARK: - Labels

    public func listLabels() throws -> [Label] {
        try db.query("SELECT * FROM labels ORDER BY name COLLATE NOCASE").map {
            Label(id: $0.int("id"), name: $0.string("name"), color: $0.string("color"))
        }
    }

    /// Adds a label to a task, creating the label if needed.
    ///
    /// Deliberately transaction-free: `createTask` and `insertImportedProject`
    /// call this from inside their own `db.transaction`, and `db.transaction`
    /// (`BEGIN IMMEDIATE`) is not reentrant. When called standalone it is no
    /// more or less atomic than before; when called from a caller's
    /// transaction, the ops commit with it.
    /// `color` nil ⇒ the built-in catalogue colour for that tag (falling back to
    /// `LabelCatalog.defaultColor`), so a tag looks the same wherever it's added.
    @discardableResult
    public func addLabel(taskId: Int64, name: String, color: String? = nil) throws -> Int64 {
        let color = color ?? LabelCatalog.color(for: name)
        let existing = try db.query("SELECT id, uuid FROM labels WHERE name = ? COLLATE NOCASE", [.text(name)]).first
        let labelId: Int64
        let labelUUID: String
        if let existing {
            labelId = existing.int("id")
            labelUUID = existing.string("uuid")
        } else {
            labelUUID = UUID().uuidString
            try db.execute("INSERT INTO labels (name, color, uuid) VALUES (?, ?, ?)",
                           [.text(name), .text(color), .text(labelUUID)])
            labelId = db.lastInsertRowId
        }
        try db.execute("INSERT OR IGNORE INTO task_labels (task_id, label_id) VALUES (?, ?)",
                       [.integer(taskId), .integer(labelId)])
        if let projectId = try projectId(forTask: taskId), let taskUUID = try entityUUID(.task, id: taskId) {
            // Label carries its name (labels merge by name) and colour.
            try recordInsert(.label, uuid: labelUUID, projectId: projectId, parentUUID: nil, fields: [
                ("name", .text(name)), ("color", .text(color))
            ])
            try recordUpdate(.taskLabel, uuid: "\(taskUUID):\(name)", projectId: projectId,
                             field: "attached", value: .text("1"))
        }
        return labelId
    }

    public func removeLabel(taskId: Int64, labelId: Int64) throws {
        try db.transaction {
            let labelName = try db.query("SELECT name FROM labels WHERE id = ?", [.integer(labelId)]).first?.string("name")
            try db.execute("DELETE FROM task_labels WHERE task_id = ? AND label_id = ?",
                           [.integer(taskId), .integer(labelId)])
            if let labelName, let projectId = try projectId(forTask: taskId),
               let taskUUID = try entityUUID(.task, id: taskId) {
                try recordUpdate(.taskLabel, uuid: "\(taskUUID):\(labelName)", projectId: projectId,
                                 field: "attached", value: .text("0"))
            }
        }
    }

    // MARK: - Activity

    /// Deliberately transaction-free, exactly like `addLabel`: `createTask`,
    /// `updateTask`, `submitForReview`, `applyVerdict`, etc. call this from
    /// inside their own `db.transaction`, and `db.transaction` (`BEGIN
    /// IMMEDIATE`) is not reentrant.
    @discardableResult
    public func logActivity(taskId: Int64, actor: String, kind: String, message: String) throws -> Int64 {
        let uuid = UUID().uuidString
        try db.execute("INSERT INTO activity (task_id, actor, kind, message, created_at, uuid) VALUES (?, ?, ?, ?, ?, ?)",
                       [.integer(taskId), .text(actor), .text(kind), .text(message), .text(now()), .text(uuid)])
        let activityId = db.lastInsertRowId
        if let projectId = try projectId(forTask: taskId), let taskUUID = try entityUUID(.task, id: taskId) {
            try recordInsert(.activity, uuid: uuid, projectId: projectId, parentUUID: taskUUID, fields: [
                ("actor", .text(actor)), ("kind", .text(kind)), ("message", .text(message))
            ])
        }
        return activityId
    }

    // MARK: - Documents

    private func linkedDocument(from r: SQLRow) -> LinkedDocument {
        LinkedDocument(id: r.int("id"), taskId: r.intOrNil("task_id"), projectId: r.intOrNil("project_id"),
                       path: r.string("path"), title: r.string("title"), createdAt: r.date("created_at"),
                       kind: DocumentKind(rawValue: r.string("kind")) ?? .note,
                       state: r.stringOrNil("state").flatMap(DocumentState.init(rawValue:)),
                       round: Int(r.int("round")), updatedAt: r.dateOrNil("updated_at"))
    }

    public func document(id: Int64) throws -> LinkedDocument? {
        try db.query("SELECT * FROM documents WHERE id = ?", [.integer(id)]).first.map(linkedDocument(from:))
    }

    /// The stored content snapshot for a document round, or nil if none.
    /// Snapshots are device-local: captured by submitForReview, never synced.
    public func roundContent(documentId: Int64, round: Int) throws -> String? {
        try db.query("SELECT content FROM document_rounds WHERE document_id = ? AND round = ?",
                     [.integer(documentId), .integer(Int64(round))]).first?.string("content")
    }

    /// Changes for a document's current round vs the previous round's
    /// snapshot, or `.none` when either snapshot is missing (round 1, or a
    /// document submitted before snapshots existed — spec decision 5).
    public func roundChanges(documentId: Int64) throws -> LineDiff.Changes {
        guard let doc = try document(id: documentId), doc.round > 1,
              let new = try roundContent(documentId: documentId, round: doc.round),
              let old = try roundContent(documentId: documentId, round: doc.round - 1)
        else { return .none }
        return LineDiff.changes(old: old, new: new)
    }

    @discardableResult
    public func attachDocument(taskId: Int64?, projectId: Int64?, path: String, title: String?,
                               kind: DocumentKind = .note) throws -> Int64 {
        guard !kind.isReviewable else {
            throw RepositoryError.invalidArgument(
                "kind \(kind.rawValue) must go through submitForReview, not attachDocument")
        }
        return try db.transaction {
            let expanded = (path as NSString).expandingTildeInPath
            let resolvedTitle = title ?? (expanded as NSString).lastPathComponent
            let uuid = UUID().uuidString
            try db.execute("""
                INSERT INTO documents (task_id, project_id, path, title, created_at, kind, round, updated_at, uuid)
                VALUES (?, ?, ?, ?, ?, ?, 1, ?, ?)
                """,
                [taskId.map { .integer($0) } ?? .null, projectId.map { .integer($0) } ?? .null,
                 .text(expanded), .text(resolvedTitle), .text(now()), .text(kind.rawValue), .text(now()), .text(uuid)])
            let docId = db.lastInsertRowId
            if let taskId {
                try logActivity(taskId: taskId, actor: "claude", kind: "note", message: "attached document \(resolvedTitle)")
            }
            // A plan is never approved, so attaching it is what announces
            // "ready to run" — the chip is a notification, not a gate (#53).
            if kind == .plan, let taskId {
                try setAttentionColumn(taskId: taskId, TaskAttention.readyToExecute.rawValue)
            }
            if let owningProject = try self.projectId(forDocument: docId),
               let parentUUID = try documentParentUUID(taskId: taskId, projectId: projectId) {
                try recordInsert(.document, uuid: uuid, projectId: owningProject, parentUUID: parentUUID, fields: [
                    ("title", .text(resolvedTitle)), ("kind", .text(kind.rawValue)), ("round", .integer(1))
                ])
            }
            return docId
        }
    }

    /// A document's parent is its task (if any), else its project.
    private func documentParentUUID(taskId: Int64?, projectId: Int64?) throws -> String? {
        if let taskId { return try entityUUID(.task, id: taskId) }
        if let projectId { return try entityUUID(.project, id: projectId) }
        return nil
    }

    /// Deletes a document row; its annotations cascade and its round snapshots
    /// are cleaned up. A document still awaiting a verdict is also what holds
    /// its task in `needs_review`, so discarding one clears that flag unless
    /// another proposal is still pending — otherwise the task keeps a
    /// "Needs review" chip pointing at a document that no longer exists.
    public func removeDocument(id: Int64, actor: String = "user") throws {
        try db.transaction {
            let doc = try document(id: id)
            if let uuid = try entityUUID(.document, id: id), let projectId = try self.projectId(forDocument: id) {
                try recordDelete(.document, uuid: uuid, projectId: projectId)
            }
            try db.execute("DELETE FROM documents WHERE id = ?", [.integer(id)])
            // document_rounds is a device-local snapshot table (no FK, no sync
            // op-log entry needed): clean it here so a reused rowid can't diff
            // against a dead document's stale snapshot.
            try db.execute("DELETE FROM document_rounds WHERE document_id = ?", [.integer(id)])
            guard let doc, doc.state == .needsReview, let taskId = doc.taskId else { return }
            try logActivity(taskId: taskId, actor: actor, kind: "review",
                            message: "discarded “\(doc.title)” without a verdict")
            let stillPending = try db.query(
                "SELECT 1 FROM documents WHERE task_id = ? AND state = 'needs_review' LIMIT 1",
                [.integer(taskId)])
            let attention = try db.query("SELECT attention FROM tasks WHERE id = ?",
                                         [.integer(taskId)]).first?.stringOrNil("attention")
            if stillPending.isEmpty, attention == TaskAttention.needsReview.rawValue {
                try setAttentionColumn(taskId: taskId, nil)
            }
        }
    }

    public func documents(projectId: Int64) throws -> [LinkedDocument] {
        try db.query("""
            SELECT d.* FROM documents d
            LEFT JOIN tasks t ON t.id = d.task_id
            WHERE d.project_id = ? OR t.project_id = ?
            ORDER BY d.id DESC
            """, [.integer(projectId), .integer(projectId)]).map(linkedDocument(from:))
    }

    // MARK: - Review

    private func setAttentionColumn(taskId: Int64, _ value: String?) throws {
        try db.execute("UPDATE tasks SET attention = ?, updated_at = ? WHERE id = ?",
                       [value.map { .text($0) } ?? .null, .text(now()), .integer(taskId)])
        if let uuid = try entityUUID(.task, id: taskId), let projectId = try projectId(forTask: taskId) {
            try recordUpdate(.task, uuid: uuid, projectId: projectId,
                             field: "attention", value: value.map { .text($0) } ?? .null)
        }
    }

    public func setAttention(taskId: Int64, attention: TaskAttention?, actor: String = "claude") throws {
        try db.transaction {
            try setAttentionColumn(taskId: taskId, attention?.rawValue)
            try logActivity(taskId: taskId, actor: actor, kind: "review",
                            message: attention.map { "set attention to \($0.displayName)" } ?? "cleared attention")
        }
    }

    /// Registers (or re-registers) a markdown file as a proposal awaiting
    /// the user's verdict. Resubmitting the same task+path bumps the round —
    /// including after a rejection, which revives the document so the reviewer
    /// keeps the rejection and its comments in the round history. Submitting a
    /// *different* path for the task supersedes any settled proposal it replaces.
    @discardableResult
    public func submitForReview(taskId: Int64, path: String, title: String? = nil,
                                kind: DocumentKind = .proposal, actor: String = "claude") throws -> Int64 {
        guard kind.isReviewable else {
            throw RepositoryError.invalidArgument("kind \(kind.rawValue) is not reviewable")
        }
        let expanded = (path as NSString).expandingTildeInPath
        let resolvedTitle = title ?? (expanded as NSString).lastPathComponent
        return try db.transaction {
            let existing = try db.query(
                "SELECT id, round, title FROM documents WHERE task_id = ? AND path = ? AND kind = ?",
                [.integer(taskId), .text(expanded), .text(kind.rawValue)]).first
            let docId: Int64
            if let existing {
                docId = existing.int("id")
                let newRound = existing.int("round") + 1
                try db.execute(
                    "UPDATE documents SET state = 'needs_review', round = ?, title = ?, updated_at = ? WHERE id = ?",
                    [.integer(newRound), title.map { .text($0) } ?? .text(existing.string("title")),
                     .text(now()), .integer(docId)])
                try logActivity(taskId: taskId, actor: actor, kind: "review",
                                message: "resubmitted “\(resolvedTitle)” for review (round \(newRound))")
                if let uuid = try entityUUID(.document, id: docId), let projectId = try projectId(forDocument: docId) {
                    try recordUpdate(.document, uuid: uuid, projectId: projectId, field: "state", value: .text("needs_review"))
                    try recordUpdate(.document, uuid: uuid, projectId: projectId, field: "round", value: .integer(newRound))
                    if let providedTitle = title {
                        try recordUpdate(.document, uuid: uuid, projectId: projectId, field: "title", value: .text(providedTitle))
                    }
                }
            } else {
                let uuid = UUID().uuidString
                try db.execute("""
                    INSERT INTO documents (task_id, project_id, path, title, created_at, kind, state, round, updated_at, uuid)
                    VALUES (?, NULL, ?, ?, ?, ?, 'needs_review', 1, ?, ?)
                    """,
                    [.integer(taskId), .text(expanded), .text(resolvedTitle), .text(now()),
                     .text(kind.rawValue), .text(now()), .text(uuid)])
                docId = db.lastInsertRowId
                try logActivity(taskId: taskId, actor: actor, kind: "review",
                                message: "submitted “\(resolvedTitle)” for review")
                if let projectId = try projectId(forDocument: docId), let taskUUID = try entityUUID(.task, id: taskId) {
                    try recordInsert(.document, uuid: uuid, projectId: projectId, parentUUID: taskUUID, fields: [
                        ("title", .text(resolvedTitle)), ("kind", .text(kind.rawValue)),
                        ("state", .text("needs_review")), ("round", .integer(1))
                    ])
                }
            }
            // Snapshot this round's content for cross-round diff (#29).
            // Device-local: never recorded as an op. Best-effort — an
            // unreadable file just means no diff for that round.
            if let content = try? String(contentsOfFile: expanded, encoding: .utf8),
               let round = try document(id: docId)?.round {
                try db.execute("""
                    INSERT INTO document_rounds (document_id, round, content, created_at)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(document_id, round) DO UPDATE SET
                        content = excluded.content, created_at = excluded.created_at
                    """, [.integer(docId), .integer(Int64(round)), .text(content), .text(now())])
            }
            // Supersede only settled proposals of the SAME kind at other paths, so an
            // approved spec is untouched when a plan is submitted for the same task.
            let supersededDocs = try db.query("""
                SELECT uuid FROM documents
                WHERE task_id = ? AND kind = ? AND path != ? AND state IN ('approved', 'rejected')
                """, [.integer(taskId), .text(kind.rawValue), .text(expanded)])
            try db.execute("""
                UPDATE documents SET state = 'superseded', updated_at = ?
                WHERE task_id = ? AND kind = ? AND path != ?
                  AND state IN ('approved', 'rejected')
                """,
                [.text(now()), .integer(taskId), .text(kind.rawValue), .text(expanded)])
            if let ownerProject = try projectId(forTask: taskId) {
                for supRow in supersededDocs {
                    try recordUpdate(.document, uuid: supRow.string("uuid"), projectId: ownerProject,
                                     field: "state", value: .text("superseded"))
                }
            }
            try setAttentionColumn(taskId: taskId, TaskAttention.needsReview.rawValue)
            return docId
        }
    }

    private func setDocumentState(_ state: DocumentState, id: Int64) throws {
        try db.execute("UPDATE documents SET state = ?, updated_at = ? WHERE id = ?",
                       [.text(state.rawValue), .text(now()), .integer(id)])
        if let uuid = try entityUUID(.document, id: id), let projectId = try projectId(forDocument: id) {
            try recordUpdate(.document, uuid: uuid, projectId: projectId, field: "state", value: .text(state.rawValue))
        }
    }

    // MARK: Annotations

    /// Comments persist immediately (crash-safe) as `open`; the verdict is
    /// what makes them actionable for Claude.
    @discardableResult
    public func addAnnotation(documentId: Int64, quote: String, prefix: String = "",
                              suffix: String = "", comment: String,
                              author: String = "user") throws -> Int64 {
        guard let doc = try document(id: documentId) else {
            throw RepositoryError.notFound("document \(documentId)")
        }
        return try db.transaction {
            let uuid = UUID().uuidString
            try db.execute("""
                INSERT INTO annotations (document_id, round, quote, prefix, suffix, comment, author, created_at, uuid)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [.integer(documentId), .integer(Int64(doc.round)), .text(quote), .text(prefix),
                 .text(suffix), .text(comment), .text(author), .text(now()), .text(uuid)])
            let annId = db.lastInsertRowId
            if let projectId = try projectId(forDocument: documentId), let docUUID = try entityUUID(.document, id: documentId) {
                try recordInsert(.annotation, uuid: uuid, projectId: projectId, parentUUID: docUUID, fields: [
                    ("round", .integer(Int64(doc.round))), ("quote", .text(quote)),
                    ("prefix", .text(prefix)), ("suffix", .text(suffix)),
                    ("comment", .text(comment)), ("author", .text(author)), ("state", .text("open"))
                ])
            }
            return annId
        }
    }

    public func updateAnnotation(id: Int64, comment: String) throws {
        try db.transaction {
            guard try db.query("SELECT id FROM annotations WHERE id = ?", [.integer(id)]).first != nil else {
                throw RepositoryError.notFound("annotation \(id)")
            }
            try db.execute("UPDATE annotations SET comment = ? WHERE id = ?", [.text(comment), .integer(id)])
            if let uuid = try entityUUID(.annotation, id: id), let projectId = try projectId(forAnnotation: id) {
                try recordUpdate(.annotation, uuid: uuid, projectId: projectId, field: "comment", value: .text(comment))
            }
        }
    }

    public func deleteAnnotation(id: Int64) throws {
        try db.transaction {
            guard try db.query("SELECT id FROM annotations WHERE id = ?", [.integer(id)]).first != nil else {
                throw RepositoryError.notFound("annotation \(id)")
            }
            if let uuid = try entityUUID(.annotation, id: id), let projectId = try projectId(forAnnotation: id) {
                try recordDelete(.annotation, uuid: uuid, projectId: projectId)
            }
            try db.execute("DELETE FROM annotations WHERE id = ?", [.integer(id)])
        }
    }

    public func annotations(documentId: Int64) throws -> [Annotation] {
        try db.query("SELECT * FROM annotations WHERE document_id = ? ORDER BY round, id",
                     [.integer(documentId)]).map {
            Annotation(id: $0.int("id"), documentId: $0.int("document_id"),
                       round: Int($0.int("round")), quote: $0.string("quote"),
                       prefix: $0.string("prefix"), suffix: $0.string("suffix"),
                       comment: $0.string("comment"), author: $0.string("author"),
                       state: AnnotationState(rawValue: $0.string("state")) ?? .open,
                       reply: $0.stringOrNil("reply"), createdAt: $0.date("created_at"),
                       resolvedAt: $0.dateOrNil("resolved_at"))
        }
    }

    /// Count of annotations that are actionable *right now*: open comments
    /// stamped with the document's current round. Mirrors the Review Center's
    /// `currentComments` (`ReviewCenterView.swift`) so the MCP's
    /// `open_annotations` scalar and the app's actionable set never disagree.
    /// Prior-round opens — left behind when a proposal is resubmitted without
    /// resolving every comment — are excluded: they are history, not work.
    public func openAnnotationCount(documentId: Int64) throws -> Int {
        guard let doc = try document(id: documentId) else {
            throw RepositoryError.notFound("document \(documentId)")
        }
        return try annotations(documentId: documentId)
            .filter { $0.round == doc.round && $0.state == .open }
            .count
    }

    public func resolveAnnotation(id: Int64, reply: String, actor: String = "claude") throws {
        guard let row = try db.query("SELECT document_id FROM annotations WHERE id = ?",
                                     [.integer(id)]).first else {
            throw RepositoryError.notFound("annotation \(id)")
        }
        let documentId = row.int("document_id")
        try db.transaction {
            try db.execute("UPDATE annotations SET state = 'addressed', reply = ?, resolved_at = ? WHERE id = ?",
                           [.text(reply), .text(now()), .integer(id)])
            if let doc = try document(id: documentId), let taskId = doc.taskId {
                try logActivity(taskId: taskId, actor: actor, kind: "review",
                                message: "addressed a review comment on “\(doc.title)”")
            }
            if let uuid = try entityUUID(.annotation, id: id), let projectId = try projectId(forAnnotation: id) {
                try recordUpdate(.annotation, uuid: uuid, projectId: projectId, field: "state", value: .text("addressed"))
                try recordUpdate(.annotation, uuid: uuid, projectId: projectId, field: "reply", value: .text(reply))
            }
        }
    }

    // MARK: Verdicts

    public enum ReviewVerdict: String, Sendable {
        case approve
        case requestChanges = "request_changes"
        case reject
    }

    /// Single transaction per spec: a crash can never leave
    /// doc-approved-but-task-unflagged states.
    public func applyVerdict(_ verdict: ReviewVerdict, documentId: Int64, actor: String = "user") throws {
        guard let doc = try document(id: documentId) else {
            throw RepositoryError.notFound("document \(documentId)")
        }
        guard doc.kind.isReviewable else {
            throw RepositoryError.invalidArgument(
                "cannot apply a verdict to a \(doc.kind.rawValue) document")
        }
        guard doc.state == .needsReview else {
            throw RepositoryError.invalidArgument(
                "cannot apply a verdict; document state is \(doc.state?.rawValue ?? "none")")
        }
        guard let taskId = doc.taskId, let task = try getTask(id: taskId)?.task else {
            throw RepositoryError.notFound("task for document \(documentId)")
        }
        try db.transaction {
            switch verdict {
            case .approve:
                try setDocumentState(.approved, id: documentId)
                try setAttentionColumn(taskId: taskId, TaskAttention.readyToExecute.rawValue)
                try logActivity(taskId: taskId, actor: actor, kind: "review",
                                message: "approved “\(doc.title)” — ready to execute")
            case .requestChanges:
                try setDocumentState(.changesRequested, id: documentId)
                try setAttentionColumn(taskId: taskId, TaskAttention.changesRequested.rawValue)
                try logActivity(taskId: taskId, actor: actor, kind: "review",
                                message: "requested changes on “\(doc.title)” (round \(doc.round))")
            case .reject:
                try setDocumentState(.rejected, id: documentId)
                try setAttentionColumn(taskId: taskId, nil)
                if task.status != .todo {
                    try db.execute("UPDATE tasks SET status = 'todo', updated_at = ? WHERE id = ?",
                                   [.text(now()), .integer(taskId)])
                    if let uuid = try entityUUID(.task, id: taskId), let projectId = try projectId(forTask: taskId) {
                        try recordUpdate(.task, uuid: uuid, projectId: projectId, field: "status", value: .text("todo"))
                    }
                    try logActivity(taskId: taskId, actor: actor, kind: "status",
                                    message: "moved from \(task.status.displayName) to \(TaskStatus.todo.displayName)")
                }
                try logActivity(taskId: taskId, actor: actor, kind: "review",
                                message: "rejected “\(doc.title)”")
            }
        }
    }

    // MARK: Queue

    public struct ReviewQueueItem: Identifiable, Sendable {
        public let document: LinkedDocument
        public let taskId: Int64
        public let taskTitle: String
        public let projectId: Int64
        public let projectName: String
        public var id: Int64 { document.id }
    }

    /// Documents awaiting a verdict, newest activity first.
    public func reviewQueue() throws -> [ReviewQueueItem] {
        try db.query("""
            SELECT d.*, t.title AS task_title, p.id AS p_id, p.name AS project_name
            FROM documents d
            JOIN tasks t ON t.id = d.task_id
            JOIN projects p ON p.id = t.project_id
            WHERE d.kind IN ('proposal', 'brief', 'spec') AND d.state = 'needs_review'
            ORDER BY COALESCE(d.updated_at, d.created_at) DESC, d.id DESC
            """).map { r in
            ReviewQueueItem(document: linkedDocument(from: r), taskId: r.int("task_id"),
                            taskTitle: r.string("task_title"), projectId: r.int("p_id"),
                            projectName: r.string("project_name"))
        }
    }

    /// One review row for an arbitrary document, whatever its kind or state —
    /// what "Open in Review" needs for a document that is not in the queue.
    public func reviewItem(documentId: Int64) throws -> ReviewQueueItem? {
        try db.query("""
            SELECT d.*, t.title AS task_title, p.id AS p_id, p.name AS project_name
            FROM documents d
            JOIN tasks t ON t.id = d.task_id
            JOIN projects p ON p.id = t.project_id
            WHERE d.id = ?
            """, [.integer(documentId)]).first.map { r in
            ReviewQueueItem(document: linkedDocument(from: r), taskId: r.int("task_id"),
                            taskTitle: r.string("task_title"), projectId: r.int("p_id"),
                            projectName: r.string("project_name"))
        }
    }

    // MARK: - Launch

    public func projectLaunchSettings(_ projectId: Int64) throws -> ProjectLaunchSettings {
        guard let row = try db.query("""
            SELECT id, name, repo_path, permission_preset, use_worktree
            FROM projects WHERE id = ?
            """, [.integer(projectId)]).first else {
            throw RepositoryError.notFound("project \(projectId)")
        }
        var briefPrompt = LaunchTemplates.defaultBriefPrompt
        var specPrompt = LaunchTemplates.defaultSpecPrompt
        var planPrompt = LaunchTemplates.defaultPlanPrompt
        var discussPrompt = LaunchTemplates.defaultDiscussPrompt
        var roundTablePrompt = LaunchTemplates.defaultRoundTablePrompt
        for t in try db.query("SELECT doc_kind, command FROM launch_templates WHERE project_id = ?",
                              [.integer(projectId)]) {
            switch t.string("doc_kind") {
            case "brief": briefPrompt = t.string("command")
            case "spec": specPrompt = t.string("command")
            case "plan": planPrompt = t.string("command")
            case Self.discussTemplateKey: discussPrompt = t.string("command")
            case Self.roundTableTemplateKey: roundTablePrompt = t.string("command")
            default: break
            }
        }
        return ProjectLaunchSettings(
            projectId: projectId,
            projectName: row.string("name"),
            repoPath: row.stringOrNil("repo_path").flatMap { $0.isEmpty ? nil : $0 },
            permissionPreset: PermissionPreset(rawValue: row.string("permission_preset")) ?? .acceptEdits,
            useWorktree: row.bool("use_worktree"),
            briefPrompt: briefPrompt,
            specPrompt: specPrompt,
            planPrompt: planPrompt,
            discussPrompt: discussPrompt,
            roundTablePrompt: roundTablePrompt)
    }

    /// `launch_templates.doc_kind` for the document-free discussion prompt.
    /// Not a `DocumentKind` — the column is plain TEXT and a discussion has no
    /// document, so it gets its own key rather than a fake document kind.
    static let discussTemplateKey = "discuss"

    /// `launch_templates.doc_kind` for the round-table session prompt. Like
    /// `discussTemplateKey`, not a `DocumentKind` — the session has no document.
    static let roundTableTemplateKey = "round_table"

    public func setProjectLaunchSettings(_ s: ProjectLaunchSettings) throws {
        try db.transaction {
            try db.execute("""
                UPDATE projects SET repo_path = ?, permission_preset = ?, use_worktree = ?, updated_at = ?
                WHERE id = ?
                """,
                [s.repoPath.map { .text($0) } ?? .null, .text(s.permissionPreset.rawValue),
                 .integer(s.useWorktree ? 1 : 0), .text(now()), .integer(s.projectId)])
            try upsertLaunchTemplate(projectId: s.projectId, key: DocumentKind.brief.rawValue,
                                     prompt: s.briefPrompt, default: LaunchTemplates.defaultBriefPrompt)
            try upsertLaunchTemplate(projectId: s.projectId, key: DocumentKind.spec.rawValue,
                                     prompt: s.specPrompt, default: LaunchTemplates.defaultSpecPrompt)
            try upsertLaunchTemplate(projectId: s.projectId, key: DocumentKind.plan.rawValue,
                                     prompt: s.planPrompt, default: LaunchTemplates.defaultPlanPrompt)
            try upsertLaunchTemplate(projectId: s.projectId, key: Self.discussTemplateKey,
                                     prompt: s.discussPrompt, default: LaunchTemplates.defaultDiscussPrompt)
            try upsertLaunchTemplate(projectId: s.projectId, key: Self.roundTableTemplateKey,
                                     prompt: s.roundTablePrompt,
                                     default: LaunchTemplates.defaultRoundTablePrompt)
        }
    }

    /// A row exists only when a template differs from its built-in default;
    /// resetting to the default removes the row.
    private func upsertLaunchTemplate(projectId: Int64, key: String,
                                      prompt: String, default def: String) throws {
        if prompt == def {
            try db.execute("DELETE FROM launch_templates WHERE project_id = ? AND doc_kind = ?",
                           [.integer(projectId), .text(key)])
        } else {
            try db.execute("""
                INSERT INTO launch_templates (project_id, doc_kind, command) VALUES (?, ?, ?)
                ON CONFLICT(project_id, doc_kind) DO UPDATE SET command = excluded.command
                """, [.integer(projectId), .text(key), .text(prompt)])
        }
    }

    public func projectIdsWithRepoPath() throws -> Set<Int64> {
        Set(try db.query("SELECT id FROM projects WHERE repo_path IS NOT NULL AND repo_path != ''")
            .map { $0.int("id") })
    }

    /// The document a Launch would run: the newest plan (any state), else the
    /// newest approved brief or spec. Renamed from `latestApprovedDocument` —
    /// plans are never approved, so the old name would be a lie.
    public func latestLaunchableDocument(taskId: Int64) throws -> LinkedDocument? {
        try db.query("""
            SELECT * FROM documents
            WHERE task_id = ? AND \(Self.launchablePredicate)
            ORDER BY COALESCE(updated_at, created_at) DESC, id DESC LIMIT 1
            """, [.integer(taskId)]).first.map(linkedDocument(from:))
    }

    /// Records that a Claude Code session was launched: attention → executing,
    /// plus an activity row. `TaskAttention.executing` finally gains a writer.
    public func recordLaunch(taskId: Int64, purpose: LaunchPurpose, actor: String = "user") throws {
        try db.transaction {
            try setAttentionColumn(taskId: taskId, TaskAttention.executing.rawValue)
            try logActivity(taskId: taskId, actor: actor, kind: "launch",
                            message: "launched a Claude Code \(purpose.displayName) session")
        }
    }

    // MARK: - Import

    /// A free project name: `desired`, else "desired (imported)", "desired (imported 2)", …
    /// Import never merges into an existing project, so a collision becomes a new,
    /// visibly-named project rather than a silent overwrite.
    public func availableProjectName(_ desired: String) throws -> String {
        func isTaken(_ name: String) throws -> Bool {
            try db.query("SELECT 1 FROM projects WHERE name = ? COLLATE NOCASE LIMIT 1",
                         [.text(name)]).isEmpty == false
        }
        guard try isTaken(desired) else { return desired }
        let first = "\(desired) (imported)"
        guard try isTaken(first) else { return first }
        var suffix = 2
        while true {
            let candidate = "\(desired) (imported \(suffix))"
            if try !isTaken(candidate) { return candidate }
            suffix += 1
        }
    }

    /// Inserts a whole exported project, preserving timestamps, sort order and
    /// activity history verbatim — unlike `createTask`, which stamps its own
    /// `created_at` and logs a synthetic "created" entry.
    ///
    /// `documentPathResolver` decides where each document should point (a live file
    /// or a restored copy); returning nil skips that document.
    ///
    /// Runs in one transaction: a failure part-way leaves the board untouched.
    @discardableResult
    public func insertImportedProject(_ project: ExportedProject,
                                      name: String,
                                      documentPathResolver: (ExportedDocument) -> String?) throws -> Int64 {
        try db.transaction {
            try db.execute("""
                INSERT INTO projects (name, color, archived, created_at, updated_at, uuid)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                [.text(name), .text(project.color), .integer(project.archived ? 1 : 0),
                 .text(project.createdAt), .text(project.updatedAt), .text(UUID().uuidString)])
            let projectId = db.lastInsertRowId

            for document in project.documents {
                try insertImportedDocument(document, taskId: nil, projectId: projectId,
                                           resolver: documentPathResolver)
            }

            for task in project.tasks {
                try db.execute("""
                    INSERT INTO tasks (project_id, title, details, status, priority, due_date,
                                       sort_order, created_at, updated_at, uuid)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    [.integer(projectId), .text(task.title), .text(task.details),
                     .text(task.status), .text(task.priority),
                     task.dueDate.map { .text($0) } ?? .null,
                     .real(task.sortOrder), .text(task.createdAt), .text(task.updatedAt),
                     .text(UUID().uuidString)])
                let taskId = db.lastInsertRowId

                // addLabel opens no transaction of its own, and already merges by
                // name while keeping an existing label's colour — exactly what we want.
                for label in task.labels {
                    try addLabel(taskId: taskId, name: label.name, color: label.color)
                }

                for subtask in task.subtasks {
                    try db.execute("""
                        INSERT INTO subtasks (task_id, title, done, sort_order, uuid) VALUES (?, ?, ?, ?, ?)
                        """,
                        [.integer(taskId), .text(subtask.title),
                         .integer(subtask.done ? 1 : 0), .real(subtask.sortOrder), .text(UUID().uuidString)])
                }

                for entry in task.activity {
                    try db.execute("""
                        INSERT INTO activity (task_id, actor, kind, message, created_at, uuid)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """,
                        [.integer(taskId), .text(entry.actor), .text(entry.kind),
                         .text(entry.message), .text(entry.createdAt), .text(UUID().uuidString)])
                }

                for document in task.documents {
                    try insertImportedDocument(document, taskId: taskId, projectId: nil,
                                               resolver: documentPathResolver)
                }
            }

            return projectId
        }
    }

    /// Raw document insert. Unlike `attachDocument` it logs no activity — imported
    /// history comes from the bundle, not from the act of importing.
    private func insertImportedDocument(_ document: ExportedDocument,
                                        taskId: Int64?,
                                        projectId: Int64?,
                                        resolver: (ExportedDocument) -> String?) throws {
        guard let path = resolver(document) else { return }
        try db.execute("""
            INSERT INTO documents (task_id, project_id, path, title, created_at, uuid) VALUES (?, ?, ?, ?, ?, ?)
            """,
            [taskId.map { .integer($0) } ?? .null,
             projectId.map { .integer($0) } ?? .null,
             .text(path), .text(document.title), .text(now()), .text(UUID().uuidString)])
    }

    // MARK: - Stats

    public struct DayCount: Identifiable, Sendable {
        public var id: String { day }
        public let day: String
        public let count: Int
    }

    /// Tasks moved to Done per day over the trailing `days` window,
    /// derived from activity-log status entries.
    public func completionsByDay(days: Int = 14) throws -> [DayCount] {
        let rows = try db.query("""
            SELECT substr(created_at, 1, 10) AS day, COUNT(DISTINCT task_id) AS c
            FROM activity
            WHERE kind = 'status' AND message LIKE '%to Done'
              AND created_at >= datetime('now', ?)
            GROUP BY day ORDER BY day
            """, [.text("-\(days) days")])
        return rows.map { DayCount(day: $0.string("day"), count: Int($0.int("c"))) }
    }

    public struct StatusCount: Sendable {
        public let status: TaskStatus
        public let count: Int
    }

    public func countsByStatus(projectId: Int64? = nil) throws -> [StatusCount] {
        let filter = projectId != nil ? "WHERE project_id = ?" : ""
        let bindings: [SQLValue] = projectId.map { [.integer($0)] } ?? []
        let rows = try db.query("SELECT status, COUNT(*) AS c FROM tasks \(filter) GROUP BY status", bindings)
        return rows.compactMap { r in
            TaskStatus(rawValue: r.string("status")).map { StatusCount(status: $0, count: Int(r.int("c"))) }
        }
    }

    // MARK: - Sync recording

    /// True when the entity's owning project has sync turned on. `nil` projectId
    /// (a project row itself, resolved by the caller) is handled at call sites.
    func projectIsSynced(_ projectId: Int64) throws -> Bool {
        try db.query("SELECT synced FROM projects WHERE id = ?", [.integer(projectId)])
            .first?.bool("synced") ?? false
    }

    /// Resolves the owning project for a task, so subtask/label ops (which
    /// only carry a task id) can be recorded under the right project.
    func projectId(forTask taskId: Int64) throws -> Int64? {
        try db.query("SELECT project_id FROM tasks WHERE id = ?", [.integer(taskId)]).first?.intOrNil("project_id")
    }

    /// Documents belong to a project directly (`project_id`) or through a task (`task_id`).
    func projectId(forDocument documentId: Int64) throws -> Int64? {
        guard let row = try db.query("SELECT task_id, project_id FROM documents WHERE id = ?",
                                     [.integer(documentId)]).first else { return nil }
        if let direct = row.intOrNil("project_id") { return direct }
        if let taskId = row.intOrNil("task_id") { return try projectId(forTask: taskId) }
        return nil
    }

    func projectId(forAnnotation annotationId: Int64) throws -> Int64? {
        guard let docId = try db.query("SELECT document_id FROM annotations WHERE id = ?",
                                       [.integer(annotationId)]).first?.int("document_id") else { return nil }
        return try projectId(forDocument: docId)
    }

    func entityUUID(_ entity: SyncEntity, id: Int64) throws -> String? {
        let table: String
        switch entity {
        case .project: table = "projects"
        case .task: table = "tasks"
        case .subtask: table = "subtasks"
        case .label: table = "labels"
        case .document: table = "documents"
        case .annotation: table = "annotations"
        case .activity: table = "activity"
        case .taskLabel: return nil // derived composite; callers build it directly
        }
        return try db.query("SELECT uuid FROM \(table) WHERE id = ?", [.integer(id)]).first?.stringOrNil("uuid")
    }

    /// Appends one op and advances the entity/field stamp. Transaction-free:
    /// the CALLER already holds an open `db.transaction`.
    private func appendOp(entity: SyncEntity, uuid: String, kind: OpKind,
                          field: String?, value: SQLValue, parentUUID: String?,
                          stamp: HLC? = nil) throws {
        let state = try syncState()
        let hlc = stamp ?? state.clock.now()
        let valueText: String?
        switch value {
        case .text(let s): valueText = s
        case .integer(let i): valueText = String(i)
        case .real(let d): valueText = String(d)
        case .null: valueText = nil
        }
        try db.execute("""
            INSERT INTO ops (entity, entity_uuid, kind, field, value, parent_uuid, device_id, hlc, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [.text(entity.rawValue), .text(uuid), .text(kind.rawValue),
             field.map { .text($0) } ?? .null, valueText.map { .text($0) } ?? .null,
             parentUUID.map { .text($0) } ?? .null,
             .text(state.deviceId), .text(hlc.description), .text(now())])
        if let field {
            try db.execute("""
                INSERT INTO field_stamps (entity_uuid, field, hlc) VALUES (?, ?, ?)
                ON CONFLICT(entity_uuid, field) DO UPDATE SET hlc = excluded.hlc
                """, [.text(uuid), .text(field), .text(hlc.description)])
        }
    }

    /// Records an insert plus one update per field. `projectId` is the owning
    /// project; nothing is recorded unless it is synced.
    func recordInsert(_ entity: SyncEntity, uuid: String, projectId: Int64?,
                      parentUUID: String?, fields: [(String, SQLValue)]) throws {
        guard let projectId, try projectIsSynced(projectId) else { return }
        try appendOp(entity: entity, uuid: uuid, kind: .insert, field: nil, value: .null, parentUUID: parentUUID)
        for (field, value) in fields {
            try appendOp(entity: entity, uuid: uuid, kind: .update, field: field, value: value, parentUUID: nil)
        }
    }

    func recordUpdate(_ entity: SyncEntity, uuid: String, projectId: Int64?,
                      field: String, value: SQLValue) throws {
        guard let projectId, try projectIsSynced(projectId) else { return }
        try appendOp(entity: entity, uuid: uuid, kind: .update, field: field, value: value, parentUUID: nil)
    }

    func recordDelete(_ entity: SyncEntity, uuid: String, projectId: Int64?) throws {
        guard let projectId, try projectIsSynced(projectId) else { return }
        let hlc = try syncState().clock.now()
        try appendOp(entity: entity, uuid: uuid, kind: .delete, field: nil, value: .null, parentUUID: nil, stamp: hlc)
        try db.execute("""
            INSERT INTO tombstones (entity_uuid, entity, hlc) VALUES (?, ?, ?)
            ON CONFLICT(entity_uuid) DO UPDATE SET hlc = excluded.hlc
            """, [.text(uuid), .text(entity.rawValue), .text(hlc.description)])
    }

    // MARK: - Sync engine support

    public func adoptedProjectUUIDs() throws -> Set<String> {
        Set(try db.query("SELECT uuid FROM projects WHERE synced = 1").compactMap { $0.stringOrNil("uuid") })
    }

    /// Synced documents whose file should be (re)hashed on the next publish.
    public func syncedDocumentsNeedingHash() throws -> [(id: Int64, uuid: String, path: String, currentHash: String?)] {
        let rows = try db.query("""
            SELECT d.id, d.uuid, d.path, d.content_hash FROM documents d
            LEFT JOIN tasks t ON t.id = d.task_id
            LEFT JOIN projects pp ON pp.id = d.project_id
            LEFT JOIN projects pt ON pt.id = t.project_id
            WHERE COALESCE(pp.synced, pt.synced, 0) = 1
            """)
        return rows.map { ($0.int("id"), $0.string("uuid"), $0.string("path"), $0.stringOrNil("content_hash")) }
    }

    /// Records a content_hash change (an op) and stores it.
    public func setDocumentContentHash(id: Int64, hash: String) throws {
        try db.transaction {
            try db.execute("UPDATE documents SET content_hash = ?, updated_at = ? WHERE id = ?",
                           [.text(hash), .text(now()), .integer(id)])
            if let uuid = try entityUUID(.document, id: id), let projectId = try projectId(forDocument: id) {
                try recordUpdate(.document, uuid: uuid, projectId: projectId, field: "content_hash", value: .text(hash))
            }
        }
    }

    public func documentLocalPath(uuid: String) throws -> String? {
        try db.query("SELECT path FROM documents WHERE uuid = ?", [.text(uuid)]).first.flatMap {
            let p = $0.string("path"); return p.isEmpty ? nil : p
        }
    }

    /// Device-local: never recorded as an op.
    public func setDocumentPath(uuid: String, path: String) throws {
        try db.execute("UPDATE documents SET path = ? WHERE uuid = ?", [.text(path), .text(uuid)])
    }

    /// A synced document's target content hash (from an incoming op), keyed by uuid.
    public func documentContentHash(uuid: String) throws -> String? {
        try db.query("SELECT content_hash FROM documents WHERE uuid = ?", [.text(uuid)]).first?.stringOrNil("content_hash")
    }

    public func projectUUIDForDocument(uuid: String) throws -> String? {
        try db.query("""
            SELECT COALESCE(pp.uuid, pt.uuid) AS u FROM documents d
            LEFT JOIN projects pp ON pp.id = d.project_id
            LEFT JOIN tasks t ON t.id = d.task_id
            LEFT JOIN projects pt ON pt.id = t.project_id WHERE d.uuid = ?
            """, [.text(uuid)]).first?.stringOrNil("u")
    }

    /// Creates (or re-marks) a local project shell for a remote project so replay
    /// can fill it. Idempotent: adopting twice keeps the one row.
    @discardableResult
    public func adoptProject(remoteUUID: String, name: String) throws -> Int64 {
        try db.transaction {
            let id: Int64
            if let existing = try db.query("SELECT id FROM projects WHERE uuid = ?", [.text(remoteUUID)]).first {
                id = existing.int("id")
                try db.execute("UPDATE projects SET synced = 1 WHERE id = ?", [.integer(id)])
            } else {
                try db.execute("""
                    INSERT INTO projects (name, color, created_at, updated_at, uuid, synced)
                    VALUES (?, '#5E6AD2', ?, ?, ?, 1)
                    """, [.text(name), .text(now()), .text(now()), .text(remoteUUID)])
                id = db.lastInsertRowId
            }
            // Re-fetch all remote history on the next sync. Ops for this project may
            // have already been fetched and skipped (project not yet adopted),
            // advancing the cursors past them. Replay is idempotent, so resetting
            // remote cursors to 0 safely re-applies everything, now including this project.
            try db.execute("UPDATE sync_devices SET cursor = 0 WHERE is_self = 0")
            return id
        }
    }

    private func selfDeviceRow() throws -> SQLRow? {
        try db.query("SELECT * FROM sync_devices WHERE is_self = 1 LIMIT 1").first
    }

    public func selfPublishCursor() throws -> Int64 {
        try selfDeviceRow()?.int("cursor") ?? 0
    }

    public func setSelfPublishCursor(_ opId: Int64) throws {
        try db.execute("UPDATE sync_devices SET cursor = ? WHERE is_self = 1", [.integer(opId)])
    }

    public func remoteCursors() throws -> [String: Int] {
        var out: [String: Int] = [:]
        for r in try db.query("SELECT device_id, cursor FROM sync_devices WHERE is_self = 0") {
            out[r.string("device_id")] = Int(r.int("cursor"))
        }
        return out
    }

    public func setRemoteCursors(_ cursors: [String: Int]) throws {
        for (device, cursor) in cursors {
            try db.execute("UPDATE sync_devices SET cursor = ? WHERE device_id = ? AND is_self = 0",
                           [.integer(Int64(cursor)), .text(device)])
        }
    }

    /// Zeroes every sync cursor (self publish cursor + all remote cursors) so a
    /// newly-selected transport target is seeded from the full local op log and
    /// re-reads every remote batch. Safe because replay is idempotent.
    public func resetSyncCursors() throws {
        try db.execute("UPDATE sync_devices SET cursor = 0")
    }

    public func upsertRemoteDevices(_ devices: [SyncDevice]) throws {
        let selfId = try syncState().deviceId
        for device in devices where device.deviceId != selfId {
            try db.execute("""
                INSERT INTO sync_devices (device_id, name, is_self, cursor) VALUES (?, ?, 0, 0)
                ON CONFLICT(device_id) DO UPDATE SET name = excluded.name
                """, [.text(device.deviceId), .text(device.name)])
        }
    }

    public func opRow(_ r: SQLRow) -> Op {
        Op(entity: SyncEntity(rawValue: r.string("entity")) ?? .task,
           entityUUID: r.string("entity_uuid"),
           kind: OpKind(rawValue: r.string("kind")) ?? .update,
           field: r.stringOrNil("field"), value: r.stringOrNil("value"),
           parentUUID: r.stringOrNil("parent_uuid"), deviceId: r.string("device_id"),
           hlc: r.string("hlc"), createdAt: r.string("created_at"))
    }

    public func localOps(sinceSelfCursor cursor: Int64) throws -> (ops: [Op], maxId: Int64) {
        let deviceId = try syncState().deviceId
        let rows = try db.query("SELECT * FROM ops WHERE device_id = ? AND id > ? ORDER BY id",
                                [.text(deviceId), .integer(cursor)])
        let maxId = rows.last?.int("id") ?? cursor
        return (rows.map(opRow), maxId)
    }
}
