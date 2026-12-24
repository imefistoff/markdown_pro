import AppKit
import MarkdownProCore

/// Runs the sea monster: asks for the chats, picks the scene, animates the panel.
@MainActor
final class PetController: ObservableObject {
    static let shared = PetController()

    private static let claudeDesktop = "com.anthropic.claudefordesktop"
    private static let switchKey = "showSeaMonster"
    private static let failuresBeforeHiding = 3

    /// Why the monster is not showing although it is switched on.
    @Published private(set) var problem: String?

    /// On in the release app, off in dev, so two monsters never overlap.
    @Published var isOn: Bool {
        didSet {
            ScratchRun.defaults.set(isOn, forKey: Self.switchKey)
            restart()
        }
    }

    private let watcher = ChatWatcher()
    private var tracker = ChatTracker()
    private var panel: PetPanel?
    private var polling: Task<Void, Never>?
    private var animation: Timer?
    private var failures = 0
    private var tick = 0
    private var started = false
    private var displayAsleep = false
    private var inFullScreen = false

    private init() {
        isOn = ScratchRun.defaults.object(forKey: Self.switchKey) as? Bool
            ?? (AppFlavor.current == .release && !ScratchRun.isActive)
    }

    func start() {
        guard !started else { return }
        started = true
        observe(.default, NSApplication.didChangeScreenParametersNotification) { $0.refresh() }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.activeSpaceDidChangeNotification) { $0.refresh() }
        observe(workspace, NSWorkspace.didActivateApplicationNotification) { $0.refresh() }
        observe(workspace, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification) { $0.refresh() }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.displayAsleep = true; $0.restart() }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.displayAsleep = false; $0.restart() }
        restart()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor (PetController) -> Void) {
        center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action(.shared) }
        }
    }

    // MARK: Chats

    private func restart() {
        polling?.cancel()
        polling = nil
        guard started, isOn, !displayAsleep else {
            if !isOn {
                tracker = ChatTracker()
                failures = 0
                problem = nil
            }
            hide()
            return
        }
        polling = Task { [weak self, watcher] in
            while !Task.isCancelled {
                let result = await Task.detached(priority: .utility) { Result { try watcher.fetch() } }.value
                guard !Task.isCancelled, let self else { return }
                self.receive(result)
                try? await Task.sleep(for: .seconds(self.tracker.isActive ? 2 : 5))
            }
        }
    }

    private func receive(_ result: Result<[Chat], Error>) {
        switch result {
        case .success(let chats):
            failures = 0
            tracker.update(chats, now: Date(), claudeInFront: claudeInFront)
        case .failure(let error):
            failures += 1
            if failures == Self.failuresBeforeHiding { tracker = ChatTracker() }
            if failures >= Self.failuresBeforeHiding {
                let missing = if case ChatWatcher.Failure.notInstalled = error { true } else { false }
                setProblem(missing ? "Claude Code was not found on this Mac."
                                   : "Claude Code did not return its list of chats. It may need an update.")
            }
        }
        refresh()
    }

    private func setProblem(_ text: String?) {
        if problem != text { problem = text }
    }

    // MARK: Drawing

    /// Something outside changed: check the display and full screen, then redraw.
    private func refresh() {
        guard polling != nil else { return }
        inFullScreen = PetPanel.notch().map { Self.isFullScreen(on: $0.screen) } ?? false
        draw()
    }

    private func draw() {
        guard polling != nil else { return }
        if failures >= Self.failuresBeforeHiding { return hide() }
        guard let notch = PetPanel.notch() else {
            setProblem("No display with a notch is connected.")
            return hide()
        }
        if failures == 0 { setProblem(nil) }
        let scene = tracker.scene(now: Date(), claudeInFront: claudeInFront)
        schedule(for: scene)
        if inFullScreen, !scene.isMessage {
            panel?.orderOut(nil)
            return
        }
        let panel = panel ?? makePanel()
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.place(on: notch.screen, shape: notch.shape, center: notch.center)
        panel.petView.frameToDraw = SeaMonster.frame(scene, tick: still ? SeaMonster.stillTick : tick, shape: notch.shape)
        panel.petView.setAccessibilityLabel(scene.spokenText)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    /// Full speed while something happens, one slow step a second at rest.
    private func schedule(for scene: PetScene) {
        let resting = scene == .dozing || scene == .needsYouSmall
        let interval = resting ? 1 : 1 / SeaMonster.framesPerSecond
        guard animation?.timeInterval != interval else { return }
        animation?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated {
                let pet = PetController.shared
                pet.tick += resting ? 4 : 1
                pet.draw()
            }
        }
        timer.tolerance = interval / 5
        RunLoop.main.add(timer, forMode: .common)
        animation = timer
    }

    private func hide() {
        animation?.invalidate()
        animation = nil
        panel?.orderOut(nil)
    }

    private func makePanel() -> PetPanel {
        let new = PetPanel()
        new.petView.setAccessibilityElement(true)
        new.petView.setAccessibilityRole(.button)
        new.petView.onClick = { Self.openClaude() }
        panel = new
        return new
    }

    // MARK: Claude Desktop and the desktop

    private var claudeInFront: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.claudeDesktop
    }

    private static func openClaude() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: claudeDesktop) else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: .init())
    }

    /// In full screen the Dock puts a black backdrop just above the wallpaper.
    /// The menu bar can't tell: its window stays listed there, only invisible.
    private static func isFullScreen(on screen: NSScreen) -> Bool {
        guard let primary = NSScreen.screens.first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let origin = CGPoint(x: screen.frame.minX, y: primary.frame.maxY - screen.frame.maxY)
        return windows.contains { window in
            guard window[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.desktopWindow)) + 1,
                  window[kCGWindowOwnerName as String] as? String == "Dock",
                  let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) })
            else { return false }
            return bounds == CGRect(origin: origin, size: screen.frame.size)
        }
    }
}

private extension PetScene {
    var isMessage: Bool {
        switch self {
        case .needsYou, .finished: true
        default: false
        }
    }

    var spokenText: String {
        switch self {
        case .dozing: "No Claude chats working"
        case .working(let count): count == 1 ? "1 Claude chat working" : "\(count) Claude chats working"
        case .needsYou(let title, let detail): "\(title), \(detail)"
        case .needsYouSmall: "A Claude chat needs you"
        case .finished(let title): "\(title), finished, take a look"
        }
    }
}
