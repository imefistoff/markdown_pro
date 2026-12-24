import Foundation
import MarkdownProCore

/// Asks Claude Code for its running chats. Blocking: call it off the main thread.
final class ChatWatcher: @unchecked Sendable {
    enum Failure: Error {
        case notInstalled
        case noAnswer
    }

    private static let timeLimit: TimeInterval = 5
    private let titles = ChatTitles(directory: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions"))

    func fetch() throws -> [Chat] {
        guard let command = Self.command else { throw Failure.notInstalled }
        let now = Date()
        return try ChatList.parse(run(command)).map { chat in
            var chat = chat
            if let id = chat.sessionId, let title = titles.title(forSession: id, now: now) { chat.name = title }
            return chat
        }
    }

    /// An app opened from Finder has no shell PATH, so look in the usual places.
    /// `MARKDOWNPRO_CLAUDE` points at a stand-in for testing.
    private static var command: URL? {
        if let override = ProcessInfo.processInfo.environment["MARKDOWNPRO_CLAUDE"], !override.isEmpty {
            return FileManager.default.isExecutableFile(atPath: override) ? URL(fileURLWithPath: override) : nil
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude"]
            .first(where: FileManager.default.isExecutableFile(atPath:))
            .map(URL.init(fileURLWithPath:))
    }

    private func run(_ command: URL) throws -> Data {
        let process = Process(), output = Pipe()
        process.executableURL = command
        process.arguments = ["agents", "--json"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let limit = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.timeLimit, execute: limit)
        defer { limit.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { throw Failure.noAnswer }
        return data
    }
}
