import CoreGraphics

/// Dims through the display's colour table: no window is involved, and the
/// pointer dims too. macOS restores the table by itself if the app exits.
final class Gamma {
    private let display: CGDirectDisplayID
    private var original: (r: [Float], g: [Float], b: [Float])?
    private(set) var level: Float = 1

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
    func set(_ wanted: Float) {
        let new = min(max(wanted, 0.01), 1)
        guard new != level else { return }
        guard real else { level = new; return }
        if level == 1 { original = Self.read(display) }
        guard let o = original else { return }
        level = new
        CGSetDisplayTransferByTable(display, UInt32(o.r.count),
                                    o.r.map { $0 * new }, o.g.map { $0 * new }, o.b.map { $0 * new })
    }
}
