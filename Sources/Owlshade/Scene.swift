import AppKit

/// Imitation screens with known contents, shared by the offline tests and by
/// the window the UI test puts on the real screen. Coordinates are pixels
/// from the top left of a 2560x1600 design, scaled to fit.
enum Scene: String, CaseIterable {
    case videosDark, videosLight, desktop, article, panels

    enum Parts { case all, page, chrome }
    static let size = CGSize(width: 2560, height: 1600)
    static let menuBar = CGRect(x: 0, y: 0, width: 2560, height: 60)
    static let dock = CGRect(x: 680, y: 1460, width: 1200, height: 124)
    static func thumbnail(_ i: Int) -> CGRect {
        CGRect(x: 120 + (i % 3) * 800, y: 180 + (i / 3) * 640, width: 720, height: 404)
    }
    static func title(_ i: Int) -> CGRect { // the line of text under a thumbnail
        CGRect(x: thumbnail(i).minX, y: thumbnail(i).maxY + 16, width: 560, height: 48)
    }
    static func icon(_ i: Int) -> CGRect { CGRect(x: 704 + i * 116, y: 1474, width: 96, height: 96) }

    /// `scroll` moves the page, not the menu bar or Dock.
    func draw(_ ctx: CGContext, in target: CGSize, scroll: CGFloat = 0, parts: Parts = .all) {
        ctx.saveGState()
        ctx.scaleBy(x: target.width / Self.size.width, y: target.height / Self.size.height)
        ctx.translateBy(x: 0, y: Self.size.height) // top-left origin
        ctx.scaleBy(x: 1, y: -1)
        defer { ctx.restoreGState() }
        if parts == .chrome { return Self.chrome(ctx) }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: -scroll)
        switch self {
        case .videosDark: videos(ctx, page: 0.06, ink: 0.95)
        case .videosLight: videos(ctx, page: 1, ink: 0.06)
        case .desktop: Self.wallpaper(ctx)
        case .article: article(ctx)
        case .panels: panels(ctx)
        }
        ctx.restoreGState()
        if parts == .all { Self.chrome(ctx) }
    }

    private static func grey(_ w: CGFloat) -> CGColor { CGColor(srgbRed: w, green: w, blue: w, alpha: 1) }

    private static func text(_ ctx: CGContext, _ s: String, x: CGFloat, baseline y: CGFloat, size: CGFloat,
                             _ color: CGColor, bold: Bool = false) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular),
            .foregroundColor: NSColor(cgColor: color)!]))
        ctx.saveGState()
        ctx.translateBy(x: x, y: y)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func gradient(_ ctx: CGContext, _ r: CGRect, _ colors: [(CGFloat, CGFloat, CGFloat)]) {
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors.map {
            CGColor(srgbRed: $0.0, green: $0.1, blue: $0.2, alpha: 1) } as CFArray, locations: nil)!
        ctx.saveGState()
        ctx.clip(to: r)
        ctx.drawLinearGradient(g, start: r.origin, end: CGPoint(x: r.maxX, y: r.maxY),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    private func videos(_ ctx: CGContext, page: CGFloat, ink: CGFloat) {
        ctx.setFillColor(Self.grey(page))
        ctx.fill(CGRect(x: 0, y: -4000, width: Self.size.width, height: 10000))
        for i in 0..<12 {
            let r = Self.thumbnail(i)
            let hue = CGFloat(i % 6)
            Self.gradient(ctx, r, [(0.2 + hue * 0.12, 0.45, 0.8 - hue * 0.1), (0.9, 0.6 - hue * 0.07, 0.3)])
            // A face, a dark shape and a flat patch, as real thumbnails have.
            ctx.setFillColor(CGColor(srgbRed: 0.93, green: 0.75, blue: 0.62, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: r.minX + 430, y: r.minY + 90, width: 220, height: 260))
            ctx.setFillColor(Self.grey(0.1))
            ctx.fill(CGRect(x: r.minX + 40, y: r.minY + 240, width: 300, height: 110))
            Self.text(ctx, "EPISODE \(i + 1)", x: r.minX + 60, baseline: r.minY + 315, size: 52, Self.grey(1), bold: true)
            Self.text(ctx, "How to read comfortably in the dark", x: r.minX, baseline: r.maxY + 50, size: 30, Self.grey(ink))
            Self.text(ctx, "Night Owl  ·  1.2M views", x: r.minX, baseline: r.maxY + 96, size: 24,
                      Self.grey(page > 0.5 ? 0.4 : 0.65))
        }
    }

    private func article(_ ctx: CGContext) {
        ctx.setFillColor(Self.grey(1))
        ctx.fill(CGRect(x: 0, y: -4000, width: Self.size.width, height: 10000))
        Self.text(ctx, "Reading at night", x: 300, baseline: 260, size: 72, Self.grey(0.1), bold: true)
        for i in 0..<40 {
            Self.text(ctx, "Dense body copy tests whether the page colour is still found when most of it is covered in letters.",
                      x: 300, baseline: 360 + CGFloat(i) * 48, size: 32, Self.grey(0.13))
        }
        // Photos with only a sliver of page around them, and a button.
        ctx.fill(CGRect(x: 1820, y: 280, width: 740, height: 1100))
        for (i, r) in Self.photos.enumerated() {
            Self.gradient(ctx, r, [(0.9, 0.4 + CGFloat(i) * 0.2, 0.25), (0.55, 0.3, 0.6), (0.15, 0.35, 0.45)])
        }
        ctx.setFillColor(CGColor(srgbRed: 0.04, green: 0.4, blue: 1, alpha: 1))
        ctx.addPath(CGPath(roundedRect: Self.button, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.fillPath()
        Self.text(ctx, "Continue", x: Self.button.minX + 28, baseline: Self.button.minY + 36, size: 30, Self.grey(1))
    }

    /// Like a chat app: a sidebar and side panel around the chat, split by a
    /// faint 2px line on the left and only a change of shade on the right.
    static let line: CGFloat = 600, step: CGFloat = 1960, titleBar: CGFloat = 150
    private func panels(_ ctx: CGContext) {
        for (x, w, shade) in [(CGFloat(0), Self.line, CGFloat(0.11)), (Self.line, Self.step - Self.line, 0.14),
                              (Self.step, 600, 0.165)] {
            ctx.setFillColor(Self.grey(shade))
            ctx.fill(CGRect(x: x, y: -4000, width: w, height: 10000))
        }
        ctx.setFillColor(Self.grey(0.2))
        ctx.fill(CGRect(x: Self.line, y: -4000, width: 2, height: 10000))
        ctx.fill(CGRect(x: 0, y: Self.titleBar, width: Self.size.width, height: 2))
        for (i, s) in ["New session", "Search", "Settings"].enumerated() {
            Self.text(ctx, s, x: 60, baseline: 240 + CGFloat(i) * 70, size: 28, Self.grey(0.8))
        }
        for i in 0..<16 {
            Self.text(ctx, "The three columns should stay apart, even when all of them are black.",
                      x: 700, baseline: 260 + CGFloat(i) * 60, size: 30, Self.grey(0.9))
        }
        Self.text(ctx, "Environment", x: 2020, baseline: 240, size: 28, Self.grey(0.8))
    }

    private static func wallpaper(_ ctx: CGContext) {
        gradient(ctx, CGRect(origin: .zero, size: size), [(0.1, 0.2, 0.5), (0.8, 0.4, 0.5), (0.95, 0.75, 0.45)])
        for i in 0..<4 {
            ctx.setFillColor(CGColor(srgbRed: 0.35, green: 0.7, blue: 0.95, alpha: 1))
            ctx.fill(CGRect(x: 2380, y: 120 + i * 220, width: 120, height: 96))
            text(ctx, "Folder \(i + 1)", x: 2384, baseline: 250 + CGFloat(i) * 220, size: 26, grey(1))
        }
    }

    private static func chrome(_ ctx: CGContext) {
        ctx.setFillColor(grey(0.17))
        ctx.fill(menuBar)
        text(ctx, "Finder   File   Edit   View   Go   Window   Help", x: 90, baseline: 40, size: 27, grey(0.95))
        ctx.setFillColor(grey(0.95))
        ctx.fillEllipse(in: CGRect(x: 2200, y: 18, width: 24, height: 24))
        text(ctx, "Tue 22 Dec  22:14", x: 2300, baseline: 40, size: 27, grey(0.95))
        ctx.setFillColor(grey(0.28))
        ctx.addPath(CGPath(roundedRect: dock, cornerWidth: 34, cornerHeight: 34, transform: nil))
        ctx.fillPath()
        let colors: [(CGFloat, CGFloat, CGFloat)] = [
            (0.2, 0.6, 1), (0.95, 0.95, 0.95), (0.3, 0.8, 0.4), (1, 0.6, 0.2), (0.9, 0.25, 0.3),
            (0.55, 0.35, 0.85), (0.2, 0.2, 0.22), (1, 0.85, 0.3), (0.1, 0.75, 0.75), (0.85, 0.85, 0.88)]
        for (i, c) in colors.enumerated() {
            ctx.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1))
            ctx.addPath(CGPath(roundedRect: icon(i), cornerWidth: 22, cornerHeight: 22, transform: nil))
            ctx.fillPath()
        }
    }

    static let photos = [CGRect(x: 1840, y: 300, width: 698, height: 320), CGRect(x: 1840, y: 632, width: 698, height: 320)]
    static let button = CGRect(x: 1840, y: 1100, width: 176, height: 52)

    func checkChalk(_ image: Offline.Image, _ params: ShadeParams, report: (String, Bool, Double) -> Void) {
        report("no color", image.color < 0.01, image.color)
        let menu = image.stats(Self.menuBar)
        report("menu bar is chalk on black", menu.peak > Double(params.text) * 0.9 && menu.mean < 0.15, menu.peak)
        switch self {
        case .videosDark, .videosLight:
            let gap = image.stats(CGRect(x: 850, y: 200, width: 60, height: 360))
            report("board is dark", gap.peak < 0.08, gap.peak)
            let title = image.stats(Self.title(1))
            report("titles are chalk", title.peak > Double(params.text) * 0.9, title.peak)
            let picture = image.stats(Self.thumbnail(1))
            report("pictures stay visible", picture.mean > 0.08, picture.mean)
        case .article:
            let margin = image.stats(CGRect(x: 40, y: 200, width: 200, height: 1000))
            report("board is dark", margin.peak < 0.08, margin.peak)
        case .panels:
            let line = image.stats(CGRect(x: Self.line, y: 500, width: 2, height: 600))
            report("lines are drawn", line.mean > Double(params.border) * 0.5, line.mean)
        case .desktop: break
        }
    }

    /// What must be true of any shaded picture of this scene. `lit` is false
    /// while the shade is too light for the strict limits to apply.
    func check(_ image: Offline.Image, _ params: ShadeParams, original: Offline.Image,
               report: (String, Bool, Double) -> Void) {
        let k = CGFloat(image.width) / Self.size.width
        func stats(_ r: CGRect, _ i: Offline.Image) -> (peak: Double, mean: Double) {
            i.stats(CGRect(x: (r.minX * k).rounded(), y: (r.minY * k).rounded(),
                           width: (r.width * k).rounded(), height: (r.height * k).rounded()))
        }
        let picture = Double(params.picture), text = Double(params.text), back = Double(params.background)
        /// How bright a region stays relative to the unshaded screen.
        func kept(_ r: CGRect) -> Double { stats(r, image).mean / max(stats(r, original).mean, 0.001) }

        report("menu bar text is bright", stats(Self.menuBar, image).peak > text * 0.8, stats(Self.menuBar, image).peak)
        var worst = 0.0, darkest = 1.0
        for i in 0..<10 {
            let r = Self.icon(i)
            darkest = min(darkest, kept(r.insetBy(dx: 24, dy: 24)))
            for corner in [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX - 20, y: r.minY),
                           CGPoint(x: r.minX, y: r.maxY - 20), CGPoint(x: r.maxX - 20, y: r.maxY - 20)] {
                let c = CGRect(origin: corner, size: CGSize(width: 20, height: 20))
                worst = max(worst, stats(c, image).peak / max(stats(c, original).peak, 0.001))
            }
        }
        var patchy = 1.0
        for i in 0..<10 {
            let r = Self.icon(i).insetBy(dx: 16, dy: 8)
            for y in stride(from: r.minY, to: r.maxY - 7, by: 8) {
                for x in stride(from: r.minX, to: r.maxX - 7, by: 8) {
                    patchy = min(patchy, kept(CGRect(x: x, y: y, width: 8, height: 8)))
                }
            }
        }
        report("Dock icons have no dark patches", patchy > picture * 0.55, patchy)
        report("Dock icons are visible", darkest > picture * 0.65, darkest)
        report("Dock icon corners don't glow", worst < picture * 1.15 + 0.01, worst)
        switch self {
        case .videosDark, .videosLight:
            var least = 1.0
            for i in 0..<6 { least = min(least, kept(Self.thumbnail(i).insetBy(dx: 20, dy: 20))) }
            report("thumbnails are visible", least > picture * 0.65, least)
            var dimPatch = 1.0, edge = 0.0
            for i in 0..<6 {
                let r = Self.thumbnail(i)
                for y in stride(from: r.minY + 10, to: r.maxY - 40, by: 30) {
                    for x in stride(from: r.minX + 10, to: r.maxX - 40, by: 30) {
                        dimPatch = min(dimPatch, kept(CGRect(x: x, y: y, width: 30, height: 30)))
                    }
                }
                for y in [r.minY, r.maxY - 6] {
                    let strip = CGRect(x: r.minX, y: y, width: r.width, height: 6)
                    edge = max(edge, stats(strip, image).peak / stats(strip, original).peak)
                }
            }
            report("thumbnails have no dark holes", dimPatch > picture * 0.5, dimPatch)
            report("thumbnail edges don't glow", edge < picture * 1.15 + 0.01, edge)
            report("titles are bright", stats(Self.title(1), image).peak > text * 0.8, stats(Self.title(1), image).peak)
            let gap = CGRect(x: 850, y: 200, width: 60, height: 360)
            report("page background is dark", stats(gap, image).peak <= back + 0.02, stats(gap, image).peak)
        case .desktop:
            var low = 1.0, high = 0.0
            for y in stride(from: CGFloat(100), to: 1400, by: 100) {
                for x in stride(from: CGFloat(40), to: 2300, by: 100) {
                    let v = kept(CGRect(x: x, y: y, width: 40, height: 40))
                    low = min(low, v); high = max(high, v)
                }
            }
            report("wallpaper is visible", low > picture * 0.65, low)
            report("wallpaper is dimmed evenly", high / low < 1.45, high / low)
        case .panels:
            let border = Double(params.border)
            func level(_ r: CGRect) -> Double { stats(r, image).mean }
            for (name, r) in [("sidebar line", CGRect(x: Self.line, y: 500, width: 2, height: 600)),
                              ("title bar line", CGRect(x: 700, y: Self.titleBar, width: 1000, height: 2)),
                              ("panel edge", CGRect(x: Self.step, y: 500, width: 2, height: 600))] {
                report("\(name) is lit", abs(level(r) - max(border, back * 0.2)) < 0.02, level(r))
            }
            report("space beside lines is dark", stats(CGRect(x: 420, y: 500, width: 160, height: 600), image).peak < 0.03,
                   stats(CGRect(x: 420, y: 500, width: 160, height: 600), image).peak)
            let chat = CGRect(x: 700, y: 220, width: 900, height: 400)
            report("chat text is bright", stats(chat, image).peak > text * 0.8, stats(chat, image).peak)
        case .article:
            let body = CGRect(x: 300, y: 330, width: 1400, height: 700)
            report("body text is bright", stats(body, image).peak > text * 0.9, stats(body, image).peak)
            let sliver = stats(CGRect(x: 2542, y: 280, width: 16, height: 700), image).peak
            report("sliver of page beside a photo is dark", sliver <= back + 0.02, sliver)
            let gutter = stats(CGRect(x: 1844, y: 623, width: 690, height: 6), image).peak
            report("gutter between photos is dark", gutter <= back + 0.02, gutter)
            let photo = kept(Self.photos[0].insetBy(dx: 8, dy: 8))
            report("photos are visible", photo > picture * 0.65, photo)
            var rim = 0.0
            for y in [Self.button.minY, Self.button.maxY - 6] {
                rim = max(rim, stats(CGRect(x: Self.button.minX + 12, y: y, width: 152, height: 6), image).peak)
            }
            report("button edges don't sparkle", rim < picture * 1.15 + 0.01, rim)
            // Every row of the label must be as bright as the brightest one.
            var dimmest = 1.0
            for y in stride(from: Self.button.minY + 18, to: Self.button.minY + 34, by: 2) {
                dimmest = min(dimmest, stats(CGRect(x: Self.button.minX + 28, y: y, width: 120, height: 2), image).peak)
            }
            report("button label is evenly bright", dimmest > text * 0.85, dimmest)
            var holes = 0.0
            for y in stride(from: 330, to: 1400, by: 8) {
                for x in stride(from: 300, to: 1700, by: 8) {
                    if image.lowest(CGRect(x: CGFloat(x) * k, y: CGFloat(y) * k, width: 8 * k, height: 8 * k)) > back + 0.08 { holes += 1 }
                }
            }
            report("no glowing blocks between lines", holes == 0, holes)
            let margin = CGRect(x: 40, y: 200, width: 200, height: 1000)
            report("page background is dark", stats(margin, image).peak <= back + 0.02, stats(margin, image).peak)
        }
    }
}
