# Pre-Spec Brief + Plans That Launch Without Approval — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a reviewable `brief` document kind before the spec, make plans launchable-but-never-approvable, and ship a round-table skill that a checkbox on the session dialog invokes.

**Architecture:** `DocumentKind` gains `brief` and loses `plan` from `isReviewable`; three existing guards (`submit_for_review`, `attach_document`, `applyVerdict`) then produce the whole plan behaviour change for free. Launch gating moves from "newest approved spec/plan" to "newest plan in any state, or newest approved brief/spec". The Review Center gains a second, explicit entry path for documents that are not in the queue.

**Tech Stack:** Swift 5.9 / SwiftUI (macOS 14+), `MarkdownProCore` local SwiftPM package, raw SQLite via `import SQLite3`, XCTest + XCUITest.

**Spec:** `docs/superpowers/specs/2026-07-29-pre-spec-brief-design.md` (approved, round 2).

## Global Constraints

- No external dependencies anywhere — app, Core, or MCP server.
- `Label` is ambiguous: qualify `SwiftUI.Label` / `MarkdownProCore.Label`. The task model is `TaskItem`, never `Task`.
- Every mutation goes through `Repository` so activity-log attribution stays correct: `actor` is `"user"` from the app, `"claude"` from the MCP server.
- `db.transaction` (BEGIN IMMEDIATE) is **not reentrant** — anything called from inside one must not open its own.
- `documents.kind` is plain TEXT with no CHECK constraint. **No migration and no `user_version` bump in this plan.**
- Dates are TEXT: ISO-8601 with fractional seconds for timestamps, `yyyy-MM-dd` for due dates (`DateCoding`).
- Tests that touch the filesystem use an injected directory or `MARKDOWNPRO_DB` — never the real `~/.claude` or `~/Library/Application Support`.
- Build the app with an explicit `-derivedDataPath`; `xcodebuild` keys DerivedData by project path and will otherwise launch a stale binary from another checkout.

## File Structure

| File | Responsibility |
|---|---|
| `Core/Sources/MarkdownProCore/Models.swift` | `DocumentKind` gains `brief`, loses `plan` from `isReviewable` |
| `Core/Sources/MarkdownProCore/Repository.swift` | launchable predicate, `latestLaunchableDocument`, plan-arms-attention in `attachDocument`, queue filter |
| `Core/Sources/MarkdownProCore/Launch.swift` | `briefPrompt`, `roundTablePrompt` on `ProjectLaunchSettings`; their defaults |
| `Core/Sources/MarkdownProCore/LaunchScriptBuilder.swift` | accept `.brief`; `SessionKind` for document-free launches |
| `Core/Sources/MarkdownProCore/SkillInstall.swift` | skill install state machine, content injected so Core can test it |
| `MarkdownPro/Views/LaunchViews.swift` | `LaunchButton` gate; round-table checkbox that recomposes the shown script |
| `MarkdownPro/Views/ReviewCenterView.swift` | render a manually-opened document; hide the verdict bar |
| `MarkdownPro/Views/ContentView.swift` | navigate to Review when a document is opened on demand |
| `MarkdownPro/Views/TaskDetailView.swift` | "Open in Review" on a linked document |
| `MarkdownPro/Skills/round-table.skill.md` | the skill: four perspectives + synthesis rules |
| `MarkdownPro/SkillInstaller.swift` | bundle lookup + the `~/.claude/skills` root; delegates to `SkillInstall` |
| `MarkdownPro/Views/AppSettingsView.swift` | the Settings scene, renamed from `SyncSettingsView`; Sync + Skills |
| `MarkdownPro/Views/ProjectSettingsSheet.swift` | brief + round-table prompt editors (per-project) |
| `mcp-server/Sources/markdownpro-mcp/ToolCatalog.swift` | kind enums and descriptions |

---

### Task 1: Plans stop being reviewable; launch gates on existence

**Files:**
- Modify: `Core/Sources/MarkdownProCore/Models.swift:65-70` (`isReviewable`)
- Modify: `Core/Sources/MarkdownProCore/Repository.swift:214-223` (`taskSelect`), `:593-621` (`attachDocument`), `:1046-1053` (`latestApprovedDocument`)
- Modify: `MarkdownPro/Store.swift` (`beginLaunch` call site of the renamed method)
- Test: `Core/Tests/MarkdownProCoreTests/LaunchTests.swift`

**Interfaces:**
- Consumes: nothing (first task).
- Produces: `Repository.latestLaunchableDocument(taskId: Int64) throws -> LinkedDocument?` — replaces `latestApprovedDocument`. `DocumentKind.plan.isReviewable == false`. `attachDocument` with `kind: .plan` sets the task's attention to `.readyToExecute`.

- [ ] **Step 1: Write the failing tests**

Append to the `LaunchRepositoryTests` class in `Core/Tests/MarkdownProCoreTests/LaunchTests.swift`:

```swift
// MARK: Plans are launchable, never approvable (#53)

func testPlanIsNotReviewable() throws {
    XCTAssertFalse(DocumentKind.plan.isReviewable)
    XCTAssertTrue(DocumentKind.spec.isReviewable)
    // submit_for_review's guard now rejects a plan…
    XCTAssertThrowsError(try repo.submitForReview(taskId: taskId, path: "/tmp/p.md", kind: .plan))
    // …and applyVerdict can never be reached for one.
    let docId = try repo.attachDocument(taskId: taskId, projectId: nil,
                                        path: "/tmp/p.md", title: nil, kind: .plan)
    XCTAssertThrowsError(try repo.applyVerdict(.approve, documentId: docId))
}

func testAttachingAPlanArmsLaunchAndNotifies() throws {
    _ = try repo.attachDocument(taskId: taskId, projectId: nil,
                                path: "/tmp/plan.md", title: nil, kind: .plan)
    let detail = try repo.getTask(id: taskId)!
    XCTAssertEqual(detail.task.attention, .readyToExecute)
    XCTAssertEqual(detail.task.launchKind, .plan, "an attached plan is launchable with no approval")
    XCTAssertEqual(try repo.latestLaunchableDocument(taskId: taskId)?.kind, .plan)
}

func testAttachingANoteDoesNotArmLaunch() throws {
    _ = try repo.attachDocument(taskId: taskId, projectId: nil,
                                path: "/tmp/n.md", title: nil, kind: .note)
    let detail = try repo.getTask(id: taskId)!
    XCTAssertNil(detail.task.attention)
    XCTAssertNil(detail.task.launchKind)
}

func testUnapprovedSpecIsNotLaunchableButApprovedOneIs() throws {
    let specId = try repo.submitForReview(taskId: taskId, path: "/tmp/s.md", kind: .spec)
    XCTAssertNil(try repo.latestLaunchableDocument(taskId: taskId),
                 "a spec awaiting a verdict is not launchable")
    try repo.applyVerdict(.approve, documentId: specId)
    XCTAssertEqual(try repo.latestLaunchableDocument(taskId: taskId)?.kind, .spec)
}

func testPlanOutranksItsOwnApprovedSpec() throws {
    let specId = try repo.submitForReview(taskId: taskId, path: "/tmp/s.md", kind: .spec)
    try repo.applyVerdict(.approve, documentId: specId)
    _ = try repo.attachDocument(taskId: taskId, projectId: nil,
                                path: "/tmp/p.md", title: nil, kind: .plan)
    XCTAssertEqual(try repo.latestLaunchableDocument(taskId: taskId)?.kind, .plan)
    XCTAssertEqual(try repo.getTask(id: taskId)?.task.launchKind, .plan)
}

// The launch_kind sub-select and latestLaunchableDocument must agree, or the
// button and the thing it launches disagree — an invisible bug.
func testLaunchKindAndLaunchableDocumentAgree() throws {
    for setup in ["plan-only", "approved-spec", "both", "nothing"] {
        let t = try repo.createTask(projectId: projectId, title: setup)
        if setup == "approved-spec" || setup == "both" {
            let s = try repo.submitForReview(taskId: t, path: "/tmp/\(setup)-s.md", kind: .spec)
            try repo.applyVerdict(.approve, documentId: s)
        }
        if setup == "plan-only" || setup == "both" {
            _ = try repo.attachDocument(taskId: t, projectId: nil,
                                        path: "/tmp/\(setup)-p.md", title: nil, kind: .plan)
        }
        XCTAssertEqual(try repo.getTask(id: t)?.task.launchKind,
                       try repo.latestLaunchableDocument(taskId: t)?.kind,
                       "disagreement for setup: \(setup)")
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `cd Core && swift test --filter LaunchRepositoryTests`
Expected: compile failure — `latestLaunchableDocument` does not exist.

- [ ] **Step 3: Flip `plan` out of `isReviewable`**

In `Core/Sources/MarkdownProCore/Models.swift`, replace the `isReviewable` body:

```swift
    /// Kinds that go through the review queue and therefore may NOT be added
    /// via attach_document (only via submit_for_review).
    ///
    /// `plan` is deliberately absent: the spec review is the gate, and a plan
    /// is launchable the moment it exists (#53). Excluding it here is what
    /// makes `submit_for_review` reject it, `attach_document` accept it, and
    /// `applyVerdict` refuse it — three behaviours from one flag.
    public var isReviewable: Bool {
        switch self {
        case .proposal, .brief, .spec: return true
        case .note, .wiki, .plan: return false
        }
    }
```

`case brief` is added to the enum in Task 3; for now add it to the enum too so this compiles:

```swift
public enum DocumentKind: String, CaseIterable, Codable, Sendable {
    case note
    case wiki
    case proposal
    case brief
    case spec
    case plan
```

Retitle `TaskItem.launchKind`'s doc comment in the same file (`Models.swift:281`).
It currently says "Kind of the newest approved spec/plan document", which is the
exact drift the `latestLaunchableDocument` rename exists to prevent:

```swift
    /// Kind of the document a Launch would run: the newest plan whatever its
    /// state, else the newest approved brief or spec. Gates the Launch button.
    public var launchKind: DocumentKind?
```

- [ ] **Step 4: Give the launchable predicate one definition**

In `Core/Sources/MarkdownProCore/Repository.swift`, add above `taskSelect`:

```swift
    /// A document is launchable when it is a plan (any state — the spec review
    /// was the gate) or an approved brief/spec. Used verbatim by both
    /// `taskSelect`'s launch_kind and `latestLaunchableDocument`; a test
    /// asserts they agree.
    static let launchablePredicate =
        "(kind = 'plan' OR (kind IN ('brief','spec') AND state = 'approved'))"
```

Replace the `launch_kind` sub-select inside `taskSelect`:

```swift
    private static let taskSelect = """
        SELECT t.*,
               (SELECT COUNT(*) FROM subtasks s WHERE s.task_id = t.id) AS subtask_count,
               (SELECT COUNT(*) FROM subtasks s WHERE s.task_id = t.id AND s.done = 1) AS subtask_done_count,
               (SELECT COUNT(*) FROM documents d WHERE d.task_id = t.id) AS document_count,
               (SELECT d.kind FROM documents d
                  WHERE d.task_id = t.id AND \(launchablePredicate)
                  ORDER BY COALESCE(d.updated_at, d.created_at) DESC, d.id DESC LIMIT 1) AS launch_kind
        FROM tasks t
        """
```

- [ ] **Step 5: Rename and rewrite `latestApprovedDocument`**

Replace it in `Core/Sources/MarkdownProCore/Repository.swift`:

```swift
    /// The document a Launch would run: the newest plan (any state), else the
    /// newest approved brief or spec. Renamed from `latestApprovedDocument` —
    /// plans are never approved, so the old name would be a lie.
    public func latestLaunchableDocument(taskId: Int64) throws -> LinkedDocument? {
        try db.query("""
            SELECT * FROM documents
            WHERE task_id = ? AND \(Self.launchablePredicate)
            ORDER BY COALESCE(updated_at, created_at) DESC, id DESC LIMIT 1
            """, [.integer(taskId)]).first.map(linkedDocument(from:))
    }
```

Update the one call site in `MarkdownPro/Store.swift` (`beginLaunch`):

```swift
            guard let document = try repo.latestLaunchableDocument(taskId: task.id) else {
                errorMessage = "No launchable document for this task."
                return
            }
```

- [ ] **Step 6: Make attaching a plan arm Launch**

In `attachDocument`, inside the existing `db.transaction` and after the `logActivity` call, add:

```swift
            // A plan is never approved, so attaching it is what announces
            // "ready to run" — the chip is a notification, not a gate (#53).
            if kind == .plan, let taskId {
                try setAttentionColumn(taskId: taskId, TaskAttention.readyToExecute.rawValue)
            }
```

`setAttentionColumn` opens no transaction of its own, so this is safe inside the caller's.

- [ ] **Step 7: Run the tests to verify they pass**

Run: `cd Core && swift test`
Expected: all pass. Exactly four existing tests hold the old semantics. Do not
weaken an assertion to make one pass:

- `Core/Tests/MarkdownProCoreTests/LaunchTests.swift:297`
  `testLatestApprovedDocumentAndLaunchKind` — rename to
  `testLatestLaunchableDocumentAndLaunchKind`; repoint the call at `:300`.
- `Core/Tests/MarkdownProCoreTests/LaunchTests.swift:305`
  `testLaunchTargetIgnoresNewerApprovedProposal` — behaviour unchanged; repoint
  the call at `:314`.
- `Core/Tests/MarkdownProCoreTests/ReviewTests.swift:331`
  `testSubmitPlanDoesNotSupersedeApprovedSpec` — it submits a plan through
  `submitForReview` at `:336`, which now throws. Its premise also changes:
  `attachDocument` supersedes nothing at all, so the interesting assertion is
  simply that the spec survives. Replace it with:

```swift
    // A task carries an approved spec AND an attached plan at once. Attach
    // supersedes nothing, so the spec must be untouched (#53).
    func testAttachingAPlanLeavesTheApprovedSpecAlone() throws {
        let specId = try repo.submitForReview(taskId: taskId, path: "/tmp/spec.md", kind: .spec)
        try repo.applyVerdict(.approve, documentId: specId)
        _ = try repo.attachDocument(taskId: taskId, projectId: nil,
                                    path: "/tmp/plan.md", title: nil, kind: .plan)
        XCTAssertEqual(try repo.document(id: specId)?.state, .approved)
    }
```

- `Core/Tests/MarkdownProCoreTests/ReviewTests.swift:340`
  `testSubmitRejectsNonReviewableKind` — the assertion still holds (it submits a
  `.note`), but the comment above it reads *"Regression: spec/plan are reviewable
  and must stay approvable (launch flow)"*, which is now false. Retitle it to
  *"brief/spec are reviewable; plans are attached, never approved (#53)"*.

Four neighbouring tests look related but pass unchanged — do not touch them:
`testReviewQueueContents` and `testApplyVerdictRejectsNonReviewableKind` use
`.note`, `testAttachDocumentRejectsReviewableKind` uses `.proposal`, and
`testAttachDocumentKind` covers only `.wiki` and `.note`.

- [ ] **Step 8: Commit**

```bash
git add Core MarkdownPro/Store.swift
git commit -m "feat(launch): plans are launchable, never approvable (#53)"
```

---

### Task 2: The Launch button stops depending on the attention chip

**Files:**
- Modify: `MarkdownPro/Views/LaunchViews.swift:13-33` (`LaunchButton.body`)
- Test: `MarkdownProUITests/MarkdownProUITests.swift`

**Interfaces:**
- Consumes: `latestLaunchableDocument`, plan-arms-attention (Task 1).
- Produces: nothing new; `LaunchButton` renders whenever `task.launchKind != nil`.

- [ ] **Step 1: Write the failing UI test**

Add to `MarkdownProUITests/MarkdownProUITests.swift`. It uses the existing `patchDatabaseAndRelaunch` helper to create a task with an attached plan and *no* attention flag — the "I walked away" state:

```swift
// #53 — a plan you left behind stays launchable even with no attention chip.
func testLaunchArmedByPlanWithNoAttentionFlag() throws {
    try patchDatabaseAndRelaunch("""
        UPDATE projects SET repo_path = '/tmp/mdpro-fake-repo';
        INSERT INTO documents (task_id, project_id, path, title, created_at, kind, round, updated_at, uuid)
        VALUES (3, NULL, '/tmp/mdpro-fake-repo/plan.md', 'plan.md',
                '2026-07-29T10:00:00.000Z', 'plan', 1, '2026-07-29T10:00:00.000Z', 'uitest-plan');
        UPDATE tasks SET attention = NULL WHERE id = 3;
        """)
    try selectProjectAndWaitForBoard("Getting Started")

    let card = el("taskCard-Drag this card to Done")
    XCTAssertTrue(card.waitForExistence(timeout: 8))
    card.click()

    let launch = app.buttons.matching(
        NSPredicate(format: "identifier BEGINSWITH 'launchButton-'")).firstMatch
    XCTAssertTrue(launch.waitForExistence(timeout: 8),
                  "an attached plan should arm Launch with no attention flag set")
}
```

- [ ] **Step 2: Run it to verify it fails**

Run:
```bash
xcodebuild test -project MarkdownPro.xcodeproj -scheme MarkdownProUITests \
  -destination 'platform=macOS' -derivedDataPath /tmp/mdpro-dd \
  -only-testing:MarkdownProUITests/MarkdownProUITests/testLaunchArmedByPlanWithNoAttentionFlag
```
Expected: FAIL — "an attached plan should arm Launch with no attention flag set".

- [ ] **Step 3: Drop the attention condition**

In `MarkdownPro/Views/LaunchViews.swift`, change the guard at the top of `LaunchButton.body`:

```swift
    var body: some View {
        // Gated on the document, not on the attention chip: clearing a chip
        // must not disarm a plan you walked away from (#53).
        if task.launchKind != nil {
```

- [ ] **Step 4: Run the test to verify it passes**

Run the same command as Step 2. Expected: PASS.
Then run the whole UI suite and confirm no regression:
```bash
xcodebuild test -project MarkdownPro.xcodeproj -scheme MarkdownProUITests \
  -destination 'platform=macOS' -derivedDataPath /tmp/mdpro-dd
```

- [ ] **Step 5: Commit**

```bash
git add MarkdownPro/Views/LaunchViews.swift MarkdownProUITests
git commit -m "fix(launch): arm Launch from the document, not the attention chip (#53)"
```

---

### Task 3: The `brief` kind — queue, launch, prompt

**Files:**
- Modify: `Core/Sources/MarkdownProCore/Repository.swift` (`reviewQueue()`)
- Modify: `Core/Sources/MarkdownProCore/Launch.swift` (`ProjectLaunchSettings.briefPrompt`, `LaunchTemplates.defaultBriefPrompt`, `prompt(for:)`)
- Modify: `Core/Sources/MarkdownProCore/LaunchScriptBuilder.swift` (accept `.brief`)
- Modify: `Core/Sources/MarkdownProCore/Repository.swift` (`projectLaunchSettings`, `setProjectLaunchSettings`)
- Test: `Core/Tests/MarkdownProCoreTests/LaunchTests.swift`, `Core/Tests/MarkdownProCoreTests/ReviewTests.swift`

**Interfaces:**
- Consumes: `DocumentKind.brief` (added in Task 1, Step 3).
- Produces: `ProjectLaunchSettings.briefPrompt: String`, `LaunchTemplates.defaultBriefPrompt: String`. `LaunchScriptBuilder.script` accepts `.brief` and forces `--permission-mode plan`.

- [ ] **Step 1: Write the failing tests**

In `Core/Tests/MarkdownProCoreTests/LaunchTests.swift`, in the `LaunchTests` extension that already has `doc(_:path:)` and `settings(...)`:

```swift
// A brief writes a document, so it never launches into an edit-capable mode.
func testBriefLaunchForcesPlanModeAndHonoursWorktree() throws {
    let script = try LaunchScriptBuilder.script(
        task: task(), document: doc(.brief, path: "/repo/docs/brief.md"),
        settings: settings(preset: .bypassPermissions, worktree: true))
    XCTAssertEqual(script.purpose, .planning)
    XCTAssertTrue(script.command.contains("--permission-mode plan"))
    XCTAssertFalse(script.isUnsafe)
    XCTAssertEqual(script.worktreeSlug, "task-10-define-rejected-proposal-semantics")
}

func testBriefPromptIsUsedForABriefLaunch() throws {
    var s = settings()
    s.briefPrompt = "brief: {task_title}"
    let script = try LaunchScriptBuilder.script(
        task: task(), document: doc(.brief), settings: s)
    XCTAssertTrue(script.script.contains("brief: Define rejected-proposal semantics"))
}

// Widening the guard must widen what the failure says, or a real error names a
// rule that no longer exists.
func testANoteIsStillUnlaunchableAndTheErrorNamesTheCurrentRule() throws {
    XCTAssertThrowsError(try LaunchScriptBuilder.script(
        task: task(), document: doc(.note), settings: settings())) { error in
        XCTAssertEqual(error as? LaunchError, .unlaunchableKind(.note))
        XCTAssertTrue("\(error)".contains("only briefs, specs and plans are"))
    }
}
```

In `LaunchRepositoryTests` (same file):

```swift
func testBriefPromptRoundTrips() throws {
    var s = try repo.projectLaunchSettings(projectId)
    XCTAssertEqual(s.briefPrompt, LaunchTemplates.defaultBriefPrompt)
    s.briefPrompt = "custom brief"
    try repo.setProjectLaunchSettings(s)
    XCTAssertEqual(try repo.projectLaunchSettings(projectId).briefPrompt, "custom brief")
    let rows = try repo.db.query(
        "SELECT doc_kind FROM launch_templates WHERE project_id = ?", [.integer(projectId)])
    XCTAssertEqual(rows.map { $0.string("doc_kind") }, ["brief"])
}
```

In `Core/Tests/MarkdownProCoreTests/ReviewTests.swift`:

```swift
// #53 — briefs queue for review; plans never do.
func testBriefQueuesForReviewAndPlanDoesNot() throws {
    _ = try repo.submitForReview(taskId: taskId, path: "/tmp/b.md", kind: .brief)
    XCTAssertEqual(try repo.reviewQueue().map(\.document.kind), [.brief])

    _ = try repo.attachDocument(taskId: taskId, projectId: nil,
                                path: "/tmp/p.md", title: nil, kind: .plan)
    XCTAssertEqual(try repo.reviewQueue().map(\.document.kind), [.brief],
                   "an attached plan must not appear in the queue")
}

// An approved brief launches the session that writes the spec.
func testApprovedBriefIsLaunchable() throws {
    let id = try repo.submitForReview(taskId: taskId, path: "/tmp/b.md", kind: .brief)
    try repo.applyVerdict(.approve, documentId: id)
    XCTAssertEqual(try repo.latestLaunchableDocument(taskId: taskId)?.kind, .brief)
    XCTAssertEqual(try repo.getTask(id: taskId)?.task.attention, .readyToExecute)
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `cd Core && swift test`
Expected: compile failure — `briefPrompt` and `defaultBriefPrompt` do not exist.

- [ ] **Step 3: Add the brief prompt template**

In `Core/Sources/MarkdownProCore/Launch.swift`, add to `LaunchTemplates`:

```swift
    /// What an approved brief launches: the session that writes the spec.
    public static let defaultBriefPrompt =
        "Write the implementation spec for MarkdownPro task {task_id} — {task_title} " +
        "from the approved brief @{doc}. Call get_review_feedback first and honour the " +
        "comments on the brief. Submit the spec with submit_for_review."
```

Extend `defaultPrompt(for:)`:

```swift
    public static func defaultPrompt(for kind: DocumentKind) -> String? {
        switch kind {
        case .brief: return defaultBriefPrompt
        case .spec: return defaultSpecPrompt
        case .plan: return defaultPlanPrompt
        case .note, .wiki, .proposal: return nil
        }
    }
```

Add the stored property to `ProjectLaunchSettings` — property, `init` parameter (defaulting to `LaunchTemplates.defaultBriefPrompt`), assignment in `init`, and the `prompt(for:)` case:

```swift
    public var briefPrompt: String
```
```swift
                briefPrompt: String = LaunchTemplates.defaultBriefPrompt,
```
```swift
        self.briefPrompt = briefPrompt
```
```swift
    public func prompt(for kind: DocumentKind) -> String? {
        switch kind {
        case .brief: return briefPrompt
        case .spec: return specPrompt
        case .plan: return planPrompt
        case .note, .wiki, .proposal: return nil
        }
    }
```

- [ ] **Step 4: Let the builder launch a brief**

In `Core/Sources/MarkdownProCore/LaunchScriptBuilder.swift`, in `script(task:document:settings:)`, widen the kind guard and the plan-mode rule:

```swift
        guard document.kind == .brief || document.kind == .spec || document.kind == .plan,
              let template = settings.prompt(for: document.kind) else {
            throw LaunchError.unlaunchableKind(document.kind)
        }
```
```swift
        // Brief and spec launches write a document; only a plan launch edits code.
        let writesADocument = (document.kind == .brief || document.kind == .spec)
        let effectivePreset: PermissionPreset = writesADocument ? .plan : settings.permissionPreset
```

and set the purpose:

```swift
        return LaunchScript(taskId: task.id, purpose: writesADocument ? .planning : .execution,
```

Then widen the message the guard throws — `LaunchError.unlaunchableKind`
(`LaunchScriptBuilder.swift:48-49`) still says "only specs and plans are":

```swift
        case .unlaunchableKind(let kind):
            return "A \(kind.rawValue) document is not launchable (only briefs, specs and plans are)."
```

- [ ] **Step 5: Persist the brief template and widen the queue**

In `Core/Sources/MarkdownProCore/Repository.swift`, in `projectLaunchSettings`, add the variable, the switch case and the initialiser argument:

```swift
        var briefPrompt = LaunchTemplates.defaultBriefPrompt
```
```swift
            case "brief": briefPrompt = t.string("command")
```
```swift
            briefPrompt: briefPrompt,
```

In `setProjectLaunchSettings`, add inside the transaction:

```swift
            try upsertLaunchTemplate(projectId: s.projectId, key: DocumentKind.brief.rawValue,
                                     prompt: s.briefPrompt, default: LaunchTemplates.defaultBriefPrompt)
```

In `reviewQueue()`, change the kind filter — brief in, plan out:

```swift
            WHERE d.kind IN ('proposal', 'brief', 'spec') AND d.state = 'needs_review'
```

- [ ] **Step 6: Run the tests to verify they pass**

Run: `cd Core && swift test`
Expected: all pass.

- [ ] **Step 7: Commit**

```bash
git add Core
git commit -m "feat(review): add the brief document kind before the spec (#53)"
```

---

### Task 4: Open a document in Review on demand

**Files:**
- Modify: `MarkdownPro/Store.swift` (add `manualReviewDocument`, `openInReview`)
- Modify: `MarkdownPro/Views/ReviewCenterView.swift:10-31` (`current` and `body`), `:260-320` (`verdictBar`)
- Modify: `MarkdownPro/Views/ContentView.swift:121-126` (navigate to Review)
- Modify: `MarkdownPro/Views/TaskDetailView.swift:181-210` (linked-documents rows)
- Test: `MarkdownProUITests/MarkdownProUITests.swift`

**Interfaces:**
- Consumes: Task 1 (plans are attached and not queued).
- Produces: `Store.manualReviewDocument: Repository.ReviewQueueItem?` and `Store.openInReview(documentId:)`; `Repository.reviewItem(documentId:)`. The property is set by "Open in Review", drives navigation to the Review Center, and is cleared by picking a queue row, by **Back to queue**, or by a verdict/discard.

- [ ] **Step 1: Add a Repository helper with a failing test**

In `Core/Tests/MarkdownProCoreTests/ReviewTests.swift`:

```swift
// Opening a non-queued document for review needs the same row shape the
// queue provides (task title, project name), for any document.
func testReviewItemForAnyDocument() throws {
    let docId = try repo.attachDocument(taskId: taskId, projectId: nil,
                                        path: "/tmp/p.md", title: "Plan", kind: .plan)
    let item = try repo.reviewItem(documentId: docId)
    XCTAssertEqual(item?.document.id, docId)
    XCTAssertEqual(item?.taskId, taskId)
    XCTAssertEqual(item?.projectName, "P")
    XCTAssertTrue(try repo.reviewQueue().isEmpty, "still not in the queue")
}
```

- [ ] **Step 2: Run it to verify it fails**

Run: `cd Core && swift test --filter testReviewItemForAnyDocument`
Expected: compile failure — `reviewItem(documentId:)` does not exist.

- [ ] **Step 3: Implement `reviewItem`**

In `Core/Sources/MarkdownProCore/Repository.swift`, beside `reviewQueue()`:

```swift
    /// One review row for an arbitrary document, whatever its kind or state —
    /// what "Open in Review" needs for a document that is not in the queue.
    public func reviewItem(documentId: Int64) throws -> ReviewQueueItem? {
        try db.query("""
            SELECT d.*, t.title AS task_title, p.id AS p_id, p.name AS project_name
            FROM documents d
            JOIN tasks t ON t.id = d.task_id
            JOIN projects p ON p.id = t.project_id
            WHERE d.id = ?
            """, [.integer(documentId)]).first.map { r in
            ReviewQueueItem(document: linkedDocument(from: r), taskId: r.int("task_id"),
                            taskTitle: r.string("task_title"), projectId: r.int("p_id"),
                            projectName: r.string("project_name"))
        }
    }
```

- [ ] **Step 4: Run it to verify it passes**

Run: `cd Core && swift test --filter testReviewItemForAnyDocument`
Expected: PASS. Commit this slice:

```bash
git add Core && git commit -m "feat(review): reviewItem(documentId:) for non-queued documents (#53)"
```

- [ ] **Step 5: Hold the manually-opened document in the Store**

In `MarkdownPro/Store.swift`, add beside `reviewQueue`:

```swift
    /// A document opened for review explicitly rather than through the queue
    /// (a plan, typically). Rendered and annotatable; never given a verdict.
    @Published var manualReviewDocument: Repository.ReviewQueueItem?

    func openInReview(documentId: Int64) {
        guard let repo else { return }
        manualReviewDocument = try? repo.reviewItem(documentId: documentId)
    }
```

- [ ] **Step 6: Render it, and hide the verdict bar**

In `MarkdownPro/Views/ReviewCenterView.swift`, change `current` so a manually-opened document wins, and pass whether verdicts apply:

```swift
    private var current: Repository.ReviewQueueItem? {
        store.manualReviewDocument
            ?? store.reviewQueue.first { $0.id == selectedId }
            ?? store.reviewQueue.first
    }
```

A manually-opened document outranks the whole queue, and `onVerdict` is the only
other thing that clears it — but a plan has no verdict, so without this the
Review Center is stuck on the plan until you discard it. Clicking a queue row
must win it back. Add to the `HSplitView` in `body`, beside `.navigationTitle`:

```swift
        .onChange(of: selectedId) { _, id in
            if id != nil { store.manualReviewDocument = nil }
        }
```

In the `body`, pass the flag through:

```swift
            if let item = current {
                ReviewDocumentView(item: item,
                                   allowsVerdict: item.document.kind.isReviewable) {
                    selectedId = store.reviewQueue.first { $0.id != item.id }?.id
                    store.manualReviewDocument = nil
                }
                .id(item.id)
```

Add the property to `ReviewDocumentView`:

```swift
    let item: Repository.ReviewQueueItem
    /// False for a document opened on demand that no verdict applies to (a
    /// plan): it renders and annotates, but nothing may approve it.
    let allowsVerdict: Bool
    let onVerdict: () -> Void
```

In `verdictBar`, wrap the three verdict buttons (Reject / Request Changes / Approve — leave Discard and the navigation controls alone):

```swift
            if allowsVerdict {
                Button("Reject") { confirmReject = true }
                    .accessibilityIdentifier("rejectButton")
                Button("Request Changes") { verdict(.requestChanges) }
                    .disabled(currentComments.isEmpty)
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .help("⌘⇧⏎ — needs at least one comment")
                    .accessibilityIdentifier("requestChangesButton")
                Button("Approve") {
                    if currentComments.isEmpty { verdict(.approve) } else { confirmApproveWithComments = true }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .help("⌘⏎")
                .accessibilityIdentifier("approveButton")
            } else {
                Text("Comments only — a plan is never approved")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("noVerdictNotice")
                Button("Back to queue") { store.manualReviewDocument = nil }
                    .accessibilityIdentifier("backToQueueButton")
            }
```

The button is the visible half of the same escape hatch: a plan reached with an
empty queue has no row to click.

- [ ] **Step 7: Navigate to the Review Center**

Setting `manualReviewDocument` alone changes nothing on screen: the window's
destination is `@State private var selection: SidebarItem?` inside `ContentView`
(`ContentView.swift:72`), so dismissing the task sheet just returns you to the
board. The Reader solved this exact problem already — `ContentView.swift:121-126`
watches `store.pendingReaderURL` and sets `selection`. Add the sibling, directly
below it:

```swift
        .onChange(of: store.manualReviewDocument?.id) { _, id in
            guard id != nil else { return }
            selection = .review
        }
```

Keyed on `.id` because `Repository.ReviewQueueItem` is not `Equatable`, so
`onChange` cannot observe the item itself.

- [ ] **Step 8: Add the entry point**

In `MarkdownPro/Views/TaskDetailView.swift`, add a context menu to each linked-document row (the `HStack` beginning at line 185):

```swift
                                .contextMenu {
                                    Button("Open in Review") {
                                        store.openInReview(documentId: doc.id)
                                        dismiss()
                                    }
                                }
```

`dismiss()` closes the task-detail sheet first — the Review Center is behind it, and presenting over a sheet does not work on macOS (the same trap as #44).

- [ ] **Step 9: Write and run the UI test**

```swift
// #53 — a plan opens for reading and commenting, but nothing can approve it.
func testPlanOpensInReviewWithoutVerdictBar() throws {
    try patchDatabaseAndRelaunch("""
        INSERT INTO documents (task_id, project_id, path, title, created_at, kind, round, updated_at, uuid)
        VALUES (3, NULL, '/tmp/mdpro-plan.md', 'plan.md',
                '2026-07-29T10:00:00.000Z', 'plan', 1, '2026-07-29T10:00:00.000Z', 'uitest-plan-2');
        """)
    try selectProjectAndWaitForBoard("Getting Started")
    let card = el("taskCard-Drag this card to Done")
    XCTAssertTrue(card.waitForExistence(timeout: 8))
    card.click()

    let row = app.staticTexts["plan.md"].firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 6), "the plan should be listed on the task")
    row.rightClick()
    app.menuItems["Open in Review"].firstMatch.click()

    XCTAssertTrue(el("noVerdictNotice").waitForExistence(timeout: 8),
                  "a plan must not offer a verdict")
    XCTAssertFalse(el("approveButton").exists)

    // …and you can get back out of it.
    el("backToQueueButton").click()
    XCTAssertTrue(app.staticTexts["Nothing to review"].waitForExistence(timeout: 6),
                  "leaving the plan should return to the queue, not strand it")
}
```

Run it, watch it fail before Steps 6-8 are in place if executing strictly, then pass.

- [ ] **Step 10: Commit**

```bash
git add MarkdownPro MarkdownProUITests
git commit -m "feat(review): open a plan for comments without a verdict (#53)"
```

---

### Task 5: The round-table checkbox on the session dialog

**Files:**
- Modify: `Core/Sources/MarkdownProCore/Launch.swift` (`roundTablePrompt`, `defaultRoundTablePrompt`)
- Modify: `Core/Sources/MarkdownProCore/LaunchScriptBuilder.swift` (`SessionKind`, `discussionScript` signature)
- Modify: `Core/Sources/MarkdownProCore/Repository.swift` (persist `round_table`)
- Modify: `MarkdownPro/Store.swift` (`LaunchRequest` carries task + settings; `beginDiscussion`; `confirmLaunch`)
- Modify: `MarkdownPro/Views/LaunchViews.swift:94-194` (checkbox in `LaunchConfirmSheet`)
- Test: `Core/Tests/MarkdownProCoreTests/LaunchTests.swift`

**Interfaces:**
- Consumes: `LaunchScriptBuilder.discussionScript(task:settings:)` from #44.
- Produces: `LaunchScriptBuilder.SessionKind` (`.discuss`, `.roundTable`); `discussionScript(task:settings:sessionKind:)` with `sessionKind` defaulting to `.discuss`; `Store.LaunchRequest.task` and `.settings`; `Store.discussionScript(for:roundTable:) -> LaunchScript?`; `Store.confirmLaunch(script:)` replacing `confirmLaunch(_:)`.

- [ ] **Step 1: Write the failing tests**

```swift
// #53 — the round table is the same launch with a different prompt.
func testRoundTableSessionUsesItsOwnPrompt() throws {
    var s = settings()
    s.discussPrompt = "just chat about {task_title}"
    s.roundTablePrompt = "convene the round-table skill for {task_title}"

    let chat = try LaunchScriptBuilder.discussionScript(task: task(), settings: s)
    XCTAssertTrue(chat.script.contains("just chat about"))

    let panel = try LaunchScriptBuilder.discussionScript(
        task: task(), settings: s, sessionKind: .roundTable)
    XCTAssertTrue(panel.script.contains("convene the round-table skill"))
    XCTAssertTrue(panel.command.contains("--permission-mode plan"),
                  "exploration never launches into an edit-capable mode")
    XCTAssertEqual(panel.purpose, .discussion)
}

func testDefaultRoundTablePromptNamesTheSkillAndTheBrief() {
    XCTAssertTrue(LaunchTemplates.defaultRoundTablePrompt.contains("round-table"))
    XCTAssertTrue(LaunchTemplates.defaultRoundTablePrompt.contains("submit_for_review"))
    XCTAssertTrue(LaunchTemplates.defaultRoundTablePrompt.contains("brief"))
}
```

And in `LaunchRepositoryTests`:

```swift
func testRoundTablePromptRoundTrips() throws {
    var s = try repo.projectLaunchSettings(projectId)
    s.roundTablePrompt = "custom panel"
    try repo.setProjectLaunchSettings(s)
    XCTAssertEqual(try repo.projectLaunchSettings(projectId).roundTablePrompt, "custom panel")
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `cd Core && swift test`
Expected: compile failure — `sessionKind`, `roundTablePrompt`, `defaultRoundTablePrompt` do not exist.

- [ ] **Step 3: Add the template**

In `Core/Sources/MarkdownProCore/Launch.swift`:

```swift
    /// The round table: four perspectives, then a brief. The method lives in
    /// the `round-table` skill, not here — tuning it is editing a document.
    public static let defaultRoundTablePrompt =
        "MarkdownPro task {task_id} in project {project} — “{task_title}” " +
        "({status}, {priority} priority).\n\n{task_details}\n\n" +
        "Use the round-table skill to explore this from four independent " +
        "perspectives before any solution is chosen. Synthesize them into a brief " +
        "and submit it with submit_for_review(kind: \"brief\")."
```

Add `roundTablePrompt` to `ProjectLaunchSettings` exactly as `briefPrompt` was added in Task 3 Step 3 (property, `init` parameter defaulting to `LaunchTemplates.defaultRoundTablePrompt`, assignment).

- [ ] **Step 4: Add `SessionKind` to the builder**

In `Core/Sources/MarkdownProCore/LaunchScriptBuilder.swift`:

```swift
/// The two document-free launches. They differ only in prompt: one is a
/// conversation, the other convenes the round table and produces a brief.
public enum SessionKind: String, Sendable {
    case discuss
    case roundTable
}
```

Change `discussionScript`'s signature and its template lookup:

```swift
    public static func discussionScript(task: TaskItem,
                                        settings: ProjectLaunchSettings,
                                        sessionKind: SessionKind = .discuss) throws -> LaunchScript {
        guard let repo = settings.repoPath, !repo.isEmpty else { throw LaunchError.noRepoPath }
        let template = (sessionKind == .roundTable) ? settings.roundTablePrompt : settings.discussPrompt
```

then substitute into `template` instead of `settings.discussPrompt`. Everything else in the function is unchanged.

- [ ] **Step 5: Persist it**

Give the key a name rather than repeating a literal at the two sites, matching
the `discussTemplateKey` precedent already beside it (`Repository.swift:1006`):

```swift
    /// `launch_templates.doc_kind` for the round-table session prompt. Like
    /// `discussTemplateKey`, not a `DocumentKind` — the session has no document.
    static let roundTableTemplateKey = "round_table"
```

In `Repository.projectLaunchSettings` add `var roundTablePrompt = LaunchTemplates.defaultRoundTablePrompt`, the case `case Self.roundTableTemplateKey: roundTablePrompt = t.string("command")`, and pass it to the initialiser. In `setProjectLaunchSettings` add:

```swift
            try upsertLaunchTemplate(projectId: s.projectId, key: Self.roundTableTemplateKey,
                                     prompt: s.roundTablePrompt,
                                     default: LaunchTemplates.defaultRoundTablePrompt)
```

- [ ] **Step 6: Run the Core tests**

Run: `cd Core && swift test`
Expected: all pass. Commit:

```bash
git add Core && git commit -m "feat(launch): round-table session prompt (#53)"
```

- [ ] **Step 7: Carry the rebuild inputs, and make Run use what is shown**

In `MarkdownPro/Store.swift`, extend `LaunchRequest` so the sheet can rebuild:

```swift
    struct LaunchRequest {
        let script: LaunchScript
        let taskTitle: String
        let warpAvailable: Bool
        /// Present for document-free launches, so the sheet can recompose the
        /// script when the round-table checkbox is toggled.
        var task: TaskItem?
        var settings: ProjectLaunchSettings?
    }
```

In `beginDiscussion`, pass them through:

```swift
            activeSheet = .launch(LaunchRequest(script: script, taskTitle: task.title,
                                                warpAvailable: WarpLauncher.isAvailable,
                                                task: task, settings: settings))
```

Recomposition must **not** go back through `activeSheet`. `ActiveSheet.launch`'s
`id` is `"launch:\(req.script.taskId)"`, and `.sheet(item:)`
(`ContentView.swift:127-143`) rebuilds its content only when that `id` changes.
Reassigning the same `id` with a new payload leaves the presented sheet holding
the old `LaunchRequest`, so the displayed script would never change — and "what
you approve is what will run" is the whole point of the checkbox.

The sheet owns the recomposition instead; `Store` only answers a question:

```swift
    /// The session script for the other session kind, so the confirm sheet can
    /// show what will actually run. A query — it presents nothing and stores
    /// nothing. Nil when the request carries no task (a document launch).
    func discussionScript(for request: LaunchRequest, roundTable: Bool) -> LaunchScript? {
        guard let task = request.task, let settings = request.settings else { return nil }
        return try? LaunchScriptBuilder.discussionScript(
            task: task, settings: settings, sessionKind: roundTable ? .roundTable : .discuss)
    }
```

`confirmLaunch` reads only `request.script` today (`Store.swift:484-494`), so it
would launch the untoggled script. Narrow it to the script the sheet is showing:

```swift
    func confirmLaunch(script: LaunchScript) {
        guard let repo else { return }
        do {
            try launcher.launch(script)
            try repo.recordLaunch(taskId: script.taskId, purpose: script.purpose)
            activeSheet = nil
            refresh()
        } catch {
            errorMessage = "Launch failed: \(error)"
        }
    }
```

- [ ] **Step 8: Add the checkbox and show its script**

In `LaunchConfirmSheet` (`MarkdownPro/Views/LaunchViews.swift:94-194`), hold the
recomposed script locally:

```swift
    @State private var script: LaunchScript?
    @State private var roundTable = false

    /// What the sheet displays and what Run launches — always the same value.
    private var shownScript: LaunchScript { script ?? request.script }
```

Replace every `request.script` read in the sheet with `shownScript`: `fileExists`
(reads `documentPath`), `heading` (`purpose`), the `isUnsafe` band, the `Text`
inside the script `ScrollView`, `presetName` (`command`), `copyScript()`, and
`runButton` — **both** duplicated branches (`LaunchViews.swift:158` and `:163`,
which differ only in withholding `.keyboardShortcut(.defaultAction)` for an
unsafe preset), whose action becomes `store.confirmLaunch(script: shownScript)`.

Then the control itself, above the script `ScrollView` — shown only for a session
launch that carries the rebuild inputs:

```swift
            if request.script.purpose == .discussion, request.task != nil {
                Toggle("Round table — architect / designer / product owner / domain expert",
                       isOn: $roundTable)
                    .onChange(of: roundTable) { _, on in
                        script = store.discussionScript(for: request, roundTable: on)
                    }
                    .help("Explore from four perspectives and submit a brief for review")
                    .accessibilityIdentifier("roundTableToggle")
            }
```

Unticking recomposes back to the plain session prompt, so the box is honestly
two-way rather than a one-shot switch.

- [ ] **Step 9: Build, then verify by eye**

```bash
xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Debug \
  -derivedDataPath /tmp/mdpro-dd build
```
Then launch against a scratch DB with a repo path set and open Start session.
Tick the box: the displayed script must change to the round-table prompt. Untick
it: it must change back. Then tick it and press **Run** — the session that opens
must be the round-table one. That last check is the point of Step 7's
`confirmLaunch(script:)`; without it the sheet shows one script and launches
another, and nothing on screen would tell you.

- [ ] **Step 10: Commit**

```bash
git add MarkdownPro
git commit -m "feat(launch): round-table checkbox recomposes the session script (#53)"
```

---

### Task 6: Ship the round-table skill and install it

**Files:**
- Create: `MarkdownPro/Skills/round-table.skill.md`
- Create: `Core/Sources/MarkdownProCore/SkillInstall.swift`
- Create: `MarkdownPro/SkillInstaller.swift`
- Rename: `MarkdownPro/Views/SyncSettingsView.swift` → `MarkdownPro/Views/AppSettingsView.swift`
- Modify: `MarkdownPro/MarkdownProApp.swift:19-22` (the `Settings` scene)
- Modify: `MarkdownPro/Views/ProjectSettingsSheet.swift:71-82` (prompt editors)
- Test: `Core/Tests/MarkdownProCoreTests/SkillInstallTests.swift`

**Interfaces:**
- Consumes: `ProjectLaunchSettings.briefPrompt` (Task 3) and `.roundTablePrompt` (Task 5), for the prompt editors.
- Produces: in Core, `SkillInstall.State` (`.notInstalled`, `.installed`, `.updateAvailable`), `SkillInstall.destination(root:skillName:)`, `SkillInstall.state(bundled:root:skillName:)`, `SkillInstall.install(bundled:root:skillName:)`. In the app target, `SkillInstaller.skillName`, `.defaultRoot`, `.destinationPath`, `.state()`, `.install()`.

**Where the logic lives, and why it is not all in the app target.**
`MarkdownProUITests` is `com.apple.product-type.bundle.ui-testing` with an empty
`packageProductDependencies` (`MarkdownPro.xcodeproj/project.pbxproj:105-125`): it
links neither the app target nor `MarkdownProCore`, and its `Bundle.main` is the
XCTRunner, not MarkdownPro. There is no unit-test target for the app at all. So an
installer written entirely in `MarkdownPro/` cannot be unit-tested — the state
machine goes in Core with its content injected, and the app target keeps only the
bundle lookup and the real destination.

- [ ] **Step 1: Write the skill**

Create `MarkdownPro/Skills/round-table.skill.md`. This is the substance of the feature — the synthesis rule is the point:

```markdown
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
```

- [ ] **Step 2: Write the failing installer test**

Create `Core/Tests/MarkdownProCoreTests/SkillInstallTests.swift`, following the
temp-directory idiom the other Core suites use:

```swift
import XCTest
@testable import MarkdownProCore

final class SkillInstallTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mdpro-skills-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // Install is the only writer, so the three states are decided by comparing
    // content: a hand-edited file is an update available, not an install.
    func testInstallStateMachine() throws {
        let bundled = "---\nname: round-table\n---\n"
        let name = "round-table"
        XCTAssertEqual(SkillInstall.state(bundled: bundled, root: root, skillName: name),
                       .notInstalled)

        try SkillInstall.install(bundled: bundled, root: root, skillName: name)
        let installed = root.appendingPathComponent("round-table/SKILL.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: installed.path),
                      "installs as SKILL.md inside a round-table directory")
        XCTAssertEqual(SkillInstall.state(bundled: bundled, root: root, skillName: name),
                       .installed)

        try "stale".write(to: installed, atomically: true, encoding: .utf8)
        XCTAssertEqual(SkillInstall.state(bundled: bundled, root: root, skillName: name),
                       .updateAvailable)

        try SkillInstall.install(bundled: bundled, root: root, skillName: name)
        XCTAssertEqual(SkillInstall.state(bundled: bundled, root: root, skillName: name),
                       .installed)
    }

    // ~/.claude/skills does not exist on a fresh machine.
    func testInstallCreatesMissingIntermediateDirectories() throws {
        let deep = root.appendingPathComponent("a/b/c")
        try SkillInstall.install(bundled: "x", root: deep, skillName: "round-table")
        XCTAssertEqual(SkillInstall.state(bundled: "x", root: deep, skillName: "round-table"),
                       .installed)
    }
}
```

- [ ] **Step 3: Run it to verify it fails**

Run: `cd Core && swift test --filter SkillInstallTests`
Expected: compile failure — `SkillInstall` does not exist.

- [ ] **Step 4: Implement the state machine in Core**

Create `Core/Sources/MarkdownProCore/SkillInstall.swift`:

```swift
import Foundation

/// Where a bundled skill file goes in Claude Code's personal skills directory,
/// and whether what is already there matches it. The file content is injected
/// rather than read from a bundle: Core has no bundle, and the app target has no
/// unit-test target, so this is where the logic can actually be tested.
public enum SkillInstall {
    public enum State: Equatable {
        case notInstalled
        case installed
        case updateAvailable
    }

    /// Claude Code expects `<root>/<name>/SKILL.md`.
    public static func destination(root: URL, skillName: String) -> URL {
        root.appendingPathComponent("\(skillName)/SKILL.md")
    }

    public static func state(bundled: String, root: URL, skillName: String) -> State {
        guard let onDisk = try? String(contentsOf: destination(root: root, skillName: skillName),
                                       encoding: .utf8) else { return .notInstalled }
        return onDisk == bundled ? .installed : .updateAvailable
    }

    /// Overwrites whatever is there. The file is generated, not hand-edited;
    /// edits belong in the repo copy.
    public static func install(bundled: String, root: URL, skillName: String) throws {
        let target = destination(root: root, skillName: skillName)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try bundled.write(to: target, atomically: true, encoding: .utf8)
    }
}
```

- [ ] **Step 5: Run the tests, then commit the Core slice**

Run: `cd Core && swift test --filter SkillInstallTests`
Expected: PASS.

```bash
git add Core
git commit -m "feat(skills): skill install state machine in Core (#53)"
```

- [ ] **Step 6: Add the app-target shim**

Create `MarkdownPro/SkillInstaller.swift` — bundle lookup and the real
destination, nothing else:

```swift
import Foundation
import MarkdownProCore

/// Installs the bundled round-table skill into Claude Code's personal skills
/// directory. The bundled resource is named `round-table.skill.md` because the
/// Xcode synchronized folder flattens resources into Contents/Resources/, where
/// a file literally called `SKILL.md` collides with the second skill we ship; it
/// installs *as* `SKILL.md`, which is the name Claude Code expects.
enum SkillInstaller {
    static let skillName = "round-table"

    /// `~/.claude/skills` — created on install if absent. The app is not
    /// sandboxed (no entitlements file, no ENABLE_APP_SANDBOX), so it may write
    /// here; WarpLauncher already writes into ~/.warp the same way.
    static var defaultRoot: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".claude/skills", isDirectory: true)
    }

    /// Always shown in Settings, so where the file went is never a mystery.
    static var destinationPath: String {
        SkillInstall.destination(root: defaultRoot, skillName: skillName).path
    }

    private static var bundled: String? {
        guard let url = Bundle.main.url(forResource: "round-table.skill", withExtension: "md")
        else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    static func state() -> SkillInstall.State {
        guard let bundled else { return .notInstalled }
        return SkillInstall.state(bundled: bundled, root: defaultRoot, skillName: skillName)
    }

    static func install() throws {
        guard let bundled else {
            throw NSError(domain: "SkillInstaller", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The round-table skill is missing from the app bundle."
            ])
        }
        try SkillInstall.install(bundled: bundled, root: defaultRoot, skillName: skillName)
    }
}
```

- [ ] **Step 7: Add the Skills section to the Settings scene**

Installing a skill is machine-global, so it belongs in the Settings window, not in
the per-project sheet. That window is one view,
`MarkdownPro/Views/SyncSettingsView.swift`, mounted at `MarkdownProApp.swift:19-22`.

Rename the file to `AppSettingsView.swift` and the type to `AppSettingsView` — the
old name stops being true the moment the window holds a second subject, and it has
exactly one reference:

```swift
    Settings {
        AppSettingsView()
            .environmentObject(store)
    }
```

The view is a plain `VStack(alignment: .leading, spacing: 16)` with no `Form` and
no `TabView`, so a section is a `Divider()` plus a headline. Add below the existing
sync content, above the trailing `Spacer()`:

```swift
            Divider()
            Text("Skills").font(.headline)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(SkillInstaller.skillName)
                    Text(SkillInstaller.destinationPath)
                        .font(.caption2).foregroundStyle(.tertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                switch skillState {
                case .installed:
                    Text("Installed").font(.caption).foregroundStyle(.secondary)
                case .notInstalled, .updateAvailable:
                    Button(skillState == .notInstalled ? "Install" : "Update") {
                        do { try SkillInstaller.install(); skillState = SkillInstaller.state() }
                        catch { installError = error.localizedDescription }
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("installSkillButton")
                }
            }
            if let installError {
                Text(installError).font(.caption).foregroundStyle(.red)
            }
            Text("Makes the round-table skill available to Claude Code sessions.")
                .font(.caption).foregroundStyle(.secondary)
```

with the backing state on the view:

```swift
    @State private var skillState: SkillInstall.State = .notInstalled
    @State private var installError: String?
```

extend the existing `.onAppear`:

```swift
        .onAppear {
            store.refreshAdoptable()
            skillState = SkillInstaller.state()
        }
```

and grow the fixed frame, which is currently sized exactly for the sync list:
`.frame(width: 460, height: 400)` becomes `.frame(width: 460, height: 560)`.

- [ ] **Step 8: Add the two prompt editors**

These two *are* per-project, so they stay in the per-project sheet. In
`MarkdownPro/Views/ProjectSettingsSheet.swift`, after the three existing
`templateSection(...)` calls (`:71-82`):

```swift
                templateSection("Brief prompt (writes the spec)", text: s.briefPrompt,
                                 isDefault: s.wrappedValue.briefPrompt == LaunchTemplates.defaultBriefPrompt) {
                    s.wrappedValue.briefPrompt = LaunchTemplates.defaultBriefPrompt
                }
                templateSection("Round-table prompt (session checkbox)", text: s.roundTablePrompt,
                                 isDefault: s.wrappedValue.roundTablePrompt == LaunchTemplates.defaultRoundTablePrompt) {
                    s.wrappedValue.roundTablePrompt = LaunchTemplates.defaultRoundTablePrompt
                }
```

- [ ] **Step 9: Build and check by eye**

```bash
xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Debug \
  -derivedDataPath /tmp/mdpro-dd build
```

Open ⌘, (Settings): the Skills row shows *Install* and the destination path. Click
it, confirm it flips to *Installed* and that
`~/.claude/skills/round-table/SKILL.md` exists. Then open Project Settings and
confirm both new prompt editors render with a working *Reset to default*.

- [ ] **Step 10: Commit**

```bash
git add Core MarkdownPro
git commit -m "feat(skills): ship the round-table skill and install it from Settings (#53)"
```

---

### Task 7: MCP tool descriptions and the rebuild

**Files:**
- Modify: `mcp-server/Sources/markdownpro-mcp/ToolCatalog.swift:122-133` (attach_document), `:144-156` (submit_for_review)
- Modify: `mcp-server/Sources/markdownpro-mcp/MCPServer.swift:234-243`, `:260-266` (error copy)

**Interfaces:**
- Consumes: `DocumentKind.brief`, `plan` no longer reviewable (Task 1, Task 3).
- Produces: nothing consumed by later tasks.

- [ ] **Step 1: Update the tool schemas**

In `ToolCatalog.swift`, `attach_document`:

```swift
             "Link a markdown file on disk to a task and/or project so it appears in the app's reader. " +
             "Use this after writing a report, analysis, or an implementation plan. " +
             "Attaching kind=plan arms the task's Launch button — plans are never reviewed.",
```
```swift
                "kind": ["type": "string", "enum": ["note", "wiki", "plan"],
                         "description": "Document kind (default note). plan arms Launch. Briefs and specs go through submit_for_review."]
```

and `submit_for_review`:

```swift
             "Submit a markdown document for the user's review. Registers the file on the task, " +
             "flags the task needs_review, and puts it in the app's Review queue. The pipeline is " +
             "brief → spec → plan: use kind=brief for pre-spec exploration, kind=spec for a design, " +
             "or the default proposal otherwise. Plans are NOT reviewable — attach them with " +
             "attach_document(kind: \"plan\"), which arms Launch directly. " +
             "Resubmitting the same file after addressing feedback starts a new round.",
```
```swift
                "kind": ["type": "string", "enum": ["proposal", "brief", "spec"],
                         "description": "Review stage (default proposal). An approved brief or spec arms a Launch button."]
```

- [ ] **Step 2: Update the error copy**

In `MCPServer.swift`, the two `badArgument` messages:

```swift
                    throw ToolError.badArgument("kind must be note, wiki or plan (briefs/specs/proposals go through submit_for_review)")
```
```swift
                    throw ToolError.badArgument("kind must be one of proposal|brief|spec (plans are attached, not reviewed)")
```

- [ ] **Step 3: Build and drive the server directly**

```bash
cd mcp-server && swift build -c release
echo '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' | ./.build/release/markdownpro-mcp | grep -o '"enum":\[[^]]*\]'
```
Expected: the attach_document enum contains `plan`; the submit_for_review enum contains `brief` and not `plan`.

- [ ] **Step 4: Commit**

```bash
git add mcp-server
git commit -m "feat(mcp): brief in submit_for_review, plan in attach_document (#53)"
```

- [ ] **Step 5: Re-register the built binary**

The registered MCP server keeps running the binary it started with. After merging, rebuild release and restart the Claude Code session that uses it, or `submit_for_review(kind: "plan")` will keep being accepted.

---

### Task 8: QA checklist and full-suite verification

**Files:**
- Modify: `docs/QA_CHECKLIST.md`

- [ ] **Step 1: Extend §10**

Add under the Launch section:

```markdown
- [ ] Claude **attaches** a plan (`attach_document(kind: "plan")`); it does NOT
      appear in the Review queue, the task shows **Ready to execute**, and
      Launch is armed.
- [ ] Clearing the attention chip on that task leaves Launch armed — a plan you
      walked away from must stay runnable.
- [ ] `submit_for_review(kind: "plan")` is rejected with a message pointing at
      attach_document.
- [ ] Right-click the plan in **Linked documents → Open in Review**: the window
      switches to Review, the plan renders and accepts comments, and it shows
      "Comments only — a plan is never approved" instead of the verdict buttons.
- [ ] From that plan, **Back to queue** (or clicking a queued spec) returns to the
      queue — the plan must not strand the Review Center.
- [ ] A **brief** submitted for review queues with a round badge, renders, and
      approving it arms Launch, whose script uses the brief prompt and
      `--permission-mode plan`.
- [ ] **Start session → Round table** checkbox rewrites the script shown in the
      dialog, and unticking restores the plain session script. Tick it and press
      **Run**: the session that opens is the round-table one, not the plain one —
      the sheet must launch what it shows.
- [ ] Settings (⌘,) → **Skills** shows Install and the destination path;
      installing creates `~/.claude/skills/round-table/SKILL.md` and the row
      flips to Installed. Editing that file by hand flips it to Update.
- [ ] Project Settings shows the **Brief prompt** and **Round-table prompt**
      editors, each with a working Reset to default.
```

- [ ] **Step 2: Run everything**

```bash
cd Core && swift test
cd ../mcp-server && swift build -c release
cd .. && xcodebuild test -project MarkdownPro.xcodeproj -scheme MarkdownProUITests \
  -destination 'platform=macOS' -derivedDataPath /tmp/mdpro-dd
```
Expected: Core all green, MCP builds, UI suite all green.

- [ ] **Step 3: Commit**

```bash
git add docs/QA_CHECKLIST.md
git commit -m "docs(qa): brief, plan-attach and round-table checks (#53)"
```

---

## Self-Review

**Spec coverage.** §1 plans-not-reviewable → Task 1. §2 launch gates on
existence → Tasks 1 and 2. §3 brief kind, queue, launch, briefPrompt → Task 3.
§4 open-in-review without a verdict → Task 4. §5 round-table checkbox →
Task 5. §6 skill shipping and install → Task 6. §7 MCP → Task 7. Error-handling
cases are covered by the tests in Tasks 1, 3 and 6; the "old MCP binary" case is
Task 7 Step 5. Testing section → the tests are distributed into the task that
implements each behaviour.

**Naming consistency.** `latestLaunchableDocument` is defined in Task 1 and used
in Tasks 1 and 3. `launchablePredicate` is defined once and used twice by
construction. `SessionKind` is defined in Task 5 and used only there.
`SkillInstall.State` is defined in Core in Task 6 and surfaced by the app-target
`SkillInstaller` in the same task. `briefPrompt` and `roundTablePrompt` are added
with the same three edits (property, init parameter, assignment) in Tasks 3 and 5
respectively. `roundTableTemplateKey` sits beside the existing
`discussTemplateKey` and is used at both persistence sites.

**Known ordering constraint.** Task 1 Step 3 adds `case brief` to
`DocumentKind` even though the brief is Task 3's subject, because
`isReviewable`'s switch must be exhaustive. That is deliberate, not a leak.

**Corrections applied after verifying against the source.** Six defects were
found by reading the code this plan edits, and fixed in place:

1. *Task 6* placed `SkillInstallerTests` in `MarkdownProUITests`, which links
   neither the app target nor Core and whose `Bundle.main` is the XCTRunner — it
   could not compile. The state machine moved to `MarkdownProCore.SkillInstall`.
2. *Task 6* put the Skills section in the per-project `ProjectSettingsSheet`; the
   Settings scene is `SyncSettingsView`, and a skill install is machine-global.
   It moves there, and the view is renamed `AppSettingsView`.
3. *Task 4* never navigated to the Review Center, so "Open in Review" would have
   looked broken. It now mirrors the `pendingReaderURL` precedent in `ContentView`.
4. *Task 4* cleared `manualReviewDocument` only from `onVerdict`, which a plan can
   never reach — the queue would be stranded. Added clearing on queue selection
   and a **Back to queue** button.
5. *Task 5* recomposed the script by reassigning `activeSheet` with an unchanged
   `ActiveSheet.id`, which `.sheet(item:)` ignores — the checkbox would have
   changed nothing on screen. The sheet now owns the composed script, `Store`
   offers a query, and `confirmLaunch` takes the script being shown.
6. *Task 3* widened the launchable-kind guard but left
   `LaunchError.unlaunchableKind` saying "only specs and plans are". Fixed, with a
   test that fails if it goes stale again. `TaskItem.launchKind`'s doc comment got
   the same treatment.

Task 1 Step 7 now names the three existing tests that must change, rather than
telling the executor to go hunting.
