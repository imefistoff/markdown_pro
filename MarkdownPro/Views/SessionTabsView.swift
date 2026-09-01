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
        .onAppear(perform: focusSomething)
        .onChange(of: sessions.count) { _, _ in focusSomething() }
    }

    private var tabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(sessions) { session in
                    SessionTabButton(session: session,
                                      isFocused: session.id == focused,
                                      onSelect: { focused = session.id },
                                      onClose: { registry.close(session) })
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
                    TerminalPane(session: session)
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
    private func openBareShell() {
        guard let repoPath else { return }
        focused = registry.openShell(projectId: project.id,
                                      repoPath: repoPath,
                                      branch: Self.currentBranch(atRepoPath: repoPath)).id
    }

    /// `""` on any failure: not a repository, `git` missing, or a detached
    /// HEAD — which `rev-parse --abbrev-ref` reports as the literal string
    /// "HEAD" rather than a branch name.
    private static func currentBranch(atRepoPath repoPath: String) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "-C", repoPath, "rev-parse", "--abbrev-ref", "HEAD"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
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

    /// Keeps the focus valid: a closed tab hands focus to whatever is left.
    private func focusSomething() {
        guard focused == nil || !sessions.contains(where: { $0.id == focused }) else { return }
        focused = sessions.first?.id
    }
}

/// One tab. `@ObservedObject` so a session's `hasExited`/`exitCode` can drive
/// this row once a later task renders them here — a plain `let` parameter
/// would silently never redraw when those change.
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
