import AppKit

enum DeckMark {
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "VM Deck"

    static func menuImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { bounds in
            drawGlyph(in: bounds, color: .black)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = name
        return image
    }

    static func tileImage(size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { bounds in
            drawTile(in: bounds)
            return true
        }
    }

    static func drawTile(in bounds: NSRect) {
        let radius = bounds.width * 0.23
        let tile = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        let blue = NSColor(srgbRed: 0.23, green: 0.42, blue: 0.93, alpha: 1)
        let indigo = NSColor(srgbRed: 0.19, green: 0.19, blue: 0.55, alpha: 1)
        NSGradient(starting: blue, ending: indigo)?.draw(in: tile, angle: -67)
        let inset = bounds.width * 0.20
        drawGlyph(in: bounds.insetBy(dx: inset, dy: inset), color: .white)
    }

    private static func drawGlyph(in bounds: NSRect, color: NSColor) {
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: bounds.minX + x * bounds.width, y: bounds.minY + y * bounds.height)
        }

        color.setFill()
        color.setStroke()
        let top = NSBezierPath()
        top.move(to: point(0.46, 0.90))
        top.curve(to: point(0.54, 0.90), controlPoint1: point(0.49, 0.92), controlPoint2: point(0.51, 0.92))
        top.line(to: point(0.92, 0.70))
        top.curve(to: point(0.92, 0.62), controlPoint1: point(0.96, 0.68), controlPoint2: point(0.96, 0.64))
        top.line(to: point(0.54, 0.42))
        top.curve(to: point(0.46, 0.42), controlPoint1: point(0.51, 0.40), controlPoint2: point(0.49, 0.40))
        top.line(to: point(0.08, 0.62))
        top.curve(to: point(0.08, 0.70), controlPoint1: point(0.04, 0.64), controlPoint2: point(0.04, 0.68))
        top.close()
        top.fill()

        let layers = NSBezierPath()
        for height: CGFloat in [0.47, 0.28] {
            layers.move(to: point(0.095, height))
            layers.line(to: point(0.50, height - 0.22))
            layers.line(to: point(0.905, height))
        }
        layers.lineWidth = bounds.width * 0.085
        layers.lineCapStyle = .round
        layers.lineJoinStyle = .round
        layers.stroke()
    }
}
