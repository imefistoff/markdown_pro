import Foundation
import SwiftUI
import Security
import MarkdownProCore

/// Single source of truth for the UI. Wraps the shared Repository and
/// polls SQLite's data_version so writes made by the MCP server
/// (Claude Code) show up in the app within ~1.5 seconds.
@MainActor
final class Store: ObservableObject {
    @Published private(set) var projects: [Project] = []
    @Published private(set) var tasks: [TaskItem] = []
    @Published var errorMessage: String?
    /// Set when another view asks the reader to open a file.
    @Published var pendingReaderURL: URL?
    /// Set when a session is opened from the model — a task launch — and the
    /// sidebar should move to it. Same shape as `pendingReaderURL`.
    @Published var pendingSessionSelection: UUID?
    /// Which modal the app is showing, if any. Set by the File menu and the
    /// sidebar context menu; consumed by ContentView.
    @Published var activeSheet: ActiveSheet?
    @Published private(set) var reviewQueue: [Repository.ReviewQueueItem] = []
    /// A document opened for review explicitly rather than through the queue
    /// (a plan, typically). Rendered and annotatable; never given a verdict.
    @Published var manualReviewDocument: Repository.ReviewQueueItem?
    /// One-shot in-app notification ("Proposal ready: …").
    @Published var toast: String?
    /// Project ids that have a repo path set — gates the Launch button's enabled state.
    @Published private(set) var launchableProjects: Set<Int64> = []
    /// Which of the three fixed databases (Prod/Dev/Test) is active.
    /// Shared with the MCP server via the active-environment pointer file.
    @Published private(set) var activeEnvironment: AppEnvironment = Database.activeEnvironment()

    /// Review-doc ids seen by the last refresh; nil until the first load
    /// so launch never toasts.
    private var knownReviewDocIds: Set<Int64>?

    enum ActiveSheet: Identifiable {
        case export(preselected: Set<Int64>)
        case importBundle(ImportPreview, URL)
        case projectSettings(Int64)
        case launch(LaunchRequest)

        var id: String {
            switch self {
            case .export: return "export"
            case .importBundle(_, let url): return "import:\(url.path)"
            case .projectSettings(let id): return "settings:\(id)"
            case .launch(let req): return "launch:\(req.script.taskId)"
            }
        }
    }

    struct LaunchRequest {
        let script: LaunchScript
        let taskTitle: String
        let projectId: Int64
        let warpAvailable: Bool
        /// The task being launched against. Lets the confirm sheet warn when
        /// the task is already `.executing` (#53), and — for a document-free
        /// launch — recompose the script when the round-table checkbox is
        /// toggled.
        var task: TaskItem?
        /// Present for document-free launches, so the sheet can recompose the
        /// script when the round-table checkbox is toggled.
        var settings: ProjectLaunchSettings?
    }

    private(set) var repo: Repository?
    private var lastDataVersion: Int64 = 0
    private var timer: Timer?

    @Published private(set) var adoptable: [SyncEngine.AdoptableProject] = []
    private var syncEngine: SyncEngine?
    private var syncDebounce: Timer?
    private var isSyncing = false
    private let syncTransportKey = "MarkdownProSyncTransport"   // "github"
    private let ghOwnerKey = "MarkdownProGitHubOwner"
    private let ghRepoKey = "MarkdownProGitHubRepo"
    @Published private(set) var syncTargetLabel: String?

    init() {
        if AppFlavor.current == .dev, !ScratchRun.isActive {
            for line in LegacyDataMove.run() { NSLog("MarkdownPro: %@", line) }
        }
        do {
            let db = try Database.open()
            let repo = Repository(db: db)
            self.repo = repo
            lastDataVersion = db.dataVersion()
            if ScratchRun.isActive || activeEnvironment == .prod, try repo.listProjects(includeArchived: true).isEmpty {
                try seedFirstRun(repo)
            }
            refresh()
        } catch let error as DatabaseError {
            errorMessage = error.description
        } catch {
            errorMessage = "Could not open database: \(error)"
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollForExternalChanges()
            }
        }
        loadSyncEngine()
        syncNow() // launch
        // Sync is synchronous on the main actor (see `syncNow()`), so the quit
        // hook can just call it directly and let the app terminate right after.
        SyncQuitHook.shared = { [weak self] in
            self?.syncNow()
        }
    }

    /// A tiny starter project so the very first launch isn't a blank screen.
    private func seedFirstRun(_ repo: Repository) throws {
        let projectId = try repo.createProject(name: "Getting Started", color: "#5E6AD2")
        try repo.createTask(projectId: projectId,
                            title: "Connect Claude Code via MCP",
                            details: "Register the bundled server: `claude mcp add -s user markdownpro -- /Applications/MarkdownPro.app/Contents/MacOS/markdownpro-mcp` (see the README), then ask Claude to `list_projects`.",
                            status: .todo, priority: .high,
                            labels: ["setup"],
                            subtasks: ["Register the bundled markdownpro-mcp (see the README)",
                                       "Ask Claude to create a task"])
        try repo.createTask(projectId: projectId,
                            title: "Open a markdown folder in the reader",
                            details: "Sidebar → Documents → Add Folder. Try the bundled `docs/samples`.",
                            status: .todo, priority: .medium,
                            labels: ["setup"])
        try repo.createTask(projectId: projectId,
                            title: "Drag this card to Done",
                            status: .inProgress, priority: .low)
    }

    private func pollForExternalChanges() {
        guard let repo else { return }
        let version = repo.db.dataVersion()
        if version != lastDataVersion {
            lastDataVersion = version
            refresh()
            scheduleDebouncedSync()
        }
    }

    func refresh() {
        guard let repo else { return }
        do {
            projects = try repo.listProjects()
            tasks = try repo.listTasks()
            let queue = try repo.reviewQueue()
            if let known = knownReviewDocIds {
                let fresh = queue.filter { !known.contains($0.id) }
                if fresh.count == 1 {
                    toast = "Proposal ready: \(fresh[0].document.title)"
                } else if fresh.count > 1 {
                    toast = "\(fresh.count) proposals ready"
                }
            }
            knownReviewDocIds = Set(queue.map(\.id))
            reviewQueue = queue
            launchableProjects = (try? repo.projectIdsWithRepoPath()) ?? []
        } catch {
            errorMessage = "\(error)"
        }
    }

    /// Switches Prod/Dev/Test: writes the shared pointer file (so the MCP
    /// server follows), reopens the database, and rebuilds all derived
    /// state. No-op if `env` is already active. Never seeds — Dev/Test
    /// stay empty until something writes to them.
    func switchEnvironment(_ env: AppEnvironment) {
        guard !environmentPinned else {
            errorMessage = "Environment switching is disabled while MARKDOWNPRO_DB is set."
            return
        }
        guard env != activeEnvironment else { return }
        do {
            try Database.setActiveEnvironment(env)
        } catch {
            errorMessage = "Could not switch environment: \(error)"
            return
        }
        let newRepo: Repository
        do {
            let db = try Database.open() // re-resolves via the pointer
            newRepo = Repository(db: db)
        } catch {
            // Roll the pointer back so the app and MCP stay on the working DB.
            try? Database.setActiveEnvironment(activeEnvironment)
            if let databaseError = error as? DatabaseError {
                errorMessage = databaseError.description
            } else {
                errorMessage = "Could not open \(env.rawValue) database: \(error)"
            }
            return
        }
        // Commit the switch: drop sync, swap connections, rebuild state.
        syncDebounce?.invalidate()
        syncDebounce = nil
        syncEngine = nil
        syncTargetLabel = nil
        adoptable = []
        repo?.db.close()
        repo = newRepo
        lastDataVersion = newRepo.db.dataVersion()
        activeEnvironment = env
        knownReviewDocIds = nil // don't toast the new environment's queue
        refresh()
        loadSyncEngine() // sync is Prod-only; this no-ops for Dev/Test, which run fully offline
        syncNow()
    }

    /// True when `MARKDOWNPRO_DB` pins the database path, which makes
    /// environment switching a no-op (see `switchEnvironment`) since
    /// `Database.open()` always re-resolves to the same pinned file.
    var environmentPinned: Bool {
        !(ProcessInfo.processInfo.environment["MARKDOWNPRO_DB"] ?? "").isEmpty
    }

    func tasks(projectId: Int64) -> [TaskItem] {
        tasks.filter { $0.projectId == projectId }
    }

    private func perform(_ body: (Repository) throws -> Void) {
        guard let repo else { return }
        do {
            try body(repo)
            refresh()
            scheduleDebouncedSync()
        } catch {
            errorMessage = "\(error)"
        }
    }

    // MARK: - Sync

    private func loadSyncEngine() {
        // Sync is Prod-only: Dev/Test are offline scratch environments, so no
        // engine may be constructed (and no target label shown) outside Prod,
        // even though the transport config itself is app-global.
        // A scratch run (MARKDOWNPRO_DB) must never reach the network or the
        // Keychain: activeEnvironment reads the shared pointer file and still
        // says "prod" under the override, so without this guard a UI test would
        // build a sync engine against the real repo — and prompt for the
        // Keychain password on every launch.
        guard !ScratchRun.isActive, activeEnvironment == .prod else {
            syncEngine = nil
            syncTargetLabel = nil
            adoptable = []
            return
        }
        guard let repo,
              ScratchRun.defaults.string(forKey: syncTransportKey) == "github",
              let owner = ScratchRun.defaults.string(forKey: ghOwnerKey),
              let name = ScratchRun.defaults.string(forKey: ghRepoKey),
              let token = KeychainTokenStore.load() else { syncEngine = nil; return }
        do {
            let deviceId = try repo.syncState().deviceId
            syncTargetLabel = "GitHub: \(owner)/\(name)"
            syncEngine = SyncEngine(repo: repo, transport:
                GitHubTransport(owner: owner, repo: name, token: token, deviceId: deviceId))
        } catch {
            errorMessage = "Could not start sync: \(error)"
        }
    }

    /// Verifies access, stores the token in the Keychain, switches the target to
    /// GitHub, and syncs. Returns nil on success or a user-facing error message.
    @discardableResult
    func connectGitHub(owner: String, repo: String, token: String) -> String? {
        guard AppFlavor.current == .release else { return "Sync runs only in the release app." }
        guard let store = self.repo else { return "No database" }
        do {
            let deviceId = try store.syncState().deviceId
            let probe = GitHubTransport(owner: owner, repo: repo, token: token, deviceId: deviceId)
            guard try probe.verifyAccess() else { return "Repo \(owner)/\(repo) not found or no access." }
        } catch {
            return "Could not verify: \(error)"
        }
        guard KeychainTokenStore.save(token) == errSecSuccess else {
            return "Could not store the token in the Keychain."
        }
        let switching = ScratchRun.defaults.string(forKey: syncTransportKey) != "github"
            || ScratchRun.defaults.string(forKey: ghOwnerKey) != owner
            || ScratchRun.defaults.string(forKey: ghRepoKey) != repo
        ScratchRun.defaults.set("github", forKey: syncTransportKey)
        ScratchRun.defaults.set(owner, forKey: ghOwnerKey)
        ScratchRun.defaults.set(repo, forKey: ghRepoKey)
        if switching { perform { try $0.resetSyncCursors() } }
        loadSyncEngine()
        syncNow()
        refreshAdoptable()
        return nil
    }

    func disconnectSync() {
        KeychainTokenStore.delete()
        ScratchRun.defaults.removeObject(forKey: syncTransportKey)
        ScratchRun.defaults.removeObject(forKey: ghOwnerKey)
        ScratchRun.defaults.removeObject(forKey: ghRepoKey)
        syncEngine = nil
        syncTargetLabel = nil
        adoptable = []
    }

    func setProjectSynced(id: Int64, synced: Bool) {
        perform { try $0.setProjectSynced(id: id, synced: synced) }
        syncNow()
    }

    func adopt(_ project: SyncEngine.AdoptableProject) {
        perform { try $0.adoptProject(remoteUUID: project.uuid, name: project.name) }
        syncNow()
        refreshAdoptable()
    }

    /// Snapshot of the last-known adoption catalog. Only recomputed by
    /// `refreshAdoptable()`; see the `adoptable` published property for the
    /// live value views should bind to.
    func availableToAdopt() -> [SyncEngine.AdoptableProject] {
        adoptable
    }

    /// Recomputes the adoption catalog (a full transport read — expensive over GitHub).
    /// Call only when the sync settings UI is visible or right after a connect/adopt.
    func refreshAdoptable() {
        adoptable = (try? syncEngine?.availableToAdopt()) ?? []
    }

    /// Runs a sync synchronously on the main actor. Store is @MainActor and the
    /// Repository/SQLite connection is single-threaded, so this is the only
    /// safe way to drive the engine without racing user edits or the poll timer.
    func syncNow() {
        guard let syncEngine, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            try syncEngine.sync()
        } catch {
            errorMessage = "Sync failed: \(error)"
        }
        refresh()
    }

    private func scheduleDebouncedSync() {
        guard syncEngine != nil else { return }
        syncDebounce?.invalidate()
        syncDebounce = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.syncNow() }
        }
    }

    // MARK: - Projects

    func createProject(name: String, color: String) {
        perform { try $0.createProject(name: name, color: color) }
    }

    func renameProject(id: Int64, name: String) {
        perform { try $0.renameProject(id: id, name: name) }
    }

    func deleteProject(id: Int64) {
        perform { try $0.deleteProject(id: id) }
    }

    // MARK: - Tasks

    func createTask(projectId: Int64, title: String, details: String,
                    status: TaskStatus, priority: TaskPriority, dueDate: Date?,
                    labels: [String] = []) {
        perform {
            try $0.createTask(projectId: projectId, title: title, details: details,
                              status: status, priority: priority,
                              dueDate: dueDate.map(DateCoding.encodeDay), labels: labels)
        }
    }

    func updateTask(id: Int64, changes: Repository.TaskChanges) {
        perform { try $0.updateTask(id: id, changes: changes) }
    }

    func moveTask(id: Int64, to status: TaskStatus) {
        perform { try $0.moveTask(id: id, to: status) }
    }

    func deleteTask(id: Int64) {
        perform { try $0.deleteTask(id: id) }
    }

    func taskDetail(id: Int64) -> TaskDetail? {
        guard let repo else { return nil }
        return try? repo.getTask(id: id)
    }

    // MARK: - Subtasks / labels / notes / documents

    func addSubtask(taskId: Int64, title: String) {
        perform { try $0.addSubtask(taskId: taskId, title: title) }
    }

    func setSubtaskDone(id: Int64, done: Bool) {
        perform { try $0.setSubtaskDone(id: id, done: done) }
    }

    func deleteSubtask(id: Int64) {
        perform { try $0.deleteSubtask(id: id) }
    }

    func addLabel(taskId: Int64, name: String, color: String? = nil) {
        perform { try $0.addLabel(taskId: taskId, name: name, color: color) }
    }

    func removeLabel(taskId: Int64, labelId: Int64) {
        perform { try $0.removeLabel(taskId: taskId, labelId: labelId) }
    }

    func allLabels() -> [MarkdownProCore.Label] {
        guard let repo else { return [] }
        return (try? repo.listLabels()) ?? []
    }

    func addNote(taskId: Int64, message: String) {
        perform { try $0.logActivity(taskId: taskId, actor: "user", kind: "note", message: message) }
    }

    func attachDocument(taskId: Int64?, projectId: Int64?, path: String) {
        perform { try $0.attachDocument(taskId: taskId, projectId: projectId, path: path, title: nil) }
    }

    func removeDocument(id: Int64) {
        perform { try $0.removeDocument(id: id) }
    }

    // MARK: - Review

    func annotations(documentId: Int64) -> [MarkdownProCore.Annotation] {
        guard let repo else { return [] }
        return (try? repo.annotations(documentId: documentId)) ?? []
    }

    func roundChanges(documentId: Int64) -> LineDiff.Changes {
        guard let repo else { return .none }
        return (try? repo.roundChanges(documentId: documentId)) ?? .none
    }

    func addAnnotation(documentId: Int64, quote: String, prefix: String, suffix: String, comment: String) {
        perform { try $0.addAnnotation(documentId: documentId, quote: quote, prefix: prefix,
                                       suffix: suffix, comment: comment, author: "user") }
    }

    func deleteAnnotation(id: Int64) {
        perform { try $0.deleteAnnotation(id: id) }
    }

    func updateAnnotation(id: Int64, comment: String) {
        perform { try $0.updateAnnotation(id: id, comment: comment) }
    }

    func applyVerdict(_ verdict: Repository.ReviewVerdict, documentId: Int64) {
        perform { try $0.applyVerdict(verdict, documentId: documentId, actor: "user") }
    }

    // MARK: - Launch

    func projectLaunchSettings(_ projectId: Int64) -> ProjectLaunchSettings? {
        guard let repo else { return nil }
        return try? repo.projectLaunchSettings(projectId)
    }

    func saveProjectLaunchSettings(_ settings: ProjectLaunchSettings) {
        perform { try $0.setProjectLaunchSettings(settings) }
    }

    /// Compose the script for a ready-to-execute task and present the confirm sheet.
    func beginLaunch(task: TaskItem) {
        guard let repo else { return }
        do {
            let settings = try repo.projectLaunchSettings(task.projectId)
            guard let document = try repo.latestLaunchableDocument(taskId: task.id) else {
                errorMessage = "No launchable document for this task."
                return
            }
            let script = try LaunchScriptBuilder.script(task: task, document: document, settings: settings,
                                                      mcpServerPath: launchMCPServerPath)
            activeSheet = .launch(LaunchRequest(script: script, taskTitle: task.title,
                                                projectId: task.projectId,
                                                warpAvailable: WarpLauncher.isAvailable, task: task))
        } catch {
            errorMessage = "\(error)"
        }
    }

    /// Compose a document-free session on the task itself — available for any
    /// task, whatever its status or attention. Plan mode, so it opens as a
    /// conversation rather than an execution.
    func beginDiscussion(task: TaskItem) {
        guard let repo else { return }
        do {
            let settings = try repo.projectLaunchSettings(task.projectId)
            let script = try LaunchScriptBuilder.discussionScript(task: task, settings: settings,
                                                                mcpServerPath: launchMCPServerPath)
            activeSheet = .launch(LaunchRequest(script: script, taskTitle: task.title,
                                                projectId: task.projectId,
                                                warpAvailable: WarpLauncher.isAvailable,
                                                task: task, settings: settings))
        } catch {
            errorMessage = "\(error)"
        }
    }

    /// The session script for the other session kind, so the confirm sheet can
    /// show what will actually run. A query — it presents nothing and stores
    /// nothing. Nil when the request carries no task (a document launch).
    func discussionScript(for request: LaunchRequest, roundTable: Bool) -> LaunchScript? {
        guard let task = request.task, let settings = request.settings else { return nil }
        return try? LaunchScriptBuilder.discussionScript(
            task: task, settings: settings, sessionKind: roundTable ? .roundTable : .discuss,
            mcpServerPath: launchMCPServerPath)
    }

    /// The dev app's own bundled server, so its launches reach the dev board.
    /// Nil for release, whose sessions use the registered `markdownpro`.
    private var launchMCPServerPath: String? {
        guard AppFlavor.current == .dev else { return nil }
        return Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/markdownpro-mcp").path
    }

    /// Run the composed script in a new tab, select it, and record the launch
    /// (attention → executing). `script` is what the confirm sheet shows, which
    /// differs from `request.script` once the round-table checkbox is toggled.
    func confirmLaunch(_ request: LaunchRequest, script: LaunchScript, in registry: SessionRegistry) {
        guard let repo else { return }
        do {
            let session = try registry.open(script: script,
                                            title: request.taskTitle,
                                            projectId: request.projectId)
            try repo.recordLaunch(taskId: script.taskId, purpose: script.purpose)
            activeSheet = nil
            // Launching is the moment the tab matters most; leaving the user on
            // the board hides the thing they just started.
            pendingSessionSelection = session.id
            refresh()
        } catch {
            errorMessage = "Launch failed: \(error)"
        }
    }

    /// The escape hatch: a session that must outlive the app, since in-app
    /// sessions die with it.
    func launchInWarp(_ script: LaunchScript) {
        guard let repo else { return }
        do {
            try WarpLauncher().launch(script)
            try repo.recordLaunch(taskId: script.taskId, purpose: script.purpose)
            activeSheet = nil
            refresh()
        } catch {
            errorMessage = "Launch failed: \(error)"
        }
    }

    func clearAttention(taskId: Int64) {
        perform { try $0.setAttention(taskId: taskId, attention: nil, actor: "user") }
    }

    /// Recover a task stuck in `executing` (its Claude session died): clear the
    /// flag back to `ready_to_execute` so it can be launched again manually.
    func cancelExecution(taskId: Int64) {
        perform { try $0.setAttention(taskId: taskId, attention: .readyToExecute, actor: "user") }
    }

    // MARK: - Stats

    func completionsByDay(days: Int = 14) -> [Repository.DayCount] {
        guard let repo else { return [] }
        return (try? repo.completionsByDay(days: days)) ?? []
    }

    /// Ask the reader tab to show a file.
    func openInReader(path: String) {
        pendingReaderURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    func openInReview(documentId: Int64) {
        guard let repo else { return }
        manualReviewDocument = try? repo.reviewItem(documentId: documentId)
    }

    // MARK: - Export / import

    /// The export picker lists archived projects too (unchecked by default),
    /// so `projects` — which hides them — is not enough.
    func allProjectsIncludingArchived() -> [Project] {
        guard let repo else { return [] }
        return (try? repo.listProjects(includeArchived: true)) ?? []
    }

    func exportProjects(ids: [Int64], to url: URL) {
        guard let repo else { return }
        do {
            let data = try ProjectExporter.export(projectIds: ids, repo: repo)
            try data.write(to: url)
        } catch {
            errorMessage = "Export failed: \(error)"
        }
    }

    /// Reads and validates a bundle, then opens the import sheet. Writes nothing.
    func beginImport(from url: URL) {
        do {
            let data = try Data(contentsOf: url)
            let preview = try ProjectImporter.preview(data)
            guard !preview.projects.isEmpty else {
                errorMessage = "That export contains no projects."
                return
            }
            activeSheet = .importBundle(preview, url)
        } catch {
            errorMessage = "Could not read that export: \(error)"
        }
    }

    func finishImport(url: URL, selecting indices: [Int]) {
        guard let repo else { return }
        do {
            let data = try Data(contentsOf: url)
            try ProjectImporter.import(data, selecting: indices, repo: repo)
            refresh()
        } catch {
            errorMessage = "Import failed: \(error)"
        }
    }
}
