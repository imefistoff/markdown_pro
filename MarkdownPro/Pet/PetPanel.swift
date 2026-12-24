import AppKit

/// A see-through panel over the notch. It never takes focus, and clicks beside
/// the monster's body reach whatever is below.
final class PetPanel: NSPanel {
    let petView = PetView()

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        contentView = petView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// AppKit would push the panel down below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// The display with a notch and the notch's size, if one is connected and on.
    static func notch() -> (screen: NSScreen, shape: NotchShape, center: CGFloat)? {
        for screen in NSScreen.screens where screen.safeAreaInsets.top > 0 {
            guard let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { continue }
            let width = right.minX - left.maxX
            guard width > 0 else { continue }
            let scale = NotchShape.pointsPerPixel
            return (screen, NotchShape(cutWidth: Int((width / scale).rounded(.up)),
                                       cutHeight: Int((screen.safeAreaInsets.top / scale).rounded(.up))),
                    left.maxX + width / 2)
        }
        return nil
    }

    func place(on screen: NSScreen, shape: NotchShape, center: CGFloat) {
        let size = SeaMonster.size(for: shape), scale = NotchShape.pointsPerPixel
        let width = CGFloat(size.width) * scale, height = CGFloat(size.height) * scale
        let target = NSRect(x: (center - width / 2).rounded(), y: screen.frame.maxY - height, width: width, height: height)
        if frame != target { setFrame(target, display: true) }
    }
}
