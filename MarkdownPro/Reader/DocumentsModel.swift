import SwiftUI
import AppKit
import MarkdownProCore
import UniformTypeIdentifiers

extension UTType {
    static let markdown = UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
}

/// A node in the documents file tree.
struct FileNode: Identifiable, Hashable {
    let url: URL
    let isDirectory: Bool
    var children: [FileNode]?

    var id: String { url.path }
    var name: String { url.lastPathComponent }

    static func isDirectoryPath(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        return isDir.boolValue
    }
}

/// Owns the document navigator in the app's main sidebar and the open tabs: the
/// watched folders and single files, the file tree, and the live markdown of the
/// tabs shown so far (reloaded when a file changes on disk).
@MainActor
final class DocumentsModel: ObservableObject {
    struct LoadedText: Equatable {
        var markdown: String
        var modified: Date?
    }

    @Published private(set) var list = DocumentList()
    @Published private(set) var tree: [FileNode] = []
    @Published var tabs = DocumentTabs() { didSet { tabsChanged() } }
    /// Tabs are read when first shown, not all at launch.
    @Published private(set) var texts: [String: LoadedText] = [:]
    /// Whether the window shows the tabs rather than another section.
    @Published var isShowing = false {
        didSet { if isShowing != oldValue { ScratchRun.defaults.set(isShowing, forKey: showingKey) } }
    }
    /// Counts "Find Document" commands; the sidebar focuses its field on each.
    @Published var findRequests = 0
    /// Not published: scrolling must not redraw the window.
    var scrollPositions: [String: Double] = [:]
    weak var window: NSWindow?

    private var timer: Timer?
    private let rootsKey = "readerRootsData"
    private let filesKey = "readerFilesData"
    private let tabsKey = "readerTabsData"
    private let showingKey = "readerShowsTabs"

    init() {
        loadList()
        rebuildTree()
        restoreTabs()
        startWatching()
    }

    // MARK: - Tabs

    private func restoreTabs() {
        guard let data = ScratchRun.defaults.data(forKey: tabsKey),
              var saved = try? JSONDecoder().decode(DocumentTabs.self, from: data) else { return }
        saved.remove { !FileManager.default.fileExists(atPath: $0) }
        let wasShowing = ScratchRun.defaults.bool(forKey: showingKey)
        tabs = saved
        isShowing = wasShowing && saved.active != nil
        tabsChanged() // property observers don't run during init
    }

    private func tabsChanged() {
        ScratchRun.defaults.set(try? JSONEncoder().encode(tabs), forKey: tabsKey)
        if texts.keys.contains(where: { !tabs.contains($0) }) {
            texts = texts.filter { tabs.contains($0.key) }
        }
        scrollPositions = scrollPositions.filter { tabs.contains($0.key) }
        if let active = tabs.active, texts[active] == nil {
            texts[active] = LoadedText(
                markdown: (try? String(contentsOfFile: active, encoding: .utf8)) ?? "*Could not read file.*",
                modified: modificationDate(active))
        }
    }

    func reopenClosedTab() {
        tabs.reopenClosed { FileManager.default.fileExists(atPath: $0) }
    }

    // MARK: - Folders and files

    private func loadList() {
        func paths(_ key: String) -> [String] {
            guard let data = ScratchRun.defaults.data(forKey: key),
                  let decoded = try? JSONDecoder().decode([String].self, from: data) else { return [] }
            return decoded.filter { FileManager.default.fileExists(atPath: $0) }
        }
        list = DocumentList(folders: paths(rootsKey), files: paths(filesKey))
    }

    private func listChanged() {
        ScratchRun.defaults.set((try? JSONEncoder().encode(list.folders)) ?? Data(), forKey: rootsKey)
        ScratchRun.defaults.set((try? JSONEncoder().encode(list.files)) ?? Data(), forKey: filesKey)
        rebuildTree()
    }

    /// Asks for folders or markdown files to add. Returns the files among them, to open.
    func chooseItems() -> [String] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.markdown]
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return [] }
        return add(panel.urls).files
    }

    /// Adds files opened from Finder or dropped on the window.
    func add(_ urls: [URL]) -> (handled: Bool, files: [String]) {
        let result = list.add(urls)
        if result.handled { listChanged() }
        return result
    }

    /// Takes a folder off the list and closes the tabs it listed.
    func removeFolder(_ path: String) {
        list.removeFolder(path)
        listChanged()
        tabs.remove { $0.hasPrefix(path + "/") && !list.files.contains($0) && !list.isListedInFolder($0) }
    }

    func removeFile(_ path: String) {
        list.removeFile(path)
        listChanged()
        tabs.remove { $0 == path }
    }

    /// True for a root folder the user explicitly added (offers "Remove folder").
    func isRoot(_ path: String) -> Bool { list.folders.contains(path) }

    /// Ensure a file's folder is watched, then rebuild so it appears in the tree.
    func ensureFolder(for path: String) {
        let folder = (path as NSString).deletingLastPathComponent
        if !list.folders.contains(where: { path.hasPrefix($0 + "/") || $0 == folder }) {
            list.addFolder(folder)
        }
        listChanged()
    }

    // MARK: - Tree building

    /// Every file in the tree, for Find document.
    var allFiles: [String] {
        func files(_ nodes: [FileNode]) -> [String] {
            nodes.flatMap { $0.isDirectory ? files($0.children ?? []) : [$0.url.path] }
        }
        return files(tree)
    }

    private func rebuildTree() { tree = Self.buildTree(list) }

    /// Picks up files created since the tree was read, without blocking the window.
    func refreshTree() async {
        let list = list
        let fresh = await Task.detached { Self.buildTree(list) }.value
        if list == self.list, fresh != tree { tree = fresh }
    }

    private nonisolated static func buildTree(_ list: DocumentList) -> [FileNode] {
        let files = list.files.map { FileNode(url: URL(fileURLWithPath: $0), isDirectory: false, children: nil) }
        return files + list.folders.compactMap { path in
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return FileNode(url: URL(fileURLWithPath: path), isDirectory: true, children: scan(URL(fileURLWithPath: path), depth: 0))
        }
    }

    /// Recursively collects .md files (and directories that contain them).
    private nonisolated static func scan(_ directory: URL, depth: Int) -> [FileNode] {
        guard depth < DocumentList.maxDepth else { return [] }
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles])) ?? []
        var nodes: [FileNode] = []
        for item in contents.sorted(by: { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }) {
            // The listing resolves /tmp to /private/tmp; keep one path per file.
            let url = directory.appendingPathComponent(item.lastPathComponent)
            let isDirectory = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDirectory {
                let children = scan(url, depth: depth + 1)
                if !children.isEmpty {
                    nodes.append(FileNode(url: url, isDirectory: true, children: children))
                }
            } else if DocumentList.isMarkdown(url.path) {
                nodes.append(FileNode(url: url, isDirectory: false, children: nil))
            }
        }
        // Files before folders reads better in a docs tree.
        return nodes.sorted { !$0.isDirectory && $1.isDirectory }
    }

    // MARK: - Live reload

    private func modificationDate(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    private func startWatching() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for (path, text) in self.texts {
                    let current = self.modificationDate(path)
                    guard current != text.modified else { continue }
                    let markdown = (try? String(contentsOfFile: path, encoding: .utf8)) ?? text.markdown
                    self.texts[path] = LoadedText(markdown: markdown, modified: current)
                }
            }
        }
    }
}
