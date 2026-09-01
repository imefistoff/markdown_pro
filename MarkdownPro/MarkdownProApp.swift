import SwiftUI
import AppKit
import MarkdownProCore

@main
struct MarkdownProApp: App {
    @StateObject private var store = Store()
    @StateObject private var sessions: SessionRegistry
    @StateObject private var sessionStatus: SessionStatusWatcher
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// Wires `sessions.onClose` to `sessionStatus.forget` once, at construction,
    /// rather than on every view appearance.
    init() {
        let sessions = SessionRegistry()
        let sessionStatus = SessionStatusWatcher()
        sessions.onClose = sessionStatus.forget
        _sessions = StateObject(wrappedValue: sessions)
        _sessionStatus = StateObject(wrappedValue: sessionStatus)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(sessions)
                .environmentObject(sessionStatus)
                .frame(minWidth: 1080, minHeight: 660)
                // `@NSApplicationDelegateAdaptor` builds `appDelegate` from a bare
                // initializer, before `sessions` exists — hand it over once the
                // window appears instead of threading it through the adaptor.
                .onAppear { appDelegate.sessions = sessions }
        }
        .commands {
            ExportImportCommands(store: store)
        }
        Settings {
            SyncSettingsView()
                .environmentObject(store)
        }
    }
}

/// Runs a final sync (if a folder is configured) before quitting, and refuses
/// to quit at all while a session is still running.
///
/// `willTerminate` fires only after termination is already committed, too
/// late to cancel — `applicationShouldTerminate` is the hook that can still
/// say no. A running session answers `.terminateLater` and asks; quitting
/// then closes every pty's master descriptor, which is what actually ends
/// the child shells (measured in `SessionRegistry.close(_:)`'s own doc
/// comment) — no explicit teardown needed here beyond the confirmation.
///
/// `Store.init()` sets `SyncQuitHook.shared`; if no sync folder is configured
/// the hook still exists but `Store.syncNow()` is a no-op.
final class AppDelegate: NSObject, NSApplicationDelegate {
    var sessions: SessionRegistry?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let sessions, sessions.hasRunningSessions else {
            SyncQuitHook.shared?()
            return .terminateNow
        }

        let runningCount = sessions.sessions.filter { !$0.hasExited }.count
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = runningCount == 1
            ? "1 session is still running."
            : "\(runningCount) sessions are still running."
        alert.informativeText = "Quitting stops every running Claude Code session. This can't be undone."
        // "Cancel" goes first: NSAlert makes the first button the Return-triggered
        // default, and a stray Return on this dialog must not be the thing that
        // kills every running session.
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway")
        alert.buttons.last?.hasDestructiveAction = true

        let shouldQuit = alert.runModal() == .alertSecondButtonReturn
        if shouldQuit { SyncQuitHook.shared?() }
        NSApp.reply(toApplicationShouldTerminate: shouldQuit)
        return .terminateLater
    }
}

/// File ▸ Import / Export Projects.
struct ExportImportCommands: Commands {
    @ObservedObject var store: Store

    var body: some Commands {
        CommandGroup(replacing: .importExport) {
            Button("Import Projects…", action: chooseImportFile)
            Button("Export Projects…") {
                store.activeSheet = .export(preselected: [])
            }
        }
    }

    private func chooseImportFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.beginImport(from: url)
    }
}
