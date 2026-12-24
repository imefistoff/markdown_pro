import Foundation
import MarkdownProCore

/// The camera cut-out, in art pixels. One art pixel is two points.
struct NotchShape: Equatable {
    static let pointsPerPixel: CGFloat = 2
    var cutWidth: Int
    var cutHeight: Int
}

/// One drawn frame: a black body growing out of the notch, pixels on top, and
/// at most two lines of text. All coordinates are art pixels, y down.
struct PetFrame {
    struct Message { var x, y, width: Int; var title, detail: String }

    let width: Int
    let height: Int
    /// 0xRRGGBB per pixel, row by row; `nil` is see-through.
    var pixels: [UInt32?]
    var body: [CGRect] = []
    var edge: UInt32?
    var message: Message?

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = Array(repeating: nil, count: width * height)
    }
}

/// The 8-bit sea monster. Pure drawing: scene + tick → frame.
enum SeaMonster {
    static let framesPerSecond = 8.0
    /// A tick whose poses all read well as a still, for Reduce Motion.
    static let stillTick = 12
    /// Room beside the cut-out for the message panel.
    static let sideMargin = 36

    private static let white: UInt32 = 0xffffff, water: UInt32 = 0x3fb6ff, skin: UInt32 = 0x35b37e
    private static let glow: UInt32 = 0x7df3ff, red: UInt32 = 0xff4d4d, yellow: UInt32 = 0xffd23f
    private static let palette: [Character: UInt32] = [
        "w": white, "m": skin, "e": glow, "r": red, "k": 0x17130a, "l": 0xb8f0b0, "g": 0x5ee08a, "s": 0x8a94a6,
    ]

    private static let beast = [
        "..............mmmm....", ".............mmmmmmm..", "............mmmwkmmmm.", "..........e.mmmkkmmmm.",
        ".........ee.mmmmmmmmm.", "..........emmmmmwmwm..", ".......e..mmmmmmm.....", "......ee.mmmmmmll.m...",
        ".......emmmmmmmlllmm..", ".....e.mmmmmmmlll.....", "....ee.mmmmmmllll.....", "m....emmmmmmmllll.....",
        "mm...mmmmmmmmlll......", ".mm.mmmmmmmmmmll......", ".mmmmmmmmmmmmmm.......", "..mmmmmm...mmmm.......",
    ]
    private static let head = ["..mmmmm..", ".mmmwkmmm", ".mmmkkmmm", "mmmmmmmmm", "mmmmmwmw."]
    private static let sleepingHead = ["..mmmmm..", ".mmmmmmmm", ".mmkkmmmm", "mmmmmmmmm", "mmmmmmmm."]
    private static let bang = ["rr", "rr", "rr", "..", "rr"]
    private static let tickMark = ["......g", ".....gg", "g...gg.", "gg.gg..", ".ggg...", "..g...."]
    private static let zed = ["sss", "..s", ".s.", "sss"]
    private static let glyphs: [Character: [String]] = [
        "+": ["...", ".w.", "www", ".w.", "..."],
        "0": ["www", "w.w", "w.w", "w.w", "www"], "1": [".w.", "ww.", ".w.", ".w.", "www"],
        "2": ["www", "..w", "www", "w..", "www"], "3": ["www", "..w", ".ww", "..w", "www"],
        "4": ["w.w", "w.w", "www", "..w", "..w"], "5": ["www", "w..", "www", "..w", "www"],
        "6": ["www", "w..", "www", "w.w", "www"], "7": ["www", "..w", ".w.", ".w.", ".w."],
        "8": ["www", "w.w", "www", "w.w", "www"], "9": ["www", "w.w", "www", "..w", "www"],
    ]

    static func size(for shape: NotchShape) -> (width: Int, height: Int) {
        (shape.cutWidth + sideMargin * 2, shape.cutHeight + 30)
    }

    static func frame(_ scene: PetScene, tick t: Int, shape: NotchShape) -> PetFrame {
        let size = size(for: shape)
        var canvas = Canvas(frame: PetFrame(width: size.width, height: size.height), tick: t)
        let cutLeft = sideMargin, cutRight = sideMargin + shape.cutWidth
        let top = shape.cutHeight                       // first row below the cut-out
        let bump = cutLeft - 20                         // left edge of the small resting bump

        switch scene {
        case .dozing:
            canvas.bar(bump, 0, cutRight, top)
            let breath = t % 16 < 8 ? 0 : 1
            canvas.sprite(sleepingHead, bump + 6, top - 8 + breath)
            canvas.sea(bump + 2, bump + 19, surface: top - 3, bottom: top - 1, height: 0.6)
            for i in 0..<2 {
                let age = (t + i * 10) % 20
                if age < 14 { canvas.sprite(zed, bump + 15 + age / 5, top - 12 - age / 3) }
            }

        case .needsYouSmall:
            canvas.bar(bump, 0, cutRight, top)
            canvas.sprite(head, bump + 3, top - 8 + (t % 8 < 4 ? 0 : 1))
            canvas.sea(bump + 2, bump + 13, surface: top - 3, bottom: top - 1, height: 0.6)
            canvas.sprite(bang, bump + 15, top - 12 + (t % 8 < 4 ? 0 : 1))

        case .working(let count):
            canvas.bar(cutLeft, 0, cutRight, top)
            canvas.bar(cutLeft - 4, top - 2, cutRight + 4, top + 17)
            let left = cutLeft - 2, right = cutRight + 2, spines = min(count, 6)
            let length = spines * 9 + 20
            let drift = Int((sin(Double(t) / 14) * Double(6 - spines) * 1.5).rounded())
            let extra = count > 6 ? "+\(count - 6)" : ""
            // Leave clear water for the "+N" beside the head on a narrow notch.
            let tail = min((left + right) / 2 - length / 2 + drift, right - extra.count * 4 - 1 - length)
            for i in 0..<spines {
                let x = tail + 8 + i * 9, y = top + 10 + canvas.wave(x + 4)
                let color = (t / 2 - i) % 6 == 0 ? white : glow
                canvas.box(x + 3, y - 8, 2, 3, color)
                canvas.box(x + 2, y - 6, 4, 3, color)
                canvas.box(x + 1, y - 3, 6, 4, color)
                canvas.box(x - 1, y, 10, 3, skin)
            }
            let tailY = top + 10 + canvas.wave(tail)
            canvas.box(tail, tailY - 5, 2, 3, skin)
            canvas.box(tail + 1, tailY - 3, 3, 3, skin)
            canvas.box(tail + 3, tailY - 1, 5, 3, skin)
            let headX = tail + 9 + spines * 9
            canvas.sprite(head, headX, top + 6 + canvas.wave(headX + 4))
            canvas.sea(left, right, surface: top + 12, bottom: top + 16)
            for (i, digit) in extra.enumerated() {
                canvas.sprite(glyphs[digit] ?? [], right - extra.count * 4 + i * 4, top + 2)
            }

        case .needsYou(let title, let detail):
            let x = canvas.messagePanel(cutLeft, cutRight, top, title: title, detail: detail)
            canvas.frame.edge = t % 6 < 3 ? red : yellow
            let step = t % 16
            canvas.sprite(beast, x + 5, step < 4 ? top + 18 - step * 4 : top + 4 + (step % 4 < 2 ? 0 : 1),
                          bottom: top + 22)
            for i in 0..<8 {
                let age = Double((t + i * 3) % 8)
                canvas.put(x + 2 + i * 4 + Int((i % 2 == 1 ? age / 3 : -age / 3).rounded()),
                           top + 19 - Int((sin(age / 8 * .pi) * 9).rounded()), white)
            }
            canvas.sea(x + 2, x + 34, surface: top + 20, bottom: top + 24)
            canvas.sprite(bang, x + 35, top + 2)

        case .finished(let title):
            let x = canvas.messagePanel(cutLeft, cutRight, top, title: title, detail: "finished, take a look")
            let y = top + 7 + canvas.wave(30, height: 1)
            for i in 0..<2 { canvas.box(x + 4 + i * 3, y + 7 - i * 3, 2, 4, glow) }
            canvas.sprite(head, x + 8, y, scale: 2)
            canvas.sea(x + 2, x + 34, surface: top + 19, bottom: top + 24, height: 1)
            canvas.sprite(tickMark, x + 28, top + 3 + [0, -1, -2, -2, -1, 0, 0, 0][t % 8])
        }
        return canvas.frame
    }

    private struct Canvas {
        var frame: PetFrame
        let tick: Int

        func wave(_ x: Int, height: Double = 1.6) -> Int {
            Int((sin(Double(x + tick * 2) / 5) * height).rounded())
        }

        mutating func put(_ x: Int, _ y: Int, _ color: UInt32) {
            guard (0..<frame.width).contains(x), (0..<frame.height).contains(y) else { return }
            frame.pixels[y * frame.width + x] = color
        }

        mutating func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: UInt32) {
            for row in y..<(y + max(h, 0)) { for column in x..<(x + max(w, 0)) { put(column, row, color) } }
        }

        /// Rows from `bottom` down are left out, so a rising sprite stays in the water.
        mutating func sprite(_ rows: [String], _ x: Int, _ y: Int, scale: Int = 1, bottom: Int = .max) {
            for (j, row) in rows.enumerated() where y + j * scale < bottom {
                for (i, letter) in row.enumerated() {
                    if let color = palette[letter] { box(x + i * scale, y + j * scale, scale, scale, color) }
                }
            }
        }

        mutating func sea(_ from: Int, _ to: Int, surface: Int, bottom: Int, height: Double = 1.6) {
            for x in from..<to {
                let y = surface + wave(x, height: height)
                box(x, y, 1, bottom - y, water)
                put(x, y, white)
            }
        }

        /// Black bar with stepped lower corners.
        mutating func bar(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) {
            frame.body += [CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0 - 2),
                           CGRect(x: x0 + 1, y: y1 - 2, width: x1 - x0 - 2, height: 1),
                           CGRect(x: x0 + 2, y: y1 - 1, width: x1 - x0 - 4, height: 1)]
        }

        /// Returns the panel's left edge.
        mutating func messagePanel(_ cutLeft: Int, _ cutRight: Int, _ top: Int, title: String, detail: String) -> Int {
            let left = cutLeft - 30, right = cutRight + 30
            bar(cutLeft, 0, cutRight, top)
            bar(left, top - 2, right, top + 26)
            frame.message = .init(x: left + 41, y: top + 4, width: right - left - 45, title: title, detail: detail)
            return left
        }
    }
}
