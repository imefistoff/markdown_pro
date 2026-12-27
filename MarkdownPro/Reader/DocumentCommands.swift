import SwiftUI
import AppKit

/// Menu items and shortcuts for document tabs, acting on the front window.
///
/// The items look the window up when they run instead of using focused values.
/// SwiftUI refreshes a menu's focused values only when the menu opens, so before
/// that the shortcuts did nothing and ⌘W closed the window instead of the tab.
/// For the same reason no item is disabled; one with nothing to do is ignored.
struct DocumentCommands: Commands {
    var body: some Commands {
        // Replaces the standard Close item, which always closes the window.
        CommandGroup(replacing: .saveItem) {
            Button("Close", action: close)
                .keyboardShortcut("w")
            Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut("w", modifiers: [.command, .shift])
            Button("Reopen Closed Tab") {
                guard let docs = DocumentsModel.front, !docs.tabs.closed.isEmpty else { return }
                docs.reopenClosedTab()
                docs.isShowing = docs.tabs.active != nil
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
        }
        CommandGroup(after: .textEditing) {
            Button("Find Document") { DocumentsModel.front?.findRequests += 1 }
                .keyboardShortcut("p")
        }
        CommandGroup(before: .windowList) {
            Button("Show Next Tab") { step(1) }
                .keyboardShortcut(.tab, modifiers: .control)
            Button("Show Previous Tab") { step(-1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
        }
    }

    private func close() {
        if let docs = DocumentsModel.front, docs.isShowing, let active = docs.tabs.active {
            docs.tabs.close(.tab, around: active)
        } else {
            NSApp.keyWindow?.performClose(nil)
        }
    }

    /// From another section, goes back to the open tabs first.
    private func step(_ offset: Int) {
        guard let docs = DocumentsModel.front, docs.tabs.active != nil else { return }
        if docs.isShowing { docs.tabs.step(offset) } else { docs.isShowing = true }
    }
}

extension DocumentsModel {
    private static let all = NSHashTable<DocumentsModel>.weakObjects()

    /// The model of the window in front. Nil when that is Settings, a sheet or a panel.
    static var front: DocumentsModel? {
        guard let key = NSApp.keyWindow else { return nil }
        return all.allObjects.first { $0.window === key }
    }

    func attach(to window: NSWindow?) {
        self.window = window
        Self.all.add(self)
    }
}

/// Tells the model which window shows it.
struct DocumentWindowReader: NSViewRepresentable {
    let docs: DocumentsModel

    func makeNSView(context: Context) -> ReaderView { ReaderView(docs: docs) }
    func updateNSView(_ view: ReaderView, context: Context) {}

    final class ReaderView: NSView {
        private let docs: DocumentsModel

        init(docs: DocumentsModel) {
            self.docs = docs
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() { docs.attach(to: window) }
    }
}
