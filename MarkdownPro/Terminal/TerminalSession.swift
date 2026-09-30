import Foundation
import SwiftTerm
import MarkdownProCore

/// How a child process ended.
enum SessionTermination: Equatable {
    case exit(Int32)
    case signal(Int32)
    /// Gone, but its status could not be read.
    case unknown
}

extension SessionTermination {
    /// SwiftTerm hands over the whole `wait(2)` status word rather than an exit
    /// code — measured: a shell that exits 3 arrives here as 768 — and nil when
    /// it could not wait for the child at all.
    init(waitStatus: Int32?) {
        guard let status = waitStatus else { self = .unknown; return }
        switch status & 0o177 {
        case 0: self = .exit((status >> 8) & 0xff)
        // 0o177 marks a stopped child, which has not ended at all.
        case 0o177: self = .unknown
        case let signal: self = .signal(signal)
        }
    }
}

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
    /// When the session was created. The status dot reads it to tell "nothing
    /// has reported yet" from "nothing is ever going to report".
    let startedAt = Date()
    let view = LocalProcessTerminalView(frame: .zero)

    @Published private(set) var hasExited = false
    /// How the child ended. Nil while it is still running.
    @Published private(set) var termination: SessionTermination?
    /// The on-disk launch script this session is reading, if any. Set only by
    /// `startScript(_:in:)` — a plain shell session never writes one.
    private(set) var scriptURL: URL?

    private var didStart = false
    /// Watches the child for exit.
    ///
    /// SwiftTerm's own notification is not enough: measured, an interactive
    /// shell that exits by itself reaches EOF on the pty before its process
    /// source fires, and that path cancels the source without telling the
    /// delegate (the call is commented out in `LocalProcess.childProcessRead`).
    /// A tab whose shell had ended would look exactly like a live one.
    private var exitMonitor: DispatchSourceProcess?

    init(projectId: Int64, taskId: Int64? = nil, title: String, branch: String) {
        self.projectId = projectId
        self.taskId = taskId
        self.title = title
        self.branch = branch
        view.processDelegate = self
    }

    /// The single meaning of "running" this app uses, for both the quit and the
    /// tab-close confirmations: the child process is alive.
    ///
    /// Deliberately not the hook-reported status. The hook is optional, so
    /// reading confirmations off it silently switches them all off on a machine
    /// where it is not installed — and what a confirmation protects, an agent
    /// with work in flight, dies either way.
    var isRunning: Bool { !hasExited }

    /// Starts an interactive login shell. Login, because PATH must be the
    /// user's for `claude` to resolve — the same reason `WarpLauncher` runs its
    /// script inside a Warp shell rather than through `Process`.
    func startShell(in workingDirectory: String) {
        guard claimStart() else { return }
        let shell = Self.userShell
        view.startProcess(executable: shell,
                          args: [],
                          environment: Self.environment(sessionID: id),
                          execName: "-" + (shell as NSString).lastPathComponent,
                          currentDirectory: workingDirectory)
        monitorExit()
    }

    /// Runs a composed launch script in a login shell.
    ///
    /// The script is written to disk rather than passed with `-c` because it
    /// contains a heredoc; `LaunchScriptBuilder` already guarantees the prompt
    /// cannot break heredoc containment.
    ///
    /// Interactive (`-i`), not just login (`-l`): measured directly rather than
    /// assumed. `zsh -l <script>` is a *non-interactive* login shell — it reads
    /// `/etc/zprofile` and `~/.zprofile` but not `~/.zshrc` — and on this
    /// machine `claude` is on PATH only via `~/.zshrc`
    /// (`zsh -l -c 'command -v claude'` prints nothing; `zsh -i -l -c 'command
    /// -v claude'` prints the path). An interactive shell won't run a script
    /// path as a positional argument, so it goes to `sh` via `-c` instead.
    func startScript(_ script: String, in workingDirectory: String) throws {
        guard claimStart() else { return }
        try FileManager.default.createDirectory(at: Self.launchDirectory, withIntermediateDirectories: true)

        let file = Self.launchDirectory.appendingPathComponent("session-\(id.uuidString).sh")
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        scriptURL = file

        let shell = Self.userShell
        view.startProcess(executable: shell,
                          args: ["-i", "-l", "-c", "sh " + LaunchScriptBuilder.shellQuoted(file.path)],
                          environment: Self.environment(sessionID: id),
                          execName: "-" + (shell as NSString).lastPathComponent,
                          currentDirectory: workingDirectory)
        monitorExit()
    }

    /// True the first time only. A session spawns once: a second call — a
    /// double-clicked `+`, a retried launch — would leave the first child
    /// running with nothing holding its pty.
    private func claimStart() -> Bool {
        guard !didStart else { return false }
        didStart = true
        return true
    }

    private func monitorExit() {
        let pid = view.process?.shellPid ?? 0
        guard pid > 0 else { return }
        let monitor = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        // `weak self`: the session owns the monitor, and the monitor's handler
        // would otherwise own the session right back.
        monitor.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                var status: Int32 = 0
                let reaped = waitpid(pid, &status, WNOHANG)
                self?.recordExit(reaped == pid ? SessionTermination(waitStatus: status) : .unknown)
            }
        }
        monitor.resume()
        exitMonitor = monitor
    }

    /// First writer wins: this monitor and SwiftTerm's delegate callback race
    /// for the same child, and only whichever `waitpid`s first has the status.
    private func recordExit(_ status: SessionTermination) {
        guard !hasExited else { return }
        termination = status
        hasExited = true
    }

    /// Ends the child process and reaps it.
    ///
    /// SwiftTerm's own `terminate()` is not enough, measured both ways on this
    /// branch. It sends SIGTERM, which an interactive zsh ignores by design,
    /// and its `DispatchIO.close()` leaves the pty master open while a read is
    /// outstanding — so no SIGHUP follows either, and a closed bare shell was
    /// found still running five seconds later with its `claude` child alive
    /// under it. SIGHUP is the signal closing a terminal window sends, and a
    /// shell forwards it to its jobs; with it, both went.
    func terminate() {
        exitMonitor?.cancel()
        exitMonitor = nil

        // Once `hasExited` is true, `exitMonitor` (or SwiftTerm's own delegate
        // callback) has already reaped this session's child, so its pid has
        // gone back to the OS's pool. The machine can and does recycle pids
        // within a session's lifetime, so a pid we still remember may now
        // name an unrelated process the user owns, or a live child of a
        // different, newer session. There is nothing of ours left to signal
        // at that pid, and signalling it anyway risks reaching whoever holds
        // it now — up to and including `reap()`'s SIGKILL after the grace
        // period. That also rules out SwiftTerm's `view.terminate()`: it
        // sends the same pid its own SIGTERM and never clears `shellPid`
        // afterward (`LocalProcess.swift`), and its `io?.close()` — still
        // wanted here to release the pty descriptor — is not reachable
        // without it through SwiftTerm's public API. Skipping it leaks that
        // one descriptor on an already-dead tab, which is the safer side of
        // this trade against a live signal hitting a stranger's process.
        guard !hasExited else { return }

        let pid = view.process?.shellPid ?? 0
        view.terminate()
        guard pid > 0 else { return }
        kill(pid, SIGHUP)
        Self.reap(pid)
    }

    /// Waits for `pid` off the main actor, because `waitpid` blocks and the
    /// child has only just been signalled.
    ///
    /// Something has to: SwiftTerm's only `waitpid` sits in the callback its
    /// `terminate()` cancels on the way out, so every closed tab would
    /// otherwise leave a `<defunct>` entry for the life of the app. SIGKILL
    /// after the grace period bounds a child that will not hang up.
    private nonisolated static func reap(_ pid: pid_t) {
        DispatchQueue.global(qos: .utility).async {
            var status: Int32 = 0
            let deadline = Date().addingTimeInterval(hangupGrace)
            while Date() < deadline {
                let reaped = waitpid(pid, &status, WNOHANG)
                if reaped == pid { return }
                if reaped < 0 && errno != EINTR { return }
                usleep(50_000)
            }
            kill(pid, SIGKILL)
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        }
    }

    private static let hangupGrace: TimeInterval = 3

    /// Deletes this session's on-disk launch script, if it wrote one. Safe to
    /// call once the PTY is torn down — `SessionRegistry.close(_:)` does so
    /// right after `terminate()`, once the shell can no longer read it.
    func deleteScript() {
        guard let scriptURL else { return }
        try? FileManager.default.removeItem(at: scriptURL)
    }

    private static var userShell: String {
        ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    }

    static var launchDirectory: URL {
        AppFlavor.supportDirectory()
            .appendingPathComponent("launch", isDirectory: true)
    }

    /// Deletes leftover `session-*.sh` scripts from sessions that never closed
    /// cleanly — the app quit or crashed, so `deleteScript()` never ran. Every
    /// session dies with the app (see `SessionRegistry`), so any such file at
    /// launch names a process that no longer exists.
    ///
    /// Matches the `session-` prefix only: `WarpLauncher` writes
    /// `markdownpro-task-<id>.sh` into this same directory for sessions that
    /// deliberately outlive the app, and those must survive this sweep.
    static func sweepLeftoverScripts() {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(at: launchDirectory,
                                                                  includingPropertiesForKeys: nil) else { return }
        for url in entries where url.lastPathComponent.hasPrefix("session-") && url.pathExtension == "sh" {
            try? fileManager.removeItem(at: url)
        }
    }

    /// The app's own environment plus a terminal type and the session id.
    ///
    /// `MARKDOWNPRO_SESSION` is both the correlation key and the gate: a session
    /// started outside the app has no such variable, so the status hook exits
    /// immediately. Inheriting wholesale also carries `MARKDOWNPRO_DB`, which is
    /// correct — a scratch run's sessions must stay on the scratch board.
    /// `MARKDOWNPRO_SUPPORT_DIR` points the hook scripts at this app's folder:
    /// they write status and read the board under it, so a terminal belongs to
    /// the app that opened it.
    static func environment(sessionID: UUID) -> [String] {
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        environment["MARKDOWNPRO_SESSION"] = sessionID.uuidString
        environment["MARKDOWNPRO_SUPPORT_DIR"] = AppFlavor.supportDirectory().path
        return environment.map { "\($0.key)=\($0.value)" }
    }
}

// `@preconcurrency`, because the protocol predates concurrency annotations and so
// reads as nonisolated. SwiftTerm posts every one of these callbacks on
// `DispatchQueue.main`, so the runtime main-actor check it inserts always holds.
extension TerminalSession: @preconcurrency LocalProcessTerminalViewDelegate {
    func processTerminated(source: TerminalView, exitCode: Int32?) {
        recordExit(SessionTermination(waitStatus: exitCode))
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
}
