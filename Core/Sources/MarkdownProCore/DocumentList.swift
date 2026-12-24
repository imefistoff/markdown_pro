import Foundation

/// The paths shown in the sidebar's Documents section: watched folders, plus
/// single files that were opened from Finder or dropped on the window.
///
/// A single file is listed on its own rather than by watching its folder:
/// opening `~/Downloads/notes.md` must not scan all of Downloads.
public struct DocumentList: Equatable, Sendable {
    public private(set) var folders: [String]
    public private(set) var files: [String]

    /// How many folder levels below a watched folder the tree reads.
    public static let maxDepth = 6

    public init(folders: [String] = [], files: [String] = []) {
        self.folders = folders
        self.files = files
    }

    public static func isMarkdown(_ path: String) -> Bool {
        ["md", "markdown"].contains((path as NSString).pathExtension.lowercased())
    }

    /// Adds opened or dropped items, skipping what isn't a folder or a
    /// markdown file. Returns the last markdown file, which is the one to show.
    /// `handled` is false when nothing in `urls` could be used.
    public mutating func add(_ urls: [URL], fileManager: FileManager = .default) -> (handled: Bool, show: String?) {
        var handled = false
        var show: String?
        for url in urls where url.isFileURL {
            let path = url.standardizedFileURL.path
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                addFolder(path)
                handled = true
            } else if Self.isMarkdown(path) {
                addFile(path)
                handled = true
                show = path
            }
        }
        return (handled, show)
    }

    public mutating func addFolder(_ path: String) {
        if !folders.contains(path) { folders.append(path) }
        // Now listed inside the folder; a second row would share its selection.
        files = files.filter { !isListedInFolder($0) }
    }

    public mutating func addFile(_ path: String) {
        guard !files.contains(path), !isListedInFolder(path) else { return }
        files.append(path)
    }

    public mutating func removeFolder(_ path: String) { folders.removeAll { $0 == path } }
    public mutating func removeFile(_ path: String) { files.removeAll { $0 == path } }

    /// True when a watched folder's tree shows this file. The tree skips hidden
    /// items and stops at `maxDepth`, so being under the folder isn't enough.
    public func isListedInFolder(_ path: String) -> Bool {
        folders.contains { folder in
            let prefix = folder.hasSuffix("/") ? folder : folder + "/"
            guard path.hasPrefix(prefix) else { return false }
            let parts = path.dropFirst(prefix.count).split(separator: "/")
            return parts.count <= Self.maxDepth && !parts.contains { $0.hasPrefix(".") }
        }
    }
}
