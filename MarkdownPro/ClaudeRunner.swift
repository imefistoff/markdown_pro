import Foundation
import MarkdownProCore

/// Runs Claude Code in the background to apply the comments on a file. What it
/// did comes back through the database, like the work of any other agent.
@MainActor
final class ClaudeRunner: ObservableObject {
    static let shared = ClaudeRunner()

    enum Status: Equatable {
        case running(since: Date)
        /// Why the file is still waiting.
        case failed(String)
    }

    /// By document id. A finished run leaves nothing behind.
    @Published private(set) var statuses: [Int64: Status] = [:]
    private var processes: [Int64: Process] = [:]
    private static let timeLimit: TimeInterval = 15 * 60

    /// A Mac app doesn't get the shell's PATH, so look where the installers put it.
    static let executable: URL? = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let folders = ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return folders.map { "\($0)/claude" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map(URL.init(fileURLWithPath:))
    }()

    private static let server = Bundle.main.url(forAuxiliaryExecutable: "markdownpro-mcp")

    static var isAvailable: Bool { executable != nil && server != nil }

    /// `onExit` gets nil when Claude ended normally, or why it didn't.
    func start(_ document: LinkedDocument, databasePath: String, onExit: @escaping (String?) -> Void) {
        let id = document.id
        guard processes[id] == nil, let executable = Self.executable, let server = Self.server else { return }
        let run = HiddenClaudeRun(document: document, serverPath: server.path, databasePath: databasePath)

        let process = Process()
        process.executableURL = executable
        process.arguments = run.arguments
        process.currentDirectoryURL = URL(fileURLWithPath: run.folder)
        // Variables of a Claude session this app was started from would change the run.
        var environment = ProcessInfo.processInfo.environment
            .filter { !$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("ANTHROPIC_") }
        // A claude installed through npm needs to find node next to it.
        environment["PATH"] = "\(executable.deletingLastPathComponent().path):/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = environment
        let output = Pipe(), errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            statuses[id] = .failed(error.localizedDescription)
            return
        }
        processes[id] = process
        statuses[id] = .running(since: Date())

        let timeout = DispatchWorkItem { [weak self] in
            self?.stop(id, reason: "Stopped after 15 minutes")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.timeLimit, execute: timeout)

        Task.detached {
            // Read both at once, so neither pipe can fill up and block Claude.
            async let errorData = errors.fileHandleForReading.readDataToEndOfFile()
            let outputData = output.fileHandleForReading.readDataToEndOfFile()
            let failure = HiddenClaudeRun.failure(output: outputData, errors: await errorData, exitCode: {
                process.waitUntilExit()
                return process.terminationStatus
            }())
            await MainActor.run {
                timeout.cancel()
                // A stopped run has been dealt with, and another may have replaced it.
                guard self.processes[id] === process else { return }
                self.processes[id] = nil
                self.statuses[id] = nil
                onExit(failure)
            }
        }
    }

    func fail(_ id: Int64, reason: String) { statuses[id] = .failed(reason) }

    func stop(_ id: Int64, reason: String = "Stopped") {
        guard let process = processes.removeValue(forKey: id) else { return }
        process.terminate()
        statuses[id] = .failed(reason)
    }

    func clear(_ id: Int64) {
        stop(id)
        statuses[id] = nil
    }

    /// For quitting and for switching databases, where ids mean other files.
    func stopAll() {
        processes.values.forEach { $0.terminate() }
        processes = [:]
        statuses = [:]
    }
}
