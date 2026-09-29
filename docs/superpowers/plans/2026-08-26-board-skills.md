# Board Skills — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give Claude a written procedure for the Markdown Pro board — two skills and a session-start hook — so attention flags get cleared, subtasks stay at milestone altitude, and task text follows one shape.

**Architecture:** Two prose skills shipped from the repo at `MarkdownPro/Skills/`, following the `round-table.skill.md` convention. One `bash` hook script at `MarkdownPro/Hooks/`, reading the shared SQLite database read-only and printing a briefing on `SessionStart`. The hook is the only code, and it is the only thing with automated tests; the skills are verified by walking a real task through them.

**Tech Stack:** Markdown with YAML frontmatter (skills), `bash` + `/usr/bin/sqlite3` (hook and its tests). No new Swift, no new dependencies.

**Spec:** `docs/superpowers/specs/2026-08-25-board-skills-design.md`

## Global Constraints

- **No external dependencies anywhere.** The hook uses `bash` and the system `/usr/bin/sqlite3` only. No `jq`, no Python, no Homebrew tools.
- **The hook never writes.** Every database read uses `sqlite3 -readonly`.
- **The hook never fails a session.** Every error path — missing database, absent `sqlite3`, malformed pointer, locked file — exits 0 with no output.
- **Environment resolution must match `Core/Sources/MarkdownProCore/Database.swift:15-73` exactly:** `MARKDOWNPRO_DB` (tilde expanded) wins; else the `active-environment` pointer file in `~/Library/Application Support/MarkdownPro/`; else Prod. Valid pointer values are `prod`, `dev`, `test` — anything else, including missing or empty, resolves to Prod. File names are `markdownpro.sqlite`, `markdownpro-dev.sqlite`, `markdownpro-test.sqlite`.
- **Skill file naming:** `MarkdownPro/Skills/<name>.skill.md`, one file per skill. Not `SKILL.md` in a subdirectory — `MarkdownPro/` is an Xcode synchronized folder and resources flatten into `Contents/Resources/`, where basenames must stay unique.
- **The hook's test script must live outside `MarkdownPro/`** for the same reason: anything inside that folder joins the app target and ships in the bundle.
- Timestamps in `tasks.updated_at` and `documents.updated_at` are ISO-8601 with fractional seconds and a `Z` suffix. `julianday()` parses them directly — verified against the live database.

## File Structure

| File | Responsibility |
|---|---|
| `MarkdownPro/Skills/markdownpro-board.skill.md` | The lifecycle procedure: attention flags, task text shape, subtasks, progress notes, documents, environment. |
| `MarkdownPro/Skills/markdownpro-sweep.skill.md` | The staleness audit: rules, thresholds, grouped output, batch confirmation. |
| `MarkdownPro/Hooks/session-briefing.sh` | `SessionStart` hook. Resolves the database, matches the directory to a project, prints open tasks and a stale count. |
| `scripts/test-session-briefing.sh` | Shell tests for the hook, driven by scratch databases via `MARKDOWNPRO_DB` and a fake `HOME`. |

---

### Task 1: The `markdownpro-board` skill

**Files:**
- Create: `MarkdownPro/Skills/markdownpro-board.skill.md`

**Interfaces:**
- Consumes: nothing.
- Produces: the skill name `markdownpro-board`, referenced by Task 2's skill body and by Task 4's install step.

- [ ] **Step 1: Write the skill file**

Create `MarkdownPro/Skills/markdownpro-board.skill.md` with exactly this content:

````markdown
---
name: markdownpro-board
description: Use when creating or updating a Markdown Pro task, submitting a spec or plan for review, starting work on a task, or finishing a session that had a task open - keeps attention flags, subtasks and task text honest so tasks do not go stale.
---

# Driving the Markdown Pro board

The board is written by two actors. The app writes what the user does. The
`markdownpro` MCP server writes what you do. Your half needs a procedure,
because every flag you set is a flag someone has to clear.

## The invariant

**A `done` or `canceled` task carries no attention flag.** Check this before
every status change to `done` or `canceled`. It is the single most violated
rule on this board.

## Attention flags

Each flag has one owner and one clearing condition.

| Flag | You set it | You clear it |
|---|---|---|
| `needs_review` | via `submit_for_review` only, never by hand | never — the user's verdict clears it |
| `changes_requested` | never — the user's verdict sets it | by resubmitting the next round |
| `ready_to_execute` | when a launchable document lands | when work starts, or when the task ends |
| `executing` | at launch | **at the end of your session — always** |

`executing` is the dangerous one. A session that ends without clearing it
leaves a task nothing can recover except the user's hands or
`markdownpro-sweep`. Treat clearing it as part of finishing, in the same
breath as the final status update — never as a separate step that a context
reset can lose.

Before you stop working on a task, run this check:

1. Is the status right?
2. Is the attention flag either correct or gone?
3. Are the subtasks you created ticked?
4. Does `details` say what the next session needs?

## Task text

**Title** — an imperative phrase naming the outcome, under 60 characters. No
`BUG:` or `FIX:` prefix; the labels carry the kind.

Good: `Hide consent text of skipped sections in workflow summary`
Bad: `BUG i cannot do anything with disappeared docs in review`

**Details** — a lead paragraph, then bold-labelled blocks in this fixed order.
Only the lead paragraph is required; each block appears when it has content and
holds its position, so a reader always finds decisions above files.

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

**Append to `details` as the work moves. Never compose it at the end.** The
branch goes in when the branch is cut. A decision goes in when it is taken.
`**Shipped**` closes it. Details written in one pass after the work is
finished cannot help a session that died before that pass.

Acceptance test, one question: **could a cold session with none of your
context resume this work from `details` alone?**

## Subtasks

**Default: none.**

Create them only when all three hold:

1. the task has three or more parts that ship independently;
2. no plan document already lists those parts;
3. you will tick each one as it passes.

Between three and seven. More than seven means the task should be split, or it
needs a plan rather than a checklist.

**Altitude test: if it names a file, it belongs in the plan, not in a
subtask.** A subtask names a phase — `Schema v3 + DocumentKind spec/plan`,
`QA checklist §9`. It does not name an edit.

**Tick immediately**, the moment the part passes. Never batch at the end,
because the end is exactly the moment a session may not reach.

**When a plan lands on a task that already carries subtasks**, collapse them
to the plan's milestones. Two lists at one altitude always leaves one
abandoned.

## Progress notes

`add_progress_note` at each milestone: spec submitted, review round closed,
plan written, branch green, merged. One short factual line each.

The purpose is recovery, not record-keeping. A session that dies after three
hours should leave enough behind for a cold session to resume.

## Documents

- `submit_for_review` for a spec. This — not `attach_document`, not
  `set_attention` — is what puts it in the app's Review queue.
- `attach_document` for a plan, then move the task to `in_progress`.
- **One task per feature.** Check `list_tasks` before `create_task`. A plan for
  work that already has a spec task updates that task; it never spawns a
  second one.
- After a verdict of changes requested: read `get_review_feedback`, address
  each open annotation, `resolve_annotation` each one, then resubmit. The
  resubmission opens the next round.

## Environment

Three databases exist: Prod, Dev, Test. Resolution order is `MARKDOWNPRO_DB`,
then the `active-environment` pointer, then Prod. The MCP server re-reads the
pointer per call, so it follows the app.

Never write board state from a scratch or test run into Prod. If you are
unsure which environment is live, ask before writing.
````

- [ ] **Step 2: Verify the frontmatter parses**

Run:

```bash
head -4 MarkdownPro/Skills/markdownpro-board.skill.md
```

Expected: a `---` line, a `name:` line reading `markdownpro-board`, a
`description:` line, and a closing `---`. The description must be one line —
a wrapped description breaks skill discovery.

- [ ] **Step 3: Verify the file is unique in the flattened resource namespace**

Run:

```bash
find MarkdownPro -name '*.skill.md' -exec basename {} \; | sort | uniq -d
```

Expected: no output. Any duplicate basename would collide in
`Contents/Resources/`.

- [ ] **Step 4: Commit**

```bash
git add MarkdownPro/Skills/markdownpro-board.skill.md
git commit -m "feat(skills): board lifecycle procedure (#63)"
```

---

### Task 2: The `markdownpro-sweep` skill

**Files:**
- Create: `MarkdownPro/Skills/markdownpro-sweep.skill.md`

**Interfaces:**
- Consumes: the skill name `markdownpro-board` from Task 1, referenced in the sweep's closing line.
- Produces: the skill name `markdownpro-sweep`, named by Task 3's hook output and Task 4's install step.

- [ ] **Step 1: Write the skill file**

Create `MarkdownPro/Skills/markdownpro-sweep.skill.md` with exactly this content:

````markdown
---
name: markdownpro-sweep
description: Use when asked to sweep, audit, or clean up the Markdown Pro board, when a session briefing reports stale flags, or when tasks look out of date - finds stale attention flags and status contradictions across every project and proposes a fix for each.
---

# Sweeping the Markdown Pro board

Finds tasks whose recorded state has drifted from reality, and proposes one
fix per finding. **Nothing is written before the user confirms.**

## Scope

Every project, unless the user names one.

Read through the `markdownpro` MCP tools, never through raw SQL. The MCP
re-reads the environment pointer on each call, so the sweep audits whatever
environment is live. Reading the SQLite file directly would audit Prod while
the user works in Dev.

## Gather

1. `list_projects` — ids and names.
2. `list_tasks` per project — status, attention, subtask counts, `updated_at`.

Ages are measured from `updated_at`, in whole days.

## Rules

| Finding | Threshold | Proposal |
|---|---|---|
| `done` or `canceled` carrying any attention flag | always | clear the flag |
| `executing` | > 1 day | clear it — the session is gone — and set the status the work actually reached |
| `ready_to_execute` | > 14 days | ask whether it is still live |
| `needs_review` | > 7 days | **report only** — the user's verdict is the only thing that clears it |
| `todo` with one or more subtasks ticked | any | move to `in_progress` |
| `done` with subtasks unticked | any | tick them, or say why they were abandoned |
| `in_progress` with no update | > 14 days | ask whether it is still live |

These thresholds are the defaults. If the user asks for a different window,
use theirs for that run.

## Report

Group by project. One line per finding: id, what is wrong, the age, and the
proposed fix.

```
Markdown Pro
  #22 done + ready_to_execute (27d)   → clear flag
  #45 todo + ready_to_execute (27d)   → still live?
Ignis RAM Mobile
  #53 executing (5d)                  → clear → in_progress
  #57 needs_review (4d)               → your queue, no fix

Apply all?
```

Then stop and wait.

A clean board gets one line: nothing stale. Do not pad it.

## Apply

The user answers with everything, a subset, or a correction. Apply only what
they name.

- Clearing a flag: `set_attention` with no flag.
- Status changes: `update_task`.
- Subtasks: `set_subtask_done`.
- Anything the user answers with context — "#45 is still live, I have not
  reviewed it" — belongs in `details` or a progress note, not just in the
  chat.

Never resolve a `needs_review` finding. Reporting it is the whole action.

## After

If the sweep found repeat offenders — the same task going stale twice — say
so. The fix is upstream, in how the task was left, which is
`markdownpro-board`'s job.
````

- [ ] **Step 2: Verify the frontmatter parses**

Run:

```bash
head -4 MarkdownPro/Skills/markdownpro-sweep.skill.md
```

Expected: `---`, `name: markdownpro-sweep`, a single-line `description:`, `---`.

- [ ] **Step 3: Commit**

```bash
git add MarkdownPro/Skills/markdownpro-sweep.skill.md
git commit -m "feat(skills): board staleness sweep (#63)"
```

---

### Task 3: The session-briefing hook

Test-driven: the test script is written and made to fail before the hook exists.

**Files:**
- Create: `scripts/test-session-briefing.sh`
- Create: `MarkdownPro/Hooks/session-briefing.sh`

**Interfaces:**
- Consumes: the skill name `markdownpro-sweep` from Task 2, printed in the stale-flag line.
- Produces: `MarkdownPro/Hooks/session-briefing.sh`, an executable taking no arguments, reading `CLAUDE_PROJECT_DIR` (falling back to `PWD`), `MARKDOWNPRO_DB` and `HOME` from the environment, writing the briefing to stdout, always exiting 0.

- [ ] **Step 1: Write the failing test**

Create `scripts/test-session-briefing.sh`:

```bash
#!/bin/bash
# Tests for MarkdownPro/Hooks/session-briefing.sh.
# Each case builds a scratch database and runs the hook against it.

set -u

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
hook="${repo_root}/MarkdownPro/Hooks/session-briefing.sh"
failures=0

fail() {
  printf 'FAIL: %s\n' "$1"
  printf '  expected: %s\n' "$2"
  printf '  actual:   %s\n' "$3"
  failures=$((failures + 1))
}

pass() { printf 'ok: %s\n' "$1"; }

# Builds a database with one project and the given task rows.
# $1 = db path, $2 = repo_path for the project, rest = SQL task inserts.
make_db() {
  local db="$1" repo_path="$2"
  shift 2
  sqlite3 "$db" "
    CREATE TABLE projects (id INTEGER PRIMARY KEY, name TEXT, archived INTEGER DEFAULT 0, repo_path TEXT);
    CREATE TABLE tasks (id INTEGER PRIMARY KEY, project_id INTEGER, title TEXT, status TEXT,
                        priority TEXT, attention TEXT, updated_at TEXT);
    CREATE TABLE documents (id INTEGER PRIMARY KEY, task_id INTEGER, kind TEXT, state TEXT, updated_at TEXT);
    INSERT INTO projects (id, name, archived, repo_path) VALUES (1, 'Test Project', 0, '${repo_path}');
  "
  local statement
  for statement in "$@"; do
    sqlite3 "$db" "$statement"
  done
}

# No `return 0` here: case 4 asserts the hook's own exit status, and a wrapper
# that always succeeds would make that assertion impossible to fail.
run_hook() {
  local dir="$1" db="$2" home="${3:-$HOME}"
  CLAUDE_PROJECT_DIR="$dir" MARKDOWNPRO_DB="$db" HOME="$home" bash "$hook" 2>/dev/null
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

now_minus_days() { date -u -v-"$1"d +%Y-%m-%dT%H:%M:%S.000Z; }

# --- Case 1: directory matches no project -> silent
db1="${tmp}/case1.sqlite"
make_db "$db1" "/some/other/repo" \
  "INSERT INTO tasks VALUES (1, 1, 'Anything', 'todo', 'high', NULL, '$(now_minus_days 0)');"
out="$(run_hook "${tmp}/unrelated" "$db1")"
if [ -z "$out" ]; then pass "no matching project is silent"; else
  fail "no matching project is silent" "" "$out"; fi

# --- Case 2: matching directory with open tasks -> briefing
db2="${tmp}/case2.sqlite"
make_db "$db2" "${tmp}/repo" \
  "INSERT INTO tasks VALUES (7, 1, 'Fix the thing', 'todo', 'high', NULL, '$(now_minus_days 0)');" \
  "INSERT INTO tasks VALUES (8, 1, 'Old finished work', 'done', 'low', NULL, '$(now_minus_days 0)');"
out="$(run_hook "${tmp}/repo" "$db2")"
case "$out" in
  *"Test Project"*"1 open"*"#7"*"Fix the thing"*) pass "briefing lists open tasks" ;;
  *) fail "briefing lists open tasks" "header, then #7 Fix the thing" "$out" ;;
esac
case "$out" in
  *"#8"*) fail "done tasks are excluded" "no #8" "$out" ;;
  *) pass "done tasks are excluded" ;;
esac

# --- Case 3: matching project, clean board -> silent
db3="${tmp}/case3.sqlite"
make_db "$db3" "${tmp}/repo" \
  "INSERT INTO tasks VALUES (1, 1, 'Finished', 'done', 'low', NULL, '$(now_minus_days 0)');"
out="$(run_hook "${tmp}/repo" "$db3")"
if [ -z "$out" ]; then pass "clean board is silent"; else
  fail "clean board is silent" "" "$out"; fi

# --- Case 4: database absent -> silent, exit 0
out="$(run_hook "${tmp}/repo" "${tmp}/does-not-exist.sqlite")"
status=$?
if [ -z "$out" ] && [ "$status" -eq 0 ]; then pass "absent database is silent and exits 0"; else
  fail "absent database is silent and exits 0" "empty, status 0" "'${out}', status ${status}"; fi

# --- Case 5: stale flags are counted
db5="${tmp}/case5.sqlite"
make_db "$db5" "${tmp}/repo" \
  "INSERT INTO tasks VALUES (1, 1, 'Done but flagged', 'done', 'low', 'ready_to_execute', '$(now_minus_days 30)');" \
  "INSERT INTO tasks VALUES (2, 1, 'Ghost session', 'in_progress', 'high', 'executing', '$(now_minus_days 5)');" \
  "INSERT INTO tasks VALUES (3, 1, 'Armed long ago', 'todo', 'medium', 'ready_to_execute', '$(now_minus_days 20)');" \
  "INSERT INTO tasks VALUES (4, 1, 'Freshly armed', 'todo', 'medium', 'ready_to_execute', '$(now_minus_days 1)');"
out="$(run_hook "${tmp}/repo" "$db5")"
case "$out" in
  *"3 stale flags"*"markdownpro-sweep"*) pass "stale flags counted, sweep named" ;;
  *) fail "stale flags counted, sweep named" "3 stale flags ... markdownpro-sweep" "$out" ;;
esac

# --- Case 5b: exactly one stale flag reads as singular
db5b="${tmp}/case5b.sqlite"
make_db "$db5b" "${tmp}/repo" \
  "INSERT INTO tasks VALUES (1, 1, 'Ghost session', 'in_progress', 'high', 'executing', '$(now_minus_days 5)');"
out="$(run_hook "${tmp}/repo" "$db5b")"
case "$out" in
  *"1 stale flag on this board"*) pass "one stale flag reads as singular" ;;
  *) fail "one stale flag reads as singular" "1 stale flag on this board" "$out" ;;
esac

# --- Case 6: a worktree under the repo still matches
db6="${tmp}/case6.sqlite"
make_db "$db6" "${tmp}/repo" \
  "INSERT INTO tasks VALUES (1, 1, 'Worktree work', 'in_progress', 'high', NULL, '$(now_minus_days 0)');"
out="$(run_hook "${tmp}/repo/.claude/worktrees/task-63" "$db6")"
case "$out" in
  *"Worktree work"*) pass "worktree directory matches its repo" ;;
  *) fail "worktree directory matches its repo" "Worktree work" "$out" ;;
esac

# --- Case 7: the pointer file selects the database when MARKDOWNPRO_DB is unset
fake_home="${tmp}/home"
support="${fake_home}/Library/Application Support/MarkdownPro"
mkdir -p "$support"
make_db "${support}/markdownpro-dev.sqlite" "${tmp}/repo" \
  "INSERT INTO tasks VALUES (1, 1, 'Dev database task', 'todo', 'high', NULL, '$(now_minus_days 0)');"
make_db "${support}/markdownpro.sqlite" "${tmp}/repo" \
  "INSERT INTO tasks VALUES (1, 1, 'Prod database task', 'todo', 'high', NULL, '$(now_minus_days 0)');"
printf 'dev' > "${support}/active-environment"
out="$(env -u MARKDOWNPRO_DB CLAUDE_PROJECT_DIR="${tmp}/repo" HOME="$fake_home" bash "$hook" 2>/dev/null)"
case "$out" in
  *"Dev database task"*) pass "pointer file selects the dev database" ;;
  *) fail "pointer file selects the dev database" "Dev database task" "$out" ;;
esac

# --- Case 8: an unrecognized pointer value falls back to prod
printf 'nonsense' > "${support}/active-environment"
out="$(env -u MARKDOWNPRO_DB CLAUDE_PROJECT_DIR="${tmp}/repo" HOME="$fake_home" bash "$hook" 2>/dev/null)"
case "$out" in
  *"Prod database task"*) pass "unrecognized pointer falls back to prod" ;;
  *) fail "unrecognized pointer falls back to prod" "Prod database task" "$out" ;;
esac

printf '\n'
if [ "$failures" -eq 0 ]; then
  printf 'All cases passed.\n'
else
  printf '%d case(s) failed.\n' "$failures"
fi
exit "$failures"
```

Make it executable:

```bash
chmod +x scripts/test-session-briefing.sh
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `./scripts/test-session-briefing.sh`

Expected: every case fails, because `MarkdownPro/Hooks/session-briefing.sh`
does not exist. `bash` reports "No such file or directory" on stderr, which
the test discards, so each case reports empty actual output. The exit status
is the failure count.

Note: cases 1, 3 and 4 assert *empty* output and will report `ok` even with no
hook — an absent script produces nothing. That is expected. The cases that
prove the implementation are 2, 5, 6, 7 and 8.

- [ ] **Step 3: Write the hook**

Create `MarkdownPro/Hooks/session-briefing.sh`:

```bash
#!/bin/bash
# SessionStart hook: prints the Markdown Pro board state for the current repo.
#
# Silence is the correct output for every failure and for every directory that
# maps to no project. A session must never fail to start because of a briefing,
# so every error path exits 0 with nothing on stdout.

set -u

support_dir="${HOME}/Library/Application Support/MarkdownPro"
separator=$'\x1f'

# Mirrors Database.resolvedPath in Core: explicit override, then the pointer
# file, then Prod. Any unrecognized pointer value means Prod.
resolve_database() {
  if [ -n "${MARKDOWNPRO_DB:-}" ]; then
    printf '%s' "${MARKDOWNPRO_DB/#\~/$HOME}"
    return
  fi

  local environment="prod" pointer="${support_dir}/active-environment" raw
  if [ -r "$pointer" ]; then
    raw="$(tr -d '[:space:]' < "$pointer" 2>/dev/null)"
    case "$raw" in
      dev|test|prod) environment="$raw" ;;
    esac
  fi

  case "$environment" in
    dev)  printf '%s' "${support_dir}/markdownpro-dev.sqlite" ;;
    test) printf '%s' "${support_dir}/markdownpro-test.sqlite" ;;
    *)    printf '%s' "${support_dir}/markdownpro.sqlite" ;;
  esac
}

command -v sqlite3 >/dev/null 2>&1 || exit 0

database="$(resolve_database)"
[ -r "$database" ] || exit 0

query() {
  sqlite3 -readonly -separator "$separator" "$database" "$1" 2>/dev/null
}

session_directory="${CLAUDE_PROJECT_DIR:-$PWD}"

# The longest matching repo_path wins, so a nested project beats its parent.
# A session inside .claude/worktrees/<slug> matches the repo it came from.
project_id=""
project_name=""
longest_match=0
while IFS="$separator" read -r id name repo_path; do
  [ -n "$repo_path" ] || continue
  case "$session_directory" in
    "$repo_path"|"$repo_path"/*)
      if [ "${#repo_path}" -gt "$longest_match" ]; then
        longest_match="${#repo_path}"
        project_id="$id"
        project_name="$name"
      fi
      ;;
  esac
done < <(query "SELECT id, name, COALESCE(repo_path, '') FROM projects WHERE archived = 0;")

[ -n "$project_id" ] || exit 0

open_count="$(query "SELECT COUNT(*) FROM tasks
  WHERE project_id = ${project_id} AND status IN ('backlog', 'todo', 'in_progress');")"
[ -n "$open_count" ] && [ "$open_count" -gt 0 ] 2>/dev/null || exit 0

# Thresholds mirror the markdownpro-sweep skill.
stale_count="$(query "SELECT COUNT(*) FROM tasks
  WHERE project_id = ${project_id} AND (
        (attention IS NOT NULL AND attention <> '' AND status IN ('done', 'canceled'))
     OR (attention = 'executing'         AND julianday('now') - julianday(updated_at) > 1)
     OR (attention = 'ready_to_execute'  AND julianday('now') - julianday(updated_at) > 14)
     OR (attention = 'needs_review'      AND julianday('now') - julianday(updated_at) > 7)
  );")"

rows="$(query "SELECT t.id, t.status, COALESCE(t.priority, 'none'), t.title,
    COALESCE((SELECT d.kind || ' awaiting review, '
                     || CAST(julianday('now') - julianday(d.updated_at) AS INT) || 'd'
              FROM documents d
              WHERE d.task_id = t.id AND d.state = 'needs_review'
              ORDER BY d.updated_at LIMIT 1), '')
  FROM tasks t
  WHERE t.project_id = ${project_id}
    AND t.status IN ('backlog', 'todo', 'in_progress')
  ORDER BY CASE t.status WHEN 'in_progress' THEN 0 WHEN 'todo' THEN 1 ELSE 2 END,
           CASE COALESCE(t.priority, 'none')
                WHEN 'urgent' THEN 0 WHEN 'high' THEN 1 WHEN 'medium' THEN 2
                WHEN 'low' THEN 3 ELSE 4 END,
           t.id
  LIMIT 8;")"

printf '%s — %s open\n' "$project_name" "$open_count"

while IFS="$separator" read -r id status priority title marker; do
  [ -n "$id" ] || continue
  if [ "$priority" = "none" ]; then priority=""; fi
  if [ -n "$marker" ]; then
    printf '  #%-4s %-12s %-7s %s  [%s]\n' "$id" "$status" "$priority" "$title" "$marker"
  else
    printf '  #%-4s %-12s %-7s %s\n' "$id" "$status" "$priority" "$title"
  fi
done <<< "$rows"

if [ "$open_count" -gt 8 ]; then
  printf '  …and %s more\n' "$((open_count - 8))"
fi

if [ -n "$stale_count" ] && [ "$stale_count" -gt 0 ] 2>/dev/null; then
  if [ "$stale_count" -eq 1 ]; then
    printf '1 stale flag on this board — run /markdownpro-sweep\n'
  else
    printf '%s stale flags on this board — run /markdownpro-sweep\n' "$stale_count"
  fi
fi

exit 0
```

Make it executable:

```bash
chmod +x MarkdownPro/Hooks/session-briefing.sh
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `./scripts/test-session-briefing.sh`

Expected: `All cases passed.` and exit status 0.

If case 5 reports a different count, check the boundary: the fixture has four
flagged rows and expects three stale. The freshly-armed `ready_to_execute` at
1 day is under the 14-day threshold and must not count.

- [ ] **Step 5: Verify it is silent against the real database from an unrelated directory**

Run:

```bash
CLAUDE_PROJECT_DIR=/tmp bash MarkdownPro/Hooks/session-briefing.sh; echo "status=$?"
```

Expected: no output, `status=0`. `repo_path` is empty for every project today,
so nothing can match — which is also why Task 4 fills it.

- [ ] **Step 6: Commit**

```bash
git add MarkdownPro/Hooks/session-briefing.sh scripts/test-session-briefing.sh
git commit -m "feat(hooks): session-start board briefing (#63)"
```

---

### Task 4: Install, wire, and verify end to end

The skills and the hook exist in the repo but nothing loads them yet. This task
makes them live, and fills the one piece of data the hook needs.

**Files:**
- Modify: `~/.claude/settings.json` — add a `SessionStart` entry to the existing `hooks` object
- Create (installed copies): `~/.claude/skills/markdownpro-board/SKILL.md`, `~/.claude/skills/markdownpro-sweep/SKILL.md`, `~/.claude/hooks/markdownpro-session-briefing.sh`
- Modify: `docs/QA_CHECKLIST.md` — a section for the briefing

**Interfaces:**
- Consumes: all three files from Tasks 1-3.
- Produces: nothing later tasks depend on. This is the last task.

- [ ] **Step 1: Install the two skills**

```bash
mkdir -p ~/.claude/skills/markdownpro-board ~/.claude/skills/markdownpro-sweep
cp MarkdownPro/Skills/markdownpro-board.skill.md ~/.claude/skills/markdownpro-board/SKILL.md
cp MarkdownPro/Skills/markdownpro-sweep.skill.md ~/.claude/skills/markdownpro-sweep/SKILL.md
```

The rename from `<name>.skill.md` to `SKILL.md` is what the eventual Settings →
Skills installer will do. Until it exists, this `cp` is the install step.

- [ ] **Step 2: Install the hook script**

```bash
mkdir -p ~/.claude/hooks
cp MarkdownPro/Hooks/session-briefing.sh ~/.claude/hooks/markdownpro-session-briefing.sh
chmod +x ~/.claude/hooks/markdownpro-session-briefing.sh
```

The installed name is prefixed because `~/.claude/hooks/` is shared across every
project, and `session-briefing.sh` is too generic a name to claim there.

- [ ] **Step 3: Wire the hook into settings**

`~/.claude/settings.json` already has a `hooks` object holding `PreToolUse`,
`SubagentStop`, `PostToolUse`, `Notification` and `PermissionRequest`. Add a
`SessionStart` key beside them:

```json
"SessionStart": [
  {
    "hooks": [
      {
        "type": "command",
        "command": "$HOME/.claude/hooks/markdownpro-session-briefing.sh"
      }
    ]
  }
]
```

Then verify the file is still valid JSON — a settings file that fails to parse
disables every hook, silently:

```bash
python3 -c "import json; json.load(open('$HOME/.claude/settings.json')); print('valid')"
```

Expected: `valid`.

- [ ] **Step 4: Fill `repo_path` for each project**

The hook matches the session directory against `projects.repo_path`, which is
`NULL` for all four projects. Set it in the app: Project Settings → repository
path, once per project. This is the same field `LaunchScriptBuilder` needs, so
it also unblocks Launch.

Verify from the shell:

```bash
sqlite3 -readonly ~/Library/Application\ Support/MarkdownPro/markdownpro.sqlite \
  "SELECT id, name, COALESCE(repo_path, '(unset)') FROM projects WHERE archived = 0;"
```

Expected: every row shows a real absolute path. At minimum, Markdown Pro shows
`/Users/maximsargarovschi/Documents/Developer/markdown_pro`.

- [ ] **Step 5: Verify the briefing against the real board**

```bash
CLAUDE_PROJECT_DIR=/Users/maximsargarovschi/Documents/Developer/markdown_pro \
  bash MarkdownPro/Hooks/session-briefing.sh
```

Expected: the Markdown Pro header, its open tasks (7 at the time of writing —
#39, #45, #63, #42, #60, #61, #62), and a stale-flag line naming
`/markdownpro-sweep` (4 stale at the time of writing).

- [ ] **Step 6: Verify it fires on a real session start**

Open a new Claude Code session in this repository. The briefing must appear in
the session's opening context.

If it does not: check the hook path in settings resolves (`$HOME` expansion),
check the installed copy is executable, and run the command by hand to confirm
it still prints. A hook that fails prints nothing and blocks nothing, so silence
is ambiguous by design — the by-hand run is what disambiguates.

- [ ] **Step 7: Verify the skills are discoverable**

In that same new session, confirm `markdownpro-board` and `markdownpro-sweep`
appear in the available skills list, then run `/markdownpro-sweep`.

Expected: a grouped report ending in `Apply all?`, with no writes before an
answer. The known findings at the time of writing are Markdown Pro #22, #26 and
#29 (`done` carrying `ready_to_execute`) and #45 (`ready_to_execute`, 27 days).

- [ ] **Step 8: Extend the QA checklist**

Add a section to `docs/QA_CHECKLIST.md`:

```markdown
## §12 Session briefing hook

- [ ] Open a session in a repo whose project has a `repo_path` — the briefing
      lists that project's open tasks, newest work first.
- [ ] Open a session in an unrelated repo — nothing is printed.
- [ ] Switch the environment to Dev and open a session — the briefing reflects
      the Dev board, not Prod.
- [ ] Rename the database file to simulate a missing database — the session
      still starts, with no briefing and no error.
```

- [ ] **Step 9: Commit**

```bash
git add docs/QA_CHECKLIST.md
git commit -m "docs(qa): checklist for the session briefing (#63)"
```

Note: `~/.claude/settings.json` and the installed copies are outside the repo
and are not committed.

---

## Verification summary

| Claim | How it is proven |
|---|---|
| The hook is silent for unrelated repos | `scripts/test-session-briefing.sh` case 1, plus Task 4 Step 6 |
| The hook never breaks a session | cases 3, 4; Task 4 Step 6 |
| Environment resolution matches Core | cases 7, 8 |
| Worktrees match their repo | case 6 |
| Stale thresholds are right | cases 5, 5b |
| The skills load and are followed | Task 4 Steps 6-7, then one real task walked end to end |

The skills carry no automated test. They are prose, and the honest verification
is use: walk one real task from creation through review, plan, execution and
completion, and check that every flag was cleared by its owner, that subtasks
stayed at milestone altitude, and that `details` passes the cold-session test.
