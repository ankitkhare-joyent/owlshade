import AppKit
import CoreMedia
import CoreVideo
import Metal
import QuartzCore
import ScreenCaptureKit
import Vision

/// The shade for one display. A plain black layer is the safe default; the
/// Metal layer replaces it only while live frames are arriving.
final class Overlay: NSObject, SCStreamOutput, SCStreamDelegate {
    static let level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
    let displayID: CGDirectDisplayID
    let key: String   // stable across reconnects
    let name: String
    var onStatus: (String?) -> Void = { _ in }

    let window: NSWindow
    /// Off-screen tests feed frames in and never show a window or capture.
    private let offscreen: Bool
    private var offscreenTarget: MTLTexture?
    private(set) var isShown = false
    let gamma: Gamma
    private let plain = CALayer()
    private let metal = CAMetalLayer()
    private let pixelSize: CGSize

    // Main thread only.
    private var stream: SCStream?
    private var generation = 0
    private var wantsText = false
    private var starting = false
    private var activeOffscreen = 0

    // Render queue only.
    private let queue = DispatchQueue(label: "owlshade.render", qos: .userInteractive)
    // Frames arrive on their own queue and only the newest waits to be drawn,
    // so a slow moment drops frames instead of building up a delay.
    private let captureQueue = DispatchQueue(label: "owlshade.capture", qos: .userInteractive)
    private let pendingLock = NSLock()
    private var pending: (buffer: CVPixelBuffer, shown: Double)?
    private var skipped = 0
    private let looking = DispatchQueue(label: "owlshade.codes", qos: .utility)
    private var frames = 0, lookPlanned = false, lastLook = 0.0
    private var renderer: TextRenderer?
    private var cache: CVMetalTextureCache?
    private var frame: (buffer: CVPixelBuffer, texture: CVMetalTexture)?
    private var params = ShadeParams(background: 1, picture: 1, text: 1)
    private var activeGeneration = 0
    private var announced = false
    private var captured: Double = 0 // when the frame was on screen
    private let timingLock = NSLock()
    private var delays: [(at: Double, delay: Double)] = []

    init(screen: NSScreen, displayID: CGDirectDisplayID, offscreen: Bool = false) {
        self.offscreen = offscreen
        self.displayID = displayID
        key = CGDisplayCreateUUIDFromDisplayID(displayID)
            .map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? "\(displayID)"
        name = screen.localizedName
        gamma = Gamma(display: displayID, real: !offscreen)
        let scale = screen.backingScaleFactor
        pixelSize = CGSize(width: (screen.frame.width * scale).rounded(),
                           height: (screen.frame.height * scale).rounded())
        window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.sharingType = .none // stay out of screenshots unless asked
        window.animationBehavior = .none
        window.level = Self.level
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.setFrame(screen.frame, display: false)

        let view = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        let root = CALayer()
        view.layer = root
        view.wantsLayer = true
        window.contentView = view
        let still: [String: CAAction] = ["opacity": NSNull(), "hidden": NSNull(), "contents": NSNull()]
        plain.backgroundColor = .black
        plain.actions = still
        metal.actions = still
        metal.isOpaque = false
        metal.isHidden = true
        metal.pixelFormat = TextRenderer.format
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.contentsScale = scale
        metal.drawableSize = pixelSize
        metal.maximumDrawableCount = 3
        metal.displaySyncEnabled = false // the window server syncs; waiting twice adds a frame
        for l in [plain, metal] as [CALayer] { l.frame = view.bounds; root.addSublayer(l) }

        if let device = MTLCreateSystemDefaultDevice() {
            metal.device = device
            renderer = try? TextRenderer(device: device)
            CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        }
    }

    func apply(_ look: Look, textBoost: Bool, warmth: Double = 0) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plain.opacity = look.plain
        CATransaction.commit()
        queue.async { [self] in
            guard look.showsWindow, look.params != params else { return }
            params = look.params
            if announced { draw(reanalyze: false) }
        }
        // Dim by one method before undimming by the other: a moment too dark
        // is better than a flash.
        if gamma.level > look.gamma { gamma.set(look.gamma) }
        if look.showsWindow {
            if !isShown, !offscreen {
                window.orderFrontRegardless()
                TopSpace.shared.add(window)
            }
        } else if isShown {
            window.orderOut(nil)
        }
        isShown = look.showsWindow
        gamma.set(look.gamma, warmth: Float(warmth))

        // Behind a system dialog the capture keeps running, so text returns at once.
        wantsText = textBoost && (look.showsWindow || (wantsText && look.gamma < 1))
        if wantsText { startCapture() } else { stopCapture() }
    }

    var inScreenshots = false { didSet { Self.share(window, inScreenshots) } }
    static func share(_ window: NSWindow, _ on: Bool) { window.sharingType = on ? .readOnly : .none }

    func close() {
        wantsText = false
        stopCapture()
        window.orderOut(nil)
        isShown = false
        gamma.set(1, warmth: 0)
    }

    // MARK: Capture

    private func startCapture() {
        guard stream == nil, !starting else { return }
        guard renderer != nil else { return onStatus("Text boost needs Metal, which isn't available.") }
        if offscreen {
            guard activeOffscreen == 0 else { return }
            generation += 1
            let mine = generation
            activeOffscreen = mine
            queue.async { self.activeGeneration = mine; self.announced = false }
            return
        }
        // Asking for content without permission would prompt on every slider move.
        guard CGPreflightScreenCaptureAccess() else { return onStatus(Self.permissionMessage) }
        starting = true
        generation += 1
        let mine = generation
        Task { @MainActor in
            defer {
                starting = false
                // Text boost was switched off and on again while this was starting.
                if wantsText, mine != generation { startCapture() }
            }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard wantsText, mine == generation else { return }
                guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                    throw AppError("Display not available for capture")
                }
                // Capturing our own shade would feed it back into itself.
                let me = content.applications.filter { $0.processID == getpid() }
                guard !me.isEmpty else { throw AppError("Could not exclude Owlshade from capture") }
                let config = SCStreamConfiguration()
                config.width = Int(pixelSize.width)
                config.height = Int(pixelSize.height)
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.colorSpaceName = CGColorSpace.sRGB
                // Faster than the display, so no frame waits for the next slot.
                config.minimumFrameInterval = CMTime(value: 1, timescale: 120)
                config.queueDepth = 4
                config.showsCursor = false
                let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
                let s = SCStream(filter: filter, configuration: config, delegate: self)
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
                queue.async { self.activeGeneration = mine; self.announced = false }
                try await s.startCapture()
                guard wantsText, mine == generation else {
                    try? await s.stopCapture()
                    return
                }
                stream = s
                onStatus(nil)
            } catch {
                guard mine == generation else { return }
                showPlain()
                onStatus(CGPreflightScreenCaptureAccess()
                    ? "Text boost paused: \(error.localizedDescription)" : Self.permissionMessage)
                retryLater(mine)
            }
        }
    }
    static let permissionMessage = "To brighten text, Owlshade needs to see the screen. Click Allow, turn on Owlshade in the list, then click Relaunch. Nothing is saved or sent."

    private func retryLater(_ mine: Int) {
        // Without permission, retrying would only re-prompt; relaunch picks it up.
        guard CGPreflightScreenCaptureAccess() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.wantsText, self.generation == mine, self.stream == nil else { return }
            self.startCapture()
        }
    }

    private func stopCapture() {
        activeOffscreen = 0
        guard stream != nil || starting || offscreen else { return showPlain() }
        generation += 1
        let s = stream
        stream = nil
        showPlain()
        if let s { Task { try? await s.stopCapture() } }
    }

    private func showPlain() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plain.isHidden = false
        metal.isHidden = true
        CATransaction.commit()
        queue.async { [self] in
            activeGeneration = 0
            announced = false
            frame = nil
        }
    }

    func stream(_ stopped: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [self] in
            guard stream === stopped else { return }
            stream = nil
            showPlain()
            onStatus("Text boost paused: \(error.localizedDescription)")
            retryLater(generation)
        }
    }

    // MARK: Rendering (render queue)

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pixels = sample.imageBuffer else { return }
        // Our own drawing can trigger captures in which nothing changed.
        if let dirty = info.first?[.dirtyRects] as? [Any], dirty.isEmpty { skipped += 1; return }
        receive(pixels, shown: (info.first?[.displayTime] as? UInt64).map(Self.seconds) ?? CACurrentMediaTime())
    }

    func receive(_ pixels: CVPixelBuffer, shown: Double) {
        pendingLock.lock()
        let waiting = pending != nil
        pending = (pixels, shown)
        pendingLock.unlock()
        if !waiting { queue.async { self.drawPending() } }
    }

    private func drawPending() {
        pendingLock.lock()
        let next = pending
        pending = nil
        pendingLock.unlock()
        guard let (pixels, shown) = next, activeGeneration != 0, let cache else { return }
        var texture: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, pixels, nil, TextRenderer.format,
                                                  CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels),
                                                  0, &texture)
        guard let texture else { return }
        frame = (pixels, texture)
        captured = shown
        draw(reanalyze: true)
        frames += 1
        if !lookPlanned { planLook(after: 0.3) }
    }

    /// Looks for barcodes once the screen has been still for a moment, or every
    /// two seconds if it never is.
    private func planLook(after delay: Double) {
        lookPlanned = true
        let seen = frames
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.lookPlanned = false
            guard self.activeGeneration != 0, let buffer = self.frame?.buffer else { return }
            if self.frames != seen, CACurrentMediaTime() - self.lastLook < 2 { return self.planLook(after: delay) }
            self.lastLook = CACurrentMediaTime()
            let at = self.frames
            self.looking.async {
                let found = Codes.detect(VNImageRequestHandler(cvPixelBuffer: buffer), width: CVPixelBufferGetWidth(buffer),
                                         height: CVPixelBufferGetHeight(buffer))
                guard !found.isEmpty else { return }
                self.queue.async {
                    // A newer frame may have moved everything: look again instead.
                    guard self.frames == at else { if !self.lookPlanned { self.planLook(after: delay) }; return }
                    if self.renderer?.hold(found) == true { self.draw(reanalyze: false) }
                }
            }
        }
    }

    private func draw(reanalyze: Bool) {
        guard let renderer, let frame, let source = CVMetalTextureGetTexture(frame.texture) else { return }
        // Find backgrounds before asking for a drawable, which are scarce.
        if reanalyze { renderer.analyze(source) }
        guard let buffer = renderer.queue.makeCommandBuffer() else { return }
        let shown = captured
        let presented: (Double) -> Void = { [weak self] time in
            guard let self, reanalyze, time > 0 else { return }
            self.timingLock.lock()
            self.delays.append((time, time - shown))
            if self.delays.count > 600 { self.delays.removeFirst(300) }
            self.timingLock.unlock()
        }
        if offscreen {
            if offscreenTarget == nil { offscreenTarget = Offline.target(renderer.device, source.width, source.height) }
            guard let target = offscreenTarget else { return }
            renderer.encode(buffer, source: source, target: target, params: params)
            buffer.addCompletedHandler { _ in presented(CACurrentMediaTime()) }
        } else {
            guard let drawable = metal.nextDrawable() else { return }
            renderer.encode(buffer, source: source, target: drawable.texture, params: params)
            drawable.addPresentedHandler { presented($0.presentedTime) }
            buffer.present(drawable)
        }
        let first = !announced
        announced = true
        let mine = activeGeneration
        buffer.addCompletedHandler { [weak self] _ in
            _ = frame // keep the captured surface alive until the GPU is done
            guard first else { return }
            DispatchQueue.main.async {
                guard let self, self.wantsText, self.generation == mine else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.metal.isHidden = false
                self.plain.isHidden = true
                CATransaction.commit()
            }
        }
        buffer.commit()
    }

    private static func seconds(_ ticks: UInt64) -> Double {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return Double(ticks) * Double(base.numer) / Double(base.denom) / 1e9
    }

    // MARK: Tests

    var showsText: Bool { !metal.isHidden && (stream != nil || activeOffscreen != 0) }
    var analysis: (gpu: Double, cpu: Double) { queue.sync { renderer?.analysis ?? (0, 0) } }
    var currentParams: ShadeParams { queue.sync { params } }
    func frameCount() -> Int { timingLock.lock(); defer { timingLock.unlock() }; return delays.count }
    func skippedFrames() -> Int { captureQueue.sync { skipped } }
    func resetTiming() { timingLock.lock(); delays = []; timingLock.unlock() }

    /// Frames per second, and the median time from screen to shaded screen.
    func timing() -> (fps: Double, latency: Double) {
        timingLock.lock(); defer { timingLock.unlock() }
        guard delays.count > 2, let a = delays.first?.at, let b = delays.last?.at, b > a else { return (0, 1) }
        return (Double(delays.count - 1) / (b - a), delays.map(\.delay).sorted()[delays.count / 2])
    }

    /// The last off-screen result, with the settings it was drawn with.
    func result() -> (image: Offline.Image, params: ShadeParams)? {
        queue.sync {
            guard let renderer, let t = offscreenTarget, let image = Offline.read(t, renderer.queue) else { return nil }
            return (image, params)
        }
    }
}
