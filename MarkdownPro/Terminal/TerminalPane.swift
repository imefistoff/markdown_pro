import SwiftUI
import SwiftTerm

/// Bridges one session's terminal into SwiftUI.
///
/// `updateNSView` is empty by design: the view is the session's, already
/// configured and already running a process. There is nothing for a redraw to
/// apply, and swapping the view would kill the child.
struct TerminalPane: NSViewRepresentable {
    let session: TerminalSession

    func makeNSView(context: Context) -> LocalProcessTerminalView { session.view }

    func updateNSView(_ view: LocalProcessTerminalView, context: Context) {}
}
