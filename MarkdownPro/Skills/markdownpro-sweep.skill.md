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
