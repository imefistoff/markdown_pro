import Foundation

/// `MARKDOWNPRO_DB` used to isolate only the *database*. Everything else the app
/// remembers — document root folders, the sync target, the GitHub token — lives
/// in UserDefaults and the login Keychain, both keyed by bundle id and therefore
/// shared with the real board. So a scratch run (a UI test, a throwaway launch)
/// would restore the user's document roots, rebuild a sync engine pointed at
/// their real sync repo, and read their Keychain item — which is both wrong and
/// the reason every test launch prompted for a password and for folder access.
///
/// A pinned database now means an isolated *run*: its own defaults suite, and
/// no Keychain or sync access at all.
enum ScratchRun {
    /// True when `MARKDOWNPRO_DB` pins the database to a specific file.
    static let isActive = !(ProcessInfo.processInfo.environment["MARKDOWNPRO_DB"] ?? "").isEmpty

    /// Defaults for this run: a per-database suite when pinned, else the real
    /// user defaults. Per-database (not one shared "scratch" suite) so two
    /// scratch databases can't see each other's state either.
    static let defaults: UserDefaults = {
        guard let db = ProcessInfo.processInfo.environment["MARKDOWNPRO_DB"], !db.isEmpty else {
            return .standard
        }
        let suite = "com.markdownpro.app.scratch." + String(format: "%08x", UInt32(truncatingIfNeeded: db.hashValue))
        return UserDefaults(suiteName: suite) ?? .standard
    }()
}
