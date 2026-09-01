import Foundation

/// What a Claude Code session is doing, as reported by the status hook.
///
/// An unrecognised word is deliberately not a state: the sidebar shows an
/// unknown marker rather than guessing, because a wrong dot is worse than an
/// honest blank one.
public enum SessionState: String, Sendable, CaseIterable {
    case working
    case blocked
    case idle
    case ended
}

extension SessionState {
    /// Reads the state from a status file's contents. The file holds the state
    /// word followed by a timestamp; the timestamp exists for a human reading
    /// the directory and is ignored here.
    public static func parse(_ contents: String) -> SessionState? {
        guard let word = contents.split(whereSeparator: \.isWhitespace).first else { return nil }
        return SessionState(rawValue: String(word))
    }
}
