import XCTest
@testable import MarkdownProCore

final class LaunchTests: XCTestCase {

    func testUnsafePresets() {
        XCTAssertTrue(PermissionPreset.auto.isUnsafe)
        XCTAssertTrue(PermissionPreset.dontAsk.isUnsafe)
        XCTAssertTrue(PermissionPreset.bypassPermissions.isUnsafe)
        XCTAssertFalse(PermissionPreset.manual.isUnsafe)
        XCTAssertFalse(PermissionPreset.plan.isUnsafe)
        XCTAssertFalse(PermissionPreset.acceptEdits.isUnsafe)
    }

    func testDefaultPromptsResolveByKind() {
        XCTAssertEqual(LaunchTemplates.defaultPrompt(for: .spec), LaunchTemplates.defaultSpecPrompt)
        XCTAssertEqual(LaunchTemplates.defaultPrompt(for: .plan), LaunchTemplates.defaultPlanPrompt)
        XCTAssertNil(LaunchTemplates.defaultPrompt(for: .proposal))
        // Prompts mention the superpowers skills so a plugin rename is a text edit.
        XCTAssertTrue(LaunchTemplates.defaultSpecPrompt.contains("superpowers:writing-plans"))
        XCTAssertTrue(LaunchTemplates.defaultPlanPrompt.contains("superpowers:subagent-driven-development"))
        // Single-line prompts (heredoc friendliness is nice-to-have, not required).
        XCTAssertFalse(LaunchTemplates.defaultSpecPrompt.contains("\n"))
    }

    func testSettingsDefaults() {
        let s = ProjectLaunchSettings(projectId: 1, projectName: "P")
        XCTAssertNil(s.repoPath)
        XCTAssertEqual(s.permissionPreset, .acceptEdits)
        XCTAssertTrue(s.useWorktree)
        XCTAssertEqual(s.prompt(for: .spec), LaunchTemplates.defaultSpecPrompt)
        XCTAssertEqual(s.prompt(for: .plan), LaunchTemplates.defaultPlanPrompt)
        XCTAssertNil(s.prompt(for: .note))
    }
}

extension LaunchTests {
    private func task(_ id: Int64 = 10, _ title: String = "Define rejected-proposal semantics",
                      projectId: Int64 = 3) -> TaskItem {
        TaskItem(id: id, projectId: projectId, title: title, details: "",
                 status: .inProgress, priority: .none, dueDate: nil, sortOrder: 0,
                 createdAt: Date(), updatedAt: Date())
    }
    private func doc(_ kind: DocumentKind, path: String = "/repo/docs/plan.md") -> LinkedDocument {
        LinkedDocument(id: 1, taskId: 10, projectId: nil, path: path, title: "T",
                       createdAt: Date(), kind: kind, state: .approved)
    }
    private func settings(repo: String? = "/repo", preset: PermissionPreset = .acceptEdits,
                          worktree: Bool = true) -> ProjectLaunchSettings {
        ProjectLaunchSettings(projectId: 3, projectName: "Markdown Pro", repoPath: repo,
                              permissionPreset: preset, useWorktree: worktree)
    }

    // MARK: MCP server override (#73)

    func testNoMCPOverrideByDefault() throws {
        let script = try LaunchScriptBuilder.discussionScript(task: task(), settings: settings())
        XCTAssertFalse(script.command.contains("--mcp-config"))
    }

    func testDevLaunchPointsMarkdownproAtTheGivenServer() throws {
        let path = "/Users/me/Applications/MarkdownPro Dev.app/Contents/MacOS/markdownpro-mcp"
        let scripts = [
            try LaunchScriptBuilder.discussionScript(task: task(), settings: settings(), mcpServerPath: path),
            try LaunchScriptBuilder.script(task: task(), document: doc(.plan), settings: settings(), mcpServerPath: path),
        ]
        for script in scripts {
            XCTAssertTrue(script.command.contains("--mcp-config " + LaunchScriptBuilder.mcpConfigArgument(serverPath: path)))
        }
    }

    func testMCPConfigArgumentIsOneShellWordOfValidJSON() throws {
        let path = "/tmp/it's here/markdownpro-mcp"
        let argument = LaunchScriptBuilder.mcpConfigArgument(serverPath: path)
        XCTAssertTrue(argument.hasPrefix("'") && argument.hasSuffix("'"))
        let json = try XCTUnwrap(unquoteSingle(argument).data(using: .utf8))
        let object = try JSONSerialization.jsonObject(with: json) as? [String: [String: [String: String]]]
        XCTAssertEqual(object?["mcpServers"]?["markdownpro"]?["command"], path)
    }

    private func unquoteSingle(_ quoted: String) -> String {
        String(quoted.dropFirst().dropLast()).replacingOccurrences(of: "'\\''", with: "'")
    }

    // MARK: Discussion launch (#44) — any task, no document required

    func testDiscussionScriptNeedsNoDocument() throws {
        var t = task()
        t.details = "The header row overflows when a Launch button appears."
        let script = try LaunchScriptBuilder.discussionScript(task: t, settings: settings())

        XCTAssertEqual(script.purpose, .discussion)
        XCTAssertNil(script.documentPath, "a discussion has no document to point at")
        XCTAssertTrue(script.script.contains("The header row overflows"),
                      "the task's details are what the session is briefed with")
        XCTAssertTrue(script.script.contains(t.title))
        XCTAssertTrue(script.script.contains("cd '/repo'"))
    }

    // Discussion is exploratory: it must never launch straight into an
    // edit-capable mode, whatever the project preset says.
    func testDiscussionAlwaysForcesPlanMode() throws {
        let script = try LaunchScriptBuilder.discussionScript(
            task: task(), settings: settings(preset: .bypassPermissions))
        XCTAssertTrue(script.command.contains("--permission-mode plan"))
        XCTAssertFalse(script.isUnsafe)
    }

    func testDiscussionHonoursWorktreeSetting() throws {
        let isolated = try LaunchScriptBuilder.discussionScript(task: task(), settings: settings(worktree: true))
        XCTAssertEqual(isolated.worktreeSlug, "task-10-define-rejected-proposal-semantics")
        let shared = try LaunchScriptBuilder.discussionScript(task: task(), settings: settings(worktree: false))
        XCTAssertNil(shared.worktreeSlug)
    }

    func testDiscussionNeedsRepoPath() {
        XCTAssertThrowsError(try LaunchScriptBuilder.discussionScript(
            task: task(), settings: settings(repo: nil))) { error in
            XCTAssertEqual(error as? LaunchError, .noRepoPath)
        }
    }

    // A task with no details still launches — the title is the whole brief.
    func testDiscussionWithEmptyDetails() throws {
        let script = try LaunchScriptBuilder.discussionScript(task: task(), settings: settings())
        XCTAssertTrue(script.script.contains("(no description)"))
    }

    // MARK: Round table (#53) — same launch, a different prompt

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

    // #53 B1 — comments left on a plan must reach Claude the same way comments
    // on a brief do, or "Open in Review" on a plan collects feedback nobody reads.
    func testDefaultPlanPromptNamesGetReviewFeedback() {
        XCTAssertTrue(LaunchTemplates.defaultPlanPrompt.contains("get_review_feedback"))
    }

    func testNoRepoPathThrows() {
        XCTAssertThrowsError(try LaunchScriptBuilder.script(
            task: task(), document: doc(.plan), settings: settings(repo: nil))) { error in
            XCTAssertEqual(error as? LaunchError, .noRepoPath)
        }
    }

    func testProposalIsUnlaunchable() {
        XCTAssertThrowsError(try LaunchScriptBuilder.script(
            task: task(), document: doc(.proposal), settings: settings())) { error in
            XCTAssertEqual(error as? LaunchError, .unlaunchableKind(.proposal))
        }
    }

    func testPlaceholderSubstitutionAndDocRelativePath() throws {
        let s = try LaunchScriptBuilder.script(
            task: task(), document: doc(.plan, path: "/repo/docs/plan.md"), settings: settings())
        // {doc} becomes repo-relative; heredoc carries the prompt verbatim.
        XCTAssertTrue(s.script.contains("@docs/plan.md"), s.script)
        XCTAssertTrue(s.script.contains("MarkdownPro task 10 — Define rejected-proposal semantics"))
        XCTAssertTrue(s.script.contains("cd '/repo' || exit 1"))
    }

    func testUnknownPlaceholderPassesThrough() throws {
        var st = settings()
        st.planPrompt = "keep {task_id} drop {not_a_real_placeholder}"
        let s = try LaunchScriptBuilder.script(task: task(), document: doc(.plan), settings: st)
        XCTAssertTrue(s.script.contains("keep 10 drop {not_a_real_placeholder}"))
    }

    func testSpecHonorsWorktreeButForcesPlanMode() throws {
        // Spec launches now isolate in a worktree when enabled, but always run
        // in plan permission-mode (never unsafe).
        let on = try LaunchScriptBuilder.script(
            task: task(), document: doc(.spec), settings: settings(preset: .bypassPermissions, worktree: true))
        XCTAssertTrue(on.command.contains("-w "), "spec launch should open a worktree when enabled")
        XCTAssertNotNil(on.worktreeSlug)
        XCTAssertTrue(on.command.contains("--permission-mode plan"))
        XCTAssertFalse(on.isUnsafe, "planning is always plan-mode, never unsafe")

        let off = try LaunchScriptBuilder.script(
            task: task(), document: doc(.spec), settings: settings(preset: .bypassPermissions, worktree: false))
        XCTAssertFalse(off.command.contains("-w "), "no worktree when disabled")
        XCTAssertNil(off.worktreeSlug)
        XCTAssertTrue(off.command.contains("--permission-mode plan"))
    }

    func testPlanHonorsWorktreeAndPreset() throws {
        let on = try LaunchScriptBuilder.script(
            task: task(), document: doc(.plan), settings: settings(preset: .acceptEdits, worktree: true))
        XCTAssertTrue(on.command.contains("-w 'task-10-define-rejected-proposal-semantics'") ||
                      on.command.contains("-w 'task-10-"), on.command)
        XCTAssertTrue(on.command.contains("--permission-mode acceptEdits"))
        XCTAssertNotNil(on.worktreeSlug)

        let off = try LaunchScriptBuilder.script(
            task: task(), document: doc(.plan), settings: settings(preset: .acceptEdits, worktree: false))
        XCTAssertFalse(off.command.contains("-w "))
        XCTAssertNil(off.worktreeSlug)
    }

    func testUnsafeFlagOnlyForExecuteWithUnsafePreset() throws {
        XCTAssertTrue(try LaunchScriptBuilder.script(
            task: task(), document: doc(.plan), settings: settings(preset: .bypassPermissions)).isUnsafe)
        XCTAssertFalse(try LaunchScriptBuilder.script(
            task: task(), document: doc(.plan), settings: settings(preset: .acceptEdits)).isUnsafe)
    }

    func testInjectionContainment() throws {
        let hostile = "Fix the `rm -rf /` bug; \"drop tables\" $(whoami) '; newline\nhere"
        let s = try LaunchScriptBuilder.script(
            task: task(10, hostile), document: doc(.plan), settings: settings())
        // Prompt is inside a single-quoted heredoc; nothing is shell-interpreted.
        XCTAssertTrue(s.script.contains("<<'MDPRO_PROMPT_EOF'"))
        // The hostile title reaches only the heredoc body, never a shell word.
        XCTAssertTrue(s.script.contains("`rm -rf /`"))
        // repo/slug are single-quoted shell words.
        XCTAssertTrue(s.script.contains("cd '/repo'"))
    }

    func testSlugSanitization() throws {
        let unicode = try LaunchScriptBuilder.script(
            task: task(7, "Café ☕ déjà — vu / ../etc"), document: doc(.plan), settings: settings())
        let slug = unicode.worktreeSlug!
        XCTAssertTrue(slug.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }, slug)
        XCTAssertTrue(slug.hasPrefix("task-7-"))
        XCTAssertFalse(slug.contains(".."))

        let long = try LaunchScriptBuilder.script(
            task: task(7, String(repeating: "ab ", count: 200)), document: doc(.plan), settings: settings())
        XCTAssertLessThanOrEqual(long.worktreeSlug!.count, 48)
    }

    func testPromptContainingDelimiterIsRejected() {
        var st = settings()
        st.planPrompt = "line one\nMDPRO_PROMPT_EOF\nline three"
        XCTAssertThrowsError(try LaunchScriptBuilder.script(
            task: task(), document: doc(.plan), settings: st)) { error in
            XCTAssertEqual(error as? LaunchError, .promptContainsDelimiter)
        }
    }

    func testFakeLauncherRecords() throws {
        let fake = FakeTerminalLauncher()
        let s = try LaunchScriptBuilder.script(task: task(), document: doc(.plan), settings: settings())
        try fake.launch(s)
        XCTAssertEqual(fake.launched.map(\.taskId), [10])
    }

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
}

final class LaunchRepositoryTests: XCTestCase {
    private var tempPath = ""
    private var repo: Repository!
    private var projectId: Int64 = 0
    private var taskId: Int64 = 0

    override func setUpWithError() throws {
        tempPath = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("mdpro-launch-\(UUID().uuidString).sqlite")
        repo = Repository(db: try Database.open(path: tempPath))
        projectId = try repo.createProject(name: "Markdown Pro")
        taskId = try repo.createTask(projectId: projectId, title: "Do the thing", status: .todo)
    }
    override func tearDownWithError() throws {
        repo = nil
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: tempPath + s) }
    }

    func testSettingsDefaultsWhenUnset() throws {
        let s = try repo.projectLaunchSettings(projectId)
        XCTAssertNil(s.repoPath)
        XCTAssertEqual(s.permissionPreset, .acceptEdits)
        XCTAssertTrue(s.useWorktree)
        XCTAssertEqual(s.specPrompt, LaunchTemplates.defaultSpecPrompt)
        XCTAssertEqual(s.projectName, "Markdown Pro")
    }

    func testSettingsRoundTripAndTemplateOverride() throws {
        var s = try repo.projectLaunchSettings(projectId)
        s.repoPath = "/Users/me/repo"
        s.permissionPreset = .bypassPermissions
        s.useWorktree = false
        s.planPrompt = "custom {task_id}"
        try repo.setProjectLaunchSettings(s)

        let reloaded = try repo.projectLaunchSettings(projectId)
        XCTAssertEqual(reloaded.repoPath, "/Users/me/repo")
        XCTAssertEqual(reloaded.permissionPreset, .bypassPermissions)
        XCTAssertFalse(reloaded.useWorktree)
        XCTAssertEqual(reloaded.planPrompt, "custom {task_id}")
        // Spec prompt was left at default → no override row stored.
        XCTAssertEqual(reloaded.specPrompt, LaunchTemplates.defaultSpecPrompt)
        let rows = try repo.db.query(
            "SELECT doc_kind FROM launch_templates WHERE project_id = ?", [.integer(projectId)])
        XCTAssertEqual(rows.map { $0.string("doc_kind") }, ["plan"])
    }

    // The discussion prompt is editable per project like the other two, but
    // has no document kind — it rides in launch_templates under its own key.
    func testDiscussPromptRoundTrips() throws {
        var s = try repo.projectLaunchSettings(projectId)
        XCTAssertEqual(s.discussPrompt, LaunchTemplates.defaultDiscussPrompt)
        s.discussPrompt = "talk about {task_title}"
        try repo.setProjectLaunchSettings(s)

        XCTAssertEqual(try repo.projectLaunchSettings(projectId).discussPrompt, "talk about {task_title}")
        let rows = try repo.db.query(
            "SELECT doc_kind FROM launch_templates WHERE project_id = ?", [.integer(projectId)])
        XCTAssertEqual(rows.map { $0.string("doc_kind") }, ["discuss"])
    }

    func testRoundTablePromptRoundTrips() throws {
        var s = try repo.projectLaunchSettings(projectId)
        s.roundTablePrompt = "custom panel"
        try repo.setProjectLaunchSettings(s)
        XCTAssertEqual(try repo.projectLaunchSettings(projectId).roundTablePrompt, "custom panel")
    }

    func testResettingTemplateDeletesOverrideRow() throws {
        var s = try repo.projectLaunchSettings(projectId)
        s.planPrompt = "custom"
        try repo.setProjectLaunchSettings(s)
        s.planPrompt = LaunchTemplates.defaultPlanPrompt          // reset to default
        try repo.setProjectLaunchSettings(s)
        XCTAssertTrue(try repo.db.query(
            "SELECT 1 FROM launch_templates WHERE project_id = ?", [.integer(projectId)]).isEmpty)
    }

    func testProjectIdsWithRepoPath() throws {
        XCTAssertTrue(try repo.projectIdsWithRepoPath().isEmpty)
        var s = try repo.projectLaunchSettings(projectId)
        s.repoPath = "/Users/me/repo"
        try repo.setProjectLaunchSettings(s)
        XCTAssertEqual(try repo.projectIdsWithRepoPath(), [projectId])
    }

    func testRecordLaunchSetsExecutingAndLogs() throws {
        try repo.recordLaunch(taskId: taskId, purpose: .discussion)
        XCTAssertTrue(try repo.getTask(id: taskId)!.activity
            .contains { $0.message.contains("discussion session") })
        try repo.recordLaunch(taskId: taskId, purpose: .execution)
        XCTAssertEqual(try repo.getTask(id: taskId)?.task.attention, .executing)
        XCTAssertTrue(try repo.getTask(id: taskId)!.activity
            .contains { $0.actor == "user" && $0.kind == "launch" })
    }

    func testLatestLaunchableDocumentAndLaunchKind() throws {
        let specId = try repo.submitForReview(taskId: taskId, path: "/tmp/spec.md", kind: .spec)
        try repo.applyVerdict(.approve, documentId: specId)
        let latest = try repo.latestLaunchableDocument(taskId: taskId)
        XCTAssertEqual(latest?.kind, .spec)
        // TaskItem now exposes launchKind for the button gate.
        XCTAssertEqual(try repo.getTask(id: taskId)?.task.launchKind, .spec)
    }

    func testLaunchTargetIgnoresNewerApprovedProposal() throws {
        // Approve a spec, then approve a NEWER proposal on the same task.
        let specId = try repo.submitForReview(taskId: taskId, path: "/tmp/spec.md", kind: .spec)
        try repo.applyVerdict(.approve, documentId: specId)
        let propId = try repo.submitForReview(taskId: taskId, path: "/tmp/prop.md", kind: .proposal)
        try repo.applyVerdict(.approve, documentId: propId)
        // The button gate (launchKind) and the launch target must agree: both the spec.
        XCTAssertEqual(try repo.getTask(id: taskId)?.task.launchKind, .spec)
        XCTAssertEqual(try repo.latestLaunchableDocument(taskId: taskId)?.kind, .spec)
    }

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

    // The kind-enumerating SQL sites (launch_kind, latestLaunchableDocument,
    // reviewQueue()) share one drift risk with two more sites that decide the
    // same questions in Swift: LaunchScriptBuilder.script's kind guard and
    // ProjectLaunchSettings.prompt(for:). All four must agree on the launchable
    // set, and reviewQueue() must independently agree on the reviewable set.
    // A future DocumentKind that's missed in any one site fails here.
    func testKindEnumeratingSitesAgreeOnLaunchableAndReviewableSets() throws {
        let launchSettings = ProjectLaunchSettings(projectId: projectId, projectName: "Markdown Pro",
                                                    repoPath: "/repo")
        let task = TaskItem(id: taskId, projectId: projectId, title: "Agreement check", details: "",
                            status: .todo, priority: .none, dueDate: nil, sortOrder: 0,
                            createdAt: Date(), updatedAt: Date())
        let launchableKinds: Set<DocumentKind> = [.brief, .spec, .plan]

        for kind in DocumentKind.allCases {
            let document = LinkedDocument(id: 1, taskId: taskId, projectId: nil, path: "/repo/doc.md",
                                          title: "Doc", createdAt: Date(), kind: kind, state: .approved)
            let scriptSucceeds = (try? LaunchScriptBuilder.script(
                task: task, document: document, settings: launchSettings)) != nil
            let hasPrompt = launchSettings.prompt(for: kind) != nil

            XCTAssertEqual(hasPrompt, launchableKinds.contains(kind),
                           "prompt(for:) disagrees with the launchable set for \(kind.rawValue)")
            XCTAssertEqual(scriptSucceeds, launchableKinds.contains(kind),
                           "LaunchScriptBuilder.script disagrees with the launchable set for \(kind.rawValue)")

            let kindTaskId = try repo.createTask(projectId: projectId, title: "queue-\(kind.rawValue)")
            if kind.isReviewable {
                _ = try repo.submitForReview(taskId: kindTaskId, path: "/tmp/\(kind.rawValue).md", kind: kind)
            } else {
                _ = try repo.attachDocument(taskId: kindTaskId, projectId: nil,
                                            path: "/tmp/\(kind.rawValue).md", title: nil, kind: kind)
            }
            let reachedQueue = try repo.reviewQueue().contains { $0.taskId == kindTaskId }
            XCTAssertEqual(reachedQueue, kind.isReviewable,
                           "reviewQueue() disagrees with isReviewable for \(kind.rawValue)")
        }
    }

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
}
