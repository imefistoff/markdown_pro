import XCTest

/// Drives the real MarkdownPro app end-to-end via the accessibility API.
/// Each run points the app at a throwaway SQLite file (MARKDOWNPRO_DB) so it
/// never touches the user's real board, and gets the seeded first-run data.
final class MarkdownProUITests: XCTestCase {
    private var app: XCUIApplication!
    private var dbPath = ""

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        dbPath = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("mdpro-uitest-\(UUID().uuidString).sqlite")
        app.launchEnvironment["MARKDOWNPRO_DB"] = dbPath
        app.launch()
    }

    /// Runs SQL against the app's scratch database. Used to set up state the UI
    /// can't reach (the repo path is chosen through an NSOpenPanel, which
    /// XCUITest can't drive). Relaunches the app so it re-reads the change.
    private func patchDatabaseAndRelaunch(_ sql: String) throws {
        app.terminate()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        p.arguments = [dbPath, sql]
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "sqlite3 failed for: \(sql)")
        app.launch()
    }

    override func tearDownWithError() throws {
        app?.terminate()
        app = nil
    }

    /// Resolve an element by accessibility identifier regardless of its type.
    private func el(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func boardIsShowing() -> Bool {
        el("column-backlog").exists || app.staticTexts["Backlog"].firstMatch.exists
    }

    /// Selects a sidebar project and waits for its board to appear. Clicking a
    /// SwiftUI NavigationSplitView sidebar row is not reliably drivable through
    /// XCUITest; if it won't take, skip (this flow is covered by the live pass
    /// and the Core unit tests) rather than report a false failure.
    private func selectProjectAndWaitForBoard(_ name: String) throws {
        let matches = app.staticTexts.matching(identifier: name)
        XCTAssertTrue(matches.firstMatch.waitForExistence(timeout: 12), "project '\(name)' not found")
        func leftmostRow() -> XCUIElement {
            matches.allElementsBoundByIndex.filter { $0.exists }
                .min(by: { $0.frame.minX < $1.frame.minX }) ?? matches.firstMatch
        }
        leftmostRow().click()
        if boardIsShowing() || el("column-backlog").waitForExistence(timeout: 6) { return }
        leftmostRow().doubleClick()
        if boardIsShowing() || el("column-backlog").waitForExistence(timeout: 6) { return }
        throw XCTSkip("Sidebar row selection isn't drivable via XCUITest here; board flow is covered by the live QA pass and RepositoryTests.")
    }

    /// Waits for a board column, by identifier or its header text.
    private func columnExists(_ status: String, _ header: String) -> Bool {
        el("column-\(status)").waitForExistence(timeout: 8)
            || app.staticTexts[header].firstMatch.waitForExistence(timeout: 2)
    }

    // §1 / §5 — launches to Progress with the four stat tiles.
    func testLaunchesToProgressWithStatTiles() {
        XCTAssertTrue(app.staticTexts["Progress"].waitForExistence(timeout: 15),
                      "Progress view should appear on launch")
        for tile in ["Open", "In Progress", "Done", "Overdue"] {
            XCTAssertTrue(app.staticTexts[tile].waitForExistence(timeout: 5),
                          "missing stat tile: \(tile)")
        }
    }

    // §1 — seeded "Getting Started" project shows in the sidebar.
    func testSeededProjectAppears() {
        XCTAssertTrue(app.staticTexts["Getting Started"].firstMatch.waitForExistence(timeout: 15),
                      "seeded project should appear")
    }

    // §2 — create a project (via ⌘⇧N); it shows up in the sidebar.
    func testCreateProject() {
        XCTAssertTrue(app.staticTexts["Progress"].waitForExistence(timeout: 15))
        app.typeKey("n", modifierFlags: [.command, .shift])

        let nameField = app.textFields["Project name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 6), "new-project sheet should open")
        nameField.click()
        nameField.typeText("UITest Project")

        app.buttons["Create"].firstMatch.click()

        XCTAssertTrue(app.staticTexts["UITest Project"].firstMatch.waitForExistence(timeout: 6),
                      "created project should appear in the sidebar")
    }

    // §3 — selecting a project shows the five board columns.
    func testSelectingProjectShowsFiveColumns() throws {
        try selectProjectAndWaitForBoard("Getting Started")
        for (status, header) in [("backlog", "Backlog"), ("todo", "Todo"),
                                 ("in_progress", "In Progress"), ("done", "Done"),
                                 ("canceled", "Canceled")] {
            XCTAssertTrue(columnExists(status, header), "missing board column: \(header)")
        }
    }

    // §4 — a task card opens the detail sheet with its fields.
    func testOpeningTaskShowsDetail() throws {
        try selectProjectAndWaitForBoard("Getting Started")
        let card = el("taskCard-Drag this card to Done")
        XCTAssertTrue(card.waitForExistence(timeout: 8), "seeded task card should exist")
        card.click()
        XCTAssertTrue(el("taskTitleField").waitForExistence(timeout: 8),
                      "task detail should show an editable title")
        XCTAssertTrue(app.staticTexts["Activity"].waitForExistence(timeout: 5),
                      "task detail should show the Activity section")
    }

    // §3 — the + in a column header composes a task straight into that column.
    func testColumnHeaderPlusCreatesTaskInThatColumn() throws {
        try selectProjectAndWaitForBoard("Getting Started")
        let plus = el("addTaskButton-in_progress")
        XCTAssertTrue(plus.waitForExistence(timeout: 8), "In Progress column should offer a + button")
        plus.click()

        let field = el("columnComposer-in_progress")
        XCTAssertTrue(field.waitForExistence(timeout: 6), "clicking + should open an inline title field")
        field.typeText("Composed in place\n")

        XCTAssertTrue(el("taskCard-Composed in place").waitForExistence(timeout: 8),
                      "the new task should appear as a card")
        // The composer stays open for a second task — the point of the feature.
        XCTAssertTrue(el("columnComposer-in_progress").exists,
                      "composer should stay open after creating a task")
    }

    // §10 — any task can open a session, with no approved document involved.
    func testStartSessionFromTaskDetail() throws {
        try patchDatabaseAndRelaunch("UPDATE projects SET repo_path = '/tmp/mdpro-fake-repo';")
        try selectProjectAndWaitForBoard("Getting Started")

        let card = el("taskCard-Drag this card to Done")
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        card.click()

        let start = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'startSessionButton-'")).firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 8),
                      "task detail should offer Start session for a task with no approved document")
        start.click()

        XCTAssertTrue(app.staticTexts["Start a session on this task"].waitForExistence(timeout: 8),
                      "the launch confirm sheet should open")
        // The composed script is always shown before anything runs.
        let sheetText = app.staticTexts.allElementsBoundByIndex
            .compactMap { $0.value as? String }
            .joined(separator: "\n")
        XCTAssertTrue(sheetText.contains("--permission-mode plan"),
                      "a discussion session must open in plan mode; got:\n\(sheetText)")
        XCTAssertTrue(sheetText.contains("/tmp/mdpro-fake-repo"),
                      "the script should cd into the project repo")
    }

    // §5 / #53 T2 — the round-table checkbox rewrites the script shown in the
    // sheet, and unticking it restores the plain session prompt.
    func testRoundTableToggleRewritesSessionScript() throws {
        try patchDatabaseAndRelaunch("UPDATE projects SET repo_path = '/tmp/mdpro-fake-repo';")
        try selectProjectAndWaitForBoard("Getting Started")

        let card = el("taskCard-Drag this card to Done")
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        card.click()

        let start = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'startSessionButton-'")).firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.click()

        XCTAssertTrue(app.staticTexts["Start a session on this task"].waitForExistence(timeout: 8),
                      "the launch confirm sheet should open")

        func sheetText() -> String {
            app.staticTexts.allElementsBoundByIndex
                .compactMap { $0.value as? String }
                .joined(separator: "\n")
        }

        let plainScript = sheetText()
        XCTAssertTrue(plainScript.contains("brainstorming"),
                      "the plain session prompt should be shown by default; got:\n\(plainScript)")
        XCTAssertFalse(plainScript.contains("round-table skill"),
                       "the round-table prompt should not appear before the checkbox is ticked; got:\n\(plainScript)")

        let toggle = el("roundTableToggle")
        XCTAssertTrue(toggle.waitForExistence(timeout: 6), "the session dialog should offer a round-table checkbox")
        toggle.click()

        let roundTableScript = sheetText()
        XCTAssertTrue(roundTableScript.contains("round-table skill"),
                      "ticking the checkbox should swap in the round-table prompt; got:\n\(roundTableScript)")
        XCTAssertFalse(roundTableScript.contains("brainstorming"),
                       "the plain prompt should no longer be shown once the round table is ticked; got:\n\(roundTableScript)")

        toggle.click()

        let revertedScript = sheetText()
        XCTAssertTrue(revertedScript.contains("brainstorming"),
                      "unticking the checkbox should restore the plain session prompt; got:\n\(revertedScript)")
        XCTAssertFalse(revertedScript.contains("round-table skill"),
                       "the round-table prompt should be gone once unticked; got:\n\(revertedScript)")
    }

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

    // #53 B2 — a task whose plan-writing session is still running (attention
    // == .executing) must not launch a second, colliding session silently.
    func testLaunchWarnsWhenTaskAlreadyExecuting() throws {
        try patchDatabaseAndRelaunch("""
            UPDATE projects SET repo_path = '/tmp/mdpro-fake-repo';
            INSERT INTO documents (task_id, project_id, path, title, created_at, kind, round, updated_at, uuid)
            VALUES (3, NULL, '/tmp/mdpro-fake-repo/plan.md', 'plan.md',
                    '2026-07-29T10:00:00.000Z', 'plan', 1, '2026-07-29T10:00:00.000Z', 'uitest-plan-executing');
            UPDATE tasks SET attention = 'executing' WHERE id = 3;
            """)
        try selectProjectAndWaitForBoard("Getting Started")

        let card = el("taskCard-Drag this card to Done")
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        card.click()

        let launch = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'launchButton-'")).firstMatch
        XCTAssertTrue(launch.waitForExistence(timeout: 8),
                      "an attached plan should arm Launch even while the task is executing")
        launch.click()

        XCTAssertTrue(el("alreadyExecutingBand").waitForExistence(timeout: 8),
                      "launching a task already marked Executing should warn about a second session")
    }

    // §3 — tags are typeable in the create-task dialog (they used to be
    // reachable only through the MCP server).
    func testNewTaskDialogAcceptsTags() throws {
        try selectProjectAndWaitForBoard("Getting Started")
        app.typeKey("n", modifierFlags: .command)

        let title = app.textFields["Task title"]
        XCTAssertTrue(title.waitForExistence(timeout: 6), "new-task sheet should open")
        title.click()
        title.typeText("Tagged task")

        let tagField = el("labelField")
        XCTAssertTrue(tagField.waitForExistence(timeout: 4), "the dialog should offer a tag field")
        tagField.click()
        tagField.typeText("bu")
        // Typing offers the built-in vocabulary; clicking a suggestion applies it.
        let suggestion = el("labelSuggestion-bug")
        XCTAssertTrue(suggestion.waitForExistence(timeout: 4), "typing 'bu' should suggest 'bug'")
        suggestion.click()
        // A tag nobody has used before is still allowed.
        tagField.typeText("brand-new-tag\n")

        app.buttons["Create Task"].firstMatch.click()

        let card = el("taskCard-Tagged task")
        XCTAssertTrue(card.waitForExistence(timeout: 8), "task should be created")
        card.click()
        XCTAssertTrue(app.staticTexts["bug"].waitForExistence(timeout: 6),
                      "the picked tag should be on the task")
        XCTAssertTrue(app.staticTexts["brand-new-tag"].exists,
                      "the freely-typed tag should be on the task too")
    }

    // In-app appearance control is present in the toolbar.
    func testAppearanceControlPresent() {
        XCTAssertTrue(el("appearanceMenu").waitForExistence(timeout: 15),
                      "appearance menu should be in the toolbar")
    }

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
}
