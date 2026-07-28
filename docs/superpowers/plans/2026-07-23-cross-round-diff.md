# Cross-round Line Diff — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use
> superpowers:subagent-driven-development (recommended) or
> superpowers:executing-plans to implement this plan task-by-task. Steps use
> checkbox (`- [ ]`) syntax for tracking.

**Goal:** Snapshot each review round's document content, diff current vs
previous round, mark the changed blocks (and removed-content points) in the
rendered review pane, and jump between changes (⌥↑/⌥↓ + N/M counter).

**Architecture:** Core gains a `document_rounds` snapshot table (migration v5) +
best-effort capture in `submitForReview`, and a pure `LineDiff` engine + a
`roundChanges` accessor. The renderer wraps each top-level markdown block with
its source-line span; a new `review-changes.js` paints/clears change decorations
and survives re-renders via a `__changesRepaint` hook (mirroring
`__reviewRepaint`). The Review Center adds a Changes toggle + ⌥↑/⌥↓ nav wired
through `ReviewWebView`'s existing push pattern.

**Tech Stack:** Swift / SwiftUI + WKWebView, `MarkdownProCore` (raw SQLite3, no
GRDB), XCTest, marked-based `renderer-core.js`.

## Global Constraints

- Diff base is the **previous round (N−1) only**; granularity is
  **block-level**; snapshots are **local-only** — never call
  `recordInsert`/`recordUpdate` for them; use the house comment
  `/// Device-local: never recorded as an op.` (precedent: `setDocumentPath`,
  Repository.swift:1282).
- Migration: `user_version` is currently **4**; the new step is
  `if version < 5 { try db.transaction { …; PRAGMA user_version = 5 } }` —
  matching the v3/v4 house style. `CREATE TABLE IF NOT EXISTS` keeps it
  idempotent. **All `user_version == 4` assertions in MigrationTests (lines 72,
  99, 113, 121, 128, 166) and the "now 4" comments must move to 5.**
- `db.transaction` is **not reentrant**; snapshot capture runs inside
  `submitForReview`'s existing transaction and must not open its own.
- Snapshot capture is **best-effort**: ReviewTests submits paths that don't
  exist (`/tmp/proposal.md`) — an unreadable file means "no snapshot", never an
  error.
- CSP is `script-src 'self'`: **no inline `<script>`** — new JS goes in
  `MarkdownPro/Web/review-changes.js` (bundle resources are flattened, name is
  unique). `style-src` allows `'unsafe-inline'`, so CSS goes in
  `renderer.html`'s existing `<style>` block.
- `renderMarkdown` is shared with the plain reader (`MarkdownWebView.swift:53`):
  the `.mdblock` wrappers must be style-free by default so the reader renders
  unchanged.
- ⌥←/⌥→ stay bound to annotation-jump (#12); changes-nav uses **⌥↑/⌥↓**.
- Spec: `docs/superpowers/specs/2026-07-23-cross-round-diff-design.md` (approved).

---

### Task 1: `document_rounds` snapshots (schema + capture) — Core

**Files:**
- Modify: `Core/Sources/MarkdownProCore/Database.swift` (v5 step after the v4
  block, ~line 265)
- Modify: `Core/Sources/MarkdownProCore/Repository.swift` (`submitForReview`
  body 655–722; new `roundContent` accessor near `document(id:)` ~570)
- Test: `Core/Tests/MarkdownProCoreTests/ReviewTests.swift`,
  `Core/Tests/MarkdownProCoreTests/MigrationTests.swift`

**Interfaces:**
- Consumes: existing `submitForReview` (round resolution), `db.execute/query`,
  private `now()` (why capture code lives in Repository.swift).
- Produces (for Task 2): table
  `document_rounds(document_id, round, content, created_at)` PK
  `(document_id, round)` (spec's exact schema — deliberately no FK clause, per
  the approved spec SQL), and
  `public func roundContent(documentId: Int64, round: Int) throws -> String?`.

- [ ] **Step 1: Write the failing tests**

In `ReviewTests.swift` (uses the file's own setUp: `repo`, `taskId`):

```swift
    // Each submit snapshots the round's file content for cross-round diff.
    func testSubmitSnapshotsRoundContent() throws {
        let path = NSTemporaryDirectory() + "cr-\(UUID().uuidString).md"
        try "round one".write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let docId = try repo.submitForReview(taskId: taskId, path: path)
        XCTAssertEqual(try repo.roundContent(documentId: docId, round: 1), "round one")

        try "round two changed".write(toFile: path, atomically: true, encoding: .utf8)
        _ = try repo.submitForReview(taskId: taskId, path: path)   // round 2
        XCTAssertEqual(try repo.roundContent(documentId: docId, round: 2), "round two changed")
        XCTAssertEqual(try repo.roundContent(documentId: docId, round: 1), "round one",
                       "earlier snapshot is preserved")
        XCTAssertNil(try repo.roundContent(documentId: docId, round: 3))
    }

    // Unreadable file → no snapshot, no error (ReviewTests submits fake paths).
    func testSnapshotSkippedWhenFileUnreadable() throws {
        let docId = try repo.submitForReview(
            taskId: taskId, path: "/tmp/mdpro-missing-\(UUID().uuidString).md")
        XCTAssertNil(try repo.roundContent(documentId: docId, round: 1))
    }
```

In `MigrationTests.swift`, add (modeled on `testV4AddsUUIDColumnsAndSyncTables`,
lines 124–143):

```swift
    func testV5AddsDocumentRoundsTable() throws {
        let tdb = try TestDatabase()
        let db = tdb.repo.db
        XCTAssertEqual(try db.query("PRAGMA user_version").first?.int("user_version"), 5)
        try db.execute("""
            INSERT INTO document_rounds (document_id, round, content, created_at)
            VALUES (1, 1, 'body', '2026-01-01T00:00:00.000Z')
            """)
        XCTAssertEqual(try db.query(
            "SELECT content FROM document_rounds WHERE document_id = 1 AND round = 1")
            .first?.string("content"), "body")
    }
```

Also update **every** `user_version == 4` assertion to `5` (MigrationTests.swift
lines 72, 99, 113, 121, 128, 166) and the "now 4" comments (lines 70–71, 97–98,
112).

- [ ] **Step 2: Run to verify failure**

Run: `cd Core && swift test --filter ReviewTests` and
`swift test --filter MigrationTests`
Expected: FAIL — `roundContent` doesn't exist (compile error), then after
stubbing, `user_version` still 4 / no `document_rounds` table.

- [ ] **Step 3: Migration** — in `Database.swift`, after the `if version < 4 { … }` block:

```swift
        if version < 5 {
            try db.transaction {
                // Per-round review snapshots (#29). Device-local — deliberately
                // absent from SyncEntity/snapshotProjectContents.
                try db.execute("""
                    CREATE TABLE IF NOT EXISTS document_rounds (
                        document_id INTEGER NOT NULL,
                        round       INTEGER NOT NULL,
                        content     TEXT    NOT NULL,
                        created_at  TEXT    NOT NULL,
                        PRIMARY KEY (document_id, round)
                    )
                    """)
                try db.execute("PRAGMA user_version = 5")
            }
        }
```

- [ ] **Step 4: Capture** — in `Repository.submitForReview`, immediately after
the existing/new-document if/else (where `docId` is resolved, before the
supersede block ~line 700), still inside the one `db.transaction`:

```swift
            // Snapshot this round's content for cross-round diff (#29).
            // Device-local: never recorded as an op. Best-effort — an
            // unreadable file just means no diff for that round.
            if let content = try? String(contentsOfFile: expanded, encoding: .utf8),
               let round = try document(id: docId)?.round {
                try db.execute("""
                    INSERT INTO document_rounds (document_id, round, content, created_at)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(document_id, round) DO UPDATE SET
                        content = excluded.content, created_at = excluded.created_at
                    """, [.integer(docId), .integer(Int64(round)), .text(content), .text(now())])
            }
```

- [ ] **Step 5: Accessor** — in `Repository.swift` near `document(id:)`:

```swift
    /// The stored content snapshot for a document round, or nil if none.
    /// Snapshots are device-local: captured by submitForReview, never synced.
    public func roundContent(documentId: Int64, round: Int) throws -> String? {
        try db.query("SELECT content FROM document_rounds WHERE document_id = ? AND round = ?",
                     [.integer(documentId), .integer(Int64(round))]).first?.string("content")
    }
```

- [ ] **Step 6: Run to verify pass**

Run: `cd Core && swift test`
Expected: PASS — full suite green (including the untouched ReviewTests cases
that submit fake paths).

- [ ] **Step 7: Commit**

```bash
git add Core/Sources/MarkdownProCore/Database.swift Core/Sources/MarkdownProCore/Repository.swift Core/Tests/MarkdownProCoreTests/ReviewTests.swift Core/Tests/MarkdownProCoreTests/MigrationTests.swift
git commit -m "feat(core): per-round document content snapshots (#29)"
```

---

### Task 2: `LineDiff` engine + `roundChanges` — Core

**Files:**
- Create: `Core/Sources/MarkdownProCore/LineDiff.swift`
- Modify: `Core/Sources/MarkdownProCore/Repository.swift` (add `roundChanges`)
- Test: `Core/Tests/MarkdownProCoreTests/LineDiffTests.swift` (new),
  `Core/Tests/MarkdownProCoreTests/ReviewTests.swift` (end-to-end case)

**Interfaces:**
- Consumes: `roundContent(documentId:round:)` and `document(id:)` from Task 1.
- Produces (for Task 4): `LineChange { added, modified }`,
  `ChangedRange { startLine, endLine, kind }` (1-based, inclusive, NEW
  document), `LineDiff.Changes { ranges: [ChangedRange], removedAfter: [Int] }`
  with `static let none`, `LineDiff.changes(old:new:) -> Changes`, and
  `Repository.roundChanges(documentId: Int64) throws -> LineDiff.Changes`.
  `removedAfter` holds NEW-document line numbers after which lines were removed
  with nothing added (0 = removed before the first line) — spec decision 4.

- [ ] **Step 1: Write the failing tests** — `LineDiffTests.swift`:

```swift
import XCTest
@testable import MarkdownProCore

final class LineDiffTests: XCTestCase {
    private func diff(_ old: String, _ new: String) -> LineDiff.Changes {
        LineDiff.changes(old: old, new: new)
    }

    func testIdenticalHasNoChanges() {
        XCTAssertEqual(diff("a\nb\nc", "a\nb\nc"), .none)
    }
    func testAppendedLinesAreAdded() {
        let c = diff("a\nb", "a\nb\nc\nd")
        XCTAssertEqual(c.ranges, [ChangedRange(startLine: 3, endLine: 4, kind: .added)])
        XCTAssertEqual(c.removedAfter, [])
    }
    func testChangedMiddleLineIsModified() {
        let c = diff("a\nb\nc", "a\nB\nc")
        XCTAssertEqual(c.ranges, [ChangedRange(startLine: 2, endLine: 2, kind: .modified)])
        XCTAssertEqual(c.removedAfter, [], "replacement is not a removal")
    }
    func testInsertionInMiddleIsAdded() {
        XCTAssertEqual(diff("a\nc", "a\nb\nc").ranges,
                       [ChangedRange(startLine: 2, endLine: 2, kind: .added)])
    }
    func testRemovedOnlyReportsAnchor() {
        let c = diff("a\nb\nc", "a\nc")
        XCTAssertEqual(c.ranges, [])
        XCTAssertEqual(c.removedAfter, [1], "b removed after new line 1")
    }
    func testRemovalBeforeFirstLine() {
        let c = diff("x\na", "a")
        XCTAssertEqual(c.ranges, [])
        XCTAssertEqual(c.removedAfter, [0])
    }
    func testTrailingRemoval() {
        XCTAssertEqual(diff("a\nb", "a").removedAfter, [1])
    }
    func testEmptyOldMarksAllAdded() {
        XCTAssertEqual(diff("", "a\nb").ranges,
                       [ChangedRange(startLine: 1, endLine: 2, kind: .added)])
    }
    func testDisjointEdits() {
        let c = diff("a\nb\nc\nd\ne", "a\nB\nc\nd\ne\nf")
        XCTAssertEqual(c.ranges, [ChangedRange(startLine: 2, endLine: 2, kind: .modified),
                                  ChangedRange(startLine: 6, endLine: 6, kind: .added)])
    }
}
```

And in `ReviewTests.swift` the end-to-end case over real snapshots:

```swift
    func testRoundChangesAcrossResubmit() throws {
        let path = NSTemporaryDirectory() + "cr-\(UUID().uuidString).md"
        try "a\nb\nc".write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let docId = try repo.submitForReview(taskId: taskId, path: path)
        XCTAssertEqual(try repo.roundChanges(documentId: docId), .none, "round 1 has no base")

        try "a\nB\nc\nd".write(toFile: path, atomically: true, encoding: .utf8)
        _ = try repo.submitForReview(taskId: taskId, path: path)   // round 2
        let changes = try repo.roundChanges(documentId: docId)
        XCTAssertEqual(changes.ranges, [ChangedRange(startLine: 2, endLine: 2, kind: .modified),
                                        ChangedRange(startLine: 4, endLine: 4, kind: .added)])
    }
```

- [ ] **Step 2: Run to verify failure**

Run: `cd Core && swift test --filter LineDiffTests`
Expected: FAIL — compile error, no `LineDiff`.

- [ ] **Step 3: Implement `LineDiff.swift`** — LCS over lines; contiguous
new-side runs become ranges; a run with an adjacent deletion is `modified`, else
`added`; deletions with **no** adjacent add become `removedAfter` anchors.
Starting implementation — make the Step-1 tests pass; adjust until they do (this
is the TDD gate):

```swift
import Foundation

public enum LineChange: Equatable, Sendable { case added, modified }

/// A run of consecutive changed lines in the NEW document (1-based, inclusive).
public struct ChangedRange: Equatable, Sendable {
    public let startLine: Int
    public let endLine: Int
    public let kind: LineChange
    public init(startLine: Int, endLine: Int, kind: LineChange) {
        self.startLine = startLine; self.endLine = endLine; self.kind = kind
    }
}

public enum LineDiff {
    /// Diff summary of `new` relative to `old`.
    public struct Changes: Equatable, Sendable {
        /// Added/modified runs, in document order — the navigable set.
        public let ranges: [ChangedRange]
        /// NEW-document line numbers after which lines were removed with
        /// nothing added in their place (0 = before the first line). Rendered
        /// as thin "content removed" markers; not navigable.
        public let removedAfter: [Int]
        public init(ranges: [ChangedRange], removedAfter: [Int]) {
            self.ranges = ranges; self.removedAfter = removedAfter
        }
        public static let none = Changes(ranges: [], removedAfter: [])
    }

    public static func changes(old: String, new: String) -> Changes {
        let a = old.isEmpty ? [] : old.components(separatedBy: "\n")
        let b = new.isEmpty ? [] : new.components(separatedBy: "\n")
        let n = a.count, m = b.count
        // lcs[i][j] = LCS length of a[i...] vs b[j...].
        var lcs = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        if n > 0 && m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    lcs[i][j] = a[i] == b[j] ? lcs[i+1][j+1] + 1 : max(lcs[i+1][j], lcs[i][j+1])
                }
            }
        }
        // Walk: classify each new-side line as matched or added; track where
        // old-side lines were deleted relative to the new document.
        var addedB = Array(repeating: false, count: m)
        var deleteBefore = Array(repeating: false, count: m + 1)
        var i = 0, j = 0
        while i < n && j < m {
            if a[i] == b[j] { i += 1; j += 1 }
            else if lcs[i+1][j] >= lcs[i][j+1] { deleteBefore[j] = true; i += 1 }
            else { addedB[j] = true; j += 1 }
        }
        while j < m { addedB[j] = true; j += 1 }
        if i < n { deleteBefore[m] = true }
        // Coalesce added runs; a deletion touching a run makes it "modified".
        var ranges: [ChangedRange] = []
        var k = 0
        while k < m {
            if !addedB[k] { k += 1; continue }
            let start = k
            while k < m && addedB[k] { k += 1 }
            let end = k - 1
            let touchedDelete = deleteBefore[start] || deleteBefore[end + 1]
            ranges.append(ChangedRange(startLine: start + 1, endLine: end + 1,
                                       kind: touchedDelete ? .modified : .added))
        }
        // Pure removals: deletions not adjacent to any added run.
        var removedAfter: [Int] = []
        for j in 0...m where deleteBefore[j] {
            let adjacentAdd = (j > 0 && addedB[j-1]) || (j < m && addedB[j])
            if !adjacentAdd { removedAfter.append(j) }
        }
        return Changes(ranges: ranges, removedAfter: removedAfter)
    }
}
```

- [ ] **Step 4: `roundChanges`** — in `Repository.swift`:

```swift
    /// Changes for a document's current round vs the previous round's
    /// snapshot, or `.none` when either snapshot is missing (round 1, or a
    /// document submitted before snapshots existed — spec decision 5).
    public func roundChanges(documentId: Int64) throws -> LineDiff.Changes {
        guard let doc = try document(id: documentId), doc.round > 1,
              let new = try roundContent(documentId: documentId, round: doc.round),
              let old = try roundContent(documentId: documentId, round: doc.round - 1)
        else { return .none }
        return LineDiff.changes(old: old, new: new)
    }
```

- [ ] **Step 5: Run to verify pass**

Run: `cd Core && swift test`
Expected: PASS — all suites green. If a LineDiffTests case fails, fix the
coalescing / `adjacentAdd` logic, not the test.

- [ ] **Step 6: Commit**

```bash
git add Core/Sources/MarkdownProCore/LineDiff.swift Core/Sources/MarkdownProCore/Repository.swift Core/Tests/MarkdownProCoreTests/LineDiffTests.swift Core/Tests/MarkdownProCoreTests/ReviewTests.swift
git commit -m "feat(core): line-diff engine + roundChanges accessor (#29)"
```

---

### Task 3: Renderer block mapping + change decorations — JS

**Files:**
- Modify: `MarkdownPro/Web/renderer-core.js` (block wrapping in
  `renderMarkdown`, lines 37–94; new `__changesRepaint` call at the end)
- Create: `MarkdownPro/Web/review-changes.js`
- Modify: `MarkdownPro/Web/renderer.html` (script tag ~line 112, CSS in the
  inline `<style>` block lines 24–103)

**Interfaces:**
- Consumes: `.mdblock[data-sline][data-eline]` wrappers (created here), the
  `webkit.messageHandlers.review` bridge (same one review-annotations.js uses).
- Produces (for Task 4):
  `window.setReviewChanges(payload)` where
  `payload = {ranges: [{start, end, kind}], removedAfter: [Int]}` or `null` to
  clear; posts `{type: 'changeCount', count}` after every (re)paint;
  `window.scrollToChange(index)` scrolls the index-th marked block and pulses
  it; `window.__changesRepaint()` re-applies marks after re-renders.

- [ ] **Step 1: Block wrapping** — in `renderer-core.js`, replace line 47
(`content.innerHTML = marked.parse(markdown, { gfm: true });`) with
`content.innerHTML = renderBlocks(markdown);` and add above
`window.renderMarkdown`:

```js
  // Render per top-level token, wrapping each block with its source-line span
  // so review-changes.js can map changed source lines to rendered blocks.
  // The wrappers are style-free: the plain reader shares this render path.
  function renderBlocks(markdown) {
    var tokens = marked.lexer(markdown, { gfm: true });
    var html = '';
    var line = 1;
    tokens.forEach(function (token) {
      var lines = (token.raw.match(/\n/g) || []).length;
      if (token.type === 'space') { line += lines; return; } // no rendered block
      var end = Math.max(line, line + lines - 1);
      var single = [token];
      single.links = tokens.links; // reference-style links live on the array
      html += '<div class="mdblock" data-sline="' + line + '" data-eline="' + end + '">'
            + marked.parser(single, { gfm: true })
            + '</div>';
      line += lines;
    });
    return html;
  }
```

The subsequent heading-slug, task-item, hljs, and mermaid passes all use
`content.querySelectorAll(...)` and work unchanged through the wrappers.

- [ ] **Step 2: Re-application hook** — at the end of `renderMarkdown`, after
`if (window.__reviewRepaint) window.__reviewRepaint();` add:

```js
    if (window.__changesRepaint) window.__changesRepaint();
```

(Marks are DOM state and die with every `innerHTML` assignment — including the
appearance-change re-render at renderer-core.js:32–35; this hook is what keeps
them alive, exactly like the annotations layer.)

- [ ] **Step 3: Create `review-changes.js`** (structure mirrors
`review-annotations.js`):

```js
// Cross-round change decorations for the Review Center (#29).
// Swift pushes diff ranges via setReviewChanges; renderMarkdown calls
// __changesRepaint() after every re-render so marks survive DOM replacement.
(function () {
  'use strict';

  var changes = null;      // {ranges: [{start,end,kind}], removedAfter: [Int]}
  var changedBlocks = [];  // ordered marked blocks — drives scrollToChange

  function post(msg) {
    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.review) {
      window.webkit.messageHandlers.review.postMessage(msg);
    }
  }

  function clear() {
    document.querySelectorAll('.mdblock.changed-added, .mdblock.changed-modified')
      .forEach(function (el) {
        el.classList.remove('changed-added', 'changed-modified', 'change-pulse');
      });
    document.querySelectorAll('.removed-marker').forEach(function (el) { el.remove(); });
    changedBlocks = [];
  }

  function repaint() {
    clear();
    if (!changes) { post({ type: 'changeCount', count: 0 }); return; }
    var blocks = Array.prototype.slice.call(document.querySelectorAll('.mdblock'));
    blocks.forEach(function (el) {
      var s = parseInt(el.dataset.sline, 10);
      var e = parseInt(el.dataset.eline, 10);
      var kind = null;
      changes.ranges.forEach(function (r) {
        if (r.start <= e && r.end >= s) {
          kind = (kind === 'modified' || r.kind === 'modified') ? 'modified' : 'added';
        }
      });
      if (kind) { el.classList.add('changed-' + kind); changedBlocks.push(el); }
    });
    // Thin "content removed" markers — informative only, not navigable.
    (changes.removedAfter || []).forEach(function (after) {
      var anchor = null;
      blocks.forEach(function (el) {
        if (parseInt(el.dataset.eline, 10) <= after) anchor = el;
      });
      var marker = document.createElement('div');
      marker.className = 'removed-marker';
      marker.title = 'Content removed since the previous round';
      if (anchor) anchor.insertAdjacentElement('afterend', marker);
      else if (blocks.length) blocks[0].insertAdjacentElement('beforebegin', marker);
    });
    post({ type: 'changeCount', count: changedBlocks.length });
  }
  window.__changesRepaint = repaint;

  window.setReviewChanges = function (payload) {
    changes = payload || null;
    repaint();
  };

  window.scrollToChange = function (index) {
    var el = changedBlocks[index];
    if (!el) return;
    el.scrollIntoView({ behavior: 'smooth', block: 'center' });
    el.classList.remove('change-pulse');
    void el.offsetWidth; // restart the animation
    el.classList.add('change-pulse');
  };
})();
```

Annotation highlights use the CSS Custom Highlight API (no DOM wrappers), so
the two decoration systems cannot fight.

- [ ] **Step 4: Wire up + style** — in `renderer.html`: add
`<script src="review-changes.js"></script>` after the review-annotations.js tag
(line 112), and append to the inline `<style>` block:

```css
  /* Cross-round change marks (#29). Gutter bar sits inside #content's 36px
     left padding via negative margin. */
  .mdblock.changed-added, .mdblock.changed-modified {
    border-left: 3px solid; padding-left: 10px; margin-left: -13px;
    border-radius: 2px;
  }
  .mdblock.changed-added    { border-left-color: #2da44e; background: rgba(45, 164, 78, .07); }
  .mdblock.changed-modified { border-left-color: #d4a72c; background: rgba(212, 167, 44, .09); }
  .removed-marker { height: 0; border-top: 2px dashed rgba(207, 34, 46, .55); margin: 6px 0; }
  .change-pulse { animation: change-pulse .9s ease-out 1; }
  @keyframes change-pulse {
    0%   { box-shadow: 0 0 0 3px rgba(31, 111, 235, .55); }
    100% { box-shadow: 0 0 0 3px rgba(31, 111, 235, 0); }
  }
```

- [ ] **Step 5: Verify the shared reader still renders**

Run: `xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Debug -derivedDataPath build build`
(worktree builds need explicit `-derivedDataPath` or you launch a stale binary),
then launch the app and open any markdown file in the **plain reader**: layout,
headings/anchors, task lists, code highlighting, and mermaid diagrams must look
unchanged (wrappers are inert). Change-marking itself is verified in Task 4 once
Swift can call it.

- [ ] **Step 6: Commit**

```bash
git add MarkdownPro/Web/renderer-core.js MarkdownPro/Web/review-changes.js MarkdownPro/Web/renderer.html
git commit -m "feat(renderer): block source-line mapping + change decorations (#29)"
```

---

### Task 4: Review Center Changes toggle + nav — SwiftUI

**Files:**
- Modify: `MarkdownPro/Reader/ReviewWebView.swift` (new inputs + push)
- Modify: `MarkdownPro/Views/ReviewCenterView.swift` (`ReviewDocumentView`:
  state, `load()` ~143, `verdictBar` ~195)
- Modify: `MarkdownPro/Store.swift` (passthrough near `annotations(documentId:)`
  at line 346)

**Interfaces:**
- Consumes: `LineDiff.Changes` / `ChangedRange` and
  `Repository.roundChanges(documentId:)` from Task 2;
  `window.setReviewChanges` / `scrollToChange` / `{type:'changeCount'}` from
  Task 3.
- Produces: user-facing toggle + ⌥↑/⌥↓ nav; no new public API.

- [ ] **Step 1: Store passthrough** — in `Store.swift` next to
`annotations(documentId:)`:

```swift
    func roundChanges(documentId: Int64) -> LineDiff.Changes {
        (try? repo.roundChanges(documentId: documentId)) ?? .none
    }
```

- [ ] **Step 2: `ReviewWebView` inputs + push** — add to the struct:

```swift
    /// Cross-round diff to decorate; nil when the Changes toggle is off.
    let changes: LineDiff.Changes?
    /// Bumped by the view each time it wants the document scrolled to `changeIndex`.
    let changeScrollSeq: Int
    let changeIndex: Int
    var onChangeCount: (Int) -> Void
```

Coordinator gains `lastChangesJSON: String?` and `lastChangeScrollSeq = 0`.
Extend `push` (called from `updateNSView` and `didFinish`) — after the
annotations block, following the same serialize-compare-evaluate idiom:

```swift
            let changesJSON: String
            if let changes {
                let payload: [String: Any] = [
                    "ranges": changes.ranges.map {
                        ["start": $0.startLine, "end": $0.endLine,
                         "kind": $0.kind == .modified ? "modified" : "added"]
                    },
                    "removedAfter": changes.removedAfter,
                ]
                let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("null".utf8)
                changesJSON = String(decoding: data, as: UTF8.self)
            } else {
                changesJSON = "null"
            }
            if changesJSON != lastChangesJSON {
                lastChangesJSON = changesJSON
                webView.evaluateJavaScript("window.setReviewChanges(\(changesJSON))")
            }
            if changeScrollSeq != lastChangeScrollSeq {
                lastChangeScrollSeq = changeScrollSeq
                if changeIndex >= 0 {
                    webView.evaluateJavaScript("window.scrollToChange(\(changeIndex))")
                }
            }
```

(`__changesRepaint` at the end of the async `renderMarkdown` re-applies marks
if this push lands mid-render, and the posted `changeCount` keeps Swift's count
honest.) In `userContentController(_:didReceive:)` add a case:

```swift
            case "changeCount":
                parent.onChangeCount(body["count"] as? Int ?? 0)
```

- [ ] **Step 3: `ReviewDocumentView` state + load** — add:

```swift
    @State private var roundChanges: LineDiff.Changes = .none
    @State private var showChanges = false
    @State private var changeIndex = -1
    @State private var changeCount = 0
    @State private var changeScrollSeq = 0
```

In `load()` (after `annotations = …`):

```swift
        roundChanges = store.roundChanges(documentId: item.document.id)
        showChanges = false
        changeIndex = -1
        changeCount = 0
```

Add alongside the existing `.onChange(of: item.document.round)`:

```swift
        .onChange(of: showChanges) { _, _ in changeIndex = -1 }
```

Update the `ReviewWebView` call site (lines 110–115) with:

```swift
                              changes: showChanges ? roundChanges : nil,
                              changeScrollSeq: changeScrollSeq,
                              changeIndex: changeIndex,
                              onChangeCount: { changeCount = $0 },
```

- [ ] **Step 4: Toggle + nav in `verdictBar`** — insert after the
annotation-nav `if` block, before the "N comments this round" text. Shown for
round ≥ 2; **disabled with an explanatory tooltip** when there is nothing to
diff (spec decision 5 — covers pre-snapshot documents; pattern:
`.disabled` + conditional `.help`, cf. Request Changes button and
LaunchViews.swift:29–30):

```swift
            if currentRound >= 2 {
                let hasDiff = !(roundChanges.ranges.isEmpty && roundChanges.removedAfter.isEmpty)
                Toggle("Changes", isOn: $showChanges)
                    .toggleStyle(.button)
                    .disabled(!hasDiff)
                    .help(hasDiff
                          ? "Highlight changes since round \(currentRound - 1)"
                          : "Nothing to compare with round \(currentRound - 1) — no snapshot (submitted before change tracking) or content unchanged")
                    .accessibilityIdentifier("changesToggle")
                if showChanges, changeCount > 0 {
                    Button { jumpChange(-1) } label: { Image(systemName: "chevron.up") }
                        .keyboardShortcut(.upArrow, modifiers: .option)
                        .help("Previous change (⌥↑)")
                    Text(changeIndex >= 0 ? "\(changeIndex + 1)/\(changeCount)" : "\(changeCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button { jumpChange(1) } label: { Image(systemName: "chevron.down") }
                        .keyboardShortcut(.downArrow, modifiers: .option)
                        .help("Next change (⌥↓)")
                }
                Divider().frame(height: 14)
            }
```

And next to `jump(_:)`:

```swift
    // Cycle the active change and scroll the document to it (mirrors jump(_:),
    // but drives the web view rather than the comments panel).
    private func jumpChange(_ delta: Int) {
        guard changeCount > 0 else { return }
        changeIndex = changeIndex < 0 ? (delta > 0 ? 0 : changeCount - 1)
                                      : (changeIndex + delta + changeCount) % changeCount
        changeScrollSeq += 1
    }
```

(As with the annotation nav, the ⌥↑/⌥↓ shortcuts exist only while the controls
are rendered — hidden nav means no stray bindings. The compact "Changes" label
carries the spec's "since round N−1" wording in its tooltip.)

- [ ] **Step 5: Build + verify end-to-end**

Run: `xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Debug -derivedDataPath build build`
Expected: build succeeds. Then launch the built app (from the worktree's
`build/Build/Products/Debug/MarkdownPro.app` — not stale DerivedData) and:
1. Submit a proposal via the MCP server (or `submit_for_review`), then edit the
   file (modify one paragraph, add one, delete one) and resubmit → round 2.
2. Review Center: "Changes" toggle enabled; on → modified paragraph amber,
   added paragraph green, a thin dashed marker where the deletion was.
3. ⌥↑/⌥↓ cycle the marked blocks with the N/M counter, scrolling + pulsing;
   ⌥←/⌥→ still drive annotation-jump independently.
4. A round-1 document: no toggle. A pre-feature round-2 document: toggle
   disabled with the tooltip.
5. Toggle off → decorations vanish; annotations still highlight.
6. Walk `docs/QA_CHECKLIST.md` (significant UI change).

- [ ] **Step 6: Commit**

```bash
git add MarkdownPro/Reader/ReviewWebView.swift MarkdownPro/Views/ReviewCenterView.swift MarkdownPro/Store.swift
git commit -m "feat(review): cross-round changes toggle + jump nav (#29)"
```

---

## Self-Review

- **Spec coverage:** §1 snapshots → Task 1 (schema verbatim from spec, capture
  best-effort). §2 diff engine + accessor → Task 2 (incl. decision 4's
  `removedAfter`). §3 renderer mapping + JS API → Task 3 (API adapted to the
  verified renderer: `setReviewChanges(null)` replaces `clearChanges`, count
  arrives via the message bridge because `renderMarkdown` is async).
  §4 toggle + nav + webview wiring → Task 4 (decision 5: disabled + tooltip;
  ⌥↑/⌥↓ vs #12's ⌥←/⌥→). §5 tests → Tasks 1–2. §6 out-of-scope respected.
- **Verified against code:** migration wraps in `db.transaction` and bumps 4→5;
  MigrationTests' six `== 4` assertions updated; capture sits inside the
  existing transaction (non-reentrancy respected); no op-log calls; CSP-safe
  (external JS file, inline CSS allowed); `tokens.links` carried into
  `marked.parser`; shared-reader impact checked in Task 3 Step 5.
- **Type consistency:** `LineDiff.Changes` / `ChangedRange(startLine:endLine:kind:)`
  identical across Tasks 2 and 4; `setReviewChanges` / `scrollToChange` /
  `changeCount` names identical across Tasks 3 and 4; `roundContent` /
  `roundChanges` signatures match across Tasks 1, 2, and 4.
