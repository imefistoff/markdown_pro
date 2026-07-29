# Pre-Spec Brief, and Plans That Launch Without Asking — Design

**Date:** 2026-07-29
**Status:** Round 2 — awaiting review
**Task:** #53

## Problem

Two problems at opposite ends of the same pipeline.

**Nothing exists before the spec.** Claude launches into `writing-plans` from an
approved spec and into `subagent-driven-development` from an approved plan, but
whoever writes the spec has already made every load-bearing decision: what the
thing is for, what it's worth, what shape it takes, what it must not do. Those
get made once, silently, by one agent, and the review round is the first time
you see them — by which point they read as settled. A bare task like #43
("we need to have a discussion about that when I will run that task") is the
symptom: there's no artifact for "here's what this could be, and here's where
the perspectives disagree".

**The plan asks for an approval that buys nothing.** The real workflow: you ask
for a spec from a task or from a live Warp session; Claude writes it and submits
it; you review it *without closing that session*; you approve, and the same
session continues into planning and implementation with its context intact. The
plan is your global view of what's about to happen — you want to see it, and
sometimes comment on it — but the gate already happened at the spec. Requiring
a second verdict adds a click that decides nothing.

What the plan's reviewability *is* load-bearing for is launch, and only by
accident: a plan becomes launchable by reaching `approved`. So if you close the
window mid-flow, the plan is stranded unless you go and approve it.

## Goals

- A **brief**: a short reviewable document *before* the spec, capturing the
  what and why, explicitly including where perspectives disagree.
- Produced by a **round table** of perspectives — architect, designer, product
  owner, domain expert — opted into with a checkbox on the session dialog.
- The round table ships **as a skill inside this repo**, installable into
  Claude Code from Settings.
- A **plan is launchable the moment it exists** and is never approvable. Walking
  away from a session leaves the plan runnable from the dashboard.
- A plan can still be **opened for review on demand** — rendered, annotatable,
  with no verdict bar.

## Non-Goals (YAGNI)

- **Making plans re-runnable after a cancelled session.** Already solved:
  `Store.cancelExecution` restores `ready_to_execute` (task #26). Verified.
- A brief for every task. Most bugs go straight to a spec, or to no document.
  The brief is opt-in.
- Interviewing you during brief production. The round table runs standalone and
  surfaces disagreements *in the document*, where they can be annotated. The
  review round is the interview, and it's asynchronous.
- A separate **Explore** button. The round table is a checkbox on the session
  dialog, not a second entry point.
- Any new review *surface*. Briefs and manually-opened plans use the existing
  Review Center.

## Architecture

### 1. Plans stop being reviewable

`DocumentKind.plan.isReviewable` becomes `false`. Three behaviours fall out of
existing code with no further change, which is the main reason to model it this
way:

| Existing guard | Effect once `plan` is not reviewable |
|---|---|
| `submit_for_review` requires `kind.isReviewable` | A plan can no longer be submitted |
| `attach_document` requires `!kind.isReviewable` | A plan is attached instead |
| `applyVerdict` requires `doc.kind.isReviewable` | A plan can never be approved or rejected |
| `reviewQueue()` filters `state = 'needs_review'` | A plan never appears in the queue |

Claude therefore calls `attach_document(kind: "plan")` where it used to call
`submit_for_review`. `attachDocument` gains one behaviour: attaching a **plan**
also sets the task's attention to `ready_to_execute` and logs it, so the board
tells you a plan is waiting without demanding anything. Attaching any other
kind is unchanged.

### 2. Launch is gated on existence, not approval

`launch_kind` (the sub-select in `Repository.taskSelect`) and
`latestApprovedDocument` currently both require `state = 'approved'` and
`kind IN ('spec','plan')`. Both become:

```sql
WHERE task_id = ?
  AND (kind = 'plan' OR (kind IN ('brief','spec') AND state = 'approved'))
ORDER BY COALESCE(updated_at, created_at) DESC, id DESC
LIMIT 1
```

A plan counts whatever its state; a brief or spec must be approved. Because a
plan is written after its spec, ordering by recency naturally prefers it.

`latestApprovedDocument` is renamed **`latestLaunchableDocument`** — the old
name would now be a lie, and this is exactly the kind of drift that produces
bugs nobody can see.

**`LaunchButton` drops the attention condition.** It currently requires
`attention == .readyToExecute && launchKind != nil`; it becomes `launchKind !=
nil` alone. This is the fix for "the plan should be launchable in case I close
or leave it": attention is a *notification* that something is waiting, not a
permission slip. Clearing the chip must not disarm the button.

### 3. The brief is a fourth document kind

`DocumentKind` gains `case brief`, with `isReviewable == true`. The pipeline:

```
brief  → review → approve → launch: write the spec
  ↓
spec   → review → approve → launch: write the plan
  ↓
plan   → attached, launchable immediately → launch: execute
```

**No migration.** `documents.kind` is plain TEXT with no CHECK constraint
(validated in Swift, per the house rule), so a new kind needs no schema change
and no `user_version` bump.

The kind-enumerating SQL sites and what each becomes:

| Site | Becomes |
|---|---|
| `taskSelect` (`launch_kind`) | the predicate in §2 |
| `latestLaunchableDocument` | the predicate in §2 |
| `reviewQueue()` | `kind IN ('proposal','brief','spec')` — plan removed, brief added |

These three drifting apart is the main risk in this change; a Core test asserts
they agree on the launchable set.

A brief launch behaves like a spec launch: **plan permission mode forced**
regardless of the project preset (it writes a document, it doesn't touch code),
and a worktree when the project enables one, per #28.
`ProjectLaunchSettings` gains `briefPrompt`, stored in `launch_templates` under
the `brief` key alongside `spec`, `plan` and #44's `discuss`. Default:

> Write the implementation spec for MarkdownPro task {task_id} —
> {task_title} from the approved brief @{doc}. Call `get_review_feedback`
> first and honour the comments on the brief. Submit the spec with
> `submit_for_review`.

### 4. Opening a document for review on demand

The Review Center shows `reviewQueue()`, which is by definition documents
awaiting a verdict. Opening a plan needs a second, explicit path.

`Store` gains `manualReviewDocument: LinkedDocument?`, set from an **Open in
Review** action in the task detail's document list. `ReviewCenterView` renders
it exactly as a queue item, with one difference: the verdict bar is hidden when
the document's kind is not reviewable.

Annotating is unchanged and is the point — `addAnnotation` needs only a document
id, and `get_review_feedback` returns annotations regardless of state, so
comments on a plan reach Claude through the same call as comments on a spec.
*(To verify during implementation: that the MCP `get_review_feedback` handler
does not itself gate on kind or state.)*

Discard (#51) stays available, so a stale plan can be dropped.

### 5. The round table

A checkbox — **Round table (architect / designer / product owner / domain
expert)** — on the session confirm dialog, shown only for a `.discussion`
launch. Ticking it swaps the prompt template and **recomposes the script shown
in the sheet**, so what you approve is always what will run.

That recomposition needs the sheet to rebuild the script, which today it cannot:
`LaunchRequest` carries an already-composed `LaunchScript`. It gains the task
and the project settings so it can call the builder again. Default is unticked
on every launch; the choice is not remembered, because most sessions are "let's
talk about this bug" and four agents for that is waste.

`ProjectLaunchSettings` gains `roundTablePrompt` (key `round_table`), editable
like the others. Default:

> MarkdownPro task {task_id} in project {project} — "{task_title}"
> ({status}, {priority} priority).
>
> {task_details}
>
> Use the `round-table` skill to explore this from four independent
> perspectives before any solution is chosen. Synthesize them into a brief and
> submit it with `submit_for_review(kind: "brief")`.

The four perspectives and the synthesis rules live in the skill, not in this
prompt — the prompt names the skill, the same principle as #17, so tuning the
method is editing a document rather than editing a text field.

### 6. Shipping and installing the skill

The skill lives at **`MarkdownPro/Skills/round-table.skill.md`** — one file that
is both the repo source of truth and the bundled resource. A single file rather
than a `skills/round-table/SKILL.md` pair because two copies drift, and the
Xcode synchronized folder flattens resources into `Contents/Resources/` where
a file literally named `SKILL.md` is a name collision waiting to happen.

Settings gains a **Skills** section:

```
round-table                              [ Install ]
→ ~/.claude/skills/round-table/SKILL.md
```

`SkillInstaller` (app target) reads the bundled resource and writes it to
`~/.claude/skills/round-table/SKILL.md`, creating the directories. It compares
content to report one of three states — *Not installed* / *Installed* /
*Update available* — and always shows the destination path, so where the file
went is never a mystery. The app is not sandboxed (no entitlements file, no
`ENABLE_APP_SANDBOX`), so it may write there; `~/.claude/skills/` does not
currently exist on this machine and will be created.

The skill's own content — the four perspectives, and the requirement that the
synthesis names disagreements rather than resolving them silently — is the
substance of this feature. A synthesis that launders four perspectives into one
confident voice has thrown away the only thing four perspectives bought.

### 7. MCP

- `submit_for_review`: kind enum becomes `proposal | brief | spec`. Plan
  removed, brief added.
- `attach_document`: now accepts `plan`, and its description explains that
  attaching a plan arms Launch.
- Tool descriptions state the brief → spec → plan order and that plans are
  never approved.

The MCP binary must be rebuilt after this lands, or `submit_for_review(plan)`
keeps being accepted by the running server — a known sharp edge in this repo.

## Error handling

- **A plan attached to a task with no approved spec** — allowed. Launch arms.
  Nothing in the pipeline requires the stages to have happened in order.
- **`submit_for_review(kind: "plan")` from an old MCP binary** — the old binary
  accepts it and writes a `needs_review` plan, which the new `reviewQueue()`
  filter hides. The document is still launchable (§2 ignores state for plans),
  so the effect is a stale flag, not a stuck task. Rebuilding the server fixes
  it; no migration.
- **Round table ticked on a project with no repo path** — same as every launch:
  *Set repo path…* opens Project Settings.
- **Install with `~/.claude/skills/round-table/SKILL.md` already present and
  modified** — reported as *Update available*; installing overwrites. The file
  is generated, not hand-edited; edits belong in the repo copy.
- **A brief approved but no spec ever submitted** — the task keeps the brief as
  its launchable document, so Launch re-runs spec-writing. Idempotent.

## Testing

Core — where the logic lives, and fast:

- `plan` is not reviewable: `submit_for_review` rejects it, `attach_document`
  accepts it, `applyVerdict` on it throws.
- Attaching a plan sets `ready_to_execute` and logs; attaching a note does not.
- An attached (never-approved) plan is the task's `launchKind` and its
  `latestLaunchableDocument`.
- A plan outranks its own approved spec; an approved spec is launchable with no
  plan present; an unapproved spec is not.
- The kind-enumerating SQL sites agree on the launchable set — the drift risk.
- `brief` is reviewable, appears in the queue, and a brief launch forces plan
  mode against an unsafe preset while honouring the worktree toggle.
- `briefPrompt` and `roundTablePrompt` round-trip through `launch_templates` and
  delete their row when reset to default.
- A brief → spec → plan sequence leaves exactly one launchable document at each
  stage.
- `SkillInstaller` state machine over a temp directory: not-installed →
  install → installed → modify → update-available. (Injectable destination —
  never the real `~/.claude`, per the isolation rule that already burned us.)

UI — only what is genuinely visual:

- Launch is armed on a task whose plan was attached and never approved.
- **Open in Review** on a plan renders it with annotations and **no verdict
  bar**; a queued spec still shows one.
- The round-table checkbox rewrites the script shown in the session dialog.

## Decisions taken

1. **Plans are launchable, never approvable** (round 1 review). Reverses this
   spec's round-1 position. The spec review is the gate; the plan is a global
   view and a safety net.
2. Launch gates on document *existence*, not on the attention flag — otherwise
   clearing a chip disarms a plan.
3. The pre-spec artifact is its own kind, not a rough first round of the spec.
4. The round table is a checkbox on the session dialog, not a second button.
5. The skill ships in the repo and installs into `~/.claude/skills/` from
   Settings.
