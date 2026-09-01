import Foundation
import MarkdownProCore

/// Every live session, in creation order.
///
/// Sessions die with the app by design, so this is the whole store — nothing is
/// persisted and nothing is recovered on launch.
@MainActor
final class SessionRegistry: ObservableObject {
    @Published private(set) var sessions: [TerminalSession] = []

    func sessions(inProject projectId: Int64) -> [TerminalSession] {
        sessions.filter { $0.projectId == projectId }
    }

    func session(id: UUID) -> TerminalSession? {
        sessions.first { $0.id == id }
    }

    var hasRunningSessions: Bool {
        sessions.contains { !$0.hasExited }
    }

    @discardableResult
    func openShell(projectId: Int64, repoPath: String, branch: String) -> TerminalSession {
        let session = TerminalSession(projectId: projectId, title: "shell", branch: branch)
        session.startShell(in: repoPath)
        sessions.append(session)
        return session
    }

    /// Dropping the session does not end its process: the master PTY stays open
    /// and the child survives indefinitely (measured in Task 2). `terminate()`
    /// closes the descriptor and signals the child, so it must run before the
    /// session is removed — otherwise every closed tab leaks a shell.
    func close(_ session: TerminalSession) {
        session.view.terminate()
        sessions.removeAll { $0.id == session.id }
    }
}
