---
name: round-table
description: Use when a task needs exploring before a spec exists - convenes four independent perspectives and synthesizes them into a reviewable brief
---

# Round Table

Explore a task from four independent perspectives before any solution is
chosen, then synthesize one brief.

## The four seats

Run these in parallel — each must form its view without seeing the others,
or you get one opinion wearing four hats. Use the
`superpowers:dispatching-parallel-agents` skill.

- **Architect** — what this touches, what it constrains, what it risks. Which
  existing decisions does it contradict?
- **Designer** — the shape a user actually meets. What is the smallest thing
  that would feel finished?
- **Product owner** — what it is worth and what to cut. What would you drop to
  ship this week?
- **Domain expert** — what someone who has built this before knows. Name the
  gotcha the other three will miss.

## The brief

Synthesize into one document:

1. **Problem** — in your own words, not the task's.
2. **Options considered** — including the ones rejected, and why.
3. **Recommendation** — one, with its reasoning.
4. **Disagreements** — REQUIRED. Where the seats disagreed and what the
   disagreement hinges on.

A synthesis that launders four perspectives into one confident voice has
thrown away the only thing four perspectives bought. If the seats agreed on
everything, say so explicitly — that is a finding, not an empty section.

Do not resolve a disagreement by picking silently. Surface it and let the
reviewer decide.

## Finish

Submit with `submit_for_review(kind: "brief")` on the task you were given.
