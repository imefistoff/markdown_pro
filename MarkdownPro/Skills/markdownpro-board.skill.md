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
| `ready_to_execute` | when a plan or an approved document lands | when work starts, or when the task ends |
| `executing` | when you start work | **at the end of your session — always** |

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
- The user can also comment on any file they have open, with no task involved.
  "Apply my comments" without a document → `list_requested_changes`. Edit the
  file, `resolve_annotation` each open comment, then call what `finish_with`
  names: `finish_changes` for such a file, `submit_for_review` for a task's.

## Screenshots in specs

A section about UI that exists, or that has a design, opens with a picture of
it, so the reader sees what the text is about without opening the app.

1. **Get the picture.** The running app, the design (a Figma export), or an
   image already on the task: `get_task` lists them under `images` with their
   paths. For UI that doesn't exist yet, use the design or a mockup, and say in
   the caption that it is one.
2. **Point at the topic.** Crop to the part the section discusses, such as the
   table header. When its place on the screen matters, keep the whole screen
   and draw a box around the part. Draw it into the image file itself.
3. **Save it next to the document**, in `<document name>-images/`, and commit it
   with the document.
4. **Embed it in its section** with a relative path and a caption that says what
   to look at: `![Task header: the new button goes left of Done](my-spec-images/header.png)`.
   Remote URLs don't render in the app.

One picture per UI topic. Skip it when the section isn't about something
visible. If you can't capture one, say so in that section. Check that no
private data is in the shot before you commit it.

To show an image on the task itself, use `attach_image`, then put the marker it
returns, such as `[image 1]`, in `details`.

## Environment

Two installs, each with its own folder. The release app and its bundled
`markdownpro` server use Prod only (`MarkdownPro/`). MarkdownPro Dev and the
unbundled `markdownpro-dev` server use Dev and Test (`MarkdownPro-Dev/`),
default Dev. Resolution order is `MARKDOWNPRO_DB`, then (dev folder only) the
`active-environment` pointer, then the flavor default. The dev server re-reads
the pointer per call, so it follows the app.

Never write board state from a scratch or test run into Prod. If you are
unsure which environment is live, ask before writing.
