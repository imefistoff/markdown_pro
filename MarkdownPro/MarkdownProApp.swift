import SwiftUI
import AppKit
import MarkdownProCore

@main
struct MarkdownProApp: App {
    @StateObject private var store = Store()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 1080, minHeight: 660)
        }
        .commands {
            ExportImportCommands(store: store)
            DocumentCommands()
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

/// Runs a final sync before quitting. `Store.syncNow()` is synchronous on the
/// main actor, so the hook returns only once the sync has finished. With no
/// sync target configured it is a no-op.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Tabs here are documents; macOS's window tabs would claim ⌃Tab.
        NSWindow.allowsAutomaticWindowTabbing = false
        ChangeNotifications.shared.start()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ClaudeRunner.shared.stopAll()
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
