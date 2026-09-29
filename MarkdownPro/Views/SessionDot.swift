import SwiftUI
import MarkdownProCore

/// The status dot. A nil state is not "idle" — it means nothing has reported,
/// and it draws hollow so the difference is visible.
struct SessionDot: View {
    let state: SessionState?
    /// When the session spawned. Nothing can have reported in a session's first
    /// moments, so the dot only says the hook may be missing once this is
    /// `hookGrace` old.
    let startedAt: Date

    @State private var graceElapsed = false

    /// The spec's five seconds: long enough for `claude` to start and fire its
    /// first hook, short enough to answer "why is my dot dark?" while the user
    /// is still looking at it.
    private static let hookGrace: TimeInterval = 5

    var body: some View {
        Circle()
            .fill(fill)
            .overlay { if state == nil { Circle().stroke(Color.secondary, lineWidth: 1) } }
            .frame(width: 9, height: 9)
            .help(tooltip)
            .task(id: startedAt) {
                let remaining = Self.hookGrace - Date().timeIntervalSince(startedAt)
                if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
                graceElapsed = true
            }
    }

    private var fill: Color {
        switch state {
        case .working: return .orange
        case .blocked: return .blue
        case .idle: return .secondary.opacity(0.5)
        case .ended: return .secondary.opacity(0.25)
        case nil: return .clear
        }
    }

    private var tooltip: String {
        switch state {
        case .working: return "Working"
        case .blocked: return "Waiting for you"
        case .idle: return "Idle"
        case .ended: return "Ended"
        case nil:
            return graceElapsed
                ? "No status reported. Bare shells never report; a task session needs the session-status hook."
                : "No status reported yet"
        }
    }
}
