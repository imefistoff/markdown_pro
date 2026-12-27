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
- [ ] Copy an image (⌃⇧⌘4), click in the middle of the description, press ⌘V → `[image 1]` appears at the cursor and the image shows below, labelled "image 1".
- [ ] Copy two image files in Finder, press ⌘V → two markers, two more images.
- [ ] Copy text, press ⌘V → pastes as text. ⌘Z undoes it.
- [ ] Click an image → preview opens; ← / → step through the images; Esc closes only the preview.
- [ ] **New Task** window: paste an image into the description, create the task → open it, the image is there.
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
- [ ] Right-click the folder → **Remove Folder** → tree empties.
- [ ] Finder → right-click a `.md` file → **Open With → MarkdownPro**: it opens in the existing window, listed on its own under Documents (its folder isn't added). Same with the app closed.
- [ ] Drag a `.md` file onto the window — over the sidebar, an open document and a board column → it is listed and shown. A folder is added as a folder; other files show a short message.
- [ ] Dragging task cards between board columns still works.
- [ ] Right-click a single file → **Remove from Documents** → the row goes, the file stays on disk.
- [ ] Settings → **Open with This App by Default** → double-clicking a `.md` file opens the app.
- [ ] **Tabs**: click files in the sidebar → each opens in its own tab, and so does a file opened from Finder or dropped. An open file switches to its tab. Moving with the arrow keys reuses one tab.
- [ ] Click a folder's title, or its arrow → it expands or collapses.
- [ ] ↔ at the end of the tab row → **Fit to window** fills the window as it resizes; the slider sets a maximum width. Review documents follow the same setting, and it survives a relaunch.
- [ ] Scroll a document, switch tabs or go to a board and back (⌃Tab or the button beside **Documents**) → same scroll position.
- [ ] Right-click a tab → Close, Close Other / All / to the Left / to the Right, Reopen Closed Tab, Pin, Copy Path, Show in Finder, Open With all work. A pinned tab stays left and survives every close except **Close**.
- [ ] Drag a tab along the row → it moves; it can't cross between pinned and unpinned.
- [ ] ⌘W closes the tab; with no document showing, or in Settings, it closes the window. ⇧⌘T reopens. Closing the last tab returns to the previous section.
- [ ] Quit with tabs open → relaunch: same tabs, order, pins. Delete one of the files first → its tab is gone.
- [ ] Open two files both named `README.md` → each tab also shows its folder.
- [ ] ⌘P → type part of a name → matches from every listed folder, including files created since launch; Return opens the first, Esc clears.

### Requesting changes on an open file

- [ ] Select text in an open file → **Comment (c)** opens the comments panel with
      the field focused; saving paints the quote and shows the Update bar.
- [ ] A file without comments shows no panel and no bar.
- [ ] **Update** shows "Claude is working…" and opens no window. The tab and the
      sidebar row get an orange dot until it finishes.
- [ ] A comment that asks to edit another file → that file is unchanged, and the
      reply says so.
- [ ] **Stop** → "Stopped" with **Try Again**; `pgrep -f "claude -p"` finds nothing.
      The same after quitting during a run, and the file is still waiting.
- [ ] **Open in Claude Desktop** opens a new chat with the request written and the
      file's repository as folder; nothing is sent.
- [ ] **Copy Request** puts the same text on the clipboard; **Cancel** drops the
      dot and keeps the comments.
- [ ] The agent calls `finish_changes` with an unanswered comment → refused.
- [ ] After it finishes → macOS notification (clicking it opens the file) and a
      green dot, which goes once the file is in front in the active app.
- [ ] The file shows the changed blocks and the replies; **Done** closes both.
- [ ] A file that is waiting for a verdict shows **Open in Review** instead.
- [ ] In Review, **Request Changes** offers Copy Request and Open in Claude Desktop.

## 7 · MCP — Claude Code integration

Setup: build and register per README, then in a Claude Code session:

- [ ] *"List my MarkdownPro projects"* → Claude returns the seeded project.
- [ ] *"Create a task 'MCP smoke test' in Getting Started, priority high, labels: claude, with subtasks: one, two"* → **card appears in the app within ~2 s without touching it**.
- [ ] *"Move it to in progress and add a progress note that you started"* → card slides columns; detail shows the note with a ✨ sparkles icon attributed to Claude.
- [ ] *"Mark subtask 'one' done"* → counter on the card becomes 1/2.
- [ ] Ask Claude to write `report.md` somewhere and *"attach it to the task"* → task detail shows the linked doc; **Open in Reader** jumps to Documents and renders it.
- [ ] *"Attach this screenshot to the task: /path/to/shot.png"* → the image shows under the description, also while the task is open.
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

## §10 Review pipeline and project settings

Setup: scratch DB (`MARKDOWNPRO_DB=/tmp/qa-pipeline.sqlite`), one project.

- [ ] Clicking a project in the sidebar opens its board, and the row shows the
      project's progress as a percentage once it has tasks.
- [ ] Nothing in the app starts a session: no Launch, Start session or terminal
      on the card, in its right-click menu, in task detail or in the sidebar.
- [ ] Right-click the project → **Project Settings…** sets and clears the repo
      path, and the value is still there when the sheet is reopened.
- [ ] Submitting `kind=spec` or `kind=brief` via `submit_for_review` puts the doc
      in Review; approving it shows **Ready to execute** on the task.
- [ ] Claude **attaches** a plan (`attach_document(kind: "plan")`); it does NOT
      appear in the Review queue and the task shows **Ready to execute**.
- [ ] `submit_for_review(kind: "plan")` is rejected with a message pointing at
      attach_document.
- [ ] A task marked **Executing** via `set_attention` offers **Cancel execution**
      in task detail and on the card's right-click menu; it goes back to
      **Ready to execute**.
- [ ] Right-click the plan in **Linked documents → Open in Review**: the window
      switches to Review, the plan renders and accepts comments, and it shows
      "Comments only — a plan is never approved" instead of the verdict buttons.
- [ ] From that plan, **Back to queue** (or clicking a queued spec) returns to the
      queue — the plan must not strand the Review Center.
- [ ] Settings (⌘,) → **Skills** shows Install and the destination path;
      installing creates `~/.claude/skills/round-table/SKILL.md` and the row
      flips to Installed. Editing that file by hand flips it to Update.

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
- [ ] With `MARKDOWNPRO_SUPPORT_DIR` pointing at the `MarkdownPro-Dev` folder and
      MarkdownPro Dev switched to Test → the briefing reflects the Test board.
      Without the variable it briefs from Prod.
- [ ] Rename the database file to simulate a missing database → the session
      still starts, with no briefing and no error.
- [ ] A task carrying a stale flag → the briefing names `/markdownpro-sweep`
      and the count matches what the sweep then reports.

## §13 Release and dev installs

Setup: release app installed in `/Applications` (registered as `markdownpro`),
dev app from `scripts/install-dev.sh` (registered as `markdownpro-dev`).

- [ ] Both apps run at once; a task created in one never appears in the other.
- [ ] Each MCP server writes only to its own board.
- [ ] Labels are right in Settings and About.
- [ ] A database with `user_version` raised by hand is refused by both.
