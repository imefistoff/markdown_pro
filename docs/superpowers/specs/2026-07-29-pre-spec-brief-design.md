# Pre-Spec Brief — Design

**Date:** 2026-07-29
**Status:** Awaiting review
**Task:** #53

## Problem

The pipeline starts at the spec. Claude launches into `writing-plans` from an
approved spec, and into `subagent-driven-development` from an approved plan —
but nothing exists *before* the spec. Whoever writes the spec has already made
every load-bearing decision: what the thing is for, what it's worth, what shape
it takes, what it must not do. Those decisions get made once, silently, by one
agent, and the review round is the first time you see them — by which point
they're baked into a document that reads as settled.

A bare task like #43 ("Status bar feature… we need to have a discussion about
that when I will run that task") is the symptom. There's no artifact for
"here's what this could be and here's where the perspectives disagree", so the
thinking either doesn't happen or evaporates in a terminal session.

## Goals

- A **brief**: a short, reviewable document that precedes the spec and captures
  the *what and why*, explicitly including where perspectives disagree.
- Produced by **several perspectives in parallel** — architect, designer,
  product owner, domain expert — synthesized into one document, not by a single
  agent's single pass.
- Reviewable through the existing Review Center, with the same rounds,
  annotations and verdicts as a spec.
- An approved brief **launches** the session that writes the spec, the same way
  an approved spec launches the session that writes the plan.

## Non-Goals (YAGNI)

- **Removing plans from the review queue.** The original task asked for this.
  It is deliberately dropped: `plan` being reviewable is precisely what makes a
  plan launchable (see *Why plans stay reviewable* below), and the pipeline
  works today.
- **Making plans re-runnable after a cancelled session.** Already solved —
  `cancelExecution` restores `ready_to_execute` (task #26), so the plan's
  Launch button comes back on its own. Verified in `Store.cancelExecution`.
- A brief for every task. Most bugs and small changes go straight to a spec, or
  to no document at all. The brief is opt-in, launched deliberately.
- Interviewing the user during brief production. The panel runs standalone and
  surfaces disagreements *in the document*, where they can be annotated like
  anything else. (Chosen over an interview flow: the review round already is
  the interview, and it's asynchronous.)
- A new review UI. Briefs render and annotate through the existing surface.

## Why plans stay reviewable

Worth writing down, because the original task asked for the opposite.

`plan` being reviewable is load-bearing for launch. The chain:

1. `submit_for_review(kind: plan)` → document `needs_review`, task
   `needs_review`.
2. You approve → document `approved`, task `ready_to_execute`.
3. The `launch_kind` sub-select (`Repository.taskSelect`) picks the newest
   **approved** document of kind `spec` or `plan` — this is what arms the
   Launch button.
4. `latestApprovedDocument` returns the same row, and
   `LaunchScriptBuilder.script` selects the execution prompt from its kind.

Drop `plan` from `isReviewable` and a plan can never reach `approved`, so steps
3 and 4 find nothing and the Launch-a-plan path disappears entirely. Keeping
plans reviewable costs one extra approval click per plan; removing it costs the
execution pipeline.

## Architecture

### The brief is a fourth document kind

`DocumentKind` gains `case brief`, with `isReviewable == true`. The pipeline
becomes:

```
brief  → review → approve → launch: write the spec
  ↓
spec   → review → approve → launch: write the plan
  ↓
plan   → review → approve → launch: execute
```

Each stage reads the same way: *approving a document launches the session that
consumes it*. A brief produces a spec, a spec produces a plan, a plan produces
the change itself. The brief slots in front without changing that sentence.

**No migration.** `documents.kind` is a plain TEXT column with no CHECK
constraint (validated in Swift, per the house rule), so a new kind needs no
schema change and no `user_version` bump.

Three SQL filters currently enumerate the kinds and must all learn about
`brief`:

| Site | Current | Becomes |
|---|---|---|
| `Repository.taskSelect` (`launch_kind`) | `kind IN ('spec','plan')` | `+ 'brief'` |
| `Repository.reviewQueue()` | `kind IN ('proposal','spec','plan')` | `+ 'brief'` |
| `Repository.latestApprovedDocument` | `kind IN ('spec','plan')` | `+ 'brief'` |

These three enumerations drifting apart is the main risk in this change; a test
asserts all three agree on the launchable set.

### Launching the brief

`LaunchScriptBuilder.script` accepts `.brief` alongside `.spec` and `.plan`.
A brief launch behaves exactly like a spec launch — **plan permission mode
forced** regardless of the project preset (it writes a document, it doesn't
touch code) and a worktree when the project enables one, per the #28 fix.

`ProjectLaunchSettings` gains `briefPrompt`, editable per project and stored in
`launch_templates` under the `brief` key, alongside `spec`, `plan` and the
`discuss` key added by #44. Default:

> Write the implementation spec for MarkdownPro task {task_id} — {task_title}
> from the approved brief @{doc}. Call `get_review_feedback` first and honour
> the comments on the brief. Submit the spec with `submit_for_review`.

### Producing the brief: the panel

A brief is produced by a document-free launch on a bare task — the same
`discussionScript` machinery #44 introduced, with a different prompt. This adds
a second session template rather than new launch plumbing.

`SessionKind` distinguishes the two document-free launches:

- `.discuss` — today's **Start session**: a lightweight conversation about a
  task. Unchanged.
- `.explore` — new **Explore** action: runs the panel and submits a brief.

**Explore** sits beside **Start session** in both places #44 put it: the task
detail action row and the board card's right-click menu. Like Start session it
is available on any task regardless of status — an unexplored task is exactly a
backlog one.

Keeping them separate matters. Most sessions are "let's talk about this bug",
and spinning up four agents for that is waste; conversely an exploration that
degenerates into one agent's opinion is the problem this design exists to fix.

The panel itself lives in the **prompt**, not in app code — the same principle
as #17, so a skill rename is a text edit rather than a release. Default
`explorePrompt`:

> MarkdownPro task {task_id} in project {project} — "{task_title}"
> ({status}, {priority} priority).
>
> {task_details}
>
> Use the `superpowers:dispatching-parallel-agents` skill to explore this from
> four independent perspectives before any solution is chosen: **architect**
> (constraints, risks, what this touches), **designer** (the shape a user would
> actually meet), **product owner** (what it's worth, what to cut), **domain
> expert** (the gotchas someone who has built this before would name).
>
> Synthesize them into one brief: the problem in your own words, the options
> considered, a recommendation, and — required — a section naming where the
> perspectives disagreed and what the disagreement hinges on. Do not resolve a
> disagreement by picking silently; surface it.
>
> Submit the brief with `submit_for_review(kind: "brief")`.

The disagreement section is the point of the whole exercise. A synthesis that
launders four perspectives into one confident voice has thrown away the only
thing four perspectives bought.

### Review Center

With four reviewable kinds, the queue must say which is which. Each queue row
gains a kind chip (`brief` / `spec` / `plan` / `proposal`) next to the existing
round badge, reusing the round badge's styling.

Verdicts are unchanged: approve arms the next launch, request-changes returns
it to Claude with the comments, reject kills it.

### MCP

`submit_for_review` validates via `kind.isReviewable`, so `brief` works the
moment the enum case exists. Only the tool description needs updating to name
the four kinds and the brief → spec → plan order.

## Error handling

- **Explore on a project with no repo path** — same as every other launch: the
  button offers *Set repo path…* and opens Project Settings.
- **A brief approved but no spec ever submitted** — the task sits at
  `ready_to_execute` with a brief as its `launch_kind`, and Launch re-runs the
  spec-writing session. Idempotent by construction; no special handling.
- **`submit_for_review(kind: brief)` from an old MCP binary** — the binary
  rejects the unknown kind with the existing validation error. The fix is
  rebuilding the server, which is already a known sharp edge in this repo.
- **A brief whose file vanished** — covered by the Discard action from #51.

## Testing

Core (fast, where the logic lives):

- `brief` is reviewable; `attach_document` rejects it; `submit_for_review`
  accepts it.
- An approved brief appears as `launchKind` and as `latestApprovedDocument`.
- The three kind-enumerating SQL filters agree on the launchable set — the
  drift risk called out above.
- A brief launch forces plan mode against an unsafe project preset, and honours
  the worktree toggle.
- `briefPrompt` and `explorePrompt` round-trip through `launch_templates` and
  delete their row when reset to the default.
- A brief → spec → plan sequence on one task leaves exactly one launchable
  document at each stage.

UI (only what is genuinely visual):

- A brief in the review queue shows its kind chip and renders.
- **Explore** appears on a bare task and composes a plan-mode script whose
  prompt names the four perspectives.

## Open questions

None blocking. Three decisions were taken before writing this:

1. Plans stay reviewable (the original ask is dropped, reasoning above).
2. The brief is its own document kind rather than a rough first round of the
   spec — separating *what/why* from *how* is the point.
3. The panel runs standalone and surfaces disagreements in the document, rather
   than interviewing during production.
