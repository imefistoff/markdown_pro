import Foundation

/// The open document tabs and the rules for opening, closing and ordering them.
/// A file is open at most once, so its path identifies its tab. Pinned tabs
/// always come first.
public struct DocumentTabs: Equatable, Sendable {
    public struct Tab: Codable, Equatable, Identifiable, Sendable {
        public var path: String
        public var isPinned = false
        public var id: String { path }
    }

    public enum CloseScope: Sendable { case tab, others, all, left, right }

    public private(set) var tabs: [Tab] = []
    public private(set) var active: String?
    /// Most recently closed last.
    public private(set) var closed: [String] = []

    private static let maxClosed = 20

    public init() {}

    public func contains(_ path: String) -> Bool { index(of: path) != nil }

    private func index(of path: String?) -> Int? { tabs.firstIndex { $0.path == path } }
    private var pinnedCount: Int { tabs.filter(\.isPinned).count }

    // MARK: - Opening

    /// Shows a file in the current tab, unless it is already open or the
    /// current tab is pinned.
    public mutating func show(_ path: String) {
        if !contains(path), let current = index(of: active), !tabs[current].isPinned {
            tabs[current].path = path
            closed.removeAll { $0 == path }
            active = path
        } else {
            open(path)
        }
    }

    /// Shows a file in a tab of its own, next to the current one.
    public mutating func open(_ path: String) {
        if !contains(path) {
            let next = index(of: active).map { $0 + 1 } ?? tabs.count
            tabs.insert(Tab(path: path), at: max(next, pinnedCount))
        }
        closed.removeAll { $0 == path }
        active = path
    }

    public mutating func activate(_ path: String) {
        if contains(path) { active = path }
    }

    /// Moves to the next (1) or previous (-1) tab, wrapping around.
    public mutating func step(_ offset: Int) {
        guard let current = index(of: active) else { return }
        active = tabs[(current + offset + tabs.count) % tabs.count].path
    }

    // MARK: - Closing

    /// The tabs `close` would close. Only `.tab` closes a pinned one.
    public func closable(_ scope: CloseScope, around path: String) -> [String] {
        guard let index = index(of: path) else { return [] }
        let candidates: [Tab]
        switch scope {
        case .tab: return [path]
        case .others: candidates = tabs.filter { $0.path != path }
        case .all: candidates = tabs
        case .left: candidates = Array(tabs[..<index])
        case .right: candidates = Array(tabs[(index + 1)...])
        }
        return candidates.filter { !$0.isPinned }.map(\.path)
    }

    public mutating func close(_ scope: CloseScope, around path: String) {
        let closing = closable(scope, around: path)
        if let active, closing.contains(active), !closing.contains(path) { self.active = path }
        remove { closing.contains($0) }
        closed = Array((closed + closing).suffix(Self.maxClosed))
    }

    /// Drops tabs without remembering them. If the active one goes, the nearest
    /// remaining tab to its right takes over, else the nearest to its left.
    public mutating func remove(where shouldRemove: (String) -> Bool) {
        let current = index(of: active)
        let old = tabs
        tabs.removeAll { shouldRemove($0.path) }
        guard let current, !contains(old[current].path) else { return }
        let nearest = old[current...].first { contains($0.path) } ?? old[..<current].last { contains($0.path) }
        active = nearest?.path
    }

    /// Opens the tab closed last that `exists` accepts.
    public mutating func reopenClosed(where exists: (String) -> Bool) {
        while let path = closed.popLast() {
            if exists(path) { return open(path) }
        }
    }

    // MARK: - Order

    public mutating func setPinned(_ path: String, _ pinned: Bool) {
        guard let index = index(of: path), tabs[index].isPinned != pinned else { return }
        var tab = tabs.remove(at: index)
        tab.isPinned = pinned
        tabs.insert(tab, at: pinnedCount)
    }

    /// Moves a tab to `index`, keeping pinned tabs before the others.
    public mutating func move(_ path: String, to index: Int) {
        guard let from = self.index(of: path) else { return }
        let tab = tabs.remove(at: from)
        let range = tab.isPinned ? 0...pinnedCount : pinnedCount...tabs.count
        tabs.insert(tab, at: min(max(index, range.lowerBound), range.upperBound))
    }

    // MARK: - Names

    /// For a file whose name another tab shares, the part of its folder path
    /// that tells them apart. Nil when the name is enough.
    public func folderHint(for path: String) -> String? {
        let parts = path.split(separator: "/")
        let twins = tabs.map { $0.path.split(separator: "/") }.filter { $0.last == parts.last && $0 != parts }
        guard !twins.isEmpty, parts.count > 1 else { return nil }
        let folders = parts.dropLast()
        for count in 1...folders.count {
            let suffix = parts.suffix(count + 1)
            if !twins.contains(where: { $0.suffix(count + 1) == suffix }) {
                return folders.suffix(count).joined(separator: "/")
            }
        }
        return folders.joined(separator: "/")
    }
}

extension DocumentTabs: Codable {
    private enum CodingKeys: CodingKey { case tabs, active }
}
