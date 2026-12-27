import AppKit
import MarkdownProCore
import UserNotifications

/// Tells the user, through macOS, how the changes they requested on a file ended.
@MainActor
final class ChangeNotifications: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = ChangeNotifications()

    /// The file of a clicked notification. The window opens it and clears this.
    @Published var openedPath: String?

    private var center: UNUserNotificationCenter { .current() }

    func start() { center.delegate = self }

    /// macOS asks the user once; a decline leaves the dots as the only sign.
    func requestPermission() {
        guard !ScratchRun.isActive else { return }
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func changesDone(_ document: LinkedDocument) { post("Changes done", document) }

    func changesFailed(_ document: LinkedDocument) { post("Changes not finished", document) }

    private func post(_ title: String, _ document: LinkedDocument) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = document.title
        content.sound = .default
        content.userInfo = ["path": document.path]
        center.add(UNNotificationRequest(identifier: "changes-\(document.id)", content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let path = response.notification.request.content.userInfo["path"] as? String
        await MainActor.run { openedPath = path }
    }
}

/// Hands a change request to Claude Desktop, or to any agent through the clipboard.
@MainActor
enum ClaudeDesktop {
    static var isInstalled: Bool {
        URL(string: "claude://code/new").flatMap(NSWorkspace.shared.urlForApplication(toOpen:)) != nil
    }

    /// Opens a new chat with the request filled in; the user sends it.
    static func open(_ request: ChangeRequest) { NSWorkspace.shared.open(request.claudeURL) }

    static func copy(_ request: ChangeRequest) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(request.text, forType: .string)
    }
}
