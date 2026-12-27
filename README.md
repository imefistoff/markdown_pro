# MarkdownPro

A fully local macOS app for managing tasks Linear-style and reading the
markdown files Claude Code generates while it works — plus an MCP server
so Claude can create tasks, move them across the board, log progress
notes, and attach its reports to the work they came from.

Everything lives on your Mac. No accounts, no cloud, no telemetry.

```
┌─────────────────┐   MCP (stdio)   ┌──────────────────┐
│   Claude Code    ├────────────────►│  markdownpro-mcp  │
└─────────────────┘                 └────────┬─────────┘
                                             │ SQL
┌─────────────────┐    polls data_version    ▼
│ MarkdownPro.app  ◄──────────────────► markdownpro.sqlite
│ (SwiftUI)        │
└─────────────────┘
```

## Layout

| Path | What it is |
| --- | --- |
| `MarkdownPro/` | SwiftUI app (macOS 14+) |
| `Core/` | Local Swift package: models, SQLite layer, repository — shared by app and MCP server |
| `mcp-server/` | SwiftPM executable `markdownpro-mcp` (MCP over stdio, no external dependencies) |
| `MarkdownPro.xcodeproj` | Xcode project (Xcode 16+) — `project.yml` is an XcodeGen fallback |
| `docs/` | QA checklist and sample markdown files (mermaid, tables, code) |

## Two installs: release and dev

Each Mac runs two copies that share nothing — not data, settings, Keychain
entries, or the MCP server.

| | Release | Dev |
|---|---|---|
| Configuration | Release | Debug |
| Name / bundle ID | MarkdownPro / `com.markdownpro.app` | MarkdownPro Dev / `com.markdownpro.app.dev` |
| Data folder | `~/Library/Application Support/MarkdownPro/` | `~/Library/Application Support/MarkdownPro-Dev/` |
| Environments | Prod only | Dev, Test |
| MCP registration name | `markdownpro` | `markdownpro-dev` |

The MCP server ships inside each app at `Contents/MacOS/markdownpro-mcp`, so
an app and its server never drift apart. The app's flavor comes from the
`MarkdownProFlavor` key in `Info.plist`; a binary without it (a bare
`swift build`) counts as dev.

### Dev install

Open `MarkdownPro.xcodeproj` in **Xcode 16+** on **macOS 14+** and press
**⌘R**, or install at a fixed path:

```bash
scripts/install-dev.sh    # builds Debug → ~/Applications/MarkdownPro Dev.app
claude mcp add -s user markdownpro-dev -- "$HOME/Applications/MarkdownPro Dev.app/Contents/MacOS/markdownpro-mcp"
```

Register once; the path stays valid across rebuilds. If the project file
won't open, regenerate it: `brew install xcodegen && xcodegen` (uses
`project.yml`).

### Signing

With no `Config/Signing.local.xcconfig` the build signs ad-hoc, so a fresh
clone builds. To sign with your team, copy
`Config/Signing.local.xcconfig.example` to `Config/Signing.local.xcconfig`
(git-ignored) and fill in the team ID. Release builds are hardened. Debug
builds signed ad-hoc are not: Xcode resolves `ENABLE_HARDENED_RUNTIME` to NO
when previews are enabled and the identity is `-`.

### Release on this Mac

```bash
scripts/install-release.sh    # builds main → /Applications/MarkdownPro.app
```

It replaces the installed release, so there is only ever one. It quits the
running app and opens the new one. The build is for this Mac only.

### Release to share

Run on the Mac that holds the paid account's Developer ID certificate.

1. Set the paid team in `Config/Signing.local.xcconfig`.
2. Store notarization credentials once:
   `xcrun notarytool store-credentials markdownpro-notary --apple-id … --team-id …`
   (override the profile name with `NOTARY_PROFILE`).
3. Tag the commit `vX.Y.Z` on a clean tree, then run `scripts/release.sh`
   (`UNIVERSAL=1` builds arm64 + x86_64).

The script archives, exports with Developer ID, packages
`build/release/MarkdownPro-X.Y.Z.dmg`, notarizes, and staples it. The exported app lands in
`build/release/export/` and the `.dmg` in `build/release/`; move the app to
`/Applications` before the registration command below works. The tag
sets `CFBundleShortVersionString`; the commit count sets `CFBundleVersion`.
Register the release server once:

```bash
claude mcp add -s user markdownpro -- /Applications/MarkdownPro.app/Contents/MacOS/markdownpro-mcp
```

### Second Mac

1. Install the `.dmg` and move `MarkdownPro.app` to `/Applications`.
2. Register `markdownpro` with the command above.
3. Copy the hooks `MarkdownPro/Hooks/*.sh` to the paths named in
   `~/.claude/settings.json`, and the skills `MarkdownPro/Skills/*.skill.md`
   to `~/.claude/skills/<name>/SKILL.md`.
4. Add the GitHub token in **Settings → Sync**.
5. Set each project's repo path in **Project Settings**.

Then ask Claude Code things like:

- *"List my projects and create a task 'Refactor auth' in MarkdownPro, high priority, with subtasks for each step of your plan."*
- *"You're done with the migration — move task 12 to done and add a progress note about what changed."*
- *"Write your analysis to analysis.md and attach it to task 12."*

The app picks up Claude's writes within ~1.5 s (it polls SQLite's
`data_version`) — cards move across the board while Claude works.

### MCP tools

`list_projects` · `create_project` · `list_tasks` · `get_task` ·
`create_task` · `update_task` · `add_progress_note` · `add_subtask` ·
`set_subtask_done` · `attach_document` · `attach_image` · `add_label` · `submit_for_review` ·
`get_review_feedback` · `resolve_annotation` · `list_requested_changes` · `finish_changes` · `set_attention`

Activity written through MCP is attributed to **Claude** (✨) in the
task's activity feed; edits made in the app are attributed to **You**.

## The reader

Sidebar → **Documents** → **Add Folder** and point it at wherever Claude
writes markdown (try `docs/samples` in this repo). Supported:

- GitHub-flavored markdown: tables, task lists, fenced code
- **Mermaid diagrams** (flowchart, sequence, etc.) — rendered locally
- Syntax highlighting (highlight.js, GitHub theme, light + dark)
- **Live reload** — the view re-renders ~1 s after the file changes on disk
- Relative images resolve against the file's folder; links open in your browser

All renderer assets (marked 18, mermaid 11, highlight.js 11) are bundled
in the app — the reader works fully offline.

## Data & storage

- Database: `~/Library/Application Support/MarkdownPro/markdownpro.sqlite` for the release app, `~/Library/Application Support/MarkdownPro-Dev/` (`markdownpro-dev.sqlite`, `markdownpro-test.sqlite`) for the dev app (WAL mode; plain documented schema — inspect it with `sqlite3` anytime). The one-line `active-environment` pointer file in each folder selects the environment.
- Override the location with the `MARKDOWNPRO_DB` env var (set it for both
  the app and the MCP server), which disables environment switching.
- **iCloud tip:** point `MARKDOWNPRO_DB` at a folder inside
  `~/Library/Mobile Documents/com~apple~CloudDocs/` and your tasks follow
  you across Macs — no CloudKit required. (Avoid running the app on two
  Macs simultaneously in that setup.)

## Verifying with Claude Code + Xcode MCP

On your Mac, give Claude Code build-and-run powers:

```bash
claude mcp add xcodebuild -- npx -y xcodebuildmcp@latest
```

Then: *"Build MarkdownPro.xcodeproj, fix any compile errors, run it, and
walk through docs/QA_CHECKLIST.md."*

## License

Apache-2.0 (see `LICENSE`).
