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
        var skipped: [String] = []
        for env in AppFlavor.dev.environments {
            for suffix in sidecarSuffixes {
                let name = Database.dbFileName(for: env) + suffix
                skipped += move(name, from: legacy, to: target)
            }
        }
        try? FileManager.default.removeItem(at: legacy.appendingPathComponent(Database.pointerFileName))
        return skipped
    }

    private static func move(_ name: String, from source: URL, to target: URL) -> [String] {
        let from = source.appendingPathComponent(name)
        let to = target.appendingPathComponent(name)
        let fm = FileManager.default
        guard fm.fileExists(atPath: from.path) else { return [] }
        guard !fm.fileExists(atPath: to.path) else { return ["kept \(from.path): \(to.path) already exists"] }
        do {
            try fm.moveItem(at: from, to: to)
            return []
        } catch {
            return ["could not move \(from.path): \(error)"]
        }
    }
}
