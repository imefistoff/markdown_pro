# Release and Dev Installs Side by Side — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A release build and a dev build of MarkdownPro run on one Mac at once and share nothing — data, settings, Keychain, MCP server.

**Architecture:** A build-phase script stamps `MarkdownProFlavor` into the built `Info.plist`; Core's new `AppFlavor` reads it and owns every Application Support path and the allowed environments. The MCP server is built into the app bundle, so it reads the same key. Versions come from git tags at build time. Signing identity lives in an ignored xcconfig.

**Tech Stack:** Swift 5, SwiftUI (macOS 14), SwiftPM (`Core`, `mcp-server`), Xcode 16 synchronized-folder project (objectVersion 77), bash, PlistBuddy, codesign, notarytool.

**Spec:** `docs/superpowers/specs/2026-09-30-release-dev-split-design.md` — read it before any task.

## Global Constraints

- Release: bundle ID `com.markdownpro.app`, folder `Application Support/MarkdownPro/`, environments `[.prod]`.
- Dev: bundle ID `com.markdownpro.app.dev`, folder `Application Support/MarkdownPro-Dev/`, environments `[.dev, .test]`, default `.dev`.
- Debug configuration = dev flavor; Release configuration = release flavor.
- `PRODUCT_NAME` stays `MarkdownPro` in both; dev sets `CFBundleName`/`CFBundleDisplayName` to `MarkdownPro Dev` at stamp time.
- Missing or unknown `MarkdownProFlavor` → `.dev`. Never release by accident.
- DB file names unchanged: `markdownpro.sqlite`, `markdownpro-dev.sqlite`, `markdownpro-test.sqlite`.
- Overrides keep precedence: `MARKDOWNPRO_DB`, `MARKDOWNPRO_SYNC_ROOT`, `ScratchRun`.
- Hooks read `MARKDOWNPRO_SUPPORT_DIR`, default `$HOME/Library/Application Support/MarkdownPro`.
- Every mutation still goes through `Repository`. No new write path.
- `Label` must be qualified (`SwiftUI.Label` / `MarkdownProCore.Label`).
- Build from a worktree with an explicit `-derivedDataPath` (see `CLAUDE.md`).
- Core tests: `cd Core && swift test`. Never run the XCUITest suite (it seizes the cursor); `build-for-testing` is fine.
- Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>` and reference `(#73)`.

## Review Focus

- A release app whose support folder still holds `active-environment` = `dev` (left by today's app) → must open `markdownpro.sqlite`, not the dev file. Pinned in Task 1.
- The dev app's first launch when `MarkdownPro-Dev/markdownpro-dev.sqlite` already exists (someone ran the move before) → the old file stays put, nothing is overwritten. Pinned in Task 3.
- A database whose `user_version` is higher than the build knows → no write at all, including no `CREATE TABLE IF NOT EXISTS`. Pinned in Task 2 by comparing file bytes.
- A `swift build` run from inside an Xcode Run Script phase inherits Xcode's `SDKROOT`/`CC`/etc. and can fail or build for the wrong SDK → the phase runs it under a scrubbed environment. Pinned in Task 7 by a clean build from an empty derived-data path.
- An `--mcp-config` server named `markdownpro` might *not* override the user-scoped one → dev launches would write to the release board. Measured in Task 6 before the code relies on it.

---

## File Structure

| File | Responsibility |
|---|---|
| `Core/Sources/MarkdownProCore/AppFlavor.swift` (new) | flavor, folder name, environments, support directory |
| `Core/Sources/MarkdownProCore/LegacyDataMove.swift` (new) | one-time move of dev/test DBs into the dev folder |
| `Core/Sources/MarkdownProCore/Database.swift` | flavor-aware resolution; schema guard |
| `Core/Sources/MarkdownProCore/SyncEngine.swift`, `ProjectImporter.swift` | paths via `AppFlavor` |
| `Core/Sources/MarkdownProCore/LaunchScriptBuilder.swift` | optional `--mcp-config` override |
| `MarkdownPro/Store.swift` | data move before open; newer-schema message; dev MCP path into launches |
| `MarkdownPro/Views/ContentView.swift` | environment menu from `flavor.environments` |
| `MarkdownPro/Launch/WarpLauncher.swift`, `Terminal/SessionStatusWatcher.swift`, `Terminal/TerminalSession.swift`, `Views/TaskAttachments.swift` | paths via `AppFlavor`; terminal env var |
| `MarkdownPro/BuildInfo.swift` (new) | reads `MarkdownProBuildLabel` for display |
| `MarkdownPro/Views/AppSettingsView.swift`, `MarkdownPro/MarkdownProApp.swift` | show build label; About panel |
| `MarkdownPro/Hooks/*.sh`, `scripts/test-*.sh` | `MARKDOWNPRO_SUPPORT_DIR` |
| `mcp-server/Sources/markdownpro-mcp/MCPServer.swift` | label as version; newer-schema error per call |
| `Config/Signing.xcconfig`, `Config/Signing.local.xcconfig.example` (new) | signing defaults + local override |
| `scripts/build-phase-embed-mcp.sh`, `scripts/build-phase-stamp.sh` (new) | the two Run Script phases |
| `MarkdownPro.xcodeproj/project.pbxproj`, `project.yml` | configs, phases, xcconfig |
| `scripts/release.sh`, `scripts/install-dev.sh` (new) | release and dev install |
| `README.md`, `CLAUDE.md`, `docs/QA_CHECKLIST.md` | docs, QA §14 |

---

### Task 1: `AppFlavor` and flavor-aware database resolution

**Files:**
- Create: `Core/Sources/MarkdownProCore/AppFlavor.swift`
- Modify: `Core/Sources/MarkdownProCore/Database.swift:12-79`
- Test: `Core/Tests/MarkdownProCoreTests/AppFlavorTests.swift` (new), `Core/Tests/MarkdownProCoreTests/EnvironmentTests.swift`

**Interfaces:**
- Produces:
  - `public enum AppFlavor: String, Sendable { case release, dev }`
  - `public static var current: AppFlavor` (reads `Bundle.main`)
  - `static func from(infoDictionary: [String: Any]?) -> AppFlavor`
  - `public var supportDirectoryName: String`
  - `public var environments: [AppEnvironment]`
  - `public var defaultEnvironment: AppEnvironment`
  - `public static func supportDirectory(for flavor: AppFlavor = .current, root: URL? = nil) -> URL` — `root` defaults to the user's Application Support; creates the directory.
  - `Database.resolvedPath(envOverride:supportDir:flavor:)`, `Database.activeEnvironment(supportDir:flavor:)` — `flavor` defaults to `.current` on the public API only.

- [ ] **Step 1: Write the failing tests**

`Core/Tests/MarkdownProCoreTests/AppFlavorTests.swift`:

```swift
import XCTest
@testable import MarkdownProCore

final class AppFlavorTests: XCTestCase {
    func testFlavorFromInfoDictionary() {
        let cases: [([String: Any]?, AppFlavor)] = [
            (["MarkdownProFlavor": "release"], .release),
            (["MarkdownProFlavor": "dev"], .dev),
            (["MarkdownProFlavor": "Release"], .dev),
            (["MarkdownProFlavor": 1], .dev),
            ([:], .dev),
            (nil, .dev),
        ]
        for (info, expected) in cases {
            XCTAssertEqual(AppFlavor.from(infoDictionary: info), expected, "\(String(describing: info))")
        }
    }

    func testFolderAndEnvironmentsPerFlavor() {
        XCTAssertEqual(AppFlavor.release.supportDirectoryName, "MarkdownPro")
        XCTAssertEqual(AppFlavor.dev.supportDirectoryName, "MarkdownPro-Dev")
        XCTAssertEqual(AppFlavor.release.environments, [.prod])
        XCTAssertEqual(AppFlavor.dev.environments, [.dev, .test])
        XCTAssertEqual(AppFlavor.release.defaultEnvironment, .prod)
        XCTAssertEqual(AppFlavor.dev.defaultEnvironment, .dev)
    }

    func testSupportDirectoryUnderInjectedRoot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mdpro-flavor-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = AppFlavor.supportDirectory(for: .dev, root: root)
        XCTAssertEqual(dir.lastPathComponent, "MarkdownPro-Dev")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path))
    }
}
```

Append to `EnvironmentTests` (and update the existing tests — see Step 3):

```swift
    func testReleaseIgnoresAStaleDevPointer() throws {
        try Database.setActiveEnvironment(.dev, supportDir: scratch)
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch, flavor: .release), .prod)
        XCTAssertEqual(Database.resolvedPath(envOverride: nil, supportDir: scratch, flavor: .release),
                       scratch.appendingPathComponent("markdownpro.sqlite").path)
    }

    func testDevIgnoresAProdPointerAndDefaultsToDev() throws {
        try Database.setActiveEnvironment(.prod, supportDir: scratch)
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch, flavor: .dev), .dev)
        try FileManager.default.removeItem(at: scratch.appendingPathComponent("active-environment"))
        XCTAssertEqual(Database.activeEnvironment(supportDir: scratch, flavor: .dev), .dev)
    }

    func testDevHonoursATestPointer() throws {
        try Database.setActiveEnvironment(.test, supportDir: scratch)
        XCTAssertEqual(Database.resolvedPath(envOverride: nil, supportDir: scratch, flavor: .dev),
                       scratch.appendingPathComponent("markdownpro-test.sqlite").path)
    }
```

- [ ] **Step 2: Run to verify they fail**

Run: `cd Core && swift test --filter 'AppFlavorTests|EnvironmentTests' 2>&1 | tail -20`
Expected: compile failure — `AppFlavor` not found, extra argument `flavor`.

- [ ] **Step 3: Implement**

`Core/Sources/MarkdownProCore/AppFlavor.swift`:

```swift
import Foundation

/// Which install this process belongs to. Stamped into the built Info.plist
/// as `MarkdownProFlavor` by `scripts/build-phase-stamp.sh`. The MCP server
/// sits in the app's `Contents/MacOS`, so `Bundle.main` is the app bundle
/// and it reads the same key.
public enum AppFlavor: String, Sendable {
    case release, dev

    static let infoKey = "MarkdownProFlavor"

    public static var current: AppFlavor { from(infoDictionary: Bundle.main.infoDictionary) }

    /// Anything but an exact `"release"` is dev: a plain `swift build` binary,
    /// a test runner, a typo — none of them may reach the real board.
    static func from(infoDictionary: [String: Any]?) -> AppFlavor {
        (infoDictionary?[infoKey] as? String) == AppFlavor.release.rawValue ? .release : .dev
    }

    public var supportDirectoryName: String {
        switch self {
        case .release: "MarkdownPro"
        case .dev: "MarkdownPro-Dev"
        }
    }

    public var environments: [AppEnvironment] {
        switch self {
        case .release: [.prod]
        case .dev: [.dev, .test]
        }
    }

    public var defaultEnvironment: AppEnvironment { environments[0] }

    public static func supportDirectory(for flavor: AppFlavor = .current, root: URL? = nil) -> URL {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent(flavor.supportDirectoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
```

In `Database.swift`:

- `defaultPath()` calls `resolvedPath(envOverride: …, supportDir: nil, flavor: .current)`.
- `resolvedPath(envOverride:supportDir:flavor:)` — `flavor` has **no** default (tests must say which).
- `supportDirectory(_ override: URL?, flavor: AppFlavor)` returns `override` (creating it) or `AppFlavor.supportDirectory(for: flavor)`.
- `activeEnvironment(supportDir: URL? = nil, flavor: AppFlavor = .current)`: read the pointer as today, then `guard let env = AppEnvironment(rawValue: trimmed), flavor.environments.contains(env) else { return flavor.defaultEnvironment }`.
- `setActiveEnvironment(_:supportDir:)` passes `flavor: .current` to `supportDirectory`.
- Update the doc comments that say "then Prod" to "then the flavor's default".

Update existing `EnvironmentTests` calls: every `resolvedPath(envOverride:supportDir:)` gets `flavor:`; every `activeEnvironment(supportDir:)` gets `flavor:`. Pick the flavor that keeps each test's intent:
- `testMissingPointerDefaultsToProd`, `testEmptyOrGarbagePointerDefaultsToProd` → `flavor: .release`.
- `testPointerToleratesSurroundingWhitespace`, `testSetActiveEnvironmentRoundTrips` (round-trip only `.dev`, `.test` under `.dev`; `.prod` under `.release`), `testEnvVarOverrideWinsOverPointer`, `testEmptyEnvVarIsIgnored`, `testEnvironmentsAreIndependent` → `flavor: .dev`.
- `testPointerSelectsDatabaseFile`: first assertion with `.release` (prod file), second with `.dev` after writing `.test`.

- [ ] **Step 4: Run to verify they pass**

Run: `cd Core && swift test 2>&1 | grep -E "Executed [0-9]+ tests|error:|failed" | tail -3`
Expected: all pass, 0 failures.

- [ ] **Step 5: Commit**

```bash
git add Core/Sources/MarkdownProCore/AppFlavor.swift Core/Sources/MarkdownProCore/Database.swift Core/Tests/MarkdownProCoreTests/AppFlavorTests.swift Core/Tests/MarkdownProCoreTests/EnvironmentTests.swift
git commit -m "feat(core): AppFlavor owns the support folder and allowed environments (#73)"
```

---

### Task 2: Schema guard

**Files:**
- Modify: `Core/Sources/MarkdownProCore/Database.swift` (`migrate`, new error type)
- Test: `Core/Tests/MarkdownProCoreTests/MigrationTests.swift`

**Interfaces:**
- Produces:
  - `public static let schemaVersion = 5` on `Database`
  - `public enum DatabaseError: Error, Equatable, CustomStringConvertible { case newerSchema(found: Int, supported: Int) }` — `description` is the user-facing sentence from the spec.

- [ ] **Step 1: Write the failing tests**

Append to `MigrationTests`:

```swift
    func testNewerSchemaIsRefusedWithoutWriting() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("mdpro-newer-\(UUID().uuidString).sqlite").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let raw = try SQLiteConnection(path: path)
        try raw.execute("PRAGMA user_version = \(Database.schemaVersion + 1)")
        raw.close()
        let before = try Data(contentsOf: URL(fileURLWithPath: path))

        XCTAssertThrowsError(try Database.open(path: path)) { error in
            XCTAssertEqual(error as? DatabaseError,
                           .newerSchema(found: Database.schemaVersion + 1, supported: Database.schemaVersion))
        }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), before)
    }

    func testNewerSchemaMessageNamesBothVersions() {
        let message = DatabaseError.newerSchema(found: 6, supported: 5).description
        XCTAssertEqual(message, "This database was written by a newer MarkdownPro (schema 6; this build knows 5). Update the app.")
    }

    func testSchemaVersionMatchesTheLastMigration() throws {
        let db = try Database.open(path: ":memory:")
        XCTAssertEqual(try db.query("PRAGMA user_version").first?.int("user_version"), Database.schemaVersion)
    }
```

If `:memory:` is not accepted by `Database.open` (it creates the parent directory), use a temp file path instead.

- [ ] **Step 2: Run to verify they fail**

Run: `cd Core && swift test --filter MigrationTests 2>&1 | tail -15`
Expected: compile failure — `schemaVersion`, `DatabaseError` not found.

- [ ] **Step 3: Implement**

In `Database.swift`, above `migrate`:

```swift
    /// The highest `user_version` this build's `migrate` writes. Bump it with
    /// every new migration step.
    public static let schemaVersion = 5
```

At the top of `migrate`, after reading `version`:

```swift
        guard version <= schemaVersion else {
            throw DatabaseError.newerSchema(found: version, supported: schemaVersion)
        }
```

New type in `Database.swift`, below `AppEnvironment`:

```swift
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
```

`SQLiteConnection(path:)` itself may set a journal mode or pragma on open; if the byte-compare test fails because of that, the guard is too late — move the version read before any pragma in `SQLiteConnection.init`/`Database.open`, or compare only the rows (`sqlite_master` + `user_version`) and note why in the test.

- [ ] **Step 4: Run to verify they pass**

Run: `cd Core && swift test 2>&1 | grep -E "Executed [0-9]+ tests|failed" | tail -2`
Expected: 0 failures.

- [ ] **Step 5: Commit**

```bash
git add Core/Sources/MarkdownProCore/Database.swift Core/Tests/MarkdownProCoreTests/MigrationTests.swift
git commit -m "feat(core): refuse a database written by a newer schema (#73)"
```

---

### Task 3: One-time data move and Core paths through `AppFlavor`

**Files:**
- Create: `Core/Sources/MarkdownProCore/LegacyDataMove.swift`
- Modify: `Core/Sources/MarkdownProCore/SyncEngine.swift:92-99`, `Core/Sources/MarkdownProCore/ProjectImporter.swift:40-45`
- Test: `Core/Tests/MarkdownProCoreTests/LegacyDataMoveTests.swift` (new)

**Interfaces:**
- Consumes: `AppFlavor.supportDirectory(for:root:)`, `Database.dbFileName(for:)`, `Database.pointerFileName`.
- Produces: `public enum LegacyDataMove { public static func run(root: URL? = nil) -> [String] }` — returns a log line per skipped file (empty when all moved or nothing to do).

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import MarkdownProCore

final class LegacyDataMoveTests: XCTestCase {
    private var root: URL!
    private var legacy: URL { root.appendingPathComponent("MarkdownPro") }
    private var dev: URL { root.appendingPathComponent("MarkdownPro-Dev") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("mdpro-move-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func write(_ name: String, in dir: URL, _ body: String) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(body.utf8).write(to: dir.appendingPathComponent(name))
    }

    private func read(_ name: String, in dir: URL) -> String? {
        (try? Data(contentsOf: dir.appendingPathComponent(name))).map { String(decoding: $0, as: UTF8.self) }
    }

    func testMovesDevAndTestDatabasesWithSidecars() throws {
        for name in ["markdownpro-dev.sqlite", "markdownpro-dev.sqlite-wal", "markdownpro-dev.sqlite-shm",
                     "markdownpro-test.sqlite", "markdownpro-test.sqlite-wal"] {
            try write(name, in: legacy, name)
        }
        XCTAssertEqual(LegacyDataMove.run(root: root), [])
        for name in ["markdownpro-dev.sqlite", "markdownpro-dev.sqlite-wal", "markdownpro-dev.sqlite-shm",
                     "markdownpro-test.sqlite", "markdownpro-test.sqlite-wal"] {
            XCTAssertEqual(read(name, in: dev), name)
            XCTAssertNil(read(name, in: legacy))
        }
    }

    func testNeverTouchesTheProdDatabase() throws {
        try write("markdownpro.sqlite", in: legacy, "prod")
        _ = LegacyDataMove.run(root: root)
        XCTAssertEqual(read("markdownpro.sqlite", in: legacy), "prod")
        XCTAssertNil(read("markdownpro.sqlite", in: dev))
    }

    func testExistingDestinationIsNeverOverwritten() throws {
        try write("markdownpro-dev.sqlite", in: legacy, "old")
        try write("markdownpro-dev.sqlite", in: dev, "new")
        let log = LegacyDataMove.run(root: root)
        XCTAssertEqual(read("markdownpro-dev.sqlite", in: dev), "new")
        XCTAssertEqual(read("markdownpro-dev.sqlite", in: legacy), "old")
        XCTAssertEqual(log.count, 1)
    }

    func testRemovesTheLegacyPointer() throws {
        try write("active-environment", in: legacy, "dev")
        _ = LegacyDataMove.run(root: root)
        XCTAssertNil(read("active-environment", in: legacy))
    }

    func testSecondRunIsANoOp() throws {
        try write("markdownpro-test.sqlite", in: legacy, "t")
        _ = LegacyDataMove.run(root: root)
        XCTAssertEqual(LegacyDataMove.run(root: root), [])
        XCTAssertEqual(read("markdownpro-test.sqlite", in: dev), "t")
    }

    func testNoLegacyFolderIsFine() throws {
        try FileManager.default.removeItem(at: legacy)
        XCTAssertEqual(LegacyDataMove.run(root: root), [])
    }
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `cd Core && swift test --filter LegacyDataMoveTests 2>&1 | tail -5`
Expected: compile failure — `LegacyDataMove` not found.

- [ ] **Step 3: Implement**

```swift
import Foundation

/// Before the release/dev split, one folder held all three databases. The dev
/// install takes its two with it on first launch. Prod is never touched, and a
/// destination that already exists is never overwritten — the file is left
/// where it is and reported.
public enum LegacyDataMove {
    static let sidecarSuffixes = ["", "-wal", "-shm"]

    @discardableResult
    public static func run(root: URL? = nil) -> [String] {
        let legacy = AppFlavor.supportDirectory(for: .release, root: root)
        let target = AppFlavor.supportDirectory(for: .dev, root: root)
        var skipped: [String] = []
        for env in AppFlavor.dev.environments {
            for suffix in sidecarSuffixes {
                let name = Database.dbFileName(for: env) + suffix
                skipped += move(name, from: legacy, to: target)
            }
        }
        try? FileManager.default.removeItem(at: legacy.appendingPathComponent(Database.pointerFileName))
        return skipped
    }

    private static func move(_ name: String, from source: URL, to target: URL) -> [String] {
        let from = source.appendingPathComponent(name)
        let to = target.appendingPathComponent(name)
        let fm = FileManager.default
        guard fm.fileExists(atPath: from.path) else { return [] }
        guard !fm.fileExists(atPath: to.path) else { return ["kept \(from.path): \(to.path) already exists"] }
        do {
            try fm.moveItem(at: from, to: to)
            return []
        } catch {
            return ["could not move \(from.path): \(error)"]
        }
    }
}
```

Note: `AppFlavor.supportDirectory(for: .release, root:)` creates `MarkdownPro/` if it is missing. That is harmless; `testNoLegacyFolderIsFine` only asserts the result.

Route the Core paths:
- `SyncEngine.managedDocumentsRoot`: keep the `MARKDOWNPRO_SYNC_ROOT` branch; else `AppFlavor.supportDirectory().appendingPathComponent("Synced", isDirectory: true)`.
- `ProjectImporter.defaultDocumentsDirectory()`: `AppFlavor.supportDirectory().appendingPathComponent("Imported", isDirectory: true)`.

- [ ] **Step 4: Run to verify they pass**

Run: `cd Core && swift test 2>&1 | grep -E "Executed [0-9]+ tests|failed" | tail -2`
Expected: 0 failures.

- [ ] **Step 5: Commit**

```bash
git add Core/Sources/MarkdownProCore/LegacyDataMove.swift Core/Sources/MarkdownProCore/SyncEngine.swift Core/Sources/MarkdownProCore/ProjectImporter.swift Core/Tests/MarkdownProCoreTests/LegacyDataMoveTests.swift
git commit -m "feat(core): move dev/test databases to the dev folder once; Core paths via AppFlavor (#73)"
```

---

### Task 4: App paths, environment menu, newer-schema message, terminal env var

**Files:**
- Modify: `MarkdownPro/Store.swift:82-93` (init), `:166-200` (`switchEnvironment` unchanged except messages)
- Modify: `MarkdownPro/Views/ContentView.swift:340-358`
- Modify: `MarkdownPro/Launch/WarpLauncher.swift:16-17`, `MarkdownPro/Terminal/SessionStatusWatcher.swift:12-14`, `MarkdownPro/Views/TaskAttachments.swift:9-11`, `MarkdownPro/Terminal/TerminalSession.swift:255-266`

**Interfaces:**
- Consumes: `AppFlavor.current`, `AppFlavor.supportDirectory(for:root:)`, `LegacyDataMove.run(root:)`, `DatabaseError`.

- [ ] **Step 1: Paths**

Replace each hard-coded folder:

```swift
// WarpLauncher.launch
let launchDir = AppFlavor.supportDirectory().appendingPathComponent("launch", isDirectory: true)

// SessionStatusWatcher
static let directory = AppFlavor.supportDirectory().appendingPathComponent("sessions", isDirectory: true)

// TaskAttachments.directory(taskId:)
AppFlavor.supportDirectory().appendingPathComponent("attachments/task-\(taskId)", isDirectory: true)
```

Add `import MarkdownProCore` where a file lacks it.

Then check nothing else hard-codes the folder:
Run: `grep -rn '"MarkdownPro/\|"MarkdownPro"' MarkdownPro Core/Sources mcp-server/Sources`
Expected: only `AppFlavor.swift`.

- [ ] **Step 2: Terminal env var**

In `TerminalSession.environment(sessionID:)` add, next to `MARKDOWNPRO_SESSION`:

```swift
        environment["MARKDOWNPRO_SUPPORT_DIR"] = AppFlavor.supportDirectory().path
```

Extend its doc comment: the hook scripts write status and read the board under this folder, so a terminal belongs to the app that opened it.

- [ ] **Step 3: Data move and newer-schema message in `Store.init`**

At the start of `init()`, before `Database.open()`:

```swift
        if AppFlavor.current == .dev, !ScratchRun.isActive {
            for line in LegacyDataMove.run() { NSLog("MarkdownPro: %@", line) }
        }
```

In the `catch`, show the guard's own sentence rather than a wrapped one:

```swift
        } catch let error as DatabaseError {
            errorMessage = error.description
        } catch {
            errorMessage = "Could not open database: \(error)"
        }
```

Apply the same two-branch catch to the `Database.open()` inside `switchEnvironment`, keeping its pointer rollback.

The first-run seed stays gated on `.prod`, which now only the release flavor reaches — no change.

- [ ] **Step 4: Environment menu**

In `ContentView`, the toolbar item condition becomes `if !store.environmentPinned, AppFlavor.current.environments.count > 1`, and the `ForEach` iterates `AppFlavor.current.environments` instead of `AppEnvironment.allCases`.

- [ ] **Step 5: Build**

Run: `xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Debug -derivedDataPath .build-xcode build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)"`
Expected: `BUILD SUCCEEDED`.

- [ ] **Step 6: Commit**

```bash
git add MarkdownPro
git commit -m "feat(app): per-flavor folders, environment menu and newer-schema message (#73)"
```

---

### Task 5: Hooks read `MARKDOWNPRO_SUPPORT_DIR`

**Files:**
- Modify: `MarkdownPro/Hooks/session-status.sh:22`, `MarkdownPro/Hooks/session-briefing.sh:10`
- Test: `scripts/test-session-status.sh`, `scripts/test-session-briefing.sh`

- [ ] **Step 1: Write the failing tests**

In `scripts/test-session-status.sh`, before the summary, add:

```bash
# N: MARKDOWNPRO_SUPPORT_DIR redirects the status file to that folder
custom="${sandbox}/custom-support"
HOME="$sandbox" MARKDOWNPRO_SUPPORT_DIR="$custom" MARKDOWNPRO_SESSION="$session" "$hook" idle
actual="$(cut -d' ' -f1 < "${custom}/sessions/${session}.status" 2>/dev/null)"
[ "$actual" = "idle" ] && pass "support dir override" || fail "support dir override" "idle" "$actual"
```

In `scripts/test-session-briefing.sh`, add a case that builds a database with `make_db` inside a custom folder (not under `$HOME/Library/...`), runs the hook with `MARKDOWNPRO_SUPPORT_DIR` pointing there, and asserts the briefing lists that database's task. Follow the file's existing `make_db` / `run_hook` helpers; read them first and mirror an existing positive case exactly, changing only where the database lives and adding the env var to the `run_hook` invocation.

- [ ] **Step 2: Run to verify they fail**

Run: `bash scripts/test-session-status.sh | tail -3; bash scripts/test-session-briefing.sh | tail -3`
Expected: the two new cases FAIL.

- [ ] **Step 3: Implement**

`session-status.sh`:

```bash
directory="${MARKDOWNPRO_SUPPORT_DIR:-${HOME}/Library/Application Support/MarkdownPro}/sessions"
```

`session-briefing.sh`:

```bash
support_dir="${MARKDOWNPRO_SUPPORT_DIR:-${HOME}/Library/Application Support/MarkdownPro}"
```

Update the `resolve_database` comment: it mirrors `Database.resolvedPath` for whichever folder it is given; the release folder has no pointer after the dev app's first launch, so it resolves to Prod.

- [ ] **Step 4: Run to verify they pass**

Run: `bash scripts/test-session-status.sh | tail -1; bash scripts/test-session-briefing.sh | tail -1`
Expected: both report all passed.

- [ ] **Step 5: Reinstall the live hooks**

The installed copies are what Claude Code runs. Check where `~/.claude/settings.json` points each hook (`grep -n "session-status\|session-briefing" ~/.claude/settings.json`) and copy the updated scripts over those paths.

- [ ] **Step 6: Commit**

```bash
git add MarkdownPro/Hooks scripts/test-session-status.sh scripts/test-session-briefing.sh
git commit -m "feat(hooks): honour MARKDOWNPRO_SUPPORT_DIR (#73)"
```

---

### Task 6: Dev-app launches talk to the dev board

**Files:**
- Modify: `Core/Sources/MarkdownProCore/LaunchScriptBuilder.swift:74-182`
- Modify: `MarkdownPro/Store.swift` (`beginLaunch`, `beginDiscussion`, `discussionScript`)
- Test: `Core/Tests/MarkdownProCoreTests/LaunchTests.swift`

**Interfaces:**
- Produces: a trailing parameter `mcpServerPath: String? = nil` on `LaunchScriptBuilder.script(task:document:settings:)` and `discussionScript(task:settings:sessionKind:)`; `static func mcpConfigArgument(serverPath: String) -> String` (the shell-quoted JSON).

- [ ] **Step 1: Measure the override (no code yet)**

Build the MCP server (`cd mcp-server && swift build -c release`). In a scratch directory run:

```bash
claude --mcp-config '{"mcpServers":{"markdownpro":{"command":"/usr/bin/false"}}}' -p "Run /mcp and report the command of the markdownpro server" 2>&1 | tail -5
claude mcp list 2>&1 | grep markdownpro
```

If `-p` cannot show it, run an interactive `claude --mcp-config '…'`, type `/mcp`, read the markdownpro entry, quit. Record in the plan's execution notes which command wins.

- If the `--mcp-config` entry wins: continue with `--mcp-config` alone.
- If the user-scoped entry wins: every flag string below also gets ` --strict-mcp-config`, and the test in Step 2 asserts it.

- [ ] **Step 2: Write the failing tests**

Append to `LaunchTests` (use the file's existing task/settings/document builders):

```swift
    func testNoMCPOverrideByDefault() throws {
        let script = try LaunchScriptBuilder.discussionScript(task: sampleTask(), settings: sampleSettings())
        XCTAssertFalse(script.command.contains("--mcp-config"))
    }

    func testDevLaunchPointsMarkdownproAtTheGivenServer() throws {
        let path = "/Users/me/Applications/MarkdownPro Dev.app/Contents/MacOS/markdownpro-mcp"
        for script in [
            try LaunchScriptBuilder.discussionScript(task: sampleTask(), settings: sampleSettings(), mcpServerPath: path),
            try LaunchScriptBuilder.script(task: sampleTask(), document: samplePlan(), settings: sampleSettings(), mcpServerPath: path),
        ] {
            XCTAssertTrue(script.command.contains("--mcp-config " + LaunchScriptBuilder.mcpConfigArgument(serverPath: path)))
        }
    }

    func testMCPConfigArgumentIsOneShellWordOfValidJSON() throws {
        let path = "/tmp/it's here/markdownpro-mcp"
        let arg = LaunchScriptBuilder.mcpConfigArgument(serverPath: path)
        XCTAssertTrue(arg.hasPrefix("'") && arg.hasSuffix("'"))
        let json = try XCTUnwrap(unquoteSingle(arg).data(using: .utf8))
        let object = try JSONSerialization.jsonObject(with: json) as? [String: [String: [String: String]]]
        XCTAssertEqual(object?["mcpServers"]?["markdownpro"]?["command"], path)
    }
```

Name the builders after what `LaunchTests` already has (read the file); add `unquoteSingle(_:)` as a private helper in the test file that reverses `shellQuoted` (`'…'` with `'\''` for each quote).

- [ ] **Step 3: Run to verify they fail**

Run: `cd Core && swift test --filter LaunchTests 2>&1 | tail -5`
Expected: compile failure — extra argument `mcpServerPath`.

- [ ] **Step 4: Implement**

Both builders build `command` the same way today; extract that into one helper and use it from both:

```swift
    static func claudeCommand(worktreeSlug: String?, preset: PermissionPreset, mcpServerPath: String?) -> String {
        var command = "exec claude"
        if let slug = worktreeSlug { command += " -w \(shellQuoted(slug))" }
        if let path = mcpServerPath { command += " --mcp-config \(mcpConfigArgument(serverPath: path))" }
        command += " --permission-mode \(preset.rawValue) \"$PROMPT\""
        return command
    }

    /// Declares a server under the name every skill and prompt uses, so a
    /// session launched from the dev app reaches the dev board.
    static func mcpConfigArgument(serverPath: String) -> String {
        let config = ["mcpServers": ["markdownpro": ["command": serverPath]]]
        let data = try! JSONSerialization.data(withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes])
        return shellQuoted(String(decoding: data, as: UTF8.self))
    }
```

(`try!` is safe: the dictionary holds only strings.) Add `mcpServerPath: String? = nil` as the last parameter of both public builders and pass it through.

In `Store`, add:

```swift
    /// The dev app's own bundled server, so its launches reach the dev board.
    /// Nil for release, whose sessions use the registered `markdownpro`.
    private var launchMCPServerPath: String? {
        guard AppFlavor.current == .dev else { return nil }
        return Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/markdownpro-mcp").path
    }
```

and pass `mcpServerPath: launchMCPServerPath` in `beginLaunch`, `beginDiscussion` and `discussionScript(for:roundTable:)`.

- [ ] **Step 5: Run to verify they pass**

Run: `cd Core && swift test 2>&1 | grep -E "Executed [0-9]+ tests|failed" | tail -2`, then the Debug build command from Task 4 Step 5.
Expected: 0 failures; `BUILD SUCCEEDED`.

- [ ] **Step 6: Commit**

```bash
git add Core/Sources/MarkdownProCore/LaunchScriptBuilder.swift Core/Tests/MarkdownProCoreTests/LaunchTests.swift MarkdownPro/Store.swift
git commit -m "feat(launch): dev-app sessions reach the dev board through --mcp-config (#73)"
```

---

### Task 7: Build phases, signing config, build label, MCP version and schema error

**Files:**
- Create: `Config/Signing.xcconfig`, `Config/Signing.local.xcconfig.example`, `scripts/build-phase-embed-mcp.sh`, `scripts/build-phase-stamp.sh`, `MarkdownPro/BuildInfo.swift`
- Modify: `MarkdownPro.xcodeproj/project.pbxproj`, `.gitignore`, `MarkdownPro/Views/AppSettingsView.swift`, `MarkdownPro/MarkdownProApp.swift`, `mcp-server/Sources/markdownpro-mcp/MCPServer.swift`

**Interfaces:**
- Produces: `enum BuildInfo { static var label: String }` (app target), Info.plist keys `MarkdownProFlavor`, `MarkdownProBuildLabel`.

- [ ] **Step 1: Signing xcconfig**

`Config/Signing.xcconfig`:

```
// Committed defaults: ad-hoc signing, so a fresh clone builds anywhere.
// Each Mac overrides these in the ignored Signing.local.xcconfig.
CODE_SIGN_STYLE = Automatic
CODE_SIGN_IDENTITY = -
DEVELOPMENT_TEAM =

#include? "Signing.local.xcconfig"
```

`Config/Signing.local.xcconfig.example`:

```
// Copy to Signing.local.xcconfig (ignored) and fill in your team.
DEVELOPMENT_TEAM = ABCDE12345
CODE_SIGN_IDENTITY = Apple Development
```

`.gitignore`: add `Config/Signing.local.xcconfig` and `build/`.

- [ ] **Step 2: Embed-MCP script**

`scripts/build-phase-embed-mcp.sh` (chmod +x):

```bash
#!/bin/bash
# Xcode Run Script phase: builds markdownpro-mcp and puts it inside the app,
# signed with the app's identity. Xcode signs the app bundle, not extra
# executables in Contents/MacOS, so this phase signs it itself.
set -euo pipefail

package="${SRCROOT}/mcp-server"
destination="${TARGET_BUILD_DIR}/${EXECUTABLE_FOLDER_PATH}/markdownpro-mcp"

# Xcode exports SDKROOT, CC, LD and friends for the app target; SwiftPM
# picks them up and builds for the wrong target or fails. Start clean.
/usr/bin/env -i HOME="$HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
  DEVELOPER_DIR="${DEVELOPER_DIR}" \
  xcrun swift build -c release --package-path "$package" ${MCP_SWIFT_BUILD_FLAGS:-}

bin_dir="$(/usr/bin/env -i HOME="$HOME" PATH="/usr/bin:/bin" DEVELOPER_DIR="${DEVELOPER_DIR}" \
  xcrun swift build -c release --package-path "$package" ${MCP_SWIFT_BUILD_FLAGS:-} --show-bin-path)"

cp -f "${bin_dir}/markdownpro-mcp" "$destination"

identity="${EXPANDED_CODE_SIGN_IDENTITY:--}"
[ -n "$identity" ] || identity="-"
# Notarization needs a secure timestamp; ad-hoc and dev signing must not wait on the network.
timestamp="--timestamp=none"
if [ "$CONFIGURATION" = "Release" ] && [ "$identity" != "-" ]; then timestamp="--timestamp"; fi
codesign --force --options runtime "$timestamp" --sign "$identity" "$destination"
```

`MCP_SWIFT_BUILD_FLAGS` lets `release.sh` pass `--arch arm64 --arch x86_64`.

- [ ] **Step 3: Stamp script**

`scripts/build-phase-stamp.sh` (chmod +x):

```bash
#!/bin/bash
# Xcode Run Script phase: writes flavor, version and build label into the
# built Info.plist. The source plist is generated, so nothing in git changes.
set -euo pipefail

plist="${TARGET_BUILD_DIR}/${INFOPLIST_PATH}"
buddy=/usr/libexec/PlistBuddy
git_in_repo() { git -C "$SRCROOT" "$@" 2>/dev/null; }

set_key() {  # key type value
  "$buddy" -c "Set :$1 $3" "$plist" 2>/dev/null || "$buddy" -c "Add :$1 $2 $3" "$plist"
}

tag="$(git_in_repo describe --tags --abbrev=0 --match 'v[0-9]*' || true)"
version="${tag#v}"
[ -n "$version" ] || version="0.0.0"
build="$(git_in_repo rev-list --count HEAD || echo 0)"
hash="$(git_in_repo rev-parse --short HEAD || echo unknown)"
dirty=""
[ -z "$(git_in_repo status --porcelain || true)" ] || dirty="+dirty"

flavor="${MARKDOWNPRO_FLAVOR:-dev}"
if [ "$flavor" = "release" ]; then
  label="${version} (${build})"
else
  IFS=. read -r major minor _ <<< "$version"
  label="${major}.$(( ${minor:-0} + 1 )).0-dev · ${hash}${dirty}"
  set_key CFBundleName string "MarkdownPro Dev"
  set_key CFBundleDisplayName string "MarkdownPro Dev"
fi

set_key MarkdownProFlavor string "$flavor"
set_key CFBundleShortVersionString string "$version"
set_key CFBundleVersion string "$build"
set_key MarkdownProBuildLabel string "$label"
```

- [ ] **Step 4: Project file**

Edit `MarkdownPro.xcodeproj/project.pbxproj` by hand (new IDs `AA000000000000000000002E` onward — confirm unused with grep):

1. `PBXFileReference` for `Config/Signing.xcconfig` (`lastKnownFileType = text.xcconfig; path = Config/Signing.xcconfig; sourceTree = "<group>";`), added to the main group's children.
2. `baseConfigurationReference` to it on the **app target's** Debug (`AA0000000000000000000011`) and Release (`AA0000000000000000000012`) configurations.
3. In both app configurations: remove `CODE_SIGN_IDENTITY` and `CODE_SIGN_STYLE` (the xcconfig owns them — a target-level value would override it); remove `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`; set `ENABLE_HARDENED_RUNTIME = YES`, `ENABLE_USER_SCRIPT_SANDBOXING = NO`.
4. Debug only: `PRODUCT_BUNDLE_IDENTIFIER = com.markdownpro.app.dev; MARKDOWNPRO_FLAVOR = dev;`. Release: `MARKDOWNPRO_FLAVOR = release;` (bundle ID unchanged).
5. Two `PBXShellScriptBuildPhase` objects appended to the app target's `buildPhases` after Resources:
   - "Embed MCP server": `shellScript = "\"$SRCROOT/scripts/build-phase-embed-mcp.sh\"\n";`, `inputPaths` = `$(SRCROOT)/scripts/build-phase-embed-mcp.sh`, `inputFileListPaths` empty; `outputPaths` = `$(TARGET_BUILD_DIR)/$(EXECUTABLE_FOLDER_PATH)/markdownpro-mcp`; `alwaysOutOfDate = 1` (SwiftPM does its own incremental check, and Xcode cannot see Core/mcp-server sources as inputs of a folder).
   - "Stamp version": `shellScript = "\"$SRCROOT/scripts/build-phase-stamp.sh\"\n";`, `alwaysOutOfDate = 1`, no inputs/outputs.

The UI-test target keeps its own signing settings and is untouched except that its `TEST_TARGET_NAME` host is now `com.markdownpro.app.dev` in Debug — nothing references the bundle ID string in `MarkdownProUITests`; confirm with `grep -rn "com.markdownpro" MarkdownProUITests`.

- [ ] **Step 5: Build label in the app**

`MarkdownPro/BuildInfo.swift`:

```swift
import Foundation

/// The human-readable build, stamped by scripts/build-phase-stamp.sh.
enum BuildInfo {
    static var label: String {
        Bundle.main.object(forInfoDictionaryKey: "MarkdownProBuildLabel") as? String ?? "unstamped"
    }
}
```

`AppSettingsView`: add at the bottom of the `VStack`, after the Skills section:

```swift
            Divider()
            LabeledContent("Version", value: BuildInfo.label)
                .accessibilityIdentifier("buildLabel")
```

`MarkdownProApp`: add to `.commands`:

```swift
            CommandGroup(replacing: .appInfo) {
                Button("About MarkdownPro") {
                    NSApplication.shared.orderFrontStandardAboutPanel(options: [
                        .applicationVersion: BuildInfo.label,
                        .version: "",
                    ])
                }
            }
```

- [ ] **Step 6: MCP server — label and schema error**

In `MCPServer`:

1. `serverInfo` version: `Bundle.main.object(forInfoDictionaryKey: "MarkdownProBuildLabel") as? String ?? "dev (unbundled)"`.
2. Opening must not kill the server on a newer schema. Change the stored `repo: Repository` to `openRepo: Repository?` and `repoPath: String` to `openPath: String?`. `init()` no longer throws: it calls `try? openCurrentDatabase()`.
3. Replace `reopenIfEnvironmentChanged()` with:

```swift
    /// Re-resolves the database on every call: the app switches environments
    /// by rewriting the pointer, and a database refused for a newer schema
    /// must keep being refused — with the reason — on every call, not only
    /// the first.
    @discardableResult
    private func openCurrentDatabase() throws -> Repository {
        let path = Database.defaultPath()
        if let openRepo, path == openPath { return openRepo }
        let repo = Repository(db: try Database.open(path: path)) // open new before closing old
        openRepo?.db.close()
        openRepo = repo
        openPath = path
        log("db: \(path)")
        return repo
    }
```

4. First line of `callTool`: `let repo = try openCurrentDatabase()`. The existing `repo.` references in its body now bind to this local. Any other method that used the stored `repo` (grep `repo\.` outside `callTool`) takes a `repo` parameter instead.
5. `run()`'s start log prints `Database.defaultPath()` and the flavor: `log("markdownpro-mcp started (\(AppFlavor.current.rawValue)), db: \(Database.defaultPath())")`.
6. `main.swift`: `MCPServer()` no longer throws; drop the `do/catch`.

The error text reaches Claude through the existing `catch` in `tools/call` (`"Error: \(error)"`), which prints `DatabaseError.description`.

- [ ] **Step 7: Verify the builds**

```bash
rm -rf build/verify
xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Debug -derivedDataPath build/verify build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)"
xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Release -derivedDataPath build/verify build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)"
for c in Debug Release; do
  app="build/verify/Build/Products/$c/MarkdownPro.app"
  for k in MarkdownProFlavor CFBundleIdentifier CFBundleName CFBundleShortVersionString CFBundleVersion MarkdownProBuildLabel; do
    printf '%s %s = %s\n' "$c" "$k" "$(/usr/libexec/PlistBuddy -c "Print :$k" "$app/Contents/Info.plist")"
  done
  codesign --verify --strict "$app/Contents/MacOS/markdownpro-mcp" && echo "$c mcp signed"
  echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' | "$app/Contents/MacOS/markdownpro-mcp" 2>&1 | head -3
done
xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -derivedDataPath build/verify build-for-testing 2>&1 | grep -E "error:|TEST BUILD (SUCCEEDED|FAILED)"
```

Expected: both `BUILD SUCCEEDED`; Debug shows `dev`, `com.markdownpro.app.dev`, `MarkdownPro Dev`, label `0.1.0-dev · <hash>[+dirty]`; Release shows `release`, `com.markdownpro.app`, `MarkdownPro`, label `0.0.0 (<count>)`; both `mcp signed`; each server's stderr says `started (dev)` / `started (release)` and a db path under the matching folder; its `initialize` reply carries the label; `TEST BUILD SUCCEEDED`.

**Don't run the Release server against a real folder while the old app is open elsewhere** — it only initializes, it writes nothing; the smoke check above sends `initialize` only.

- [ ] **Step 8: Commit**

```bash
git add Config scripts/build-phase-embed-mcp.sh scripts/build-phase-stamp.sh MarkdownPro.xcodeproj/project.pbxproj .gitignore MarkdownPro/BuildInfo.swift MarkdownPro/Views/AppSettingsView.swift MarkdownPro/MarkdownProApp.swift mcp-server/Sources/markdownpro-mcp
git commit -m "build: bundle the MCP server, stamp flavor and version, signing via xcconfig (#73)"
```

---

### Task 8: `project.yml` parity

**Files:**
- Modify: `project.yml`

- [ ] **Step 1: Bring it level**

Rewrite `project.yml` so XcodeGen produces what `project.pbxproj` now has:

- `configFiles` for the app target: `Debug: Config/Signing.xcconfig`, `Release: Config/Signing.xcconfig`.
- app `settings.base`: drop `CODE_SIGN_IDENTITY`, `CODE_SIGN_STYLE`, `MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`; set `ENABLE_HARDENED_RUNTIME: YES`, `ENABLE_USER_SCRIPT_SANDBOXING: NO`.
- app `settings.configs`: `Debug: {PRODUCT_BUNDLE_IDENTIFIER: com.markdownpro.app.dev, MARKDOWNPRO_FLAVOR: dev}`, `Release: {MARKDOWNPRO_FLAVOR: release}`.
- app `postBuildScripts` (they run after Resources and before code signing) with `name: Embed MCP server` (`script: '"$SRCROOT/scripts/build-phase-embed-mcp.sh"'`, `outputFiles: ["$(TARGET_BUILD_DIR)/$(EXECUTABLE_FOLDER_PATH)/markdownpro-mcp"]`, `basedOnDependencyAnalysis: false`) and `name: Stamp version` (`basedOnDependencyAnalysis: false`).
- a `MarkdownProUITests` target: `type: bundle.ui-testing`, `platform: macOS`, `sources: [MarkdownProUITests]`, `dependencies: [{target: MarkdownPro}]`, `settings.base: {PRODUCT_BUNDLE_IDENTIFIER: com.markdownpro.app.uitests, TEST_TARGET_NAME: MarkdownPro, GENERATE_INFOPLIST_FILE: YES, CODE_SIGN_IDENTITY: "-"}`.
- a `schemes` entry for `MarkdownPro` with `build` of both targets and `test` of `MarkdownProUITests`.

Keep the SwiftTerm pin and its comment unchanged.

- [ ] **Step 2: Verify in a scratch copy**

```bash
command -v xcodegen >/dev/null || brew install xcodegen
scratch="$(mktemp -d)"; git ls-files -z | xargs -0 -I{} rsync -R {} "$scratch"/ ; cd "$scratch"
rm -rf MarkdownPro.xcodeproj && xcodegen generate
xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Debug -derivedDataPath build/v build-for-testing 2>&1 | grep -E "error:|TEST BUILD (SUCCEEDED|FAILED)"
/usr/libexec/PlistBuddy -c "Print :MarkdownProFlavor" build/v/Build/Products/Debug/MarkdownPro.app/Contents/Info.plist
ls build/v/Build/Products/Debug/MarkdownPro.app/Contents/MacOS/
grep -c "func test" MarkdownProUITests/*.swift
```

Expected: `TEST BUILD SUCCEEDED`, `dev`, both executables listed, 9 or more UI tests compiled. If `brew` is unavailable, say so in the report and skip — do not mark the task done on an unverified claim.

- [ ] **Step 3: Commit**

```bash
git add project.yml
git commit -m "build: project.yml matches the Xcode project again, UI tests included (#73)"
```

---

### Task 9: Release and dev-install scripts, docs, QA §14

**Files:**
- Create: `scripts/release.sh`, `scripts/install-dev.sh`, `Config/ExportOptions.plist`
- Modify: `README.md`, `CLAUDE.md`, `docs/QA_CHECKLIST.md`

- [ ] **Step 1: `scripts/install-dev.sh`** (chmod +x)

```bash
#!/bin/bash
# Builds the dev app and installs it at a fixed path, so markdownpro-dev is
# registered once and stays valid across rebuilds.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
derived="${repo_root}/build/dev"
target="${HOME}/Applications/MarkdownPro Dev.app"

xcodebuild -project "${repo_root}/MarkdownPro.xcodeproj" -scheme MarkdownPro \
  -configuration Debug -derivedDataPath "$derived" build | grep -E "error:|BUILD (SUCCEEDED|FAILED)"

osascript -e 'tell application id "com.markdownpro.app.dev" to quit' 2>/dev/null || true
mkdir -p "${HOME}/Applications"
rm -rf "$target"
ditto "${derived}/Build/Products/Debug/MarkdownPro.app" "$target"

echo "Installed: $target"
echo "Register once:"
echo "  claude mcp add -s user markdownpro-dev -- \"$target/Contents/MacOS/markdownpro-mcp\""
```

- [ ] **Step 2: `scripts/release.sh`** (chmod +x) and `Config/ExportOptions.plist`

`Config/ExportOptions.plist`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>developer-id</string>
    <key>signingStyle</key>
    <string>automatic</string>
</dict>
</plist>
```

`scripts/release.sh`:

```bash
#!/bin/bash
# Builds, signs (Developer ID), notarizes and packages a release.
# Run on the Mac that holds the paid account's Developer ID certificate.
#
# Needs: HEAD exactly on a v* tag, a clean tree, Signing.local.xcconfig with
# the paid team, and a notarytool keychain profile:
#   xcrun notarytool store-credentials markdownpro-notary --apple-id … --team-id …
# UNIVERSAL=1 builds arm64 + x86_64.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
profile="${NOTARY_PROFILE:-markdownpro-notary}"
cd "$repo_root"

tag="$(git describe --tags --exact-match --match 'v[0-9]*' 2>/dev/null)" \
  || { echo "HEAD is not on a v* tag" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "working tree is not clean" >&2; exit 1; }
version="${tag#v}"

out="${repo_root}/build/release"
rm -rf "$out"; mkdir -p "$out"

arch_flags=()
mcp_flags=""
if [ "${UNIVERSAL:-0}" = "1" ]; then
  arch_flags=(ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO)
  mcp_flags="--arch arm64 --arch x86_64"
fi

MCP_SWIFT_BUILD_FLAGS="$mcp_flags" xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro \
  -configuration Release -archivePath "$out/MarkdownPro.xcarchive" \
  CODE_SIGN_IDENTITY="Developer ID Application" ${arch_flags[@]+"${arch_flags[@]}"} archive

xcodebuild -exportArchive -archivePath "$out/MarkdownPro.xcarchive" \
  -exportOptionsPlist Config/ExportOptions.plist -exportPath "$out/export"

dmg="$out/MarkdownPro-${version}.dmg"
hdiutil create -volname "MarkdownPro ${version}" -srcfolder "$out/export/MarkdownPro.app" -ov -format UDZO "$dmg"
codesign --sign "Developer ID Application" --timestamp "$dmg"

xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature -v "$dmg"

echo "Release: $dmg"
```

Verify what can be verified here without the paid certificate:

```bash
bash -n scripts/release.sh && bash -n scripts/install-dev.sh
scripts/release.sh; echo "exit $?"
```

Expected: syntax OK; `release.sh` refuses with "HEAD is not on a v* tag", exit 1. Then run `scripts/install-dev.sh` and confirm `~/Applications/MarkdownPro Dev.app` exists and its plist says `dev`. Do **not** run the registration command it prints — the controller does that in Task 10 with the user.

- [ ] **Step 3: Docs**

- `README.md`: replace "Build & run the app" and "Build & connect the MCP server" with: the two installs (table from the spec §1), `install-dev.sh`, the release flow (`release.sh`, the notary profile, `Signing.local.xcconfig`), both registration commands, and a "Second Mac" list: install the `.dmg`, register `markdownpro`, copy the hooks (`MarkdownPro/Hooks/*.sh` → the paths in `~/.claude/settings.json`) and skills (`MarkdownPro/Skills/*.skill.md` → `~/.claude/skills/<name>/SKILL.md`), add the GitHub token in Settings → Sync, set each project's repo path in Project Settings. Also fix the MCP tool list, which is stale.
- `CLAUDE.md`:
  - Git section: add "Claude may merge feature branches into `dev`. Merges and pushes to `main`, and tags, stay the user's. `main` holds release states only."
  - DB location bullet: two folders per flavor (`MarkdownPro/` release, Prod only; `MarkdownPro-Dev/` dev, Dev + Test); flavor from `MarkdownProFlavor`; unbundled binaries are dev.
  - Build/run: the Debug app is "MarkdownPro Dev"; the MCP server ships inside the app; `swift build` of `mcp-server` alone gives a dev server.
  - Schema changes bullet: also bump `Database.schemaVersion`.
- `docs/QA_CHECKLIST.md`: add `## §14 Release and dev installs` with the six checks from the spec's Testing → Manual list, each as `- [ ]`.

- [ ] **Step 4: Commit**

```bash
git add scripts/release.sh scripts/install-dev.sh Config/ExportOptions.plist README.md CLAUDE.md docs/QA_CHECKLIST.md
git commit -m "docs+scripts: release and dev install procedures, QA §14 (#73)"
```

---

### Task 10: Transition on this Mac (controller, with the user)

Not for a subagent. After the whole-branch review and merge into `main`:

1. Build Release with this Mac's Apple Development identity (`Config/Signing.local.xcconfig` with the team the user names) and `ditto` it to `/Applications/MarkdownPro.app`.
2. Quit the old app. Launch the new release app; confirm it opens the real board (`Application Support/MarkdownPro/markdownpro.sqlite`) and has no environment menu. Also confirm the hardened runtime did not break anything: a terminal tab spawns a shell, and the reader renders markdown.
3. `scripts/install-dev.sh`; launch MarkdownPro Dev; confirm the dev/test databases moved and the release folder has no `active-environment`. Do this BEFORE registering `markdownpro-dev` and before any dev-flavor MCP server starts: a dev server that runs first creates an empty `MarkdownPro-Dev/markdownpro-dev.sqlite`, and the legacy move then skips the old dev data forever.
4. Re-copy the updated hooks from `MarkdownPro/Hooks/` to the paths registered in `~/.claude/settings.json` (back up each target first). Install `session-status.sh` too if the user wants status dots.
5. With the user's go-ahead: `claude mcp remove -s user markdownpro`, then add both registrations from the spec. Restart Claude sessions.
6. Walk QA §14 with the user.
