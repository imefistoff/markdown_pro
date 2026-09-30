import Foundation
import SQLite3

/// The three fixed databases the app can point at. Prod is the original
/// database; Dev and Test are independent scratch boards that start empty.
public enum AppEnvironment: String, CaseIterable, Sendable {
    case prod, dev, test
}

public enum DatabaseError: Error, Equatable, CustomStringConvertible {
    /// The file was migrated by a newer build. Opening it here could write rows
    /// the newer schema forbids, so nothing is written at all.
    case newerSchema(found: Int, supported: Int)

    public var description: String {
        switch self {
        case let .newerSchema(found, supported):
            "This database was written by a newer MarkdownPro (schema \(found); this build knows \(supported)). Update the app."
        }
    }
}

/// Opens the shared database and applies schema migrations.
/// Both the app and the MCP server go through this type, so either
/// one can safely be launched first.
public enum Database {
    /// Resolution order: MARKDOWNPRO_DB env var, then the active-environment
    /// pointer file, then the flavor's default environment.
    public static func defaultPath() -> String {
        resolvedPath(envOverride: ProcessInfo.processInfo.environment["MARKDOWNPRO_DB"],
                     supportDir: nil,
                     flavor: .current)
    }

    /// Testable core of `defaultPath()`: explicit override first, then the
    /// pointer, then the flavor's default. Injectable so tests use a scratch directory and
    /// a synthetic override without mutating the process environment.
    static func resolvedPath(envOverride: String?, supportDir: URL?, flavor: AppFlavor) -> String {
        if let override = envOverride, !override.isEmpty {
            return (override as NSString).expandingTildeInPath
        }
        let env = activeEnvironment(supportDir: supportDir, flavor: flavor)
        return supportDirectory(supportDir, flavor: flavor).appendingPathComponent(dbFileName(for: env)).path
    }

    public static func open(path: String? = nil) throws -> SQLiteConnection {
        let resolved = path ?? defaultPath()
        let parent = (resolved as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        try refuseNewerSchema(atPath: resolved)
        let connection = try SQLiteConnection(path: resolved)
        try migrate(connection)
        return connection
    }

    /// Runs before `SQLiteConnection.init`, whose WAL pragma rewrites the header
    /// of a rollback-journal file. A missing or unreadable file passes; `migrate`
    /// repeats the check on the real connection.
    private static func refuseNewerSchema(atPath path: String) throws {
        guard FileManager.default.fileExists(atPath: path) else { return }
        var probe: OpaquePointer?
        defer { sqlite3_close(probe) }
        guard sqlite3_open_v2(path, &probe, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(probe, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW else { return }
        let found = Int(sqlite3_column_int64(statement, 0))
        guard found <= schemaVersion else {
            throw DatabaseError.newerSchema(found: found, supported: schemaVersion)
        }
    }

    static let pointerFileName = "active-environment"

    /// The flavor's support directory, or an injected override so tests
    /// never touch the real directory. Creates it if needed.
    static func supportDirectory(_ override: URL?, flavor: AppFlavor) -> URL {
        guard let override else { return AppFlavor.supportDirectory(for: flavor) }
        try? FileManager.default.createDirectory(at: override, withIntermediateDirectories: true)
        return override
    }

    /// The database file name for an environment. Prod keeps the original
    /// name so existing installs work with zero migration.
    public static func dbFileName(for env: AppEnvironment) -> String {
        switch env {
        case .prod: "markdownpro.sqlite"
        case .dev: "markdownpro-dev.sqlite"
        case .test: "markdownpro-test.sqlite"
        }
    }

    /// Reads the active-environment pointer. Missing, unreadable, empty,
    /// unrecognized, or not allowed for the flavor resolves to the flavor's default.
    public static func activeEnvironment(supportDir: URL? = nil, flavor: AppFlavor = .current) -> AppEnvironment {
        let url = supportDirectory(supportDir, flavor: flavor).appendingPathComponent(pointerFileName)
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return flavor.defaultEnvironment }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let env = AppEnvironment(rawValue: trimmed), flavor.environments.contains(env) else {
            return flavor.defaultEnvironment
        }
        return env
    }

    /// Atomically writes the active-environment pointer.
    public static func setActiveEnvironment(_ env: AppEnvironment, supportDir: URL? = nil) throws {
        let url = supportDirectory(supportDir, flavor: .current).appendingPathComponent(pointerFileName)
        try Data(env.rawValue.utf8).write(to: url, options: .atomic)
    }

    /// The highest `user_version` this build's `migrate` writes. Bump it with
    /// every new migration step.
    public static let schemaVersion = 5

    static func migrate(_ db: SQLiteConnection) throws {
        let version = try db.query("PRAGMA user_version").first?.int("user_version") ?? 0
        guard version <= Int64(schemaVersion) else {
            throw DatabaseError.newerSchema(found: Int(version), supported: schemaVersion)
        }
        if version < 1 {
            try db.transaction {
                try db.execute("""
                    CREATE TABLE IF NOT EXISTS projects (
                        id INTEGER PRIMARY KEY,
                        name TEXT NOT NULL,
                        color TEXT NOT NULL DEFAULT '#5E6AD2',
                        archived INTEGER NOT NULL DEFAULT 0,
                        created_at TEXT NOT NULL,
                        updated_at TEXT NOT NULL
                    )
                    """)
                try db.execute("""
                    CREATE TABLE IF NOT EXISTS tasks (
                        id INTEGER PRIMARY KEY,
                        project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                        title TEXT NOT NULL,
                        details TEXT NOT NULL DEFAULT '',
                        status TEXT NOT NULL DEFAULT 'todo'
                            CHECK (status IN ('backlog','todo','in_progress','done','canceled')),
                        priority TEXT NOT NULL DEFAULT 'none'
                            CHECK (priority IN ('urgent','high','medium','low','none')),
                        due_date TEXT,
                        sort_order REAL NOT NULL DEFAULT 0,
                        created_at TEXT NOT NULL,
                        updated_at TEXT NOT NULL
                    )
                    """)
                try db.execute("CREATE INDEX IF NOT EXISTS idx_tasks_project ON tasks(project_id, status)")
                try db.execute("""
                    CREATE TABLE IF NOT EXISTS subtasks (
                        id INTEGER PRIMARY KEY,
                        task_id INTEGER NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
                        title TEXT NOT NULL,
                        done INTEGER NOT NULL DEFAULT 0,
                        sort_order REAL NOT NULL DEFAULT 0
                    )
                    """)
                try db.execute("CREATE INDEX IF NOT EXISTS idx_subtasks_task ON subtasks(task_id)")
                try db.execute("""
                    CREATE TABLE IF NOT EXISTS labels (
                        id INTEGER PRIMARY KEY,
                        name TEXT NOT NULL UNIQUE,
                        color TEXT NOT NULL DEFAULT '#8B5CF6'
                    )
                    """)
                try db.execute("""
                    CREATE TABLE IF NOT EXISTS task_labels (
                        task_id INTEGER NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
                        label_id INTEGER NOT NULL REFERENCES labels(id) ON DELETE CASCADE,
                        PRIMARY KEY (task_id, label_id)
                    )
                    """)
                try db.execute("""
                    CREATE TABLE IF NOT EXISTS activity (
                        id INTEGER PRIMARY KEY,
                        task_id INTEGER NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
                        actor TEXT NOT NULL DEFAULT 'user',
                        kind TEXT NOT NULL DEFAULT 'note',
                        message TEXT NOT NULL,
                        created_at TEXT NOT NULL
                    )
                    """)
                try db.execute("CREATE INDEX IF NOT EXISTS idx_activity_task ON activity(task_id)")
                try db.execute("""
                    CREATE TABLE IF NOT EXISTS documents (
                        id INTEGER PRIMARY KEY,
                        task_id INTEGER REFERENCES tasks(id) ON DELETE CASCADE,
                        project_id INTEGER REFERENCES projects(id) ON DELETE CASCADE,
                        path TEXT NOT NULL,
                        title TEXT NOT NULL DEFAULT '',
                        created_at TEXT NOT NULL
                    )
                    """)
                try db.execute("PRAGMA user_version = 1")
            }
        }
        if version < 2 {
            try db.transaction {
                // Guard each ALTER by column existence so a partially
                // upgraded DB (crash between processes) migrates cleanly.
                // Deliberately no CHECK constraints on the new enum-like
                // columns (kind/state/attention): vocabulary is validated
                // in Swift (Models.swift enums) so future workflow states
                // don't require table-rebuild migrations.
                let docCols = try db.query("PRAGMA table_info(documents)").map { $0.string("name") }
                if !docCols.contains("kind") {
                    try db.execute("ALTER TABLE documents ADD COLUMN kind TEXT NOT NULL DEFAULT 'note'")
                }
                if !docCols.contains("state") {
                    try db.execute("ALTER TABLE documents ADD COLUMN state TEXT")
                }
                if !docCols.contains("round") {
                    try db.execute("ALTER TABLE documents ADD COLUMN round INTEGER NOT NULL DEFAULT 1")
                }
                if !docCols.contains("updated_at") {
                    try db.execute("ALTER TABLE documents ADD COLUMN updated_at TEXT")
                }
                let taskCols = try db.query("PRAGMA table_info(tasks)").map { $0.string("name") }
                if !taskCols.contains("attention") {
                    try db.execute("ALTER TABLE tasks ADD COLUMN attention TEXT")
                }
                try db.execute("""
                    CREATE TABLE IF NOT EXISTS annotations (
                        id INTEGER PRIMARY KEY,
                        document_id INTEGER NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
                        round INTEGER NOT NULL,
                        quote TEXT NOT NULL,
                        prefix TEXT NOT NULL DEFAULT '',
                        suffix TEXT NOT NULL DEFAULT '',
                        comment TEXT NOT NULL,
                        author TEXT NOT NULL DEFAULT 'user',
                        state TEXT NOT NULL DEFAULT 'open',
                        reply TEXT,
                        created_at TEXT NOT NULL,
                        resolved_at TEXT
                    )
                    """)
                try db.execute("CREATE INDEX IF NOT EXISTS idx_annotations_document ON annotations(document_id)")
                try db.execute("PRAGMA user_version = 2")
            }
        }
        if version < 3 {
            try db.transaction {
                // Column-existence guards keep a partially-upgraded DB (crash between
                // processes) migrating cleanly, exactly like the v2 step. No CHECK
                // constraints on enum-like columns: validated in Swift.
                let projectCols = try db.query("PRAGMA table_info(projects)").map { $0.string("name") }
                if !projectCols.contains("repo_path") {
                    try db.execute("ALTER TABLE projects ADD COLUMN repo_path TEXT")
                }
                if !projectCols.contains("permission_preset") {
                    try db.execute("ALTER TABLE projects ADD COLUMN permission_preset TEXT NOT NULL DEFAULT 'acceptEdits'")
                }
                if !projectCols.contains("use_worktree") {
                    try db.execute("ALTER TABLE projects ADD COLUMN use_worktree INTEGER NOT NULL DEFAULT 1")
                }
                try db.execute("""
                    CREATE TABLE IF NOT EXISTS launch_templates (
                        project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                        doc_kind   TEXT    NOT NULL,
                        command    TEXT    NOT NULL,
                        PRIMARY KEY (project_id, doc_kind)
                    )
                    """)
                try db.execute("PRAGMA user_version = 3")
            }
        }
        if version < 4 {
            try db.transaction {
                // Cross-machine identity. SQLite cannot ALTER-ADD a UNIQUE
                // NOT NULL column, so we add a plain TEXT column, backfill a
                // UUID into every existing row, then enforce uniqueness with an
                // index. NOT NULL is validated in Swift in create/record paths
                // (createProject, createTask stamp UUIDs; other paths being
                // updated in later tasks). The UNIQUE index enforces distinctness.
                let uuidTables = ["projects", "tasks", "subtasks", "labels",
                                  "documents", "annotations", "activity"]
                for table in uuidTables {
                    // Skip tables that don't exist in this schema version
                    let tableExists = try db.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?", [.text(table)]).count > 0
                    if !tableExists {
                        continue
                    }
                    let cols = try db.query("PRAGMA table_info(\(table))").map { $0.string("name") }
                    if !cols.contains("uuid") {
                        try db.execute("ALTER TABLE \(table) ADD COLUMN uuid TEXT")
                    }
                    // Backfill any row missing a uuid (covers a crash mid-migration).
                    let missing = try db.query("SELECT id FROM \(table) WHERE uuid IS NULL OR uuid = ''")
                    for row in missing {
                        try db.execute("UPDATE \(table) SET uuid = ? WHERE id = ?",
                                       [.text(UUID().uuidString), .integer(row.int("id"))])
                    }
                    try db.execute("CREATE UNIQUE INDEX IF NOT EXISTS idx_\(table)_uuid ON \(table)(uuid)")
                }

                let projectCols = try db.query("PRAGMA table_info(projects)").map { $0.string("name") }
                if !projectCols.contains("synced") {
                    try db.execute("ALTER TABLE projects ADD COLUMN synced INTEGER NOT NULL DEFAULT 0")
                }
                let docCols = try db.query("PRAGMA table_info(documents)").map { $0.string("name") }
                if !docCols.contains("content_hash") {
                    try db.execute("ALTER TABLE documents ADD COLUMN content_hash TEXT")
                }

                try db.execute("""
                    CREATE TABLE IF NOT EXISTS ops (
                        id           INTEGER PRIMARY KEY,
                        entity       TEXT NOT NULL,
                        entity_uuid  TEXT NOT NULL,
                        kind         TEXT NOT NULL,
                        field        TEXT,
                        value        TEXT,
                        parent_uuid  TEXT,
                        device_id    TEXT NOT NULL,
                        hlc          TEXT NOT NULL,
                        created_at   TEXT NOT NULL
                    )
                    """)
                try db.execute("CREATE INDEX IF NOT EXISTS idx_ops_device ON ops(device_id, id)")
                try db.execute("CREATE INDEX IF NOT EXISTS idx_ops_entity ON ops(entity_uuid)")

                try db.execute("""
                    CREATE TABLE IF NOT EXISTS field_stamps (
                        entity_uuid  TEXT NOT NULL,
                        field        TEXT NOT NULL,
                        hlc          TEXT NOT NULL,
                        PRIMARY KEY (entity_uuid, field)
                    )
                    """)
                try db.execute("""
                    CREATE TABLE IF NOT EXISTS tombstones (
                        entity_uuid  TEXT PRIMARY KEY,
                        entity       TEXT NOT NULL,
                        hlc          TEXT NOT NULL
                    )
                    """)
                try db.execute("""
                    CREATE TABLE IF NOT EXISTS sync_devices (
                        device_id    TEXT PRIMARY KEY,
                        name         TEXT NOT NULL,
                        is_self      INTEGER NOT NULL DEFAULT 0,
                        cursor       INTEGER NOT NULL DEFAULT 0
                    )
                    """)
                try db.execute("""
                    CREATE TABLE IF NOT EXISTS sync_blobs (
                        hash         TEXT PRIMARY KEY,
                        size         INTEGER NOT NULL,
                        created_at   TEXT NOT NULL
                    )
                    """)
                try db.execute("PRAGMA user_version = 4")
            }
        }
        if version < 5 {
            try db.transaction {
                // Per-round review snapshots (#29). Device-local — deliberately
                // absent from SyncEntity/snapshotProjectContents.
                try db.execute("""
                    CREATE TABLE IF NOT EXISTS document_rounds (
                        document_id INTEGER NOT NULL,
                        round       INTEGER NOT NULL,
                        content     TEXT    NOT NULL,
                        created_at  TEXT    NOT NULL,
                        PRIMARY KEY (document_id, round)
                    )
                    """)
                try db.execute("PRAGMA user_version = 5")
            }
        }
    }
}
