import Foundation

/// Which install this process belongs to. Stamped into the built Info.plist
/// as `MarkdownProFlavor` by `scripts/build-phase-stamp.sh`. The MCP server
/// sits in the app's `Contents/MacOS`, so `Bundle.main` is the app bundle
/// and it reads the same key.
public enum AppFlavor: String, Sendable {
    case release, dev

    static let infoKey = "MarkdownProFlavor"

    public static var current: AppFlavor { from(infoDictionary: Bundle.main.infoDictionary) }

    /// Anything but an exact `"release"` is dev: a plain `swift build` binary,
    /// a test runner, a typo — none of them may reach the real board.
    static func from(infoDictionary: [String: Any]?) -> AppFlavor {
        (infoDictionary?[infoKey] as? String) == AppFlavor.release.rawValue ? .release : .dev
    }

    public var supportDirectoryName: String {
        switch self {
        case .release: "MarkdownPro"
        case .dev: "MarkdownPro-Dev"
        }
    }

    public var environments: [AppEnvironment] {
        switch self {
        case .release: [.prod]
        case .dev: [.dev, .test]
        }
    }

    public var defaultEnvironment: AppEnvironment { environments[0] }

    public static func supportDirectory(for flavor: AppFlavor = .current, root: URL? = nil) -> URL {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent(flavor.supportDirectoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
