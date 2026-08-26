import Foundation

/// Where a bundled skill file goes in Claude Code's personal skills directory,
/// and whether what is already there matches it. The file content is injected
/// rather than read from a bundle: Core has no bundle, and the app target has no
/// unit-test target, so this is where the logic can actually be tested.
public enum SkillInstall {
    public enum State: Equatable {
        case notInstalled
        case installed
        case updateAvailable
    }

    /// Claude Code expects `<root>/<name>/SKILL.md`.
    public static func destination(root: URL, skillName: String) -> URL {
        root.appendingPathComponent("\(skillName)/SKILL.md")
    }

    public static func state(bundled: String, root: URL, skillName: String) -> State {
        guard let onDisk = try? String(contentsOf: destination(root: root, skillName: skillName),
                                       encoding: .utf8) else { return .notInstalled }
        return onDisk == bundled ? .installed : .updateAvailable
    }

    /// Overwrites whatever is there. The file is generated, not hand-edited;
    /// edits belong in the repo copy.
    public static func install(bundled: String, root: URL, skillName: String) throws {
        let target = destination(root: root, skillName: skillName)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try bundled.write(to: target, atomically: true, encoding: .utf8)
    }
}
