import Foundation

/// The human-readable build, stamped by scripts/build-phase-stamp.sh.
enum BuildInfo {
    static var label: String {
        Bundle.main.object(forInfoDictionaryKey: "MarkdownProBuildLabel") as? String ?? "unstamped"
    }
}
