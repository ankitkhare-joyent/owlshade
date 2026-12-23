import AppKit
import CoreImage
import Carbon.HIToolbox

/// `Owlshade --ui-test folder` runs the real app off-screen: it clicks the real
/// panel in a window nobody can see and feeds imitation screens through the
/// real drawing code. It never touches the display, menu bar, pointer,
/// keyboard, or the user's settings, so the Mac stays usable.
@MainActor
final class UITest {
    nonisolated static let folder: String? = {
        let a = CommandLine.arguments
        return a.firstIndex(of: "--ui-test").flatMap { a.indices.contains($0 + 1) ? a[$0 + 1] : nil }
    }()

    private let app: AppDelegate, folder: String
    private var lines: [String] = [], failures = 0
    private var window: NSWindow!

    init(_ app: AppDelegate, folder: String) { self.app = app; self.folder = folder }

    private func check(_ name: String, _ pass: Bool, _ detail: Any = "") {
        lines.append("\(pass ? "ok  " : "FAIL") \(name) \(detail)")
        if !pass { failures += 1 }
        save()
    }
    private func note(_ s: String) { lines.append("     " + s); save() }
    private func save() {
        try? lines.joined(separator: "\n").write(toFile: folder + "/progress.txt", atomically: true, encoding: .utf8)
    }
    private func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    /// The screen's pixels as capture delivers them.
    private func frame(_ image: Offline.Image) -> CVPixelBuffer {
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &out)
        CVPixelBufferLockBaseAddress(out!, [])
        let base = CVPixelBufferGetBaseAddress(out!)!, row = CVPixelBufferGetBytesPerRow(out!)
        image.bytes.withUnsafeBytes { bytes in
            for y in 0..<image.height {
                memcpy(base + y * row, bytes.baseAddress! + y * image.width * 4, image.width * 4)
            }
        }
        CVPixelBufferUnlockBaseAddress(out!, [])
        return out!
    }

    /// Processor seconds this app has used.
    private static func processorTime() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }

    func run() async {
        let s = app.settings
        await wait(0.3)
        guard let overlay = app.overlays.first else { check("a display is found", false); return finish() }
        let size = Scene.size, width = Int(size.width), height = Int(size.height)

        for page in Scene.allCases {
            let input = Offline.Image(width: width, height: height) { page.draw($0, in: size) }
            let pixels = frame(input)
            for darkness in [0.8, 1.0] {
                s.darkness = darkness
                overlay.receive(pixels, shown: CACurrentMediaTime())
                await wait(0.08)
                guard let shot = overlay.result() else { check("\(page.rawValue) is drawn", false); continue }
                page.check(shot.image, shot.params, original: input) {
                    self.check("\(page.rawValue) at \(Int(darkness * 100))%: \($0)", $1, String(format: "%.3f", $2))
                }
                if darkness == 1 { try? shot.image.write("\(folder)/\(page.rawValue).png") }
            }
        }

        // Scrolling: 60 different frames a second, as a screen would send them.
        var pages = [Scene.videosDark, .article].map { page in
            (name: page.rawValue, draw: { (ctx: CGContext, by: CGFloat) in page.draw(ctx, in: size, scroll: by) })
        }
        // Pictures of real websites: OWLSHADE_PAGES="a.png b.png"
        for file in (ProcessInfo.processInfo.environment["OWLSHADE_PAGES"] ?? "").split(separator: " ").map(String.init) {
            guard let cg = NSImage(contentsOfFile: file)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            pages.append(((file as NSString).lastPathComponent, { ctx, by in
                for y in [by, by - size.height] { ctx.draw(cg, in: CGRect(x: 0, y: y, width: size.width, height: size.height)) }
            }))
        }
        for page in pages {
            let frames = (0..<12).map { i in
                frame(Offline.Image(width: width, height: height) { page.draw($0, CGFloat(i) * 24) })
            }
            overlay.resetTiming()
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "feed", qos: .userInteractive))
            var i = 0
            timer.schedule(deadline: .now(), repeating: 1.0 / 60, leeway: .nanoseconds(0))
            timer.setEventHandler { overlay.receive(frames[i % 12], shown: CACurrentMediaTime()); i += 1 }
            timer.resume()
            let used = Self.processorTime()
            await wait(2)
            let load = (Self.processorTime() - used) / 2 * 100
            timer.cancel()
            let t = overlay.timing(), a = overlay.analysis
            check("\(page.name) scrolling: smooth", t.fps > 57, String(format: "%.0f fps", t.fps))
            check("\(page.name) scrolling: drawn within a frame", t.latency < 0.0167,
                  String(format: "%.1f ms (analysis %.1f + %.1f)", t.latency * 1000, a.gpu, a.cpu))
            check("\(page.name) scrolling: light on the processor", load < 40, String(format: "%.0f%% of one core", load))
        }

        let used = Self.processorTime()
        await wait(1.5)
        let idle = (Self.processorTime() - used) / 1.5 * 100
        check("a still screen takes next to no processor time", idle < 2, String(format: "%.1f%% of one core", idle))

        // A barcode is found once the screen settles, and let go once it's gone.
        s.darkness = 1
        func barcode(_ shown: Bool) -> CVPixelBuffer {
            frame(Offline.Image(width: width, height: height) { ctx in
                ctx.setFillColor(gray: 1, alpha: 1)
                ctx.fill(CGRect(origin: .zero, size: size))
                let f = CIFilter(name: "CICode128BarcodeGenerator")!
                f.setValue(Data("OWLSHADE".utf8), forKey: "inputMessage")
                ctx.interpolationQuality = .none
                if shown, let o = f.outputImage, let code = CIContext().createCGImage(o, from: o.extent) {
                    ctx.draw(code, in: CGRect(x: 800, y: 700, width: code.width * 4, height: code.height * 4))
                }
            })
        }
        overlay.receive(barcode(true), shown: 0)
        await wait(1)
        let margin = CGRect(x: 800, y: 700, width: 40, height: 100) // clear in the code, so the page if unprotected
        let kept = overlay.result()?.image.stats(margin).peak ?? 0
        check("a barcode is protected once the screen settles", kept > 0.3, kept)
        overlay.receive(barcode(false), shown: 0)
        await wait(0.1)
        let gone = overlay.result()?.image.stats(margin).peak ?? 1
        check("its place is dark again when it goes", gone < 0.1, gone)

        // The panel, using real clicks.
        s.darkness = 0.7
        openPanel()
        await wait(0.4)
        picture("panel")
        app.model.status = Overlay.permissionMessage
        await wait(0.3)
        picture("panel-welcome")
        fits("first-run")
        check("the first-run page offers Allow at the top", (ControlMap.frames["Allow"]?.maxY ?? 999) < 200)
        let asked = s.levels
        await click("Just Dim")
        check("Just Dim needs no permission", !s.redraws && overlay.isShown && !overlay.showsText)
        s.levels = asked
        await wait(0.1)
        overlay.receive(frame(Offline.Image(width: width, height: height) { Scene.article.draw($0, in: size) }), shown: 0)
        await wait(0.3)
        check("text returns once it's wanted again", overlay.showsText)
        app.model.status = nil
        await wait(0.3)
        await drag("Darkness", to: 0.5)
        check("Darkness slider", abs(s.darkness - 0.5) < 0.08, s.darkness)
        await drag("Text brightness", to: 0.8)
        check("Text brightness slider", abs(s.textLevel - 0.8) < 0.08, s.textLevel)
        await drag("Border brightness", to: 0.6)
        check("Borders and lines slider", abs(s.borderLevel - 0.6) < 0.08, s.borderLevel)
        let before = overlay.currentParams
        await click("Chalkboard")
        check("Chalkboard switch", s.chalkboard && overlay.currentParams.chalk == 1 && overlay.currentParams.background == 0)
        await click("Chalkboard")
        check("Chalkboard off restores the settings", !s.chalkboard && overlay.currentParams == before)
        await click("Brighten text")
        check("Brighten text off leaves borders on", !s.textBoost && overlay.showsText && overlay.currentParams.border > 0
              && overlay.currentParams.text == overlay.currentParams.background)
        await click("Borders and lines")
        check("Borders and lines switch turns off", !s.borders && !overlay.showsText)
        await click("Borders and lines")
        check("Borders and lines switch turns on", s.borders)
        s.darkness = 0.9
        await click("Brighten pictures")
        check("Brighten pictures switch", s.pictures && overlay.currentParams.picture > overlay.currentParams.background)
        await click("Brighten pictures")
        await click("Brighten text")
        overlay.receive(frame(Offline.Image(width: width, height: height) { Scene.article.draw($0, in: size) }), shown: 0)
        await wait(0.3)
        check("Brighten text switch turns on", s.textBoost && overlay.showsText)
        await click("Shade")
        check("Shade switch turns off", !s.enabled && !overlay.isShown)
        await click("Shade")
        check("Shade switch turns on", s.enabled && overlay.isShown)
        await click("Pause")
        check("Pause clears the screen", app.model.pausedUntil != nil && !overlay.isShown)
        await click("Pause")
        check("Resume dims again", app.model.pausedUntil == nil && overlay.isShown)
        await drag("Warmth", to: 0.5)
        check("Warmth slider tints the screen", abs(s.warmth - 0.5) < 0.08 && abs(overlay.gamma.warmth - Float(s.warmth)) < 0.01, overlay.gamma.warmth)
        await drag("Screen brightness", to: 0.5)
        check("Screen brightness slider", abs((app.hardware[overlay.key]?.values[.brightness] ?? 0) - 0.5) < 0.08)
        let own = s.levels
        await click("Edit presets")
        await wait(0.3)
        await click("Save Current")
        check("saves a preset", s.presets.last?.name == "Preset 1" && s.presets.last?.levels == own)
        await wait(0.3)
        await click("Preset Night")
        check("applies a preset", s.levels == Preset.starters[1].levels && abs(overlay.gamma.warmth - 0.7) < 0.01, s.darkness)
        await click("Preset Preset 1")
        check("returns to the saved preset", s.levels == own)
        await click("Edit presets")
        await wait(0.3)
        await click("Preset Preset 1")
        check("deletes a preset", s.presets.count == 2 && s.levels == own)
        await click("Edit presets")
        await wait(0.3)
        await click("Edit presets")
        await click("Brighten pictures")
        await wait(0.3)
        picture("panel-full")
        fits("main") // with everything open
        await click("Brighten pictures")
        await click("Edit presets")
        await wait(0.3)
        await click("More options")
        await wait(0.4)
        check("More options opens", app.model.showsMore)
        picture("panel-more")
        fits("more")
        await click("Show the shade in screenshots")
        check("Show the shade in screenshots", s.inScreenshots && overlay.inScreenshots)
        // AppKit's own answer goes stale, so ask the window server, using the panel's window.
        func shared(_ on: Bool) -> Bool {
            Overlay.share(window, on)
            let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(window.windowNumber)) as? [[String: Any]]
            return (info?.first?[kCGWindowSharingState as String] as? Int).map { $0 > 0 } == on
        }
        check("macOS hides and shows a window in screenshots", shared(false) && shared(true))
        await click("Show the shade in screenshots")
        check("Hide the shade from screenshots", !s.inScreenshots && !overlay.inScreenshots)
        await click("Dim the pointer too")
        check("Dim the pointer too", s.dimPointer && overlay.gamma.level < 1, overlay.gamma.level)
        await click("Dim the pointer too")
        check("Dim the pointer off", !s.dimPointer && overlay.gamma.level == 1, overlay.gamma.level)
        await click("Shortcuts lower the backlight first")
        check("backlight-first switch", s.backlightFirst)
        s.backlightFirst = false
        await click("No shade in games")
        check("No shade in games switch", s.skipGames)
        await click("Black Out Screen")
        check("Black Out covers the screen and lowers the backlight",
              app.covers[overlay.key]?.kind == .black && app.hardware[overlay.key]?.values[.brightness] == 0)
        app.toggleCover(.black, on: overlay.key)
        check("the backlight returns afterwards", app.covers.isEmpty && abs((app.hardware[overlay.key]?.values[.brightness] ?? 0) - 0.5) < 0.1,
              app.hardware[overlay.key]?.values[.brightness] ?? -1)
        await click("Shortcuts")
        await wait(0.3)
        picture("panel-shortcuts")
        fits("shortcuts")
        await click("Shortcut Darker")
        check("shortcut recorder starts", app.model.recording == .darker, app.model.recording?.rawValue ?? "none")
        key(UInt16(kVK_F1), "")
        await wait(0.2)
        check("records F1 as a shortcut", s.shortcut(.darker)?.label == "F1", s.shortcut(.darker)?.label ?? "none")
        await click("Reset")
        check("Reset restores shortcuts", s.shortcut(.darker) == Action.darker.standard)
        window.orderOut(nil)
        app.testPanelOpen = false

        // Shortcuts, through the same handler the system calls.
        let darkness = s.darkness
        HotKeys.simulate(Action.allCases.firstIndex(of: .darker)! + 1)
        check("Darker shortcut", s.darkness > darkness, s.darkness)
        HotKeys.simulate(Action.allCases.firstIndex(of: .toggleShade)! + 1)
        check("Shade shortcut", !s.enabled)
        HotKeys.simulate(Action.allCases.firstIndex(of: .toggleShade)! + 1)

        // What each app in front gets.
        await wait(0.4)
        s.appRules = [AppRule(id: "test.player", name: "Player", preset: nil), AppRule(id: "test.editor", name: "Editor", preset: "night")]
        let mine = s.levels
        app.front = .init(id: "test.player", name: "Player", isGame: false)
        await wait(0.1)
        check("the shade eases away", overlay.isShown)
        await wait(0.3)
        check("an app can be left alone", !overlay.isShown && overlay.gamma.warmth == 0 && app.model.ruleNotice != nil)
        app.front = .init(id: "test.editor", name: "Editor", isGame: false)
        await wait(0.4)
        check("an app can have its own preset", overlay.isShown && abs(overlay.gamma.warmth - 0.7) < 0.01 && s.levels == mine)
        app.front = .init(id: "test.game", name: "Game", isGame: true)
        await wait(0.4)
        check("games are left alone when asked", !overlay.isShown)
        s.skipGames = false
        app.front = .init(id: "test.other", name: "Other", isGame: false)
        await wait(0.4)
        check("other apps get the usual look", overlay.isShown && app.model.ruleNotice == nil)

        // One scale: shade first on the way up, backlight first on the way down.
        s.darkness = 0
        s.backlightFirst = true
        app.setHardware(overlay.key, .brightness, 0.05)
        func run(_ a: Action) { HotKeys.simulate(Action.allCases.firstIndex(of: a)! + 1) }
        run(.darker)
        check("darker empties the backlight first", app.hardware[overlay.key]?.values[.brightness] == 0 && s.darkness == 0)
        run(.darker)
        check("then adds shade", s.darkness > 0, s.darkness)
        run(.lighter); run(.lighter)
        check("lighter goes back the same way", s.darkness < 0.001 && (app.hardware[overlay.key]?.values[.brightness] ?? 0) > 0)
        run(.faceLight)
        check("Face light shortcut", app.covers[overlay.key]?.kind == .light && app.hardware[overlay.key]?.values[.brightness] == 1)
        run(.toggleShade)
        check("the shade shortcut ends any cover", app.covers.isEmpty && s.enabled)
        s.darkness = 0.7; s.warmth = 0

        app.forceClearScreen = true
        await wait(0.2)
        check("steps aside for system dialogs", !overlay.isShown && overlay.gamma.level < 1, overlay.gamma.level)
        app.forceClearScreen = false
        await wait(0.2)
        check("returns after system dialogs", overlay.isShown && overlay.gamma.level == 1)
        finish()
    }

    private func finish() {
        lines.append(failures == 0 ? "PASSED" : "FAILED: \(failures)")
        save()
        try? FileManager.default.moveItem(atPath: folder + "/progress.txt", toPath: folder + "/result.txt")
        UserDefaults.standard.removePersistentDomain(forName: "app.owlshade.uitest")
        NSApp.terminate(nil)
    }

    // MARK: Driving the panel

    /// A MacBook Air leaves about 680 points under its menu bar.
    private func fits(_ page: String) {
        let h = view?.bounds.height ?? 0
        check("the \(page) page fits on a small screen", h > 0 && h < 665, h)
    }

    private var panel: NSWindow? { window }
    private var view: NSView? { window.contentViewController?.view }

    /// Far outside every display, and never active.
    private func openPanel() {
        let controller = app.popover.contentViewController!
        app.popover.contentViewController = NSViewController()
        window = OffscreenWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.appearance = NSAppearance(named: .darkAqua)
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderBack(nil)
        app.testPanelOpen = true
    }

    /// In screen coordinates; the panel reports top-left based ones.
    private func element(_ name: String) -> NSRect? {
        guard let f = ControlMap.frames[name], let view else { return nil }
        return window.convertToScreen(NSRect(x: f.minX, y: view.bounds.height - f.maxY, width: f.width, height: f.height))
    }

    private func mouse(_ type: NSEvent.EventType, _ p: NSPoint, _ w: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: w.convertPoint(fromScreen: p), modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                           eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
    }

    private func press(_ points: [NSPoint]) async {
        guard let w = panel else { return }
        // Controls track the mouse in their own loop, so queue the rest first.
        for p in points.dropFirst() { NSApp.postEvent(mouse(.leftMouseDragged, p, w), atStart: false) }
        NSApp.postEvent(mouse(.leftMouseUp, points.last!, w), atStart: false)
        w.sendEvent(mouse(.leftMouseDown, points[0], w))
        await wait(0.35)
    }

    private func click(_ name: String) async {
        guard let r = element(name) else { return check("find “\(name)” in the panel", false) }
        // Switches stretch across the panel with the knob at the right end.
        await press([NSPoint(x: r.width > 200 ? r.maxX - 16 : r.midX, y: r.midY)])
    }

    private func drag(_ name: String, to fraction: CGFloat) async {
        guard let r = element(name) else { return check("find “\(name)” in the panel", false) }
        let end = NSPoint(x: r.minX + 10 + (r.width - 20) * fraction, y: r.midY)
        await press([end, end])
    }

    private func key(_ code: UInt16, _ characters: String) {
        guard let w = panel, let e = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: w.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return }
        NSApp.postEvent(e, atStart: false)
    }

    private func picture(_ name: String) {
        guard let v = view,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(white: 0.16, alpha: 1).setFill()
        v.bounds.fill()
        NSGraphicsContext.restoreGraphicsState()
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
    }
}

/// AppKit would otherwise pull the window back onto a display.
private final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { true }
}
