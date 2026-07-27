# Environment Switching (Prod / Dev / Test) — Design

**Date:** 2026-07-27
**Status:** Approved — ready for planning

## Problem

There is one SQLite database backing MarkdownPro. Trying out a feature —
e.g. asking Claude to add a spec and push it through several review rounds —
pollutes the real board (currently 4 projects in Prod). We want to switch the
app between a small, fixed set of independent databases so experimentation
happens in an isolated environment, and Claude (via the `markdownpro` MCP)
follows the app into that same environment.

## Goals

- Three fixed environments: **Prod**, **Dev**, **Test**. Prod is the existing
  database — unchanged, no migration.
- Switch the active environment from the app's UI; default is Prod.
- The `markdownpro` MCP server reads/writes whichever environment the app is
  in, so Claude can populate Dev/Test on request.
- Dev/Test start **empty** (no seed).
- Impossible to mistake a non-Prod environment for Prod.

## Non-Goals (YAGNI)

- Arbitrary, user-created, renamable, or deletable "vaults" — exactly three,
  hard-coded.
- Cloning/copying data between environments; sample-data generators.
- Any migration of existing Prod data.
- Per-environment sync configuration UI. (Sync state already lives *inside*
  each database, so every environment gets its own independent GitHub sync
  config for free — no extra work, no extra UI.)

## Architecture

### The active-environment pointer

A single small text file is the shared source of truth both processes read:

```
~/Library/Application Support/MarkdownPro/active-environment
```

Contents: exactly one of `prod`, `dev`, `test` (trimmed). Missing, empty,
unreadable, or unrecognized → treated as **`prod`**. This makes existing
installs and the current Prod database work with zero migration.

Each environment maps to its own database file in the same directory:

| Environment | Database file                |
|-------------|------------------------------|
| `prod`      | `markdownpro.sqlite`         |
| `dev`       | `markdownpro-dev.sqlite`     |
| `test`      | `markdownpro-test.sqlite`    |

Each database is fully independent and runs the same idempotent migrations on
open. Dev/Test files are created lazily the first time that environment is
opened.

### Path resolution (Core — `Database.swift`)

`Database.defaultPath()` gains a new resolution order:

1. **`MARKDOWNPRO_DB`** environment variable, if set and non-empty — explicit
   override, wins over everything. Preserves the existing testing/CI escape
   hatch (`Core/Tests` and `docs` reference it).
2. Otherwise, read the **active-environment pointer** and map it to the
   corresponding database file in Application Support.
3. If the pointer is absent/invalid, fall back to **Prod**
   (`markdownpro.sqlite`).

New Core API:

```swift
public enum AppEnvironment: String, CaseIterable, Sendable {
    case prod, dev, test
}

extension Database {
    /// The database file name for an environment.
    static func dbFileName(for env: AppEnvironment) -> String

    /// Read the active-environment pointer under `supportDir`
    /// (defaults to the real Application Support dir). Invalid → .prod.
    static func activeEnvironment(supportDir: URL? = nil) -> AppEnvironment

    /// Atomically write the active-environment pointer under `supportDir`.
    static func setActiveEnvironment(_ env: AppEnvironment, supportDir: URL? = nil) throws
}
```

Pointer read/write and the filename mapping take an injectable `supportDir`
so unit tests run against a scratch directory without touching the real one.
`defaultPath()` composes these with the `MARKDOWNPRO_DB` precedence.

### App switching (`Store.swift`)

- New published property: `@Published private(set) var activeEnvironment: AppEnvironment`,
  initialized from `Database.activeEnvironment()` at `Store.init`.
- New method:

  ```swift
  func switchEnvironment(_ env: AppEnvironment)
  ```

  Steps (no-op if `env == activeEnvironment`):
  1. Tear down the current sync engine.
  2. Close the current SQLite connection.
  3. `try Database.setActiveEnvironment(env)`.
  4. Open the new path (`Database.open()` re-resolves via the pointer),
     rebuild `Repository`, assign `repo`, update `activeEnvironment`.
  5. Reload all derived state: `reload()`, review queue, launchable projects,
     sync target label; clear transient UI selection.
  6. On failure, surface `errorMessage` and remain on the previous environment
     if possible.

- The existing 1.5 s `data_version` poll automatically operates on the new
  connection — no change to the polling loop itself.
- **Seeding stays Prod-only.** The first-run seed (`seedFirstRun`) runs only
  when opening Prod on a truly empty database, exactly as today. Dev/Test are
  never seeded — they start empty.
- Requires a `close()` on the SQLite connection wrapper if one does not
  already exist (add a minimal `sqlite3_close` wrapper; the app holds a single
  connection).

### UI + safety (`ContentView.swift`)

- A new toolbar **Environment menu**, built with the same `Menu` + inline
  `Picker` pattern as the existing Appearance menu. The picker binds to
  `store.activeEnvironment` and lists Prod / Dev / Test with checkmarks;
  selecting one calls `store.switchEnvironment(_:)`. Label shows the current
  environment with an icon.
- **Safety badge:** when `activeEnvironment != .prod`, render a small colored
  pill in the sidebar header — `DEV` (amber) / `TEST` (purple). Prod renders
  no badge (normal appearance). This guarantees a non-Prod environment is
  always visually distinct.

### MCP coordination (`mcp-server`)

- The MCP server re-reads the active-environment pointer **at the start of
  each tool call**. If the resolved database path differs from the currently
  open connection, it closes and reopens against the new environment
  (running migrations as usual). Cost is one small file read per call.
- Effect: after switching environment in the app, the *next* MCP request lands
  in the same environment — no need to restart the Claude Code session.
- **Constraint:** the `markdownpro` MCP must be launched **without**
  `MARKDOWNPRO_DB` set, or that override pins it to a fixed file and it will
  ignore the pointer. (This is the current state — the global registration
  uses the default path.) `MARKDOWNPRO_DB` remains available deliberately for
  pinning the server to an isolated database during automated testing.

## Data Flow

```
Settings picker ──switchEnvironment(env)──▶ Store
   Store: setActiveEnvironment(env) ──writes──▶ active-environment file
   Store: reopen Repository at Database.defaultPath()
                                             │
active-environment file ◀──reads (per call)─┤
                                             ▼
                                    markdownpro-mcp reopens at same path
```

Both processes converge on the same database file because both derive their
path from the same pointer.

## Error Handling

- Invalid/missing pointer → Prod (safe default).
- `setActiveEnvironment` write failure → surfaced via `errorMessage`; the app
  does not switch.
- `Database.open` failure on the target environment → `errorMessage`; remain
  on the current environment.
- MCP reopen failure on a switched environment → the tool call returns an
  error result rather than crashing the server.

## Testing

Core unit tests (XCTest), using an injected scratch `supportDir`:

- `MARKDOWNPRO_DB` set → `defaultPath()` returns it, ignoring the pointer.
- Pointer `prod`/`dev`/`test` → correct file names via `dbFileName(for:)` and
  `defaultPath()`.
- Missing / empty / garbage pointer → `.prod`.
- `setActiveEnvironment` then `activeEnvironment` round-trips.
- Two environments opened in sequence are independent (a project inserted in
  Dev is absent in Test).

Manual verification (QA checklist addition):

1. Launch (Prod) — existing 4 projects present, no badge.
2. Switch to Test via the toolbar menu → empty board, purple `TEST` badge.
3. Ask Claude to add a spec/task and run it through multiple review rounds →
   appears in Test only.
4. Switch back to Prod → 4 projects intact, Test data absent.
5. Switch to Dev → empty, amber `DEV` badge, independent of Test.

## Files Touched

- `Core/Sources/MarkdownProCore/Database.swift` — `AppEnvironment`, pointer
  read/write, `dbFileName(for:)`, new `defaultPath()` precedence, connection
  `close()`.
- `Core/Tests/MarkdownProCoreTests/` — new environment-resolution tests.
- `MarkdownPro/Store.swift` — `activeEnvironment`, `switchEnvironment(_:)`.
- `MarkdownPro/Views/ContentView.swift` — toolbar Environment menu + safety
  badge.
- `mcp-server/Sources/.../MCPServer.swift` — per-call pointer re-resolution +
  reopen.
- `docs/QA_CHECKLIST.md` — the manual steps above.
