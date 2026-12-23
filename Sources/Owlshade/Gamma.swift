import CoreGraphics

/// Dims through the display's colour table: no window is involved, and the
/// pointer dims too. macOS restores the table by itself if the app exits.
final class Gamma {
    private let display: CGDirectDisplayID
    private var original: (r: [Float], g: [Float], b: [Float])?
    private(set) var level: Float = 1
    /// 0 is untouched, 1 about as warm as candlelight.
    private(set) var warmth: Float = 0

    /// Off-screen tests track the level without touching the display.
    private let real: Bool

    init(display: CGDirectDisplayID, real: Bool) { self.display = display; self.real = real }

    static func read(_ display: CGDirectDisplayID) -> (r: [Float], g: [Float], b: [Float])? {
        var count = CGDisplayGammaTableCapacity(display)
        guard count > 0 else { return nil }
        var r = [Float](repeating: 0, count: Int(count)), g = r, b = r
        guard CGGetDisplayTransferByTable(display, count, &r, &g, &b, &count) == .success, count > 0 else { return nil }
        let n = Int(count)
        return (Array(r[..<n]), Array(g[..<n]), Array(b[..<n]))
    }

    /// 1 is untouched. The display's own calibration is kept and scaled.
    func set(_ wanted: Float, warmth wantedWarmth: Float? = nil) {
        let new = min(max(wanted, 0.01), 1), warm = min(max(wantedWarmth ?? warmth, 0), 1)
        guard new != level || warm != warmth else { return }
        guard real else { level = new; warmth = warm; return }
        if level == 1, warmth == 0 { original = Self.read(display) }
        guard let o = original else { return }
        level = new
        warmth = warm
        let green = new * (1 - 0.34 * warm), blue = new * (1 - 0.66 * warm)
        CGSetDisplayTransferByTable(display, UInt32(o.r.count),
                                    o.r.map { $0 * new }, o.g.map { $0 * green }, o.b.map { $0 * blue })
    }
}
