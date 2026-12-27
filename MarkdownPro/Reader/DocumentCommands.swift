import SwiftUI
import AppKit

/// Menu items and shortcuts for document tabs, acting on the front window.
struct DocumentCommands: Commands {
    @FocusedObject private var docs: DocumentsModel?

    private var showsTab: Bool { docs?.isShowing == true && docs?.tabs.active != nil }
    private var hasTabs: Bool { docs?.tabs.tabs.isEmpty == false }

    var body: some Commands {
        // Replaces the standard Close item, which always closes the window.
        CommandGroup(replacing: .saveItem) {
            Button(showsTab ? "Close Tab" : "Close", action: close)
                .keyboardShortcut("w")
            if showsTab {
                Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                    .keyboardShortcut("w", modifiers: [.command, .shift])
            }
            Button("Reopen Closed Tab") {
                docs?.reopenClosedTab()
                docs?.isShowing = true
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(docs?.tabs.closed.isEmpty != false)
        }
        CommandGroup(after: .textEditing) {
            Button("Find Document") { docs?.findRequests += 1 }
                .keyboardShortcut("p")
                .disabled(docs == nil)
        }
        CommandGroup(before: .windowList) {
            Button("Show Next Tab") { step(1) }
                .keyboardShortcut(.tab, modifiers: .control)
                .disabled(!hasTabs)
            Button("Show Previous Tab") { step(-1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .disabled(!hasTabs)
        }
    }

    private func close() {
        // A sheet or panel in front is the key window but not the main one.
        if showsTab, let docs, let active = docs.tabs.active, NSApp.keyWindow === NSApp.mainWindow {
            docs.tabs.close(.tab, around: active)
        } else {
            NSApp.keyWindow?.performClose(nil)
        }
    }

    /// From another section, goes back to the open tabs first.
    private func step(_ offset: Int) {
        guard let docs else { return }
        if docs.isShowing { docs.tabs.step(offset) } else { docs.isShowing = true }
    }
}
