import SwiftUI
import MarkdownProCore

enum SidebarItem: Hashable {
    case stats
    case review
    case document(String)   // a markdown file path, selected in the sidebar
    case project(Int64)
    /// A project's terminals. `.project` keeps meaning the task board, which
    /// moves behind the dashboard button on the row.
    case projectTerminals(Int64)
    /// One session. Selecting it opens its project's tab strip with this tab
    /// focused.
    case session(UUID)
}

/// User-selectable window appearance, persisted across launches.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    /// nil = follow the OS.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// View-side presentation for the Core `AppEnvironment` type.
extension AppEnvironment {
    var label: String {
        switch self {
        case .prod: "Prod"
        case .dev: "Dev"
        case .test: "Test"
        }
    }

    var icon: String {
        switch self {
        case .prod: "shippingbox"
        case .dev: "hammer"
        case .test: "testtube.2"
        }
    }

    /// Badge tint for non-Prod environments; Prod renders no badge.
    var badgeColor: Color? {
        switch self {
        case .prod: nil
        case .dev: .orange
        case .test: .purple
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var registry: SessionRegistry
    @StateObject private var docs = DocumentsModel()
    @State private var selection: SidebarItem? = .stats
    @State private var focusedSession: UUID?
    /// Whose terminals the detail pane is showing. Held separately because a
    /// session selection outlives the session: closing the tab that is selected
    /// in the sidebar must leave the pane on that project's remaining tabs
    /// rather than on a dead end.
    @State private var terminalsProject: Int64?
    @AppStorage("appAppearance") private var appearanceRaw = AppAppearance.system.rawValue

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $selection, docs: docs)
                .navigationSplitViewColumnWidth(min: 210, ideal: 240)
        } detail: {
            switch selection {
            case .stats, nil:
                StatsView()
            case .review:
                ReviewCenterView()
            case .document(let path):
                DocumentRender(docs: docs, path: path)
            case .project(let id):
                if let project = store.projects.first(where: { $0.id == id }) {
                    ProjectView(project: project)
                } else {
                    ContentUnavailableView("Project not found", systemImage: "folder.badge.questionmark")
                }
            case .projectTerminals(let id):
                if let project = store.projects.first(where: { $0.id == id }) {
                    // `.id(project.id)` on both terminal cases, because they share one
                    // structural slot: without it a project switch updates the view in
                    // place, `onAppear` never runs again, and the focused tab — plus any
                    // pending close dialog — stays pointed at the project just left.
                    SessionTabsView(project: project, focused: $focusedSession)
                        .id(project.id)
                } else {
                    ContentUnavailableView("Project not found", systemImage: "folder.badge.questionmark")
                }
            case .session(let sessionID):
                if let projectId = registry.session(id: sessionID)?.projectId ?? terminalsProject,
                   let project = store.projects.first(where: { $0.id == projectId }) {
                    SessionTabsView(project: project, focused: $focusedSession)
                        .id(project.id)
                } else {
                    ContentUnavailableView("Session ended", systemImage: "terminal")
                }
            }
        }
        .preferredColorScheme(AppAppearance(rawValue: appearanceRaw)?.colorScheme)
        .overlay(alignment: .bottom) {
            if let toast = store.toast {
                Text(toast)
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(.ultraThickMaterial))
                    .shadow(radius: 4)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onTapGesture {
                        selection = .review
                        store.toast = nil
                    }
                    .task(id: toast) {
                        try? await Task.sleep(for: .seconds(4))
                        store.toast = nil
                    }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: store.toast)
        .onChange(of: selection) { _, sel in
            switch sel {
            case .document(let path):
                docs.activate(path)
            case .projectTerminals(let id):
                terminalsProject = id
            case .session(let id):
                focusedSession = id
                terminalsProject = registry.session(id: id)?.projectId ?? terminalsProject
            default:
                break
            }
        }
        .onChange(of: store.pendingReaderURL) { _, url in
            guard let url else { return }
            store.pendingReaderURL = nil
            docs.ensureFolder(for: url.path)
            selection = .document(url.path)
        }
        .onChange(of: store.manualReviewDocument?.id) { _, id in
            guard id != nil else { return }
            selection = .review
        }
        .onChange(of: store.pendingSessionSelection) { _, id in
            guard let id else { return }
            store.pendingSessionSelection = nil
            selection = .session(id)
        }
        .sheet(item: $store.activeSheet) { sheet in
            switch sheet {
            case .export(let preselected):
                ExportSheet(preselected: preselected)
                    .environmentObject(store)
            case .importBundle(let preview, let url):
                ImportSheet(preview: preview, url: url)
                    .environmentObject(store)
            case .launch(let request):
                LaunchConfirmSheet(request: request)
                    .environmentObject(store)
                    .environmentObject(registry)
            case .projectSettings(let id):
                ProjectSettingsSheet(projectId: id)
                    .environmentObject(store)
            }
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.errorMessage ?? "")
        }
        .onChange(of: store.activeEnvironment) { _, _ in
            // Switching closes every session (see `SidebarView.switchEnvironment`),
            // so neither the selection nor the focused tab can still be valid.
            selection = .stats
            focusedSession = nil
        }
    }
}

/// The detail pane for a selected document: the rendered markdown, full width,
/// nothing else. Live-reloads as `docs.markdown` changes on disk.
private struct DocumentRender: View {
    @ObservedObject var docs: DocumentsModel
    let path: String

    var body: some View {
        MarkdownWebView(markdown: docs.markdown, baseURL: docs.activeBaseURL)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle((path as NSString).lastPathComponent)
            .navigationSubtitle((path as NSString).deletingLastPathComponent)
    }
}

struct SidebarView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var registry: SessionRegistry
    @EnvironmentObject private var sessionStatus: SessionStatusWatcher
    @Binding var selection: SidebarItem?
    @ObservedObject var docs: DocumentsModel
    @State private var showNewProject = false
    @State private var expandedProjects: Set<Int64> = []
    @AppStorage("appAppearance") private var appearanceRaw = AppAppearance.system.rawValue

    private var appearance: AppAppearance { AppAppearance(rawValue: appearanceRaw) ?? .system }

    var body: some View {
        List(selection: $selection) {
            Section("Overview") {
                SwiftUI.Label("Progress", systemImage: "chart.bar.xaxis")
                    .tag(SidebarItem.stats)
                SwiftUI.Label("Review", systemImage: "text.badge.checkmark")
                    .badge(store.reviewQueue.count)
                    .tag(SidebarItem.review)
                    .accessibilityIdentifier("reviewSidebarItem")
            }
            documentsSection
            Section("Projects") {
                ForEach(store.projects) { project in
                    let sessions = registry.sessions(inProject: project.id)
                    HStack(spacing: 8) {
                        Button {
                            toggleExpanded(project.id)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .rotationEffect(.degrees(expandedProjects.contains(project.id) ? 90 : 0))
                                .frame(width: 12)
                        }
                        .buttonStyle(.borderless)
                        Circle()
                            .fill(Color(hex: project.color))
                            .frame(width: 9, height: 9)
                        Text(project.name)
                            .lineLimit(1)
                        Spacer()
                        Text("\(sessions.count)")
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
                    .accessibilityElement(children: .contain)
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
                            deleteProject(project)
                        }
                    }

                    if expandedProjects.contains(project.id) {
                        ForEach(sessions) { session in
                            HStack(spacing: 7) {
                                SessionDot(state: sessionStatus.states[session.id],
                                           startedAt: session.startedAt)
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
                            .padding(.leading, 20)
                            .tag(SidebarItem.session(session.id))
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            // The pointer-derived environment doesn't describe a MARKDOWNPRO_DB-pinned
            // database, so don't show a badge that would misrepresent it.
            if !store.environmentPinned, let color = store.activeEnvironment.badgeColor {
                HStack {
                    Text(store.activeEnvironment.label.uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(color))
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .accessibilityIdentifier("environmentBadge")
            }
        }
        .toolbar {
            if !store.environmentPinned, AppFlavor.current.environments.count > 1 {
                ToolbarItem(id: "environmentMenu") {
                    Menu {
                        Picker("Environment", selection: Binding(
                            get: { store.activeEnvironment },
                            set: { switchEnvironment(to: $0) }
                        )) {
                            ForEach(AppFlavor.current.environments, id: \.self) { env in
                                SwiftUI.Label(env.label, systemImage: env.icon).tag(env)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        SwiftUI.Label("Environment", systemImage: store.activeEnvironment.icon)
                    }
                    .help("Environment: \(store.activeEnvironment.label)")
                    .accessibilityIdentifier("environmentMenu")
                }
            }
            ToolbarItem(id: "appearanceMenu") {
                Menu {
                    Picker("Appearance", selection: $appearanceRaw) {
                        ForEach(AppAppearance.allCases) { option in
                            SwiftUI.Label(option.label, systemImage: option.icon).tag(option.rawValue)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    SwiftUI.Label("Appearance", systemImage: appearance.icon)
                }
                .help("Appearance: \(appearance.label)")
                .accessibilityIdentifier("appearanceMenu")
            }
            ToolbarItem {
                Button {
                    showNewProject = true
                } label: {
                    SwiftUI.Label("New Project", systemImage: "folder.badge.plus")
                }
                .help("New Project")
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .accessibilityIdentifier("newProjectButton")
            }
        }
        .sheet(isPresented: $showNewProject) {
            NewProjectSheet()
        }
        .onChange(of: selection) { _, item in
            guard case .session(let id) = item,
                  let session = registry.session(id: id) else { return }
            expandedProjects.insert(session.projectId)
        }
    }

    /// Switches environment, ending every session first.
    ///
    /// Sessions are keyed by project id alone, and each environment numbers its
    /// projects from 1, so a session that outlived the switch would either
    /// vanish from the sidebar with its shell still running against the old
    /// environment's repository, or reappear under whichever unrelated project
    /// inherited its id. A context switch ends them, exactly as a quit does.
    ///
    /// The teardown follows the switch rather than leading it: `switchEnvironment`
    /// rolls back and reports an error if the new database will not open, and
    /// nothing should have been killed for a switch that did not happen.
    private func switchEnvironment(to environment: AppEnvironment) {
        guard environment != store.activeEnvironment else { return }
        if registry.hasRunningSessions {
            guard RunningSessionsAlert.confirm(
                    runningCount: registry.runningCount,
                    consequence: "Switching environment stops every running Claude Code session. This can't be undone.",
                    proceedTitle: "Switch Anyway")
            else { return }
        }
        store.switchEnvironment(environment)
        guard store.activeEnvironment == environment else { return }
        registry.closeAll()
    }

    private func toggleExpanded(_ projectId: Int64) {
        if expandedProjects.contains(projectId) {
            expandedProjects.remove(projectId)
        } else {
            expandedProjects.insert(projectId)
        }
    }

    /// Tears down what this feature attached to `project` before the row (and
    /// its tasks) disappear from the database.
    ///
    /// A live session left in the registry would leak its shell under an id
    /// nothing can reach again, so every one closes through
    /// `SessionRegistry.close(_:)` — the only path that also terminates the
    /// pty and deletes its launch script. `expandedProjects` must forget the
    /// id too: `Database.swift:87` declares `id INTEGER PRIMARY KEY` with no
    /// `AUTOINCREMENT`, so SQLite can hand this id to the next project
    /// created, which would otherwise render pre-expanded.
    private func deleteProject(_ project: Project) {
        let projectSessions = registry.sessions(inProject: project.id)
        for session in projectSessions { registry.close(session) }

        switch selection {
        case .project(project.id), .projectTerminals(project.id):
            selection = .stats
        case .session(let id) where projectSessions.contains(where: { $0.id == id }):
            selection = .stats
        default:
            break
        }

        expandedProjects.remove(project.id)
        store.deleteProject(id: project.id)
    }

    /// The document navigator, inlined into the sidebar. Folders disclose their
    /// markdown files; selecting a file renders it in the detail pane.
    @ViewBuilder
    private var documentsSection: some View {
        Section {
            if docs.tree.isEmpty {
                Button {
                    docs.addFolder()
                } label: {
                    SwiftUI.Label("Add Folder…", systemImage: "folder.badge.plus")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            } else {
                OutlineGroup(docs.tree, children: \.children) { node in
                    if node.isDirectory {
                        SwiftUI.Label(node.name, systemImage: "folder")
                            .contextMenu {
                                if docs.isRoot(node.url.path) {
                                    Button("Remove Folder", role: .destructive) {
                                        docs.removeFolder(node.url.path)
                                    }
                                }
                            }
                    } else {
                        SwiftUI.Label(node.name, systemImage: "doc.text")
                            .tag(SidebarItem.document(node.url.path))
                    }
                }
            }
        } header: {
            HStack(spacing: 4) {
                Text("Documents")
                Spacer()
                Button {
                    docs.addFolder()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("Add Folder")
            }
        }
    }
}

struct NewProjectSheet: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var color = "#5E6AD2"

    private let palette = ["#5E6AD2", "#26B5CE", "#4CB782", "#F2C94C", "#F2994A", "#EB5757", "#BB87FC"]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Project")
                .font(.headline)
            TextField("Project name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(create)
                .accessibilityIdentifier("projectNameField")
            HStack(spacing: 8) {
                ForEach(palette, id: \.self) { hex in
                    Circle()
                        .fill(Color(hex: hex))
                        .frame(width: 20, height: 20)
                        .overlay {
                            if hex == color {
                                Circle().strokeBorder(.primary, lineWidth: 2)
                            }
                        }
                        .onTapGesture { color = hex }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("createProjectButton")
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func create() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        store.createProject(name: trimmed, color: color)
        dismiss()
    }
}
