# Request Changes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Comment on any open Markdown file, hand the comments to an agent, and see when the changes are in.

**Architecture:** A file gets one `documents` row with no task and no project, so annotations, rounds and snapshots work as they do in Review. Core owns the states and the request text, the MCP server gets two tools, and the document tabs reuse Review's web view and comments panel.

**Tech Stack:** SwiftUI, WKWebView, SQLite through `Repository`, UserNotifications.

**Spec:** `docs/superpowers/specs/2026-12-27-request-changes-design.md`

## Global Constraints

- No schema change; `Database.schemaVersion` stays 5.
- File comments are device-local: they record no sync ops.
- The request holds the path and document id, never the comment text.
- Link: `claude://code/new?q=…&folder=…`, all values percent-encoded (`+` too). It opened the right folder on this Mac on 2026-12-27 (Claude Desktop 20.3155.1).
- `finish_changes` is refused while a comment of the current round is open.

## Review Focus

- Path or name with spaces, `&`, `+`, `#` or non-Latin letters: the link still carries it whole. (Task 1)
- A comment added while the agent works: finishing is refused until it is answered. (Task 1)
- A second round after "Changes done": highlights compare with the text sent in that round. (Task 1)
- The same file also attached to a task: file comments stay apart from the task's document. (Task 1)
- The file is deleted before Update: the request still goes out, with no highlights. (Task 1)

---

### Task 1: Core

**Files:** create `Core/Sources/MarkdownProCore/ChangeRequests.swift`, `Core/Tests/MarkdownProCoreTests/ChangeRequestTests.swift`; modify `Models.swift` (`DocumentState`), `Repository.swift` (make `now()` and `linkedDocument(from:)` internal).

**Produces:**
- `DocumentState.changesDone` (`changes_done`), `.changesSeen` (`changes_seen`)
- `Repository.commentOnFile(path:quote:prefix:suffix:comment:) throws -> Int64` (document id)
- `Repository.fileDocuments() throws -> [LinkedDocument]`
- `Repository.requestFileChanges(documentId:)`, `cancelFileChanges(documentId:)`, `finishChanges(documentId:)`, `markChangesSeen(documentId:)`, `dismissChanges(documentId:)`
- `Repository.requestedChanges() throws -> [LinkedDocument]`: file and Review documents waiting for changes, without those of done or canceled tasks
- `ChangeRequest(document:serverName:)` with `text: String` and `claudeURL: URL`

- [ ] Write tests: one row per path; no ops recorded; request needs an open comment and stores a snapshot; finish refused with an open comment, then bumps the round, stores a snapshot and gives `roundChanges`; second round; cancel keeps comments; seen and dismiss; `requestedChanges` covers both kinds; request text and URL round-trip for an awkward path; folder is the git root, else the file's folder.
- [ ] Implement; `cd Core && swift test` passes; commit.

### Task 2: MCP server

**Files:** modify `ToolCatalog.swift`, `MCPServer.swift`, `README.md`, `MarkdownPro/Skills/markdownpro-board.skill.md`.

- [ ] Add `list_requested_changes` (each document plus `open_annotations` and `finish_with`) and `finish_changes(document_id)`.
- [ ] Drive a comment → list → feedback → refused finish → resolve → finish round over stdio against a scratch database; commit.

### Task 3: Documents UI

**Files:** create `MarkdownPro/Reader/CommentsPanel.swift` (moved out of `ReviewCenterView.swift`), `MarkdownPro/Reader/DocumentTabContent.swift`; modify `ReviewWebView.swift` (visibility, scroll position, commenting on/off), `DocumentTabsView.swift`, `ContentView.swift` (dots), `Store.swift`, `Helpers.swift`, `review-annotations.js`; delete `MarkdownWebView.swift`, keeping `NonDropWebView` in `ReviewWebView.swift`.

- [ ] Build the panel, the bar (Update / waiting / done / Open in Review) and the dots; commit.

### Task 4: Notification and Review

**Files:** create `MarkdownPro/ChangeNotifications.swift`; modify `MarkdownProApp.swift`, `Store.swift`, `ContentView.swift`, `ReviewCenterView.swift`, `docs/QA_CHECKLIST.md`.

- [ ] Notify when a waiting file becomes done; clicking opens it. Ask for permission on the first Update.
- [ ] After Request Changes in Review, offer Open in Claude Desktop and Copy Request.
- [ ] Walk the flow in the app on a scratch database, update the checklist, commit, open the pull request.
