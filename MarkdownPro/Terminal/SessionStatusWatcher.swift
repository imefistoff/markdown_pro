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
