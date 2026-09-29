import SwiftUI
import MarkdownProCore

/// The detail pane for a project's terminals: a strip of tabs over one live
/// pane. Every session stays mounted, so switching tabs never restarts a
/// process — `ZStack` with opacity rather than a `switch`.
struct SessionTabsView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var registry: SessionRegistry
    let project: Project
    /// Which tab is focused. Bound to the sidebar so selecting a session row
    /// focuses its tab.
    @Binding var focused: UUID?
    /// A close request on a running session, held until the user answers the
    /// confirmation dialog below.
    @State private var pendingClose: TerminalSession?
    /// Set while `openBareShell()` waits on `git`. Without it a second click
    /// lands before the first shell exists, and opens a second one.
    @State private var isOpeningShell = false

    private var sessions: [TerminalSession] { registry.sessions(inProject: project.id) }
    private var repoPath: String? {
        let path = store.projectLaunchSettings(project.id)?.repoPath
        return (path?.isEmpty == false) ? path : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            tabStrip
            Divider()
            content
        }
        .onAppear(perform: reconcileFocus)
        .onChange(of: sessions.count) { _, _ in reconcileFocus() }
        .confirmationDialog("Closing stops this session's process.",
                             isPresented: Binding(get: { pendingClose != nil },
                                                  set: { if !$0 { pendingClose = nil } }),
                             presenting: pendingClose) { session in
            Button("Close and stop it", role: .destructive) {
                registry.close(session)
                pendingClose = nil
            }
            Button("Keep it open", role: .cancel) { pendingClose = nil }
        }
    }

    private var tabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(sessions) { session in
                    SessionTabButton(session: session,
                                      isFocused: session.id == focused,
                                      onSelect: { focused = session.id },
                                      onClose: { requestClose(session) })
                }
                Button(action: openBareShell) {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .disabled(repoPath == nil)
                .help(repoPath == nil ? "Set a repository path in Project Settings" : "New shell")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        }
    }

    @ViewBuilder
    private var content: some View {
        if sessions.isEmpty {
            emptyState
        } else {
            ZStack {
                ForEach(sessions) { session in
                    SessionPane(session: session)
                        .opacity(session.id == focused ? 1 : 0)
                        .allowsHitTesting(session.id == focused)
                }
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            SwiftUI.Label("No sessions", systemImage: "terminal")
        } description: {
            Text(repoPath == nil
                 ? "Set a repository path in Project Settings to open a terminal here."
                 : "Nothing is running for \(project.name) yet.")
        } actions: {
            if repoPath != nil {
                Button("New session", action: openBareShell)
            }
        }
    }

    /// Opens a bare shell in the project's repo. Shared by the `+` tab button
    /// and the empty-state action so branch resolution lives in one place.
    ///
    /// Branch resolution (`currentBranch`) runs off the main thread, so the
    /// session isn't created until it resolves — that keeps the branch label
    /// correct without ever showing a session with an empty one.
    private func openBareShell() {
        guard let repoPath, !isOpeningShell else { return }
        isOpeningShell = true
        Task {
            defer { isOpeningShell = false }
            let branch = await Self.currentBranch(atRepoPath: repoPath)
            // The project can be deleted while `git` runs. A session opened for
            // a row that no longer exists would be unreachable and uncloseable,
            // and would still hold the quit confirmation open forever.
            guard store.projects.contains(where: { $0.id == project.id }) else { return }
            focused = registry.openShell(projectId: project.id, repoPath: repoPath, branch: branch).id
        }
    }

    /// `""` on any failure: not a repository, `git` missing, or a detached
    /// HEAD — which `rev-parse --abbrev-ref` reports as the literal string
    /// "HEAD" rather than a branch name.
    ///
    /// `nonisolated` and `async` so the subprocess runs off the main thread —
    /// `SessionTabsView` is inferred `@MainActor` from `View`, and `Process.run()`
    /// plus the synchronous `waitUntilExit()` below would otherwise block the UI
    /// on anything slower than instant: a stuck `.git/index.lock`, or a repo on a
    /// hung network mount.
    private nonisolated static func currentBranch(atRepoPath repoPath: String) async -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "-C", repoPath, "rev-parse", "--abbrev-ref", "HEAD"]
        let output = Pipe()
        process.standardOutput = output
        // Discarded rather than drained: `rev-parse` errors are one short line,
        // but an unread stderr pipe is a latent hang if that ever changes.
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return ""
        }
        // Read to EOF before waiting: the child's stdout pipe has a bounded
        // buffer, and waiting first can deadlock if it fills before anyone
        // drains it. Not a risk here — a branch name is one short line — but
        // this is the order that stays safe regardless.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let branch = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !branch.isEmpty, branch != "HEAD"
        else { return "" }
        return branch
    }

    /// Closing a tab kills its shell outright, so a session whose process is
    /// still alive asks first; one that has already ended closes immediately.
    private func requestClose(_ session: TerminalSession) {
        if session.isRunning {
            pendingClose = session
        } else {
            registry.close(session)
        }
    }

    /// Keeps the focus valid: a closed tab, or a switch to another project,
    /// hands focus to whatever is in front of the user now.
    private func reconcileFocus() {
        guard focused == nil || !sessions.contains(where: { $0.id == focused }) else { return }
        focused = sessions.first?.id
    }
}

/// One session's terminal, plus the band that marks a process that has ended.
///
/// `@ObservedObject` because the registry's array does not change when a child
/// exits — only the session does, so a plain `let` would never redraw.
private struct SessionPane: View {
    @ObservedObject var session: TerminalSession

    var body: some View {
        TerminalPane(session: session)
            .overlay(alignment: .top) {
                if session.hasExited { endedBand }
            }
    }

    private var endedBand: some View {
        Text(endedDescription)
            .font(.callout)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(.thickMaterial)
            .overlay(alignment: .bottom) { Divider() }
    }

    private var endedDescription: String {
        switch session.termination {
        case .exit(let code) where code != 0: return "Session ended (exit \(code))"
        case .signal(let number): return "Session ended (signal \(number))"
        default: return "Session ended"
        }
    }
}

/// One tab. `@ObservedObject` so a session's `hasExited` can drive this row
/// once a later task renders it here — a plain `let` parameter would silently
/// never redraw when it changes.
private struct SessionTabButton: View {
    @ObservedObject var session: TerminalSession
    let isFocused: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Text(session.title).lineLimit(1)
            Button(action: onClose) {
                Image(systemName: "xmark").font(.caption2)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(isFocused ? Color.accentColor.opacity(0.2) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }
}
