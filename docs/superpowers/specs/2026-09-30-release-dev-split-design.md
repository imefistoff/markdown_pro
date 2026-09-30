# Release and Dev Installs Side by Side — Design

Task: #73. Related: #74 (real-time sync backend — out of scope here).

## Goal

Each Mac runs two copies of MarkdownPro at once:

- **MarkdownPro** — the release build. Real work, the real board, installed in
  `/Applications` from a signed, notarized `.dmg`.
- **MarkdownPro Dev** — the build under development. Scratch boards only.

The two share nothing: not data, not settings, not Keychain entries, not the MCP
server. A dev build can never read or write the release board.

## Why

Today both builds use one bundle ID, one data folder, one `active-environment`
pointer and one MCP binary (registered at `mcp-server/.build/release`). Switching
the dev app to Dev also switches the release app and every Claude session.
Rebuilding the MCP server during development changes what the real board is
served by. A dev build that adds a schema step migrates the real database
forward, and an older build then opens it without complaint.

## Decisions

- **Flavor comes from `Info.plist`.** A build-phase script stamps
  `MarkdownProFlavor = release | dev`. The MCP server, bundled at
  `Contents/MacOS/markdownpro-mcp`, reads the same key because `Bundle.main` of a
  binary inside `Contents/MacOS` is the app bundle. A binary with no key (a
  plain `swift build`) is **dev**, so a stray build never touches the release
  board. Rejected: a compile-time flag (must thread through Core, app and server)
  and a bundle-ID check (the server cannot see it reliably).
- **Environments per flavor (option A).** Release: Prod only, no switcher. Dev:
  Dev and Test with the existing switcher. The three-way switcher in one app
  goes away.
- **MCP server lives inside the app bundle.** Installing a new app version
  updates its server; they can never drift.
- **Versions come from git.** Tag `vX.Y.Z` → `CFBundleShortVersionString`;
  commit count → `CFBundleVersion`. No hand edits.
- **Signing is per machine and out of git.** An ignored `Signing.local.xcconfig`
  names the team; without it the build signs ad-hoc, so a fresh clone builds.
  Release signing (Developer ID + notarization) runs on the Mac holding the paid
  account. TestFlight rejected: it requires the App Sandbox, which forbids
  spawning shells and PTYs and reading `~/.claude`.
- **Branches.** `main` holds release states only. `dev` is cut from `main` at the
  first release tag; feature worktrees branch from `dev`.

## 1 · Identity and paths

| | Release | Dev |
|---|---|---|
| Configuration | Release | Debug |
| Name / bundle ID | MarkdownPro / `com.markdownpro.app` | MarkdownPro Dev / `com.markdownpro.app.dev` |
| Data folder | `~/Library/Application Support/MarkdownPro/` | `~/Library/Application Support/MarkdownPro-Dev/` |
| Environments | Prod only | Dev, Test |
| MCP registration name | `markdownpro` | `markdownpro-dev` |

The project has no app icon yet; the name is what tells the two apart in the Dock and menu bar. The dev build sets `CFBundleName` and `CFBundleDisplayName` to "MarkdownPro Dev"; `PRODUCT_NAME` stays `MarkdownPro` so build paths and UI tests do not move.

A separate bundle ID gives each build its own UserDefaults suite, TCC grants and
Keychain ACLs. The Keychain service name (`com.markdownpro.sync.github`) stays;
the dev flavor never syncs, so it never reads the token.

### `AppFlavor` (Core)

New file `Core/Sources/MarkdownProCore/AppFlavor.swift`:

- `enum AppFlavor { case release, dev }`
- `static var current: AppFlavor` — reads `MarkdownProFlavor` from
  `Bundle.main.infoDictionary`; missing or unknown → `.dev`.
- `var supportDirectoryName: String` — `"MarkdownPro"` / `"MarkdownPro-Dev"`.
- `var environments: [AppEnvironment]` — `[.prod]` / `[.dev, .test]`.
- `var defaultEnvironment: AppEnvironment` — `.prod` / `.dev`.
- `static func supportDirectory(for:root:) -> URL` — root injectable for tests.

Every hard-coded `"MarkdownPro"` path goes through it:

| Site | Folder |
|---|---|
| `Database.supportDirectory` | root |
| `SyncEngine.managedDocumentsRoot` | `Synced/` |
| `ProjectImporter.defaultDocumentsDirectory` | `Imported/` |
| `WarpLauncher.launch` | `launch/` |
| `SessionStatusWatcher.directory` | `sessions/` |
| `TaskAttachments` | `attachments/` |

Existing overrides keep working and keep precedence: `MARKDOWNPRO_DB`,
`MARKDOWNPRO_SYNC_ROOT`, `ScratchRun`.

### Environment resolution

`Database.resolvedPath` becomes flavor-aware: override, then the pointer —
accepted only if the value is in `flavor.environments` — then
`flavor.defaultEnvironment`. Release therefore always resolves to
`markdownpro.sqlite`, whatever a stale pointer says. File names stay as they are
(`markdownpro.sqlite`, `markdownpro-dev.sqlite`, `markdownpro-test.sqlite`).

The toolbar Environment menu lists `flavor.environments` and is hidden when that
list has one entry. The DEV/TEST pill stays as is.

GitHub sync stays Prod-only, which now means release-only.

### One-time data move

On launch, the dev flavor moves `markdownpro-dev.sqlite` and
`markdownpro-test.sqlite` (each with its `-wal` and `-shm` siblings) from
`MarkdownPro/` into `MarkdownPro-Dev/`, then deletes `MarkdownPro/active-environment`.

- Runs before the database opens.
- A file whose destination already exists is left where it is — never
  overwritten.
- Safe to run on every launch: with nothing to move it does nothing.
- Lives in Core (`LegacyDataMove`) with an injectable root, so it is unit-tested.

### Hooks

Both scripts read `MARKDOWNPRO_SUPPORT_DIR`, defaulting to the release folder.

- `session-status.sh` — writes to `$MARKDOWNPRO_SUPPORT_DIR/sessions`.
- `session-briefing.sh` — resolves the database under `$MARKDOWNPRO_SUPPORT_DIR`.

`TerminalSession.environment(sessionID:)` adds `MARKDOWNPRO_SUPPORT_DIR` with the
spawning app's folder, so a terminal opened by the dev app reports its status to
the dev app. A session started anywhere else briefs from the release board.

### Launching Claude from the dev app

A session launched from the dev app works on a dev-board task, so it must talk to
the dev board. The dev flavor's launch script adds
`--mcp-config '{"mcpServers":{"markdownpro":{"command":"<dev bundle>/Contents/MacOS/markdownpro-mcp"}}}'`
so the name `markdownpro` — the one every skill and prompt uses — resolves to the
dev server inside that session.

**Verify first:** that an `--mcp-config` entry overrides a user-scoped server of the
same name in Claude Code 2.1.x. If it does not, add `--strict-mcp-config` for dev
launches only (the session loses other MCP servers, acceptable for dev work) and
record the measurement in the plan.

The release flavor's launch script is unchanged.

## 2 · Build, versions, schema guard

### Bundled MCP server

A Run Script phase in the app target, after Sources:

1. `swift build -c release --package-path "$SRCROOT/mcp-server"`
2. copy `markdownpro-mcp` to `$TARGET_BUILD_DIR/$EXECUTABLE_FOLDER_PATH/`
3. `codesign --force --options runtime --sign "$EXPANDED_CODE_SIGN_IDENTITY"`
   (Xcode signs the app, not extra executables inside it).

`ENABLE_USER_SCRIPT_SANDBOXING = NO` on the app target — SwiftPM writes
`mcp-server/.build`. `ENABLE_HARDENED_RUNTIME = YES` — notarization requires it
for every executable.

The phase always runs (`alwaysOutOfDate`). SwiftPM's own incremental build makes
a no-change run cheap, and Xcode cannot see the package sources as inputs of a
folder.

Architecture: host architecture by default. `release.sh` passes
`--arch arm64 --arch x86_64` only if `UNIVERSAL=1`.

### Version stamping

A Run Script phase, last before signing, edits the built `Info.plist` with
`PlistBuddy` (the source plist is generated and never changes):

| Key | Release | Dev |
|---|---|---|
| `MarkdownProFlavor` | `release` | `dev` |
| `CFBundleShortVersionString` | latest tag, `v1.2.0` → `1.2.0`; `0.0.0` before any tag | same |
| `CFBundleVersion` | `git rev-list --count HEAD` | same |
| `MarkdownProBuildLabel` | `1.2.0 (148)` | `1.3.0-dev · a1b2c3d`, `+dirty` if the tree has changes |

The dev label bumps the minor of the latest tag. The flavor value comes from a
build setting `MARKDOWNPRO_FLAVOR` (`dev` in Debug, `release` in Release).

The label shows in Settings and in the About panel
(`NSApplication.orderFrontStandardAboutPanel` with the label as version). The MCP
server reports it as `serverInfo.version`; a server with no bundle reports
`dev (unbundled)`.

### Schema guard

`Database.migrate` knows its highest step (`Database.schemaVersion`, today 5).
When the file's `user_version` is higher, it throws
`DatabaseError.newerSchema(found:supported:)` before any write.

- App: an alert — "This database was written by a newer MarkdownPro (schema 6;
  this build knows 5). Update the app." — and the store stays closed.
- MCP server: every tool call returns that message as an error.

### Signing

`Config/Signing.xcconfig` (committed) includes
`#include? "Signing.local.xcconfig"` (ignored). The committed defaults:
`CODE_SIGN_IDENTITY = -`, no team. A local file sets `DEVELOPMENT_TEAM` and
`CODE_SIGN_IDENTITY = Apple Development`. `Signing.local.xcconfig.example` shows
the shape.

### `project.yml`

Brought level with the Xcode project: the `MarkdownProUITests` target, both
configurations with `MARKDOWNPRO_FLAVOR` and bundle IDs, both Run Script phases,
the xcconfig, hardened runtime. `xcodegen` output must build and must keep 9+
UI tests.

## 3 · Branches, release, install

### Branches

- At the first release: tag `v1.0.0` on `main`, then cut `dev` from it. The main
  checkout stays on `dev`.
- Feature worktrees branch from `dev` and merge into `dev`.
- Release: merge `dev` into `main`, tag `vX.Y.Z` on `main`, run `release.sh`.
- Hotfix: branch from `main`, merge into `main` and `dev`, tag.
- `CLAUDE.md` Git section: Claude may merge feature branches into `dev`. Merges
  and pushes to `main`, and tags, stay with the user.

Cutting `dev` and the first tag happen after the current merged work is polished
— not as part of this task's implementation.

### `scripts/release.sh`

Run on the Mac with the paid account. Refuses unless HEAD is exactly a `v*` tag
and the tree is clean.

1. `xcodebuild archive` (Release) with the Developer ID identity.
2. `xcodebuild -exportArchive` with `method = developer-id`.
3. `ditto` into a `.dmg` (`hdiutil create`), sign the `.dmg`.
4. `xcrun notarytool submit --wait` with a keychain profile named by
   `NOTARY_PROFILE`, then `xcrun stapler staple`.
5. Output `build/release/MarkdownPro-X.Y.Z.dmg`.

### `scripts/install-dev.sh`

Builds Debug with a fixed `-derivedDataPath` (`build/dev`), copies the product to
`~/Applications/MarkdownPro Dev.app`, and prints the one-time registration
command. A running copy is quit first.

### Registration

```bash
claude mcp add -s user markdownpro -- /Applications/MarkdownPro.app/Contents/MacOS/markdownpro-mcp
claude mcp add -s user markdownpro-dev -- "$HOME/Applications/MarkdownPro Dev.app/Contents/MacOS/markdownpro-mcp"
```

`README.md` gets both procedures and a second-Mac setup list: install, register,
copy hooks and skills, add the GitHub token, set each project's repo path.

### Transition on this Mac

Today `markdownpro` is registered at `mcp-server/.build/release/markdownpro-mcp`.
Once this lands, that unbundled binary is dev and would stop serving the real
board. So, in the same session that merges this work:

1. Build the Release configuration locally (Apple Development signing) and copy it
   to `/Applications/MarkdownPro.app`. Not notarized — fine on the Mac that built
   it.
2. Re-register `markdownpro` at the bundled path; register `markdownpro-dev`.
3. Restart Claude sessions.

The first notarized `.dmg` replaces this local build when `v1.0.0` is tagged.

## Error handling

- Flavor key missing → dev. Never release by accident.
- Pointer names an environment the flavor lacks → the flavor default.
- Data move destination exists → skip that file, log, continue.
- Newer schema → refuse, message, no write.
- MCP build fails in the Run Script → the app build fails. No app without its
  server.
- `release.sh` preconditions fail → exit non-zero with the reason, nothing built.

## Testing

Core (`swift test`):

- `AppFlavor`: folder per flavor; missing and unknown key → dev; environments and
  default per flavor.
- `Database.resolvedPath`: release ignores a `dev` pointer; dev ignores a `prod`
  pointer; override still wins.
- Schema guard: a file at `schemaVersion + 1` throws `newerSchema` and its
  contents are unchanged afterwards.
- `LegacyDataMove`: moves all three files per database; skips an existing
  destination; second run is a no-op; removes the pointer.

Shell:

- `scripts/test-session-status.sh` and `scripts/test-session-briefing.sh` gain
  cases with `MARKDOWNPRO_SUPPORT_DIR` set.

Build:

- Debug and Release both build; the bundle contains a signed
  `Contents/MacOS/markdownpro-mcp`; `PlistBuddy` reads the expected flavor,
  version and label from each built plist.
- The bundled server, driven over stdio, reports the label and opens the right
  folder.
- `xcodegen` into a scratch directory produces a project that builds.

Manual — new QA checklist §14:

- Both apps run at once; a task created in one never appears in the other.
- Each MCP server writes only to its own board.
- A dev-app terminal writes status to `MarkdownPro-Dev/sessions`.
- A Claude session launched from the dev app writes to the dev board.
- Labels are right in Settings and About.
- A database with `user_version` raised by hand is refused by both.

## Out of scope

- Sparkle auto-update.
- The real-time sync backend (#74).
- A Settings page that registers the MCP server.
- Cutting `dev` and tagging `v1.0.0` (done by the user after polishing).
