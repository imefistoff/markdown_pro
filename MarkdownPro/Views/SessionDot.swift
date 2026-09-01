import SwiftUI
import MarkdownProCore

/// The status dot. A nil state is not "idle" — it means nothing has reported,
/// and it draws hollow so the difference is visible.
struct SessionDot: View {
    let state: SessionState?

    var body: some View {
        Circle()
            .fill(fill)
            .overlay { if state == nil { Circle().stroke(Color.secondary, lineWidth: 1) } }
            .frame(width: 9, height: 9)
            .help(tooltip)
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
        case nil: return "No status reported"
        }
    }
}
