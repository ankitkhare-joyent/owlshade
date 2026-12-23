import AppKit

/// Something laid over one whole display until dismissed: solid black, or a
/// glowing frame that lights the user's face on a call.
final class Cover {
    enum Kind { case black, light }
    let kind: Kind
    private var window: NSWindow?
    private let hardware: Hardware?
    private let restore: Double?

    init(_ kind: Kind, on frame: CGRect, hardware: Hardware?, real: Bool, dismiss: @escaping () -> Void) {
        self.kind = kind
        self.hardware = hardware
        hardware?.refresh()
        restore = hardware?.values[.brightness]
        hardware?.set(.brightness, kind == .black ? 0 : 1)
        guard real else { return }
        let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.sharingType = .none // people on the call shouldn't see it
        w.animationBehavior = .none
        w.level = NSWindow.Level(rawValue: Overlay.level.rawValue + (kind == .black ? 2 : 1))
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        w.ignoresMouseEvents = kind == .light // the middle stays usable
        w.contentView = View(kind, dismiss)
        w.setFrame(frame, display: true)
        w.orderFrontRegardless()
        TopSpace.shared.add(w)
        window = w
    }

    func close() {
        window?.orderOut(nil)
        window = nil
        if let restore { hardware?.set(.brightness, restore) }
    }

    final class View: NSView {
        private let kind: Kind, dismiss: () -> Void
        init(_ kind: Kind, _ dismiss: @escaping () -> Void) { self.kind = kind; self.dismiss = dismiss; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { dismiss() }
        override func resetCursorRects() {
            guard kind == .black else { return }
            addCursorRect(bounds, cursor: NSCursor(image: NSImage(size: NSSize(width: 16, height: 16)), hotSpot: .zero))
        }
        override func draw(_ dirtyRect: NSRect) {
            if kind == .black { NSColor.black.setFill(); bounds.fill(); return }
            let edge = min(bounds.width, bounds.height) * 0.14
            let hole = NSBezierPath(roundedRect: bounds.insetBy(dx: edge, dy: edge), xRadius: 36, yRadius: 36)
            let frame = NSBezierPath(rect: bounds)
            frame.append(hole)
            frame.windingRule = .evenOdd
            NSColor(srgbRed: 1, green: 0.93, blue: 0.83, alpha: 1).setFill()
            frame.fill()
        }
    }
}
