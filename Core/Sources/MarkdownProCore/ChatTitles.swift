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

    /// Newest first: a running chat's file was written recently.
    private func search(for id: String) -> Record? {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let found = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys)?
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("local_") }
            .map { ($0, (try? $0.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast) }
            .sorted { $0.1 > $1.1 } ?? []
        for (url, _) in found {
            guard let record = read(url), record.cliSessionId == id else { continue }
            files[id] = url
            return record
        }
        return nil
    }

    private func read(_ url: URL) -> Record? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
    }
}
