# Environment Switching (Prod / Dev / Test) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Switch the app (and the `markdownpro` MCP server) between three fixed, independent SQLite databases — Prod / Dev / Test — via a shared pointer file, so experimentation never pollutes the real board.

**Architecture:** A one-line pointer file `~/Library/Application Support/MarkdownPro/active-environment` is the shared source of truth. `Database.defaultPath()` resolves `MARKDOWNPRO_DB` → pointer → Prod. The app rewrites the pointer and reopens its `Repository` on switch; the MCP server re-reads the pointer at the start of every tool call and reopens if it changed. Prod keeps the existing `markdownpro.sqlite` untouched — no migration, no schema change (`user_version` stays 5).

**Tech Stack:** Swift 5.9 / SwiftUI (macOS 14+), raw `SQLite3`, XCTest. No external dependencies anywhere.

**Spec:** `docs/superpowers/specs/2026-07-27-environment-switching-design.md` (approved).

## Global Constraints

- Exactly three environments, hard-coded: raw values `prod`, `dev`, `test`; files `markdownpro.sqlite`, `markdownpro-dev.sqlite`, `markdownpro-test.sqlite`; pointer file name `active-environment`; missing/empty/garbage pointer → **prod**.
- `MARKDOWNPRO_DB` (non-empty) overrides everything — existing tests/CI escape hatch must keep working.
- Dev/Test start **empty**: `seedFirstRun` becomes Prod-only; nothing ever seeds Dev/Test.
- No schema change: do **not** bump `PRAGMA user_version` (currently 5); no new tables/columns.
- Badge colors: `DEV` amber (`Color.orange`), `TEST` purple (`Color.purple`); Prod shows no badge.
- Qualify `SwiftUI.Label` (clashes with `MarkdownProCore.Label`); the task model is `TaskItem`, never `Task`.
- No external Swift dependencies; all DB access through `MarkdownProCore`.
- Building from this worktree: always pass `-derivedDataPath` to `xcodebuild` or you'll launch a stale binary built from the main checkout. Use:
  `xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Debug -derivedDataPath build/DerivedData build`
- Commit after every task (small, conventional-commit messages).

---

### Task 1: `SQLiteConnection.close()`

**Files:**
- Modify: `Core/Sources/MarkdownProCore/SQLite.swift` (class `SQLiteConnection`, `deinit` is at lines 97–99)
- Test: `Core/Tests/MarkdownProCoreTests/EnvironmentTests.swift` (create)

**Interfaces:**
- Consumes: existing `SQLiteConnection` (`private var db: OpaquePointer?`, `deinit { sqlite3_close(db) }`), `Database.open(path:)`.
- Produces: `public func close()` on `SQLiteConnection` — idempotent, safe before `deinit`, used by Task 4 (Store) and Task 6 (MCP server). The connection must not be used after `close()`.

- [ ] **Step 1: Write the failing test**

Create `Core/Tests/MarkdownProCoreTests/EnvironmentTests.swift`:

```swift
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
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd Core && swift test --filter EnvironmentTests`
Expected: compile FAILURE — `value of type 'SQLiteConnection' has no member 'close'`

- [ ] **Step 3: Write minimal implementation**

In `SQLite.swift`, add directly below `deinit`:

```swift
    /// Closes the connection now instead of waiting for `deinit`.
    /// Idempotent: `sqlite3_close(nil)` is a no-op, so a later `deinit`
    /// (or second call) is harmless. The connection must not be used
    /// after closing.
    public func close() {
        sqlite3_close(db)
        db = nil
    }
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd Core && swift test --filter EnvironmentTests`
Expected: PASS (1 test)

- [ ] **Step 5: Commit**

```bash
git add Core/Sources/MarkdownProCore/SQLite.swift Core/Tests/MarkdownProCoreTests/EnvironmentTests.swift
git commit -m "feat(core): explicit SQLiteConnection.close()"
```

---

### Task 2: `AppEnvironment` + pointer file read/write

**Files:**
- Modify: `Core/Sources/MarkdownProCore/Database.swift` (enum `Database`, lines 6–26 hold `defaultPath()`/`open()`)
- Test: `Core/Tests/MarkdownProCoreTests/EnvironmentTests.swift` (extend)

**Interfaces:**
- Consumes: nothing new.
- Produces (used by Tasks 3–6):
  - `public enum AppEnvironment: String, CaseIterable, Sendable { case prod, dev, test }` (top level, in `Database.swift`)
  - `Database.dbFileName(for env: AppEnvironment) -> String` (public static)
  - `Database.activeEnvironment(supportDir: URL? = nil) -> AppEnvironment` (public static; invalid → `.prod`)
  - `Database.setActiveEnvironment(_ env: AppEnvironment, supportDir: URL? = nil) throws` (public static, atomic write)
  - `Database.supportDirectory(_ override: URL? = nil) -> URL` (internal static helper)

- [ ] **Step 1: Write the failing tests**

Append to `EnvironmentTests`:

```swift
    func testDbFileNames() {
        XCTAssertEqual(Database.dbFileName(for: .prod), "markdownpro.sqlite")
        XCTAssertEqual(Database.dbFileName(for: .dev), "markdownpro-dev.sqlite")
        XCTAssertEqual(Database.dbFileName(for: .test), "markdownpro-test.sqlite")
    }

    func testMissingPointerDefaultsToProd() {
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch), .prod)
    }

    func testEmptyOrGarbagePointerDefaultsToProd() throws {
        let pointer = scratch.appendingPathComponent("active-environment")
        try Data("staging\n".utf8).write(to: pointer)
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch), .prod)
        try Data("".utf8).write(to: pointer)
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch), .prod)
    }

    func testPointerToleratesSurroundingWhitespace() throws {
        let pointer = scratch.appendingPathComponent("active-environment")
        try Data("  dev\n".utf8).write(to: pointer)
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch), .dev)
    }

    func testSetActiveEnvironmentRoundTrips() throws {
        for env in AppEnvironment.allCases {
            try Database.setActiveEnvironment(env, supportDir: scratch)
            XCTAssertEqual(Database.activeEnvironment(supportDir: scratch), env)
        }
    }
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd Core && swift test --filter EnvironmentTests`
Expected: compile FAILURE — `cannot find 'AppEnvironment' in scope`

- [ ] **Step 3: Write minimal implementation**

In `Database.swift`, add above `public enum Database`:

```swift
/// The three fixed databases the app can point at. Prod is the original
/// database; Dev and Test are independent scratch boards that start empty.
public enum AppEnvironment: String, CaseIterable, Sendable {
    case prod, dev, test
}
```

Inside `enum Database`, add:

```swift
    static let pointerFileName = "active-environment"

    /// `~/Library/Application Support/MarkdownPro`, or an injected override
    /// so tests never touch the real directory. Creates it if needed.
    static func supportDirectory(_ override: URL? = nil) -> URL {
        let dir: URL
        if let override {
            dir = override
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            dir = support.appendingPathComponent("MarkdownPro", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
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
    /// or unrecognized content resolves to `.prod`.
    public static func activeEnvironment(supportDir: URL? = nil) -> AppEnvironment {
        let url = supportDirectory(supportDir).appendingPathComponent(pointerFileName)
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return .prod }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return AppEnvironment(rawValue: trimmed) ?? .prod
    }

    /// Atomically writes the active-environment pointer.
    public static func setActiveEnvironment(_ env: AppEnvironment, supportDir: URL? = nil) throws {
        let url = supportDirectory(supportDir).appendingPathComponent(pointerFileName)
        try Data(env.rawValue.utf8).write(to: url, options: .atomic)
    }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd Core && swift test --filter EnvironmentTests`
Expected: PASS (6 tests)

- [ ] **Step 5: Commit**

```bash
git add Core/Sources/MarkdownProCore/Database.swift Core/Tests/MarkdownProCoreTests/EnvironmentTests.swift
git commit -m "feat(core): AppEnvironment + active-environment pointer file"
```

---

### Task 3: `defaultPath()` resolves env var → pointer → Prod

**Files:**
- Modify: `Core/Sources/MarkdownProCore/Database.swift` (`defaultPath()`, currently lines 9–17)
- Test: `Core/Tests/MarkdownProCoreTests/EnvironmentTests.swift` (extend)

**Interfaces:**
- Consumes: Task 2's `supportDirectory`, `dbFileName(for:)`, `activeEnvironment(supportDir:)`; Task 1's `close()`.
- Produces: `Database.resolvedPath(envOverride: String?, supportDir: URL?) -> String` (internal static — the testable core). `defaultPath()` keeps its exact public signature and its `MARKDOWNPRO_DB` semantics; `open()` is untouched.

- [ ] **Step 1: Write the failing tests**

Append to `EnvironmentTests`:

```swift
    func testEnvVarOverrideWinsOverPointer() throws {
        try Database.setActiveEnvironment(.dev, supportDir: scratch)
        XCTAssertEqual(
            Database.resolvedPath(envOverride: "/tmp/override.sqlite", supportDir: scratch),
            "/tmp/override.sqlite")
    }

    func testEmptyEnvVarIsIgnored() throws {
        try Database.setActiveEnvironment(.dev, supportDir: scratch)
        XCTAssertEqual(
            Database.resolvedPath(envOverride: "", supportDir: scratch),
            scratch.appendingPathComponent("markdownpro-dev.sqlite").path)
    }

    func testPointerSelectsDatabaseFile() throws {
        XCTAssertEqual(
            Database.resolvedPath(envOverride: nil, supportDir: scratch),
            scratch.appendingPathComponent("markdownpro.sqlite").path)
        try Database.setActiveEnvironment(.test, supportDir: scratch)
        XCTAssertEqual(
            Database.resolvedPath(envOverride: nil, supportDir: scratch),
            scratch.appendingPathComponent("markdownpro-test.sqlite").path)
    }

    func testEnvironmentsAreIndependent() throws {
        try Database.setActiveEnvironment(.dev, supportDir: scratch)
        let dev = try Database.open(path: Database.resolvedPath(envOverride: nil, supportDir: scratch))
        try dev.execute("CREATE TABLE marker(x INTEGER)")
        dev.close()
        try Database.setActiveEnvironment(.test, supportDir: scratch)
        let test = try Database.open(path: Database.resolvedPath(envOverride: nil, supportDir: scratch))
        XCTAssertTrue(try test.query("SELECT name FROM sqlite_master WHERE name = 'marker'").isEmpty,
                      "a table created in Dev must not exist in Test")
        test.close()
    }
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd Core && swift test --filter EnvironmentTests`
Expected: compile FAILURE — `type 'Database' has no member 'resolvedPath'`

- [ ] **Step 3: Write minimal implementation**

Replace the body of `defaultPath()` (keep its doc comment, updating the resolution order note):

```swift
    /// Resolution order: MARKDOWNPRO_DB env var, then the active-environment
    /// pointer file, then Prod (~/Library/Application Support/MarkdownPro/markdownpro.sqlite).
    public static func defaultPath() -> String {
        resolvedPath(envOverride: ProcessInfo.processInfo.environment["MARKDOWNPRO_DB"],
                     supportDir: nil)
    }

    /// Testable core of `defaultPath()`: explicit override first, then the
    /// pointer, then Prod. Injectable so tests use a scratch directory and
    /// a synthetic override without mutating the process environment.
    static func resolvedPath(envOverride: String?, supportDir: URL?) -> String {
        if let override = envOverride, !override.isEmpty {
            return (override as NSString).expandingTildeInPath
        }
        let env = activeEnvironment(supportDir: supportDir)
        return supportDirectory(supportDir).appendingPathComponent(dbFileName(for: env)).path
    }
```

(The old `defaultPath()` also created the directory — `supportDirectory` now does that, so behavior is preserved.)

- [ ] **Step 4: Run the full Core suite (not just the new tests)**

Run: `cd Core && swift test`
Expected: PASS — all existing tests still green (they pass explicit paths, so pointer resolution can't affect them)

- [ ] **Step 5: Commit**

```bash
git add Core/Sources/MarkdownProCore/Database.swift Core/Tests/MarkdownProCoreTests/EnvironmentTests.swift
git commit -m "feat(core): defaultPath resolves MARKDOWNPRO_DB, then environment pointer, then prod"
```

---

### Task 4: `Store.switchEnvironment(_:)` + Prod-only seeding

**Files:**
- Modify: `MarkdownPro/Store.swift` — published props around line 23, `init()` lines 65–90 (seed guard at 71), new method near `refresh()` (line 123)

**Interfaces:**
- Consumes: `Database.activeEnvironment()`, `Database.setActiveEnvironment(_:)`, `Database.open()`, `SQLiteConnection.close()`, existing `refresh()`, `loadSyncEngine()`, `syncNow()`, `knownReviewDocIds`, `syncDebounce`, `syncEngine`, `syncTargetLabel`, `adoptable`, `lastDataVersion`.
- Produces (used by Task 5's UI): `@Published private(set) var activeEnvironment: AppEnvironment` and `func switchEnvironment(_ env: AppEnvironment)` on `Store`.

The app target has no unit tests — verification is build + the end-to-end pass in Task 7. Behavior notes that must hold:
- The 1.5 s poll timer is untouched: `pollForExternalChanges()` reads `repo.db`, which now points at the new connection.
- `knownReviewDocIds` must reset to `nil` so the new environment's review queue doesn't fire a "Proposal ready" toast on the first refresh after a switch.
- Seeding: `init()` currently seeds ANY empty DB. Gate it on Prod or first launch into Dev/Test would create "Getting Started" — violating "Dev/Test start empty".

- [ ] **Step 1: Add the published property**

Below the other `@Published` properties (around line 23):

```swift
    /// Which of the three fixed databases (Prod/Dev/Test) is active.
    /// Shared with the MCP server via the active-environment pointer file.
    @Published private(set) var activeEnvironment: AppEnvironment = Database.activeEnvironment()
```

- [ ] **Step 2: Gate first-run seeding on Prod**

In `init()`, change line 71 from:

```swift
            if try repo.listProjects(includeArchived: true).isEmpty {
```

to:

```swift
            if activeEnvironment == .prod, try repo.listProjects(includeArchived: true).isEmpty {
```

- [ ] **Step 3: Add `switchEnvironment(_:)`**

Add after `refresh()`:

```swift
    /// Switches Prod/Dev/Test: writes the shared pointer file (so the MCP
    /// server follows), reopens the database, and rebuilds all derived
    /// state. No-op if `env` is already active. Never seeds — Dev/Test
    /// stay empty until something writes to them.
    func switchEnvironment(_ env: AppEnvironment) {
        guard env != activeEnvironment else { return }
        do {
            try Database.setActiveEnvironment(env)
        } catch {
            errorMessage = "Could not switch environment: \(error)"
            return
        }
        let newRepo: Repository
        do {
            let db = try Database.open() // re-resolves via the pointer
            newRepo = Repository(db: db)
        } catch {
            // Roll the pointer back so the app and MCP stay on the working DB.
            try? Database.setActiveEnvironment(activeEnvironment)
            errorMessage = "Could not open \(env.rawValue) database: \(error)"
            return
        }
        // Commit the switch: drop sync, swap connections, rebuild state.
        syncDebounce?.invalidate()
        syncDebounce = nil
        syncEngine = nil
        syncTargetLabel = nil
        adoptable = []
        repo?.db.close()
        repo = newRepo
        lastDataVersion = newRepo.db.dataVersion()
        activeEnvironment = env
        knownReviewDocIds = nil // don't toast the new environment's queue
        refresh()
        loadSyncEngine() // each env's sync config lives in its own DB/keychain refs
        syncNow()
    }
```

(New connection is opened **before** the old one closes — different files, so overlap is safe; on failure the old repo keeps working and the pointer is rolled back.)

- [ ] **Step 4: Build**

Run: `xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Debug -derivedDataPath build/DerivedData build`
Expected: BUILD SUCCEEDED

- [ ] **Step 5: Commit**

```bash
git add MarkdownPro/Store.swift
git commit -m "feat(app): environment switching in Store; seed prod only"
```

---

### Task 5: Toolbar Environment menu + sidebar safety badge

**Files:**
- Modify: `MarkdownPro/Views/ContentView.swift` — presentation enums live at top (AppAppearance at lines 11–41); toolbar in `SidebarView.body` at lines 196–221; sidebar `List` starts line 151; `ContentView` selection state at line 46

**Interfaces:**
- Consumes: `store.activeEnvironment`, `store.switchEnvironment(_:)` (Task 4), `AppEnvironment` (Task 2), existing `store` references in `ContentView`/`SidebarView`.
- Produces: UI only — an `AppEnvironment` presentation extension (`label`, `icon`, `badgeColor`), toolbar menu with accessibility id `environmentMenu`, badge with accessibility id `environmentBadge`.

- [ ] **Step 1: Add the presentation extension**

Below the `AppAppearance` enum (after line 41):

```swift
/// View-side presentation for the Core `AppEnvironment` type.
extension AppEnvironment {
    var label: String {
        switch self {
        case .prod: "Prod"
        case .dev: "Dev"
        case .test: "Test"
        }
    }

    var icon: String {
        switch self {
        case .prod: "shippingbox"
        case .dev: "hammer"
        case .test: "testtube.2"
        }
    }

    /// Badge tint for non-Prod environments; Prod renders no badge.
    var badgeColor: Color? {
        switch self {
        case .prod: nil
        case .dev: .orange
        case .test: .purple
        }
    }
}
```

- [ ] **Step 2: Add the toolbar menu**

In `SidebarView`'s `.toolbar { ... }` (lines 196–221), insert a new `ToolbarItem` before the Appearance one, mirroring its `Menu` + inline `Picker` pattern. Appearance binds `@AppStorage` directly; environment needs a custom `Binding` because `activeEnvironment` is `private(set)` and the setter must run `switchEnvironment`:

```swift
            ToolbarItem {
                Menu {
                    Picker("Environment", selection: Binding(
                        get: { store.activeEnvironment },
                        set: { store.switchEnvironment($0) }
                    )) {
                        ForEach(AppEnvironment.allCases, id: \.self) { env in
                            SwiftUI.Label(env.label, systemImage: env.icon).tag(env)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    SwiftUI.Label("Environment", systemImage: store.activeEnvironment.icon)
                }
                .help("Environment: \(store.activeEnvironment.label)")
                .accessibilityIdentifier("environmentMenu")
            }
```

- [ ] **Step 3: Add the safety badge**

The sidebar has no header view (the `List` opens straight into `Section("Overview")` at line 152), so pin the badge above it with a top `safeAreaInset` on the sidebar `List` (attach alongside the existing modifiers near `.listStyle(.sidebar)`, line 195):

```swift
        .safeAreaInset(edge: .top, spacing: 0) {
            if let color = store.activeEnvironment.badgeColor {
                HStack {
                    Text(store.activeEnvironment.label.uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(color))
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .accessibilityIdentifier("environmentBadge")
            }
        }
```

- [ ] **Step 4: Reset stale selection on switch**

`selection` (`@State` in `ContentView`, line 46) can hold a project id that doesn't exist in the new environment. `ContentView` already shows `ContentUnavailableView` for a missing project, but per the spec, clear transient selection. On the view that owns `selection` (inside `ContentView.body`'s modifier chain, near the existing `.alert` at line 116):

```swift
        .onChange(of: store.activeEnvironment) { _, _ in
            selection = .stats
        }
```

- [ ] **Step 5: Build, launch, screenshot**

```bash
xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Debug -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Debug/MarkdownPro.app
```

Verify visually (`screencapture -x shot.png` or XcodeBuildMCP): menu shows Prod/Dev/Test with checkmark on Prod; switching to Dev shows the amber `DEV` pill and an empty board; switching back to Prod restores the real board with no badge.

- [ ] **Step 6: Commit**

```bash
git add MarkdownPro/Views/ContentView.swift
git commit -m "feat(app): environment toolbar menu + DEV/TEST safety badge"
```

---

### Task 6: MCP server follows the pointer per tool call

**Files:**
- Modify: `mcp-server/Sources/markdownpro-mcp/MCPServer.swift` — `repo` property (line 7), `init` (lines 11–13), `callTool` entry (line 104)

**Interfaces:**
- Consumes: `Database.defaultPath()` (Task 3 — re-reads the pointer on every call), `Database.open(path:)`, `SQLiteConnection.close()` (Task 1).
- Produces: no API change — every `tools/call` transparently lands in the currently active environment.

- [ ] **Step 1: Track the open path and add the reopen hook**

Replace lines 7–13:

```swift
    private var repo: Repository
    private var repoPath: String
    private let stdout = FileHandle.standardOutput
    private let stderr = FileHandle.standardError

    init() throws {
        let path = Database.defaultPath()
        repo = Repository(db: try Database.open(path: path))
        repoPath = path
    }
```

Add near `callTool` (line 104):

```swift
    /// The app switches environments by rewriting the active-environment
    /// pointer. Re-resolve it on every tool call so the next request lands
    /// in the same environment as the app — no server restart needed.
    /// (Launching with MARKDOWNPRO_DB set pins the path, so this becomes
    /// a no-op — deliberate, for automated testing.)
    private func reopenIfEnvironmentChanged() throws {
        let path = Database.defaultPath()
        guard path != repoPath else { return }
        let db = try Database.open(path: path) // open new before closing old
        repo.db.close()
        repo = Repository(db: db)
        repoPath = path
        log("switched db: \(path)")
    }
```

Make the first line of `callTool`'s body:

```swift
        try reopenIfEnvironmentChanged()
```

A throw here surfaces through the existing `tools/call` catch (lines 79–84) as an `isError: true` tool result — the server keeps running on the old connection, as the spec requires.

- [ ] **Step 2: Build**

Run: `cd mcp-server && swift build -c release`
Expected: Build complete

- [ ] **Step 3: End-to-end check without touching real data**

The support dir derives from `$HOME`, so a scratch `HOME` isolates everything:

```bash
SCRATCH=$(mktemp -d)
mkdir -p "$SCRATCH/Library/Application Support/MarkdownPro"
printf 'dev' > "$SCRATCH/Library/Application Support/MarkdownPro/active-environment"
{ echo '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_projects","arguments":{}}}'
  sleep 1
  printf 'test' > "$SCRATCH/Library/Application Support/MarkdownPro/active-environment"
  echo '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_projects","arguments":{}}}'
} | env -u MARKDOWNPRO_DB HOME="$SCRATCH" ./mcp-server/.build/release/markdownpro-mcp
ls "$SCRATCH/Library/Application Support/MarkdownPro/"
```

Expected: both calls return empty project lists (no error); stderr logs `switched db: …markdownpro-test.sqlite` after the pointer flip; the directory listing shows **both** `markdownpro-dev.sqlite` and `markdownpro-test.sqlite` (lazy creation of each on first open).

- [ ] **Step 4: Commit**

```bash
git add mcp-server/Sources/markdownpro-mcp/MCPServer.swift
git commit -m "feat(mcp): re-resolve active environment on every tool call"
```

---

### Task 7: Docs + QA checklist

**Files:**
- Modify: `docs/QA_CHECKLIST.md` (append new section), `CLAUDE.md` (DB-location bullet, lines 56–58), `README.md` (DB location paragraph, lines 92–94), `docs/vault/Architecture.md:42`, `docs/vault/MarkdownPro.md:52`, `docs/vault/MCP Server.md:34` (one-line DB-location mentions)

**Interfaces:** none — documentation only.

- [ ] **Step 1: Append the QA section**

Append to `docs/QA_CHECKLIST.md` (matching the `## §N` style and 6-space continuation indent):

```markdown
## §11 Environments (Prod / Dev / Test)

Setup: launch the app normally — **no** `MARKDOWNPRO_DB` in the environment (that
override pins both the app and the MCP server to one file and disables switching).

- [ ] Launch (Prod) — existing projects present, no environment badge, toolbar
      Environment menu shows a checkmark on **Prod**.
- [ ] Switch to **Test** via the toolbar menu → board is empty, purple `TEST`
      pill at the top of the sidebar.
- [ ] In a running Claude Code session, ask Claude to create a task → it appears
      in Test on the next poll, **without** restarting the session (the MCP
      re-reads the pointer per call).
- [ ] Switch back to **Prod** → original projects intact, Test data absent,
      badge gone.
- [ ] Switch to **Dev** → empty board, amber `DEV` pill, independent of Test.
- [ ] Quit and relaunch → the app reopens in the last selected environment.
```

- [ ] **Step 2: Update the stale DB-location docs**

Replace the `CLAUDE.md` bullet ("DB location: …, overridable via `MARKDOWNPRO_DB` …") with:

```markdown
- DB location: `~/Library/Application Support/MarkdownPro/` — three fixed
  environments (`markdownpro.sqlite` = prod, `markdownpro-dev.sqlite`,
  `markdownpro-test.sqlite`) selected by the one-line `active-environment`
  pointer file in the same directory (missing/invalid → prod). `MARKDOWNPRO_DB`
  overrides everything (useful for testing against a scratch DB) — which also
  means the MCP server must be registered *without* it for environment
  switching to follow the app.
```

Apply the same fact (three env files + pointer file, `MARKDOWNPRO_DB` still wins) as a one-sentence amendment wherever `markdownpro.sqlite` is named as *the* database: `README.md:92–94`, `docs/vault/Architecture.md:42`, `docs/vault/MarkdownPro.md:52`, `docs/vault/MCP Server.md:34`.

- [ ] **Step 3: Commit**

```bash
git add docs/QA_CHECKLIST.md CLAUDE.md README.md docs/vault
git commit -m "docs: environment switching (QA §11, DB location)"
```

---

## Final Verification (whole feature)

1. `cd Core && swift test` — full suite green.
2. Build app **and** MCP server; run the Task 6 scripted MCP check.
3. Walk QA `## §11 Environments` end-to-end with the real app + a live Claude Code session (build with `-derivedDataPath build/DerivedData`, launch that binary).
4. Confirm Prod untouched: project count and tasks identical to before the feature branch ran.
5. Use superpowers:requesting-code-review before merging.

**Follow-up recorded on task 45 (post-merge, not part of this plan's code):** switch to the **Test** environment and stage the task-#29 verification data there (a doc reviewed twice with real edits between rounds; a round-1-only doc; a round-2 doc without snapshots), then run #29's testing checklist in Test and mark #29 Done after approval.
