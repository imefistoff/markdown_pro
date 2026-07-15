# Image Attachments — Design

**Date:** 2026-07-15
**Status:** Approved (awaiting spec review before planning)

## 1. Overview & Scope

Let a task carry a set of image attachments, added from two surfaces that share one
storage layer:

- **Claude Code (MCP):** a new `attach_image` tool. You give Claude a description plus a
  set of images; Claude attaches each image to the task and can reference them as
  `[Image N]` in the description it writes.
- **In-app:** an **"Add attachments"** button (file picker) and **cmd+V paste** in the task
  detail view. Adding or pasting an image inserts an `[Image N]` text token into the
  description and adds the image to a **clickable thumbnail strip** below the description.
  Clicking a thumbnail opens a preview.

The `[Image N]` token is plain text; `N` is the image's 1-based position in the task's
ordered attachment list. The thumbnail strip below the description is the clickable preview
surface (mirrors the Claude Code CLI behavior of showing `[Image 1]` inline and attaching
the image "lower").

### Out of scope for v1 (possible future work)

- Clickable *inline* tokens rendered as chips **inside** the description text (would require
  replacing SwiftUI's `TextEditor` with a custom `NSTextView`).
- Project-level image attachments (v1 is task-level only).
- Non-image file attachments.
- An MCP tool to remove attachments (removal is app-side in v1).

## 2. Storage

Image bytes are **copied** into an attachments directory derived from the database location,
so the app and the MCP server always agree on it and the `MARKDOWNPRO_DB` override is
honored (useful for tests):

- Directory: `<db-parent-dir>/attachments/`
  - Default DB → `~/Library/Application Support/MarkdownPro/attachments/`
- Stored filename: `<uuid>.<ext>` (e.g. `a1b2c3d4.png`), collision-free.
- The database stores the **relative filename only**, never an absolute path. Full path is
  resolved at read time as `attachmentsDir/<file>`.

Rationale: keeps the shared SQLite file small (the app polls `PRAGMA data_version` every
1.5s; large BLOB writes would bloat the shared file), survives the original source file
moving or being deleted, and stays fully offline/self-contained.

## 3. Data Model (Core: `MarkdownProCore`)

### New table + migration

Add a migration step in `Core/Sources/MarkdownProCore/Database.swift` bumping
`PRAGMA user_version` from **1 → 2**. Migration must be idempotent and ordered (both the app
and the MCP server migrate on open):

```sql
CREATE TABLE IF NOT EXISTS attachments (
    id            INTEGER PRIMARY KEY,
    task_id       INTEGER NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
    file          TEXT NOT NULL,              -- relative filename, e.g. "a1b2c3d4.png"
    original_name TEXT NOT NULL DEFAULT '',   -- e.g. "crash.png"
    content_type  TEXT NOT NULL DEFAULT '',   -- e.g. "image/png"
    byte_size     INTEGER NOT NULL DEFAULT 0,
    sort_order    REAL NOT NULL,              -- 1-based ordinal; drives the [Image N] number
    created_at    TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_attachments_task ON attachments(task_id);
```

`created_at` is ISO-8601 with fractional seconds (`DateCoding.encode`), consistent with the
other TEXT timestamp columns.

### Model changes (`Models.swift`)

- New struct `Attachment` (`Identifiable`, `Hashable`, `Sendable`):
  `id`, `taskId`, `file`, `originalName`, `contentType`, `byteSize`, `sortOrder`, `createdAt`.
- `TaskDetail` gains `attachments: [Attachment]`.
- `TaskItem` gains an `attachmentCount: Int` aggregate (mirrors the existing `documentCount`)
  so board cards can show a badge.

## 4. Repository (Core: the single shared write path)

All mutations continue to go through `Repository` so activity-log attribution stays correct
(`actor` = `"user"` from the app, `"claude"` from the MCP server).

New methods:

- `attachmentsDirectory() -> URL` — resolves `<db-parent-dir>/attachments/`, creating it if
  missing. Shared by both processes.
- `addAttachment(taskId: Int64, data: Data, originalName: String, contentType: String, actor: String = "user") throws -> Attachment`
  - Generates `<uuid>.<ext>` (extension inferred from `originalName`/`contentType`; empty if
    unknown), writes `data` to the attachments directory.
  - Inserts the row with `sort_order = (max sort_order for task) + 1`, `byte_size = data.count`.
  - Logs activity: kind `note`, message `attached image <originalName>`, attributed to `actor`.
    (This new method threads `actor` correctly; the pre-existing `attachDocument` hardcodes
    `"claude"` — out of scope to change here.)
  - Returns the created `Attachment` (its `sortOrder` is the `[Image N]` index).
- `attachments(taskId: Int64) throws -> [Attachment]` — ordered by `sort_order`. Included when
  building `TaskDetail`.
- `removeAttachment(id: Int64) throws` — deletes the DB row **and** the file on disk. Missing
  file is not an error (idempotent-safe).
- `taskDetail` and the task-list aggregates are extended to populate `attachments` /
  `attachmentCount`.

## 5. MCP Server (`markdownpro-mcp`)

### New tool: `attach_image`

Advertised in `ToolCatalog.swift`, handled in `MCPServer.swift`.

```
attach_image(task_id, [path], [data], [filename])
```

- `task_id` (integer, **required**).
- Provide **one** image source:
  - `path` (string) — absolute path to an image file on disk. **Preferred**: no base64 bloat.
  - `data` (string) — base64-encoded image bytes. Fallback for images that only exist in the
    chat. Requires `filename` for the original name / extension.
- `filename` (string, optional) — original display name; required when using `data`, optional
  with `path` (defaults to the path's last component).
- Behavior: read bytes from `path` or decode `data`, infer `content_type` from the extension,
  call `Repository.addAttachment(actor: "claude")`, and return
  `{ attachment_id, index, original_name }`. `index` is the `[Image N]` number to reference.
- **Single-purpose:** `attach_image` does **not** modify the task's `details`. Claude writes
  `[Image N]` references into the description itself via `create_task` / `update_task`, using
  the returned `index`.

### `get_task` extension

The `get_task` result gains an `attachments` array: `{ id, index, original_name, content_type,
byte_size }` per image, so Claude can see what's already attached.

No other MCP tools change. A remove/detach tool is out of scope for v1.

## 6. App UI (`MarkdownPro`)

### `TaskDetailView`

- **Attachments section** (below Description): a horizontal thumbnail strip, each thumbnail
  numbered `1..n` matching its `[Image N]` token.
  - Click a thumbnail → **preview sheet**: a resizable window showing the full `NSImage`;
    `esc` closes; `←` / `→` step between attachments.
  - Right-click a thumbnail → **Delete** (calls `removeAttachment`, then reloads).
- **"Add attachments" button**: opens `NSOpenPanel` filtered to image types (multiple
  selection allowed). Each chosen file → `addAttachment(actor: "user")`, then appends an
  `[Image N]` token to the description text.
- **Paste**: `.onPasteCommand(of: [image UTTypes])` on the description area. When an image is
  on the pasteboard, attach it and append an `[Image N]` token.
  - **v1 limitation:** the token is appended at the **end** of the description, not at the
    caret — SwiftUI's `TextEditor` does not expose the caret position. Documented as a known
    limitation; the cursor-accurate version is future work tied to the custom-editor item.

### Board card (`ProjectView`)

- Show a small paperclip / `🖼 N` badge when `attachmentCount > 0`, alongside the existing
  document/subtask indicators.

### `Store`

- Add pass-through methods: `addAttachment`, `removeAttachment`, and access to the resolved
  attachment file URL for previews/thumbnails.

## 7. Error Handling

- **MCP `attach_image`:** missing both `path` and `data`, unreadable `path`, invalid base64,
  or unknown `task_id` → return a JSON-RPC tool error with a clear message; nothing is
  written.
- **Repository `addAttachment`:** if the file write fails, do not insert the row (no orphan
  DB rows). If the row insert fails after writing, delete the just-written file (no orphan
  files).
- **`removeAttachment`:** deleting a row whose file is already gone succeeds (best-effort file
  delete).
- **App preview/thumbnail:** a missing file on disk renders a "missing image" placeholder
  rather than crashing.

## 8. Testing

- **Core tests** (`Core/Tests/MarkdownProCoreTests`, scratch DB via `MARKDOWNPRO_DB`):
  - `addAttachment` writes the file to disk and inserts a row; `byte_size` matches.
  - `sort_order` increments per task; `attachments(taskId:)` returns them in order.
  - `removeAttachment` deletes both the row and the file.
  - Migration 1 → 2 is idempotent (running it twice leaves a valid schema).
  - Activity log records the attach, attributed to the passed `actor`.
- **MCP** (drive over stdio, newline-delimited JSON-RPC):
  - `attach_image` with `path`; then with `data` (base64). `get_task` lists both with correct
    indices.
  - Error cases: bad base64, missing source, unknown `task_id`.
- **App** (manual QA, added to `docs/QA_CHECKLIST.md`): add via button, paste, preview
  (including ←/→ stepping), delete, and the board-card badge.

## 9. Files Touched (anticipated)

- `Core/Sources/MarkdownProCore/Database.swift` — migration 1 → 2, `attachments` table.
- `Core/Sources/MarkdownProCore/Models.swift` — `Attachment`, `TaskDetail`, `TaskItem`.
- `Core/Sources/MarkdownProCore/Repository.swift` — attachment CRUD + directory helper +
  aggregates.
- `Core/Tests/MarkdownProCoreTests/…` — new tests.
- `mcp-server/Sources/markdownpro-mcp/ToolCatalog.swift` — `attach_image` schema, `get_task`
  attachments.
- `mcp-server/Sources/markdownpro-mcp/MCPServer.swift` — `attach_image` handler + `get_task`
  serialization.
- `MarkdownPro/Views/TaskDetailView.swift` — attachments section, add button, paste, preview.
- `MarkdownPro/Views/ProjectView.swift` — card badge.
- `MarkdownPro/Store.swift` — pass-through methods.
- `MarkdownPro/` — new preview sheet view (new file; folder is target-synchronized).
- `docs/QA_CHECKLIST.md` — manual verification steps.
