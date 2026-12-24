import AppKit

/// Draws one `PetFrame` and reports clicks on the monster's body.
final class PetView: NSView {
    var frameToDraw: PetFrame? { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bodyContains(superview?.convert(point, to: self) ?? point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) { onClick?() }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return onClick != nil
    }

    func bodyContains(_ point: NSPoint) -> Bool {
        let scale = NotchShape.pointsPerPixel
        let pixel = CGPoint(x: point.x / scale, y: point.y / scale)
        return frameToDraw?.body.contains { $0.contains(pixel) } ?? false
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let art = frameToDraw, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.scaleBy(x: NotchShape.pointsPerPixel, y: NotchShape.pointsPerPixel)
        context.setShouldAntialias(false)
        if let edge = art.edge {
            context.setFillColor(Self.color(edge))
            context.fill(art.body.map { $0.insetBy(dx: -2, dy: -2) })
        }
        context.setFillColor(.black)
        context.fill(art.body)
        for y in 0..<art.height {
            var x = 0
            while x < art.width {
                guard let color = art.pixels[y * art.width + x] else { x += 1; continue }
                let start = x
                while x < art.width, art.pixels[y * art.width + x] == color { x += 1 }
                context.setFillColor(Self.color(color))
                context.fill(CGRect(x: start, y: y, width: x - start, height: 1))
            }
        }
        context.restoreGState()
        if let message = art.message { draw(message) }
    }

    private func draw(_ message: PetFrame.Message) {
        let scale = NotchShape.pointsPerPixel
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let x = CGFloat(message.x) * scale, y = CGFloat(message.y) * scale, width = CGFloat(message.width) * scale
        func line(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor, _ offset: CGFloat) {
            let oneLine = text.components(separatedBy: .newlines).joined(separator: " ")
            (oneLine as NSString).draw(in: NSRect(x: x, y: y + offset, width: width, height: size + 6), withAttributes: [
                .font: NSFont.monospacedSystemFont(ofSize: size, weight: weight),
                .foregroundColor: color, .paragraphStyle: style,
            ])
        }
        line(message.title, 13, .bold, .white, 0)
        line(message.detail, 11, .medium, NSColor(white: 0.84, alpha: 1), 18)
    }

    private static func color(_ rgb: UInt32) -> CGColor {
        CGColor(srgbRed: CGFloat(rgb >> 16 & 0xff) / 255, green: CGFloat(rgb >> 8 & 0xff) / 255,
                blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
    }
}
