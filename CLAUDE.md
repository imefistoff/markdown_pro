# MarkdownPro — working notes for Claude Code

macOS app: Linear-style task manager + markdown reader, plus an MCP
server so Claude Code can drive the task board. Data lives in a local
SQLite file; GitHub sync is optional. Use third-party Swift packages
where a library beats hand-rolling one.

## Git

Claude may run state-changing git commands **in this repository only** —
commit, branch, worktree. This overrides the global read-only-git rule, which
still holds everywhere else. Claude may merge feature branches into `dev`.
Merges and pushes to `main`, and tags, stay the user's. `main` holds release
states only.

## Layout

- `MarkdownPro/` — SwiftUI app target (macOS 14+). Uses the Xcode 16
  synchronized-folder project: adding a file to this directory adds it to
  the target automatically. `MarkdownPro/Web/` is the bundled renderer
  (marked + mermaid + highlight.js); resources are flattened into
  `Contents/Resources/`, so file names must stay unique.
- `MarkdownPro/Pet/` — the sea monster in the notch. `Core`'s `ChatStatus.swift`
  turns `claude agents --json` into one scene (pure, tested); `PetController`
  polls and animates it. On in release, off in dev. `MARKDOWNPRO_CLAUDE` points
  it at a stand-in script for testing. It reads Claude's files, never writes.
- `Core/` — local Swift package `MarkdownProCore`: models, SQLite wrapper
  (`import SQLite3`, no GRDB), `Repository` with all CRUD + activity
  logging. Shared by the app and the MCP server — schema or query changes
  happen HERE, once.
- `mcp-server/` — SwiftPM executable `markdownpro-mcp`. Hand-rolled MCP
  stdio JSON-RPC (newline-delimited). Depends on `../Core`.
- `docs/QA_CHECKLIST.md` — manual verification list; walk it after
  significant UI changes.

## Build / run / test

```bash
# App (or use XcodeBuildMCP tools if available). Debug = the dev flavor,
# displayed "MarkdownPro Dev"; Release = the release flavor.
xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Debug build

# Install the dev app at ~/Applications/MarkdownPro Dev.app; release: scripts/release.sh
scripts/install-dev.sh

# MCP server — ships inside the app (Contents/MacOS/markdownpro-mcp).
# A bare swift build of mcp-server gives a dev server (no flavor key).
cd mcp-server && swift build -c release        # binary: .build/release/markdownpro-mcp

# Core package tests (add tests under Core/Tests/MarkdownProCoreTests)
cd Core && swift test
```

Run the built app from the CLI:
`open ~/Library/Developer/Xcode/DerivedData/MarkdownPro-*/Build/Products/Debug/MarkdownPro.app`

## Conventions & sharp edges

- `Label` is ambiguous between SwiftUI and MarkdownProCore — always
  qualify: `SwiftUI.Label` for the view, `MarkdownProCore.Label` for the
  model. The task model is `TaskItem` (never `Task`, which clashes with
  Swift Concurrency).
- Dates are TEXT columns: ISO-8601 with fractional seconds for
  timestamps, plain `yyyy-MM-dd` for due dates (`DateCoding`).
- Every meaningful mutation goes through `Repository` so activity-log
  attribution stays correct: `actor` is `"user"` from the app, `"claude"`
  from the MCP server.
- The app polls `PRAGMA data_version` (1.5 s) to pick up MCP writes —
  never add a second write path that bypasses the shared SQLite file.
- Schema changes: bump `PRAGMA user_version` (and `Database.schemaVersion`) and add a migration step in
  `Core/Sources/MarkdownProCore/Database.swift`. Both processes migrate
  on open, so migrations must be idempotent and ordered.
- DB location: two folders under `~/Library/Application Support/`, one per
  flavor — `MarkdownPro/` (release app, Prod only) and `MarkdownPro-Dev/`
  (dev app, Dev + Test). The flavor comes from the `MarkdownProFlavor`
  Info.plist key (stamped at build time); an unbundled binary has no key and
  counts as dev. Inside a folder the file names are fixed
  (`markdownpro.sqlite` = prod, `markdownpro-dev.sqlite`,
  `markdownpro-test.sqlite`), and the one-line `active-environment` pointer
  file picks the environment (missing/invalid → the flavor's default).
  `MARKDOWNPRO_DB` overrides everything (useful for testing against a scratch
  DB) — which also means the MCP server must be registered *without* it for
  environment switching to follow the app. GitHub sync is Prod-only (release
  app); Dev/Test are fully offline scratch environments.
- Export/import lives in `Core`: `Zip.swift` (hand-rolled store-only zip — no
  dependency, no shelling out to `/usr/bin/zip`), `ExportBundle.swift` (the
  `manifest.json` types, carrying no row ids), `ProjectExporter` /
  `ProjectImporter`. Bundles are `.mdproz` files. Import is additive: a name
  collision becomes `<name> (imported)`, never a merge.
  `Repository.insertImportedProject` exists because `createTask` stamps its own
  timestamps and auto-logs a "created" entry — both wrong when restoring real
  history. Note `db.transaction` is not reentrant, so anything called from
  inside it must not open its own transaction.
- Building from a git worktree: `xcodebuild` keys DerivedData by project path,
  so `~/Library/Developer/Xcode/DerivedData/MarkdownPro-*` matches several
  directories. Pass `-derivedDataPath` explicitly, or you will launch a stale
  binary built from the main checkout and debug a ghost.

## Testing a change end-to-end

1. Build the app; fix compile errors.
2. Launch it, exercise the changed flow (XcodeBuildMCP launch + logs, or
   `screencapture -x shot.png` for visual checks).
3. For MCP changes: rebuild `markdownpro-mcp`, then drive it directly —
   it speaks newline-delimited JSON-RPC on stdio:
   `echo '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' | ./mcp-server/.build/release/markdownpro-mcp`
4. For DB/Repository changes: point `MARKDOWNPRO_DB` at a temp file so
   the real board isn't polluted.
