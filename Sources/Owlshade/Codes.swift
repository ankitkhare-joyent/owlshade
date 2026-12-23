import CoreVideo
import simd
import Vision

/// Finds codes to keep scannable. QR codes are put together from their corner
/// marks in every frame; other kinds take Apple's detector, tens of
/// milliseconds, so that only looks once the screen has settled.
enum Codes {
    static let most = 16

    /// Boxes in pixels around barcodes and other codes, with their clear margin.
    static func detect(_ handler: VNImageRequestHandler, width: Int, height: Int) -> [SIMD4<Float>] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = request.symbologies.filter { $0 != .qr }
        guard (try? handler.perform([request])) != nil else { return [] }
        return (request.results ?? []).prefix(most).map {
            let b = $0.boundingBox, w = Float(width), h = Float(height)
            let margin = max(16, 0.05 * Float(b.width) * w)
            return SIMD4(Float(b.minX) * w - margin, Float(1 - b.maxY) * h - 16, Float(b.maxX) * w + margin, Float(1 - b.minY) * h + 16)
        }
    }

    /// Three marks of one size at the corners of a square make a code. Returns
    /// its bounds, including some of the clear margin that readers need.
    static func find(_ found: [SIMD3<Float>]) -> [SIMD4<Float>] {
        // Several spots hit the same mark.
        var marks: [(sum: SIMD3<Float>, n: Float)] = []
        for m in found {
            if let i = marks.firstIndex(where: { length($0.sum / $0.n, m) < m.z * 3 }) {
                marks[i].sum += m
                marks[i].n += 1
            } else { marks.append((m, 1)) }
        }
        let at = marks.map { $0.sum / $0.n }
        guard at.count >= 3 else { return [] }
        var boxes: [SIMD4<Float>] = []
        for a in at.indices { for b in at.indices where b != a { for c in at.indices where c > b && c != a {
            let size = (at[a].z + at[b].z + at[c].z) / 3
            guard [a, b, c].allSatisfy({ abs(at[$0].z - size) < max(0.7, size * 0.2) }) else { continue }
            let p = SIMD2(at[a].x, at[a].y), u = SIMD2(at[b].x, at[b].y) - p, v = SIMD2(at[c].x, at[c].y) - p
            let long = simd_length(u), wide = simd_length(v)
            // Codes have 21 to 177 modules a side, with marks 7 less apart.
            guard abs(long - wide) < max(long, wide) * 0.08, long > size * 11, long < size * 190,
                  abs(simd_dot(u, v)) < long * wide * 0.08 else { continue }
            let corners = [p, p + u, p + v, p + u + v], edge = size * 6.5
            var low = p, high = p
            for q in corners { low = simd_min(low, q); high = simd_max(high, q) }
            boxes.append(SIMD4(low.x - edge, low.y - edge, high.x + edge, high.y + edge))
        } } }
        return Array(boxes.prefix(most))
    }

    private static func length(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        simd_length(SIMD2(a.x - b.x, a.y - b.y))
    }
}
