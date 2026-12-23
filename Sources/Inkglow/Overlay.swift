import AppKit
import CoreMedia
import CoreVideo
import Metal
import QuartzCore
import ScreenCaptureKit

/// The shade for one display. A plain black layer is the safe default; the
/// Metal layer replaces it only while live frames are arriving.
final class Overlay: NSObject, SCStreamOutput, SCStreamDelegate {
    static let level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
    let displayID: CGDirectDisplayID
    let key: String   // stable across reconnects
    let name: String
    var onStatus: (String?) -> Void = { _ in }

    let window: NSWindow
    let gamma: Gamma
    private let plain = CALayer()
    private let metal = CAMetalLayer()
    private let pixelSize: CGSize

    // Main thread only.
    private var stream: SCStream?
    private var generation = 0
    private var wantsText = false
    private var starting = false

    // Render queue only.
    private let queue = DispatchQueue(label: "inkglow.render", qos: .userInteractive)
    private var renderer: TextRenderer?
    private var cache: CVMetalTextureCache?
    private var frame: (buffer: CVPixelBuffer, texture: CVMetalTexture)?
    private var params = ShadeParams(shade: 0, textLevel: 0, contrast: 0)
    private var activeGeneration = 0
    private var announced = false
    private var framesDrawn = 0

    init(screen: NSScreen, displayID: CGDirectDisplayID) {
        self.displayID = displayID
        key = CGDisplayCreateUUIDFromDisplayID(displayID)
            .map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? "\(displayID)"
        name = screen.localizedName
        gamma = Gamma(display: displayID)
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
        window.sharingType = .none // stay out of screenshots where macOS allows it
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
        for l in [plain, metal] as [CALayer] { l.frame = view.bounds; root.addSublayer(l) }

        if let device = MTLCreateSystemDefaultDevice() {
            metal.device = device
            renderer = try? TextRenderer(device: device)
            CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        }
    }

    func apply(_ look: Look, textBoost: Bool) {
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
            if !window.isVisible {
                window.orderFrontRegardless()
                TopSpace.shared.add(window)
            }
        } else if window.isVisible {
            window.orderOut(nil)
        }
        gamma.set(look.gamma)

        // Behind a system dialog the capture keeps running, so text returns at once.
        wantsText = textBoost && (look.showsWindow || (wantsText && look.gamma < 1))
        if wantsText { startCapture() } else { stopCapture() }
    }

    func close() {
        wantsText = false
        stopCapture()
        window.orderOut(nil)
        gamma.set(1)
    }

    // MARK: Capture

    private func startCapture() {
        guard stream == nil, !starting else { return }
        guard renderer != nil else { return onStatus("Text boost needs Metal, which isn't available.") }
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
                guard !me.isEmpty else { throw AppError("Could not exclude Inkglow from capture") }
                let config = SCStreamConfiguration()
                config.width = Int(pixelSize.width)
                config.height = Int(pixelSize.height)
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.colorSpaceName = CGColorSpace.sRGB
                config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
                config.queueDepth = 4
                config.showsCursor = false
                let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
                let s = SCStream(filter: filter, configuration: config, delegate: self)
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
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
    static let permissionMessage = "Text boost needs Screen Recording permission."

    private func retryLater(_ mine: Int) {
        // Without permission, retrying would only re-prompt; relaunch picks it up.
        guard CGPreflightScreenCaptureAccess() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.wantsText, self.generation == mine, self.stream == nil else { return }
            self.startCapture()
        }
    }

    private func stopCapture() {
        guard stream != nil || starting else { return showPlain() }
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
        guard type == .screen, activeGeneration != 0,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pixels = sample.imageBuffer, let cache else { return }
        var texture: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, pixels, nil, TextRenderer.format,
                                                  CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels),
                                                  0, &texture)
        guard let texture else { return }
        frame = (pixels, texture)
        draw(reanalyze: true)
    }

    private func draw(reanalyze: Bool) {
        guard let renderer, let frame, let source = CVMetalTextureGetTexture(frame.texture),
              let drawable = metal.nextDrawable(), let buffer = renderer.queue.makeCommandBuffer() else { return }
        renderer.encode(buffer, source: source, target: drawable.texture, params: params, reanalyze: reanalyze)
        buffer.present(drawable)
        framesDrawn += 1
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

    /// Numbers only, never pixels: how much of the live screen reads as text.
    func diagnostics() -> [String: Any] {
        var out: [String: Any] = ["windowVisible": window.isVisible, "textLayerVisible": !metal.isHidden,
                                  "capturing": stream != nil, "gammaLevel": gamma.level,
                                  "gammaReadback": Gamma.read(displayID)?.r.max() ?? -1]
        queue.sync {
            out["framesDrawn"] = framesDrawn
            out["shade"] = params.shade
            guard let renderer, let frame, let source = CVMetalTextureGetTexture(frame.texture) else { return }
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: TextRenderer.format, width: source.width, height: source.height, mipmapped: false)
            d.usage = .renderTarget
            d.storageMode = .shared
            guard let target = renderer.device.makeTexture(descriptor: d),
                  let buffer = renderer.queue.makeCommandBuffer() else { return }
            renderer.encode(buffer, source: source, target: target, params: params, reanalyze: true)
            buffer.commit()
            buffer.waitUntilCompleted()
            var bytes = [UInt8](repeating: 0, count: source.width * source.height * 4)
            target.getBytes(&bytes, bytesPerRow: source.width * 4,
                            from: MTLRegionMake2D(0, 0, source.width, source.height), mipmapLevel: 0)
            let plainAlpha = Int((params.shade * 255).rounded())
            var lit = 0
            for i in stride(from: 3, to: bytes.count, by: 4) where abs(Int(bytes[i]) - plainAlpha) > 2 { lit += 1 }
            out["textPixelPercent"] = Double(lit) * 400 / Double(bytes.count)
            out["gpuMs"] = (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
        }
        return out
    }
}
