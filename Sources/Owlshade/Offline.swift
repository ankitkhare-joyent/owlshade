import AppKit
import CoreImage
import Vision
import Metal
import QuartzCore

/// Runs the real shader on still images: `--render in.png out.png [darkness text pictures | chalk]`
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

        /// Brightness of the darkest pixel in a rect.
        func lowest(_ r: CGRect) -> Double {
            var low = 1.0
            for y in Int(r.minY)..<Int(r.maxY) {
                for x in Int(r.minX)..<Int(r.maxX) {
                    let i = (y * width + x) * 4
                    low = min(low, Double(max(bytes[i], bytes[i + 1], bytes[i + 2])) / 255)
                }
            }
            return low
        }

        /// Largest gap between color channels, 0 for pure greys.
        var color: Double {
            var most = 0
            for i in stride(from: 0, to: bytes.count, by: 4) {
                let (b, g, r) = (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
                most = max(most, max(r, max(g, b)) - min(r, min(g, b)))
            }
            return Double(most) / 255
        }

        /// Mean difference, 0...1, from a sparse sample.
        func difference(from other: Image) -> Double {
            guard bytes.count == other.bytes.count else { return 1 }
            var sum = 0, n = 0
            for i in stride(from: 0, to: bytes.count, by: 397) where i & 3 != 3 {
                sum += abs(Int(bytes[i]) - Int(other.bytes[i])); n += 1
            }
            return Double(sum) / Double(n) / 255
        }

        func write(_ path: String) throws {
            let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])!
            try png.write(to: URL(fileURLWithPath: path))
        }
    }

    static func read(_ texture: MTLTexture, _ queue: MTLCommandQueue) -> Image? {
        let row = texture.width * 4
        guard let shared = queue.device.makeBuffer(length: row * texture.height, options: .storageModeShared),
              let buffer = queue.makeCommandBuffer(), let e = buffer.makeBlitCommandEncoder() else { return nil }
        e.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
               sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
               to: shared, destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: row * texture.height)
        e.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        var image = Image(width: texture.width, height: texture.height) { _ in }
        image.bytes = Array(UnsafeBufferPointer(start: shared.contents().assumingMemoryBound(to: UInt8.self),
                                                count: row * texture.height))
        return image
    }

    static var detail = "" // where the last frame's time went

    static func target(_ device: MTLDevice, _ width: Int, _ height: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: TextRenderer.format, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .shared
        return device.makeTexture(descriptor: d)
    }

    /// Returns what the eye would see: the overlay composited over the input.
    static func composite(_ input: Image, _ params: ShadeParams, runs: Int = 12, codes: [SIMD4<Float>] = []) throws -> (Image, frameMs: Double) {
        guard let device = MTLCreateSystemDefaultDevice() else { throw AppError("No Metal device") }
        let renderer = try TextRenderer(device: device)
        let source = target(device, input.width, input.height)!, target = target(device, input.width, input.height)!
        let region = MTLRegionMake2D(0, 0, input.width, input.height)
        source.replace(region: region, mipmapLevel: 0, withBytes: input.bytes, bytesPerRow: input.width * 4)
        var all: [Double] = [], first: [Double] = [], cpu: [Double] = [], last: [Double] = []
        for _ in 0..<runs { // lets the GPU clock up; the median of the later half is reported
            let start = CACurrentMediaTime()
            renderer.analyze(source)
            _ = renderer.hold(codes)
            let buffer = renderer.queue.makeCommandBuffer()!
            renderer.encode(buffer, source: source, target: target, params: params)
            buffer.commit()
            buffer.waitUntilCompleted()
            if let e = buffer.error { throw e }
            all.append((CACurrentMediaTime() - start) * 1000)
            first.append(renderer.analysis.gpu)
            cpu.append(renderer.analysis.cpu)
            last.append((buffer.gpuEndTime - buffer.gpuStartTime) * 1000)
        }
        func median(_ v: [Double]) -> Double { v.suffix((v.count + 1) / 2).sorted()[(v.count + 1) / 4] }
        let ms = median(all)
        detail = String(format: "analysis %.1f + %.1f, drawing %.1f", median(first), median(cpu), median(last))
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

    /// Times frames back to back, as when scrolling: `--bench page.png ...`
    static func bench(_ files: [String]) throws {
        for file in files {
            guard let cg = NSImage(contentsOfFile: file)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            let input = Image(width: cg.width, height: cg.height) {
                $0.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            }
            let p = Look(darkness: 1, textBoost: true, textLevel: 0.6, borderLevel: 0.2, chalkboard: false,
                         dimPointer: false, clearScreen: false, panelOpen: false).params
            let ms = try composite(input, p, runs: 80).frameMs
            print(String(format: "%6.1f ms  %@  %@", ms, detail, (file as NSString).lastPathComponent))
        }
    }

    static func render(_ args: [String]) throws {
        guard args.count >= 2, let ns = NSImage(contentsOfFile: args[0]),
              let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { throw AppError("usage: --render in.png out.png [darkness text pictures | chalk]") }
        let v = args.dropFirst(2).compactMap(Double.init)
        let input = Image(width: cg.width, height: cg.height) {
            $0.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        }
        let look = Look(darkness: v.first ?? 1, textBoost: true, textLevel: v.count > 1 ? v[1] : 0.6,
                        borderLevel: 0.2, pictureLevel: v.count > 2 ? v[2] : 0, chalkboard: args.contains("chalk"),
                        dimPointer: false, clearScreen: false, panelOpen: false)
        let (out, ms) = try composite(input, look.params)
        try out.write(args[1])
        print(String(format: "%dx%d, %.2f ms", cg.width, cg.height, ms))
    }

    /// Looks for trouble in shaded pictures of real pages, whose right answer
    /// isn't known: `--audit folder [part parts]`
    /// checks every PNG in it, or every so many so that parts can run side by side.
    static func audit(_ folder: String, part: Int = 0, of parts: Int = 1) throws -> Bool {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder)
            .filter { $0.hasSuffix(".png") }.sorted().enumerated().filter { $0.offset % parts == part }.map(\.element)
        try FileManager.default.createDirectory(atPath: folder + "/shaded", withIntermediateDirectories: true)
        var bad = 0
        for file in names {
            guard let cg = NSImage(contentsOfFile: "\(folder)/\(file)")?
                .cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            let input = Image(width: cg.width, height: cg.height) {
                $0.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            }
            func look(_ chalk: Bool) -> ShadeParams {
                Look(darkness: 1, textBoost: true, textLevel: 0.6, borderLevel: 0.2, pictureLevel: 0.36, chalkboard: chalk,
                     dimPointer: false, clearScreen: false, panelOpen: false).params
            }
            let p = look(false)
            let (out, ms) = try composite(input, p, runs: 4)
            let name = String(file.dropLast(4))
            try out.write("\(folder)/shaded/\(name).png")
            try composite(input, look(true), runs: 1).0.write("\(folder)/shaded/\(name)-chalk.png")

            // The page: the most common exact colour.
            var counts: [UInt32: Int] = [:]
            func color(_ i: Image, _ at: Int) -> UInt32 {
                UInt32(i.bytes[at]) | UInt32(i.bytes[at + 1]) << 8 | UInt32(i.bytes[at + 2]) << 16
            }
            for i in stride(from: 0, to: input.bytes.count, by: 4 * 37) { counts[color(input, i), default: 0] += 1 }
            let page = counts.max { $0.value < $1.value }!.key
            func top(_ c: UInt32) -> Double { Double(max(c & 255, max(c >> 8 & 255, c >> 16 & 255))) / 255 }
            var pageCount = 0, stained = 0
            if top(page) > 0.4 {
                for i in stride(from: 0, to: input.bytes.count, by: 4 * 7) where color(input, i) == page {
                    pageCount += 1
                    if top(color(out, i)) > Double(p.background) + 0.05 { stained += 1 }
                }
            }
            var glare = 0, lost = 0, blocks = 0
            for y in stride(from: 0, to: input.height - 16, by: 16) {
                for x in stride(from: 0, to: input.width - 16, by: 16) {
                    let r = CGRect(x: x, y: y, width: 16, height: 16)
                    blocks += 1
                    if out.lowest(r) > Double(p.picture) { glare += 1 }
                    let before = input.stats(r)
                    if before.peak - input.lowest(r) > 0.3, out.stats(r).peak < 0.08 { lost += 1 }
                }
            }
            func percent(_ n: Int, _ of: Int) -> Double { 100 * Double(n) / Double(max(of, 1)) }
            let s = percent(stained, pageCount), g = percent(glare, blocks), l = percent(lost, blocks)
            let ok = s < 2 && g < 0.2 && l < 1
            if !ok { bad += 1 }
            print(String(format: "%@ %-24@ stained %5.2f%%  glare %5.2f%%  lost %5.2f%%  %5.1f ms",
                         ok ? "ok  " : "LOOK", name as NSString, s, g, l, ms))
        }
        print("\(names.count) pages, \(bad) to look at")
        return bad == 0
    }

    /// Codes must still scan at every setting. Reads them back with Vision.
    static func checkCodes(savingTo folder: String?, _ check: (String, Bool, Double) -> Void) throws {
        let kinds: [(name: String, filter: String, sizes: [CGFloat])] = [
            ("QR", "CIQRCodeGenerator", [3, 4, 5, 8, 12, 24]), ("Aztec", "CIAztecCodeGenerator", [4, 8]),
            ("bar", "CICode128BarcodeGenerator", [2, 4]), ("PDF417", "CIPDF417BarcodeGenerator", [3, 5])]
        for kind in kinds { for grey in [1.0, 0.1] {
            var expected: Set<String> = []
            let input = Image(width: 2560, height: 1600) { ctx in
                ctx.setFillColor(gray: grey, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: 2560, height: 1600))
                ctx.interpolationQuality = .none
                var x: CGFloat = 60
                for size in kind.sizes {
                    let text = "https://example.com/\(kind.name)/\(Int(size))"
                    guard let f = CIFilter(name: kind.filter) else { continue }
                    f.setValue(Data(text.utf8), forKey: "inputMessage")
                    guard let o = f.outputImage, let code = CIContext().createCGImage(o, from: o.extent) else { continue }
                    let r = CGRect(x: x, y: 120, width: CGFloat(code.width) * size, height: CGFloat(code.height) * size)
                    ctx.setFillColor(gray: 1, alpha: 1)
                    ctx.fill(r.insetBy(dx: -4 * size, dy: -4 * size))
                    ctx.draw(code, in: r)
                    expected.insert(text)
                    x = r.maxX + 100
                }
            }
            let plain = NSTemporaryDirectory() + "owlshade-codes-\(ProcessInfo.processInfo.processIdentifier).png"
            try input.write(plain)
            defer { try? FileManager.default.removeItem(atPath: plain) }
            let boxes = Codes.detect(VNImageRequestHandler(url: URL(fileURLWithPath: plain)), width: 2560, height: 1600)
            for (name, darkness, chalk) in [("40%", 0.4, false), ("80%", 0.8, false), ("100%", 1.0, false), ("chalkboard", 0.5, true)] {
                let p = Look(darkness: darkness, textBoost: true, textLevel: 0.6, borderLevel: 0.2, pictureLevel: 0.36, chalkboard: chalk,
                             dimPointer: false, clearScreen: false, panelOpen: false).params
                let (out, _) = try composite(input, p, runs: 1, codes: boxes)
                let file = NSTemporaryDirectory() + "owlshade-code-\(ProcessInfo.processInfo.processIdentifier).png"
                try out.write(file)
                defer { try? FileManager.default.removeItem(atPath: file) }
                if let folder { try out.write("\(folder)/code-\(kind.name)-\(grey == 1 ? "light" : "dark")-\(name).png") }
                let request = VNDetectBarcodesRequest()
                try VNImageRequestHandler(url: URL(fileURLWithPath: file)).perform([request])
                let read = Set((request.results ?? []).compactMap(\.payloadStringValue)).intersection(expected)
                check("\(kind.name) codes on a \(grey == 1 ? "light" : "dark") page scan at \(name)", read.count == expected.count, Double(read.count))
            }
        } }
    }

    static func selfTest(savingTo folder: String?) throws -> Bool {
        var ok = true
        func check(_ name: String, _ pass: Bool, _ detail: Double) {
            print("\(pass ? "ok  " : "FAIL") \(name) (\(String(format: "%.3f", detail)))")
            ok = ok && pass
        }
        for scene in Scene.allCases {
            let input = Image(width: 2560, height: 1600) { scene.draw($0, in: Scene.size) }
            for darkness in [0.8, 1.0] {
                let p = Look(darkness: darkness, textBoost: true, textLevel: 0.6, borderLevel: 0.3, dimPointer: false,
                             clearScreen: false, panelOpen: false).params
                let (out, ms) = try composite(input, p)
                scene.check(out, p, original: input) {
                    check("\(scene.rawValue) at \(Int(darkness * 100))%: \($0)", $1, $2)
                }
                if darkness == 1 {
                    print(String(format: "     whole frame %.2f ms: %@", ms, detail))
                    if let folder { try out.write("\(folder)/\(scene.rawValue).png") }
                }
            }
        }
        for scene in Scene.allCases {
            let input = Image(width: 2560, height: 1600) { scene.draw($0, in: Scene.size) }
            let p = Look(darkness: 0.2, textBoost: true, textLevel: 0.6, borderLevel: 0.3, chalkboard: true,
                         dimPointer: false, clearScreen: false, panelOpen: false).params
            let (out, _) = try composite(input, p, runs: 1)
            if let folder { try out.write("\(folder)/chalk-\(scene.rawValue).png") }
            scene.checkChalk(out, p) { check("chalkboard \(scene.rawValue): \($0)", $1, $2) }
        }
        try checkCodes(savingTo: folder, check)
        let page = Image(width: 2560, height: 1600) { Scene.article.draw($0, in: Scene.size) }
        let (gentle, _) = try composite(page, Look(darkness: 0.2, textBoost: true, textLevel: 0.6, dimPointer: false,
                                                   clearScreen: false, panelOpen: false).params)
        let g = gentle.stats(CGRect(x: 300, y: 330, width: 1400, height: 700))
        check("light shade keeps the page brighter than its text", g.mean > 0.5, g.mean)
        // Icons on glass with something blurred behind it, below a tinted menu bar.
        let desk = Image(width: 2560, height: 1600) { ctx in
            ctx.translateBy(x: 0, y: 1600)
            ctx.scaleBy(x: 1, y: -1)
            for y in 0..<1600 {
                let t = CGFloat(y) / 1600
                ctx.setFillColor(red: 0.12 - 0.05 * t, green: 0.14, blue: 0.16 + 0.04 * t, alpha: 1)
                ctx.fill(CGRect(x: 0, y: y, width: 2560, height: 1))
            }
            for y in 0..<56 {
                let t = CGFloat(y) / 56
                ctx.setFillColor(red: 0.15 - 0.05 * t, green: 0.48 - 0.2 * t, blue: 0.7 - 0.3 * t, alpha: 1)
                ctx.fill(CGRect(x: 0, y: y, width: 2560, height: 1))
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSString(string: "Wed Dec 23  12:42 AM").draw(at: CGPoint(x: 2200, y: 12), withAttributes: [
                .font: NSFont.systemFont(ofSize: 26), .foregroundColor: NSColor(srgbRed: 0.92, green: 0.945, blue: 0.97, alpha: 1)])
            NSGraphicsContext.restoreGraphicsState()
            for y in 0..<40 { // a blurred line of text
                ctx.setFillColor(gray: 0.15 + 0.35 * sin(.pi * CGFloat(y) / 40), alpha: 1)
                ctx.fill(CGRect(x: 80, y: 1490 + y, width: 420, height: 1))
            }
            for (k, color) in [(1.0, 1.0, 1.0), (0.85, 0.45, 0.32), (0.1, 0.5, 0.95), (1, 1, 1)].enumerated() {
                let r = CGRect(x: 100 + 136 * k, y: 1400, width: 104, height: 104)
                ctx.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
                ctx.addPath(CGPath(roundedRect: r, cornerWidth: 24, cornerHeight: 24, transform: nil))
                ctx.fillPath()
                ctx.setStrokeColor(k % 3 == 0 ? CGColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1) : CGColor(gray: 1, alpha: 1))
                ctx.setLineWidth(9)
                for a in 0..<6 {
                    let v = CGVector(dx: cos(Double(a) * .pi / 6) * 36, dy: sin(Double(a) * .pi / 6) * 36)
                    ctx.move(to: CGPoint(x: r.midX - v.dx, y: r.midY - v.dy))
                    ctx.addLine(to: CGPoint(x: r.midX + v.dx, y: r.midY + v.dy))
                }
                ctx.strokePath()
            }
            ctx.setFillColor(red: 0.95, green: 0.22, blue: 0.18, alpha: 1) // a badge
            ctx.fillEllipse(in: CGRect(x: 574, y: 1388, width: 50, height: 50))
        }
        for level in [0, 0.4] {
            let p = Look(darkness: 1, textBoost: true, textLevel: 0.6, borderLevel: 0.3, pictureLevel: level, dimPointer: false,
                         clearScreen: false, panelOpen: false).params
            let (out, _) = try composite(desk, p, runs: 1)
            if let folder { try out.write("\(folder)/desk-\(level).png") }
            for k in 0..<4 {
                let peak = out.stats(CGRect(x: 104 + 136 * k, y: 1404, width: 96, height: 96)).peak
                check("icon \(k) is dimmed evenly, pictures \(level)", peak <= Double(p.picture) + 0.02 && peak > Double(p.picture) * 0.5, peak)
            }
            let badge = out.stats(CGRect(x: 572, y: 1386, width: 54, height: 54)).peak
            check("badge is dimmed with its icon, pictures \(level)", badge <= Double(p.picture) + 0.02, badge)
            let date = out.stats(CGRect(x: 2200, y: 14, width: 280, height: 32)).peak
            check("menu bar date is bright, pictures \(level)", date > 0.5, date)
        }
        // Tight bold lines, at every offset from the cells, are never taken for icons.
        let titles = Image(width: 2560, height: 1600) { ctx in
            ctx.translateBy(x: 0, y: 1600)
            ctx.scaleBy(x: 1, y: -1)
            ctx.setFillColor(gray: 0.06, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 2560, height: 1600))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            for k in 0..<24 { for (line, text) in ["Soft Rain Sounds for Sleeping | Sleep and", "Relaxation | Nature Sounds | Dark Screen |"].enumerated() {
                NSString(string: text).draw(at: CGPoint(x: 100 + 800 * (k % 3) + k, y: 60 + 180 * (k / 3) + k % 8 + 44 * line), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 32, weight: .semibold), .foregroundColor: NSColor(white: 0.95, alpha: 1)])
            } }
            // Headlines whose letters are the size of icons.
            for k in 0..<6 {
                NSString(string: "NETFLIX Games").draw(at: CGPoint(x: 100 + 1200 * (k % 2) + 3 * k, y: 1080 + 170 * (k / 2)), withAttributes: [
                    .font: NSFont.systemFont(ofSize: CGFloat(90 + 12 * k), weight: .black), .foregroundColor: NSColor(white: 0.95, alpha: 1)])
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        let (titled, _) = try composite(titles, Look(darkness: 1, textBoost: true, textLevel: 0.6, dimPointer: false,
                                                     clearScreen: false, panelOpen: false).params, runs: 1)
        var dimmest = 1.0
        for k in 0..<24 { for line in 0..<2 { for part in 0..<10 {
            dimmest = min(dimmest, titled.stats(CGRect(x: 100 + 800 * (k % 3) + k + 58 * part, y: 60 + 180 * (k / 3) + k % 8 + 44 * line,
                                                       width: 58, height: 40)).peak)
        } } }
        check("tight bold titles are evenly bright", dimmest > 0.45, dimmest)
        var weakest = 1.0
        for k in 0..<6 { for part in 0..<10 {
            weakest = min(weakest, titled.stats(CGRect(x: 100 + 1200 * (k % 2) + 3 * k + 54 * part, y: 1080 + 170 * (k / 2), width: 54, height: 110 + 14 * k)).peak)
        } }
        check("huge headlines are evenly bright", weakest > 0.45, weakest)
        // The slider works all the way, and each kind is brightened alone.
        func levels(_ d: Double, text: Bool, border: Double = 0, pictures: Double = 0) -> ShadeParams {
            Look(darkness: d, textBoost: text, textLevel: 0.6, borderLevel: border, pictureLevel: pictures, dimPointer: false,
                 clearScreen: false, panelOpen: false).params
        }
        for step in 0..<20 {
            let a = levels(Double(step) / 20, text: true), b = levels(Double(step + 1) / 20, text: true)
            check("darkness \(step * 5 + 5)% is darker than \(step * 5)% with text brightened",
                  b.background < a.background && b.picture < a.picture, Double(a.picture - b.picture))
        }
        for d in [0.3, 0.6, 1] {
            let off = levels(d, text: false), on = levels(d, text: true), all = levels(d, text: false, border: 0.5, pictures: 0.5)
            check("brightening text leaves the rest alone at \(d)", on.background == off.background && on.picture == off.picture
                  && off.text == off.background, Double(on.picture))
            check("borders and pictures work without text at \(d)", all.border == 0.5 && all.picture >= 0.5 && all.text == all.background, 1)
        }
        for (minute, start, end, want) in [(60, 1200, 420, true), (1300, 1200, 420, true), (700, 1200, 420, false),
                                           (420, 1200, 420, false), (600, 540, 1020, true), (1020, 540, 1020, false)] {
            check("schedule \(start)-\(end) at \(minute)",
                  Settings.isInside(minute: minute, start: start, end: end) == want, want ? 1 : 0)
        }
        // Sunrise and sunset, against published times (New York, 21 June and Sydney, 21 December 2026).
        let noon = { (m: Int, d: Int, z: String) -> Date in
            var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: z)!
            return c.date(from: DateComponents(year: 2026, month: m, day: d, hour: 12))!
        }
        for (zone, m, d, rise, set) in [("America/New_York", 6, 21, 5 * 60 + 25, 20 * 60 + 31), ("Australia/Sydney", 12, 21, 5 * 60 + 41, 20 * 60 + 5)] {
            let p = Sun.place(of: zone)
            let t = p.flatMap { Sun.times(noon(m, d, zone), latitude: $0.latitude, longitude: $0.longitude, zone: TimeZone(identifier: zone)!) }
            check("sunrise in \(zone)", abs((t?.rise ?? 0) - rise) <= 4, Double(t?.rise ?? 0))
            check("sunset in \(zone)", abs((t?.set ?? 0) - set) <= 4, Double(t?.set ?? 0))
        }
        check("no sunset in the polar summer", Sun.times(noon(6, 21, "Europe/Oslo"), latitude: 78, longitude: 15) == nil, 0)
        // Monitor commands, as the DDC/CI standard spells them.
        check("monitor command to set brightness to 50", Hardware.DDC.setPacket(0x10, 50) == [0x84, 0x03, 0x10, 0, 50, 0x9A], 0)
        check("monitor command to read brightness", Hardware.DDC.getPacket(0x10) == [0x82, 0x01, 0x10, 0xFD], 0)
        let reply: [UInt8] = [0x6E, 0x88, 0x02, 0, 0x10, 0, 0, 100, 0, 50, 0xF2]
        let level = Hardware.DDC.parse(reply, 0x10)
        check("monitor reply is understood", level?.now == 50 && level?.top == 100, Double(level?.now ?? -1))
        check("garbled monitor reply is ignored", Hardware.DDC.parse(Array(reply.dropLast()) + [0], 0x10) == nil, 0)
        let a = Levels(darkness: 0.2), b = Levels(darkness: 1, warmth: 0.8)
        let steps = stride(from: 0.0, through: 1, by: 0.1).map { a.faded(to: b, $0).darkness }
        check("fades run evenly from start to end", steps.first == 0.2 && steps.last == 1 && zip(steps, steps.dropFirst()).allSatisfy { $0 < $1 }, steps[5])
        func look(_ d: Double, text: Bool, pointer: Bool, clear: Bool = false, panel: Bool = false) -> Look {
            Look(darkness: d, textBoost: text, textLevel: 0.6, borderLevel: 0.2, dimPointer: pointer,
                 clearScreen: clear, panelOpen: panel)
        }
        for d in [0.2, 0.5, 0.9, 1.0] {
            for text in [true, false] {
                let a = look(d, text: text, pointer: false), b = look(d, text: text, pointer: true)
                check("pointer dimming keeps the shade, darkness \(d), text \(text)",
                      abs((1 - a.plain) - (1 - b.plain) * b.gamma) < 0.001
                          && abs(a.params.background - b.params.background * b.gamma) < 0.001
                          && abs(a.params.picture - b.params.picture * b.gamma) < 0.001, Double(b.gamma))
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
        let shot: [String: Any] = [kCGWindowOwnerName as String: "Screenshot", kCGWindowBounds as String: bounds]
        check("the shade can stay on for screenshots", SystemUIWatcher.dialogVisible([shot], screen: screen)
              && !SystemUIWatcher.dialogVisible([shot], screen: screen, ignoring: ["Screenshot"]), 1)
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
