# Board Skills — Design

Two skills and one hook that make Claude drive the Markdown Pro board with
discipline, so tasks stop going stale.

## The problem

The board is written by two actors. The app writes what you do; the MCP server
writes what Claude does. Claude's half has no procedure — `CLAUDE.md` states the
rules as prose, and prose does not enforce a sequence. Three failures follow,
all measurable on the live board as of 2026-08-25.

**Attention flags are set and never cleared.** Twelve tasks across three
projects carry one. Three of them are `done` (#22, #26, #29 — all still
`ready_to_execute` 27 days after completion), which is never correct. Three
Ignis tasks (#53, #55, #56) have been `executing` since 2026-08-20; those
sessions are gone. Task #34 already shipped a manual cure — "cancel execution"
from the dashboard — which treats the symptom after the fact.

**Subtasks are created and never ticked.** ICDigital #50 is 0/9, #46 is 0/7,
#52 is 0/6, #47 is 0/3. Markdown Pro #11 and #12 are `done` at 0/3.

The cause is visible in the content, not the count. The subtasks that get ticked
are milestones — Markdown Pro #22 is 6/6 with entries like *"Schema v3 +
DocumentKind spec/plan"* and *"QA checklist §9"*. The subtasks that die are
implementation steps — ICDigital #50 carries *"Rename topConstrainScrollView,
delete bottomConstrainScrollView + its updateUIForOnboardingScreen line"*. That
altitude is already owned by the plan document, which lists the same work as
checkboxes. Two lists at one altitude means one of them is abandoned.

**Progress is written once, at the end.** Markdown Pro #48 and ICDigital #52
are excellent post-mortems, composed after the work finished. `add_progress_note`
shows no use. When a session dies mid-task, its context dies with it — the same
wound as the orphaned `executing` flags.

## What ships

| Artifact | Purpose |
|---|---|
| `MarkdownPro/Skills/markdownpro-board.skill.md` | The lifecycle procedure. Loads whenever Claude touches a task, spec or plan. |
| `MarkdownPro/Skills/markdownpro-sweep.skill.md` | An on-demand staleness audit across all projects. Invoked by name. |
| `MarkdownPro/Hooks/session-briefing.sh` | A `SessionStart` hook that injects the board state for the current repo. |

The skills follow the convention established for `round-table.skill.md` in the
pre-spec-brief design: one file in `MarkdownPro/Skills/`, both repo source of
truth and bundled resource, installed to `~/.claude/skills/<name>/SKILL.md`.

Until the Settings → Skills installer exists, installation is a `cp`. That
installer is designed single-skill and hardcoded (`round-table.skill.md`, one
row, one destination). It must become a set — scan `MarkdownPro/Skills/*.skill.md`,
one row each. Generalising it is **not** in this scope; these files are written
so it finds four where it expected one, with no change to their content.

### Why two skills, not three

The task-writing standard is not a separate procedure. You write a task's
`details` at the moment you create or update it — inside the lifecycle steps,
not beside them. It lives in `markdownpro-board`.

The sweep is separate because it has a different trigger (invoked by name), a
different scope (all projects at once) and a different cost (a full board read).
Loading it every time Claude touches one task would be waste.

## 1. `markdownpro-board`

Loads whenever Claude creates or updates a task, writes a spec or plan, starts
work on a task, or finishes a session that had a task open.

### Attention flags

Every flag gets an owner and a clearing condition. This is the core of the fix.

| Flag | Claude sets it | Claude clears it |
|---|---|---|
| `needs_review` | via `submit_for_review` only, never by hand | never — your verdict clears it |
| `changes_requested` | never — your verdict sets it | by resubmitting the next round |
| `ready_to_execute` | when a launchable document lands | when work starts, or the task ends |
| `executing` | at launch | **at the end of the session — always**: finished, abandoned or handed off |

**Invariant: a `done` or `canceled` task carries no attention flag.** Checked
before any status change to `done` or `canceled`.

`executing` is the one that needs a habit rather than a rule. A session that
ends without clearing it leaves a task nothing can recover except your hands or
the sweep. The skill therefore treats "clear `executing`" as part of finishing,
in the same breath as the final status update — not as a separate step that a
context reset can lose.

### Subtasks

**Default: none.** Subtasks show progress through a task that has several
separately shippable parts. Most tasks do not have those.

Create them only when all three hold:

1. the task has three or more parts that ship independently;
2. no plan document already lists those parts;
3. you will tick each one as it passes.

Between three and seven of them. More than seven means the task should be split,
or it needs a plan rather than a checklist.

**Altitude test: if it names a file, it belongs in the plan, not in a subtask.**
Markdown Pro #22 is 6/6 with *"Schema v3 + DocumentKind spec/plan"* and *"QA
checklist §9"* — phases. ICDigital #50 is 0/9 with *"Rename
topConstrainScrollView, delete bottomConstrainScrollView + its
updateUIForOnboardingScreen line"* — a plan step wearing a subtask's clothes.

**Tick immediately**, the moment the part passes. Never batch at the end, because
the end is exactly the moment a session may not reach.

**When a plan lands on a task that already carries subtasks**, collapse them to
the plan's milestones. Two lists at one altitude always leaves one abandoned.

### Progress notes

`add_progress_note` at each milestone: spec submitted, review round closed, plan
written, branch green, merged. Short, factual, one line each.

The purpose is recovery, not record-keeping. A session that dies after three
hours should leave enough behind for a cold session to resume. A single essay
written at the end cannot do that, because it does not exist until the work is
already over.

### Task text: one shape for titles and details

Everything Claude writes onto a task follows one shape, so the board reads the
same whichever project produced it.

**Title** — an imperative phrase naming the outcome, under 60 characters. No
`BUG:` or `FIX:` prefix, because the labels already carry the kind. *"Hide
consent text of skipped sections in workflow summary"*, not *"BUG i cannot do
anything with disappeared docs in review"*.

**Details** — a lead paragraph, then bold-labelled blocks in a fixed order.
These labels are the house style the board already uses (#35, #43, #44, #48,
#52). What this fixes is their order and the minimum set:

```markdown
One or two sentences: what this is, and why it exists.

**Branch:** `feature/thing`

**Decisions:**
- <decision> — <the reason, so it is not relitigated>

**Files:**
- `path/to/File.swift:120` — what changes there

**Open:**
- <question, or what this is blocked on, and who owns it>

**Shipped** (merged to `main`, `<sha>`). Two or three lines on what landed.
```

Only the lead paragraph is required. Each block appears when it has content and
holds its position, so a reader always finds decisions above files, and open
questions below them. A reader scanning the detail pane learns where to look
once, not per task.

**Details is appended to as the work moves, never composed at the end.** The
branch goes in when the branch is cut. A decision goes in when it is taken.
`**Shipped**` closes it. Details written in one pass after the work is finished
cannot help a session that died before that pass — which is the failure this
whole design exists to fix.

The acceptance test stays one question: **could a cold session resume this work
from `details` alone?** Markdown Pro #48 and ICDigital #52 pass. #30 and #31 do
not.

### Documents

- `submit_for_review` for reviewable kinds. This — not `attach_document`, not
  `set_attention` — is what fills the app's Review queue.
- `attach_document` for a plan, then move the task to `in_progress`.
- One task per feature. Check `list_tasks` before `create_task`; a plan for work
  that already has a spec task updates that task, never spawns a second.

### Environment

Read the active environment before writing. Never write board state from a
scratch or test run into Prod. `MARKDOWNPRO_DB` wins; else the
`active-environment` pointer; else Prod.

## 2. `markdownpro-sweep`

Invoked by name. Audits every project, or one when named.

Reads through the MCP tools, not raw SQL. The MCP re-reads the environment
pointer per call, so the sweep can never audit Prod while you work in Dev.

| Finding | Threshold | Action |
|---|---|---|
| `done`/`canceled` carrying any attention flag | always | propose: clear the flag |
| `executing` | > 1 day | propose: clear, the session is gone |
| `ready_to_execute` | > 14 days | ask: is this still live? |
| `needs_review` | > 7 days | report only — your queue, not Claude's fix |
| `todo` with subtasks already ticked | any | propose: `in_progress` |
| `done` with subtasks unticked | any | propose: tick, or state why not |
| `in_progress` with no update | > 14 days | ask |

Thresholds are stated in the skill body so they can be tuned by editing one file.

### Output and consent

Findings are grouped by project, one line each, with the proposed fix beside it.
Then a single batch confirmation:

```
Markdown Pro
  #22 done + ready_to_execute (27d)   → clear flag
  #45 todo + ready_to_execute (27d)   → still live?
Ignis RAM Mobile
  #53 executing (5d)                  → clear → in_progress
  #57 needs_review (4d)               → your queue, no fix

Apply all?
```

**Nothing is written before your reply.** You may answer "all", name exceptions,
or correct a proposal. A `needs_review` finding is reported but never fixed —
resolving it is your verdict to give.

## 3. Session-start hook

`MarkdownPro/Hooks/session-briefing.sh`, installed to `~/.claude/hooks/` and
wired into the `SessionStart` array of `~/.claude/settings.json`, which already
holds a `hooks` block.

A skill loads when Claude judges it relevant. A hook always runs. The briefing
belongs in a hook precisely because its value is being unmissable.

### Behaviour

1. Resolve the database: `MARKDOWNPRO_DB` if set, else the `active-environment`
   pointer in `~/Library/Application Support/MarkdownPro/`, else Prod. Identical
   order to the app and the MCP server.
2. Open it **read-only** (`sqlite3 -readonly`). The hook never writes.
3. Match `projects.repo_path` against the session directory. No match → exit 0
   with no output.
4. On a match, print the project's open tasks (`backlog`, `todo`, `in_progress`)
   and a count of stale flags, naming the sweep.

```
Markdown Pro — 3 open
  #39 todo  high  Status bar feature
  #42 todo        Add images/photos to MD at spec
  #45 todo        Pre-spec brief  [spec awaiting review, 27d]
4 stale flags on this board — run /markdownpro-sweep
```

### Failure is silent

Any error — missing database, locked file, absent `sqlite3`, malformed pointer —
exits 0 with no output. A session must never fail to start because of a
briefing. The hook is also silent on a clean board with no open tasks, and in
every repository that maps to no project, so unrelated work is untouched.

### Blocker: `repo_path` is empty

`projects.repo_path` is `NULL` for all four projects. The column has existed
since schema v3 but was never filled; `permission_preset` and `use_worktree`
carry their defaults beside it.

Nothing can map a directory to a project until it is set once per project in
Project Settings. This is a data step, not a code change, and it also unblocks
Launch — `LaunchScriptBuilder` needs the same value.

## File layout

```
MarkdownPro/
  Skills/
    markdownpro-board.skill.md
    markdownpro-sweep.skill.md
  Hooks/
    session-briefing.sh
```

`MarkdownPro/` is an Xcode synchronized folder, so both directories join the app
target automatically, and resources flatten into `Contents/Resources/`. The
`<name>.skill.md` convention keeps every basename unique in that flat namespace —
which is why the files are not named `SKILL.md` in per-skill directories.

## Testing

**The skills are prose and are verified by use.** One real task is walked end to
end — created, spec submitted, reviewed, plan attached, executed, finished —
confirming each flag is set and cleared by its owner, subtasks stay at milestone
altitude, and `details` passes the cold-session test.

**The hook is code and gets real tests.** A shell test drives
`session-briefing.sh` against a scratch database via `MARKDOWNPRO_DB`:

| Case | Expected |
|---|---|
| directory matches no project | exit 0, empty output |
| directory matches a project with open tasks | the briefing lines, in order |
| matching project, clean board | exit 0, empty output |
| database file absent | exit 0, empty output |
| rows carrying stale flags | correct stale count |
| pointer file names Dev | reads the Dev database, not Prod |

The failure-path cases are the point: a hook that breaks a session start is
worse than no hook.

## Out of scope

- **Generalising the Settings → Skills installer** to a skill set. Needed before
  these ship from the app; sequenced after, so the content is not blocked on
  Swift work. Needs its own task.
- **The review-round protocol** as its own skill (submit → `get_review_feedback`
  → `resolve_annotation` → resubmit). Considered and deferred.
- **Detecting a dead session automatically.** The hook and the sweep both find
  stale `executing` flags after the fact. Detecting the death itself needs
  liveness the app does not have — that is task #39.
- **Filling `repo_path`.** A manual data step, called out above.

## Open questions

**Skill naming.** A skill is invoked by its own name, so the sweep is
`/markdownpro-sweep`. `mp-sweep` would be shorter to type at the cost of
discoverability. Current choice: the long form.
