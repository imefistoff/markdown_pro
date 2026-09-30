# QA Checklist

Work through this top to bottom on first run. Each item says what to do
and what you should see. Anything that doesn't match is a bug worth
filing as a task in the app itself ;)

## 1 · First launch

- [ ] App opens to the **Progress** view with stat tiles (Open / In Progress / Done / Overdue).
- [ ] Sidebar shows a seeded **Getting Started** project with 3 tasks and a progress %.
- [ ] Database file exists at `~/Library/Application Support/MarkdownPro/markdownpro.sqlite`.

## 2 · Projects

- [ ] **+** in the sidebar toolbar → create a project with a custom color → it appears sorted by name.
- [ ] Right-click a project → **Delete Project** → it and its tasks disappear.

## 3 · Tasks — board

- [ ] Select a project → board shows 5 columns (Backlog / Todo / In Progress / Done / Canceled) with counts.
- [ ] **⌘N** (or +) → create a task with title, markdown description, priority, due date → card appears in the right column.
- [ ] **+ in a column header** → inline title field opens at the top of that
      column; Return files the task into that column and keeps the field open
      for the next one; Escape (or clicking away) closes it without creating
      an empty task.
- [ ] **Drag a card** to another column → it moves, and the project progress % in the sidebar updates when it lands in Done.
- [ ] Card shows: priority icon, labels, subtask progress (n/m), due date (red when overdue), doc count, `#id`.
- [ ] Toggle to **list view** (toolbar segmented control) → same tasks grouped by status; right-click a row → move / delete works.
- [ ] Label **filter menu** appears once tasks have labels and filters the board.
- [ ] **Tags in the create dialog**: the tag icon browses the built-in
      vocabulary (bug, feature, spec, core, ui, mcp, sync …) plus the board's
      own tags; typing filters them with prefix matches first; Return accepts a
      brand-new tag. Created task carries them, and a built-in tag gets its
      catalogue colour (bug red, feature green) rather than the generic purple.
- [ ] Same picker in **task detail** writes through immediately; right-click a
      chip → Remove tag.

## 4 · Task detail (click a card)

- [ ] Edit the title, press ⏎ → activity feed logs "renamed to …".
- [ ] Change status via picker → logged as "moved from X to Y" attributed to **You**.
- [ ] Add a subtask, check it, uncheck it, delete it → card counters update after closing.
- [ ] Type in the **+ label** field, press ⏎ → chip appears; right-click chip → remove works.
- [ ] Set a due date, clear it with ⓧ → both logged in activity.
- [ ] Add a note → appears at the top of activity with a person icon.
- [ ] Trash button deletes the task.

## 5 · Progress view

- [ ] Stat tile numbers match reality across all projects.
- [ ] Move a task to Done → **Completed · last 14 days** bar chart gains a bar for today (revisit the view).
- [ ] Per-project progress bars match n done / n total.

## 6 · Reader

- [ ] Sidebar → **Documents** → **Add Folder** → pick `docs/samples` from this repo.
- [ ] Tree shows `architecture.md` and `progress-report.md`; select one.
- [ ] **Mermaid**: flowchart and sequence diagram render as diagrams, not code blocks.
- [ ] Tables, task-list checkboxes, and syntax-highlighted Swift code all render.
- [ ] Toggle macOS dark mode → document and mermaid re-theme without reselecting.
- [ ] **Live reload**: `echo "## added $(date)" >> docs/samples/progress-report.md` in a terminal → view updates within ~2 s.
- [ ] Click a web link in a doc → opens in your default browser, not inside the app.
- [ ] Remove the folder via the ⋯ menu → tree empties.

## 7 · MCP — Claude Code integration

Setup: build and register per README, then in a Claude Code session:

- [ ] *"List my MarkdownPro projects"* → Claude returns the seeded project.
- [ ] *"Create a task 'MCP smoke test' in Getting Started, priority high, labels: claude, with subtasks: one, two"* → **card appears in the app within ~2 s without touching it**.
- [ ] *"Move it to in progress and add a progress note that you started"* → card slides columns; detail shows the note with a ✨ sparkles icon attributed to Claude.
- [ ] *"Mark subtask 'one' done"* → counter on the card becomes 1/2.
- [ ] Ask Claude to write `report.md` somewhere and *"attach it to the task"* → task detail shows the linked doc; **Open in Reader** jumps to Documents and renders it.
- [ ] *"Move it to done"* → Progress view chart ticks up for today.

## 8 · Multi-window / edge cases

- [ ] Quit and relaunch → data, reader folders, and view mode (board/list) persist.
- [ ] Create a task while the MCP server is mid-session → no locking errors (WAL + busy timeout).
- [ ] A markdown file with a broken mermaid block shows an inline mermaid error, not a blank page.

## §8 Review Center

*Headless e2e (submit → feedback → resolve → resubmit → round 2) verified automatically on 2026-07-04; interactive items below need a human pass.*

Setup: scratch DB (`MARKDOWNPRO_DB=/tmp/qa.sqlite`), one project + task, a
proposal `.md` submitted via `submit_for_review` (see mcp-server README or
Task 4 of the review-center plan for the JSON-RPC lines).

- [ ] Sidebar shows **Review** with a badge equal to the number of
      `needs_review` proposals; badge hides at zero.
- [ ] Submitting a proposal while the app runs shows the toast within ~2 s;
      clicking the toast opens Review.
- [ ] Queue rows show title, task, project, round chip (round ≥ 2 only),
      and age; selection follows clicks and stays valid after refresh.
- [ ] Document renders with mermaid + syntax highlighting intact.
- [ ] Selecting text shows "Comment (c)"; both the button and the `c` key
      open the composer with the quote; Save paints a highlight.
- [ ] Selection across a code block and across two paragraphs both anchor.
- [ ] Clicking a highlight scrolls the panel to its comment.
- [ ] Comment context menu → Delete removes comment and highlight.
- [ ] Request Changes is disabled with zero comments; with comments it
      moves doc → changes_requested, task chip → 🟡, queue advances.
- [ ] Approve with unsent comments warns ("FYI notes"); approving moves
      task chip → 🟢 ready to execute.
- [ ] Reject asks for confirmation; task returns to Todo, chip clears.
- [ ] After Claude resubmits (round 2): prior comments listed under
      "Earlier" with green check + reply once resolved; only current-round
      comments paint highlights.
- [ ] Editing the file so a quote disappears flags that comment
      "Unanchored" instead of highlighting the wrong text.
- [ ] Activity log on the task shows review entries with correct actors
      (user verdicts, claude submissions/resolutions).
- [ ] Plain reader (Documents section) still renders and never shows the
      comment button.
- [ ] A proposal whose file was deleted shows the amber "file is missing"
      banner with a Discard button; the trash button in the verdict bar
      offers the same action for any proposal.
- [ ] Discard asks for confirmation, then drops the document from the
      queue, clears the task's "Needs review" chip, and logs a
      "discarded … without a verdict" activity entry. The file on disk
      (when it exists) is untouched.

## §9 Export / import

- [ ] **File ▸ Export Projects…** lists every project with its task count; archived
      projects appear but start unchecked.
- [ ] Right-clicking a project in the sidebar offers **Export…**, with that project
      already checked.
- [ ] Exporting writes a `.mdproz` file. `unzip -l <file>` lists `manifest.json`
      and one entry per attached document.
- [ ] A project with no documents exports and imports cleanly.
- [ ] **File ▸ Import Projects…** previews the bundle — project names, task counts,
      and how many documents relink versus restore — before writing anything.
- [ ] Cancelling the import sheet writes nothing.
- [ ] Importing restores tasks with their status, priority, due date, labels,
      subtasks and activity history, with `claude` attribution intact.
- [ ] Importing a bundle whose project name already exists creates
      `<name> (imported)` and leaves the existing project untouched.
- [ ] A document whose original file still exists links to that live file; a
      document whose original is gone is restored under
      `~/Library/Application Support/MarkdownPro/Imported/` and still opens in
      the reader.
- [ ] Importing a non-export file (a random `.zip`, or a `.txt`) shows a clear
      error and changes nothing.
- [ ] A task carrying review state (proposal doc, annotations, attention chip)
      exports and imports without error — review state is **not** carried by the
      bundle, so the imported copy comes back clean.

## §10 Launch (Claude Code from Review)

Setup: scratch DB (`MARKDOWNPRO_DB=/tmp/qa-launch.sqlite`), one project. Right-click
the project → **Project Settings…** → set the repo path to a real git repo.

- [ ] With no repo path, an approved spec/plan shows a **Set repo path…** button
      that opens Project Settings; setting a path turns it into a green **Launch**.
- [ ] Submitting `kind=spec` via `submit_for_review` puts the doc in Review; the
      queue row and document render as before.
- [ ] Approving the spec arms **Launch** on the card and in task detail; approving
      a plain `proposal` arms **no** Launch button.
- [ ] Launch opens a sheet showing the exact script: `cd '<repo>'`, a quoted
      `<<'MDPRO_PROMPT_EOF'` heredoc carrying the prompt, and the `exec claude` line.
- [ ] A spec launch has **no** `-w` and `--permission-mode plan`; a plan launch with
      the worktree toggle on has `-w 'task-N-…'` and the project's preset.
- [ ] With an unsafe preset (auto/dontAsk/bypassPermissions) on a plan launch, the
      sheet shows a red warning band and Return does **not** trigger Run.
- [ ] **Copy** puts the script on the clipboard; pasting into a terminal and running
      it starts the session.
- [ ] **Run** opens a new Warp window in the repo dir running `claude`; the task chip
      flips to **Executing** and the activity log shows a `launch` entry (You).
- [ ] With Warp not installed, Run is replaced by "Warp not found — copy and run
      manually" and Copy still works.
- [ ] **Start session** (task detail, and the card's right-click menu) works on
      *any* task — backlog, no document, no approval. The sheet is headed
      "Start a session on this task", the script carries the task's title and
      description, and the command is always `--permission-mode plan`.
- [ ] Starting a session (or Launch) **from the task-detail sheet** closes the
      detail first and then shows the launch sheet — the window must never end
      up blocked with no sheet visible.
- [ ] Project Settings → **Session prompt** edits the discussion template and
      Reset restores the default.
- [ ] If the approved document is deleted from disk, the sheet still opens but Run is
      disabled with a "no longer exists" note.
- [ ] A task stuck **Executing** (session killed) can be cleared via the **Clear**
      button next to the chip in task detail.
- [ ] Editing a project template then **Reset to default** restores the built-in
      prompt and removes the override (relaunch shows the default in the sheet).
- [ ] Claude **attaches** a plan (`attach_document(kind: "plan")`); it does NOT
      appear in the Review queue, the task shows **Ready to execute**, and
      Launch is armed.
- [ ] Clearing the attention chip via `set_attention(task_id, attention: omitted)`
      on that task leaves Launch armed — a plan you walked away from must stay
      runnable.
- [ ] `submit_for_review(kind: "plan")` is rejected with a message pointing at
      attach_document.
- [ ] Right-click the plan in **Linked documents → Open in Review**: the window
      switches to Review, the plan renders and accepts comments, and it shows
      "Comments only — a plan is never approved" instead of the verdict buttons.
- [ ] From that plan, **Back to queue** (or clicking a queued spec) returns to the
      queue — the plan must not strand the Review Center.
- [ ] A **brief** submitted for review queues, renders, and approving it arms
      Launch, whose script uses the brief prompt and `--permission-mode plan`.
- [ ] **Start session → Round table** checkbox rewrites the script shown in the
      dialog, and unticking restores the plain session script. Tick it and press
      **Run**: the session that opens is the round-table one, not the plain one —
      the sheet must launch what it shows.
- [ ] Settings (⌘,) → **Skills** shows Install and the destination path;
      installing creates `~/.claude/skills/round-table/SKILL.md` and the row
      flips to Installed. Editing that file by hand flips it to Update.
- [ ] Project Settings shows the **Brief prompt** and **Round-table prompt**
      editors, each with a working Reset to default.

## § Sync (GitHub)

GitHub is the only sync mechanism. One-time setup: create an empty **private**
repo (with a README) on GitHub, and a **fine-grained token** scoped to just that
repo (Contents: read/write). The convergence logic is covered automatically by
`GitHubTransportTests` / `SyncEngineTests` / `SyncReplayerTests` in
`Core/Tests/MarkdownProCoreTests` (the engine tests run over `GitHubTransport`);
the items below are the live two-Mac GUI/network walk.

- [ ] Settings ▸ Sync: entering owner/repo + a bad token shows a clear "not found or no access" error and stays disconnected.
- [ ] A valid token connects; the header shows "Connected — GitHub: owner/repo".
- [ ] Toggle a project synced on Mac A → the repo gains `ops/<A>/1.jsonl`, `blobs/…`, and `devices.json` (check on github.com).
- [ ] On Mac B (same repo + its own token), the project appears under "Available to adopt"; adopting materializes tasks, subtasks, labels, activity and documents.
- [ ] Edit different fields of one task on each Mac without syncing between → after sync, both edits survive (field-level merge).
- [ ] Delete a task on A while editing it on B → after sync, it stays deleted on both.
- [ ] An unsynced ("private") project never writes anything into the repo (inspect `ops/` on github.com).
- [ ] Attach a document on A → its content appears on B (managed copy under Application Support/MarkdownPro/Synced).
- [ ] Edit the document on A → the change reaches B on the next sync.
- [ ] Claude (MCP) creates a task in a synced project while the app is closed → it publishes when the app next launches.
- [ ] A change made on either Mac converges to the other after sync (bidirectional).
- [ ] Idempotent re-sync (no new local changes) adds no new commits to the repo.
- [ ] Set one Mac's clock behind the other, then sync — HLC causality still resolves correctly (no reordering of updates).
- [ ] The same label name created independently on both Macs converges to a single label row after sync.
- [ ] Detaching then re-attaching a label on either Mac converges so the label ends up attached.
- [ ] A document whose original file still exists on the peer relinks to it; one whose original is missing restores a managed copy.
- [ ] Revoke/expire the token → sync surfaces a non-blocking "Sync failed" error and the app keeps working; reconnecting with a fresh token resumes.
- [ ] Disconnect clears the token (Keychain) and stops syncing (stays off after relaunch); the repo is untouched.

## §11 Environments (release = Prod; dev = Dev / Test)

Setup: no `MARKDOWNPRO_DB` in the environment (that override pins both the app
and the MCP server to one file and disables switching).

- [ ] Launch the release app → existing projects present, no environment badge,
      no Environment menu in the toolbar.
- [ ] Launch **MarkdownPro Dev** → opens in Dev (empty board, amber `DEV` pill);
      the toolbar Environment menu lists only **Dev** and **Test**.
- [ ] In MarkdownPro Dev, switch to **Test** → board is empty, purple `TEST`
      pill at the top of the sidebar.
- [ ] In a Claude Code session using `markdownpro-dev`, ask Claude to create a
      task → it appears in Test on the next poll, **without** restarting the
      session (the MCP re-reads the pointer per call).
- [ ] Switch back to **Dev** → Test data absent, independent of Test.
- [ ] Quit and relaunch MarkdownPro Dev → it reopens in the last selected environment.
- [ ] MarkdownPro Dev never shows a sync target and Settings → Sync reads
      "Sync runs only in the release app."; the release app's GitHub sync is unaffected.

## §12 Session briefing hook

- [ ] Open a session in a repo whose project has a `repo_path` → the briefing
      lists that project's open tasks, newest work first.
- [ ] Open a session in an unrelated repo → nothing is printed.
- [ ] In MarkdownPro Dev, switch to Test and open a session started from it →
      the briefing reflects the Test board. A session from the release app
      briefs from Prod.
- [ ] Rename the database file to simulate a missing database → the session
      still starts, with no briefing and no error.
- [ ] A task carrying a stale flag → the briefing names `/markdownpro-sweep`
      and the count matches what the sweep then reports.

## §13 In-app terminals (Claude Code sessions)

Setup: install the status hook per Task 6 Step 7 — copy
`MarkdownPro/Hooks/session-status.sh` to `~/.claude/hooks/markdownpro-session-status.sh`
and register it in `~/.claude/settings.json` on `UserPromptSubmit` (`working`),
`PermissionRequest` and `Notification`/`idle_prompt` (`blocked`), `Stop` (`idle`) and
`SessionEnd` (`ended`) — appending into the existing `Notification`/`PermissionRequest`
arrays so the `afplay` hooks already there survive. Use two projects, each with a repo
path set in **Project Settings…**, and one task ready to **Launch**.
`ps -ef | grep -E 'claude|-zsh' | grep -v grep` is the pid check several items below
refer to; a `Z` state or a `<defunct>` line means the process was killed but never
reaped, which counts as still there.

- [ ] A project with no `repoPath` set shows "Set a repository path in Project
      Settings…" in place of a terminal, on both the empty state and the `+`
      tab button's tooltip — it explains itself rather than failing silently.
- [ ] The `+` tab button opens a bare shell in the project's repo path; the
      branch label under its title matches
      `git -C <repo> rev-parse --abbrev-ref HEAD`.
- [ ] A task's **Launch** opens a tab titled `#<id> <title>`, with the
      worktree slug shown beneath it, and the task's attention flag flips to
      **Executing**.
- [ ] A plan launch with the worktree toggle on lands its clone under
      `.claude/worktrees/` inside the repo (the `-w` flag in the script).
- [ ] Inside a tab, `claude` draws its full-screen UI, scrolls through
      history, and accepts typed input like a normal terminal.
- [ ] Resizing the app window while `claude` is running reflows its UI to the
      new size — no clipped or frozen frame.
- [ ] Copy and paste work inside a pane, and text can be selected with the
      mouse.
- [ ] Open three tabs in one project — `ps` shows three distinct shell pids.
      Navigate to another sidebar item and back: all three panes still show
      their prior output, not a restarted shell.
- [ ] Two projects each running a session stay independent: input typed in
      one pane never appears in the other, and each project's session list
      shows only its own sessions.
- [ ] Click back and forth between two projects that have the **same** number
      of sessions: the selected project's pane always shows a terminal with
      exactly one tab highlighted — never a tab strip over an empty pane.
- [ ] **Open in Warp** still opens a Warp window running the script and
      creates no tab in the app.
- [ ] Clicking a project row opens its terminals; clicking the dashboard
      (`[⊞]`) button opens the task board instead, without leaving the row's
      terminals selected.
- [ ] Clicking the chevron expands or collapses the project's session list
      without selecting the row.
- [ ] With the hook installed, a launched session's dot goes 🟠 (orange)
      while Claude works a turn, 🔵 (blue) while it waits on you for a
      permission prompt, ⚪ (faded) once a turn finishes, and ⚫ (dim) after
      `/exit` or the session otherwise ends.
- [ ] A bare shell's dot stays hollow for its whole life — it fires no hooks,
      which is correct, not a bug.
- [ ] A session started via **Open in Warp** produces no sidebar row and
      writes no file under
      the spawning app's `sessions/` folder (`MarkdownPro/` for release,
      `MarkdownPro-Dev/` for MarkdownPro Dev).
- [ ] Closing a tab whose process is still running shows a confirmation —
      whatever its dot says, and including a bare shell with no dot at all;
      **Keep it open** leaves it running, **Close and stop it** closes it. A
      tab that has already ended (it carries the ended band) closes with no
      dialog.
- [ ] Closing one tab kills only that tab's session, and leaves nothing
      behind. Note the pid of the `claude` the tab is running first
      (`pgrep -f claude`); after closing, `ps -p <pid>` says "no such process"
      — **not** a `<defunct>` line, which is a killed but unreaped child. The
      app and the project's other tabs keep running.
- [ ] Close the tab that is currently selected in the sidebar: the pane shows
      the project's remaining tabs, never a "Session ended" dead end while the
      project still has live ones.
- [ ] A session that ends by itself keeps its tab and gains a band across the
      top of the pane. In a bare shell, `exit 3` reads *Session ended
      (exit 3)*; a plain `exit` reads *Session ended*.
- [ ] Quitting the app (⌘Q) with any session still running shows a
      confirmation naming the count; **Cancel** leaves the app open with
      every session untouched, **Quit Anyway** quits and every session's pid
      disappears from `ps`.
- [ ] Deleting a project (right-click → **Delete Project**) that has live
      sessions removes every one of their pids from `ps`, and the detail pane
      falls back to **Progress** — never "Session ended" or "Project not
      found".
- [ ] With a session running in Prod, switch to **Dev**: the confirmation
      names the running count. **Cancel** leaves both the environment and the
      session alone. **Switch Anyway** switches and ends every session — no
      session row under any Dev project (including a Dev project that happens
      to have the same id), no tab strip, and none of their pids left in `ps`.
- [ ] Quit with two tabs open and one **Open in Warp** session still running,
      then relaunch. The spawning app's `sessions/` folder (`MarkdownPro/` or
      `MarkdownPro-Dev/` under `~/Library/Application Support/`) is
      empty, `launch/` holds no `session-*.sh`, and `launch/markdownpro-task-*.sh`
      is untouched with its Warp session still alive.
- [ ] `kill -9` the app (`pkill -9 -f MarkdownPro.app`) with two sessions
      running: no `claude` and no shell from either session survives it.
- [ ] With the status hook **not** installed, every dot stays hollow for every
      session and, five seconds in, its tooltip says the hook may not be
      installed. Closing a tab whose agent is mid-run still asks for
      confirmation, and nothing else about the terminal changes.
- [ ] VoiceOver on a project row: it still announces as a selectable list
      row, with its position and selected state, after
      `.accessibilityElement(children: .contain)`.
- [ ] `MarkdownProUITests` runs, and the five tests that call
      `selectProjectAndWaitForBoard` **pass** rather than report a skip. Note
      they exercise the board, reached through the row's dashboard button —
      no test here drives a terminal, so a green suite says nothing about this
      section.

## §14 Release and dev installs

Setup: release app installed in `/Applications` (registered as `markdownpro`),
dev app from `scripts/install-dev.sh` (registered as `markdownpro-dev`).

- [ ] Both apps run at once; a task created in one never appears in the other.
- [ ] Each MCP server writes only to its own board.
- [ ] A dev-app terminal writes status to `MarkdownPro-Dev/sessions`.
- [ ] A Claude session launched from the dev app writes to the dev board.
- [ ] Labels are right in Settings and About.
- [ ] A database with `user_version` raised by hand is refused by both.
