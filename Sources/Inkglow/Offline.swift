import AppKit
import CoreText
import Metal

/// Runs the real shader on still images: `--render in.png out.png [shade text contrast]`
/// and `--self-test`. Neither touches the screen.
enum Offline {
    struct Image {
        var width: Int, height: Int
        var bytes: [UInt8] // BGRA

        static let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

        init(width: Int, height: Int, draw: (CGContext) -> Void) {
            self.width = width
            self.height = height
            bytes = [UInt8](repeating: 0, count: width * height * 4)
            bytes.withUnsafeMutableBytes { raw in
                let ctx = CGContext(data: raw.baseAddress, width: width, height: height,
                                    bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: Self.info)!
                draw(ctx)
            }
        }

        /// Mean brightness (0...1) of the brightest / all pixels in a top-left-origin rect.
        func stats(_ r: CGRect) -> (peak: Double, mean: Double) {
            var peak = 0.0, sum = 0.0, n = 0.0
            for y in Int(r.minY)..<Int(r.maxY) {
                for x in Int(r.minX)..<Int(r.maxX) {
                    let i = (y * width + x) * 4
                    let v = Double(max(bytes[i], bytes[i + 1], bytes[i + 2])) / 255
                    peak = max(peak, v); sum += v; n += 1
                }
            }
            return (peak, sum / n)
        }

        func write(_ path: String) throws {
            let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])!
            try png.write(to: URL(fileURLWithPath: path))
        }
    }

    /// Returns what the eye would see: the overlay composited over the input.
    static func composite(_ input: Image, _ params: ShadeParams) throws -> (Image, gpuMs: Double) {
        guard let device = MTLCreateSystemDefaultDevice() else { throw AppError("No Metal device") }
        let renderer = try TextRenderer(device: device)
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: TextRenderer.format, width: input.width, height: input.height, mipmapped: false)
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .shared
        let source = device.makeTexture(descriptor: d)!, target = device.makeTexture(descriptor: d)!
        let region = MTLRegionMake2D(0, 0, input.width, input.height)
        source.replace(region: region, mipmapLevel: 0, withBytes: input.bytes, bytesPerRow: input.width * 4)
        var ms = 0.0
        for _ in 0..<30 { // lets the GPU clock up; the last run is reported
            let buffer = renderer.queue.makeCommandBuffer()!
            renderer.encode(buffer, source: source, target: target, params: params, reanalyze: true)
            buffer.commit()
            buffer.waitUntilCompleted()
            if let e = buffer.error { throw e }
            ms = (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
        }
        var overlay = [UInt8](repeating: 0, count: input.bytes.count)
        target.getBytes(&overlay, bytesPerRow: input.width * 4, from: region, mipmapLevel: 0)
        var out = input
        for i in stride(from: 0, to: overlay.count, by: 4) {
            let through = 1 - Double(overlay[i + 3]) / 255
            for k in 0..<3 {
                out.bytes[i + k] = UInt8(min(255, Double(overlay[i + k]) + Double(input.bytes[i + k]) * through))
            }
            out.bytes[i + 3] = 255
        }
        return (out, ms)
    }

    static func render(_ args: [String]) throws {
        guard args.count >= 2, let ns = NSImage(contentsOfFile: args[0]),
              let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { throw AppError("usage: --render in.png out.png [shade text contrast]") }
        let v = args.dropFirst(2).compactMap(Float.init)
        let input = Image(width: cg.width, height: cg.height) {
            $0.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        }
        let p = ShadeParams(shade: v.first ?? 0.92, textLevel: v.count > 1 ? v[1] : 0.6,
                            contrast: v.count > 2 ? v[2] : 0.5)
        let (out, ms) = try composite(input, p)
        try out.write(args[1])
        print(String(format: "%dx%d, GPU %.2f ms", cg.width, cg.height, ms))
    }

    /// Four 640x400 panels: light-on-dark, dark-on-light, grey-on-dark, photo-like noise.
    static func testCard() -> Image {
        Image(width: 1280, height: 800) { ctx in
            func fill(_ r: CGRect, _ w: CGFloat) {
                ctx.setFillColor(CGColor(srgbRed: w, green: w, blue: w, alpha: 1)); ctx.fill(r)
            }
            func text(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat) {
                for (i, size) in [CGFloat(26), 26, 60].enumerated() {
                    let s = NSAttributedString(string: "The quick brown fox jumps", attributes: [
                        .font: NSFont.systemFont(ofSize: size, weight: i == 2 ? .bold : .regular),
                        .foregroundColor: NSColor(srgbRed: w, green: w, blue: w, alpha: 1)])
                    ctx.saveGState()
                    ctx.clip(to: CGRect(x: x, y: y, width: 600, height: 400))
                    ctx.textPosition = CGPoint(x: x + 60, y: y + 300 - CGFloat(i) * 90)
                    CTLineDraw(CTLineCreateWithAttributedString(s), ctx)
                    ctx.restoreGState()
                }
            }
            fill(CGRect(x: 0, y: 400, width: 640, height: 400), 0.12); text(0, 400, 0.95)
            fill(CGRect(x: 640, y: 400, width: 640, height: 400), 1); text(640, 400, 0.05)
            fill(CGRect(x: 0, y: 0, width: 640, height: 400), 0.12); text(0, 0, 0.5)
            var seed: UInt64 = 42
            for y in stride(from: 0, to: 400, by: 4) {
                for x in stride(from: 640, to: 1280, by: 4) {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    let noise = CGFloat(seed >> 40) / CGFloat(1 << 24)
                    let base = 0.5 + 0.3 * sin(CGFloat(x) / 37) * cos(CGFloat(y) / 29)
                    fill(CGRect(x: x, y: y, width: 4, height: 4), base + (noise - 0.5) * 0.3)
                }
            }
        }
    }

    static func selfTest(savingTo path: String?) throws -> Bool {
        let card = testCard()
        let p = ShadeParams(shade: 0.95, textLevel: 0.6, contrast: 0.5)
        let (out, _) = try composite(card, p)
        if let path { try out.write(path) }
        var ok = true
        func check(_ name: String, _ pass: Bool, _ detail: Double) {
            print("\(pass ? "ok  " : "FAIL") \(name) (\(String(format: "%.3f", detail)))")
            ok = ok && pass
        }
        let light = out.stats(CGRect(x: 50, y: 60, width: 500, height: 150))
        let dark = out.stats(CGRect(x: 690, y: 60, width: 500, height: 150))
        let grey = out.stats(CGRect(x: 50, y: 460, width: 500, height: 150))
        check("light text is bright", light.peak > 0.5, light.peak)
        check("dark text is redrawn light", dark.peak > 0.5, dark.peak)
        // Plain shade would leave 50% grey text at 0.025.
        check("grey text is lifted", grey.peak > 0.3, grey.peak)
        let bg1 = out.stats(CGRect(x: 100, y: 5, width: 400, height: 40))
        let bg2 = out.stats(CGRect(x: 740, y: 5, width: 400, height: 40))
        check("dark background stays shaded", bg1.peak < 0.02, bg1.peak)
        check("white background stays shaded", bg2.peak < 0.06, bg2.peak)
        let edge = out.stats(CGRect(x: 630, y: 10, width: 20, height: 40))
        check("panel edge does not glow", edge.peak < 0.06, edge.peak)
        let photo = out.stats(CGRect(x: 640, y: 400, width: 640, height: 400))
        check("photo stays shaded", photo.mean < 0.05, photo.mean)
        let (gentle, _) = try composite(card, ShadeParams(shade: 0.3, textLevel: 0.6, contrast: 0.5))
        let g = gentle.stats(CGRect(x: 690, y: 60, width: 500, height: 150))
        check("light shade keeps the page brighter than its text", g.mean > 0.5, g.mean)
        for (minute, start, end, want) in [(60, 1200, 420, true), (1300, 1200, 420, true), (700, 1200, 420, false),
                                           (420, 1200, 420, false), (600, 540, 1020, true), (1020, 540, 1020, false)] {
            check("schedule \(start)-\(end) at \(minute)",
                  Settings.isInside(minute: minute, start: start, end: end) == want, want ? 1 : 0)
        }
        func look(_ d: Double, text: Bool, pointer: Bool, clear: Bool = false, panel: Bool = false) -> Look {
            Look(darkness: d, textBoost: text, textLevel: 0.6, contrast: 0.5, dimPointer: pointer,
                 clearScreen: clear, panelOpen: panel)
        }
        for d in [0.2, 0.5, 0.9, 1.0] {
            for text in [true, false] {
                let a = look(d, text: text, pointer: false), b = look(d, text: text, pointer: true)
                check("pointer dimming keeps the shade, darkness \(d), text \(text)",
                      abs((1 - a.plain) - (1 - b.plain) * b.gamma) < 0.001
                          && abs((1 - a.params.shade) - (1 - b.params.shade) * b.gamma) < 0.001, Double(b.gamma))
            }
        }
        let dialog = look(1, text: true, pointer: false, clear: true)
        check("no window over system dialogs, still readable", !dialog.showsWindow && dialog.gamma >= 0.35, Double(dialog.gamma))
        let open = look(1, text: false, pointer: true, panel: true)
        check("open panel stays readable", open.gamma >= 0.35, Double(open.gamma))
        check("zero darkness is fully off", look(0, text: true, pointer: true) == .off, 0)
        let screen = CGSize(width: 1280, height: 800)
        let bounds = ["X": 100.0, "Y": 100.0, "Width": 400.0, "Height": 200.0]
        let agent: [String: Any] = [kCGWindowOwnerName as String: "SecurityAgent", kCGWindowBounds as String: bounds]
        let other: [String: Any] = [kCGWindowOwnerName as String: "Safari", kCGWindowBounds as String: bounds]
        check("system dialogs are recognised",
              SystemUIWatcher.dialogVisible([agent, other], screen: screen)
                  && !SystemUIWatcher.dialogVisible([other], screen: screen), 1)
        check("covered dialog is ignored", !SystemUIWatcher.dialogVisible([other, agent], screen: screen), 1)
        let idle: [String: Any] = [kCGWindowOwnerName as String: "Screenshot",
                                   kCGWindowBounds as String: ["X": 0.0, "Y": 0.0, "Width": 1280.0, "Height": 800.0]]
        check("idle screenshot helper is ignored", !SystemUIWatcher.dialogVisible([idle], screen: screen), 1)
        let (_, ms) = try composite(Image(width: 2880, height: 1800) { ctx in
            ctx.draw(card.cgImage, in: CGRect(x: 0, y: 0, width: 2880, height: 1800))
        }, p)
        print(String(format: "GPU time at 2880x1800: %.2f ms per frame", ms))
        return ok
    }
}

extension Offline.Image {
    var cgImage: CGImage {
        var copy = bytes
        return copy.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: Self.info)!.makeImage()!
        }
    }
}
