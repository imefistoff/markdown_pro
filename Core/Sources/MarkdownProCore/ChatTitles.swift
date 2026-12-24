import Foundation

/// The sidebar titles of Claude Desktop's chats. `claude agents --json` makes up
/// names such as `markdown-pro-54` for some of them; the real title is in
/// Desktop's own session files. Those files are undocumented, so every failure
/// here is just "no title" and the caller falls back.
public final class ChatTitles {
    static let refreshAfter: TimeInterval = 30

    private struct Record: Decodable {
        let cliSessionId: String?
        let title: String?
    }

    private let directory: URL
    private var files: [String: URL] = [:]
    private var newestSeen = Date.distantPast
    private var titles: [String: (title: String?, at: Date)] = [:]

    public init(directory: URL) { self.directory = directory }

    public func title(forSession id: String, now: Date) -> String? {
        if let known = titles[id], now.timeIntervalSince(known.at) < Self.refreshAfter { return known.title }
        let title = (files[id].flatMap(read).flatMap { $0.cliSessionId == id ? $0 : nil } ?? search(for: id))?
            .title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = title?.isEmpty == false ? title : nil
        titles[id] = (result, now)
        return result
    }

    /// Reads every file once, then only those changed since: a terminal session
    /// has no file, and must not cost a full read of the folder each time.
    private func search(for id: String) -> Record? {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let since = newestSeen
        for case let url as URL in FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) ?? .init()
        where url.pathExtension == "json" && url.lastPathComponent.hasPrefix("local_") {
            let changed = (try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
            guard changed >= since else { continue }
            newestSeen = max(newestSeen, changed)
            if let session = read(url)?.cliSessionId { files[session] = url }
        }
        return files[id].flatMap(read).flatMap { $0.cliSessionId == id ? $0 : nil }
    }

    private func read(_ url: URL) -> Record? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
    }
}
