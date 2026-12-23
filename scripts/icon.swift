// Draws the app icon: swiftc scripts/icon.swift -o icon && ./icon out.png 1024
import AppKit

let size = CGFloat(Double(CommandLine.arguments[2])!)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.translateBy(x: 0, y: size); ctx.scaleBy(x: size / 1024, y: -size / 1024) // y down, 1024 units
func rgb(_ hex: Int, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}
func fill(_ path: CGPath, _ colors: [CGColor], from a: CGPoint, to b: CGPoint) {
    ctx.saveGState(); ctx.addPath(path); ctx.clip()
    ctx.drawLinearGradient(CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!, start: a, end: b,
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}
func glow(_ c: CGPoint, _ r: CGFloat, _ colors: [CGColor]) {
    ctx.drawRadialGradient(CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!,
                           startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
}
func circle(_ c: CGPoint, _ r: CGFloat) -> CGPath { CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r), transform: nil) }

let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12 * size / 1024), blur: 26 * size / 1024, color: rgb(0, 0.4))
ctx.addPath(tile); ctx.setFillColor(rgb(0x12162A)); ctx.fillPath()
ctx.restoreGState()
fill(tile, [rgb(0x34406F), rgb(0x171C36), rgb(0x090B16)], from: CGPoint(x: 512, y: 100), to: CGPoint(x: 512, y: 924))
ctx.saveGState(); ctx.addPath(tile); ctx.clip()
for (x, y, r) in [(236, 236, 6), (792, 214, 5), (512, 176, 5), (846, 372, 4), (178, 420, 4)] as [(CGFloat, CGFloat, CGFloat)] {
    ctx.addPath(circle(CGPoint(x: x, y: y), r)); ctx.setFillColor(rgb(0xDCE4FF, 0.75)); ctx.fillPath()
}

// The owl rises from the bottom edge.
let owl = CGMutablePath()
owl.move(to: CGPoint(x: 206, y: 960))
owl.addCurve(to: CGPoint(x: 232, y: 270), control1: CGPoint(x: 176, y: 700), control2: CGPoint(x: 178, y: 420))
owl.addCurve(to: CGPoint(x: 512, y: 366), control1: CGPoint(x: 300, y: 336), control2: CGPoint(x: 400, y: 366))
owl.addCurve(to: CGPoint(x: 792, y: 270), control1: CGPoint(x: 624, y: 366), control2: CGPoint(x: 724, y: 336))
owl.addCurve(to: CGPoint(x: 818, y: 960), control1: CGPoint(x: 846, y: 420), control2: CGPoint(x: 848, y: 700))
owl.closeSubpath()
fill(owl, [rgb(0x7282BE), rgb(0x3D4880), rgb(0x1D2344)], from: CGPoint(x: 512, y: 270), to: CGPoint(x: 512, y: 924))
let eyes = [CGPoint(x: 364, y: 540), CGPoint(x: 660, y: 540)]
for e in eyes { fill(circle(e, 158), [rgb(0xA9B5E4), rgb(0x55629E)], from: CGPoint(x: 0, y: 382), to: CGPoint(x: 0, y: 698)) }
for e in eyes {
    ctx.addPath(circle(e, 118)); ctx.setFillColor(rgb(0x0B0D1A)); ctx.fillPath()
    ctx.saveGState(); ctx.addPath(circle(e, 106)); ctx.clip()
    glow(CGPoint(x: e.x, y: e.y + 34), 130, [rgb(0xFFF0B0), rgb(0xFFC247), rgb(0xF08A1D)])
    ctx.addPath(circle(CGPoint(x: e.x, y: e.y + 16), 54)); ctx.setFillColor(rgb(0x0B0D1A)); ctx.fillPath()
    ctx.addPath(circle(CGPoint(x: e.x + 22, y: e.y + 20), 13)); ctx.setFillColor(rgb(0xFFFFFF, 0.95)); ctx.fillPath()
    ctx.restoreGState()
    // The lid is the shade, drawn part of the way down.
    ctx.saveGState(); ctx.addPath(circle(e, 120)); ctx.clip()
    let lid = CGPath(rect: CGRect(x: e.x - 130, y: e.y - 130, width: 260, height: 118), transform: nil)
    fill(lid, [rgb(0x7484C2), rgb(0x46528F)], from: CGPoint(x: 0, y: e.y - 120), to: CGPoint(x: 0, y: e.y - 12))
    ctx.setFillColor(rgb(0x0B0D1A)); ctx.fill(CGRect(x: e.x - 130, y: e.y - 14, width: 260, height: 11))
    ctx.restoreGState()
}
let beak = CGMutablePath()
beak.move(to: CGPoint(x: 470, y: 628))
beak.addQuadCurve(to: CGPoint(x: 554, y: 628), control: CGPoint(x: 512, y: 604))
beak.addQuadCurve(to: CGPoint(x: 512, y: 724), control: CGPoint(x: 548, y: 690))
beak.addQuadCurve(to: CGPoint(x: 470, y: 628), control: CGPoint(x: 476, y: 690))
fill(beak, [rgb(0xFFCB5C), rgb(0xE07F1B)], from: CGPoint(x: 0, y: 610), to: CGPoint(x: 0, y: 724))
ctx.setLineCap(.round); ctx.setLineWidth(15); ctx.setStrokeColor(rgb(0xAEBBEC, 0.5))
for (row, xs) in [(CGFloat(778), [CGFloat(392), 512, 632]), (838, [332, 452, 572, 692])] {
    for x in xs { ctx.addArc(center: CGPoint(x: x, y: row), radius: 32, startAngle: 0.35, endAngle: .pi - 0.35, clockwise: false); ctx.strokePath() }
}
ctx.restoreGState()
ctx.addPath(tile); ctx.setLineWidth(4); ctx.setStrokeColor(rgb(0xFFFFFF, 0.12)); ctx.strokePath()
try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
