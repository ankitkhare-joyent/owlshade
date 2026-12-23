import AppKit
import SwiftUI

/// Makes the README's pictures and videos without showing or recording a
/// screen: a made-up desktop goes through Owlshade's real shader, with its real
/// panel on top. Built only by scripts/demo.sh, never part of the app.
@MainActor
final class Demo {
    private let app: AppDelegate, folder: String
    private let scale: CGFloat = 2, size = CGSize(width: 1280, height: 800), fps = 30
    private let page: CGImage
    private let renderer: TextRenderer, source: MTLTexture, target: MTLTexture
    private var window: NSWindow!
    /// STEP=10 keeps every tenth frame, for a quick look.
    private let step = Int(ProcessInfo.processInfo.environment["STEP"] ?? "1")!
    private var count = 0
    private var movie: (process: Process, pipe: FileHandle)?

    // What the next frame shows.
    private var scroll: CGFloat = 0
    private var pointer = CGPoint(x: 560, y: 560), pressed = false
    private var panelShown: CGFloat = 0
    private var caption = "", captionShown: CGFloat = 0
    private var card: NSView? // the installation video's windows
    private var cardSize = CGSize.zero
    private var dragged: CGPoint?
    private var showsPage = true, showsOwl = true
    private var last: (key: String, params: ShadeParams?, desktop: Offline.Image, shaded: Offline.Image)?

    private static let owlX: CGFloat = 1110
    private var settings: Settings { app.settings }

    init(_ app: AppDelegate, folder: String) {
        self.app = app; self.folder = folder
        page = NSImage(contentsOfFile: folder + "/page.png")!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let device = MTLCreateSystemDefaultDevice()!
        renderer = try! TextRenderer(device: device)
        source = Offline.target(device, 2560, 1600)!
        target = Offline.target(device, 2560, 1600)!
    }

    func run() async {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        openPanel()
        app.model.status = nil
        await wait(0.5)
        // Nothing left over from another run.
        settings.presets = Preset.starters
        settings.levels = Levels(darkness: 0)
        let part = ProcessInfo.processInfo.environment["PART"]!
        switch part {
        case "stills": await stills()
        case "demo": await tour()
        default: await installation()
        }
        UserDefaults.standard.removePersistentDomain(forName: "app.owlshade.uitest")
        try? "done".write(toFile: folder + "/\(part).done", atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    // MARK: Scripts

    private func stills() async {
        pointer = CGPoint(x: -50, y: -50)
        look(0); await save("page-before")
        look(1); await save("page-after")
        let after = draw(), before = drawDesktop()
        // The same darkness from a dimmer that treats everything alike.
        let light = CGFloat(Look.light(1, floor: Look.plainFloor))
        let half = Int(size.width * scale / 2)
        let split = Offline.Image(width: 2560, height: 1600) { c in
            let all = CGRect(x: 0, y: 0, width: 2560, height: 1600)
            // The same column of the page on both sides.
            let shift = CGFloat(-295) * self.scale
            c.draw(before.cgImage, in: all.offsetBy(dx: shift, dy: 0))
            c.setFillColor(gray: 0, alpha: 1 - light)
            c.fill(all)
            c.saveGState()
            c.clip(to: CGRect(x: half, y: 0, width: half, height: 1600))
            c.draw(after.cgImage, in: all.offsetBy(dx: shift + CGFloat(half), dy: 0))
            c.restoreGState()
            c.setFillColor(gray: 1, alpha: 0.5)
            c.fill(CGRect(x: half - 1, y: 0, width: 2, height: 1600))
            self.topLeft(c) {
                self.pill("Ordinary dimmer", at: CGPoint(x: 320, y: 70))
                self.pill("Owlshade", at: CGPoint(x: 960, y: 70))
            }
        }
        let view = split.cgImage.cropping(to: CGRect(x: 0, y: 92, width: 2560, height: 1290))!
        try? Offline.Image(width: 2560, height: 1290) { $0.draw(view, in: CGRect(x: 0, y: 0, width: 2560, height: 1290)) }
            .write(folder + "/compare.png")
        settings.chalkboard = true; await save("chalkboard"); settings.chalkboard = false
        settings.pictureLevel = 0.35; settings.pictures = true; await save("pictures"); settings.pictures = false
        settings.usePresetForDemo(Preset.starters[0].levels)
        panelShown = 1; await wait(0.3); await save("panel")
        panelShown = 0
        look(0)
    }

    private func tour() async {
        start("demo")
        pointer = CGPoint(x: 560, y: 560)
        look(0); settings.warmth = 0
        await say("A bright page, late at night")
        await hold(1.2)
        await move(to: CGPoint(x: Self.owlX, y: 15), 0.7)
        await click()
        await tween(0.2) { self.panelShown = $0 }
        await say("Slide to darken: the text stays readable")
        await slide("Darkness", 0, 1, 3.4) { self.settings.darkness = $0 }
        await hold(1.6)
        await say("Bring pictures back if you like")
        await toggle("Brighten pictures") { self.settings.pictureLevel = 0.35; self.settings.pictures = true }
        await hold(1.6)
        await say("Add warmth, like candlelight")
        await slide("Warmth", 0, 0.6, 1.4) { self.settings.warmth = $0 }
        await hold(1)
        await say("Or draw everything in chalk")
        await toggle("Chalkboard") { self.settings.warmth = 0; self.settings.chalkboard = true }
        await hold(2.4)
        await toggle("Chalkboard") { self.settings.chalkboard = false }
        await move(to: CGPoint(x: 600, y: 480), 0.6)
        await click()
        await tween(0.2) { self.panelShown = 1 - $0 }
        await say("It follows along as you scroll")
        await tween(3) { self.scroll = 900 * $0 }
        await hold(0.8)
        await tween(1.6) { self.scroll = 900 * (1 - $0) }
        await say("")
        await tween(0.8) { self.look(1 - Double($0)) }
        await hold(0.5)
        finish()
    }

    private func installation() async {
        look(0); panelShown = 0; showsPage = false; showsOwl = false
        start("install")
        pointer = CGPoint(x: 900, y: 620)

        let button = NSImage(contentsOfFile: folder + "/download.png")!
        show(AnyView(DownloadCard(button: button)), CGSize(width: 620, height: 330))
        await say("1.  Click Download for Mac")
        await hold(0.9)
        await move(to: at(310, 218), 0.8); await click(); await hold(0.7)

        show(AnyView(DiskCard()), CGSize(width: 620, height: 360))
        await say("2.  Open the file and drag the owl onto Applications")
        await hold(0.8)
        await move(to: at(165, 167), 0.6)
        pressed = true
        let a = at(165, 167), b = at(455, 167)
        await tween(1.4) { t in
            let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y - 26 * sin(t * .pi))
            self.dragged = p; self.pointer = p
        }
        pressed = false; dragged = nil
        await hold(0.9)

        show(AnyView(AlertCard(title: "“Owlshade” Not Opened",
                               text: "Apple could not verify “Owlshade” is free of malware that may harm your Mac or compromise your privacy.",
                               first: "Done", second: "Move to Trash")), CGSize(width: 290, height: 300))
        await say("3.  Open Owlshade. Your Mac stops it the first time: click Done")
        await hold(1.6)
        await move(to: at(145, 203), 0.7); await click(); await hold(0.4)

        show(AnyView(SecurityCard()), CGSize(width: 680, height: 380))
        await say("4.  In System Settings > Privacy & Security, click Open Anyway")
        await hold(1.6)
        await move(to: at(585, 232), 0.8); await click(); await hold(0.4)
        await say("Confirm with your password or Touch ID if asked")
        await hold(2)

        card = nil; showsOwl = true
        app.model.status = Overlay.permissionMessage
        look(0.3)
        await wait(0.4)
        await tween(0.2) { self.panelShown = $0 }
        await say("5.  Owlshade's panel opens by itself: click Allow…")
        await hold(1.2)
        await move(to: control("Allow"), 0.8); await click(); await hold(0.4)

        show(AnyView(PermissionCard(on: false)), CGSize(width: 560, height: 290), x: 430)
        await say("6.  Turn on Owlshade in the list")
        await hold(1.1)
        await move(to: at(505, 169), 0.8); await click()
        show(AnyView(PermissionCard(on: true)), CGSize(width: 560, height: 290), x: 430)
        await hold(0.9)
        await say("7.  Click Relaunch")
        let allow = control("Allow")
        await move(to: CGPoint(x: allow.x + 74, y: allow.y), 0.9); await click()
        await tween(0.2) { self.panelShown = 1 - $0 }
        card = nil; showsPage = true
        app.model.status = nil
        await wait(0.4)
        await say("Done. Click the owl in the menu bar any time")
        await move(to: CGPoint(x: Self.owlX, y: 15), 0.7); await click()
        await tween(0.2) { self.panelShown = $0 }
        await slide("Darkness", 0.3, 0.95, 2) { self.settings.darkness = $0 }
        await hold(2)
        finish()
    }

    // MARK: Steps

    private func look(_ darkness: Double) { settings.darkness = darkness }

    private func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    private func tween(_ seconds: Double, _ step: (CGFloat) -> Void) async {
        let n = max(1, Int(seconds * Double(fps)))
        for i in 1...n {
            let t = CGFloat(i) / CGFloat(n)
            step(t * t * (3 - 2 * t))
            await add()
        }
    }
    private func hold(_ s: Double) async { await tween(s) { _ in } }
    private func move(to p: CGPoint, _ s: Double) async {
        let a = pointer
        await tween(s) { self.pointer = CGPoint(x: a.x + (p.x - a.x) * $0, y: a.y + (p.y - a.y) * $0) }
    }
    private func click() async { pressed = true; await hold(0.12); pressed = false; await hold(0.08) }
    private func say(_ s: String) async {
        if !caption.isEmpty { await tween(0.15) { self.captionShown = 1 - $0 } }
        caption = s
        if !s.isEmpty { await tween(0.15) { self.captionShown = $0 } }
    }

    private func slide(_ name: String, _ from: Double, _ to: Double, _ s: Double, _ set: (Double) -> Void) async {
        guard let f = ControlMap.frames[name] else { return print("no \(name)") }
        func at(_ v: Double) -> CGPoint {
            CGPoint(x: panelOrigin.x + f.minX + 10 + (f.width - 20) * v, y: panelOrigin.y + f.midY)
        }
        await move(to: at(from), 0.6)
        pressed = true
        await tween(s) { t in
            let v = from + (to - from) * Double(t)
            set(v); self.pointer = at(v)
        }
        pressed = false
    }

    private func toggle(_ name: String, _ act: () -> Void) async {
        guard let f = ControlMap.frames[name] else { return print("no \(name)") }
        await move(to: CGPoint(x: panelOrigin.x + f.maxX - 18, y: panelOrigin.y + f.midY), 0.6)
        pressed = true; await hold(0.1); pressed = false
        act()
        await hold(0.1)
    }

    private func control(_ name: String) -> CGPoint {
        let f = ControlMap.frames[name] ?? .zero
        return CGPoint(x: panelOrigin.x + f.midX, y: panelOrigin.y + f.midY)
    }

    // MARK: Drawing

    private var panelOrigin: CGPoint { CGPoint(x: Self.owlX - 150, y: 40) }
    private var cardOrigin = CGPoint.zero
    private func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: cardOrigin.x + x, y: cardOrigin.y + y) }

    private func show(_ v: AnyView, _ s: CGSize, x: CGFloat = 640) {
        let host = NSHostingView(rootView: AnyView(v.frame(width: s.width, height: s.height).environment(\.colorScheme, .light)))
        host.frame = CGRect(origin: .zero, size: s)
        host.layoutSubtreeIfNeeded()
        card = host
        cardSize = s
        cardOrigin = CGPoint(x: x - s.width / 2, y: 380 - s.height / 2)
    }

    private func topLeft(_ c: CGContext, _ body: () -> Void) {
        c.saveGState()
        c.scaleBy(x: scale, y: scale)
        c.translateBy(x: 0, y: size.height)
        c.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
        c.restoreGState()
    }

    private func text(_ s: String, _ p: CGPoint, _ size: CGFloat, _ color: NSColor, _ w: NSFont.Weight = .regular) {
        NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: w), .foregroundColor: color]).draw(at: p)
    }

    private func pill(_ s: String, at p: CGPoint, alpha: CGFloat = 1, size: CGFloat = 19) {
        let a = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .medium),
                                                           .foregroundColor: NSColor(white: 0.96, alpha: alpha)])
        let b = a.size(), r = CGRect(x: p.x - b.width / 2 - 20, y: p.y - 21, width: b.width + 40, height: 42)
        NSColor(srgbRed: 0.15, green: 0.18, blue: 0.32, alpha: 0.96 * alpha).setFill()
        let path = NSBezierPath(roundedRect: r, xRadius: 21, yRadius: 21)
        path.fill()
        NSColor(white: 1, alpha: 0.18 * alpha).setStroke()
        path.stroke()
        a.draw(at: CGPoint(x: p.x - b.width / 2, y: p.y - b.height / 2))
    }

    /// Everything the shade acts on.
    private func drawDesktop() -> Offline.Image {
        let key = "\(scroll) \(showsPage) \(showsOwl) \(card.map { "\(ObjectIdentifier($0))" } ?? "")"
        if let last, last.key == key { return last.desktop }
        let image = paintDesktop()
        last = (key, nil, image, image)
        return image
    }

    private func paintDesktop() -> Offline.Image {
        Offline.Image(width: 2560, height: 1600) { c in
            self.topLeft(c) {
                let g = NSGradient(colors: [NSColor(srgbRed: 0.42, green: 0.55, blue: 0.86, alpha: 1),
                                            NSColor(srgbRed: 0.96, green: 0.74, blue: 0.62, alpha: 1)])!
                g.draw(in: CGRect(origin: .zero, size: self.size), angle: 90)
                for (y, shade) in [(560.0, 0.55), (650.0, 0.38)] {
                    let hill = NSBezierPath()
                    hill.move(to: NSPoint(x: 0, y: 800))
                    hill.line(to: NSPoint(x: 0, y: y))
                    hill.curve(to: NSPoint(x: 1280, y: y - 40), controlPoint1: NSPoint(x: 420, y: y - 190), controlPoint2: NSPoint(x: 800, y: y + 150))
                    hill.line(to: NSPoint(x: 1280, y: 800))
                    NSColor(srgbRed: shade * 0.62, green: shade * 0.72, blue: shade * 1.25, alpha: 1).setFill()
                    hill.fill()
                }
                NSColor(white: 0.97, alpha: 1).setFill()
                CGRect(x: 0, y: 0, width: 1280, height: 30).fill()
                let ink = NSColor(white: 0.1, alpha: 1)
                self.text("Browser", CGPoint(x: 22, y: 7), 13, ink, .bold)
                for (i, t) in ["File", "Edit", "View", "Window", "Help"].enumerated() {
                    self.text(t, CGPoint(x: 96 + CGFloat(i) * 52 + (i > 3 ? 18 : 0), y: 7), 13, ink)
                }
                self.text("9:41 PM", CGPoint(x: 1206, y: 7), 13, ink)
                if self.showsOwl { MenuIcon.on.draw(in: CGRect(x: Self.owlX - 9, y: 6, width: 18, height: 18), from: .zero, operation: .sourceOver,
                                 fraction: 1, respectFlipped: true, hints: nil) }
                self.drawCard(c)
                guard self.showsPage else { return }

                let w = CGRect(x: 60, y: 48, width: 1120, height: 730)
                c.saveGState()
                c.setShadow(offset: CGSize(width: 0, height: -14), blur: 60, color: CGColor(gray: 0, alpha: 0.45))
                NSColor.white.setFill()
                let shape = NSBezierPath(roundedRect: w, xRadius: 11, yRadius: 11)
                shape.fill()
                c.restoreGState()
                c.saveGState()
                shape.addClip()
                let view = CGRect(x: w.minX, y: w.minY + 42, width: w.width, height: w.height - 42)
                c.saveGState()
                c.clip(to: view)
                let top = view.minY - 84 - self.scroll, h = CGFloat(self.page.height) / 2
                c.translateBy(x: 0, y: top + h)
                c.scaleBy(x: 1, y: -1)
                c.draw(self.page, in: CGRect(x: w.minX, y: 0, width: 1120, height: h))
                c.restoreGState()
                NSColor(white: 0.93, alpha: 1).setFill()
                CGRect(x: w.minX, y: w.minY, width: w.width, height: 42).fill()
                NSColor(white: 0.8, alpha: 1).setFill()
                CGRect(x: w.minX, y: w.minY + 41.5, width: w.width, height: 0.5).fill()
                for (i, rgb) in [(0.99, 0.37, 0.34), (0.99, 0.74, 0.2), (0.2, 0.78, 0.3)].enumerated() {
                    NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1).setFill()
                    NSBezierPath(ovalIn: CGRect(x: w.minX + 16 + CGFloat(i) * 20, y: w.minY + 15, width: 12, height: 12)).fill()
                }
                NSColor.white.setFill()
                NSBezierPath(roundedRect: CGRect(x: 400, y: w.minY + 8, width: 440, height: 26), xRadius: 8, yRadius: 8).fill()
                self.text("en.wikipedia.org/wiki/Tawny_owl", CGPoint(x: 520, y: w.minY + 13), 13, NSColor(white: 0.25, alpha: 1))
                c.restoreGState()
            }
        }
    }

    /// The screen as the user would see it.
    private func draw() -> Offline.Image {
        var out = drawDesktop()
        let overlay = app.overlays[0]
        if overlay.isShown {
            var params = overlay.currentParams
            if app.model.status != nil { // no permission yet: the plain shade
                params = ShadeParams(background: params.background, picture: params.background, text: params.background)
            }
            if let last, last.params == params { out = last.shaded } else {
            source.replace(region: MTLRegionMake2D(0, 0, 2560, 1600), mipmapLevel: 0, withBytes: out.bytes, bytesPerRow: 10240)
            renderer.analyze(source)
            let b = renderer.queue.makeCommandBuffer()!
            renderer.encode(b, source: source, target: target, params: params)
            b.commit(); b.waitUntilCompleted()
            let shade = Offline.read(target, renderer.queue)!
            shade.bytes.withUnsafeBufferPointer { s in
                out.bytes.withUnsafeMutableBufferPointer { all in
                    let o = all.baseAddress!
                    DispatchQueue.concurrentPerform(iterations: 8) { part in
                        for i in stride(from: part * 2_048_000, to: (part + 1) * 2_048_000, by: 4) {
                            let through = 255 - Int(s[i + 3])
                            for n in 0..<3 {
                                o[i + n] = UInt8(min(255, Int(s[i + n]) + Int(o[i + n]) * through / 255))
                            }
                        }
                    }
                }
            }
            last?.params = params
            last?.shaded = out
            }
        }
        out.bytes.withUnsafeMutableBytes { raw in
            let c = CGContext(data: raw.baseAddress, width: 2560, height: 1600, bitsPerComponent: 8, bytesPerRow: 10240,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: Offline.Image.info)!
            topLeft(c) {
                drawPanel(c)
                let warm = CGFloat(overlay.gamma.warmth)
                if warm > 0 { // the display's colour table, as in Gamma.set
                    c.setBlendMode(.multiply)
                    c.setFillColor(CGColor(srgbRed: 1, green: 1 - 0.34 * warm, blue: 1 - 0.66 * warm, alpha: 1))
                    c.fill(CGRect(origin: .zero, size: size))
                    c.setBlendMode(.normal)
                }
                drawAbove(c)
            }
        }
        return out
    }

    private func snapshot(_ v: NSView) -> NSBitmapImageRep? {
        let r = v.bounds
        guard r.width > 0, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(r.width * 2), pixelsHigh: Int(r.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = r.size
        v.cacheDisplay(in: r, to: rep)
        return rep
    }

    private func box(_ c: CGContext, _ r: CGRect, _ fill: NSColor, radius: CGFloat = 12) {
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -10), blur: 50, color: CGColor(gray: 0, alpha: 0.5))
        fill.setFill()
        NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
        c.restoreGState()
        NSColor(white: 0.5, alpha: 0.45).setStroke()
        NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).stroke()
    }

    private func drawCard(_ c: CGContext) {
        guard let card, let rep = snapshot(card) else { return }
        let r = CGRect(origin: cardOrigin, size: cardSize)
        box(c, r, NSColor(white: 0.965, alpha: 1))
        rep.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func drawPanel(_ c: CGContext) {
        if panelShown > 0, let v = window.contentViewController?.view, let rep = snapshot(v) {
            c.saveGState()
            c.setAlpha(panelShown)
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            let r = CGRect(origin: panelOrigin, size: v.bounds.size)
            let dark = NSColor(white: 0.16, alpha: 1)
            box(c, r, dark)
            let tip = NSBezierPath()
            tip.move(to: NSPoint(x: Self.owlX - 11, y: r.minY + 1)); tip.line(to: NSPoint(x: Self.owlX, y: r.minY - 9))
            tip.line(to: NSPoint(x: Self.owlX + 11, y: r.minY + 1)); tip.close()
            dark.setFill(); tip.fill()
            rep.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            c.endTransparencyLayer()
            c.restoreGState()
        }
    }

    private func drawAbove(_ c: CGContext) {
        if let dragged {
            NSImage(contentsOfFile: folder + "/icon.png")?.draw(in: CGRect(x: dragged.x - 48, y: dragged.y - 48, width: 96, height: 96),
                                                               from: .zero, operation: .sourceOver, fraction: 0.8, respectFlipped: true, hints: nil)
        }
        if captionShown > 0 { pill(caption, at: CGPoint(x: showsPage && card == nil ? 480 : 640, y: 738), alpha: captionShown) }
        if !showsPage {
            text("Illustration. Windows on your Mac may look a little different.", CGPoint(x: 463, y: 772), 12, NSColor(white: 1, alpha: 0.85))
        }
        if pointer.x > 0 {
            if pressed {
                NSColor(srgbRed: 1, green: 0.76, blue: 0.28, alpha: 0.45).setFill()
                NSBezierPath(ovalIn: CGRect(x: pointer.x - 15, y: pointer.y - 15, width: 30, height: 30)).fill()
            }
            let arrow = NSCursor.arrow
            arrow.image.draw(in: CGRect(x: pointer.x - arrow.hotSpot.x * 1.2, y: pointer.y - arrow.hotSpot.y * 1.2, width: arrow.image.size.width * 1.2,
                                        height: arrow.image.size.height * 1.2), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    // MARK: Output

    private func save(_ name: String) async {
        await wait(0.1)
        try? draw().write("\(folder)/\(name).png")
    }

    private func start(_ name: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FFMPEG"]!)
        p.arguments = ["-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgra", "-s", "2560x1600", "-r", "\(fps / step)", "-i", "-",
                       "-vf", "scale=1600:1000:flags=lanczos:out_color_matrix=bt709:out_range=tv", "-c:v", "libx264", "-crf", "20", "-preset", "medium", "-pix_fmt", "yuv420p",
                       "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "iec61966-2-1",
                       "-movflags", "+faststart", "\(folder)/\(name).mp4"]
        p.standardInput = pipe
        try! p.run()
        movie = (p, pipe.fileHandleForWriting)
    }

    private func add() async {
        count += 1
        guard count % step == 0 else { return }
        await wait(0.002) // lets SwiftUI redraw the panel
        autoreleasepool { try? movie?.pipe.write(contentsOf: Data(draw().bytes)) }
    }

    private func finish() {
        caption = ""; captionShown = 0
        try? movie?.pipe.close()
        movie?.process.waitUntilExit()
        movie = nil
    }

    private func openPanel() {
        let controller = NSHostingController(rootView: PanelView(settings: app.settings, model: app.model).environment(\.controlActiveState, .key))
        controller.sizingOptions = .preferredContentSize
        app.popover.contentViewController = NSViewController()
        window = DemoWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.appearance = NSAppearance(named: .darkAqua)
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderBack(nil)
        app.testPanelOpen = true
    }
}

private extension Settings {
    func usePresetForDemo(_ l: Levels) { levels = l }
}

/// Far outside every display, and drawn as if it were in front.
private final class DemoWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

// MARK: The installation video's windows, drawn to resemble macOS

private let owlIcon = NSImage(contentsOfFile: UITest.folder! + "/icon.png")!

private struct Push: View { // a push button that needs no real window
    var title: String, main = false
    var body: some View {
        Text(title).font(.system(size: 13, weight: main ? .medium : .regular)).foregroundColor(main ? .white : .black)
            .padding(.horizontal, 14).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(main ? Color(red: 0.05, green: 0.47, blue: 1) : Color(white: 0.87)))
    }
}

private struct Lights: View {
    var title = ""
    var body: some View {
        ZStack {
            Text(title).font(.system(size: 13, weight: .semibold))
            HStack(spacing: 8) {
                ForEach([Color(red: 0.99, green: 0.37, blue: 0.34), Color(red: 0.99, green: 0.74, blue: 0.2), Color(red: 0.2, green: 0.78, blue: 0.3)], id: \.self) {
                    Circle().fill($0).frame(width: 12, height: 12)
                }
                Spacer()
            }.padding(.leading, 14)
        }.frame(height: 38).foregroundColor(.black)
    }
}

private struct DownloadCard: View {
    let button: NSImage
    var body: some View {
        VStack(spacing: 0) {
            Lights(title: "github.com")
            Divider()
            Image(nsImage: owlIcon).resizable().frame(width: 76, height: 76).padding(.top, 18)
            Text("Owlshade").font(.system(size: 26, weight: .bold)).padding(.top, 4)
            Image(nsImage: button).resizable().frame(width: 320, height: 76).padding(.top, 14)
            Spacer()
        }.foregroundColor(.black)
    }
}

private struct DiskCard: View {
    var body: some View {
        VStack(spacing: 0) {
            Lights(title: "Owlshade")
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 8) { Image(nsImage: owlIcon).resizable().frame(width: 96, height: 96); Text("Owlshade") }.frame(width: 190)
                Image(systemName: "arrow.right").font(.system(size: 34, weight: .light)).foregroundColor(Color(white: 0.6)).frame(width: 100)
                VStack(spacing: 8) {
                    Image(systemName: "folder.fill").resizable().scaledToFit().foregroundColor(Color(red: 0.36, green: 0.68, blue: 0.93))
                        .frame(width: 96, height: 96)
                    Text("Applications")
                }.frame(width: 190)
            }.padding(.top, 80)
            Spacer()
        }.font(.system(size: 13)).foregroundColor(.black)
    }
}

private struct AlertCard: View {
    var title: String, text: String, first: String, second: String
    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: owlIcon).resizable().frame(width: 58, height: 58).padding(.top, 20)
            Text(title).font(.system(size: 14, weight: .bold))
            Text(text).font(.system(size: 12)).multilineTextAlignment(.center).padding(.horizontal, 22).frame(height: 62, alignment: .top)
            wide(first, true)
            wide(second, false)
            Spacer(minLength: 0)
        }.foregroundColor(.black)
    }
    private func wide(_ s: String, _ main: Bool) -> some View {
        Text(s).font(.system(size: 13, weight: .medium)).foregroundColor(main ? .white : .black).frame(width: 246, height: 30)
            .background(RoundedRectangle(cornerRadius: 8).fill(main ? Color(red: 0.05, green: 0.47, blue: 1) : Color(white: 0.87)))
    }
}

private struct SettingsFrame<Content: View>: View {
    var title: String, sidebar: Bool
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(spacing: 0) {
            if sidebar {
                VStack(alignment: .leading, spacing: 3) {
                    Lights().frame(width: 180)
                    ForEach(["General", "Accessibility", "Appearance", "Desktop & Dock", "Displays", "Privacy & Security"], id: \.self) { s in
                        let on = s == "Privacy & Security"
                        Text(s).foregroundColor(on ? .white : .black).padding(.horizontal, 10).frame(width: 160, height: 28, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color(red: 0.05, green: 0.47, blue: 1) : .clear)).padding(.leading, 10)
                    }
                    Spacer()
                }.frame(width: 180).background(Color(white: 0.91))
            }
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(.system(size: 15, weight: .bold)).frame(height: 38)
                content()
                Spacer(minLength: 0)
            }.padding(.horizontal, 20)
        }.font(.system(size: 13)).foregroundColor(.black).clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

private struct SecurityCard: View {
    var body: some View {
        SettingsFrame(title: "Privacy & Security", sidebar: true) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Security").font(.system(size: 13, weight: .bold)).padding(.top, 82)
                VStack(alignment: .leading, spacing: 12) {
                    HStack { Text("Allow applications from"); Spacer(); Text("App Store & Known Developers").foregroundColor(.gray) }
                    Divider()
                    HStack {
                        Text("“Owlshade” was blocked to\nprotect your Mac.").fixedSize()
                        Spacer()
                        Push(title: "Open Anyway")
                    }
                }.padding(14).background(RoundedRectangle(cornerRadius: 9).fill(.white))
            }
        }
    }
}

private struct PermissionCard: View {
    var on: Bool
    var body: some View {
        SettingsFrame(title: "Screen & System Audio Recording", sidebar: false) {
            Text("Allow the applications below to record the content of your screen and audio, even while using other applications.")
                .foregroundColor(.gray).fixedSize(horizontal: false, vertical: true).frame(height: 40)
            HStack(spacing: 12) {
                Image(nsImage: owlIcon).resizable().frame(width: 32, height: 32)
                Text("Owlshade")
                Spacer()
                Capsule().fill(on ? Color(red: 0.05, green: 0.47, blue: 1) : Color(white: 0.8)).frame(width: 40, height: 23)
                    .overlay(Circle().fill(.white).padding(2), alignment: on ? .trailing : .leading)
            }.padding(14).background(RoundedRectangle(cornerRadius: 9).fill(.white)).padding(.top, 34)
        }
    }
}
