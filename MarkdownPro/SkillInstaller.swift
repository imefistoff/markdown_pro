import Foundation
import MarkdownProCore

/// Installs the bundled round-table skill into Claude Code's personal skills
/// directory. The bundled resource is named `round-table.skill.md` because the
/// Xcode synchronized folder flattens resources into Contents/Resources/, where
/// a file literally called `SKILL.md` collides with the second skill we ship; it
/// installs *as* `SKILL.md`, which is the name Claude Code expects.
enum SkillInstaller {
    static let skillName = "round-table"

    /// `~/.claude/skills` — created on install if absent. The app is not
    /// sandboxed (no entitlements file, no ENABLE_APP_SANDBOX), so it may write
    /// here; WarpLauncher already writes into ~/.warp the same way.
    static var defaultRoot: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".claude/skills", isDirectory: true)
    }

    /// Always shown in Settings, so where the file went is never a mystery.
    static var destinationPath: String {
        SkillInstall.destination(root: defaultRoot, skillName: skillName).path
    }

    private static var bundled: String? {
        guard let url = Bundle.main.url(forResource: "round-table.skill", withExtension: "md")
        else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    static func state() -> SkillInstall.State {
        guard let bundled else { return .notInstalled }
        return SkillInstall.state(bundled: bundled, root: defaultRoot, skillName: skillName)
    }

    static func install() throws {
        guard let bundled else {
            throw NSError(domain: "SkillInstaller", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The round-table skill is missing from the app bundle."
            ])
        }
        try SkillInstall.install(bundled: bundled, root: defaultRoot, skillName: skillName)
    }
}
