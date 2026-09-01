import Foundation
import SwiftTerm

/// One Claude Code session and the terminal it draws into.
///
/// The view is owned by the session, not by SwiftUI: the child process lives
/// inside it, so a view rebuilt on redraw would kill the process.
@MainActor
final class TerminalSession: Identifiable, ObservableObject {
    let id = UUID()
    let projectId: Int64
    let taskId: Int64?
    let title: String
    /// Shown under the title in the sidebar. The worktree slug for a task
    /// session, the checked-out branch for a bare shell.
    let branch: String
    let view = LocalProcessTerminalView(frame: .zero)

    @Published private(set) var hasExited = false
    /// The child's exit status, or nil when it was killed by a signal — which
    /// SwiftTerm reports the same way as a failed wait.
    @Published private(set) var exitCode: Int32?

    init(projectId: Int64, taskId: Int64? = nil, title: String, branch: String) {
        self.projectId = projectId
        self.taskId = taskId
        self.title = title
        self.branch = branch
        view.processDelegate = self
    }

    /// Starts an interactive login shell. Login, because PATH must be the
    /// user's for `claude` to resolve — the same reason `WarpLauncher` runs its
    /// script inside a Warp shell rather than through `Process`.
    func startShell(in workingDirectory: String) {
        let shell = Self.userShell
        view.startProcess(executable: shell,
                          args: [],
                          environment: Self.environment(sessionID: id),
                          execName: "-" + (shell as NSString).lastPathComponent,
                          currentDirectory: workingDirectory)
    }

    private static var userShell: String {
        ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    }

    /// The app's own environment plus a terminal type and the session id.
    ///
    /// `MARKDOWNPRO_SESSION` is both the correlation key and the gate: a session
    /// started outside the app has no such variable, so the status hook exits
    /// immediately. Inheriting wholesale also carries `MARKDOWNPRO_DB`, which is
    /// correct — a scratch run's sessions must stay on the scratch board.
    static func environment(sessionID: UUID) -> [String] {
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        environment["MARKDOWNPRO_SESSION"] = sessionID.uuidString
        return environment.map { "\($0.key)=\($0.value)" }
    }
}

// `@preconcurrency`, because the protocol predates concurrency annotations and so
// reads as nonisolated. SwiftTerm posts every one of these callbacks on
// `DispatchQueue.main`, so the runtime main-actor check it inserts always holds.
extension TerminalSession: @preconcurrency LocalProcessTerminalViewDelegate {
    func processTerminated(source: TerminalView, exitCode: Int32?) {
        self.exitCode = exitCode
        hasExited = true
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
}
