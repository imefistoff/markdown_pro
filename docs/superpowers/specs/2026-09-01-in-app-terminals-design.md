# In-App Terminals — Design

MarkdownPro launches Claude Code sessions into Warp and loses sight of them.
This design brings the sessions inside the app: one window, one tab per
session, and a live status dot on every one.

## The problem

`WarpLauncher` writes a launch script plus a Warp launch configuration, then
opens `warp://launch/<name>`. It works, and it ends there. The session leaves
the app and never comes back.

Three costs follow.

**Window sprawl.** One window per launched task. Parallel work across two
projects means six Warp windows, distinguishable only by their title bar. The
motivating complaint was literal: *"to not be working in 10 different windows"*.

**No status.** Once a session is in Warp, the board cannot see it. A task reads
`executing` whether its agent is mid-run, blocked on a permission prompt, or
dead an hour ago. The orphaned `executing` flags that `markdownpro-sweep`
exists to clean up are a symptom of this blindness, not an independent bug.

**The board and the work live in different apps.** You read the task in
MarkdownPro and drive the agent in Warp, switching between two halves of one
activity.

## What ships

| Artifact | Purpose |
|---|---|
| `MarkdownPro/Terminal/TerminalSession.swift` | The session value: id, project, optional task, title, branch, state |
| `MarkdownPro/Terminal/SessionRegistry.swift` | `ObservableObject` owning every live session; spawn, close, group by project |
| `MarkdownPro/Terminal/SessionStatusWatcher.swift` | `DispatchSource` over the status directory; file contents → `SessionState` |
| `MarkdownPro/Terminal/TerminalPane.swift` | `NSViewRepresentable` over SwiftTerm's `LocalProcessTerminalView` |
| `MarkdownPro/Views/SessionTabsView.swift` | Tab strip plus pane. The new detail destination. |
| `MarkdownPro/Hooks/session-status.sh` | Hook script, registered on five events, reporting state |
| `Core/Sources/MarkdownProCore/SessionState.swift` | The state vocabulary and its parser — in `Core` so `swift test` reaches it |

Changed: `MarkdownPro/Views/ContentView.swift` (two `SidebarItem` cases, project
row children, the dashboard button), `MarkdownPro/Store.swift` (spawn in-app
rather than writing a Warp config), `MarkdownPro.xcodeproj` and `project.yml`
(the SwiftTerm dependency), `docs/QA_CHECKLIST.md`.

`Core` gains exactly one file — `SessionState.swift`, the state vocabulary and
its parser. It lives there rather than in the app so `swift test` can reach it.
Logic stranded in a SwiftUI view is testable only through XCUITest, which seizes
the machine for minutes per run — the debt recorded in task #65. Nothing else in
`Core` changes: no `Repository` change, no schema change, and `PRAGMA
user_version` does not move.

## Decisions

### The app owns the process, and sessions die with it

MarkdownPro spawns each session as a child process on a PTY it owns. Quitting
kills every session, behind a confirmation sheet when any agent is mid-run.

Rejected: running sessions under `tmux` so they survive a quit. It is the
better answer for long unattended runs, and it costs a hard `tmux` runtime
requirement, a session naming scheme, orphan reaping, and a reattach protocol.
The escape hatch is cheaper — see *Warp stays* below.

Also rejected: die, then offer `claude --resume <id>` on reopen. Transcripts
under `~/.claude/projects/` already make that possible by hand. Building UI for
it before the plain case exists is speculative.

### SwiftTerm, as a package dependency

`CLAUDE.md` forbade external Swift dependencies from the first commit
(`4e053de`, 2026-07-03). That rule was removed on 2026-09-01, along with the
adjacent claim that the app has no network features — already false, since
`GitHubAPI.swift` shipped.

A terminal emulator is the archetypal case for a library. VT100 escape
sequences, the alternate screen, 256-colour and truecolour, mouse reporting,
wide characters and `SIGWINCH` are thousands of lines of other people's
debugging. Claude Code's TUI uses the alternate screen, so a partial emulator
renders garbage rather than degrading.

Rejected: vendoring xterm.js into `MarkdownPro/Web/` beside mermaid and marked,
driven from a `WKWebView`. It respected the old rule and needs no Swift
dependency. With the rule gone its remaining costs — a webview per tab, and
every keystroke crossing the JavaScript bridge — buy nothing.

Rejected: hand-rolling the emulator. The PTY half is roughly a hundred lines;
the emulator half is weeks, and never finishes.

**Two files must learn about the package.** `MarkdownPro.xcodeproj` is the
source of truth, and `project.yml` is a checked-in XcodeGen fallback
(`README.md:28`). If only the pbxproj is updated, the fallback silently stops
producing a buildable project.

### Every row is a session the app spawned

Rows are attachable by construction, so a click always has somewhere to go.
Sessions started in Warp do not appear.

Rejected: also listing external sessions read from
`~/.claude/projects/<escaped-cwd>/*.jsonl`. It would give a complete picture of
every agent on the machine, at the price of two classes of row — one you can
type into, one you can only look at — and a sidebar that has to explain the
difference.

### Status arrives as files, not database rows

Session state is ephemeral. It dies with the app, so it must not enter the
board's permanent SQLite file. Writing it there would also put a third writer
on a file whose single-writer discipline is load-bearing (`CLAUDE.md:48`,
`:51`).

Rejected: a `markdownpro-mcp --session-status` subcommand writing through
`Repository`. It honours the single-writer rule literally and makes status
durable, at the cost of a Swift process spawn per hook event and ephemeral
state in a permanent store.

Rejected: inferring state by tailing the session transcript. It needs nothing
installed, but a session blocked on a permission prompt writes no transcript
record — so the one dot that tells you to go and look is the one it cannot see.

### Warp stays

`WarpLauncher` remains, reachable from a task's Launch menu as "Open in Warp".
It is fifty working lines and, given die-with-the-app, the only way to run
something that must outlive a quit.

## Layout and selection model

```
┌─ Sidebar ──────────────┬─ Detail ──────────────────────┐
│ Overview               │  #45  #63  shell   +          │
│  Progress              │ ──────┬───────────────────────│
│  Review           (2)  │  ⏺ Read(Launch.swift)         │
│                        │  ⏺ Edit(Store.swift)          │
│ Projects               │  ❯ _                          │
│  ● markdown_pro  3 [⊞] │                               │
│     🟠 #45 pre-spec    │                               │
│        task-45-prespec │                               │
│     🔵 #63 skills      │                               │
│        task-63-skills  │                               │
│     ⚪ shell           │                               │
│        main            │                               │
│  ● crypto-checker 1[⊞] │                               │
│     🟠 #12 ingest      │                               │
└────────────────────────┴───────────────────────────────┘
```

`SidebarItem` gains two cases:

| Selection | Detail pane |
|---|---|
| `.projectTerminals(Int64)` — the project row | That project's tab strip, first tab focused |
| `.session(UUID)` — a child row | The same tab strip, that tab focused |
| `.project(Int64)` — the `[⊞]` button | Today's `ProjectView` task board |

`.project` keeps its present meaning and moves behind the button. Clicking a
project name opens terminals rather than the board — a deliberate inversion,
because terminals are what you now come to the app to do.

A project with no running session shows an empty pane carrying one button, *New
session*. It does not fall through to the board; a row must not mean two
different destinations depending on state.

A project whose `repoPath` is nil has no `+` and no children. Clicking it says
so and points at Project Settings.

## Session lifecycle

```
Launch button on a task  ·  or  ·  "+" on the tab strip
        ╵
 SessionRegistry.open(project:task:)
   id = UUID()
   script = LaunchScriptBuilder.script(…)      ← existing, unchanged
        ╵
 LocalProcessTerminalView spawns:
   /bin/zsh -l <scriptPath>
   environment += MARKDOWNPRO_SESSION=<id>
        ╵
   ┌────┴───────────────────────────┐
 PTY bytes → the tab            claude runs
                                    ╵
                            session-status.sh fires
                                    ╵
                    sessions/<id>.status  →  the dot
```

`LaunchScriptBuilder` is reused unchanged. It already emits
`cd <repo> || exit 1` followed by `exec claude -w <slug> …`, which is exactly
what the PTY needs — including the worktree isolation that keeps parallel
sessions on one repo from trampling each other.

The login shell (`-l`) is required so `PATH` resolves `claude`, for the same
reason `WarpLauncher` runs a script rather than a `Process`.

`MARKDOWNPRO_SESSION` is both the correlation key and the gate. A session
started anywhere else has no such variable, so the hook exits immediately and
costs nothing.

Closing a tab terminates its process and deletes its status file. When an agent
is mid-run, closing asks first.

## Status protocol

One script, registered on five events, each passing its state as an argument.
No JSON parsing in bash.

| Hook event | Argument | State | Dot |
|---|---|---|---|
| `UserPromptSubmit` | `working` | agent is running | 🟠 |
| `PermissionRequest` | `blocked` | waiting on you | 🔵 |
| `Notification` (matcher `idle_prompt`) | `blocked` | waiting on you | 🔵 |
| `Stop` | `idle` | turn finished | ⚪ |
| `SessionEnd` | `ended` | process gone | ⚫ |

The exact event names must be confirmed against the installed Claude Code
during implementation; `Notification`, `PermissionRequest` and `SessionStart`
are already present in the user's `~/.claude/settings.json`.

The script writes one line — `<state> <iso8601>` — to a temporary file in the
same directory, then renames it over
`~/Library/Application Support/MarkdownPro/sessions/<id>.status`. Rename is
atomic, so the watcher never reads a half-written file. Every failure path
exits 0 in silence, matching `session-briefing.sh`: a session must never fail
because of status reporting.

`SessionStatusWatcher` holds a `DispatchSource` on the directory and re-reads
changed files. Unparseable content, an unknown state and a missing file are all
◌ *unknown*, never a guess.

**The installer must merge, not replace.** `PermissionRequest` and
`Notification` already carry the user's `afplay` hooks. Appending to the
existing arrays is a correctness requirement, not a nicety — the same
`~/.claude/hooks/` installation path that placed `markdownpro-session-briefing.sh`
already exists and is reused.

If no status file appears within five seconds of spawn, the dot becomes ◌ with
an inline action to install the hook. A missing hook degrades the dot and
nothing else; the terminal works regardless.

`sessions/` is emptied at app launch. Every session it described died with the
previous run.

## Error handling

| Case | Behaviour |
|---|---|
| Project has no `repoPath` | No `+`, no children; clicking explains and points at Project Settings |
| `claude` absent from `PATH` | The login shell prints its own error into the tab. No special handling. |
| Process exits non-zero | A band across the pane: *Session ended (exit N)*. The tab stays until closed. Dot ⚫. |
| Hook not installed | ◌ after five seconds, with an install action |
| Stale `.status` files | Directory emptied at launch |
| App crashes | Children die with the PTY. No orphan reaping. |
| Quit with a run in flight | Confirmation sheet naming the count |

## Testing

**Core, logic-only.** Parsing a status line into `SessionState`: a valid line,
an unknown state, a truncated write, an empty file, a trailing newline. Pure
function, no filesystem — it belongs in `Core/Tests/MarkdownProCoreTests`
alongside `LaunchTests`.

**The hook.** `scripts/test-session-status.sh`, mirroring the existing
`scripts/test-session-briefing.sh`: gate honoured when `MARKDOWNPRO_SESSION` is
unset, file written when set, atomic rename, exit 0 on every failure path.

**Manual.** A new `docs/QA_CHECKLIST.md` section, per `CLAUDE.md:21`. It must
cover the things only a real terminal shows: Claude Code's alternate screen
rendering, window resize propagating to the agent, copy and paste, a `-w`
worktree session, and two projects running at once.

Note `CLAUDE.md:73` — when verifying from a worktree, pass `-derivedDataPath`
explicitly or you will test a stale binary.

## Implementation split

One design, four tasks. The order matters: all the unknowns are in the first.

| # | Task | Ships | Approx. lines |
|---|---|---|---|
| 1 | Embedded terminal — SwiftTerm, `TerminalPane`, `SessionRegistry`, tab strip, `+` for a bare shell | You can work inside the app | ~350 |
| 2 | Sidebar sessions — children, `[⊞]`, the two `SidebarItem` cases, focus follows selection | The navigation above | ~150 |
| 3 | Launch in-app — task Launch buttons spawn a tab; Warp moves to the menu | Tasks open where you already are | ~80 |
| 4 | Status dots — `session-status.sh`, watcher, installer merge, ◌ fallback | The live picture | ~200 |

Task 1 is as much a spike as a feature. If SwiftTerm disappoints under Claude
Code's TUI, the loss is 350 lines and nothing downstream changes: tasks 2–4
never touch the emulator.

## Out of scope

- **Sessions surviving a quit.** Revisit with `tmux` if die-with-the-app proves
  wrong in daily use.
- **Listing sessions started outside the app.**
- **A chat rendering of the agent** — parsing `--output-format stream-json` into
  SwiftUI views instead of a terminal. A different product, not a variant.
- **Storage or collaboration work.** The async store port, Supabase and PRs
  from the app are a separate programme. This feature keeps status in files and
  changes no schema, so the two cannot collide.
