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
            CommandGroup(replacing: .appInfo) {
                Button("About \(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "MarkdownPro")") {
                    NSApplication.shared.orderFrontStandardAboutPanel(options: [
                        .applicationVersion: BuildInfo.label,
                        .version: "",
                    ])
                }
            }
        }
        Settings {
            AppSettingsView()
                .environmentObject(store)
        }
    }
}

/// Runs a final sync (if a folder is configured) before quitting, and refuses
/// to quit at all while a session is still running.
///
/// `willTerminate` fires only after termination is already committed, too
/// late to cancel — `applicationShouldTerminate` is the hook that can still
/// say no. The answer is synchronous because the alert is: nothing here waits
/// on anything, so there is nothing for `.terminateLater` to defer.
///
/// Quitting then closes every pty's master descriptor, which is what ends the
/// child shells — no explicit teardown needed here beyond the confirmation.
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
        guard RunningSessionsAlert.confirm(
                runningCount: sessions.runningCount,
                consequence: "Quitting stops every running Claude Code session. This can't be undone.",
                proceedTitle: "Quit Anyway")
        else { return .terminateCancel }

        SyncQuitHook.shared?()
        return .terminateNow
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
