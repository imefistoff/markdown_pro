import Foundation
import MarkdownProCore

/// Every live session, in creation order.
///
/// Sessions die with the app by design, so this is the whole store — nothing is
/// persisted and nothing is recovered on launch.
@MainActor
final class SessionRegistry: ObservableObject {
    @Published private(set) var sessions: [TerminalSession] = []

    /// Set by the app to `SessionStatusWatcher.forget`. The registry only
    /// announces a close; it does not hold a reference to the watcher, so the
    /// two stay independent of each other.
    var onClose: ((UUID) -> Void)?

    /// Sweeps launch scripts left behind by a prior run that ended without
    /// going through `close(_:)` — quit or crash.
    init() {
        TerminalSession.sweepLeftoverScripts()
    }

    func sessions(inProject projectId: Int64) -> [TerminalSession] {
        sessions.filter { $0.projectId == projectId }
    }

    func session(id: UUID) -> TerminalSession? {
        sessions.first { $0.id == id }
    }

    var hasRunningSessions: Bool {
        sessions.contains { $0.isRunning }
    }

    /// Named on the quit and environment-switch confirmations, so it has to
    /// agree with `hasRunningSessions` — see `TerminalSession.isRunning` for
    /// what "running" means here.
    var runningCount: Int {
        sessions.filter { $0.isRunning }.count
    }

    @discardableResult
    func openShell(projectId: Int64, repoPath: String, branch: String) -> TerminalSession {
        let session = TerminalSession(projectId: projectId, title: "shell", branch: branch)
        session.startShell(in: repoPath)
        sessions.append(session)
        return session
    }

    /// `LaunchScript` carries no project id (it is a `Core` type, and `Core`
    /// must not change to add one), so the caller passes it in — both call
    /// sites already hold the `TaskItem` it comes from.
    @discardableResult
    func open(script: LaunchScript,
              title: String,
              projectId: Int64) throws -> TerminalSession {
        let session = TerminalSession(projectId: projectId,
                                      taskId: script.taskId,
                                      title: "#\(script.taskId) \(title)",
                                      branch: script.worktreeSlug ?? "")
        try session.startScript(script.script, in: script.repoPath)
        sessions.append(session)
        return session
    }

    /// Dropping the session does not end its process: the master PTY stays open
    /// and the child survives indefinitely (measured in Task 2). Ending it is
    /// `TerminalSession.terminate()`'s job, and it must run before the session
    /// is removed — otherwise every closed tab leaks a shell.
    func close(_ session: TerminalSession) {
        session.terminate()
        session.deleteScript()
        sessions.removeAll { $0.id == session.id }
        onClose?(session.id)
    }

    /// Ends every session, for the boundaries none of them may cross: today,
    /// switching environment. Sessions are keyed by project id alone, and each
    /// environment numbers its projects from 1, so a survivor would attach
    /// itself to an unrelated project's row.
    func closeAll() {
        for session in sessions { close(session) }
    }
}
