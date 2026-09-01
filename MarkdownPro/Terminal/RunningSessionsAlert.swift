import AppKit

/// The one confirmation shown before an action that ends every running
/// session. Quitting and switching environment destroy the same processes, so
/// they must not drift into asking different questions.
enum RunningSessionsAlert {
    /// True when the user chose to go ahead. `consequence` is the sentence they
    /// are agreeing to; `proceedTitle` labels the destructive button.
    @MainActor
    static func confirm(runningCount: Int, consequence: String, proceedTitle: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = runningCount == 1
            ? "1 session is still running."
            : "\(runningCount) sessions are still running."
        alert.informativeText = consequence
        // "Cancel" goes first: NSAlert makes the first button the Return-triggered
        // default, and a stray Return on this dialog must not be the thing that
        // kills every running session.
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: proceedTitle)
        alert.buttons.last?.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
