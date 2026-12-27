import SwiftUI
import MarkdownProCore

enum SidebarItem: Hashable {
    case stats
    case review
    case document(String)   // a markdown file path, selected in the sidebar
    case project(Int64)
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
    @StateObject private var docs = DocumentsModel()
    @State private var selection: SidebarItem? = .stats
    @AppStorage("appAppearance") private var appearanceRaw = AppAppearance.system.rawValue
    @State private var isDropTargeted = false
    @State private var columns = NavigationSplitViewVisibility.automatic
    /// Where closing the last tab goes back to.
    @State private var lastSection = SidebarItem.stats

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(selection: $selection, docs: docs)
                .navigationSplitViewColumnWidth(min: 210, ideal: 240)
        } detail: {
            switch selection {
            case .stats, nil:
                StatsView()
            case .review:
                ReviewCenterView()
            case .document:
                DocumentPane(docs: docs)
            case .project(let id):
                if let project = store.projects.first(where: { $0.id == id }) {
                    ProjectView(project: project)
                } else {
                    ContentUnavailableView("Project not found", systemImage: "folder.badge.questionmark")
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            openDocuments(urls)
        } isTargeted: { isDropTargeted = $0 }
        .overlay(alignment: .bottom) {
            if isDropTargeted {
                SwiftUI.Label("Drop to add to Documents", systemImage: "doc.badge.plus")
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.accentColor))
                    .padding(.bottom, 16)
                    .allowsHitTesting(false)
            }
        }
        .environment(\.openDocuments) { openDocuments($0) }
        // Files opened from Finder go to a window that's already open.
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        .onOpenURL { openDocuments([$0]) }
        .onReceive(ChangeNotifications.shared.$openedPath) { path in
            guard let path else { return }
            ChangeNotifications.shared.openedPath = nil
            openDocuments([URL(fileURLWithPath: path)])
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
        .background(DocumentWindowReader(docs: docs))
        // `selection` decides what the window shows, `docs.tabs.active` which
        // tab. The next four keep them in step.
        .onAppear { if docs.isShowing { showTabs() } }
        .onChange(of: selection) { _, sel in
            if case .document(let path) = sel {
                docs.tabs.show(path)
                docs.isShowing = true
            } else {
                docs.isShowing = false
                lastSection = sel ?? .stats
            }
            // Or opening the same document in Review again would change nothing.
            if sel != .review { store.manualReviewDocument = nil }
        }
        .onChange(of: docs.tabs.active) { _, active in
            guard case .document = selection else { return }
            if active != nil { showTabs() } else { selection = sectionToReturnTo }
        }
        .onChange(of: docs.isShowing) { _, isShowing in
            if isShowing { showTabs() }
        }
        .onChange(of: docs.findRequests) { _, _ in columns = .all }
        .onChange(of: store.pendingReaderURL) { _, url in
            guard let url else { return }
            store.pendingReaderURL = nil
            docs.ensureFolder(for: url.path)
            docs.tabs.open(url.path)
            showTabs()
        }
        .onChange(of: store.manualReviewDocument?.id) { _, id in
            guard id != nil else { return }
            selection = .review
        }
        .sheet(item: $store.activeSheet) { sheet in
            switch sheet {
            case .export(let preselected):
                ExportSheet(preselected: preselected)
                    .environmentObject(store)
            case .importBundle(let preview, let url):
                ImportSheet(preview: preview, url: url)
                    .environmentObject(store)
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
            // Each environment numbers its projects from 1, so the old
            // selection may name an unrelated project.
            selection = .stats
        }
    }

    private func showTabs() {
        if let active = docs.tabs.active { selection = .document(active) }
    }

    private var sectionToReturnTo: SidebarItem {
        if case .project(let id) = lastSection, !store.projects.contains(where: { $0.id == id }) { return .stats }
        return lastSection
    }

    /// Lists files from Finder under Documents and opens each in a tab.
    @discardableResult
    private func openDocuments(_ urls: [URL]) -> Bool {
        let result = docs.add(urls)
        result.files.forEach { docs.tabs.open($0) }
        if !result.files.isEmpty { showTabs() }
        if !result.handled { store.toast = "Only Markdown files and folders can be added" }
        return result.handled
    }
}

extension EnvironmentValues {
    /// Lists dropped files under Documents, for views that take drops themselves.
    @Entry var openDocuments: @MainActor ([URL]) -> Void = { _ in }
}

extension NSItemProvider {
    func loadFileURL() async -> URL? {
        await withCheckedContinuation { continuation in
            _ = loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
    }
}

struct SidebarView: View {
    @EnvironmentObject private var store: Store
    @Binding var selection: SidebarItem?
    @ObservedObject var docs: DocumentsModel
    @State private var showNewProject = false
    @State private var query = ""
    /// The tab the arrow keys opened last.
    @State private var keyboardTab: String?
    @State private var expandedFolders: Set<String> = []
    @FocusState private var isFinding: Bool
    @AppStorage("appAppearance") private var appearanceRaw = AppAppearance.system.rawValue

    private var appearance: AppAppearance { AppAppearance(rawValue: appearanceRaw) ?? .system }

    var body: some View {
        ScrollViewReader { proxy in
            list.onChange(of: docs.findRequests) { _, _ in
                proxy.scrollTo(Self.findFieldID)
                // Once the sidebar is on screen, if it was hidden.
                DispatchQueue.main.async { isFinding = true }
            }
        }
    }

    private static let findFieldID = "findDocument"

    /// A click opens a document in a tab of its own. Moving through the list
    /// with the arrow keys reuses one tab, or every file passed would open one.
    /// Clicks that would clear the selection are ignored: something is always
    /// showing.
    private var rowSelection: Binding<SidebarItem?> {
        Binding {
            selection
        } set: { item in
            guard let item else { return }
            if case .document(let path) = item, !docs.tabs.contains(path) {
                if NSApp.currentEvent?.type != .keyDown {
                    docs.tabs.open(path)
                } else {
                    if let active = docs.tabs.active, active == keyboardTab { docs.tabs.show(path) } else { docs.tabs.open(path) }
                    keyboardTab = path
                }
            }
            selection = item
        }
    }

    private var list: some View {
        List(selection: rowSelection) {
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
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Color(hex: project.color))
                            .frame(width: 9, height: 9)
                        Text(project.name)
                            .lineLimit(1)
                        Spacer()
                        if project.taskCount > 0 {
                            Text("\(Int((project.progress * 100).rounded()))%")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    .tag(SidebarItem.project(project.id))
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
                            set: { store.switchEnvironment($0) }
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
    }

    private func deleteProject(_ project: Project) {
        if case .project(project.id) = selection { selection = .stats }
        store.deleteProject(id: project.id)
    }

    private func chooseDocuments() {
        openInTabs(docs.chooseItems())
    }

    private func openInTabs(_ paths: [String]) {
        paths.forEach { docs.tabs.open($0) }
        if let last = paths.last { selection = .document(last) }
    }

    /// Takes the file off the list; the file itself stays on disk.
    private func removeDocument(_ path: String) {
        docs.removeFile(path)
    }

    private func documentRow(_ path: String, showsFolder: Bool = false) -> some View {
        SwiftUI.Label {
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Text((path as NSString).lastPathComponent)
                    if showsFolder {
                        Text((((path as NSString).deletingLastPathComponent) as NSString).lastPathComponent)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                ChangeDot(state: store.fileDocuments[path]?.state)
            }
        } icon: {
            Image(systemName: "doc.text")
        }
        .help(path)
        .tag(SidebarItem.document(path))
        .contextMenu {
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
            if docs.list.files.contains(path) {
                Button("Remove from Documents") { removeDocument(path) }
            }
        }
    }

    /// A file, or a folder that a click on its title opens and closes.
    /// `AnyView` because the function calls itself.
    private func treeRow(_ node: FileNode) -> AnyView {
        guard node.isDirectory else { return AnyView(documentRow(node.url.path)) }
        let path = node.url.path
        let isExpanded = Binding {
            expandedFolders.contains(path)
        } set: { expanded in
            if expanded { expandedFolders.insert(path) } else { expandedFolders.remove(path) }
        }
        return AnyView(
            DisclosureGroup(isExpanded: isExpanded) {
                ForEach(node.children ?? []) { treeRow($0) }
            } label: {
                SwiftUI.Label(node.name, systemImage: "folder")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation { isExpanded.wrappedValue.toggle() } }
                    .contextMenu {
                        if docs.isRoot(path) {
                            Button("Remove Folder", role: .destructive) { docs.removeFolder(path) }
                        }
                    }
            })
    }

    private var findField: some View {
        TextField("Find document…", text: $query)
            .textFieldStyle(.roundedBorder)
            .focused($isFinding)
            .onSubmit {
                guard let first = DocumentList.search(query, in: docs.allFiles).first else { return }
                query = ""
                isFinding = false
                openInTabs([first])
            }
            .onExitCommand {
                query = ""
                isFinding = false
            }
            .onChange(of: isFinding) { _, finding in
                if finding { Task { await docs.refreshTree() } }
            }
            .selectionDisabled()
            .id(Self.findFieldID)
            .accessibilityIdentifier("findDocumentField")
    }

    /// The document navigator, inlined into the sidebar. Folders disclose their
    /// markdown files; selecting a file renders it in the detail pane.
    @ViewBuilder
    private var documentsSection: some View {
        Section {
            if docs.tree.isEmpty {
                Button {
                    chooseDocuments()
                } label: {
                    SwiftUI.Label("Add Files or Folders…", systemImage: "folder.badge.plus")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            } else {
                findField
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    ForEach(docs.tree) { treeRow($0) }
                } else {
                    let matches = DocumentList.search(query, in: docs.allFiles)
                    ForEach(matches, id: \.self) { documentRow($0, showsFolder: true) }
                    if matches.isEmpty {
                        Text("No matching documents").foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            HStack(spacing: 4) {
                Text("Documents")
                Spacer()
                if !docs.isShowing, let active = docs.tabs.active {
                    Button {
                        selection = .document(active)
                    } label: {
                        Image(systemName: "rectangle.stack")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("Show Open Tabs")
                    .accessibilityLabel("Show Open Tabs")
                }
                Button {
                    chooseDocuments()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("Add Files or Folders")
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
