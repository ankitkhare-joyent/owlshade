import AppKit

/// The owl from the app icon, small enough for the menu bar: filled while the
/// shade is on, an outline while it's off.
enum MenuIcon {
    static let on = draw(true), off = draw(false)

    private static func draw(_ filled: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let head = NSBezierPath()
            head.move(to: NSPoint(x: 2.6, y: 16))
            head.curve(to: NSPoint(x: 15.4, y: 16), controlPoint1: NSPoint(x: 6.4, y: 12.7), controlPoint2: NSPoint(x: 11.6, y: 12.7))
            head.curve(to: NSPoint(x: 9, y: 1.8), controlPoint1: NSPoint(x: 17.6, y: 7.5), controlPoint2: NSPoint(x: 15.6, y: 1.8))
            head.curve(to: NSPoint(x: 2.6, y: 16), controlPoint1: NSPoint(x: 2.4, y: 1.8), controlPoint2: NSPoint(x: 0.4, y: 7.5))
            head.close()
            head.lineJoinStyle = .round
            NSColor.black.set()
            head.lineWidth = 1.3
            if filled { head.fill() }
            head.stroke()
            // Half-closed eyes, cut out of the filled head.
            let context = NSGraphicsContext.current
            if filled { context?.compositingOperation = .destinationOut }
            for x in [5.75, 12.25] as [CGFloat] {
                let eye = NSBezierPath()
                eye.appendArc(withCenter: NSPoint(x: x, y: 9.2), radius: 2.5, startAngle: 180, endAngle: 360)
                eye.close()
                eye.fill()
            }
            context?.compositingOperation = .sourceOver
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Owlshade"
        return image
    }
}
