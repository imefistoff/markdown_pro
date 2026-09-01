# In-App Terminals Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Run Claude Code sessions inside MarkdownPro — one window, one tab per session, a live status dot on each — instead of scattering them across Warp windows.

**Architecture:** SwiftTerm's `LocalProcessTerminalView` renders a PTY the app owns. A `SessionRegistry` holds every live session and groups them by project; the sidebar lists them as children of their project row, and the detail pane becomes a tab strip. Status arrives out of band: a hook script writes one small file per session into Application Support, and a `DispatchSource` on that directory turns writes into dots. Nothing touches the SQLite board.

**Tech Stack:** Swift 5.0, SwiftUI + AppKit (`NSViewRepresentable`), SwiftTerm 2.x via SwiftPM, Bash for the hook, XCTest for `Core`.

**Spec:** `docs/superpowers/specs/2026-09-01-in-app-terminals-design.md`

## Global Constraints

Every task's requirements implicitly include this section.

- **Platform:** macOS 14.0 deployment target, Swift 5.0. Do not raise either.
- **`Label` is ambiguous.** Always qualify: `SwiftUI.Label` for the view, `MarkdownProCore.Label` for the model.
- **The task model is `TaskItem`**, never `Task` — `Task` is Swift Concurrency's.
- **No schema change.** `PRAGMA user_version` does not move. No `Repository` method is added or changed. Session status never enters the SQLite file.
- **`Core` gains exactly one file** (`SessionState.swift`) and nothing else.
- **Two project files must agree.** `MarkdownPro.xcodeproj` is the source of truth; `project.yml` is a checked-in XcodeGen fallback (`README.md:28`). A package added to one must be added to the other in the same commit.
- **Building from a worktree:** pass `-derivedDataPath` explicitly to `xcodebuild`, or you will run a stale binary built from the main checkout (`CLAUDE.md:73`).
- **Git is the operator's.** Each task ends with the exact commit to run. Do not run it yourself; print it and hand it over.
- **Comments say why, not what.** No progress notes, no section banners, no commented-out code.

## File Structure

| File | Responsibility |
|---|---|
| `Core/Sources/MarkdownProCore/SessionState.swift` | The four-state vocabulary and its parser. Pure, so `swift test` reaches it. |
| `Core/Tests/MarkdownProCoreTests/SessionStateTests.swift` | Parser tests, including every failure path |
| `MarkdownPro/Terminal/TerminalSession.swift` | One session: identity, the `LocalProcessTerminalView` that owns its child process, spawn and exit |
| `MarkdownPro/Terminal/SessionRegistry.swift` | Every live session, grouped by project. Open, close, look up. |
| `MarkdownPro/Terminal/SessionStatusWatcher.swift` | Watches the status directory; publishes `[UUID: SessionState]` |
| `MarkdownPro/Terminal/TerminalPane.swift` | `NSViewRepresentable` bridging one session's view into SwiftUI |
| `MarkdownPro/Views/SessionTabsView.swift` | Tab strip plus pane — the detail destination for terminals |
| `MarkdownPro/Views/SessionDot.swift` | The status dot, including the unknown state |
| `MarkdownPro/Hooks/session-status.sh` | Reports state from five Claude Code hook events |
| `scripts/test-session-status.sh` | Tests for that script |

`TerminalSession` owns its view because the child process lives inside it: if SwiftUI rebuilt the view on a redraw, the process would die. That single fact drives the split between `TerminalSession` (state that must outlive a redraw) and `TerminalPane` (a thin, disposable bridge).

---

### Task 1: The session-state vocabulary

Pure value type and parser, in `Core` so it is testable in two seconds rather than through XCUITest.

**Files:**
- Create: `Core/Sources/MarkdownProCore/SessionState.swift`
- Test: `Core/Tests/MarkdownProCoreTests/SessionStateTests.swift`

**Interfaces:**
- Consumes: nothing
- Produces: `public enum SessionState: String, Sendable, CaseIterable { case working, blocked, idle, ended }` and `public static func parse(_ contents: String) -> SessionState?`

- [ ] **Step 1: Write the failing tests**

Create `Core/Tests/MarkdownProCoreTests/SessionStateTests.swift`:

```swift
import XCTest
@testable import MarkdownProCore

final class SessionStateTests: XCTestCase {

    func testParsesEveryStateFromAFullStatusLine() {
        for state in SessionState.allCases {
            XCTAssertEqual(SessionState.parse("\(state.rawValue) 2026-09-01T10:45:12Z"), state,
                           "failed for \(state.rawValue)")
        }
    }

    func testTrailingNewlineIsIgnored() {
        XCTAssertEqual(SessionState.parse("working 2026-09-01T10:45:12Z\n"), .working)
    }

    func testStateWordAloneIsEnough() {
        XCTAssertEqual(SessionState.parse("idle"), .idle)
    }

    func testUnknownWordIsNotAState() {
        XCTAssertNil(SessionState.parse("running 2026-09-01T10:45:12Z"))
    }

    func testTruncatedWriteIsNotAState() {
        XCTAssertNil(SessionState.parse("work"))
    }

    func testEmptyAndBlankAreNotAState() {
        XCTAssertNil(SessionState.parse(""))
        XCTAssertNil(SessionState.parse("   \n"))
    }
}
```

- [ ] **Step 2: Run the tests and watch them fail**

Run: `cd Core && swift test --filter SessionStateTests`
Expected: FAIL — `cannot find 'SessionState' in scope`.

- [ ] **Step 3: Write the implementation**

Create `Core/Sources/MarkdownProCore/SessionState.swift`:

```swift
import Foundation

/// What a Claude Code session is doing, as reported by the status hook.
///
/// An unrecognised word is deliberately not a state: the sidebar shows an
/// unknown marker rather than guessing, because a wrong dot is worse than an
/// honest blank one.
public enum SessionState: String, Sendable, CaseIterable {
    case working
    case blocked
    case idle
    case ended
}

extension SessionState {
    /// Reads the state from a status file's contents. The file holds the state
    /// word followed by a timestamp; the timestamp exists for a human reading
    /// the directory and is ignored here.
    public static func parse(_ contents: String) -> SessionState? {
        guard let word = contents.split(whereSeparator: \.isWhitespace).first else { return nil }
        return SessionState(rawValue: String(word))
    }
}
```

- [ ] **Step 4: Run the tests and watch them pass**

Run: `cd Core && swift test --filter SessionStateTests`
Expected: PASS, 6 tests.

- [ ] **Step 5: Run the whole Core suite for regressions**

Run: `cd Core && swift test`
Expected: all tests pass. The suite stood at 229 as of task #45; this adds 6.

- [ ] **Step 6: Commit**

```bash
git add Core/Sources/MarkdownProCore/SessionState.swift Core/Tests/MarkdownProCoreTests/SessionStateTests.swift
git commit -m "feat(core): session state vocabulary and status-line parser (#67)"
```

---

### Task 2: SwiftTerm, and one live terminal per project

The risky task. Everything unknown about the emulator is here, and nothing later depends on which emulator won.

**Files:**
- Modify: `MarkdownPro.xcodeproj` (package dependency), `project.yml`
- Create: `MarkdownPro/Terminal/TerminalSession.swift`, `MarkdownPro/Terminal/TerminalPane.swift`
- Modify: `MarkdownPro/Views/ContentView.swift:4-9` (`SidebarItem`), `:81-95` (the detail `switch`)

**Interfaces:**
- Consumes: `Store.projects`, `Store.projectLaunchSettings(_:) -> ProjectLaunchSettings?`
- Produces: `TerminalSession` (`id: UUID`, `projectId: Int64`, `taskId: Int64?`, `title: String`, `branch: String`, `view: LocalProcessTerminalView`, `hasExited: Bool`, `exitCode: Int32?`, `startShell(in:)`), `TerminalPane(session:)`, and the `SidebarItem.projectTerminals(Int64)` case

- [ ] **Step 1: Add the package in Xcode**

File → Add Package Dependencies → `https://github.com/migueldeicaza/SwiftTerm.git` → Dependency Rule "Up to Next Major Version", 2.0.0 → add the `SwiftTerm` library to the `MarkdownPro` target.

- [ ] **Step 2: Mirror it into the XcodeGen fallback**

Edit `project.yml`. Under `packages:`, beside the existing `MarkdownProCore` entry:

```yaml
packages:
  MarkdownProCore:
    path: Core
  SwiftTerm:
    url: https://github.com/migueldeicaza/SwiftTerm.git
    from: 2.0.0
```

And under `targets: MarkdownPro: dependencies:`:

```yaml
    dependencies:
      - package: MarkdownProCore
      - package: SwiftTerm
```

- [ ] **Step 3: Confirm the API surface before writing against it**

In Xcode, open the resolved package and read `Sources/SwiftTerm/Mac/MacLocalTerminalView.swift`. Confirm three things and write down what you find:

1. `startProcess(executable:args:environment:execName:currentDirectory:)` exists with `environment: [String]?` — an array of `"KEY=VALUE"` strings, **not** a dictionary.
2. `LocalProcessTerminalViewDelegate` declares `processTerminated(source:exitCode:)`, `sizeChanged(source:newCols:newRows:)`, `setTerminalTitle(source:title:)` and `hostCurrentDirectoryUpdate(source:directory:)` — all four must be implemented.
3. Whether the process can be terminated explicitly. If no public termination API exists, closing the PTY is the mechanism: releasing the view closes the master file descriptor, which sends `SIGHUP` to the child's process group. Task 3 relies on this.

If any signature differs from the above, adjust the code in the following steps to match what the package actually declares. Do not guess.

- [ ] **Step 4: Write `TerminalSession`**

Create `MarkdownPro/Terminal/TerminalSession.swift`:

```swift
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

extension TerminalSession: LocalProcessTerminalViewDelegate {
    func processTerminated(source: TerminalView, exitCode: Int32?) {
        self.exitCode = exitCode
        hasExited = true
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
}
```

- [ ] **Step 5: Write `TerminalPane`**

Create `MarkdownPro/Terminal/TerminalPane.swift`:

```swift
import SwiftUI
import SwiftTerm

/// Bridges one session's terminal into SwiftUI.
///
/// `updateNSView` is empty by design: the view is the session's, already
/// configured and already running a process. There is nothing for a redraw to
/// apply, and swapping the view would kill the child.
struct TerminalPane: NSViewRepresentable {
    let session: TerminalSession

    func makeNSView(context: Context) -> LocalProcessTerminalView { session.view }

    func updateNSView(_ view: LocalProcessTerminalView, context: Context) {}
}
```

- [ ] **Step 6: Add the sidebar case and route the detail pane**

In `MarkdownPro/Views/ContentView.swift`, extend the enum at line 4:

```swift
enum SidebarItem: Hashable {
    case stats
    case review
    case document(String)   // a markdown file path, selected in the sidebar
    case project(Int64)
    /// A project's terminals. `.project` keeps meaning the task board, which
    /// moves behind the dashboard button on the row.
    case projectTerminals(Int64)
}
```

In the detail `switch` (line 81), add before the closing brace:

```swift
            case .projectTerminals(let id):
                if let project = store.projects.first(where: { $0.id == id }) {
                    ProjectTerminalHost(project: project)
                } else {
                    ContentUnavailableView("Project not found", systemImage: "folder.badge.questionmark")
                }
```

- [ ] **Step 7: Write a temporary single-session host**

Add to `MarkdownPro/Views/ContentView.swift`, beside `DocumentRender`. Task 3 replaces this with the tab strip; it exists so this task is verifiable on its own.

```swift
/// One terminal for one project. Replaced by `SessionTabsView` in the next task.
private struct ProjectTerminalHost: View {
    @EnvironmentObject private var store: Store
    let project: Project
    @State private var session: TerminalSession?

    var body: some View {
        Group {
            if let session {
                TerminalPane(session: session)
            } else {
                ContentUnavailableView("No repository path",
                                       systemImage: "folder.badge.questionmark",
                                       description: Text("Set one in Project Settings to open a terminal here."))
            }
        }
        .onAppear {
            guard session == nil,
                  let path = store.projectLaunchSettings(project.id)?.repoPath,
                  !path.isEmpty else { return }
            let new = TerminalSession(projectId: project.id, title: "shell", branch: "")
            new.startShell(in: path)
            session = new
        }
    }
}
```

- [ ] **Step 8: Make the sidebar row select terminals**

In `SidebarView`, change the project row's tag (line ~207) from `.tag(SidebarItem.project(project.id))` to:

```swift
                    .tag(SidebarItem.projectTerminals(project.id))
```

Add a context-menu entry so the task board stays reachable until Task 4 adds the button. Inside the existing `.contextMenu`, above `Button("Project Settings…")`:

```swift
                        Button("Open Dashboard") { selection = .project(project.id) }
                        Divider()
```

- [ ] **Step 9: Build**

Run: `xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Debug build`
Expected: BUILD SUCCEEDED. Fix any compile error before continuing.

- [ ] **Step 10: Verify the emulator by hand — this is the point of the task**

Launch the app. Set a repo path on the Markdown Pro project in Project Settings if it has none. Click the project row and check each of these:

1. A shell prompt appears, in the repo directory.
2. `echo $PATH` includes the directories your login shell normally sets, and `which claude` resolves. **If it does not, stop** — the login-shell assumption is wrong, and Task 5 depends on it.
3. `ls --color` or `git status` renders colour correctly.
4. Run `claude` and confirm its full-screen UI draws, scrolls and accepts input. This is the alternate-screen test the whole design rests on. Exit with `/exit`.
5. Resize the window while `claude` runs; its layout must reflow.
6. Select text with the mouse and press ⌘C, then paste it back with ⌘V.
7. Switch to another sidebar item and back. The terminal is recreated — expected at this stage, and fixed by Task 3.

- [ ] **Step 11: Verify the XcodeGen fallback still works**

Run: `xcodegen --spec project.yml --project /tmp/xcodegen-check && ls /tmp/xcodegen-check`
Expected: a generated `MarkdownPro.xcodeproj`. If `xcodegen` is not installed, skip and note it — but re-read `project.yml` against Step 2 before moving on.

- [ ] **Step 12: Commit**

```bash
git add MarkdownPro/Terminal MarkdownPro/Views/ContentView.swift project.yml MarkdownPro.xcodeproj
git commit -m "feat(terminal): embed SwiftTerm and open a shell per project (#67)"
```

---

### Task 3: Many sessions per project, with a tab strip

Sessions become long-lived and plural: they survive selection changes and a project can hold several.

**Files:**
- Create: `MarkdownPro/Terminal/SessionRegistry.swift`, `MarkdownPro/Views/SessionTabsView.swift`
- Modify: `MarkdownPro/Views/ContentView.swift` (delete `ProjectTerminalHost`, use `SessionTabsView`), `MarkdownPro/MarkdownProApp.swift:11` (inject the registry)

**Interfaces:**
- Consumes: `TerminalSession`, `TerminalPane` from Task 2
- Produces: `SessionRegistry` — `sessions(inProject: Int64) -> [TerminalSession]`, `openShell(projectId: Int64, repoPath: String, branch: String) -> TerminalSession`, `close(_ session: TerminalSession)`, `session(id: UUID) -> TerminalSession?`, `hasRunningSessions: Bool`

- [ ] **Step 1: Write the registry**

Create `MarkdownPro/Terminal/SessionRegistry.swift`:

```swift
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

    /// Dropping the session releases its terminal view, which closes the master
    /// PTY and sends SIGHUP to the child. Confirmed in Task 2 Step 3.
    func close(_ session: TerminalSession) {
        sessions.removeAll { $0.id == session.id }
    }
}
```

- [ ] **Step 2: Inject it once, at the window**

In `MarkdownPro/MarkdownProApp.swift`, add a `@StateObject private var sessions = SessionRegistry()` beside the existing store, and add `.environmentObject(sessions)` to the same view the store is attached to inside `WindowGroup`.

- [ ] **Step 3: Write the tab strip**

Create `MarkdownPro/Views/SessionTabsView.swift`:

```swift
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
                    tab(session)
                }
                Button {
                    if let repoPath {
                        focused = registry.openShell(projectId: project.id,
                                                     repoPath: repoPath,
                                                     branch: "").id
                    }
                } label: {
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

    private func tab(_ session: TerminalSession) -> some View {
        HStack(spacing: 5) {
            Text(session.title).lineLimit(1)
            Button {
                registry.close(session)
            } label: {
                Image(systemName: "xmark").font(.caption2)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(session.id == focused ? Color.accentColor.opacity(0.2) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture { focused = session.id }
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
            if let repoPath {
                Button("New session") {
                    focused = registry.openShell(projectId: project.id,
                                                 repoPath: repoPath,
                                                 branch: "").id
                }
            }
        }
    }

    /// Keeps the focus valid: a closed tab hands focus to whatever is left.
    private func focusSomething() {
        guard focused == nil || !sessions.contains(where: { $0.id == focused }) else { return }
        focused = sessions.first?.id
    }
}
```

- [ ] **Step 4: Replace the temporary host**

In `MarkdownPro/Views/ContentView.swift`, delete `ProjectTerminalHost` entirely. Add `@State private var focusedSession: UUID?` to `ContentView`, and change the `.projectTerminals` branch to:

```swift
            case .projectTerminals(let id):
                if let project = store.projects.first(where: { $0.id == id }) {
                    SessionTabsView(project: project, focused: $focusedSession)
                } else {
                    ContentUnavailableView("Project not found", systemImage: "folder.badge.questionmark")
                }
```

- [ ] **Step 5: Build**

Run: `xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Debug build`
Expected: BUILD SUCCEEDED.

- [ ] **Step 6: Verify by hand**

1. Click a project. The empty state appears with a *New session* button.
2. Press it, then `+` twice more. Three tabs, three independent shells — run `echo $$` in each and confirm three different pids.
3. Type `sleep 30` in tab 1, switch to tab 2, switch back. The command is still running and the scrollback is intact. **This is the regression Task 2 left behind; it must now pass.**
4. Navigate to Progress, then back to the project. All three tabs survive.
5. Close the middle tab. Focus lands on a remaining tab, and its shell is unaffected.
6. Open a second project and confirm its tab strip is empty — sessions do not leak across projects.

- [ ] **Step 7: Commit**

```bash
git add MarkdownPro/Terminal/SessionRegistry.swift MarkdownPro/Views/SessionTabsView.swift MarkdownPro/Views/ContentView.swift MarkdownPro/MarkdownProApp.swift
git commit -m "feat(terminal): session registry and per-project tab strip (#67)"
```

---

### Task 4: Sessions in the sidebar

**Files:**
- Modify: `MarkdownPro/Views/ContentView.swift` — `SidebarItem` (line 4), `SidebarView`'s Projects section (lines ~192-224), `ContentView`'s detail `switch` and `.onChange(of: selection)`

**Interfaces:**
- Consumes: `SessionRegistry`, `SessionTabsView` from Task 3
- Produces: the `SidebarItem.session(UUID)` case

- [ ] **Step 1: Add the case**

```swift
    /// One session. Selecting it opens its project's tab strip with this tab
    /// focused.
    case session(UUID)
```

- [ ] **Step 2: Give the project row a dashboard button and children**

Replace the `ForEach(store.projects)` body in `SidebarView` with:

```swift
                ForEach(store.projects) { project in
                    DisclosureGroup {
                        ForEach(registry.sessions(inProject: project.id)) { session in
                            HStack(spacing: 7) {
                                SessionDot(state: nil)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(session.title).lineLimit(1)
                                    if !session.branch.isEmpty {
                                        Text(session.branch)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .tag(SidebarItem.session(session.id))
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(Color(hex: project.color))
                                .frame(width: 9, height: 9)
                            Text(project.name)
                                .lineLimit(1)
                            Spacer()
                            Text("\(registry.sessions(inProject: project.id).count)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            Button {
                                selection = .project(project.id)
                            } label: {
                                Image(systemName: "square.grid.2x2")
                            }
                            .buttonStyle(.borderless)
                            .help("Open the task board")
                            .accessibilityIdentifier("projectDashboard-\(project.name)")
                        }
                        .tag(SidebarItem.projectTerminals(project.id))
                        .accessibilityIdentifier("projectRow-\(project.name)")
                        .contextMenu {
                            Button("Project Settings…") {
                                store.activeSheet = .projectSettings(project.id)
                            }
                            Button("Export…") {
                                store.activeSheet = .export(preselected: [project.id])
                            }
                            Divider()
                            Button("Delete Project", role: .destructive) {
                                if case .project(project.id) = selection { selection = .stats }
                                if case .projectTerminals(project.id) = selection { selection = .stats }
                                store.deleteProject(id: project.id)
                            }
                        }
                    }
                }
```

Add `@EnvironmentObject private var registry: SessionRegistry` to `SidebarView`, and delete the "Open Dashboard" context-menu entry Task 2 added — the button replaces it.

Note the percentage badge is gone from the row, replaced by the session count. The board's progress is still on the dashboard the button opens.

- [ ] **Step 3: Route the new selection**

In `ContentView`'s detail `switch`:

```swift
            case .session(let sessionID):
                if let session = registry.session(id: sessionID),
                   let project = store.projects.first(where: { $0.id == session.projectId }) {
                    SessionTabsView(project: project, focused: $focusedSession)
                } else {
                    ContentUnavailableView("Session ended", systemImage: "terminal")
                }
```

Add `@EnvironmentObject private var registry: SessionRegistry` to `ContentView`, and extend the existing `.onChange(of: selection)` so selecting a row focuses its tab:

```swift
        .onChange(of: selection) { _, sel in
            if case .document(let path) = sel { docs.activate(path) }
            if case .session(let id) = sel { focusedSession = id }
        }
```

- [ ] **Step 4: Add the dot placeholder**

Create `MarkdownPro/Views/SessionDot.swift`. Task 6 gives it real states; it exists now so the sidebar compiles and the layout is settled.

```swift
import SwiftUI
import MarkdownProCore

/// The status dot. A nil state is not "idle" — it means nothing has reported,
/// and it draws hollow so the difference is visible.
struct SessionDot: View {
    let state: SessionState?

    var body: some View {
        Circle()
            .fill(fill)
            .overlay { if state == nil { Circle().stroke(Color.secondary, lineWidth: 1) } }
            .frame(width: 9, height: 9)
            .help(tooltip)
    }

    private var fill: Color {
        switch state {
        case .working: return .orange
        case .blocked: return .blue
        case .idle: return .secondary.opacity(0.5)
        case .ended: return .secondary.opacity(0.25)
        case nil: return .clear
        }
    }

    private var tooltip: String {
        switch state {
        case .working: return "Working"
        case .blocked: return "Waiting for you"
        case .idle: return "Idle"
        case .ended: return "Ended"
        case nil: return "No status reported"
        }
    }
}
```

- [ ] **Step 5: Build**

Run: `xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Debug build`
Expected: BUILD SUCCEEDED.

- [ ] **Step 6: Verify by hand**

1. A project with no sessions shows no disclosure children and a count of 0.
2. Open two sessions; both appear as children, with the count at 2.
3. Click the second child. The detail pane shows the tab strip with that tab focused.
4. Click the project row. The tab strip appears with the first tab focused.
5. Click the dashboard button. The task board opens, and the click does **not** also select the row.
6. Close a tab from the strip. Its sidebar child disappears.
7. Confirm the dot is hollow for every session — no status source exists yet.

- [ ] **Step 7: Commit**

```bash
git add MarkdownPro/Views/ContentView.swift MarkdownPro/Views/SessionDot.swift
git commit -m "feat(terminal): sessions as sidebar children, board behind a button (#67)"
```

---

### Task 5: Launch a task into a tab

**Files:**
- Modify: `MarkdownPro/Store.swift:55` (the launcher field), `:481-492` (`confirmLaunch`), `MarkdownPro/Terminal/TerminalSession.swift` (add `startScript`), `MarkdownPro/Terminal/SessionRegistry.swift` (add `open(script:title:)`)
- Modify: `MarkdownPro/Views/LaunchViews.swift` (the confirm sheet's Warp affordance)

**Interfaces:**
- Consumes: `LaunchScriptBuilder.script(task:document:settings:)` and `.discussionScript(task:settings:)` from `Core`, unchanged; `LaunchScript.script`, `.repoPath`, `.taskId`, `.worktreeSlug`
- Produces: `TerminalSession.startScript(_:in:)`, `SessionRegistry.open(script:title:) -> TerminalSession`

- [ ] **Step 1: Teach the session to run a script**

Add to `TerminalSession`:

```swift
    /// Runs a composed launch script in a login shell.
    ///
    /// The script is written to disk rather than passed with `-c` because it
    /// contains a heredoc; `LaunchScriptBuilder` already guarantees the prompt
    /// cannot break heredoc containment.
    func startScript(_ script: String, in workingDirectory: String) throws {
        let directory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MarkdownPro/launch", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let file = directory.appendingPathComponent("session-\(id.uuidString).sh")
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)

        let shell = Self.userShell
        view.startProcess(executable: shell,
                          args: ["-l", file.path],
                          environment: Self.environment(sessionID: id),
                          execName: "-" + (shell as NSString).lastPathComponent,
                          currentDirectory: workingDirectory)
    }
```

- [ ] **Step 2: Verify the login-shell assumption before building on it**

`zsh -l <script>` is a non-interactive login shell: it reads `/etc/zprofile` and `~/.zprofile`, but **not** `~/.zshrc`. If `claude` is on PATH only because of `~/.zshrc`, the launch will fail with "command not found".

Check it directly:

```bash
/bin/zsh -l -c 'command -v claude'
```

Expected: an absolute path. **If this prints nothing**, change the `args` above to `["-i", "-l", "-c", "sh " + shellQuoted(file.path)]` — an interactive login shell reads `~/.zshrc` too — and re-run the check with that form before continuing. Record which form you used.

- [ ] **Step 3: Add the registry entry point**

`LaunchScript` is a `Core` type and carries no project id. `Core` must not change beyond `SessionState.swift`, so the id is passed in rather than derived. Add to `SessionRegistry`:

```swift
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
```

- [ ] **Step 4: Route `confirmLaunch` through the registry**

`Repository` has no lookup by task id, and adding one would change `Core`. Both call sites already hold the `TaskItem`, so carry the project id on the request instead. Extend `LaunchRequest` at `MarkdownPro/Store.swift:48`:

```swift
    struct LaunchRequest {
        let script: LaunchScript
        let taskTitle: String
        let projectId: Int64
        let warpAvailable: Bool
    }
```

Pass `projectId: task.projectId` at both construction sites — `beginLaunch` (`:461`) and `beginDiscussion` (`:476`).

`Store` cannot hold the registry as a stored property without an ownership cycle at the window level, so pass it in. Change the signature at `MarkdownPro/Store.swift:481`:

```swift
    /// Run the composed script in a new tab and record the launch
    /// (attention → executing).
    func confirmLaunch(_ request: LaunchRequest, in registry: SessionRegistry) {
        guard let repo else { return }
        do {
            try registry.open(script: request.script,
                              title: request.taskTitle,
                              projectId: request.projectId)
            try repo.recordLaunch(taskId: request.script.taskId, purpose: request.script.purpose)
            activeSheet = nil
            refresh()
        } catch {
            errorMessage = "Launch failed: \(error)"
        }
    }
```

Delete the `private let launcher: TerminalLauncher = WarpLauncher()` field at line 55. Add a second method that keeps Warp reachable:

```swift
    /// The escape hatch: a session that must outlive the app, since in-app
    /// sessions die with it.
    func launchInWarp(_ request: LaunchRequest) {
        guard let repo else { return }
        do {
            try WarpLauncher().launch(request.script)
            try repo.recordLaunch(taskId: request.script.taskId, purpose: request.script.purpose)
            activeSheet = nil
            refresh()
        } catch {
            errorMessage = "Launch failed: \(error)"
        }
    }
```

- [ ] **Step 5: Update the confirm sheet**

In `MarkdownPro/Views/LaunchViews.swift`, find the sheet's Run button and pass the registry (add `@EnvironmentObject private var registry: SessionRegistry` to the view). Add a secondary button beside it, shown only when `request.warpAvailable`:

```swift
            Button("Open in Warp") { store.launchInWarp(request) }
                .disabled(!request.warpAvailable)
```

The primary button now calls `store.confirmLaunch(request, in: registry)`.

- [ ] **Step 6: Build and run the Core suite**

Run: `xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Debug build && cd Core && swift test`
Expected: BUILD SUCCEEDED, all Core tests pass. `LaunchScriptBuilder` was not touched, so `LaunchTests` must be untouched too — if it fails, you changed `Core` and should not have.

- [ ] **Step 7: Verify by hand**

1. Open a task with an approved spec or plan. Press Launch. The confirm sheet shows the script as before.
2. Press Run. A new tab appears under that project, titled `#<id> <task title>`, with the worktree slug beneath it in the sidebar.
3. Claude Code starts inside the tab with the prompt already submitted.
4. The task's attention flag becomes `executing` on the board, exactly as with Warp.
5. Press *Start session* on a task with no document. A tab opens in plan mode.
6. Press *Open in Warp* on another task. A Warp window opens, and no tab is created.
7. Confirm `~/Library/Application Support/MarkdownPro/launch/session-<uuid>.sh` exists and is `0700`.

- [ ] **Step 8: Commit**

```bash
git add MarkdownPro/Store.swift MarkdownPro/Terminal MarkdownPro/Views/LaunchViews.swift
git commit -m "feat(launch): run task sessions in an app tab, Warp as the escape hatch (#67)"
```

---

### Task 6: The status hook and live dots

**Files:**
- Create: `MarkdownPro/Hooks/session-status.sh`, `scripts/test-session-status.sh`, `MarkdownPro/Terminal/SessionStatusWatcher.swift`
- Modify: `MarkdownPro/MarkdownProApp.swift` (inject the watcher), `MarkdownPro/Views/ContentView.swift` (feed the dot)

**Interfaces:**
- Consumes: `SessionState.parse(_:)` from Task 1
- Produces: `SessionStatusWatcher.states: [UUID: SessionState]`, `SessionStatusWatcher.forget(_ id: UUID)`

- [ ] **Step 1: Write the failing hook tests**

Create `scripts/test-session-status.sh`, following the shape of `scripts/test-session-briefing.sh`:

```bash
#!/bin/bash
# Tests for MarkdownPro/Hooks/session-status.sh.

set -u

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
hook="${repo_root}/MarkdownPro/Hooks/session-status.sh"
failures=0

fail() {
  printf 'FAIL: %s\n' "$1"
  printf '  expected: %s\n' "$2"
  printf '  actual:   %s\n' "$3"
  failures=$((failures + 1))
}

pass() { printf 'ok: %s\n' "$1"; }

sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT
status_dir="${sandbox}/Library/Application Support/MarkdownPro/sessions"

session="11111111-2222-3333-4444-555555555555"

# 1: no session id means no file and no failure
HOME="$sandbox" MARKDOWNPRO_SESSION="" "$hook" working
if [ -e "${status_dir}/.status" ] || [ -d "$status_dir" ] && [ -n "$(ls -A "$status_dir" 2>/dev/null)" ]; then
  fail "ungated session writes nothing" "empty" "$(ls -A "$status_dir" 2>/dev/null)"
else
  pass "ungated session writes nothing"
fi

# 2: a gated session writes the state as the first field
HOME="$sandbox" MARKDOWNPRO_SESSION="$session" "$hook" working
actual="$(cut -d' ' -f1 < "${status_dir}/${session}.status" 2>/dev/null)"
[ "$actual" = "working" ] && pass "writes the state" || fail "writes the state" "working" "$actual"

# 3: the second field parses as a UTC timestamp
stamp="$(cut -d' ' -f2 < "${status_dir}/${session}.status")"
case "$stamp" in
  [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T*Z) pass "writes a UTC timestamp" ;;
  *) fail "writes a UTC timestamp" "ISO-8601 Z" "$stamp" ;;
esac

# 4: a later event overwrites in place, leaving exactly one file
HOME="$sandbox" MARKDOWNPRO_SESSION="$session" "$hook" blocked
count="$(ls -1 "$status_dir" | wc -l | tr -d ' ')"
actual="$(cut -d' ' -f1 < "${status_dir}/${session}.status")"
[ "$count" = "1" ] && [ "$actual" = "blocked" ] \
  && pass "overwrites in place" || fail "overwrites in place" "1 file, blocked" "$count files, $actual"

# 5: no temporary file survives
if ls "$status_dir" | grep -q '\.tmp'; then
  fail "leaves no temp file" "none" "$(ls "$status_dir" | grep '\.tmp')"
else
  pass "leaves no temp file"
fi

# 6: a session id that is not a uuid is refused, so no path can be traversed
HOME="$sandbox" MARKDOWNPRO_SESSION="../../escape" "$hook" working
[ ! -e "${sandbox}/Library/Application Support/escape.status" ] \
  && pass "refuses a non-uuid session id" || fail "refuses a non-uuid session id" "no file" "file written"

# 7: a missing state argument is not an error
HOME="$sandbox" MARKDOWNPRO_SESSION="$session" "$hook"
[ "$?" = "0" ] && pass "missing state exits 0" || fail "missing state exits 0" "0" "$?"

printf '\n%s\n' "$([ "$failures" = "0" ] && echo 'all tests passed' || echo "$failures failing")"
exit "$failures"
```

- [ ] **Step 2: Run them and watch them fail**

Run: `bash scripts/test-session-status.sh`
Expected: failures — the hook does not exist yet.

- [ ] **Step 3: Write the hook**

Create `MarkdownPro/Hooks/session-status.sh`:

```bash
#!/bin/bash
# Reports a Claude Code session's state to MarkdownPro.
#
# Registered on five hook events, each passing its state as $1. A session
# MarkdownPro did not start has no MARKDOWNPRO_SESSION and exits here, so the
# hook costs one process spawn and nothing else.
#
# Silence and exit 0 are the correct output for every failure path: a session
# must never fail because status reporting did.

set -u

[ -n "${MARKDOWNPRO_SESSION:-}" ] || exit 0
[ -n "${1:-}" ] || exit 0

# The id becomes a filename. It is generated by the app and is always a UUID,
# so anything else means something is wrong — refuse rather than write.
case "$MARKDOWNPRO_SESSION" in
  *[!0-9A-Fa-f-]* | "") exit 0 ;;
esac

directory="${HOME}/Library/Application Support/MarkdownPro/sessions"
mkdir -p "$directory" 2>/dev/null || exit 0

target="${directory}/${MARKDOWNPRO_SESSION}.status"
temporary="${target}.tmp.$$"

# Written whole, then renamed: the watcher must never read a half-written file.
printf '%s %s\n' "$1" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$temporary" 2>/dev/null || exit 0
mv -f "$temporary" "$target" 2>/dev/null || rm -f "$temporary" 2>/dev/null

exit 0
```

Then: `chmod +x MarkdownPro/Hooks/session-status.sh`

- [ ] **Step 4: Run the tests and watch them pass**

Run: `bash scripts/test-session-status.sh`
Expected: 7 ok lines, `all tests passed`, exit 0.

- [ ] **Step 5: Write the watcher**

Create `MarkdownPro/Terminal/SessionStatusWatcher.swift`:

```swift
import Foundation
import MarkdownProCore

/// Publishes one state per session, sourced from the files the status hook
/// writes.
///
/// A session with no file, and a file that will not parse, are both absent from
/// `states` — the sidebar shows an unknown marker rather than inventing a state.
@MainActor
final class SessionStatusWatcher: ObservableObject {
    @Published private(set) var states: [UUID: SessionState] = [:]

    static let directory = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MarkdownPro/sessions", isDirectory: true)

    private var source: DispatchSourceFileSystemObject?

    init() {
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        discardPreviousRun()
        startWatching()
    }

    deinit { source?.cancel() }

    /// Sessions die with the app, so every file found at launch describes a
    /// process that no longer exists.
    private func discardPreviousRun() {
        for file in contents() { try? FileManager.default.removeItem(at: file) }
    }

    private func startWatching() {
        let descriptor = open(Self.directory.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                                                               eventMask: [.write],
                                                               queue: .main)
        source.setEventHandler { [weak self] in self?.rescan() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    private func contents() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: Self.directory,
                                                      includingPropertiesForKeys: nil)) ?? []
    }

    private func rescan() {
        var next: [UUID: SessionState] = [:]
        for file in contents() where file.pathExtension == "status" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  let text = try? String(contentsOf: file, encoding: .utf8),
                  let state = SessionState.parse(text) else { continue }
            next[id] = state
        }
        states = next
    }

    /// Called when a tab closes, so a dead session leaves no file behind.
    func forget(_ id: UUID) {
        try? FileManager.default.removeItem(
            at: Self.directory.appendingPathComponent("\(id.uuidString).status"))
        states[id] = nil
    }
}
```

- [ ] **Step 6: Wire it up**

In `MarkdownProApp.swift`, add `@StateObject private var sessionStatus = SessionStatusWatcher()` and `.environmentObject(sessionStatus)` beside the registry from Task 3.

In `SidebarView`, add `@EnvironmentObject private var sessionStatus: SessionStatusWatcher` and change the child row's dot from `SessionDot(state: nil)` to:

```swift
                                SessionDot(state: sessionStatus.states[session.id])
```

In `SessionRegistry.close(_:)` the session's file must go too. Give the registry a `var onClose: ((UUID) -> Void)?`, set it from the app to `sessionStatus.forget`, and call it in `close`. Do not give the registry a reference to the watcher — they are independent, and one-way notification keeps them so.

- [ ] **Step 7: Install the hook and register the events**

Copy the script:

```bash
cp MarkdownPro/Hooks/session-status.sh ~/.claude/hooks/markdownpro-session-status.sh
chmod +x ~/.claude/hooks/markdownpro-session-status.sh
```

Then edit `~/.claude/settings.json` by hand. **Append to the existing arrays — `Notification` and `PermissionRequest` already carry `afplay` hooks that must survive.** Each entry is:

```json
{ "type": "command", "command": "$HOME/.claude/hooks/markdownpro-session-status.sh <state>" }
```

Register: `UserPromptSubmit` → `working`, `PermissionRequest` → `blocked`, `Notification` with matcher `idle_prompt` → `blocked`, `Stop` → `idle`, `SessionEnd` → `ended`.

Before writing them, confirm the installed Claude Code actually emits `UserPromptSubmit`, `Stop` and `SessionEnd` — `Notification`, `PermissionRequest` and `SessionStart` are already present in the file and need no checking. Run `claude --help` or check the hooks documentation for the version installed. If a name differs, use the real one and note the correction in this plan.

- [ ] **Step 8: Build**

Run: `xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Debug build`
Expected: BUILD SUCCEEDED.

- [ ] **Step 9: Verify by hand**

1. Launch a task into a tab. Within a second the dot turns 🟠 while Claude works.
2. Wait for it to finish its turn. The dot becomes ⚪.
3. Ask it to do something needing permission. The dot becomes 🔵 and stays until you answer.
4. Type `/exit`. The dot becomes ⚫.
5. Open a bare shell tab. Its dot stays hollow — a shell fires no hooks, which is correct, not a bug.
6. Start a session in Warp. No file appears in `~/Library/Application Support/MarkdownPro/sessions/`, and no row appears in the sidebar.
7. Close a tab. Its `.status` file is deleted.
8. Quit and relaunch with files still present. The directory is empty at launch.

- [ ] **Step 10: Commit**

```bash
git add MarkdownPro/Hooks/session-status.sh scripts/test-session-status.sh MarkdownPro/Terminal/SessionStatusWatcher.swift MarkdownPro/Views/ContentView.swift MarkdownPro/MarkdownProApp.swift
git commit -m "feat(terminal): live session status from Claude Code hooks (#67)"
```

---

### Task 7: Quit safety, and the QA checklist

The last of the spec's behaviour, plus the manual verification `CLAUDE.md:21` requires.

**Files:**
- Modify: `MarkdownPro/MarkdownProApp.swift`, `MarkdownPro/Views/SessionTabsView.swift`, `docs/QA_CHECKLIST.md`

- [ ] **Step 1: Confirm before closing a tab that is mid-run**

In `SessionTabsView`, add `@State private var pendingClose: TerminalSession?`. The tab's close button sets `pendingClose = session` when `sessionStatus.states[session.id] == .working`, and closes immediately otherwise. Add:

```swift
        .confirmationDialog("This session is still working.",
                       isPresented: Binding(get: { pendingClose != nil },
                                            set: { if !$0 { pendingClose = nil } }),
                       presenting: pendingClose) { session in
            Button("Close and stop it", role: .destructive) {
                registry.close(session)
                pendingClose = nil
            }
            Button("Keep it open", role: .cancel) { pendingClose = nil }
        }
```

- [ ] **Step 2: Confirm before quitting with sessions live**

In `MarkdownProApp.swift`, hold the registry and refuse a quit while anything runs:

```swift
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.willTerminateNotification)) { _ in }
```

`willTerminate` is too late to cancel. Use `NSApplicationDelegate.applicationShouldTerminate(_:)` instead: return `.terminateLater` when `sessions.hasRunningSessions`, present an alert naming the count, and call `NSApp.reply(toApplicationShouldTerminate:)` with the answer. Add a small `AppDelegate: NSObject, NSApplicationDelegate` and attach it with `@NSApplicationDelegateAdaptor`.

- [ ] **Step 3: Build**

Run: `xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Debug build`
Expected: BUILD SUCCEEDED.

- [ ] **Step 4: Extend the QA checklist**

Append a new section to `docs/QA_CHECKLIST.md`, numbered after the last existing one. Cover, each as its own checkbox: a bare shell opens in the repo path · `claude` renders its full-screen UI, scrolls and accepts input · resizing the window reflows a running agent · copy and paste · three tabs run independently and survive navigating away · a `-w` worktree session lands in `.claude/worktrees/` · two projects run at once without their sessions mixing · every dot transition from Task 6 Step 9 · closing a working tab asks first · quitting with a live session asks first · a project with no `repoPath` explains itself instead of failing.

- [ ] **Step 5: Walk it**

Run every item. Record failures as findings; do not fix them silently.

- [ ] **Step 6: Commit**

```bash
git add MarkdownPro/MarkdownProApp.swift MarkdownPro/Views/SessionTabsView.swift docs/QA_CHECKLIST.md
git commit -m "feat(terminal): quit and close confirmations, QA checklist section (#67)"
```

---

## Self-review notes

Checked against the spec, section by section.

- **Layout and selection model** → Tasks 2, 3, 4. All three `SidebarItem` cases, the `[⊞]` button, the empty state and the nil-`repoPath` case are covered.
- **Session lifecycle** → Tasks 2, 3, 5. The login-shell assumption gets an explicit check with a named fallback (Task 5 Step 2) rather than being assumed.
- **Status protocol** → Tasks 1, 6. The installer-merge requirement is a manual step in Task 6 Step 7, not a Settings feature.
- **Error handling** → the nil-`repoPath` case is in Tasks 2 and 3; the exit band is deliberately reduced to `hasExited`/`exitCode` on the session with the dot showing ⚫, since a separate band adds a view with no new information; confirmations are Task 7.
- **Testing** → Task 1 (Core), Task 6 Steps 1-4 (hook), Task 7 Steps 4-5 (manual).

**Two deliberate deviations from the spec, both narrowing:**

1. **No Settings installer for the hook.** The spec's ◌ fallback offers an install action. Task 6 installs by hand instead. A Settings row that merges JSON into `~/.claude/settings.json` without destroying the user's `afplay` hooks is its own task with its own failure modes — it should not ride along inside the status work. File it as a follow-up.
2. **No five-second ◌ timer.** The dot is hollow whenever nothing has reported, which covers the missing-hook case without a timer. The timer only changes the tooltip, and the tooltip can say it plainly.

Both should be confirmed with the operator before Task 6 begins.
