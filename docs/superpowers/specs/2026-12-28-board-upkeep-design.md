# Keeping the board current

Board upkeep, steps 2 and 3. Status: waiting for Maxim's review.

## Goal

The board should match the work without Maxim or Claude having to remember it.
Finished work leaves Review, commits reach their task, and a task moves to Done
only when there is proof.

**Not included:** Claude Duet, starting sessions from the app, sync between
Macs, and any automatic cancel or approval.

**It has failed if** a task is marked Done when it isn't, or the reminders are
noisy enough to ignore.

## Already in place (2026-12-28)

- The start hook and the two board skills are installed on this Mac.
- All six projects have their repo folder set.
- 47 old files left Review. They show **Superseded**, the closest existing label.

## What you'd see

**1. Finishing a task tidies up after itself.** When a task moves to Done or
Canceled, by you or by Claude:

- its files leave Review and show **Closed with task**, never Approved;
- its flag (Needs review, Executing and so on) is cleared;
- the task's activity says which files were closed.

Comments stay on the file. Reopening the task does not put files back in Review;
submitting them again does.

The 46 files closed today on finished tasks get the new label, and the 8 finished
tasks that still carry an old flag lose it.

**2. Claude is reminded after a commit or merge.** After `git commit`,
`git merge` or `gh pr merge` in a project's folder, Claude gets one short note:

```
CarCombat: you just committed b69248fd.
In progress: #159 Carsmith car pipeline, #160 New env assets.
Update the task this belongs to, or create one if none fits.
```

You don't see a prompt, and it never blocks the commit. Folders that belong to no
project get nothing.

**3. A daily check at 09:00.** Claude Desktop runs it on this Mac. It fetches
each repo, reads what reached the main branch since the last check, and compares
that with the open tasks. The result is one short summary:

```
Moved to Done
  #192 Close files with their task: merged in PR 9, tests pass
Needs you
  #160 New env assets: 25 models committed, 70 still wait for your review
Looks stale
  #65 Integration with local LLM: untouched for 121 days
```

A day with no changes and nothing new to report gives one line.

## What moves by itself

| Move | Proof needed |
|---|---|
| To In Progress | a new commit names the task, and it is in Todo or Backlog |
| To Done | all five rules below |

To Done needs every one of these:

1. The work is on the main branch.
2. The commit or pull request names the task, and what it changes matches what
   the task asks for.
3. The project's tests pass on that exact version, run in a separate copy so
   your open files are not touched.
4. No open subtasks, no unanswered comments, and no file sent back for changes.
5. Nothing in the task says it waits for you, for a release, or for a check by
   look, sound or feel.

Each move adds a note with the link and the test result. If you move a task back,
the check leaves it alone until a new commit names it.

**Always waits for you:** cancellations, spec approvals, unclear matches, and
anything judged by look or feel. Stale tasks are only listed: In Progress after
14 days without an update, Review after 7, Todo and Backlog after 60.

**The first week only proposes.** The summary says what it would have moved, and
nothing moves until you say the proposals were right.

## Limits

- The check needs Claude Desktop open and the Mac awake. After missed days it
  runs once, not once per day.
- Cloud work counts once it is pushed. Cloud chats can't reach the board, so the
  daily check is what catches them.
- CarCombat's tests need Unity, which may be open with your work. Its tasks are
  proposed, never moved, until there is a safe way to run them.
- A project with no working test command is also propose-only.
- The check uses your Claude plan's limits. It stops early when no repo and no
  task has changed.

## Approaches

| | Good | Bad |
|---|---|---|
| **A. App rule, commit reminder, daily check (picked)** | each leak is fixed where it happens; the check is a safety net | three small parts |
| B. Daily check only | one part | the board is up to a day behind, and Review fills up again between checks |
| C. The app reads git itself and moves tasks | works without Claude | can't judge whether a commit finishes a task, only that it names it |

Maxim agreed to the order in A on 2026-12-28.

## How it is built

- **Core:** `Repository.updateTask` closes pending files and clears the flag in
  the same transaction as the status change, so the app and the MCP server both
  get it. New `DocumentState.closed`. A migration relabels superseded files on
  finished tasks and clears their old flags.
- **Commit reminder:** `MarkdownPro/Hooks/commit-reminder.sh`, a `PostToolUse`
  hook on Bash, filtered with `if` to the three commands. It finds the project the
  way `session-briefing.sh` does, reads the board read-only, and stays silent on
  any error.
- **Daily check:** the `markdownpro-sweep` skill gains a daily mode with the rules
  above. A local scheduled task in Claude Desktop runs it. It writes only through
  the `markdownpro` MCP tools.
- **Test commands** are listed per project in the skill. For Markdown Pro that is
  `cd Core && swift test`.
- **Tests:** Core tests for closing, reopening and the migration; shell tests for
  the hook like the existing ones; the daily rules tried on a copy of the board.

## Order

1. App rule and migration, then a new release build on this Mac.
2. Commit reminder.
3. Daily check, proposing only for the first week.
