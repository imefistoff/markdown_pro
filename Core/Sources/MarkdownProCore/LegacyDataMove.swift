import Foundation

/// Before the release/dev split, one folder held all three databases. The dev
/// install takes its two with it on first launch. Prod is never touched, and a
/// destination that already exists is never overwritten — the file is left
/// where it is and reported.
public enum LegacyDataMove {
    static let sidecarSuffixes = ["", "-wal", "-shm"]

    @discardableResult
    public static func run(root: URL? = nil) -> [String] {
        let legacy = AppFlavor.supportDirectory(for: .release, root: root)
        let target = AppFlavor.supportDirectory(for: .dev, root: root)
        let skipped = AppFlavor.dev.environments.flatMap { moveDatabase(of: $0, from: legacy, to: target) }
        try? FileManager.default.removeItem(at: legacy.appendingPathComponent(Database.pointerFileName))
        return skipped
    }

    /// A database and its sidecars move as one unit: a WAL left beside a
    /// different main file can be replayed into the wrong database.
    private static func moveDatabase(of env: AppEnvironment, from source: URL, to target: URL) -> [String] {
        let fm = FileManager.default
        let names = sidecarSuffixes.map { Database.dbFileName(for: env) + $0 }
        let mainName = names[0]
        guard fm.fileExists(atPath: source.appendingPathComponent(mainName).path) else { return [] }
        if let clash = names.first(where: { fm.fileExists(atPath: target.appendingPathComponent($0).path) }) {
            return ["kept \(source.appendingPathComponent(mainName).path): \(target.appendingPathComponent(clash).path) already exists"]
        }
        do {
            try fm.moveItem(at: source.appendingPathComponent(mainName), to: target.appendingPathComponent(mainName))
        } catch {
            return ["could not move \(source.appendingPathComponent(mainName).path): \(error)"]
        }
        return names.dropFirst().compactMap { moveSidecar($0, from: source, to: target) }
    }

    private static func moveSidecar(_ name: String, from source: URL, to target: URL) -> String? {
        let from = source.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: from.path) else { return nil }
        do {
            try FileManager.default.moveItem(at: from, to: target.appendingPathComponent(name))
            return nil
        } catch {
            return "could not move \(from.path): \(error)"
        }
    }
}
