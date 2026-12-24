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

/// Owns the document navigator that now lives inside the app's main sidebar:
/// the watched folders and single files, the file tree, the active file, and its live
/// markdown (reloaded when the file changes on disk).
@MainActor
final class DocumentsModel: ObservableObject {
    @Published private(set) var list = DocumentList()
    @Published private(set) var tree: [FileNode] = []
    @Published private(set) var activePath: String?
    @Published private(set) var markdown: String = ""

    private var lastModified: Date?
    private var timer: Timer?
    private let rootsKey = "readerRootsData"
    private let filesKey = "readerFilesData"

    init() {
        loadList()
        rebuildTree()
        startWatching()
    }

    var activeBaseURL: URL? {
        activePath.map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
    }

    var activeName: String? {
        activePath.map { ($0 as NSString).lastPathComponent }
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

    /// Asks for folders or markdown files to add. Returns the file to show, if any.
    func chooseItems() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.markdown]
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return nil }
        return add(panel.urls).show
    }

    /// Adds files opened from Finder or dropped on the window.
    func add(_ urls: [URL]) -> (handled: Bool, show: String?) {
        let result = list.add(urls)
        if result.handled { listChanged() }
        return result
    }

    func removeFolder(_ path: String) {
        list.removeFolder(path)
        listChanged()
        if let active = activePath, active.hasPrefix(path + "/") || active == path {
            activePath = nil
            markdown = ""
        }
    }

    func removeFile(_ path: String) {
        list.removeFile(path)
        listChanged()
        if activePath == path {
            activePath = nil
            markdown = ""
        }
    }

    /// True for a root folder the user explicitly added (offers "Remove folder").
    func isRoot(_ path: String) -> Bool { list.folders.contains(path) }

    // MARK: - Selection

    /// Make a file active and load it (from a sidebar click or "Open in Reader").
    func activate(_ path: String) {
        guard !FileNode.isDirectoryPath(path) else { return }
        activePath = path
        markdown = (try? String(contentsOfFile: path, encoding: .utf8)) ?? "*Could not read file.*"
        lastModified = modificationDate(path)
    }

    /// Ensure a file's folder is watched, then rebuild so it appears in the tree.
    func ensureFolder(for path: String) {
        let folder = (path as NSString).deletingLastPathComponent
        if !list.folders.contains(where: { path.hasPrefix($0 + "/") || $0 == folder }) {
            list.addFolder(folder)
        }
        listChanged()
    }

    // MARK: - Tree building

    private func rebuildTree() {
        let files = list.files.map { FileNode(url: URL(fileURLWithPath: $0), isDirectory: false, children: nil) }
        tree = files + list.folders.compactMap { path in
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return FileNode(url: URL(fileURLWithPath: path), isDirectory: true, children: scan(URL(fileURLWithPath: path), depth: 0))
        }
    }

    /// Recursively collects .md files (and directories that contain them).
    private func scan(_ directory: URL, depth: Int) -> [FileNode] {
        guard depth < DocumentList.maxDepth else { return [] }
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles])) ?? []
        var nodes: [FileNode] = []
        for url in contents.sorted(by: { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }) {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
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
                guard let self, let path = self.activePath else { return }
                let current = self.modificationDate(path)
                if current != self.lastModified {
                    self.lastModified = current
                    self.markdown = (try? String(contentsOfFile: path, encoding: .utf8)) ?? self.markdown
                }
            }
        }
    }
}
